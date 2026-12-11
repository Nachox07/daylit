// Sleep Screens with a wait, a guard against an accidental wake and a wake when a keyboard or mouse comes back.
// The decisions are in Rules.cs (SleepScreensRule, DeviceWake); this file runs them. mac/Sources/Daylit/SleepScreens.swift is the twin.
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Threading;
using WF = System.Windows.Forms;

namespace Daylit;

/// What choosing Sleep Screens did.
enum SleepKind { Slept, Waiting, Cancelled, Failed }
readonly record struct SleepResult(SleepKind Kind, int Seconds = 0, string? Why = null);

/// Sleep Screens: waits `sleepScreens.delay` seconds (so the keyboard and mouse can be switched off first), sleeps the displays,
/// then watches for two things while they sleep. A wake within 2 s that no key press belongs to is put back to sleep once (a touch
/// or nudge right after the click). A keyboard or mouse that disconnected within a minute of the sleep and connects again wakes
/// them. Every timer and retry carries the sleep's session number: one from an earlier sleep does nothing. The power calls
/// (they can block for seconds) run off the UI thread.
sealed class SleepScreensFlow {
    readonly Dispatcher ui;
    readonly Func<Config> config;
    readonly Action<bool> showWaiting;
    readonly Action<string> say;
    DispatcherTimer? timer;
    SleepWatch? watch;
    DeviceWake devices = new(false);
    readonly Stopwatch clock = Stopwatch.StartNew();
    double sleptAt, lastKey = double.NegativeInfinity;
    int session;   // bumped when a sleep starts and when one ends
    bool asleep, retried, wakingItself, sawOff;

    /// True during the wait: the menu offers Cancel Sleep screens and the tray icon is a moon.
    public bool Waiting { get; private set; }

    public SleepScreensFlow(Dispatcher ui, Func<Config> config, Action<bool> showWaiting, Action<string> say) {
        this.ui = ui; this.config = config; this.showWaiting = showWaiting; this.say = say;
    }

    /// Choosing Sleep Screens from the shortcut: starts the wait, or cancels it when one is running. A menu item built during the
    /// wait calls `Cancel()` and one built before it calls this with `cancelIfWaiting: false`, so a stale item never does the
    /// opposite of its title. With a wait of 0 the displays sleep at once.
    public SleepResult Request(bool cancelIfWaiting = true) {
        var cfg = config();
        int delay = cfg.SleepDelay;
        if (Waiting) {
            if (!cancelIfWaiting) return new(SleepKind.Waiting, delay);
            Cancel();
            return new(SleepKind.Cancelled);
        }
        if (delay == 0) return SleepNow(cfg);
        Waiting = true; showWaiting(true);
        Log.Write($"display sleep: waiting {delay} s before sleeping the screens; choosing Sleep screens again cancels");
        var t = timer = new DispatcherTimer(DispatcherPriority.Normal, ui) { Interval = TimeSpan.FromSeconds(delay) };
        t.Tick += (_, _) => {
            t.Stop();
            if (timer != t || !Waiting) return;
            timer = null; Waiting = false; showWaiting(false);
            SleepNow(config());
        };
        t.Start();
        return new(SleepKind.Waiting, delay);
    }

    /// Only cancels: does nothing when no wait is running.
    public void Cancel() {
        if (!Waiting) return;
        timer?.Stop(); timer = null; Waiting = false; showWaiting(false);
        Log.Write("display sleep: cancelled before the screens slept");
    }

    SleepResult SleepNow(Config cfg) {
        End();
        int id = session;
        // Watching starts before the displays sleep: the keyboard or mouse may be switched off right after. Without the display
        // state it cannot tell a wake from a sleep, so it is not installed at all.
        var w = new SleepWatch(OnDevice, OnKey, OnDisplayState);
        if (w.PowerOk) watch = w;
        else {
            w.Dispose();
            Log.Write("display sleep: Windows would not report the display state, so the wake guard and waking on a returning keyboard or mouse are off for this sleep");
            if (cfg.WakeOnDevices) say("Waking the screens when a keyboard or mouse comes back is not available right now.");
        }
        Task.Run(Win.SleepDisplays).ContinueWith(t => ui.BeginInvoke(() => Slept(id, cfg, t.IsCompletedSuccessfully ? t.Result : "Daylit could not put the screens to sleep.")));
        return new(SleepKind.Slept);
    }

