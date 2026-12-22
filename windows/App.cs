// Daylit for Windows — tray app that keeps external monitors at the right brightness through the
// day. Works with no configuration (sliders, hotkeys); automatic mode follows the sun computed
// locally, or Home Assistant (sun, a window blind, room lights). Same behaviour as mac/; see README.md.
using System.Diagnostics;
using System.IO;
using System.Net.NetworkInformation;
using System.Windows;
using System.Windows.Threading;
using Microsoft.Win32;
using WF = System.Windows.Forms;

namespace Daylit;

static class Program {
    public static EventWaitHandle? ShowSignal;
    [System.Runtime.InteropServices.DllImport("user32")] static extern bool AllowSetForegroundWindow(int pid);
    [STAThread]
    static int Main(string[] args) {
        if (Cli.Run(args) is int code) return code;   // --list-monitors, --check-config (see AGENTS.md)
        using var mutex = new Mutex(true, @"Local\Daylit.Tray", out bool first);
        // Starting Daylit again (Start menu, shortcut) opens the running one's panel.
        using var show = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\Daylit.Show");
        if (!first) { AllowSetForegroundWindow(-1 /* ASFW_ANY */); show.Set(); return 0; }   // let the running copy take focus, so its panel closes on an outside click
        ShowSignal = show;
        using var quit = new EventWaitHandle(false, EventResetMode.AutoReset, $@"Local\Daylit.Quit.{Environment.ProcessId}");
        WF.Application.EnableVisualStyles();   // tray menu
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
#pragma warning disable WPF0001   // Fluent theme API is marked experimental
        app.ThemeMode = ThemeMode.System;   // Windows 11 Fluent controls, following the system light/dark setting
#pragma warning restore WPF0001
        app.DispatcherUnhandledException += (_, e) => { Log.Write("error: " + e.Exception); e.Handled = true; };
        AppDomain.CurrentDomain.UnhandledException += (_, e) => { Log.Write("fatal: " + e.ExceptionObject); Gamma.RestoreAll(); ScreenOff.RestoreAll("crash"); };
        AppDomain.CurrentDomain.ProcessExit += (_, _) => { Gamma.RestoreAll(); ScreenOff.RestoreAll("exit"); };   // Windows keeps a gamma ramp after its process ends, and a screen out of the desktop
        app.SessionEnding += (_, _) => ScreenOff.RestoreAll("signing out");
        Gamma.RecoverAfterCrash();
        ScreenOff.RecoverAfterCrash();   // screens a Daylit that did not exit cleanly left off
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Write("task: " + e.Exception); e.SetObserved(); };
        var v = typeof(Controller).Assembly.GetName().Version?.ToString(3);
        Log.Write($"start: Daylit {(v is null or "0.0.0" ? "dev" : v)}");
        Win.RepointStartup();
        var controller = new Controller(app);
        // The installer uses the same cleanup as Quit in the tray menu.
        var quitWait = ThreadPool.RegisterWaitForSingleObject(quit, (_, _) => app.Dispatcher.BeginInvoke(() => controller.QuitForUpdate()),
            null, Timeout.Infinite, executeOnlyOnce: true);
        try { app.Run(); }
        finally { quitWait.Unregister(null); }
        return 0;
    }
}

/// Owns the state and the decisions; the windows only show it.
sealed partial class Controller {
    readonly Application app;
    readonly Dispatcher ui;
    public Config Cfg = new();
    public string? ConfigError;
    public List<Mon> Mons = new();
    public bool AutoOn = true;
    public string Subtitle = "";
    public string? Error;
    /// Set while the Home Assistant address (or token name) changed since the token was last approved here: the panel asks
    /// Use / Not now, and nothing is sent to Home Assistant meanwhile (TokenGate).
    public string? TokenQuestion { get; private set; }
    TokenDestination? tokenHeld, tokenDismissed;
    double? tokenDismissedAt;
    /// The daylight sensor's state, for the Settings window (null without a sensor).
    public string? LightStatus { get => lightStatus; private set { if (lightStatus == value) return; lightStatus = value; LightStatusChanged?.Invoke(); } }
    string? lightStatus;
    public event Action? LightStatusChanged;
    /// The last tick's blind, lights, clouds and hand-set distances, for the Settings chart (null before the first one).
    public LiveInputs? Live { get; private set; }
    public event Action? LiveChanged;
    void ClearLive() { if (Live == null) return; Live = null; LiveChanged?.Invoke(); }
    public bool HotkeysOk;
    public bool ThemeKeyOk;
    public Source Source => Cfg.Effective;
    public bool PauseOnBattery => Settings.PauseOnBattery ?? Cfg.PauseOnBattery ?? true;
    /// On battery with the pause switch on: no automatic work at all (sliders and hotkeys still work).
    public bool Paused => PauseOnBattery && Win.HasBattery && Win.OnBattery;

    readonly WF.NotifyIcon tray;
    readonly Flyout panel;
    readonly Osd osd = new();
    readonly HotkeyWindow keys;
    readonly DispatcherTimer warmTimer = new() { Interval = TimeSpan.FromSeconds(5) };   // evening warmth: local, follows the sun, runs with no source too
    readonly DispatcherTimer haCheck = new();   // one shot: SyncHaCheck
    readonly DispatcherTimer timer = new(), idleWatch = new() { Interval = TimeSpan.FromSeconds(2) };
    DateTime panelHidden;
    bool busy, again, wasHere = true, wasIdle;
    /// Bumped by every config load: a tick that started under the old config must not write under the new one.
    int generation;
    bool? lookDark;
    readonly LookRule look = new();   // light/dark decision with hysteresis (Rules.cs)
    string? lastHaError;
    string? missingNoteShown;       // the missing-entity note last shown, and when it was logged (once, then every 10 minutes)
    DateTime? missingNoteLoggedAt;
    // When Home Assistant stopped answering. The sun takes over only after a minute, so a slow
    // network at sign-in or after wake does not jump the monitors to the fallback levels.
    DateTime? haDownSince;
    DateTime? haLoggedAt;   // when the current outage was last written to the log (HaErrorRule.ShouldLog)
    /// Push updates from Home Assistant (on unless homeAssistant.push is false): says when to tick. Null in snapshots.
    PushClient? push;
    DateTime lastTick = DateTime.MinValue;   // UTC, when the last tick started (push: the daylight sensor's limit)

    /// Fixed state and nothing else: no tray, hotkeys, timers, monitors or network (UI snapshots).
    public Controller(Config cfg, List<Mon> mons, string subtitle) {
        app = Application.Current; ui = app.Dispatcher;
        Cfg = cfg; Mons = mons; AutoOn = true; Subtitle = subtitle; HotkeysOk = true;
        tray = null!; panel = null!; keys = null!;
        if (Settings.SyncMonitors) syncOffsets = SyncOffsets.Capture(mons.Select(x => (x.Key, LevelOf(x))));
    }

    /// Snapshots: a partial group, with this monitor taken out.
    public void SnapshotLeave(Mon m) => syncOffsets.Leave(m.Key);

    public Controller(Application app) {
        this.app = app;
        ui = app.Dispatcher;
        Load();
        audio = new AudioController(ui);
        audio.Configure(Cfg.Audio);
        LoadCorrections();
        panel = new Flyout(this);
        panel.IsVisibleChanged += (_, _) => { if (!panel.IsVisible) panelHidden = DateTime.UtcNow; };

        // Rebuilt each time it opens: the monitors, what is turned off and the appearance change between two openings.
        var menu = new WF.ContextMenuStrip();
        menu.Opening += (_, _) => FillTray(menu);
        menu.Items.Add("Open Daylit", null, (_, _) => ShowPanel());   // never empty: Opening then fills it in
        sleep = new SleepScreensFlow(ui, () => Cfg, ShowSleepWaiting, Notice);
        tray = new WF.NotifyIcon { Icon = Theme.SunIcon(), Text = "Daylit", Visible = true, ContextMenuStrip = menu };
        tray.MouseClick += (_, e) => { if (e.Button == WF.MouseButtons.Left) TogglePanel(); };

        keys = new HotkeyWindow(Hotkey, ToggleDark, InputHotkey, VolumeHotkey, PictureHotkey, SleepHotkey);
        RegisterShortcuts();

        timer.Tick += (_, _) => _ = Tick("timer");
        haCheck.Tick += (_, _) => { haCheck.Stop(); haDecidedAt = Math.Max(haDecidedAt, Secs(DateTime.UtcNow)); _ = Tick("outage check"); };
        warmTimer.Tick += (_, _) => ApplyWarmth();   // started by SyncWarmTimer only while a monitor has warmth
        offWatch.Tick += (_, _) => CheckScreensOff();
        WatchScreensOff(extend: true);   // screens a crashed run left off that are not back yet
        idleWatch.Tick += (_, _) => {
            bool idle = Win.IdleSeconds() >= Cfg.Tuned.IdleSeconds;
            if (wasIdle && !idle) _ = Tick("back from idle");
            if (idle && !wasIdle) recorder.DropAll();   // a hand change pending when the PC went idle did not hold while the user was away
            wasIdle = idle;
        };
        SystemEvents.PowerModeChanged += OnPower;
        SystemEvents.DisplaySettingsChanged += OnDisplays;
        SystemEvents.UserPreferenceChanged += OnPrefs;

        push = new PushClient(ui, () => _ = Tick("push"), () => lastTick, () => TokenGate.Allows(Cfg.HomeAssistant) ? HAClient.Token ?? Cred.Read(Cfg.TokenName) : null,   // null: nothing stored or the address not approved (wait); "": stored but unreadable (push retries on backoff)
                              () => Win.OnBattery, () => PushRule.DaylightLimit(Win.OnBattery, Cfg.Tuned));
        push.HealthChanged += StartTimers;
        push.Recovered += () => { if (quitting) return; PublishAgain(); _ = Tick("push recovered"); };
        StartTimers();
        StartUpdateChecks();
        _ = Tick("start");
        if (Program.ShowSignal is { } sig)
            new Thread(() => { while (sig.WaitOne()) ui.BeginInvoke(ShowPanel); }) { IsBackground = true, Name = "show signal" }.Start();
        if (Source == Source.HomeAssistant && HAClient.Token == null) ui.BeginInvoke(AskToken);
    }

    // MARK: configuration

    void Load() {
        var was = Cfg.HomeAssistant;
        (Cfg, ConfigError) = Config.Load();
        generation++;
        // A removed or changed entity (or another Home Assistant) must not keep its last state alive through an outage.
        var now = Cfg.HomeAssistant;
        if (HaCacheRule.Stale(was?.Url, now?.Url, was?.Cover, now?.Cover)) lastHaPos = null;
        HAClient.Token = Source == Source.HomeAssistant ? Cred.ReadUsable(Cfg.TokenName) : null;
        HAClient.LastError = null;
        haCheck.Stop();         // a check set under the old config; the reload's own tick sets it again if it still applies
        if (HaCacheRule.OutageStale(was?.Url, now?.Url, Source == Source.HomeAssistant)) { haDownSince = null; haLoggedAt = null; lastHaError = null; }
        // Taken over now, while the config still names the server it was saved on (HaCacheRule.LastAuto).
        Settings.LastHaAuto(now?.Url, now?.AutoSwitch);
        TokenQuestion = null;   // the next tick asks again if the new config's address is still not approved
        AutoOn = Settings.Auto;
        lookDark = null; look.Reset();
        // A suggestion worked out under the old config must not be applied under the new one.
        suggestDirty = true; stepCache.Clear(); notNumber.Clear(); suggestEpoch++; Suggestion = null; SuggestError = null;
        foreach (var m in Mons) {
            var before = m.Spec?.HomeAssistant;
            m.Spec = Mon.Match(m.D, Cfg.Monitors); m.LastSet = m.LastTarget = m.Published = null; m.ContrastSet = null; m.FailedProfile = m.FailedPreset = null; m.RestoreFailed = false;
            // The scale means something else with another dimBelow; the old picture factor goes with it (the next write sets the right one).
            Gamma.Restore(m.D); Gamma.Resume(m.D); m.ResetSoft();
            m.WarmWritten = 0; m.WarmFailedAt = null; if (m.WarmStrength == 0) m.WarmDegree = 0;   // warmth goes on again from where the glide was (the next warmth step writes it)
            var after = m.Spec?.HomeAssistant;
            // Another "set" helper, or another Home Assistant: its current value is not a command (HaCacheRule).
            if (HaCacheRule.Stale(was?.Url, now?.Url, before?.Set, after?.Set)) { m.RemoteSeen = null; m.RemoteValue = null; }
            // The old helpers' row must not stand in for the new ones during an outage.
            if (HaCacheRule.Stale(was?.Url, now?.Url, LevelsKey(before), LevelsKey(after))) m.HaLevels = null;
        }
        foreach (var m in Mons) WantCaps(m);
        SyncWarmTimer();
        UpdateFixedKeys(force: true);
        audio?.Configure(Cfg.Audio);
        Log.Write($"config: source {Source}" + (ConfigError != null ? $" — {ConfigError}" : ""));
    }

    /// Default audio devices (AudioDevices.cs); its own events, no part of the tick.
    AudioController? audio;

    void PublishAgain() { foreach (var m in Mons) m.Published = null; }

    static string? LevelsKey(MonitorHa? h) => HaCacheRule.LevelsKey(h?.Day, h?.BlindDown, h?.Night, h?.NightLights);

    /// `askToken: false` for a change that has nothing to do with Home Assistant (the update-check switch in Settings).
    public void Reload(bool askToken = true) {
        Load();
        RefreshUpdateLine();   // checkUpdates turned off hides the line
        panel.Rebuild();
        forcePush = true;   // a reload rebuilds the entity list and resubscribes (StartTimers → SyncPush, once)
        StartTimers();
        _ = Tick("reload");
        if (askToken && Source == Source.HomeAssistant && HAClient.Token == null) AskToken();
    }