    void Slept(int id, Config cfg, string? why) {
        if (id != session) return;   // ended or replaced while the call ran
        if (why != null) { End(); say(why); return; }
        if (watch == null) return;   // nothing to watch with
        asleep = true; retried = false; wakingItself = false; sawOff = false;
        sleptAt = clock.Elapsed.TotalSeconds; lastKey = double.NegativeInfinity;
        devices = new DeviceWake(cfg.WakeOnDevices);
        devices.SleepBegan();
        Log.Write($"display sleep: screens asleep; guard on for {(int)SleepScreensRule.GuardWindow} s{(cfg.WakeOnDevices ? $", waking when a keyboard or mouse switched off within {(int)DeviceWake.ArmWindow} s comes back" : "")}");
    }

    void OnKey() => lastKey = clock.Elapsed.TotalSeconds;

    /// A keyboard or mouse connected or disconnected.
    void OnDevice(bool arrived, string id, string kind) {
        if (!asleep) return;
        double after = clock.Elapsed.TotalSeconds - sleptAt;
        if (!arrived) {
            devices.Removed(id, after);
            if (devices.Armed.Contains(id)) Log.Write($"display sleep: a {kind} disconnected {(int)after} s after sleeping; the screens wake when it connects again");
        } else if (devices.Added(id)) Wake($"a {kind} connected again");
    }

    /// Windows says the display is off (state 0) or on (1, or 2 dimmed). The first message after the watch starts is the
    /// state from before the sleep, so an "on" only counts once an "off" has been seen.
    void OnDisplayState(int state) {
        if (!asleep) return;
        if (state == 0) { sawOff = true; return; }
        if (!sawOff) return;
        int id = session; double wakeAt = clock.Elapsed.TotalSeconds;   // the 2 s guard is measured to this moment
        // A short pause: the key that woke the screens may be counted a moment after the message.
        var t = new DispatcherTimer(DispatcherPriority.Normal, ui) { Interval = TimeSpan.FromMilliseconds(150) };
        t.Tick += (_, _) => { t.Stop(); Judge(id, wakeAt); };
        t.Start();
    }

    bool KeyPressed(double wakeAt) {
        double now = clock.Elapsed.TotalSeconds;
        return SleepScreensRule.KeyDuringWake(double.IsFinite(lastKey) ? now - lastKey : null, now - wakeAt);
    }

    /// Within the guard window and no key press: back to sleep, once. Otherwise they stay on.
    void Judge(int id, double wakeAt) {
        if (!asleep || id != session) return;
        if (wakingItself) { Log.Write("display sleep: the screens woke"); End(); return; }
        double after = wakeAt - sleptAt;
        bool key = KeyPressed(wakeAt);
        if (!SleepScreensRule.ShouldSleepAgain(after, key, retried)) {
            Log.Write($"display sleep: the screens woke {after:0.0} s after sleeping ({(key ? "a key press" : "not within the guard or already retried")}); leaving them on");
            End(); return;
        }
        retried = true; sawOff = false;
        Log.Write($"display sleep: the screens woke {after:0.0} s after sleeping with no key press; putting them back to sleep once");
        var t = new DispatcherTimer(DispatcherPriority.Normal, ui) { Interval = TimeSpan.FromMilliseconds(300) };
        t.Tick += (_, _) => {
            t.Stop();
            if (!asleep || id != session) return;
            if (KeyPressed(wakeAt)) { Log.Write("display sleep: a key was pressed meanwhile; leaving the screens on"); End(); return; }
            Task.Run(Win.SleepDisplays).ContinueWith(r => ui.BeginInvoke(() => {
                if (id != session) return;
                var why = r.IsCompletedSuccessfully ? r.Result : "the call failed";
                if (why != null) { Log.Write($"display sleep: could not sleep them again: {why}"); End(); }
                else sleptAt = clock.Elapsed.TotalSeconds;
            }));
        };
        t.Start();
    }