    public void OpenConfig() {
        try {
            Directory.CreateDirectory(Config.Dir);
            if (!File.Exists(Config.PathName)) File.WriteAllText(Config.PathName, Config.Starter);
            try { Process.Start(new ProcessStartInfo(Config.PathName) { UseShellExecute = true }); }
            catch { Process.Start(new ProcessStartInfo("notepad.exe", $"\"{Config.PathName}\"") { UseShellExecute = true }); }
        } catch (Exception e) { Log.Write("open config: " + e.Message); }
    }

    /// Check for updates…, Check now: the answer shows in the panel, so it opens.
    public void CheckUpdatesNow() { ShowPanel(); _ = CheckForUpdates(manual: true); }

    public void ShowSettings() { panel.Hide(); SettingsWindow.Open(this); }

    public void AskToken() {
        if (Source != Source.HomeAssistant) return;
        panel.Hide();
        // The address written in the window when it opened: a token pasted here is approved for that one only.
        var opened = TokenGate.Destination(Cfg.HomeAssistant);
        var t = TokenDialog.Ask(Cfg.TokenName, opened?.Shown);
        if (t == null) return;
        if (!Cred.Write(Cfg.TokenName, "homeassistant", t)) {
            Log.Write("token: Credential Manager refused to store it");
            System.Windows.MessageBox.Show("Windows could not save the token in Credential Manager, so Daylit can't use it. Try again with Token… in Settings → Home Assistant.",
                "Daylit", System.Windows.MessageBoxButton.OK, System.Windows.MessageBoxImage.Warning);
            return;
        }
        TokenGate.Trust(opened);
        if (TokenGate.Destination(Cfg.HomeAssistant) == opened) TokenQuestion = null;
        HAClient.Token = t;
        Log.Write("token: saved to Credential Manager");
        forcePush = true;   // a fresh try, also after a socket that waited for approval
        push?.TokenChanged();
        _ = Tick("token");
    }

    /// A token was saved in the Settings window: use it now, and give push a fresh try (also after the old one
    /// was rejected), as the tray's token dialog does. The window approved the address it showed (TokenGate.Trust).
    public void TokenSaved(string token) {
        HAClient.Token = token;
        TokenQuestion = null;
        forcePush = true;
        push?.TokenChanged();
        _ = Tick("token");
    }

    /// "Use" on the token question: this address and token name are approved on this computer.
    public void ApproveTokenDestination() {
        if (tokenHeld is not { } cur) return;   // the destination the question named, not a newer one
        TokenGate.Trust(cur);
        Log.Write($"home assistant: token approved for {cur.Host} on this computer");
        TokenQuestion = null; tokenHeld = null; tokenDismissed = null; tokenDismissedAt = null;
        forcePush = true;
        if (panel.IsVisible) panel.Sync();
        _ = Tick("token approved");
    }

    /// "Not now": nothing is sent; the question comes back in an hour (TokenDestinationRule.SnoozeSeconds).
    public void DismissTokenQuestion() {
        tokenDismissed = tokenHeld; tokenDismissedAt = (DateTime.UtcNow - DateTime.UnixEpoch).TotalSeconds;
        TokenQuestion = null;
        if (panel.IsVisible) panel.Sync();
    }

    /// True while the token may not go to Home Assistant yet: the question for the panel is set (unless "Not now" hid it).
    bool TokenHeld() {
        var ha = Cfg.HomeAssistant;
        if (TokenGate.Destination(ha) is not { } cur || TokenGate.Decide(ha) != TokenDestinationRule.Decision.Ask) { TokenQuestion = null; tokenHeld = null; return false; }
        var remembered = TokenGate.Remembered;
        if (tokenHeld != cur) { tokenHeld = cur; Log.Write(TokenDestinationRule.HeldLine(cur, remembered)); }
        double now = (DateTime.UtcNow - DateTime.UnixEpoch).TotalSeconds;
        TokenQuestion = TokenDestinationRule.ShowQuestion(cur, tokenDismissed, tokenDismissedAt, now) ? TokenDestinationRule.Question(cur, remembered) : null;
        return true;
    }

    public void Quit() => Quit(true);
    /// The installer's quit: an update, not the user leaving (colors are left for the next start to write again).
    public void QuitForUpdate() => Quit(false);