    /// Wakes the displays the way a key press would: SC_MONITORPOWER -1, then a mouse move of zero.
    void Wake(string why) {
        wakingItself = true;
        int id = session;
        Task.Run(Win.WakeDisplays).ContinueWith(r => ui.BeginInvoke(() => {
            bool sent = r.IsCompletedSuccessfully && r.Result;
            Log.Write($"display sleep: {why}; waking the screens (SC_MONITORPOWER -1 and a zero mouse move{(sent ? "" : ", which Windows did not take")})");
            if (!sent && id == session) wakingItself = false;
        }));
    }

    /// Ends the watch of this sleep; anything still scheduled for it finds a newer session and does nothing.
    void End() {
        session++;
        asleep = false; wakingItself = false;
        devices.SleepEnded();
        watch?.Dispose(); watch = null;
    }
}

/// While the displays sleep: tells when a keyboard or mouse arrives or goes (raw input device notifications), which of the two
/// last gave input, and whether the display is on or off (the console display state). Lives on a message-only window.
sealed class SleepWatch : WF.NativeWindow, IDisposable {
    [StructLayout(LayoutKind.Sequential)] struct RawInputDevice { public ushort UsagePage, Usage; public uint Flags; public IntPtr Target; }
    [StructLayout(LayoutKind.Sequential)] struct DeviceListEntry { public IntPtr Device; public uint Type; }
    [DllImport("user32", SetLastError = true)] static extern bool RegisterRawInputDevices(RawInputDevice[] d, uint n, uint size);
    [DllImport("user32")] static extern uint GetRawInputData(IntPtr input, uint command, IntPtr data, ref uint size, uint headerSize);
    [DllImport("user32")] static extern uint GetRawInputDeviceInfoW(IntPtr device, uint command, IntPtr data, ref uint size);
    [DllImport("user32")] static extern uint GetRawInputDeviceList([Out] DeviceListEntry[]? list, ref uint count, uint size);
    [DllImport("user32", SetLastError = true)] static extern IntPtr RegisterPowerSettingNotification(IntPtr recipient, ref Guid setting, uint flags);
    [DllImport("user32")] static extern bool UnregisterPowerSettingNotification(IntPtr handle);
    static Guid DisplayState = new("6FE69556-704A-47A0-8F24-C28D936FDA47");   // GUID_CONSOLE_DISPLAY_STATE

    readonly Action<bool, string, string> onDevice;
    readonly Action onKey;
    readonly Action<int> onDisplay;
    readonly Dictionary<IntPtr, (string id, string kind)> known = [];
    IntPtr powerHandle;

    public SleepWatch(Action<bool, string, string> onDevice, Action onKey, Action<int> onDisplay) {
        this.onDevice = onDevice; this.onKey = onKey; this.onDisplay = onDisplay;
        CreateHandle(new WF.CreateParams { Parent = new IntPtr(-3) });   // HWND_MESSAGE
        // Keyboards and mice (generic desktop usages 6 and 2), also while another app has the focus (RIDEV_INPUTSINK), and told
        // when one arrives or goes (RIDEV_DEVNOTIFY). Raw input only says which kind of device sent something, never what.
        var dev = new[] { new RawInputDevice { UsagePage = 1, Usage = 6, Flags = 0x100 | 0x2000, Target = Handle },
                          new RawInputDevice { UsagePage = 1, Usage = 2, Flags = 0x100 | 0x2000, Target = Handle } };
        if (!RegisterRawInputDevices(dev, (uint)dev.Length, (uint)Marshal.SizeOf<RawInputDevice>())) Log.Write("display sleep: Windows would not report keyboards and mice coming and going");
        // The devices there are now, so that one going away is known by name even though its handle is gone by then.
        uint n = 0, size = (uint)Marshal.SizeOf<DeviceListEntry>();
        if (GetRawInputDeviceList(null, ref n, size) == 0 && n > 0) {
            var list = new DeviceListEntry[n];
            if (GetRawInputDeviceList(list, ref n, size) is not uint.MaxValue)
                foreach (var e in list.Take((int)n)) Learn(e.Device);
        }
        powerHandle = RegisterPowerSettingNotification(Handle, ref DisplayState, 0 /* DEVICE_NOTIFY_WINDOW_HANDLE */);
    }

    /// Whether Windows will report the display state; without it the watch cannot tell a wake from a sleep.
    public bool PowerOk => powerHandle != IntPtr.Zero;

    /// Remembers a keyboard or mouse by its device path. Other kinds of device are left out.
    (string id, string kind)? Learn(IntPtr device) {
        var info = Marshal.AllocHGlobal(32);
        try {
            Marshal.WriteInt32(info, 0, 32);
            uint size = 32;
            if (GetRawInputDeviceInfoW(device, 0x2000000b /* RIDI_DEVICEINFO */, info, ref size) == uint.MaxValue) return null;
            int type = Marshal.ReadInt32(info, 4);   // RIM_TYPEMOUSE 0, RIM_TYPEKEYBOARD 1, RIM_TYPEHID 2
            if (type is not (0 or 1)) return null;
            uint chars = 0;
            GetRawInputDeviceInfoW(device, 0x20000007 /* RIDI_DEVICENAME */, IntPtr.Zero, ref chars);
            if (chars == 0) return null;
            var name = Marshal.AllocHGlobal((int)chars * 2);
            try {
                if (GetRawInputDeviceInfoW(device, 0x20000007, name, ref chars) == uint.MaxValue) return null;
                var who = (Marshal.PtrToStringUni(name) ?? "", type == 1 ? "keyboard" : "mouse");
                known[device] = who;
                return who;
            } finally { Marshal.FreeHGlobal(name); }
        } finally { Marshal.FreeHGlobal(info); }
    }

    protected override void WndProc(ref WF.Message m) {
        switch (m.Msg) {
            case 0x00FE: {   // WM_INPUT_DEVICE_CHANGE: wParam 1 arrived, 2 removed
                bool arrived = m.WParam.ToInt64() == 1;
                var who = arrived ? Learn(m.LParam) : known.Remove(m.LParam, out var w) ? w : ((string, string)?)null;
                if (who is { } d && d.Item1 != "") onDevice(arrived, d.Item1, d.Item2);
                break;
            }
            case 0x00FF: {   // WM_INPUT: only whether a keyboard sent something matters
                uint size = 0, header = (uint)(8 + 2 * IntPtr.Size);
                var buf = Marshal.AllocHGlobal((int)header);
                try {
                    size = header;
                    if (GetRawInputData(m.LParam, 0x10000005 /* RID_HEADER */, buf, ref size, header) != uint.MaxValue)
                        if (Marshal.ReadInt32(buf, 0) == 1 /* RIM_TYPEKEYBOARD */) onKey();
                } finally { Marshal.FreeHGlobal(buf); }
                break;
            }
            case 0x0218 when m.WParam.ToInt64() == 0x8013 && m.LParam != IntPtr.Zero: {   // WM_POWERBROADCAST / PBT_POWERSETTINGCHANGE
                var setting = Marshal.PtrToStructure<Guid>(m.LParam);
                if (setting == DisplayState && Marshal.ReadInt32(m.LParam, 16) >= 1) onDisplay(Marshal.ReadByte(m.LParam, 20));   // 0 off, 1 on, 2 dimmed
                break;
            }
        }
        base.WndProc(ref m);
    }

    public void Dispose() {
        if (powerHandle != IntPtr.Zero) { UnregisterPowerSettingNotification(powerHandle); powerHandle = IntPtr.Zero; }
        if (Handle != IntPtr.Zero) {
            var gone = new[] { new RawInputDevice { UsagePage = 1, Usage = 6, Flags = 0x1 /* RIDEV_REMOVE */ }, new RawInputDevice { UsagePage = 1, Usage = 2, Flags = 0x1 } };
            RegisterRawInputDevices(gone, (uint)gone.Length, (uint)Marshal.SizeOf<RawInputDevice>());
            DestroyHandle();
        }
    }
}