    void Quit(bool userQuit) {
        quitting = true;
        timer.Stop(); idleWatch.Stop(); offWatch.Stop(); warmTimer.Stop(); haCheck.Stop();
        if (push is { } p) { p.HealthChanged -= StartTimers; p.Update(null); push = null; }   // closing must not restart the timers or reopen
        WatchNetwork(false);
        audio?.Dispose();
        SystemEvents.PowerModeChanged -= OnPower;
        SystemEvents.DisplaySettingsChanged -= OnDisplays;
        SystemEvents.UserPreferenceChanged -= OnPrefs;
        keys.Dispose();
        Gamma.RestoreAll();
        // One budget for the whole quit (the installer waits 10 s): screens Daylit turned off come back first, so their colors can
        // be put back too, then every monitor's colors within what is left. What does not fit keeps its record for the next start.
        // The installer's quit (not the tray's) is an update: the next start writes the saved choice again, so the colors stay as they are.
        var by = DateTime.UtcNow.AddSeconds(8);
        ScreenOff.QuitBy = by;   // one deadline for the screens, the colors and the process exit's restore
        try {
            ColorProfiles.Closing = true;
            // Bringing the screens back can block: it runs in a task and the UI keeps pumping meanwhile (the display change it
            // broadcasts reaches our own windows), for at most 4 s and never past the deadline.
            var attach = Task.Run(() => ScreenOff.RestoreAll("quit", waitSeconds: 4));
            if (!PumpUntil(attach, TimeSpan.FromMilliseconds(QuitHelp.WaitMs(4000, by, DateTime.UtcNow)))) Log.Write("display off: screens were still being brought back at quit; colors of those screens are kept for the next launch");
            if (userQuit && DateTime.UtcNow >= by) Log.Write("color: no time left at quit; colors are kept for the next launch");
            else if (userQuit) {
                var named = QuitHelp.LabelsByKey(Mons.Select(m => (m.D.Key, m.Label)));
                var now = Native.ActiveDisplays().Select(d => (D: d, Label: named.TryGetValue(d.Key, out var l) ? l : d.Friendly != "" ? d.Friendly : d.Gdi.Replace(@"\\.\", ""))).ToList();
                foreach (var m in Mons) if (!now.Any(x => x.D.Key == m.D.Key)) now.Add((m.D, m.Label));
                if (DateTime.UtcNow >= by) Log.Write("color: no time left after listing the screens; colors are kept for the next launch");   // the listing can take time too
                else foreach (var left in ColorProfiles.RestoreAtQuit(now, by)) Log.Write($"color: not put back at quit, kept for the next launch: {left}");
            }
        } catch (Exception e) { Log.Write("quit: " + e); }   // nothing here may keep the app from closing
        finally { tray.Visible = false; tray.Dispose(); app.Shutdown(); }
    }

    /// Waits for `t` for at most `max` while the UI thread keeps handling messages. True when it finished.
    bool PumpUntil(Task t, TimeSpan max) {
        if (t.IsCompleted) return true;
        var frame = new System.Windows.Threading.DispatcherFrame();
        Task.WhenAny(t, Task.Delay(max)).ContinueWith(_ => app.Dispatcher.BeginInvoke(() => frame.Continue = false));
        System.Windows.Threading.Dispatcher.PushFrame(frame);
        return t.IsCompleted;
    }

    // MARK: timing

    /// 30 s on mains power, 2 min on battery, 5 min while push updates are connected. Nothing periodic when there
    /// is no automatic source.
    void StartTimers() {
        SyncPush();
        SyncHaCheck();
        if (Source == Source.Off || Paused) {
            if (Paused) recorder.DropAll();   // a change pending before the pause did not hold through it
            timer.Stop(); idleWatch.Stop(); return;
        }
        timer.Interval = TimeSpan.FromSeconds(PushRule.PollInterval(push?.Healthy == true, Win.OnBattery, Cfg.Tuned));
        timer.Start(); idleWatch.Start();
    }

    /// The one check of an outage that does not wait for the poll (slow while push is healthy, or on battery):
    /// when the sun is due to take over, and when unavailable room lights are due to count as off
    /// (HaCacheRule.CheckDelay). It only ticks; the tick applies its own idle, pause and hand-set rules.
    void SyncHaCheck() {
        haCheck.Stop();
        if (quitting || Source != Source.HomeAssistant || Paused) return;
        var now = Secs(DateTime.UtcNow);
        var delay = HaCacheRule.CheckDelay([
            HaCacheRule.FallbackDeadline(haDownSince is { } since ? Secs(since) : null, Cfg.Tuned.HaFallbackSeconds, Cfg.Location != null),
            haLights.Expiry(Cfg.HomeAssistant?.Url, Cfg.HomeAssistant?.Lights)], haDecidedAt, now);
        if (delay is not double wait) return;
        haCheck.Interval = TimeSpan.FromSeconds(Math.Max(0.1, wait));
        haCheck.Start();
    }

    static double Secs(DateTime t) => (t - DateTime.UnixEpoch).TotalSeconds;

    /// The Settings window's live-updates line (PushRule.StatusLine) for what is running now.
    public string PushStatusLine() {
        bool onBattery = SettingsWindow.FixedOnBattery ?? Win.OnBattery;   // snapshots fix it: not this PC's power
        bool paused = SettingsWindow.FixedOnBattery is bool b ? PauseOnBattery && b : Paused;
        return PushRule.StatusLine(Cfg.HomeAssistant?.Push, Source, AutoOn, paused, Mons.Count > 0,
            SettingsWindow.FixedTokenStored ?? Cred.Stored(Cfg.TokenName), SettingsWindow.FixedTokenStored != null || TokenGate.Decide(Cfg.HomeAssistant) != TokenDestinationRule.Decision.Ask,
            push?.Problem != null, push?.Healthy == true, onBattery, Cfg.Tuned.PollSeconds, Cfg.Tuned.BatteryPollSeconds);
    }

    /// Opens or closes the push socket for the current config, source, pause, Automatic and monitors (PushRule.Wanted).
    bool forcePush;
    void SyncPush() {
        if (push == null) return;
        bool force = forcePush; forcePush = false;
        if (!PushRule.Wanted(Cfg.HomeAssistant?.Push, Source, Paused, AutoOn, Mons.Count > 0) || PushRule.SocketUrl(Cfg.HomeAssistant?.Url) is not { } url
            || !TokenGate.Allows(Cfg.HomeAssistant)) {   // a changed address waits for Use in the panel; no token at all means nothing to authenticate with
            push.Update(null);
            WatchNetwork(false);
            return;
        }
        WatchNetwork(true);
        push.Update(new PushClient.Target(url, PushRule.Entities(Cfg), Cfg.HomeAssistant!.Light), force);
    }

    bool watchingNetwork;
    /// Listen to network changes only while push has a target.
    void WatchNetwork(bool on) {
        if (on == watchingNetwork) return;
        watchingNetwork = on;
        if (on) { netKey = NetKey(); NetworkChange.NetworkAddressChanged += OnNetwork; } else NetworkChange.NetworkAddressChanged -= OnNetwork;
    }

    // NetworkChange raises on a thread-pool thread.
    // It also fires for IPv6 privacy-address rotation and the like: only a change in the up interfaces or their IPv4 addresses reconnects.
    string netKey = "";
    void OnNetwork(object? s, EventArgs e) {
        var key = NetKey();
        _ = ui.BeginInvoke(() => { if (key == netKey) return; netKey = key; push?.NetworkChanged(); });
    }

    static string NetKey() {
        try {
            return string.Join(";", NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
                .Select(n => n.Id + "=" + string.Join(",", n.GetIPProperties().UnicastAddresses
                    .Where(a => a.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork).Select(a => a.Address.ToString()).OrderBy(x => x, StringComparer.Ordinal)))
                .OrderBy(x => x, StringComparer.Ordinal));
        } catch { return ""; }
    }

    // SystemEvents may raise on another thread: always hop to the UI thread.
    void OnPower(object? s, PowerModeChangedEventArgs e) => ui.BeginInvoke(() => {
        if (e.Mode == PowerModes.Resume) { displaysSettling = true; settleGen++; Gamma.TopologyChanged(); ForgetHandSet(); push?.ReconnectSoon("wake", 3); SyncHaCheck(); _ = Later(5000, "wake", ForgetContrast); }   // DDC needs a moment after wake
        else if (e.Mode == PowerModes.StatusChange) {   // plugged in / unplugged
            bool was = timer.IsEnabled;
            StartTimers();
            if (Paused && was) Log.Write("battery: paused");
            if (!Paused && !was && Source != Source.Off) { Log.Write("power: resumed"); _ = Tick("on power"); }
            else if (panel.IsVisible) panel.Sync();
        }
    });
    /// From a display change or a wake until the monitors were listed again (ReapplyGamma): the names in use may belong to other
    /// monitors by now, so warmth does nothing in that gap.
    volatile bool displaysSettling;
    int settleGen;   // counts display changes and wakes: only the refresh that started after the newest one ends the gap
    void OnDisplays(object? s, EventArgs e) => ui.BeginInvoke(() => { displaysSettling = true; settleGen++; Gamma.TopologyChanged(); WatchScreensOff(extend: true); _ = Later(1500, "displays changed", ForgetContrast); });
    /// The configured contrast is written again on the next tick. Called when the delayed tick after a
    /// display change or wake runs, so a tick in between can't use up the write before DDC is ready.
    void ForgetContrast() { foreach (var m in Mons) { m.ContrastSet = null; m.FailedProfile = m.FailedPreset = null; m.RestoreFailed = false; m.ResetCaps(); } _ = ReapplyGamma(); }
    (double Value, DateTime At)? lastHaElev;   // the sun's elevation from Home Assistant, for warmth with no location configured
    DateTime lastWarmAt = DateTime.UtcNow;
    /// The sun's elevation for warmth (Warmth.Elevation): from the configured location (the same sun as the brightness), else from
    /// Home Assistant's last real sun reading if it is less than an hour old. null = no signal: the warmth stays where it is.
    double? WarmElevation() =>
        Warmth.Elevation(Cfg.Location is { } l ? Sun.Elevation(DateTimeOffset.UtcNow, l.Latitude, l.Longitude) : null,
                         lastHaElev?.Value, lastHaElev is { } h ? (DateTime.UtcNow - h.At).TotalSeconds : null);

    /// A monitor's ramp can take warmth: not in HDR (gamma ramps do nothing there) and not in Duplicate mode, where two monitors
    /// share one screen name and so one ramp (a tint would reach the one that opted out).
    static bool CanWarm(Mon m) => !m.D.Hdr && !m.D.SharedGdi;
    static bool Warm(Mon m) => m.WarmDegree > 0 || !Gamma.IsNeutral(Gamma.Tint(m.D));
    /// The warmth timer runs only while a monitor has warmth set or still holds some: no wake-ups with warmth off everywhere.
    void SyncWarmTimer() {
        bool need = Mons.Any(m => (m.WarmStrength > 0 && CanWarm(m)) || Warm(m));   // HDR or Duplicate only: nothing to do, no wake-ups
        if (need && !warmTimer.IsEnabled) warmTimer.Start(); else if (!need && warmTimer.IsEnabled) warmTimer.Stop();
    }

    /// Evening warmth (Warmth): each monitor with `warmth` set glides toward the amount the sun's elevation gives, and the gamma ramp is
    /// written with the dim factor in force (Gamma has one owner of the ramp). A monitor with warmth off is never touched; one in HDR
    /// or in Duplicate mode gets none and is put back. `seconds` sets how far the glide may move (0 after a display change or
    /// wake: the ramp is written where the glide was). The HDR state is the one the last display check saw.
    void ApplyWarmth(double? seconds = null) {
        SyncWarmTimer();
        if (!warmTimer.IsEnabled || displaysSettling) return;
        var now = DateTime.UtcNow;
        double dt = seconds ?? Math.Min(10, Math.Max(0, (now - lastWarmAt).TotalSeconds));
        lastWarmAt = now;
        double? elev = Mons.Any(m => m.WarmStrength > 0 && CanWarm(m)) ? WarmElevation() : null;
        foreach (var m in Mons) {
            bool wasWarm = Warm(m);
            if (m.WarmStrength == 0 && !wasWarm) continue;   // off: never touched
            if (!CanWarm(m)) {
                if (wasWarm) {
                    if (!Gamma.IsNeutral(Gamma.Tint(m.D))) Gamma.SetTint(m.D, Gamma.Neutral);
                    m.WarmDegree = 0; m.WarmWritten = 0;
                    Log.Write($"display: {m.Label} is in {(m.D.Hdr ? "HDR" : "Duplicate mode")}, so evening warmth is off for it");
                }
                continue;
            }
            // First look at the ramp: a colour profile that was just set, or another program, may have replaced it, and a step
            // written over that would make the old ramp the one that comes back.
            // A colour profile write under way may change the ramp any moment: nothing is written over it until it is done.
            if (m.ColorWriting) continue;
            bool verified = !Gamma.Installed(m.D) || Gamma.Verify(m.D, now - m.ColorChangedAt < TimeSpan.FromSeconds(60));
            double target = m.WarmStrength == 0 ? 0
                : elev is double e ? Warmth.Degree(m.WarmStrength, Warmth.Amount(e, m.WarmNightOnly))
                : m.WarmDegree;
            double next = Warmth.Step(m.WarmDegree, target, dt);
            m.WarmDegree = next;
            // Written when it moved enough, and again when the ramp is no longer held (a display change, a wake, a refused re-apply).
            if (!Warmth.ShouldWrite(next, m.WarmWritten, Gamma.Installed(m.D), Gamma.TintHeld(m.D), Gamma.Eased(m.D))) continue;
            if (!verified) continue;   // only over a ramp that was just read back as Daylit's own
            if (!Warmth.RetryDue(m.WarmFailedAt is DateTime f ? (f - DateTime.UnixEpoch).TotalSeconds : null, (now - DateTime.UnixEpoch).TotalSeconds)) continue;
            var put = Gamma.SetTint(m.D, next > 0 ? Warmth.Factors(next) : Gamma.Neutral);
            if (put == Gamma.Put.Ok) {
                m.WarmWritten = next;
                m.WarmFailedAt = Gamma.Eased(m.D) ? now : null;   // took less than asked: what is installed is not recorded as the asked degree, it is asked again in a minute
                continue;
            }
            // Refused: the ramp is what it was (or the display is back to its own): the record says so, and it is tried again in a
            // minute, so a sunrise still clears a warmth that stayed on.
            if (m.WarmFailedAt == null) Log.Write($"display: {m.Label} did not take evening warmth ({put}); trying again every minute");
            m.WarmFailedAt = now;
            if (Gamma.IsNeutral(Gamma.Tint(m.D))) m.WarmWritten = 0;
        }
        SyncWarmTimer();
    }
    /// A wake or display change may have reset the gamma ramps, or moved the DISPLAYn names: enumerate first (which also
    /// says what is in HDR), then put the dimming back on the same device paths only, and bring the monitors up to date with that
    /// enumeration before warmth looks at them (the list from the last tick can be a display behind).
    async Task ReapplyGamma() {
        int gen = settleGen, gammaGen = Gamma.Generation;
        try {
            var found = await Task.Run(Native.ActiveDisplays);
            var ext = found.Where(d => !d.Internal).ToList();
            Gamma.Reapply(ext);
            RefreshDisplays(found);
        } finally { if (gen == settleGen) { displaysSettling = false; Gamma.Settled(gammaGen); } }
        foreach (var m in Mons) m.WarmFailedAt = null;   // a display change or wake: another go
        if (!displaysSettling) ApplyWarmth(seconds: 0);
    }
    void OnPrefs(object? s, UserPreferenceChangedEventArgs e) => ui.BeginInvoke(() => {
        if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color or UserPreferenceCategory.VisualStyle) {
            tray.Icon = TrayIcon();
            panel.ApplyTheme();
            // A color profile or preset that follows light / dark mode switches now, also with no source (no timer then).
            if (Mons.Any(m => m.Spec?.ColorByAppearance == true)) _ = Later(600, "appearance changed");   // the registry settles just after the event
        }
    });
    async Task Later(int ms, string why, Action? first = null) { await Task.Delay(ms); first?.Invoke(); await Tick(why); }

    // After wake or idle the monitor may have been changed elsewhere: its reading is not a hand-set level.
    // A distance set by hand here is kept.
    void ForgetHandSet() { foreach (var m in Mons) m.LastSet = null; }

    /// Back to the automatic level now (the "manual" note in the panel).
    public void Resume(Mon m) {
        m.LastSet = null; m.Offset = null; m.OffsetSun = null; m.OffsetAt = null; m.Manual = false;
        recorder.Drop(m.Key);   // a change waiting to become a suggestion sample ends here too
        Log.Write($"resume: {m.Label} back to automatic");
        _ = Tick("resume");
    }

    // MARK: panel, keys, sliders

    void TogglePanel() {
        if (panel.IsVisible) { panel.Hide(); return; }
        if ((DateTime.UtcNow - panelHidden).TotalMilliseconds < 300) return;   // this click just closed it
        ShowPanel();
    }
    void ShowPanel() { panel.ShowAtTray(); _ = Tick("panel"); }

    /// Ctrl+Alt+PageUp/PageDown: change the monitor holding the focused window. Shift = steps of 1.
    void Hotkey(bool up, bool fine) {
        var gdi = Win.ForegroundScreen();
        var m = Mons.FirstOrDefault(x => x.Usable && x.D.Gdi == gdi) ?? Mons.FirstOrDefault(x => x.On);
        if (m == null) { _ = Tick("hotkey"); return; }   // nothing read yet (e.g. DDC was slow at start): read now
        int v = Math.Clamp((m.Cur ?? 50) + (up ? 1 : -1) * (fine ? 1 : 6), 0, 100);   // 50: a monitor that doesn't report its level
        UserSet(m, v, byKey: true);
        panel.Sync();
        osd.Flash(m.Label, v, m.D.Gdi);
    }

    /// Asks the monitor for its capabilities string (inputs, volume; see Mon.EnsureCaps).
    void WantCaps(Mon m) => m.EnsureCaps(() => { UpdateFixedKeys(); if (panel?.IsVisible == true) panel.Sync(); }, () => Mons.Contains(m));

    /// One monitor's own menu items (turn off, inputs), under its name.
    /// `Keys`: the global shortcut that does the same thing, shown beside the item (display only), or null.
    public sealed record MonitorMenu(string Name, List<(string Text, Action Run, string? Keys)> Items);

    /// What the tray and gear menus list for the monitors. `Flat`: exactly one monitor is connected, so its items stand on their own;
    /// otherwise each monitor with an item has a submenu named after it (and a place number when two have the same name).
    /// `TurnOn`: "Turn on <name>" for each screen Daylit holds off, and "Sleep screens" when no monitor's own item does, always at the top level.
    public sealed record MonitorMenus(List<MonitorMenu> Monitors, bool Flat, List<(string Text, Action Run, string? Keys)> TurnOn);

    public MonitorMenus GetMonitorMenus() {
        var off = ScreenOff.Off;
        var offKeys = off.Select(e => e.Key).ToList();
        var active = ScreenOff.Active(lastFound);
        var labels = InputRule.MenuLabels(Mons.Select(m => m.Label).ToList());
        var groups = new List<MonitorMenu>();
        bool sleepShown = false;
        // A shortcut is shown only on the item it acts on. Turn-off and input act on one monitor each: the one with the active window.
        var gdi = Win.ForegroundScreen();
        var candidates = Enumerable.Range(0, Mons.Count).Where(i => DisplayOff.Action(Mons[i].Key, Mons[i].D.Internal, active, offKeys) == TurnOffAction.TurnOff).ToList();
        int? focusedMon = Enumerable.Range(0, Mons.Count).Select(i => (int?)i).FirstOrDefault(i => Mons[i!.Value].D.Gdi == gdi);
        var target = TurnOffTargetNow(off);
        var powerTarget = ShortcutList.PowerTarget(off.Count, candidates, focusedMon, target.Shown, target.Held);
        var inputMon = InputHotkeyMonitor();
        var sleepKeys = LiveKeys(FixedShortcut.Sleep);
        for (int n = 0; n < Mons.Count; n++) {
            var m = Mons[n];
            var items = new List<(string Text, Action Run, string? Keys)>();
            // Turn off (keep USB) for a monitor that may be turned off now (DisplayOff.Problem); every action checks again.
            // The last screen that shows a picture is slept instead (DisplayOff.Action): its item says so.
            var act = DisplayOff.Action(m.Key, m.D.Internal, active, offKeys);
            if (act == TurnOffAction.TurnOff) items.Add(("Turn off (keep USB)", () => TurnOffPicture(m.Key, m.Label), powerTarget == n ? LiveKeys(FixedShortcut.TurnOff) : null));
            else if (act == TurnOffAction.SleepScreens) { sleepShown = true; items.Add(SleepItem(sleepKeys)); }
            int? sent = inputMon == m ? InputRule.Target(m.Spec?.SwitchToNumber, m.Inputs) : null;
            foreach (var c in m.Inputs) { var value = c.Value; items.Add(($"Switch to {c.Name}", () => SwitchInput(m, value), sent == value ? LiveKeys(FixedShortcut.SwitchInput) : null)); }
            if (items.Count > 0) groups.Add(new MonitorMenu(labels[n], items));
        }
        var turnOn = off.Select((e, n) => ($"Turn on {e.Name}", (Action)(() => TurnOnPicture(e.Key)), powerTarget == -n - 1 ? LiveKeys(FixedShortcut.TurnOff) : null)).ToList();
        if (!sleepShown) turnOn.Add(SleepItem(sleepKeys));   // once, at the top level, when no monitor's own item sleeps
        return new MonitorMenus(groups, InputRule.MenuIsFlat(Mons.Count + off.Count), turnOn);   // a screen held off is still a screen
    }

    /// The tray menu: Open Daylit; the monitors' items; light and dark mode; Settings…, Keyboard shortcuts…, Check for updates…; Quit.
    /// The same order as the gear menu. What is set once (pause on battery, open at sign-in, the token, the config file) is in Settings.
    void FillTray(WF.ContextMenuStrip menu) {
        foreach (var old in menu.Items.Cast<WF.ToolStripItem>().ToList()) old.Dispose();   // a copy: disposing an item takes it out of the list
        menu.Items.Clear();
        WF.ToolStripMenuItem Item(string text, Action run, string? keys = null) => new(text, null, (_, _) => run()) { ShortcutKeyDisplayString = keys };   // display only: the global hotkey does the work
        menu.Items.Add(Item("Open Daylit", ShowPanel));
        menu.Items.Add(new WF.ToolStripSeparator());
        var mm = GetMonitorMenus();
        int before = menu.Items.Count;
        if (mm.Flat) { foreach (var g in mm.Monitors) foreach (var (text, run, keys) in g.Items) menu.Items.Add(Item(text, run, keys)); }
        else {
            foreach (var g in mm.Monitors) {
                var sub = new WF.ToolStripMenuItem(g.Name);
                foreach (var (text, run, keys) in g.Items) sub.DropDownItems.Add(Item(text, run, keys));
                menu.Items.Add(sub);
            }
        }
        foreach (var (text, run, keys) in mm.TurnOn) menu.Items.Add(Item(text, run, keys));
        if (menu.Items.Count > before) menu.Items.Add(new WF.ToolStripSeparator());
        menu.Items.Add(Item(Theme.Dark ? "Switch to light mode" : "Switch to dark mode", ToggleDark, ThemeKeyOk ? Settings.ThemeKey.ToString() : null));
        var look = Item("Light or dark mode from daylight", () => SetLook(!Settings.AutoLook));
        look.Checked = Settings.AutoLook; look.Enabled = Source != Source.Off;
        menu.Items.Add(look);
        menu.Items.Add(new WF.ToolStripSeparator());
        menu.Items.Add(Item("Settings…", ShowSettings));
        menu.Items.Add(Item("Keyboard shortcuts…", EditShortcuts));
        menu.Items.Add(Item("Check for updates…", CheckUpdatesNow));
        menu.Items.Add(new WF.ToolStripSeparator());
        menu.Items.Add(Item("Quit", Quit));
    }

    /// Sends the monitor to `value` over DDC, only when it is one of its choices. Off the UI thread: DDC is slow. The
    /// write finds the monitor again by its device path inside the DDC lock (Ddc.SetInput), so a screen name that moved
    /// to another monitor since the click, or one that is gone or shares its name, gets nothing.
    public void SwitchInput(Mon m, int value) {
        if (m.Inputs.FirstOrDefault(c => c.Value == value) is not { Name: { } name }) return;
        var key = m.Key; var label = m.Label; var gdi = m.D.Gdi;
        var ui = SynchronizationContext.Current;
        _ = Task.Run(() => {
            bool ok; try { ok = Ddc.SetInput(key, value); } catch { ok = false; }
            Log.Write(ok ? $"input: {label} switched to {name} ({value})" : $"input: {label} did not take {name} ({value}), or it is not the same single monitor any more");
            if (!ok) Tell(ui, () => SharesScreen(gdi) ? ActionFeedback.DuplicateScreen(label) : ActionFeedback.InputFailed(label, name));
        });
    }

    /// True when some monitor has an input it may be sent to (`inputs` and `switchTo` in its config): the input hotkey has work.
    public bool InputSwitchingSetUp => Mons.Any(x => InputRule.Target(x.Spec?.SwitchToNumber, x.Inputs) != null);

    /// The monitor the input hotkey acts on: the one with the active window if it has a target, else the first that has one.
    Mon? InputHotkeyMonitor() {
        int? Target(Mon x) => InputRule.Target(x.Spec?.SwitchToNumber, x.Inputs);
        var gdi = Win.ForegroundScreen();
        return Mons.FirstOrDefault(x => x.D.Gdi == gdi && Target(x) != null) ?? Mons.FirstOrDefault(x => Target(x) != null);
    }

    /// The input hotkey: the monitor with the active window (else the first with a target) goes to its `switchTo`.
    void InputHotkey() {
        var m = InputHotkeyMonitor();
        if (m != null && InputRule.Target(m.Spec?.SwitchToNumber, m.Inputs) is int v) SwitchInput(m, v);
    }

    // MARK: volume

    /// The speaker slider (and the volume keys): sent in the background, newest value first, a few per second at most
    /// (Mon.WriteVolumeSoon). A write the monitor refuses leaves the slider at the volume it last confirmed.
    public void UserVolume(Mon m, int v) {
        if (m.Volume == null) return;
        m.WriteVolumeSoon(Math.Clamp(v, 0, 100), ok => {
            if (panel.IsVisible) panel.Sync();
            // Once per run of failures (a held key would repeat it); a write that works re-arms it.
            if (ok) return;
            var text = SharesScreen(m.D.Gdi) ? ActionFeedback.DuplicateScreen(m.Label) : ActionFeedback.VolumeFailed(m.Label);
            // Not again on top of a message still being read (a held key fails on every press).
            double? since = volumeToldAt.TryGetValue(m.Key, out var at) ? (DateTime.UtcNow - at).TotalSeconds : null;
            if (!ActionFeedback.CanTellAgain(since, text)) return;
            volumeToldAt[m.Key] = DateTime.UtcNow;
            osd.Message(text, m.D.Gdi);
        });
    }

    readonly Dictionary<string, DateTime> volumeToldAt = [];   // monitor -> when its volume failure was last shown

    /// True when another display shares this screen (Duplicate mode): Daylit sends such a monitor nothing (Ddc.WithIdentity).
    bool SharesScreen(string gdi) => lastFound.Count(x => x.Gdi == gdi) > 1;

    /// Says what `text` returns on the indicator, on the UI thread (`ui`: its context, null when there is none).
    void Tell(SynchronizationContext? ui, Func<string> text) {
        if (ui != null) ui.Post(_ => osd.Message(text(), ""), null); else osd.Message(text(), "");
    }

    /// Ctrl+Alt+→ / ←: the volume of the monitor with the active window (else the first with a volume), one step.
    void VolumeHotkey(bool up) {
        var gdi = Win.ForegroundScreen();
        var m = Mons.FirstOrDefault(x => x.D.Gdi == gdi && x.Volume != null) ?? Mons.FirstOrDefault(x => x.Volume != null);
        if (m?.Volume is not int confirmed) return;
        UserVolume(m, VolumeRule.Pressed(m.VolumeAsked ?? confirmed, up));
        if (panel.IsVisible) panel.Sync();
    }

    // MARK: turning a picture off (USB kept on)

    /// The last enumeration of the displays (internal ones too): what the menus offer. Every action checks again.
    List<Display> lastFound = [];
    public IReadOnlyList<Display> LastFound => lastFound;
    bool pictureBusy;

    /// Sleep Screens (SleepScreens.cs): waits sleepScreens.delay seconds, then puts every screen to sleep; choosing it during the
    /// wait cancels it. Windows wakes the screens on a mouse move or key.
    public void SleepScreens() { if (sleep?.Request() is { Kind: SleepKind.Failed } f) Notice(f.Why!); }
    /// The menu item: Sleep screens, or Cancel Sleep screens during the wait. Each does only what its title says, also when the
    /// menu stays open past the end of the wait.
    (string, Action, string?) SleepItem(string? keys) => sleep?.Waiting == true ? ("Cancel Sleep screens", () => sleep.Cancel(), keys)
        : ("Sleep screens", () => { if (sleep?.Request(cancelIfWaiting: false) is { Kind: SleepKind.Failed } f) Notice(f.Why!); }, keys);
    SleepScreensFlow? sleep;
    /// The tray's moon during the wait, the sun otherwise.
    void ShowSleepWaiting(bool on) {
        if (tray == null) return;
        tray.Icon = TrayIcon();
        if (on) tray.Text = "Daylit · the screens go to sleep soon; choose Sleep screens again to cancel";
    }
    System.Drawing.Icon TrayIcon() => sleep?.Waiting == true ? Theme.SleepIcon() : Theme.SunIcon();
    void SleepHotkey() => SleepScreens();

    /// One short line for the user where a menu click or a key has no other place to say it.
    void Notice(string text) { try { tray?.ShowBalloonTip(5000, "Daylit", text, WF.ToolTipIcon.Info); } catch { } }

    /// Where `turnOffTarget` points now: the connected monitor it names (`Shown`, an index into `Mons`), or the screen Daylit holds
    /// off under that name (`Held`, an index into `off`), and the name to show for it. All null without a target or when it is not
    /// connected, so the Turn off key then acts as it always did.
    public (int? Shown, int? Held, string? Name) TurnOffTargetNow(IReadOnlyList<DisplayOffEntry> off) {
        var t = Cfg.TurnOffTarget?.Trim();
        if (string.IsNullOrEmpty(t)) return (null, null, null);
        var entries = Cfg.Monitors ?? [];
        var own = entries.FirstOrDefault(m => string.Equals(m.Match?.Trim(), t, StringComparison.OrdinalIgnoreCase));
        var others = entries.Select(m => m.Match).ToList();
        var shown = TurnOffTarget.Index(t, own?.Label, others, Mons.Select(m => m.D.Friendly).ToList());
        var held = TurnOffTarget.Index(t, own?.Label, others, off.Select(e => e.Name).ToList());
        return (shown, held, shown is int s ? Mons[s].Label : held is int h ? off[h].Name : null);
    }

    /// Ctrl+Alt+O: with a chosen `turnOffTarget` it toggles that screen alone; otherwise (and when the chosen screen is not
    /// connected) it brings back every screen Daylit turned off, and with none off turns off the one with the active window.
    void PictureHotkey() {
        var off = ScreenOff.Off;
        var t = TurnOffTargetNow(off);
        var act = ShortcutList.KeyActionFor(off.Count, t.Shown, t.Held);
        if (act.Kind == ShortcutList.KeyKind.Restore) { var key = off[act.Index].Key; RunPicture("turn on", off[act.Index].Name, true, () => ScreenOff.TurnOn(key) ? null : ""); return; }
        if (act.Kind == ShortcutList.KeyKind.TurnOff) { var m = Mons[act.Index]; TurnOffPicture(m.Key, m.Label); return; }
        if (act.Kind == ShortcutList.KeyKind.RestoreAll) { RunPicture("turn on", "The screen", true, () => ScreenOff.RestoreAll("shortcut") == 0 ? null : ""); return; }
        var gdi = Win.ForegroundScreen();
        var here = lastFound.Where(x => x.Gdi == gdi).ToList();
        if (here.Count != 1) { Log.Write("display off: the active window's screen is not a single display; nothing turned off"); osd.Message(ActionFeedback.ScreenUnclear, ""); return; }
        var d = here[0];
        TurnOffPicture(d.Key, Mons.FirstOrDefault(x => x.Key == d.Key)?.Label ?? (d.Friendly != "" ? d.Friendly : d.Gdi));
    }

    /// Turns the picture off; for the last screen that shows a picture it puts the screens to sleep instead and says so.
    public void TurnOffPicture(string key, string name) {
        var off = ScreenOff.Off.Select(e => e.Key).ToList();
        var d = lastFound.FirstOrDefault(x => x.Key == key);
        if (d != null && DisplayOff.Action(key, d.Internal, ScreenOff.Active(lastFound), off) == TurnOffAction.SleepScreens) {
            var r = sleep!.Request(cancelIfWaiting: false);
            if (r.Kind == SleepKind.Failed) Notice(r.Why!);
            else {
                Log.Write($"display off: {name} is the only screen left; the screens go to sleep instead");
                Notice(r.Kind == SleepKind.Waiting ? SleepScreensRule.SleepsInsteadText(r.Seconds) : DisplayOff.SleptInsteadText);
            }
            return;
        }
        RunPicture("turn off", name, false, () => ScreenOff.TurnOff(key, name));
    }
    public void TurnOnPicture(string key) =>
        RunPicture("turn on", ScreenOff.Off.FirstOrDefault(e => e.Key == key)?.Name ?? "The screen", true, () => ScreenOff.TurnOn(key) ? null : "");

    /// One display change at a time, off the UI thread (it is slow and broadcasts to every window); then the monitor
    /// list is read again. A request while one runs is dropped, not queued: the keys must not stack up changes.
    /// `op` returns null when it worked, else why not (empty: no reason known); the user is told in a sentence.
    async void RunPicture(string what, string name, bool turningOn, Func<string?> op) {
        if (pictureBusy) { Log.Write($"display off: a change is under way; {what} ignored"); return; }
        pictureBusy = true;
        string? failed = null; bool bad = false;
        try { failed = await Task.Run(op); bad = failed != null; } catch (Exception e) { Log.Write($"display off: {what}: {e.Message}"); bad = true; }
        finally { pictureBusy = false; }
        if (bad) osd.Message(ActionFeedback.PictureFailed(turningOn, name, failed), "");
        UpdateFixedKeys();
        WatchScreensOff(extend: true);
        _ = Tick("display off");
    }

    /// After every enumeration (`seenAt`: when it was taken): ScreenOff notes which screens on its list show and clears
    /// the ones that settled as active; when nothing shows a desktop any more everything comes back at once; screens
    /// Daylit wants back that do not show yet are attached again (a dock that shows up after start, a detach that
    /// completed after a Turn on). The monitor list shrinking because a screen was turned off is not an unplug for
    /// ScreenOff: only this decides what is still off.
    async Task AfterDisplays(List<Display> found, DateTime seenAt) {
        if (ScreenOff.IsEmpty || pictureBusy) { WatchScreensOff(); return; }
        ScreenOff.Observe(found.Select(d => d.Key).ToList(), seenAt);
        bool all = DisplayOff.MustRestoreNow(ScreenOff.Active(found).Count, ScreenOff.Off.Count);
        if (all || ScreenOff.AnyWanted) {
            if (all) Log.Write("display off: no screen shows a desktop; bringing back every screen Daylit turned off");
            pictureBusy = true;
            try { await Task.Run(() => { if (all) ScreenOff.RestoreAll("no other screen"); else ScreenOff.RetryWanted(); }); } finally { pictureBusy = false; }
        }
        UpdateFixedKeys();
        WatchScreensOff();
    }

    /// While something on the off list is not settled (a screen wanted back, a change of ours less than 30 s old, a
    /// screen seen back once), the displays are read again every 10 s, for 2 minutes after a display change, a start
    /// or a change of ours; after that, display changes and ticks.
    readonly DispatcherTimer offWatch = new() { Interval = TimeSpan.FromSeconds(10) };
    DateTime offWatchUntil;
    void WatchScreensOff(bool extend = false) {
        if (extend) offWatchUntil = DateTime.UtcNow.AddMinutes(2);
        if (ScreenOff.NeedsWatching && DateTime.UtcNow < offWatchUntil) offWatch.Start(); else offWatch.Stop();
    }
    async void CheckScreensOff() {
        if (pictureBusy || busy) return;   // a change, or a tick that reads them itself
        try {
            var seenAt = DateTime.UtcNow;
            var found = await Task.Run(Native.ActiveDisplays);
            await AfterDisplays(found, seenAt);
        } catch (Exception e) { Log.Write("display off: " + e.Message); }
    }

    // MARK: fixed hotkeys

    enum KeyState { Off, On, Taken }
    readonly KeyState[] fixedKeys = new KeyState[11];   // by HotkeyWindow id
    bool editingShortcuts;
    /// The fixed hotkeys (not in the shortcuts dialog), each registered only while it has something to act on and
    /// released otherwise, so none takes a combination from another app for nothing: switch input (id 6) while some
    /// monitor has a `switchTo` it may be sent to, volume up and down (7, 8) while some monitor has a volume, the
    /// picture key (9) while a screen is off or could be, the sleep key (10) always. A combination another app owns is logged once and tried
    /// again only on `force` (start, config reload, a display change, the shortcuts dialog closing). Not while the
    /// shortcuts dialog is open: every hotkey is released then so pressing one records it.
    void UpdateFixedKeys(bool force = false) {
        if (editingShortcuts || keys is null) return;
        bool volume = Mons.Any(x => x.Volume != null);
        Fixed(6, Shortcut.InputKey, "switch input", Mons.Any(x => InputRule.Target(x.Spec?.SwitchToNumber, x.Inputs) != null), force);
        Fixed(7, Shortcut.VolumeUpKey, "volume up", volume, force, repeat: true);
        Fixed(8, Shortcut.VolumeDownKey, "volume down", volume, force, repeat: true);
        // The last screen that shows a picture is slept instead of turned off, so the key still has something to do there.
        Fixed(9, Shortcut.PictureKey, "turn a picture off or on", ScreenOff.AnyOff || ScreenOff.Active(lastFound).Count >= 1, force);
        Fixed(10, Shortcut.SleepKey, "put the screens to sleep", true, force);   // always possible
    }
    void Fixed(int id, Shortcut s, string what, bool want, bool force, bool repeat = false) {
        if (want == (fixedKeys[id] != KeyState.Off) && !force) return;
        var before = fixedKeys[id];
        keys.UnregisterFixed(id); fixedKeys[id] = KeyState.Off;
        if (!want) return;
        if (keys.RegisterFixed(id, s, repeat)) fixedKeys[id] = KeyState.On;
        else {
            fixedKeys[id] = KeyState.Taken;
            var mine = s == Settings.Up || s == Settings.Down ? "your brightness shortcut" : s == Settings.ThemeKey ? "your light/dark shortcut" : null;
            if (before != KeyState.Taken) Log.Write($"hotkeys: {s} ({what}) is " + (mine != null ? $"used by {mine}" : "taken by another app"));
        }
    }

    /// A fixed shortcut as the menus show it, only while it is registered (a key another app took, or with nothing to act on, is not shown).
    string? LiveKeys(FixedShortcut s) {
        int id = s switch { FixedShortcut.SwitchInput => 6, FixedShortcut.VolumeUp => 7, FixedShortcut.VolumeDown => 8, FixedShortcut.TurnOff => 9, FixedShortcut.Sleep => 10, _ => 0 };
        return id != 0 && fixedKeys[id] == KeyState.On ? Shortcut.Of(s).ToString() : null;
    }

    void RegisterShortcuts() {
        // Registered apart, so a taken light/dark combination never stops the brightness ones.
        HotkeysOk = keys.Register(Settings.Up, Settings.Down);
        ThemeKeyOk = keys.RegisterTheme(Settings.ThemeKey);
        Log.Write($"hotkeys: {Shortcut.Pair(Settings.Up, Settings.Down)}" + (HotkeysOk ? "" : " are taken by another app"));
        if (!ThemeKeyOk) Log.Write($"hotkeys: {Settings.ThemeKey} (light/dark) is taken by another app");
        UpdateFixedKeys(force: true);
    }

    /// The gear and tray menus' Keyboard shortcuts…: the Keyboard shortcuts page of Settings.
    public void EditShortcuts() { panel.Hide(); SettingsWindow.Open(this, "shortcuts"); }

    /// A shortcut box in Settings has the focus: every hotkey is released, so pressing the current keys records them instead of firing.
    public void BeginShortcutEdit() {
        if (keys is null) return;
        editingShortcuts = true;
        keys.Unregister();
    }
    /// The box lost the focus (or the window closed): the saved hotkeys are registered again.
    public void EndShortcutEdit() {
        if (keys is null) return;
        editingShortcuts = false;
        RegisterShortcuts();
    }

    /// Tries new brightness and light/dark shortcuts and saves them at once. Returns what is wrong (a clash with another shortcut, or a
    /// combination another app or Windows owns), null when saved; nothing changes on a failure. Leaves every hotkey released, as
    /// BeginShortcutEdit did, so the box keeps recording.
    public string? ApplyShortcuts(Shortcut up, Shortcut down, Shortcut theme) {
        if (keys is null) return null;
        var fixedKeys = new[] { Shortcut.InputKey, Shortcut.VolumeUpKey, Shortcut.VolumeDownKey, Shortcut.PictureKey, Shortcut.SleepKey };
        string[] names = ["Brighter", "Dimmer", "Light / dark mode", $"Switch input ({Shortcut.InputKey}, fixed)",
                          $"Volume up ({Shortcut.VolumeUpKey}, fixed)", $"Volume down ({Shortcut.VolumeDownKey}, fixed)", $"Picture off / on ({Shortcut.PictureKey}, fixed)", $"Sleep screens ({Shortcut.SleepKey}, fixed)"];
        var clash = ShortcutRule.Clash(new[] { up, down, theme }.Concat(fixedKeys).Select(s => (s.Mods, s.Vk)).ToList());
        if (clash is { } c) return $"{names[c.Item1]} and {names[c.Item2]} need different combinations.";
        bool brightnessOk = keys.Register(up, down);
        bool themeOk = keys.RegisterTheme(theme);
        keys.Unregister();
        if (!brightnessOk || !themeOk) {
            var taken = !brightnessOk && !themeOk ? "brightness and light/dark" : !brightnessOk ? "brightness" : "light/dark";
            return $"The {taken} shortcut is taken by another app or by Windows. Try another.";
        }
        Settings.Up = up; Settings.Down = down; Settings.ThemeKey = theme;
        return null;
    }

    public void UserSet(Mon m, int v, bool byKey = false) {
        m.Cur = v; m.ByKey = byKey; m.UserTouched = DateTime.UtcNow; m.Touched = true; m.WriteSoon(v, SliderReverted);
        if (!Settings.SyncMonitors || Mons.Count < 2) return;
        // Sync: the other monitors follow with the offsets captured when sync was switched on.
        AdoptSync();
        var follow = syncOffsets.Follow(m.Key, v, Mons.Select(x => x.Key));
        foreach (var o in Mons)
            if (o != m && o.Usable && follow.TryGetValue(o.Key, out var lv) && o.Cur != lv) { o.Cur = lv; o.ByKey = byKey; o.Touched = true; o.WriteSoon(lv, SliderReverted); }
        panel.Sync();
    }

    /// A refused slider write on a write-only monitor put its level back (Mon.WriteSoon): show it.
    void SliderReverted() { if (panel.IsVisible) panel.Sync(); }

    SyncOffsets syncOffsets = Settings.SyncOffsets;
    /// Hand-set state kept across restarts, so a restart doesn't jump the monitors to the automatic target.
    readonly SavedHolds holds = Settings.Holds;
    static double Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
    static int LevelOf(Mon m) => m.Cur ?? 50;
    void AdoptSync() {
        if (syncOffsets.Adopt(Mons.Where(x => x.Usable).Select(x => (x.Key, LevelOf(x))).ToList())) Settings.SyncOffsets = syncOffsets;
    }

    public bool IsLinked(Mon m) => Settings.SyncMonitors && Mons.Count > 1 && syncOffsets.IsMember(m.Key);
    /// Linked, and every usable monitor is in the group (false while some were taken out).
    public bool SyncAll => Settings.SyncMonitors && syncOffsets.Members(Mons.Select(x => x.Key)) >= Mons.Count(x => x.Usable);

    /// With three or more monitors: takes one out of the group or puts it back. A group of one is off.
    public void ToggleMember(Mon m) {
        if (!Settings.SyncMonitors) return;
        if (syncOffsets.IsMember(m.Key)) {
            syncOffsets.Leave(m.Key);
            Log.Write($"sync: {m.Label} left the group");
            if (syncOffsets.Members(Mons.Select(x => x.Key)) < 2) { SetSync(false); return; }
        } else {
            syncOffsets.Join(m.Key, Mons.Where(x => x.Usable).Select(x => (x.Key, LevelOf(x))).ToList());
            Log.Write($"sync: {m.Label} joined at {syncOffsets.Offsets.GetValueOrDefault(m.Key)}");
        }
        Settings.SyncOffsets = syncOffsets;
        panel.Sync();
    }

    public void SetSync(bool on) {
        Settings.SyncMonitors = on;
        if (on) {
            // Capture the offsets as they are now: each monitor keeps how much brighter or darker it is.
            syncOffsets = SyncOffsets.Capture(Mons.Where(x => x.Usable).Select(x => (x.Key, LevelOf(x))));
            Settings.SyncOffsets = syncOffsets;
            Log.Write("sync: on " + string.Join(", ", Mons.Select(x => $"{x.Label} {(syncOffsets.Offsets.TryGetValue(x.Key, out var o) ? (o >= 0 ? "+" : "") + o : "-")}")));
        } else Log.Write("sync: off");
        _ = Tick("sync");
    }

    public async void SetAuto(bool on) {
        try {
            AutoOn = on;
            if (Source == Source.HomeAssistant && !string.IsNullOrWhiteSpace(Cfg.HomeAssistant?.AutoSwitch)) {
                // The choice is kept as pending until Home Assistant shows it (AutoVerdictFor): an outage, or a read before
                // Home Assistant applied the call, must not bring back its older value. LastHaAuto is saved when Home
                // Assistant's own answer confirms it, not before.
                Settings.SetPendingAuto(new AutoPending(on, false, Now), Cfg.HomeAssistant!.Url, Cfg.HomeAssistant.AutoSwitch);
                await DeliverAuto();
            } else Settings.Auto = on;
            if (on) foreach (var m in Mons) { m.LastSet = null; m.Offset = null; m.OffsetSun = null; m.OffsetAt = null; recorder.Drop(m.Key); }
            await Tick("automatic " + (on ? "on" : "off"));
        } catch (Exception e) { Log.Write("set auto: " + e); }
    }

    bool deliveringAuto;
    /// Sends the pending Automatic choice to Home Assistant's autoSwitch, one call at a time. A call it accepted marks
    /// the choice delivered; a failed one is tried again by the next tick.
    async Task DeliverAuto() {
        var url = Cfg.HomeAssistant?.Url; var entity = Cfg.HomeAssistant?.AutoSwitch;
        if (deliveringAuto || Settings.PendingAuto(url, entity) is not { } p) return;
        deliveringAuto = true;
        try {
            // Confirmed only if it is still the choice that was sent (same value and time), not a newer toggle.
            if (await HAClient.SetSwitch(Cfg, p.Value) != null && Settings.PendingAuto(url, entity) == p) Settings.SetPendingAuto(p with { Delivered = true, ChangedAt = Now }, url, entity);
        } finally { deliveringAuto = false; }
        if (Settings.PendingAuto(url, entity) is { Delivered: false } q && q != p) await DeliverAuto();   // chosen again during the call
    }

    public void SetPause(bool on) {
        Settings.PauseOnBattery = on;
        Log.Write("pause on battery: " + (on ? "on" : "off"));
        StartTimers();
        _ = Tick("pause on battery");
    }

    public void SetLook(bool on) { Settings.AutoLook = on; lookDark = null; look.Reset(); _ = Tick("look"); }
    public void ToggleDark() {
        try { Look.SetDark(!Theme.Dark); } catch (Exception e) { Log.Write("theme: " + e.Message); return; }
        tray.Icon = TrayIcon(); panel.ApplyTheme();
    }

    // MARK: the decision

    /// Runs on the UI thread; display IO goes to the thread pool. Overlapping requests collapse into one rerun.
    public async Task Tick(string why) {
        if (busy) { again = true; return; }
        busy = true;
        try {
            do { again = false; await TickOnce(); } while (again);
        } catch (Exception e) {
            Log.Write($"tick ({why}): {e}");
        } finally {
            busy = false;
            UpdateFixedKeys();   // a monitor that turned silent no longer takes input or volume commands
            SyncPush();   // Automatic (also from Home Assistant) and the monitors may have changed
            SyncHaCheck();
            var on = Mons.Where(m => m.On).Select(m => $"{m.Label} {m.Cur}%");
            var tip = "Daylit · " + (on.Any() ? string.Join(" · ", on) : "no external monitor");
            tray.Text = tip.Length > 127 ? tip[..127] : tip;
            if (panel.IsVisible) panel.Sync();
        }
    }

    void RefreshDisplays(List<Display> found) {
        var ext = found.Where(d => !d.Internal).ToList();
        bool moved = false;
        var next = ext.Select(d => {
            var m = Mons.FirstOrDefault(x => x.Key == d.Key);
            if (m == null) {
                var fresh = new Mon(d, Mon.Match(d, Cfg.Monitors));
                if (holds.Restore(d.Key, Now, Cfg.Tuned.ManualKeepHours * 3600) is Hold h) { fresh.LastSet = h.LastSet; fresh.LastTarget = h.LastTarget; fresh.Offset = h.Offset; fresh.OffsetSun = h.OffsetSun; fresh.OffsetAt = h.OffsetAt; }
                return fresh;
            }
            if (m.D.Hdr != d.Hdr) {   // HDR toggled: brightness now goes through the other control, on a different scale
                Log.Write($"hdr {(d.Hdr ? "on" : "off")}: {m.Label} now uses {(d.Hdr ? "the SDR white level" : "DDC/CI")}");
                m.LastSet = m.LastTarget = m.Published = null;   // not a hand-set level: apply the target again
                m.Offset = null; m.OffsetSun = null; m.OffsetAt = null;   // and an offset on the old scale means nothing on the new one
                m.ContrastSet = null;   // back on DDC: write the configured contrast again
                m.Reads = ReadState.Unknown;   // a DDC refusal says nothing about the other control (as on macOS)
                m.Applied = null;              // nor does the level the other control last took
                Gamma.Restore(d);              // gamma ramps do nothing in HDR, and the scale is the SDR level there
                m.ResetSoft();
            }
            // The same monitor under another device name: its ramp is on the old name; put it on the new one (by device path).
            if (m.D.Gdi != d.Gdi) { moved = true; m.LastSet = null; }
            m.D = d; m.Spec = Mon.Match(d, Cfg.Monitors);
            return m;
        }).ToList();
        bool changed = next.Count != Mons.Count || next.Where((m, i) => !ReferenceEquals(m, Mons[i])).Any();
        // A tick can see the change before the display-change event is delivered (it is queued to the UI thread): from here no colour table
        // original is acquired until these monitors have been put right, and one being acquired on another thread gives up.
        int topo = 0;
        if (changed || moved) { Gamma.TopologyChanged(); topo = Gamma.Generation; }
        foreach (var gone in Mons.Where(m => !next.Contains(m))) Gamma.Detach(gone.D.Key, ext);   // an unplugged monitor's ramp must not stay for the next one on that name
        if (changed || moved) { Gamma.Reapply(ext); Gamma.Settled(topo); }   // unless the event came meanwhile: that one settles itself
        Mons = next;
        if (changed || moved) { foreach (var m in next) m.WarmFailedAt = null; ApplyWarmth(seconds: 0); }   // a display change: another go
        SyncWarmTimer();
        lastFound = found;
        foreach (var m in next) WantCaps(m);
        UpdateFixedKeys(force: changed);
        foreach (var k in recorder.Pending.Keys.Where(k => !next.Any(m => m.Key == k)).ToList()) recorder.Drop(k);   // an unplugged monitor's change did not hold
        if (changed) {
            Log.Write("monitors: " + (ext.Count == 0 ? "none" : string.Join(", ", ext.Select(d => $"{d.Friendly} [{d.Gdi}{(d.Hdr ? ", HDR, SDR white level" : "")}]"))));
            panel.Rebuild();
        }
    }

    /// With Home Assistant down, the sun drives the target but the levels and the blind stay the last ones
    /// Home Assistant gave: a network blip must not swap them for the defaults and move the screens.
    Inputs SunInputs(IReadOnlyList<Mon> mons) {
        var l = Cfg.Location!;
        bool keep = Source == Source.HomeAssistant;   // a sun-only config uses its own levels
        return new Inputs(Sun.Elevation(DateTimeOffset.UtcNow, l.Latitude, l.Longitude), keep ? lastHaPos ?? 100 : 100, false, 0, 100,
                          mons.Select(m => Chart.EffectiveLevels(m.LocalLevels, keep ? m.HaLevels : null)).ToArray(),
                          keep ? Rules.AutomaticFallback(!string.IsNullOrWhiteSpace(Cfg.HomeAssistant?.AutoSwitch), Settings.LastHaAuto(Cfg.HomeAssistant?.Url, Cfg.HomeAssistant?.AutoSwitch), Settings.Auto, Settings.PendingAuto(Cfg.HomeAssistant?.Url, Cfg.HomeAssistant?.AutoSwitch)?.Value) : null,   // an outage keeps the last Automatic state
                          keep && lastHaPos != null);
    }
    double? lastHaPos;
    // The last good level helpers and room lights Home Assistant gave in this run, by server and entity: they fill
    // the gaps of a partial recovery, and the lights stand while it is down.
    readonly HaLevelMemory haLevelsSeen = new();
    readonly HaLightsMemory haLights = new();
    double haDecidedAt;       // Unix s of the last look at the outage deadlines (SyncHaCheck)
    bool quitting;

    // MARK: light sensor

    /// The light sensor's clear-sky reference, rebuilt from its Home Assistant history once a day.
    LightReference lightRef = new();
    DateTime? lightRefAt;
    bool lightRefBusy;
    /// Which sensor, unit and place the reference belongs to: a new one starts learning again.
    string lightRefFor = "";
    /// The sensor's unit and since when its history is in it, kept across restarts.
    LightUnit? lightUnit = Settings.LightUnit;
    /// The scale in use, smoothed, and when it last moved.
    double? lightNow;
    /// The cap in use now (1 without a sensor), for the Settings window's "right now" preview.
    public double LightNow => lightNow ?? 1;
    DateTime? lightAt;

    /// Runs beside the tick (the history call can take seconds); its state changes land on the UI thread.
    async Task RefreshLightReference(string entity, Location loc) {
        if (lightRefBusy) return;
        var unit = lightUnit is { } lu && lu.Sensor == entity ? lu : new LightUnit(entity, "", 0);
        string key = $"{entity} {unit.Unit} {loc.Latitude.ToString(System.Globalization.CultureInfo.InvariantCulture)} {loc.Longitude.ToString(System.Globalization.CultureInfo.InvariantCulture)}";
        if (key != lightRefFor) { lightRef = new(); lightRefAt = null; lightRefFor = key; }
        // Hourly while there is no reference, or only hours of it since a unit change; then daily.
        bool young = unit.HistoryDays(10, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0) < 1;
        if (lightRefAt is DateTime at && !LightHistoryRule.Due((DateTime.UtcNow - at).TotalSeconds, !lightRef.IsEmpty, young)) return;
        lightRefBusy = true;
        try {
            lightRefAt = DateTime.UtcNow;
            var (body, cause) = await HAClient.History(Cfg, entity, unit.HistoryDays(10, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0));
            if (body != null) {
                var samples = await Task.Run(() => LightRules.Samples(body, loc.Latitude, loc.Longitude, unit.Since));
                if (key != lightRefFor) return;   // the config changed meanwhile
                var fresh = new LightReference(samples);
                Log.Write($"light: clear-sky reference from {samples.Count} readings, {fresh.Bins.Count} steps of the sky" +
                          (fresh.IsEmpty ? " (not enough history, trying again in an hour)" : ""));
                if (!fresh.IsEmpty) lightRef = fresh;
                else if (lightRef.IsEmpty) LightStatus = "Not enough history in Home Assistant yet: trying again in an hour.";
                else RetryLightSoon(young);   // an odd answer does not replace a good reference
            } else {
                Log.Write($"light: could not read its history ({cause ?? "no answer"}), trying again in an hour");
                if (lightRef.IsEmpty) LightStatus = "Could not read the sensor's history from Home Assistant: trying again in an hour.";
                RetryLightSoon(young);
            }
        } catch (Exception e) { Log.Write("light: " + e.Message); RetryLightSoon(young); }
        finally { lightRefBusy = false; }
    }

    /// Keeps the sensor's unit; a change (W to kW) makes the reference learn again from now.
    void NoteLightUnit(string e, string? unit) {
        var next = LightUnit.Update(lightUnit, e, unit, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0);
        if (next == lightUnit) return;
        if (lightUnit is { } was && was.Sensor == e && was.Unit != "" && next.Unit != was.Unit)
            Log.Write($"light: {e} now reports in {next.Unit} (was {was.Unit}), learning its clear sky again from now");
        lightUnit = next;
        Settings.LightUnit = next;
    }

    /// Try the history again in an hour, keeping the reference in use until then.
    void RetryLightSoon(bool young) =>
        lightRefAt = DateTime.UtcNow.AddSeconds(LightHistoryRule.RetryStamp(0, !lightRef.IsEmpty, young));

    /// One step of the light scale toward `goal`, smoothed so a passing cloud does not jump the monitors.
    double StepLight(double goal) {
        var now = DateTime.UtcNow;
        lightNow = LightRules.Smooth(lightNow, goal, lightAt is DateTime at ? (now - at).TotalSeconds : 0);
        lightAt = now;
        return lightNow.Value;
    }

    /// The light scale for this tick (1: clear sky or no sensor). `fromHa`: `s` is a fresh Home Assistant answer.
    Inputs ApplyLight(Inputs s, bool fromHa, out double light) {
        light = 1;
        if (!fromHa) {   // no reading: back to the sun's rule, gently
            if (lightNow != null) {
                light = StepLight(1);
                if (Cfg.HomeAssistant?.Light != null) LightStatus = "Home Assistant is not answering: going back to the sun's height alone.";
            }
            return s;
        }
        if (Cfg.HomeAssistant?.Light is not { } e || !Config.IsEntityId(e) || Cfg.Location is not { } loc) {
            LightStatus = null;
            if (lightNow != null) light = StepLight(1);
            return s;
        }
        NoteLightUnit(e, s.LightUnit);
        _ = RefreshLightReference(e, loc);
        // A sensor that has not reported for 15 minutes is stuck, not dark.
        double? reading = s.Light >= 0 && s.LightAge < 900 ? s.Light : null;
        // The sun here, as the reference was learned (Home Assistant's sun may be set elsewhere).
        double here = Sun.Elevation(DateTimeOffset.UtcNow, loc.Latitude, loc.Longitude);
        double? ratio = lightRefFor.StartsWith($"{e} {lightUnit?.Unit ?? ""} ", StringComparison.Ordinal)
            ? LightRules.Ratio(reading, here, LightRules.SunRising(loc.Latitude, loc.Longitude, DateTimeOffset.UtcNow), lightRef) : null;
        light = StepLight(LightRules.Cap(ratio, Cfg.Tuned.CloudyDaylight / 100));
        if (ratio is double r)
            LightStatus = $"Now {Pct(r)}% of a clear sky, so daylight counts at most {Pct(light)}%.";
        else if (!lightRef.IsEmpty)
            // A solar sensor sits at 0 and stops reporting after sunset: that is night, not a stuck sensor.
            LightStatus = here <= 0 ? "The sun is down: the sensor counts again in the morning."
                : reading == null ? "No reading from the sensor right now: going back to the sun's height alone."
                : "Too little sun to compare right now: the sun's height alone decides.";
        return s with { LightRatio = ratio };
    }
    static int? Tenths(double? r) => r is double v ? (int)Math.Round(v * 10, MidpointRounding.AwayFromZero) : null;
    static int Pct(double v) => (int)Math.Round(v * 100, MidpointRounding.AwayFromZero);

    /// The configured contrast, once per monitor until the next display change, wake or reload. A refused
    /// write is logged and not retried every tick. An idle PC leaves it for when the user is back: the
    /// monitor may be showing another computer.
    async Task ApplyContrast(Mon[] mons) {
        if (Win.IdleSeconds() >= Cfg.Tuned.IdleSeconds) {
            // Pending: the idle watcher ticks when the user is back, also with no source or paused on battery.
            if (mons.Any(m => ContrastRule.ToWrite(m.Spec?.Contrast, !m.D.Hdr, m.ContrastSet) != null)) idleWatch.Start();
            return;
        }
        foreach (var m in mons) {
            if (ContrastRule.ToWrite(m.Spec?.Contrast, !m.D.Hdr, m.ContrastSet) is not int v) continue;
            m.ContrastSet = v;
            var gdi = m.D.Gdi;
            bool ok = await Task.Run(() => { try { return Ddc.Set(gdi, v, Ddc.Contrast); } catch { return false; } });
            Log.Write(ok ? $"contrast: {m.Label} set to {v}"
                         : $"display: {m.Label} did not take contrast {v}; trying again after the next display change, wake or reload");
        }
    }

    /// The color profile and DDC color preset each monitor should have now (ColorRule): written when its choice is new
    /// for this stretch of light or dark mode, never over a change made by hand in the same stretch. What was settled is
    /// kept by device path for the whole run (Mon.Color), so a monitor plugged back in the same stretch is not written
    /// over. A monitor whose screen name another display shares (Duplicate mode, a laptop panel too) is left alone: the
    /// name no longer says which one is meant. The profile is local to this PC; the preset goes over DDC, so an idle PC
    /// leaves it for when the user is back (the monitor may be showing another computer), HDR monitors have none, and
    /// only a value the monitor lists in its capabilities is ever sent. Both run with no source and on battery too.
    async Task ApplyColor(Mon[] mons) {
        // A config that did not parse has no monitors: that is not the user clearing their choices, so nothing is touched (no
        // restore, no bookkeeping) until a file parses again.
        if (Config.IsUnreadable(ConfigError)) return;
        bool dark = Theme.Dark;
        bool idle = Win.IdleSeconds() >= Cfg.Tuned.IdleSeconds;
        foreach (var m in mons) {
            var spec = m.Spec;
            bool by = spec?.ColorByAppearance == true;
            var choice = spec == null ? new ColorRule.Choice(null, null)
                : ColorRule.ChoiceFor(spec.ColorProfile, spec.ColorPreset, spec.ColorProfileDark, spec.ColorPresetDark, by, dark);
            bool period = ColorRule.Period(by, dark);
            var mem = m.Color;
            mem.Profile = ColorRule.SettledAfterEmpty(choice.Profile, mem.Profile, period);
            mem.Preset = ColorRule.SettledAfterEmpty(choice.Preset?.ToString(), mem.Preset, period);
            var d = m.D;
            // Not offered and not changed: a shared screen name does not say which monitor is meant, and a display in HDR ignores
            // (and may be broken by) a changed default profile.
            if (d.SharedGdi || d.Hdr) continue;

            // No profile (or no preset) chosen any more (cleared in Settings or the file; a dark one counts only with the switch on):
            // put back what Daylit changed for it, nothing else. The preset goes over DDC, so an idle PC leaves it for when the user is back.
            bool profileCleared = ColorRule.ProfileCleared(spec?.ColorProfile, spec?.ColorProfileDark, by);
            bool presetClearedNow = spec?.ColorPreset == null && (!by || spec?.ColorPresetDark == null);
            bool presetCleared = presetClearedNow && !idle;
            if (presetClearedNow && idle && ColorProfiles.NeedsRestore(d, false, true)) { if (!wasIdle) { recorder.DropAll(); wasIdle = true; } idleWatch.Start(); }   // recovery runs when the user is back, even before the watcher's first tick
            if (!m.RestoreFailed && (profileCleared || presetCleared) && ColorProfiles.AnyChanges && ColorProfiles.NeedsRestore(d, profileCleared, presetCleared)) {
                m.ColorWriting = true;
                var (undone, wrote) = await Task.Run(() => {
                    try { return ColorProfiles.Restore(d, withProfile: profileCleared, withPreset: presetCleared); }
                    catch (Exception e) { return (e.Message, true); }
                    finally { m.ColorWriting = false; }
                });
                if (wrote) m.ColorChangedAt = DateTime.UtcNow;   // only a real write can have reset the ramp
                if (undone != null) { m.RestoreFailed = true; Log.Write($"color: {m.Label} could not put its profile back: {undone}"); }
            }

            if (choice.Profile is string profile && ColorRule.IsFresh(profile, mem.Profile, period)) {
                var settled = new ColorRule.Seen(period, profile);
                if (!Equals(m.FailedProfile, settled)) {
                    var seen = mem.Profile;
                    m.ColorChangedAt = DateTime.UtcNow;   // before the write: the warmth timer must not take the profile's new ramp for another program's
                    m.ColorWriting = true;
                    var (action, why) = await Task.Run(() => {
                        try {
                            var a = ColorRule.Decide(profile, ColorProfiles.Current(d), seen, period);
                            return (a, a == ColorRule.Action.Write ? ColorProfiles.Set(d, profile) : null);
                        } catch (Exception e) { return (ColorRule.Action.Write, e.Message); }
                        finally { m.ColorChangedAt = DateTime.UtcNow; m.ColorWriting = false; }   // recorded before the flag clears, so no warmth step sees one without the other
                    });
                    if (action != ColorRule.Action.Skip && why == null) {
                        mem.Profile = settled;
                        if (action == ColorRule.Action.Write) m.ColorChangedAt = DateTime.UtcNow;
                        if (action == ColorRule.Action.Write) Log.Write($"color: {m.Label} set to \"{profile}\"" + (by ? $" ({(dark ? "dark" : "light")} mode)" : ""));
                    } else if (why != null) {
                        m.FailedProfile = settled;
                        Log.Write($"color: {m.Label} did not take \"{profile}\": {why}");
                    }
                }
            }

            if (choice.Preset is int preset && !d.Hdr && ColorRule.IsFresh(preset.ToString(), mem.Preset, period)) {
                var settled = new ColorRule.Seen(period, preset.ToString());
                if (Equals(m.FailedPreset, settled)) continue;
                if (idle) {   // the idle watcher ticks when the user is back; the new stretch still starts afresh now
                    mem.Preset = ColorRule.EnteredStretch(mem.Preset, period);
                    if (!wasIdle) { recorder.DropAll(); wasIdle = true; }   // the user's return must start a tick even before the watcher's first one
                    idleWatch.Start();
                    continue;
                }
                var key = m.Key;
                var seen = mem.Preset;
                var (action, sent, reason) = await Task.Run(() => {
                    try {
                        // Only a value the monitor was seen to list; nothing when the list was not read or the value is not on it.
                        if (ColorRule.PresetToSend(preset, ColorPresets.For(d)) is not int send) return (ColorRule.Action.Write, false, "the monitor does not list it (or its capabilities could not be read)");
                        var gate = ColorProfiles.LockFor(d);   // one monitor's lock: a slow monitor never holds up another
                        if (!Monitor.TryEnter(gate, 5000)) return (ColorRule.Action.Write, false, "another color step was under way");
                        try {
                            if (ColorProfiles.Closing) return (ColorRule.Action.Write, false, "Daylit is quitting");   // checked with the lock held
                            var was = Ddc.GetRaw(key, Ddc.ColorPreset);
                            var a = ColorRule.Decide(send.ToString(), was?.ToString(), seen, period);
                            if (a != ColorRule.Action.Write) return (a, true, "");
                            if (was is not int original) return (a, false, "could not read the monitor's current preset, so it is left alone this time");   // no guessed original
                            var (remembered, alreadyPending) = ColorProfiles.RememberPreset(d, original, send);
                            if (!remembered) return (a, false, "could not save the preset the monitor has now, so nothing was changed");   // no record, no write
                            bool wrote = false; int? shown = null;
                            try {
                                wrote = Ddc.SetRaw(key, Ddc.ColorPreset, send);
                                if (wrote) {
                                    shown = Ddc.GetRaw(key, Ddc.ColorPreset);
                                    if (shown == original && original != send) { Thread.Sleep(250); shown = Ddc.GetRaw(key, Ddc.ColorPreset); }   // one short retry while it still shows the old value
                                }
                            } finally { ColorProfiles.PresetWritten(d, wrote, shown, send, original, alreadyPending); }
                            return (a, wrote, "the monitor refused it");
                        } finally { Monitor.Exit(gate); }
                    } catch { return (ColorRule.Action.Write, false, "the monitor did not answer"); }
                });
                if (action != ColorRule.Action.Skip && sent) {
                    mem.Preset = settled;
                    if (action == ColorRule.Action.Write) Log.Write($"color: {m.Label} preset set to {ColorRule.PresetName(preset)}" + (by ? $" ({(dark ? "dark" : "light")} mode)" : ""));
                } else if (!sent) {
                    m.FailedPreset = settled;
                    Log.Write($"display: {m.Label} did not take color preset {ColorRule.PresetName(preset)}: {reason}; trying again after the next display change, wake or reload");
                }
            }
        }
    }

    async Task TickOnce() {
        lastTick = DateTime.UtcNow;
        int gen = generation;
        var seenAt = DateTime.UtcNow;
        var found = await Task.Run(Native.ActiveDisplays);
        RefreshDisplays(found);
        Gamma.RetryPending(found.Where(d => !d.Internal).ToList(), DateTime.UtcNow);   // a restore that was blocked (a listing that was incomplete) is tried again, with a backoff
        await AfterDisplays(found, seenAt);
        var mons = Mons.ToArray();
        await ApplyContrast(mons);
        await ApplyColor(mons);
        var beforeRead = mons.Select(m => m.Cur).ToArray();
        var cur = await Task.Run(() => mons.Select(m => { try { return m.Read(); } catch { return (int?)null; } }).ToArray());
        for (int i = 0; i < mons.Length; i++) {
            var r = cur[i];
            if (!mons[i].D.Hdr && !mons[i].Soft) {
                mons[i].Reads = mons[i].Reads.AfterRead(r != null);
                r = mons[i].Reads.Current(r, mons[i].Cur ?? 50);   // write-only: the slider is the record of its level
            }
            // A slider drag or key press during the read (or just before it, while the monitor may still show the old level) is newer than the reading.
            mons[i].Cur = Rules.LevelToDecideOn(r, beforeRead[i], mons[i].Cur, mons[i].Dragging || (DateTime.UtcNow - mons[i].UserTouched).TotalSeconds < 1.5);
            if (mons[i].ControlChanged) {   // back on hardware control: nothing held on the software scale means anything
                mons[i].ControlChanged = false;
                mons[i].LastSet = mons[i].LastTarget = mons[i].Published = null; mons[i].Offset = null; mons[i].OffsetSun = null; mons[i].OffsetAt = null; mons[i].Applied = null;
            }
            if (mons[i].CapChanged) { mons[i].CapChanged = false; mons[i].LastSet = null; }   // Windows took less dimming: what was held on the old scale is void
        }
        Error = ConfigError;

        if (Source == Source.Off) { Subtitle = ""; foreach (var m in mons) m.Manual = false; ClearLive(); return; }
        // Nothing to drive: no polling until a monitor appears (DisplaySettingsChanged ticks again).
        if (mons.Length == 0) { Subtitle = ""; ClearLive(); return; }
        if (Paused) { Subtitle = "Paused on battery"; recorder.DropAll(); foreach (var m in mons) m.Manual = false; ClearLive(); return; }

        Inputs? s; bool haDown = false;
        double readStarted = Now;   // a toggle or delivery after this is newer than what this read shows
        if (Source == Source.HomeAssistant && TokenHeld()) {
            // The address or token name changed since the token was last approved here: no call at all until Use. The sun stands in, as in an outage.
            haDown = true;
            if (Cfg.Location == null) { Subtitle = "Home Assistant · waiting for your OK"; ClearLive(); return; }
            s = SunInputs(mons);
        } else if (Source == Source.HomeAssistant) {
            s = await HAClient.State(Cfg, mons);
            if (gen != generation) return;   // reloaded during the wait: this answer (or failure) belongs to the old config
            foreach (var delay in HaErrorRule.RetryDelays) {   // a first failure after start, wake or a network switch is usually brief
                if (s != null || !HAClient.Transient) break;
                if (haDownSince == null) Log.Write($"home assistant: retrying in {delay} s ({HAClient.LastCause ?? "no answer"})");   // once, not every tick of an outage
                await Task.Delay(TimeSpan.FromSeconds(delay));
                s = await HAClient.State(Cfg, mons);
                if (gen != generation) return;
            }
            if (s == null) {
                haDown = true;
                var message = HAClient.LastError ?? "unreachable";
                double Secs(DateTime t) => (t - DateTime.UnixEpoch).TotalSeconds;
                if (HaErrorRule.ShouldLog(message, lastHaError, haLoggedAt is { } at ? (double?)Secs(at) : null, Secs(DateTime.UtcNow))) {
                    var still = haLoggedAt != null && message == lastHaError;
                    Log.Write("home assistant: " + message + (HAClient.LastCause is { } cause ? $" ({cause})" : "")
                              + (still ? $", still, for {(int)(DateTime.UtcNow - (haDownSince ?? DateTime.UtcNow)).TotalMinutes} min" : ""));
                    haLoggedAt = DateTime.UtcNow;
                }
                lastHaError = message;
                haDownSince ??= DateTime.UtcNow;
                haDecidedAt = Secs(DateTime.UtcNow);
                if (HaErrorRule.ShouldShow(HAClient.Transient, (haDownSince.Value - DateTime.UnixEpoch).TotalSeconds,
                                           (DateTime.UtcNow - DateTime.UnixEpoch).TotalSeconds))
                    Error ??= HAClient.LastError ?? "Cannot reach Home Assistant";
                if (HaCacheRule.FallbackDeadline(Secs(haDownSince.Value), Cfg.Tuned.HaFallbackSeconds, Cfg.Location != null) <= haDecidedAt) s = SunInputs(mons);
            }
        } else s = SunInputs(mons);
        // On battery since the wait for Home Assistant began: nothing automatic from this answer.
        if (Paused) { Subtitle = "Paused on battery"; recorder.DropAll(); foreach (var m in mons) m.Manual = false; ClearLive(); return; }
        var downFor = haDownSince is { } since ? (int)(DateTime.UtcNow - since).TotalMinutes : 0;
        // A restarted Home Assistant forgets the states posted to it: publish them again after an outage.
        if (!haDown && haDownSince != null) PublishAgain();
        if (!haDown) { haDownSince = null; haLoggedAt = null; }
        bool? autoFromHa = s?.Auto;
        if (!haDown && Source == Source.HomeAssistant && s != null) {
            if (s.HasBlind) s = s with { Pos = Rules.BlindPosition(s.Pos, lastHaPos) };
            // A helper Home Assistant gives no value for keeps its last good one; FromHa stays what it answered.
            haDecidedAt = Secs(DateTime.UtcNow);
            var haUrl = Cfg.HomeAssistant?.Url;
            var levels = s.Levels.ToArray();
            for (int i = 0; i < mons.Length && i < levels.Length; i++) {
                if (s.FromHa is not { } haRow || i >= haRow.Length) continue;
                var h = mons[i].Spec?.HomeAssistant;
                mons[i].HaLevels = haLevelsSeen.Apply(haRow[i], haUrl, [h?.Day, h?.BlindDown, h?.Night, h?.NightLights]);
                levels[i] = Chart.EffectiveLevels(mons[i].LocalLevels, mons[i].HaLevels);
            }
            var room = haLights.Apply(haUrl, Cfg.HomeAssistant?.Lights, new HaRoom(s.Lights, s.Bri, s.Sat), s.LightsGone, haDecidedAt);
            s = s with { Levels = levels, Lights = room.Lights, Bri = room.Bri, Sat = room.Sat };
            lastHaPos = s.HasBlind ? s.Pos : null;
            if (s.ElevReported) lastHaElev = (s.Elev, DateTime.UtcNow);   // a real sun reading only, never the night substitute for a missing entity
            // A choice made here and not shown by Home Assistant yet stands (an outage, a stale "on"): send it again.
            var autoEntityNow = Cfg.HomeAssistant?.AutoSwitch;
            var autoUrlNow = Cfg.HomeAssistant?.Url;
            var pendingNow = Settings.PendingAuto(autoUrlNow, autoEntityNow);
            var verdict = Rules.AutoVerdictFor(s.Auto, pendingNow, readStarted);
            if (verdict.Pending != pendingNow) Settings.SetPendingAuto(verdict.Pending, autoUrlNow, autoEntityNow);
            if (verdict.Push != null) {
                await DeliverAuto();
                if (gen != generation) return;   // reloaded during the call
                // Automatic may have been toggled during the call: the choice pending now decides, not the one from before.
                verdict = Rules.AutoVerdictFor(s.Auto, Settings.PendingAuto(autoUrlNow, autoEntityNow), readStarted);
            }
            autoFromHa = verdict.Auto;
            if (verdict.Auto is bool seenAuto && Settings.LastHaAuto(autoUrlNow, autoEntityNow) != seenAuto) Settings.SetLastHaAuto(seenAuto, autoUrlNow, autoEntityNow);   // kept across restarts for the sun fallback
            if (HaTemplate.NoValueNote(s.Missing) is { } gone) {
                Error = HaTemplate.ProblemLine(ConfigError, s.Missing);
                if (HaErrorRule.ShouldLog(gone, missingNoteShown, missingNoteLoggedAt is { } mt ? (double?)(mt - DateTime.UnixEpoch).TotalSeconds : null, (DateTime.UtcNow - DateTime.UnixEpoch).TotalSeconds)) {
                    Log.Write("home assistant: " + gone); missingNoteLoggedAt = DateTime.UtcNow;
                }
                missingNoteShown = gone;
            } else { missingNoteShown = null; missingNoteLoggedAt = null; }
        }
        if (!haDown && lastHaError != null) { Log.Write("home assistant: ok" + (downFor > 0 ? $" again after {downFor} min" : "")); lastHaError = null; }
        Error ??= push?.Problem;   // after the REST errors, like the Mac
        if (s == null) { Subtitle = "Waiting for Home Assistant"; return; }

        s = ApplyLight(s, !haDown && Source == Source.HomeAssistant, out double light);
        // A switch Home Assistant has no value for leaves Automatic as it was, as in an outage.
        var autoEntity = Source == Source.HomeAssistant ? Cfg.HomeAssistant?.AutoSwitch : null;
        AutoOn = Rules.AutomaticNow(!string.IsNullOrWhiteSpace(autoEntity), autoFromHa, Settings.LastHaAuto(Cfg.HomeAssistant?.Url, autoEntity), Settings.Auto);
        double sun = Cfg.Tuned.Fraction(s.Elev);
        bool boost = s.Elev < Cfg.Tuned.LightsBoostSunBelow;
        // The Mac and this PC may share these monitors through input switching. Only the machine in
        // use drives them; coming back applies the current target and publishes again.
        bool here = Win.IdleSeconds() < Cfg.Tuned.IdleSeconds;
        if (here != wasHere) Log.Write(here ? "back: applying targets" : "idle: paused");
        if (here && !wasHere) { ForgetHandSet(); foreach (var m in mons) m.Published = null; }
        wasHere = here;
        if (here) UpdateLook(s, haDown || Source == Source.Sun);   // an idle PC leaves the theme alone too

        // Sync: the first group member that is reporting leads, with its own target and hand-set offset;
        // the others follow the level it lands on, each at its link offset (a hand-set level of theirs is
        // part of that offset, so they keep none of their own).
        if (Settings.SyncMonitors && mons.Length > 1) AdoptSync();
        int li = Settings.SyncMonitors && mons.Length > 1 ? Array.FindIndex(mons, x => x.Cur != null && syncOffsets.IsMember(x.Key)) : -1;
        int? groupBase = null;
        bool holdsChanged = false;
        var lightsUsed = new Dictionary<string, bool>();   // the room lights each monitor's target used (for the Settings chart)
        var linkedNow = new Dictionary<string, int>();   // linked followers: the level they land on (for the Settings chart)
        var haLit = Source == Source.HomeAssistant ? haLights.Held(Cfg.HomeAssistant?.Url, Cfg.HomeAssistant?.Lights, Secs(DateTime.UtcNow)) : null;
        var order = li >= 0 ? new[] { li }.Concat(Enumerable.Range(0, mons.Length).Where(j => j != li)) : Enumerable.Range(0, mons.Length);
        foreach (int i in order) {
            // Reloaded (its own tick follows) or on battery since an earlier monitor's write or publish: no more automatic work.
            if (gen != generation) return;
            if (Paused) {
                if (holdsChanged) Settings.Holds = holds;   // what the monitors before this one did is kept
                Subtitle = "Paused on battery"; recorder.DropAll(); foreach (var pm in mons) pm.Manual = false; ClearLive(); return;
            }
            var m = mons[i];
            bool wasManual = m.Manual;
            m.Manual = false;
            if (m.Cur is not int c) continue;
            // In the sun fallback only a monitor with a nightLights level keeps the last lights state; the others count them as off.
            bool roomLit = Rules.RoomLights(s.Lights, !haDown && Source == Source.HomeAssistant,
                                            haLit, Rules.NightLightsLevel(s.Levels[i]) != null);
            lightsUsed[m.Key] = roomLit;
            int target = Rules.Target(s.Levels[i], s.Pos, roomLit, sun, Cfg.Tuned, boost, light);
            var hold = new Hold(m.RemoteSeen, m.LastSet, m.LastTarget, m.Offset, m.OffsetSun, m.OffsetAt, m.RemoteValue);
            bool follower = groupBase != null && syncOffsets.IsMember(m.Key);
            if (groupBase is int b && follower) {
                // Moved on its own (its buttons) since the last tick: that is its new place in the group.
                if (here && AutoOn && m.LastSet is int last && c != last && (m.Touched || Math.Abs(c - last) > 1) && c != syncOffsets.Level(m.Key, b)) {
                    syncOffsets.Move(m.Key, c, b); Settings.SyncOffsets = syncOffsets;
                    Log.Write($"sync: {m.Label} moved by hand, now {(c - b >= 0 ? "+" : "")}{c - b} from the group");
                }
                target = syncOffsets.Level(m.Key, b) ?? target;
                hold = hold with { LastSet = null, Offset = null, OffsetSun = null, OffsetAt = null };
            }
            bool dragging = m.Dragging;   // the slider is in the user's hand
            double tickNow = Now;         // the same time for Decide and for the suggestion samples below
            int clearedAt = offsetCleared.GetValueOrDefault(m.Key);   // see ApplySuggestion
            var step = Rules.Decide(c, target, s.Remote.ElementAtOrDefault(i), hold, AutoOn, here, sun, m.Touched, dragging, tickNow,
                                   place: Cfg.Location is { } tickLoc ? (tickLoc.Latitude, tickLoc.Longitude) : null, tuning: Cfg.Tuned);
            if (!dragging) m.Touched = false;
            bool remote = step.Remote != null;
            if (remote && !m.WriteFailing) Log.Write($"remote: {m.Label} {c}% → {step.Remote}% from Home Assistant");
            else if (step.Write is int w && !m.WriteFailing) Log.Write($"auto: {m.Label} {c}% → {w}% ({m.Control})");
            bool ok = true;
            if (step.Write is int v) {
                ok = await Task.Run(() => m.Write(v));
                // Logged once when it starts and once when it ends, not every tick while it lasts.
                if (ok == m.WriteFailing)
                    Log.Write(ok ? $"display: {m.Label} takes brightness changes again"
                                 : $"display: {m.Label} did not take brightness {v}%; trying again each tick");
                m.WriteFailing = !ok;
                m.Applied = ReadRules.AppliedAfter(ok, v, m.Applied);
                // Reloaded during the write: Load already reset this monitor's hold, and the new config's tick
                // decides again from the level it reads; publishing this old decision there would be wrong.
                if (gen != generation) return;
            }
            // A "set" moves a linked follower's place in the group only once it reached the monitor.
            if (groupBase is int gb && follower && step.Remote is int rv && ok) { syncOffsets.Move(m.Key, rv, gb); Settings.SyncOffsets = syncOffsets; }
            // Apply cleared this monitor's offset while the write was under way: merge that clear into our result.
            bool appliedMeanwhile = offsetCleared.GetValueOrDefault(m.Key) != clearedAt;
            // A refused write is retried next tick. Not a level set by hand during our own write, or while the slider is held.
            var commit = Rules.WriteCommit(step.State, step.Current, hold, ok, appliedMeanwhile, controlChanged: false,
                                           levelAtStart: c, levelNow: m.Cur, held: m.Dragging, fromRemote: step.Remote != null)!.Value;
            var st = commit.State;
            if (appliedMeanwhile) recorder.Drop(m.Key);
            if (i == li) groupBase = syncOffsets.Base(m.Key, ok ? step.Applied : c);   // followers go where the leader really is
            if (st.Offset != m.Offset && st.Offset is int o)
                Log.Write($"manual: {m.Label} kept {(o > 0 ? "+" : "")}{o} from the automatic level");
            (m.RemoteSeen, m.RemoteValue, m.LastSet, m.LastTarget, m.Offset, m.OffsetSun, m.OffsetAt) = (st.RemoteSeen, st.RemoteValue, st.LastSet, st.LastTarget, st.Offset, st.OffsetSun, st.OffsetAt);
            // Suggestions (Suggest.cs): a new hand-set level becomes a sample once it has held 5 minutes.
            if (step.Remote != null) {
                // A Home Assistant "set" applied this tick overrides whatever was pending by hand: that change ends here.
                recorder.Drop(m.Key);
            } else if (Suggest.IsHandChange(hold, step.State, step.Remote, tickNow)) {
                var sampleContext = new SampleContext(Follower: follower, WriteFailed: !ok, Idle: !here, Paused: Paused,
                                                      SunFallback: Source == Source.HomeAssistant && haDown);
                // An offset back at 0 (st.Offset == null) passes null, which ends the pending change.
                recorder.HandChanged(m.Key, st.Offset is int handOffset
                    ? Suggest.MakeSample(m.Key, target + handOffset, target, s.Elev, s.Pos, roomLit, light, s.Levels[i], Cfg.Tuned, tickNow, sampleContext)
                    : null);
            }
            var settleContext = new SampleContext(Follower: follower, WriteFailed: !ok, Idle: !here, Paused: Paused,
                                                  SunFallback: Source == Source.HomeAssistant && haDown);
            if (recorder.Settle(m.Key, Suggest.SettleHolds(AutoOn, st.Offset != null, settleContext), s.Levels[i], tickNow) is Sample settled) {
                corrections.Add(settled); SaveCorrections(); suggestDirty = true;
            }
            if (holds.Record(m.Key, st, Now)) holdsChanged = true;
            if (commit.Level is int written) m.Cur = written;   // from WriteCommit above; nothing awaits in between, so m.Cur is unchanged
            // A "set" that did not reach the monitor changed nothing saved: the badge stays as it was.
            m.Manual = step.Remote != null && !ok ? wasManual : step.Manual && !appliedMeanwhile;
            int applied = ok ? step.Applied : c;
            if (follower && here) linkedNow[m.Key] = applied;   // an idle PC sets nothing, so it shows the target instead
            if ((here || remote) && !haDown && Source == Source.HomeAssistant && (m.Published != applied || m.PublishedManual != m.Manual || m.PublishedLight != Tenths(s.LightRatio)) &&
                !string.IsNullOrWhiteSpace(m.Spec?.HomeAssistant?.Sensor)) {
                if (await HAClient.Publish(Cfg, m, applied, target, m.Manual, sun, s) != null) {   // retried next tick if it failed
                    m.Published = applied; m.PublishedManual = m.Manual; m.PublishedLight = Tenths(s.LightRatio);   // steps of 10%, not every tick
                    Log.Write($"publish: {m.Spec!.HomeAssistant!.Sensor} = {applied}" + (m.Manual ? " (manual)" : ""));
                }
            }
        }

        if (holdsChanged) Settings.Holds = holds;

        // What the Settings chart shows as "right now". With Home Assistant down it keeps the levels it last gave.
        var offs = new Dictionary<string, (int Value, double Weight)>();
        foreach (var m in mons)
            if (m.Offset is int o && Rules.OffsetWeight(sun, m.OffsetSun ?? sun, m.OffsetAt is double at ? Now - at : null) is double w) offs[m.Key] = (o, w);
        IReadOnlyDictionary<string, double[]>? haLevels = Source == Source.HomeAssistant ? Live?.Levels : null;
        if (Source == Source.HomeAssistant && !haDown && s.FromHa is { } raw) {
            var fresh = new Dictionary<string, double[]>();
            for (int i = 0; i < mons.Length && i < raw.Length; i++) fresh[mons[i].Key] = mons[i].HaLevels ?? raw[i];   // the levels in effect
            haLevels = fresh;
        }
        bool setHelper = Source == Source.HomeAssistant && !haDown && mons.Any(m => !string.IsNullOrWhiteSpace(m.Spec?.HomeAssistant?.Set));
        Live = new LiveInputs(s.Elev, s.HasBlind ? s.Pos : null, s.Lights, light, haLevels, offs, linkedNow,
                              li >= 0 ? mons[li].Label : "", AutoOn && here, LightsUsed: lightsUsed,
                              SetHelper: setHelper);
        LiveChanged?.Invoke();

        string where = s.Elev >= 0 ? $"{s.Elev:0.0}° above the horizon" : $"{-s.Elev:0.0}° below the horizon";
        Subtitle = !AutoOn ? "Off — sliders and hotkeys" + (setHelper ? ", and the set helper" : " only")
                 : !here ? "Paused — this PC is idle"
                 : haDown ? "Sun · " + where   // the error line under it says Home Assistant is unreachable
                 : Source == Source.Sun ? "Sun · " + where
                 : $"Home Assistant · daylight {(int)Math.Round(sun * 100)}%" + (s.HasBlind ? $" · blind {(int)s.Pos}%" : "") + Rules.LightsNote(s.Lights, s.Bri, s.Sat, Cfg.Tuned)
                   + (s.LightRatio is double lr ? $" · light {Pct(lr)}%" : "");
        await UpdateSuggestion(s, mons, haDown);
    }

    // Light mode when daylight comes in (sun up, blind open) or the room lights are bright and white;
    // dark otherwise. Each condition has a gap between its on and off thresholds so it doesn't flip
    // back and forth. Only acts when the decision changes, so a manual switch stays until then.
    // With no earlier decision (start, reload, switched on) the current theme settles a reading
    // inside a gap, so a restart doesn't undo a manual switch.
    void UpdateLook(Inputs s, bool sunOnly) {
        if (!Settings.AutoLook) { lookDark = null; look.Reset(); return; }
        bool dark = look.WantDark(s.Elev, s.Pos, s.HasBlind, !sunOnly && s.Lights, s.Bri, s.Sat, Cfg.Tuned, lookDark == null ? Theme.Dark : null);
        if (dark != lookDark) {
            if (!Look.Shows(dark)) {   // already showing it (apps, stock wallpaper): nothing to switch
                Log.Write("theme: " + (dark ? "dark" : "light"));
                Look.SetDark(dark);
                tray.Icon = TrayIcon();
            }
            lookDark = dark;
        }
    }
}
