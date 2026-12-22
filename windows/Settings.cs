// The settings window: source, location, levels per monitor and Home Assistant, saved into
// config.json without touching anything else in it (ConfigPatch). Same fields as the Mac one.
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using WI = System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Daylit;

sealed class SettingsWindow : Window {
    static SettingsWindow? open;

    /// Opens the window, or brings the open one forward.
    public static void Open(Controller app, string? pane = null) {
        if (open != null) { if (pane != null) open.Select(pane); open.Activate(); return; }
        open = new SettingsWindow(app, null, pane);
        open.Closed += (_, _) => open = null;
        open.Show();
        open.Activate();
    }

    readonly Controller app;
    readonly ComboBox source = new() { MinWidth = 220 };
    readonly TextBlock sourceHint = Hint("");
    readonly TextBox lat = new(), lon = new();
    readonly TextBlock sunNow = Hint("");
    readonly Button locate = new() { Content = "Locate me" };
    readonly TextBox haUrl = new(), cover = new(), lights = new(), autoSwitch = new(), sun = new(), daylightSensor = new();
    readonly TextBlock lightStatus = Hint("");
    readonly TextBox sleepDelayBox = new() { Width = 56, MaxLength = 3, VerticalContentAlignment = VerticalAlignment.Center };
    readonly CheckBox sleepWakeBox = new() { Content = "Wake when a keyboard or mouse comes back", Margin = new Thickness(0, 6, 0, 2) };
    int sleepDelayShown = SleepScreensRule.DefaultDelay;   // what the file said, and what the box shows after a refused entry
    readonly TextBlock pushStatus = Hint("");   // read-only: homeAssistant.push is a config-file option and is never rewritten
    readonly CheckBox checkUpdatesBox = new() { Content = "Automatically check for updates", Margin = new Thickness(0, 2, 0, 2) };
    bool syncingToggles;
    readonly Button test = new() { Content = "Test connection" };
    readonly TextBlock tokenState = Hint("");
    string tokenName = "daylit-home-assistant";
    string haUrlLoaded = "";   // the address the file held when the window loaded: a different one typed here is an edit made in this window
    CheckBox? lookBox;
    readonly StackPanel monitors = new();
    readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
    readonly List<(Mon mon, TextBox label, Slider day, Slider blind, Slider night, TextBlock now, TextBlock caption, bool haLevels, TextBox? contrast,
                   TextBox nightLights, FrameworkElement nightLightsRow, string contrastLoaded, string nightLightsLoaded, TextBox? dim, string dimLoaded, CheckBox? soft, bool softLoaded)> rows = new();
    string? opened;
    SettingsEdit? loadedEdit;   // what the window wrote as it was loaded: what a three-way merge compares it against
    List<ConfigConflict> conflictList = [];   // what Save found: values the file changed that the user changed too
    (List<ConfigConflict> Conflicts, bool KeepMine)? answered;   // the user's answer to the conflicts shown: it covers exactly those
    readonly Dictionary<string, string> matchTexts = new();   // by Mon.Key: the entry's match as the file writes it, or the match Save creates it with
    readonly HashSet<string> shownEntries = new();   // the config entries the cards stand for
    string? loadProblem;   // why the file did not load cleanly: Save is off until it does
    enum Conflict { None, ReloadAsked, Fields }
    Conflict conflict;     // the file changed (or a reload was asked) while there are unsaved edits
    bool closeConfirmed;   // the window may close without asking (it was saved, discarded or has nothing unsaved)
    readonly HashSet<string> shownMons = new();   // the external monitors the cards were built for (a card of an unplugged monitor stays while it has edits)
    HashSet<string> seenMons = new();             // the external monitors connected at the last look
    readonly Border banner = new() { Visibility = Visibility.Collapsed, Padding = new Thickness(32, 10, 32, 10), BorderThickness = new Thickness(0, 0, 0, 1) };
    readonly TextBlock bannerText = new() { TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
    readonly Button bannerFirst = new() { Margin = new Thickness(8, 0, 0, 0), Padding = new Thickness(12, 3, 12, 3) };
    readonly Button bannerSecond = new() { Margin = new Thickness(8, 0, 0, 0), Padding = new Thickness(12, 3, 12, 3) };
    /// The evening warmth controls of each monitor shown, by Mon.Key: the strength box, the "only after sunset" switch, and what each held on load.
    readonly Dictionary<string, (Slider slider, double loaded, CheckBox night, bool nightLoaded)> warm = new();   // loaded: the slider's own position at load, so an untouched one keeps the file's value
    /// The color pickers of each monitor shown, by Mon.Key.
    readonly Dictionary<string, ColorBoxes> colors = new();

    /// A monitor's color pickers: profile and (when the monitor lists presets over DDC) preset, each once, or for light
    /// and dark mode. A part that is not shown keeps the file's value, as an untouched box does elsewhere in this window.
    sealed class ColorBoxes {
        public readonly ComboBox Profile = new(), ProfileDark = new(), Preset = new(), PresetDark = new();
        public readonly CheckBox ByAppearance = new() { Content = "Switch with light and dark mode", Margin = new Thickness(0, 4, 0, 4) };
        public FrameworkElement ProfileRow = null!, ProfileDarkRow = null!, PresetRow = null!, PresetDarkRow = null!;
        public StackPanel Panel = null!;
        public bool ProfileShown, PresetShown;
        public string? LoadedProfile, LoadedProfileDark;
        public int? LoadedPreset, LoadedPresetDark;
        public bool Shown => ProfileShown || PresetShown;
    }

    static string? Pick(ComboBox box) => (box.SelectedItem as ComboBoxItem)?.Tag as string;

    /// Fills a picker: "Don't change" first, then the choices; a value from the file that is not among them stays pickable.
    static void Fill(ComboBox box, IEnumerable<(string tag, string text)> choices, string? selected, string missing) {
        box.Items.Clear();
        box.Items.Add(new ComboBoxItem { Content = "Don't change", Tag = null });
        var list = choices.ToList();
        if (selected != null && !list.Any(c => ColorRule.Same(c.tag, selected))) list.Add((selected, selected + " " + missing));
        foreach (var (tag, text) in list) box.Items.Add(new ComboBoxItem { Content = text, Tag = tag });
        int at = selected == null ? 0 : list.FindIndex(c => ColorRule.Same(c.tag, selected)) + 1;
        box.SelectedIndex = Math.Max(0, at);
    }

    /// The profiles in the color folder, read once per Settings window (it opens each file) and off the UI thread; every
    /// monitor's pickers wait for the same read.
    Task<string[]> profileNames = Task.FromResult(Array.Empty<string>());

    /// `blocked`: why this monitor gets no color pickers (its file entry or screen name is shared), or null. Its keys in
    /// the file are kept as they are.
    ColorBoxes BuildColor(Mon m, MonitorConfig? spec, string? blocked) {
        var cb = new ColorBoxes {
            LoadedProfile = spec?.ColorProfile, LoadedProfileDark = spec?.ColorProfileDark,
            LoadedPreset = spec?.ColorPreset, LoadedPresetDark = spec?.ColorPresetDark };
        cb.ByAppearance.IsChecked = spec?.ColorByAppearance == true;
        cb.ProfileRow = Field("Color profile", cb.Profile); cb.ProfileDarkRow = Field("Dark mode profile", cb.ProfileDark);
        cb.PresetRow = Field("Color preset", cb.Preset); cb.PresetDarkRow = Field("Dark mode preset", cb.PresetDark);
        cb.Panel = new StackPanel();
        foreach (var e in new UIElement[] { cb.ProfileRow, cb.PresetRow, cb.ByAppearance, cb.ProfileDarkRow, cb.PresetDarkRow }) cb.Panel.Children.Add(e);
        if (blocked != null) cb.Panel.Children.Add(Hint(blocked));
        colors[m.Key] = cb;
        cb.ByAppearance.Checked += (_, _) => ColorLayout(cb);
        cb.ByAppearance.Unchecked += (_, _) => ColorLayout(cb);
        ColorLayout(cb);
        if (blocked != null) return cb;
        bool Current() => colors.TryGetValue(m.Key, out var now) && ReferenceEquals(now, cb);
        void ShowNames(string[] names) {
            if (!Current() || names.Length == 0) return;
            var choices = names.Select(n => (n, n));
            FillClean(m.Key, true, () => {
                Fill(cb.Profile, choices, spec?.ColorProfile, "(not installed)");
                Fill(cb.ProfileDark, choices, spec?.ColorProfileDark, "(not installed)");
            });
            cb.ProfileShown = true;
            ColorLayout(cb); Refresh();
        }
        // The presets a monitor lists come from a DDC capabilities request (seconds): asked off the UI thread.
        void ShowPresets(List<int>? presets) {
            if (!Current() || presets == null || presets.Count == 0) return;
            var list = presets.Select(v => (v.ToString(), ColorRule.PresetName(v))).ToList();
            FillClean(m.Key, false, () => {
                Fill(cb.Preset, list, spec?.ColorPreset?.ToString(), "(not listed)");
                Fill(cb.PresetDark, list, spec?.ColorPresetDark?.ToString(), "(not listed)");
            });
            cb.PresetShown = true;
            ColorLayout(cb); Refresh();
        }
        if (profileNames.IsCompleted) ShowNames(profileNames.Result);
        else profileNames.ContinueWith(t => { if (t.IsCompletedSuccessfully) Dispatcher.BeginInvoke(() => ShowNames(t.Result)); });
        if (FixedNow != null) ShowPresets(ColorPresets.For(m.D));
        else if (!m.D.Hdr) Task.Run(() => ColorPresets.For(m.D)).ContinueWith(t => { if (t.IsCompletedSuccessfully) Dispatcher.BeginInvoke(() => ShowPresets(t.Result)); });
        return cb;
    }

    /// Rows: one choice, or a light and a dark one; titles say which. Nothing shows for a part the monitor cannot do.
    static void ColorLayout(ColorBoxes cb) {
        bool by = cb.ByAppearance.IsChecked == true;
        static void Title(FrameworkElement row, string text) { if (row is Grid g && g.Children[0] is TextBlock t) t.Text = text; }
        Title(cb.ProfileRow, by ? "Light mode profile" : "Color profile");
        Title(cb.PresetRow, by ? "Light mode preset" : "Color preset");
        cb.ProfileRow.Visibility = cb.ProfileShown ? Visibility.Visible : Visibility.Collapsed;
        cb.ProfileDarkRow.Visibility = cb.ProfileShown && by ? Visibility.Visible : Visibility.Collapsed;
        cb.PresetRow.Visibility = cb.PresetShown ? Visibility.Visible : Visibility.Collapsed;
        cb.PresetDarkRow.Visibility = cb.PresetShown && by ? Visibility.Visible : Visibility.Collapsed;
        cb.ByAppearance.Visibility = cb.Shown ? Visibility.Visible : Visibility.Collapsed;
    }

    static string? ProfileOf(ComboBox box, bool shown, string? loaded) => shown ? Pick(box) : loaded;
    static int? PresetOf(ComboBox box, bool shown, int? loaded) => shown ? (Pick(box) is string t && int.TryParse(t, out var v) ? v : null) : loaded;

    static readonly (string tag, string text, string hint)[] Sources = [
        ("off", "Nothing (sliders only)", "Sliders and keyboard shortcuts only."),
        ("sun", "The sun", "Brighter by day, dimmer at night, from your location."),
        ("homeAssistant", "Home Assistant", "The sun, a blind and the room lights from Home Assistant. With a location, the sun takes over when Home Assistant is down."),
    ];

    readonly string path;
    /// A level as a whole number, rounded as macOS does: a 62.75 in the file is saved as 63, not cut to 62.
    static int Whole(double v) => SettingsRule.Percent(v);
    /// A level from the file as the slider takes it: finite and within 0 to 100, so a bad file never breaks the page.
    static double SliderLevel(double? v, double fallback) => v is double d ? (double.IsFinite(d) ? Math.Clamp(d, 0, 100) : fallback) : fallback;
    /// Snapshots: a fixed time, so "Sun now" and the previews do not change between runs.
    public static DateTimeOffset? FixedNow;
    /// Snapshots: a made-up token state, so the machine that renders them does not matter.
    public static bool? FixedTokenStored;
    public static bool? FixedOnBattery;   // snapshots: not this PC's power source

    /// `path` is the config file to edit; snapshots pass a made-up one.
    public SettingsWindow(Controller app, string? path = null, string? pane = null) {
        this.app = app;
        this.path = path ?? Config.PathName;
        Title = "Daylit settings";
        Width = 860; Height = 620; MinWidth = 700; MinHeight = 460;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = Palette.Ui; FontSize = 14;

        foreach (var s in Sources) source.Items.Add(new ComboBoxItem { Content = s.text, Tag = s.tag });
        source.SelectionChanged += (_, _) => SourceChanged();
        lat.TextChanged += (_, _) => Refresh(); lon.TextChanged += (_, _) => Refresh();
        lights.TextChanged += (_, _) => Refresh();   // the Lights on rows come and go with the lights entity
        cover.TextChanged += (_, _) => RebuildCurves();   // the chart's closed-blind line comes and goes with it
        locate.Click += async (_, _) => await Locate();
        test.Click += async (_, _) => await Test();

        // Panes, one per sidebar entry, in the Mac's order: Brightness, Automatic, Home Assistant, Appearance, General (the Screens group is macOS only).
        var brightnessPane = Pane(monitors);
        var automaticPane = Pane(Card(null, Field("Brightness follows", source), sourceHint),
            Card("Location", Field("Latitude", lat, "51.48"), Field("Longitude", lon, "0.00"), Row(locate, sunNow),
                 Hint("City level is enough. Daylit saves two decimals (about 1 km) and computes the sun on this PC.")),
            brightnessCard = Card("When the screens brighten", dayCurve,
                 Hint("Brightness through today. Drag a handle sideways to choose how high the sun must be for full brightness, and how low for the night level."),
                 new Expander { Header = "Exact values", Margin = new Thickness(0, 8, 0, 0),
                                Content = TuningRows(TuningField.Tuning.Where(f => f.Group == "brightness")) }));
        var token = new Button { Content = "Token…", Margin = new Thickness(8, 0, 0, 0) };
        token.Click += (_, _) => AskToken();
        var haPane = Pane(Card("Connection", Field("URL", haUrl, "http://homeassistant.local:8123", example: false), Row(test, token), tokenState),
            Card("Room", Field("Blind", cover, "cover.office_blind"), Field("Lights", lights, "light.office"),
                 Field("Automatic switch", autoSwitch, "input_boolean.daylit_auto"), Field("Sun", sun, "sun.sun"),
                 Hint("All optional. Entity ids as shown in Home Assistant → Settings → Entities. Per-monitor helpers stay in the config file.")),
            Card("Updates", pushStatus),
            Card("Clouds", Field("Daylight sensor", daylightSensor, "sensor.solar_power"), lightStatus,
                 Hint("Optional. Solar panel power, or an outdoor light sensor: on a cloudy day the monitors stay dimmer. Daylit learns what a clear sky reads from the sensor's last 10 days in Home Assistant. Needs a location.")));
        // The sensor's state, live from the app while the window is open.
        void ShowLightStatus() { lightStatus.Text = app.LightStatus ?? ""; lightStatus.Visibility = app.LightStatus == null ? Visibility.Collapsed : Visibility.Visible; }
        ShowLightStatus();
        app.LightStatusChanged += ShowLightStatus;
        Closed += (_, _) => app.LightStatusChanged -= ShowLightStatus;
        // The live-updates line follows the connection while the window is open.
        void ShowPushStatus() => pushStatus.Text = app.PushStatusLine();
        ShowPushStatus();
        var pushTimer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        pushTimer.Tick += (_, _) => { ShowPushStatus(); CheckMonitors(); };   // also with automatic brightness off, when no tick reports a change
        pushTimer.Start();
        Closed += (_, _) => pushTimer.Stop();
        // The chart's "right now" follows each tick while the window is open.
        void ShowLive() { CheckMonitors(); (dayCurve.Content as BrightnessChart)?.Update(); }
        app.LiveChanged += ShowLive;
        Activated += (_, _) => ShowTokenState(tokenName);   // the token dialog may have saved one meanwhile
        Closed += (_, _) => app.LiveChanged -= ShowLive;
        Closed += (_, _) => app.EndShortcutEdit();   // a shortcut box may still have held the hotkeys released
        var look = new CheckBox { Content = "Light or dark mode from daylight", IsChecked = Settings.AutoLook, Margin = new Thickness(0, 2, 0, 2) };
        OnToggle(look, app.SetLook);
        var pause = new CheckBox { Content = "Pause on battery", IsChecked = app.PauseOnBattery, Margin = new Thickness(0, 2, 0, 2),
                                   Visibility = Win.HasBattery ? Visibility.Visible : Visibility.Collapsed };
        OnToggle(pause, app.SetPause);
        var login = new CheckBox { Content = "Open at sign-in", IsChecked = Win.StartsWithWindows, Margin = new Thickness(0, 2, 0, 2) };
        OnToggle(login, on => Win.StartsWithWindows = on);
        lookBox = look;
        var openFile = new Button { Content = "Open config file" };
        openFile.Click += (_, _) => app.OpenConfig();
        OnToggle(roomBox, _ => RefreshTuningRows());
        var appearancePane = Pane(Card(null, look, roomBox,
                Hint("Windows has no automatic light/dark mode of its own; this follows the sun, and with Home Assistant your blind and lights.")),
            Card("Today's sun", themeCurve, Hint("Drag a line: light mode once the sun is above the orange one, dark below the purple one. Times are for today.")),
            Card(null, new Expander { Header = "Exact values", Content = TuningRows(TuningField.Appearance) }));
        // General: everything here applies the moment it is changed (nothing waits for Save).
        OnToggle(checkUpdatesBox, ApplyCheckUpdates);
        OnToggle(sleepWakeBox, _ => ApplySleepScreens());
        AutomationProperties.SetName(sleepDelayBox, "Wait before sleeping, in seconds (0 to 60)");
        sleepDelayBox.LostFocus += (_, _) => ApplySleepScreens();
        sleepDelayBox.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) ApplySleepScreens(); };
        var checkNow = new Button { Content = "Check now", HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 6, 0, 0) };
        checkNow.Click += (_, _) => app.CheckUpdatesNow();
        var reload = new Button { Content = "Reload config", Margin = new Thickness(8, 0, 0, 0) };
        reload.Click += (_, _) => ReloadConfig();
        var generalPane = Pane(Card("About", AboutRow()),
            Card("Startup", login, pause),
            Card("Sleep screens", new StackPanel { Orientation = Orientation.Horizontal, Children = {
                    new TextBlock { Text = "Wait before sleeping", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 10, 0) },
                    sleepDelayBox, new TextBlock { Text = "seconds (0 to 60)", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) } } },
                 sleepWakeBox,
                 Hint("Sleep screens waits this long, so you can switch off a Bluetooth keyboard or mouse first; choose it again, or press its shortcut again, to cancel. If the screens wake within 2 seconds from a mouse move or touch, Daylit puts them back to sleep once. A keyboard or mouse that disconnected while they slept wakes them when it connects again.")),
            Card("Updates", checkUpdatesBox, checkNow,
                 Hint("Once a day Daylit asks GitHub whether a newer version is out and shows it in the panel. Nothing about you or your setup is sent. Check now works either way.")),
            Card("Config", new StackPanel { Orientation = Orientation.Horizontal, Children = { openFile, reload } }, Hint(Config.DisplayPath),
                 Hint("Everything in Settings is saved there; other keys are kept. How often Daylit checks, when it counts as idle and how long hand-set levels survive a restart are under \"tuning\" → \"timing\" in the file. Reload config reads the file again and replaces what is typed in this window.")));

        panes.Add(("brightness", "Brightness", "\uE7F4", Color.FromRgb(0x2B, 0x88, 0xD8), brightnessPane));
        panes.Add(("automatic", "Automatic", "\uE706", Color.FromRgb(0xF7, 0x8C, 0x1E), automaticPane));
        panes.Add(("homeAssistant", "Home Assistant", "ha", Color.FromRgb(0x18, 0xBC, 0xF2), haPane));
        panes.Add(("appearance", "Appearance", "\uE771", Color.FromRgb(0x6E, 0x5B, 0xD6), appearancePane));
        audioPane = new AudioPane(() => { if (status.Text != ImmediateNote) Say("", false); UpdateFooter(); }, FixedAudio);
        Closed += (_, _) => audioPane.Open(false);
        panes.Add(("audio", "Audio", "\uE767", Color.FromRgb(0xE5, 0x48, 0x4D), Pane(audioPane.Root)));
        panes.Add(("shortcuts", "Keyboard shortcuts", "\uE765", Color.FromRgb(0x2E, 0xB8, 0x8A), BuildShortcutsPane()));
        panes.Add(("general", "General", "\uE713", Color.FromRgb(0x8A, 0x8A, 0x8A), generalPane));
        foreach (var p in panes) {
            var item = new ListBoxItem { Tag = p.key, Padding = new Thickness(10, 8, 10, 8), Content = new StackPanel {
                Orientation = Orientation.Horizontal, Children = {
                    p.glyph == "ha"
                        ? new Viewbox { Width = 17, Height = 17, Margin = new Thickness(0, 0, 11, 0), VerticalAlignment = VerticalAlignment.Center,
                                        Child = new System.Windows.Shapes.Path { Data = HaLogo, Fill = new SolidColorBrush(p.color) } }
                        : new TextBlock { Text = p.glyph, FontFamily = Palette.Icons, FontSize = 16, Foreground = new SolidColorBrush(p.color),
                                          VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) },
                    new TextBlock { Text = p.title, VerticalAlignment = VerticalAlignment.Center } } } };
            System.Windows.Automation.AutomationProperties.SetName(item, p.title);
            nav.Items.Add(item);
        }
        nav.ItemContainerStyle = NavItemStyle();
        nav.SelectionChanged += (_, _) => ShowPane();

        saveButton = new Button { Content = "Save", IsDefault = true, MinWidth = 90, Margin = new Thickness(8, 0, 0, 0), Style = AccentStyle() };
        saveButton.Click += (_, _) => Save();
        Closing += (_, e) => ConfirmClose(e);
        cancelButton = new Button { Content = "Cancel", IsCancel = true, MinWidth = 90, Margin = new Thickness(8, 0, 0, 0) };
        cancelButton.Click += (_, _) => Close();
        var footer = new Grid { Margin = new Thickness(32, 12, 32, 16) };
        footer.ColumnDefinitions.Add(new ColumnDefinition());
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Children = { cancelButton, saveButton } };
        Grid.SetColumn(buttons, 1);
        footer.Children.Add(status); footer.Children.Add(buttons);

        // Add the form before the footer so Tab follows the visible order.
        var right = new Grid();
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        right.RowDefinitions.Add(new RowDefinition());
        right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var bannerButtons = new StackPanel { Orientation = Orientation.Horizontal, Children = { bannerFirst, bannerSecond } };
        var bannerGrid = new Grid();
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition());
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(bannerButtons, 1);
        bannerGrid.Children.Add(new ScrollViewer { MaxHeight = 110, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = bannerText });   // there may be many conflicts
        bannerGrid.Children.Add(bannerButtons);
        banner.Child = bannerGrid;
        Grid.SetRow(paneTitle, 1); Grid.SetRow(paneHost, 2); Grid.SetRow(footer, 3);
        right.Children.Add(banner); right.Children.Add(paneTitle); right.Children.Add(paneHost); right.Children.Add(footer);
        var sidebar = new Border { Child = nav, Padding = new Thickness(8, 16, 8, 8), Width = 220 };
        var root = new Grid();
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        root.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(right, 1);
        root.Children.Add(sidebar); root.Children.Add(right);
        Content = root;
        Load();
        nav.SelectedIndex = Math.Max(0, panes.FindIndex(p => p.key == (pane ?? "brightness")));
    }

    /// Shows another sidebar page of the open window (the gear menu's Keyboard shortcuts… asks for its own).
    void Select(string key) { int i = panes.FindIndex(p => p.key == key); if (i >= 0) nav.SelectedIndex = i; }

    Button saveButton = null!, cancelButton = null!;
    const string ImmediateNote = "Changes apply right away.";
    string loadedBase = "";   // the pages' text as Load left it
    readonly Dictionary<string, (string Core, string Profile, string Preset)> loadedRows = new();   // each monitor card as it was loaded (monitors come and go while the window is open); the pickers separately: they fill in later
    string? baselineText;   // the file as the window last loaded it, card by card: what each edited value is compared with
    AudioDraft audio = new();   // the Audio lists being edited: saved by the one Save, like the other pages
    AudioPane audioPane = null!;
    /// Snapshots: made-up audio devices; otherwise the page reads Windows while it is open.
    public static AudioPageState? FixedAudio;

    // Narrator can change the checked state without raising Click.
    void OnToggle(CheckBox box, Action<bool> apply) {
        box.Checked += (_, _) => { if (!syncingToggles) apply(true); };
        box.Unchecked += (_, _) => { if (!syncingToggles) apply(false); };
    }

    // Loading or restoring a value must not write it back.
    void SyncToggles(Action update) {
        bool wasSyncing = syncingToggles;
        syncingToggles = true;
        try { update(); }
        finally { syncingToggles = wasSyncing; }
    }

    /// Everything typed in the pages except the monitor cards, as one text: it differs from what Load left when there is something to save.
    string BaseSignature() => string.Join("|", new[] { SourceTag, lat.Text, lon.Text, haUrl.Text, cover.Text, lights.Text, autoSwitch.Text, sun.Text, daylightSensor.Text,
        roomBox.IsChecked.ToString(), string.Join(",", tuneRows.OrderBy(r => r.Key).Select(r => r.Key + "=" + r.Value.box.Text)) });

    /// One monitor card's text: the levels and boxes, the warmth and the color pickers (Save writes them, so a change there is an unsaved edit).
    (string Core, string Profile, string Preset) RowSignature(string key) {
        var r = rows.FirstOrDefault(x => x.mon.Key == key);
        if (r.mon == null) return ("", "", "");
        return (string.Join("/", r.label.Text, r.day.Value, r.blind.Value, r.night.Value, r.contrast?.Text, r.nightLights.Text, r.dim?.Text, r.soft?.IsChecked,
                    warm.TryGetValue(key, out var w) ? w.slider.Value + "/" + w.night.IsChecked : "", colors.TryGetValue(key, out var a) ? a.ByAppearance.IsChecked : null),
                colors.TryGetValue(key, out var c) ? string.Join("/", Pick(c.Profile), Pick(c.ProfileDark)) : "",
                colors.TryGetValue(key, out var d) ? string.Join("/", Pick(d.Preset), Pick(d.PresetDark)) : "");
    }

    void RebaseRows() { loadedRows.Clear(); foreach (var r in rows) loadedRows[r.mon.Key] = RowSignature(r.mon.Key); }
    bool RowDirty(string key) => !loadedRows.TryGetValue(key, out var l) || l != RowSignature(key);
    bool SettingsDirty => loadedBase != "" && (BaseSignature() != loadedBase || rows.Any(r => RowDirty(r.mon.Key)));
    bool Dirty => SettingsDirty || (loadedBase != "" && audio.AnyChanged);
    bool CanSave => SettingsRule.CanSave(loadProblem, conflict != Conflict.None);

    /// The color pickers fill in after the window opens (profiles and presets are read in the background): that is not an edit.
    void FillClean(string key, bool profile, Action fill) {
        fill();
        // Only the part of the card's loaded signature that this picker owns follows what it now shows (the profile and the preset arrive separately): whatever the user changed on the card
        // before they arrived stays an edit, and a pick made afterwards is compared with what was loaded.
        if (loadedBase != "" && loadedRows.TryGetValue(key, out var l)) { var now = RowSignature(key); loadedRows[key] = profile ? (l.Core, now.Profile, l.Preset) : (l.Core, l.Profile, now.Preset); }
        UpdateFooter();
    }

    /// On General and Keyboard shortcuts nothing waits for Save: the footer says so and only offers Close, unless another page has edits that would be lost.
    void UpdateFooter() {
        bool atOnce = (nav.SelectedItem as ListBoxItem)?.Tag as string is "general" or "shortcuts";
        bool dirty = Dirty;
        saveButton.Visibility = atOnce && !dirty ? Visibility.Collapsed : Visibility.Visible;
        saveButton.IsEnabled = CanSave;   // off while the config has a problem or a changed-file question is open
        saveButton.IsDefault = !atOnce;   // on an at-once page Return must not save and close
        cancelButton.Content = atOnce ? "Close" : "Cancel";
        if (status.Text == ImmediateNote || status.Text == "") {
            status.Text = atOnce ? (dirty ? "This page applies right away. Other pages have unsaved changes." : ImmediateNote) : "";
            status.Foreground = Palette.Secondary;
        }
    }

    /// "Automatically check for updates" applies at once, writing only that key; the window's copy of the file follows, so the next Save does not mistake it for someone else's edit.
    void ApplyCheckUpdates(bool on) {
        void Revert() => SyncToggles(() => checkUpdatesBox.IsChecked = !on);
        try {
            string? now = File.Exists(path) ? File.ReadAllText(path) : null;
            if (now != opened) { Revert(); Say("config.json changed while this window was open. Reload config shows the new file.", true); return; }
            // Comments cannot be kept by a rewrite: refuse, as Save would warn, and say how to do it by hand.
            if (now != null && ConfigPatch.HasComments(now)) {
                Revert();
                Say("config.json has comments, which this change would remove. Set \"checkUpdates\" with Open config file instead, or remove the comments.", true);
                return;
            }
            var text = ConfigPatch.SetCheckUpdates(on, now);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            string tmp = path + ".tmp";
            File.WriteAllText(tmp, text);
            File.Move(tmp, path, overwrite: true);
            opened = text;
            Log.Write($"settings: checkUpdates {(on ? "on" : "off")}");
            Say("", false);
            app.Reload(askToken: false);   // a change to this switch must not open the token dialog
            UpdateFooter();
        } catch (Exception e) {
            Revert();
            Say(e is InvalidDataException ? e.Message : "config.json could not be read or saved: " + e.Message, true);
        }
    }

    /// Applies the Sleep screens settings at once, writing only the `sleepScreens` block (the same care as ApplyCheckUpdates).
    void ApplySleepScreens() {
        int wait = int.TryParse(sleepDelayBox.Text.Trim(), out var typed) ? SleepScreensRule.Delay(typed) : sleepDelayShown;
        bool wake = sleepWakeBox.IsChecked == true;
        sleepDelayBox.Text = wait.ToString();
        try {
            string? now = File.Exists(path) ? File.ReadAllText(path) : null;
            var (cur, _) = Config.Load(path);
            if (wait == cur.SleepDelay && wake == cur.WakeOnDevices) return;   // nothing changed (also a focus change with no edit)
            if (now != opened) { Revert(cur); Say("config.json changed while this window was open. Reload config shows the new file.", true); return; }
            if (now != null && ConfigPatch.HasComments(now)) {
                Revert(cur);
                Say("config.json has comments, which this change would remove. Set \"sleepScreens\" with Open config file instead, or remove the comments.", true);
                return;
            }
            var text = ConfigPatch.SetSleepScreens(wait, wake, now);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            string tmp = path + ".tmp";
            File.WriteAllText(tmp, text);
            File.Move(tmp, path, overwrite: true);
            opened = text;
            sleepDelayShown = wait;
            Log.Write($"settings: sleepScreens delay {wait} s, wake on devices {(wake ? "on" : "off")}");
            Say("", false);
            app.Reload(askToken: false);
            UpdateFooter();
        } catch (Exception e) {
            var (cur, _) = Config.Load(path);
            Revert(cur);
            Say(e is InvalidDataException ? e.Message : "config.json could not be read or saved: " + e.Message, true);
        }
        void Revert(Config c) {
            sleepDelayShown = c.SleepDelay;
            sleepDelayBox.Text = c.SleepDelay.ToString();
            SyncToggles(() => sleepWakeBox.IsChecked = c.WakeOnDevices);
        }
    }

    readonly ListBox nav = new() { BorderThickness = new Thickness(0), Background = Brushes.Transparent };
    readonly ContentControl paneHost = new();
    readonly TextBlock paneTitle = new() { FontSize = 24, FontWeight = FontWeights.SemiBold, Margin = new Thickness(32, 20, 32, 8) };
    readonly List<(string key, string title, string glyph, Color color, FrameworkElement content)> panes = new();

    /// Windows 11 Settings style: a soft highlight and a short accent bar on the selected item, no solid block.
    static Style NavItemStyle() {
        var accent = Palette.Accent is SolidColorBrush a ? a.Color : Colors.DodgerBlue;
        string hover = Palette.Dark ? "#0FFFFFFF" : "#0A000000", selected = Palette.Dark ? "#15FFFFFF" : "#0F000000";
        return (Style)System.Windows.Markup.XamlReader.Parse($$"""
            <Style xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="ListBoxItem">
              <Setter Property="Margin" Value="0,1"/>
              <Setter Property="Template">
                <Setter.Value>
                  <ControlTemplate TargetType="ListBoxItem">
                    <Grid>
                      <Border x:Name="bg" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" CornerRadius="4" Background="Transparent" Padding="{TemplateBinding Padding}">
                        <ContentPresenter VerticalAlignment="Center"/>
                      </Border>
                      <Border x:Name="pill" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Width="3" Height="16" CornerRadius="1.5" HorizontalAlignment="Left"
                              Background="#{{accent.R:X2}}{{accent.G:X2}}{{accent.B:X2}}" Visibility="Collapsed"/>
                    </Grid>
                    <ControlTemplate.Triggers>
                      <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bg" Property="Background" Value="{{hover}}"/></Trigger>
                      <Trigger Property="IsSelected" Value="True">
                        <Setter TargetName="bg" Property="Background" Value="{{selected}}"/>
                        <Setter TargetName="pill" Property="Visibility" Value="Visible"/>
                      </Trigger>
                    </ControlTemplate.Triggers>
                  </ControlTemplate>
                </Setter.Value>
              </Setter>
            </Style>
            """);
    }

    /// The Home Assistant logo, from Material Design Icons (mdi:home-assistant, Apache-2.0). The name and logo
    /// are trademarks of the Open Home Foundation; Daylit uses them only to name what it connects to.
    static readonly Geometry HaLogo = Geometry.Parse("M21.8,13H20V21H13V17.67L15.79,14.88L16.5,15C17.66,15 18.6,14.06 18.6,12.9C18.6,11.74 17.66,10.8 16.5,10.8A2.1,2.1 0 0,0 14.4,12.9L14.5,13.61L13,15.13V9.65C13.66,9.29 14.1,8.6 14.1,7.8A2.1,2.1 0 0,0 12,5.7A2.1,2.1 0 0,0 9.9,7.8C9.9,8.6 10.34,9.29 11,9.65V15.13L9.5,13.61L9.6,12.9A2.1,2.1 0 0,0 7.5,10.8A2.1,2.1 0 0,0 5.4,12.9A2.1,2.1 0 0,0 7.5,15L8.21,14.88L11,17.67V21H4V13H2.25C1.83,13 1.42,13 1.42,12.79C1.43,12.57 1.85,12.15 2.28,11.72L11,3C11.33,2.67 11.67,2.33 12,2.33C12.33,2.33 12.67,2.67 13,3L17,7V6H19V9L21.78,11.78C22.18,12.18 22.59,12.59 22.6,12.8C22.6,13 22.2,13 21.8,13M7.5,12A0.9,0.9 0 0,1 8.4,12.9A0.9,0.9 0 0,1 7.5,13.8A0.9,0.9 0 0,1 6.6,12.9A0.9,0.9 0 0,1 7.5,12M16.5,12C17,12 17.4,12.4 17.4,12.9C17.4,13.4 17,13.8 16.5,13.8A0.9,0.9 0 0,1 15.6,12.9A0.9,0.9 0 0,1 16.5,12M12,6.9C12.5,6.9 12.9,7.3 12.9,7.8C12.9,8.3 12.5,8.7 12,8.7C11.5,8.7 11.1,8.3 11.1,7.8C11.1,7.3 11.5,6.9 12,6.9Z");

    /// Keyboard shortcuts: click a box, press the combination. A new combination is tried and saved at once (nothing waits for Save);
    /// one another app owns, or that clashes with another shortcut, is refused and the old one stays. Then the fixed shortcuts, not editable.
    FrameworkElement BuildShortcutsPane() {
        Shortcut up = Settings.Up, down = Settings.Down, theme = Settings.ThemeKey;
        var error = new TextBlock { Foreground = Palette.Error, TextWrapping = TextWrapping.Wrap, FontSize = 12, Margin = new Thickness(0, 4, 0, 0), Visibility = Visibility.Collapsed };
        void Fail(string? msg) { error.Text = msg ?? ""; error.Visibility = msg == null ? Visibility.Collapsed : Visibility.Visible; }
        var boxes = new TextBox[3];
        Button? outside = null;   // where Escape sends the focus: not a recording box, which would start recording on focus
        void Show() { boxes[0].Text = up.ToString(); boxes[1].Text = down.ToString(); boxes[2].Text = theme.ToString(); }
        bool Try(Shortcut u, Shortcut d, Shortcut t) {
            if (app.ApplyShortcuts(u, d, t) is { } why) { Fail(why); return false; }
            up = u; down = d; theme = t; Show(); Fail(null);
            return true;
        }
        TextBox Capture(int i, string shiftMsg) {
            var box = new TextBox { IsReadOnly = true, IsReadOnlyCaretVisible = false, MinWidth = 220, Cursor = WI.Cursors.Hand };
            // Pressing the current keys must record them, so every hotkey is released while a box has the focus.
            box.GotKeyboardFocus += (_, _) => { app.BeginShortcutEdit(); box.SelectAll(); };
            box.LostKeyboardFocus += (_, _) => app.EndShortcutEdit();
            System.Windows.Automation.AutomationProperties.SetName(box, new[] { "Brighter shortcut", "Dimmer shortcut", "Light or dark mode shortcut" }[i]);   // the Text is its value
            box.PreviewKeyDown += (_, e) => {
                var k = e.Key == WI.Key.System ? e.SystemKey : e.Key;
                var km = WI.Keyboard.Modifiers;
                bool Has(WI.ModifierKeys m) => km.HasFlag(m);
                var kind = k is WI.Key.LeftCtrl or WI.Key.RightCtrl or WI.Key.LeftAlt or WI.Key.RightAlt or WI.Key.LeftShift or WI.Key.RightShift or WI.Key.LWin or WI.Key.RWin ? ShortcutKeyKind.Modifier
                    : k == WI.Key.Escape ? ShortcutKeyKind.Escape : k == WI.Key.Tab ? ShortcutKeyKind.Tab : ShortcutKeyKind.Other;
                if (k == WI.Key.Enter && km == WI.ModifierKeys.None) return;   // Enter keeps its normal job (a default button)
                switch (ShortcutRecording.Classify(kind, Has(WI.ModifierKeys.Control), Has(WI.ModifierKeys.Alt), Has(WI.ModifierKeys.Shift), Has(WI.ModifierKeys.Windows), altCounts: true)) {
                    case ShortcutKeyAction.MoveFocus: return;   // WPF moves the focus (Shift+Tab goes back)
                    case ShortcutKeyAction.Cancel:
                        e.Handled = true; Fail(null); Show();   // the saved shortcut stays; leave the box so recording ends
                        if (ShortcutRecording.FocusAfter(ShortcutKeyAction.Cancel, i, boxes.Length) is null) WI.Keyboard.Focus(outside);
                        return;
                    case ShortcutKeyAction.Ignore: e.Handled = true; return;
                    case ShortcutKeyAction.RejectShift: e.Handled = true; Fail(shiftMsg); return;
                    case ShortcutKeyAction.RejectNoModifier: e.Handled = true; Fail("Use Ctrl, Alt or Win with the key, so it does not clash with typing."); return;
                }
                e.Handled = true;
                int mods = (Has(WI.ModifierKeys.Control) ? Shortcut.Ctrl : 0) | (Has(WI.ModifierKeys.Alt) ? Shortcut.Alt : 0) | (Has(WI.ModifierKeys.Windows) ? Shortcut.Win : 0);
                var sc = new Shortcut(mods, WI.KeyInterop.VirtualKeyFromKey(k));
                Try(i == 0 ? sc : up, i == 1 ? sc : down, i == 2 ? sc : theme);
            };
            boxes[i] = box;
            return box;
        }
        var upBox = Capture(0, "Leave Shift out: it is added automatically for steps of 1.");
        var downBox = Capture(1, "Leave Shift out: it is added automatically for steps of 1.");
        var themeBox = Capture(2, "Leave Shift out: Brighter and Dimmer use it for steps of 1.");
        Show();
        var reset = new Button { Content = "Reset to defaults", HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 8, 0, 0) };
        outside = reset;
        reset.Click += (_, _) => { app.BeginShortcutEdit(); Try(Shortcut.DefaultUp, Shortcut.DefaultDown, Shortcut.DefaultTheme); app.EndShortcutEdit(); };

        // One row per fixed shortcut: what it does on the left, its keys on the right; a row that has nothing to act on yet is greyed.
        var rows = ShortcutList.Rows(app.InputSwitchingSetUp, app.Mons.Any(x => x.Volume != null), usbName: null, turnOffName: app.TurnOffTargetNow(ScreenOff.Off).Name);
        var list = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        list.ColumnDefinitions.Add(new ColumnDefinition());
        list.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        for (int n = 0; n < rows.Count; n++) {
            var r = rows[n];
            list.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var what = new StackPanel { Margin = new Thickness(0, 4, 12, 4), Opacity = r.Available ? 1 : 0.5 };
            what.Children.Add(new TextBlock { Text = r.Title, TextWrapping = TextWrapping.Wrap });
            what.Children.Add(new TextBlock { Text = r.Note ?? r.Detail, TextWrapping = TextWrapping.Wrap, FontSize = 12, Opacity = 0.75 });
            if (r.Shortcut == FixedShortcut.TurnOff) what.Children.Add(BuildTurnOffPicker());
            var keys = new TextBlock { Text = Shortcut.Of(r.Shortcut).ToString(), FontFamily = new FontFamily("Consolas"), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 4, 0, 0), Opacity = r.Available ? 1 : 0.5 };
            Grid.SetRow(what, n); Grid.SetRow(keys, n); Grid.SetColumn(keys, 1);
            list.Children.Add(what); list.Children.Add(keys);
        }
        return Pane(
            Card("Shortcuts you can change",
                Hint("Click a box and press the new combination; it takes effect at once. Brighter and Dimmer change the screen with the active window; hold Shift as well for fine steps of 1 instead of 6. The third one switches light and dark mode."),
                Field("Brighter", upBox), Field("Dimmer", downBox), Field("Light / dark mode", themeBox), reset, error),
            Card("Fixed shortcuts", Hint("These cannot be changed."), list));
    }

    /// "Turn off shortcut acts on": the screen with the active window, or one chosen monitor (it is then toggled on its own).
    /// Lists the connected monitors that may be turned off and the ones Daylit holds off now (still connected).
    FrameworkElement BuildTurnOffPicker() {
        var off = ScreenOff.Off;
        var active = ScreenOff.Active(app.LastFound);
        var offKeys = off.Select(e => e.Key).ToList();
        var choices = new List<(string Value, string Label)>();
        foreach (var m in app.Mons)
            if (DisplayOff.Action(m.Key, m.D.Internal, active, offKeys) != TurnOffAction.Refused)
                choices.Add((TurnOffTarget.Value(MonitorMatchEntry(m.D.Friendly), m.D.Friendly), m.Label));
        foreach (var e in off) choices.Add((TurnOffTarget.Value(MonitorMatchEntry(e.Name), e.Name), e.Name));
        var distinct = choices.GroupBy(c => c.Value, StringComparer.OrdinalIgnoreCase).Select(g => g.First()).ToList();
        string? now = app.Cfg.TurnOffTarget?.Trim();
        if (string.IsNullOrEmpty(now)) now = null;
        var box = new ComboBox { Margin = new Thickness(0, 4, 0, 0), HorizontalAlignment = HorizontalAlignment.Left, MinWidth = 260 };
        box.Items.Add(new ComboBoxItem { Content = "Screen with the active window", Tag = "" });
        foreach (var c in distinct) box.Items.Add(new ComboBoxItem { Content = c.Label, Tag = c.Value });
        var current = now == null ? null : distinct.FirstOrDefault(c => string.Equals(c.Value, now, StringComparison.OrdinalIgnoreCase)).Value ?? now;
        if (current != null && !distinct.Any(c => c.Value == current)) box.Items.Add(new ComboBoxItem { Content = $"{current} (not connected)", Tag = current });
        void Select(string? v) { foreach (ComboBoxItem i in box.Items) if ((string)i.Tag == (v ?? "")) { box.SelectedItem = i; return; } }
        Select(current);
        System.Windows.Automation.AutomationProperties.SetName(box, "Turn off shortcut acts on");
        bool reverting = false;
        box.SelectionChanged += (_, _) => {
            if (reverting || box.SelectedItem is not ComboBoxItem { Tag: string v }) return;
            string? chosen = v == "" ? null : v;
            if (!ApplyTurnOffTarget(chosen)) { reverting = true; Select(current); reverting = false; }
            else current = chosen;
        };
        var hint = new TextBlock { Text = "A chosen monitor is turned off, or back on, whichever screen has the active window. If it is not connected, the screen with the active window is used.", TextWrapping = TextWrapping.Wrap, FontSize = 12, Opacity = 0.75, Margin = new Thickness(0, 4, 0, 0) };
        var panel = new StackPanel { Margin = new Thickness(0, 6, 0, 2) };
        panel.Children.Add(new TextBlock { Text = "Turn off shortcut acts on", TextWrapping = TextWrapping.Wrap });
        panel.Children.Add(box);
        panel.Children.Add(hint);
        return panel;
    }

    /// The config entry's `match` for a screen name (null when it has no entry), as the picker keeps it.
    string? MonitorMatchEntry(string name) => app.Cfg.Monitors is { } l && MonitorMatch.Best(name, l.Select(m => m.Match)) is int i ? l[i].Match : null;

    /// Writes only `turnOffTarget` (the same care as ApplyCheckUpdates); null clears it. False when nothing was written.
    bool ApplyTurnOffTarget(string? target) {
        try {
            string? now = File.Exists(path) ? File.ReadAllText(path) : null;
            if (now != opened) { Say("config.json changed while this window was open. Reload config shows the new file.", true); return false; }
            if (now != null && ConfigPatch.HasComments(now)) {
                Say("config.json has comments, which this change would remove. Set \"turnOffTarget\" with Open config file instead, or remove the comments.", true);
                return false;
            }
            var text = ConfigPatch.SetTurnOffTarget(target, now);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            string tmp = path + ".tmp";
            File.WriteAllText(tmp, text);
            File.Move(tmp, path, overwrite: true);
            opened = text;
            Log.Write($"settings: turnOffTarget {(target == null ? "cleared" : "set")}");
            Say("", false);
            app.Reload(askToken: false);
            UpdateFooter();
            return true;
        } catch (Exception e) {
            Say(e is InvalidDataException ? e.Message : "config.json could not be read or saved: " + e.Message, true);
            return false;
        }
    }

    static FrameworkElement Pane(params UIElement[] children) {
        var stack = new StackPanel { Margin = new Thickness(32, 4, 32, 8) };
        foreach (var c in children) stack.Children.Add(c);
        return new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    void ShowPane() {
        if (nav.SelectedItem is not ListBoxItem { Tag: string key }) return;
        var p = panes.First(x => x.key == key);
        paneTitle.Text = p.title;
        paneHost.Content = p.content;
        audioPane.Open(key == "audio");
        if (status.Text == ImmediateNote || status.Text.StartsWith("This page applies")) status.Text = "";   // a message of another kind stays
        UpdateFooter();
    }

    readonly ContentControl themeCurve = new(), dayCurve = new();
    string? chartPick;   // the monitor the brightness chart shows, kept when it is rebuilt

    /// The value a tuning field has in the window: what is typed, or its default.
    double TuneValue(string id) =>
        tuneRows.TryGetValue(id, out var r) && Num(r.box.Text) is double v ? v : TuningField.All.First(f => f.Id == id).Default;

    /// A dragged line stops half a degree short of its partner: full day stays above night, light above dark.
    double KeepOrder(string id, double v0) {
        double v = Math.Clamp(v0, -18, id == "brightness.sunNight" ? 30 : 60);   // the ranges tuning accepts
        return id switch {
            "brightness.sunDay" => Math.Max(v, TuneValue("brightness.sunNight") + 0.5),
            "brightness.sunNight" => Math.Min(v, TuneValue("brightness.sunDay") - 0.5),
            "theme.lightSunAbove" => Math.Max(v, TuneValue("theme.darkSunBelow")),
            "theme.darkSunBelow" => Math.Min(v, TuneValue("theme.lightSunAbove")),
            _ => v,
        };
    }

    /// The tuning the brightness chart draws with: the app's, with the brightness numbers typed in the window.
    Tuning ChartTuning() {
        var t = app.Cfg.Tuned;
        return new Tuning {
            Brightness = new Tuning.BrightnessPart {
                SunNight = TuneValue("brightness.sunNight"), SunDay = TuneValue("brightness.sunDay"),
                LightsBoost = TuneValue("brightness.lightsBoost"), LightsBoostSunBelow = TuneValue("brightness.lightsBoostSunBelow"),
                CloudyDaylight = t.CloudyDaylight },
            Theme = t.Theme, Timing = t.Timing };
    }

    /// Today's sun pictures; a hint instead without a location.
    void RebuildCurves() {
        if (Coords is not var (la, lo)) {
            themeCurve.Content = Hint("Set a location (Automatic) to see today's sun.");
            dayCurve.Content = Hint("Set a location (Automatic) to see today's sun.");
            return;
        }
        var tz = FixedNow != null ? TimeZoneInfo.Utc : TimeZoneInfo.Local;
        var when = FixedNow ?? DateTimeOffset.Now;
        void Set(string id, double v) { if (tuneRows.TryGetValue(id, out var r)) r.box.Text = Fmt(KeepOrder(id, v)); }
        Color orange = Color.FromRgb(0xF7, 0x8C, 0x1E), purple = Color.FromRgb(0x6E, 0x5B, 0xD6);
        themeCurve.Content = new SunCurve(la, lo, when, tz,
            [new("theme.lightSunAbove", "Light", orange, false), new("theme.darkSunBelow", "Dark", purple, true)], TuneValue, Set);
        if (rows.Count == 0) { dayCurve.Content = Hint("Connect an external monitor to see its brightness through today."); return; }
        var mons = rows.Select(r => new ChartMonitor(r.mon.Key, string.IsNullOrWhiteSpace(r.label.Text) ? r.mon.D.Friendly : r.label.Text.Trim(),
                                                     r.day.Value, r.blind.Value, r.night.Value, NightLightsValue(r.nightLights, r.nightLightsLoaded))).ToList();
        bool snapshot = FixedNow != null;
        dayCurve.Content = new BrightnessChart(la, lo, when, tz, mons, SourceTag == "homeAssistant" && cover.Text.Trim() != "",
            ChartTuning, () => snapshot ? null : app.Live, Set, chartPick, id => chartPick = id);
    }

    readonly CheckBox roomBox = new() { Content = "Count the blind and the room lights", Margin = new Thickness(0, 2, 0, 2) };
    readonly Dictionary<string, (FrameworkElement row, TextBox box)> tuneRows = new();
    Dictionary<string, double> loadedTune = new();
    FrameworkElement? brightnessCard;

    /// One row per number: label, a box that shows the default in grey while empty, the unit.
    /// Empty means the default; Reset clears them all.
    FrameworkElement TuningRows(IEnumerable<TuningField> fields) {
        var list = fields.ToList();
        var stack = new StackPanel();
        foreach (var f in list) {
            var box = new TextBox { TextAlignment = TextAlignment.Right };
            var hint = new TextBlock { Text = Fmt(f.Default), Opacity = 0.45, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Right,
                                       VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            box.TextChanged += (_, _) => {
                hint.Visibility = box.Text == "" ? Visibility.Visible : Visibility.Collapsed;
                (themeCurve.Content as UIElement)?.InvalidateVisual(); (dayCurve.Content as BrightnessChart)?.Update();
            };
            System.Windows.Automation.AutomationProperties.SetName(box, f.Label);
            System.Windows.Automation.AutomationProperties.SetHelpText(box, $"Default {Fmt(f.Default)}{f.Unit}");
            var cell = new Grid { Width = 90, Children = { box, hint } };
            var g = new Grid { Margin = new Thickness(0, 3, 0, 3) };
            g.ColumnDefinitions.Add(new ColumnDefinition());
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(56) });
            var label = new TextBlock { Text = f.Label, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 12, 0) };
            var unit = new TextBlock { Text = f.Unit, VerticalAlignment = VerticalAlignment.Center, Opacity = 0.75, Margin = new Thickness(8, 0, 0, 0) };
            Grid.SetColumn(cell, 1); Grid.SetColumn(unit, 2);
            g.Children.Add(label); g.Children.Add(cell); g.Children.Add(unit);
            tuneRows[f.Id] = (g, box);
            stack.Children.Add(g);
        }
        var reset = new Button { Content = "Reset to defaults", HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 8, 0, 0) };
        reset.Click += (_, _) => {
            foreach (var f in list) tuneRows[f.Id].box.Text = "";
            if (list.Any(f => f.Group == "theme")) roomBox.IsChecked = true;
        };
        stack.Children.Add(Hint("Empty boxes use the default, shown in grey. Saved in config.json under \"tuning\"."));
        stack.Children.Add(reset);
        return stack;
    }

    static string Fmt(double v) => v.ToString("0.##", CultureInfo.InvariantCulture);

    /// The blind and lights thresholds matter only with Home Assistant and "count the blind and lights" on.
    void RefreshTuningRows() {
        bool ha = SourceTag == "homeAssistant", room = ha && roomBox.IsChecked == true;
        roomBox.Visibility = ha ? Visibility.Visible : Visibility.Collapsed;
        if (brightnessCard != null) brightnessCard.Visibility = SourceTag == "off" ? Visibility.Collapsed : Visibility.Visible;
        foreach (var f in TuningField.Appearance)
            if (tuneRows.TryGetValue(f.Id, out var r))
                r.row.Visibility = room || f.Key is "lightSunAbove" or "darkSunBelow" ? Visibility.Visible : Visibility.Collapsed;
    }

    /// Snapshots: the window's content, to render offscreen.
    public FrameworkElement Detach() { var c = (FrameworkElement)Content; Content = null; return c; }

    // MARK: layout helpers

    /// The installed version, and a link to its release notes (none for a local build).
    static FrameworkElement AboutRow() {
        var line = new TextBox { Text = UpdateCheck.VersionLine(Controller.AppVersion), IsReadOnly = true, BorderThickness = new Thickness(0),
                                 Background = Brushes.Transparent, VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(0) };   // selectable, for a bug report
        if (UpdateCheck.ReleasePage(Controller.AppVersion) is not { } page) return line;
        var notes = new Button { Content = "Release notes", Margin = new Thickness(12, 0, 0, 0) };
        notes.Click += (_, _) => { try { Process.Start(new ProcessStartInfo(page) { UseShellExecute = true }); } catch { } };
        return new StackPanel { Orientation = Orientation.Horizontal, Children = { line, notes } };
    }

    internal static TextBlock Hint(string t) => new() { Text = t, TextWrapping = TextWrapping.Wrap, FontSize = 12, Opacity = 0.75, Margin = new Thickness(0, 4, 0, 0) };

    static Style? AccentStyle() => Application.Current?.TryFindResource("AccentButtonStyle") as Style;

    internal static FrameworkElement Card(string? title, params UIElement[] children) {
        var stack = new StackPanel();
        foreach (var c in children) stack.Children.Add(c);
        var card = new Border { Child = stack, CornerRadius = new CornerRadius(8), Padding = new Thickness(16, 12, 16, 12),
                                BorderThickness = new Thickness(1), Background = Palette.Card, BorderBrush = Palette.CardBorder };
        var outer = new StackPanel { Margin = new Thickness(0, 0, 0, 16) };
        if (title != null) {
            var head = new TextBlock { FontWeight = FontWeights.SemiBold, Margin = new Thickness(2, 0, 0, 8) };
            if (title.Length > 2 && title[0] >= '\uE000' && title[0] <= '\uF8FF') {   // a Segoe Fluent glyph, then the text
                head.Inlines.Add(new Run(title[0].ToString()) { FontFamily = Palette.Icons, FontWeight = FontWeights.Normal });
                head.Inlines.Add(new Run(title[1..]));
            } else head.Text = title;
            outer.Children.Add(head);
        }
        outer.Children.Add(card);
        return outer;
    }

    static FrameworkElement Field(string label, Control input, string? placeholder = null, bool example = true) {
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        var l = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };
        FrameworkElement cell = input;
        if (input is TextBox t && placeholder != null) {
            t.ToolTip = "For example " + placeholder;
            System.Windows.Automation.AutomationProperties.SetHelpText(t, "For example " + placeholder);
            // The example shows in grey while the box is empty, so it does not read as a value.
            var hint = new HiddenText { Text = example ? "e.g. " + placeholder : placeholder, Opacity = 0.45, IsHitTestVisible = false, VerticalAlignment = VerticalAlignment.Center,
                                        TextTrimming = TextTrimming.CharacterEllipsis };
            hint.Margin = new Thickness(13, 0, 6, 0);   // where the Fluent box starts its text (padding and border)
            t.TextChanged += (_, _) => hint.Visibility = t.Text == "" ? Visibility.Visible : Visibility.Collapsed;
            hint.Visibility = t.Text == "" ? Visibility.Visible : Visibility.Collapsed;
            cell = new Grid { Children = { t, hint } };
        }
        System.Windows.Automation.AutomationProperties.SetName(input, label);
        cell.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(cell, 1);
        g.Children.Add(l); g.Children.Add(cell);
        return g;
    }

    static FrameworkElement Row(UIElement left, UIElement right) {
        var g = new Grid { Margin = new Thickness(0, 6, 0, 2) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        if (right is FrameworkElement f) { f.VerticalAlignment = VerticalAlignment.Center; f.Margin = new Thickness(12, 0, 0, 0); }
        Grid.SetColumn(right, 1);
        g.Children.Add(left); g.Children.Add(right);
        return g;
    }

    /// A box for an optional 0–100 number: empty shows "Not set" in grey and leaves the key out of config.json.
    static FrameworkElement OptionalNumber(string title, TextBox box, string help) {
        box.TextAlignment = TextAlignment.Right;
        var hint = new TextBlock { Text = "Not set", Opacity = 0.45, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Right,
                                   VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0),
                                   Visibility = box.Text == "" ? Visibility.Visible : Visibility.Collapsed };
        box.TextChanged += (_, _) => hint.Visibility = box.Text == "" ? Visibility.Visible : Visibility.Collapsed;
        System.Windows.Automation.AutomationProperties.SetName(box, title);
        System.Windows.Automation.AutomationProperties.SetHelpText(box, help);
        box.ToolTip = help;
        var cell = new Grid { Width = 90, Children = { box, hint } };
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        var l = new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center };
        var unit = new TextBlock { Text = "%", VerticalAlignment = VerticalAlignment.Center, Opacity = 0.75, Margin = new Thickness(8, 0, 0, 0) };
        Grid.SetColumn(cell, 1); Grid.SetColumn(unit, 2);
        g.Children.Add(l); g.Children.Add(cell); g.Children.Add(unit);
        return g;
    }

    /// The contrast box: empty leaves it to the monitor.
    static FrameworkElement Contrast(TextBox box) => OptionalNumber("Contrast", box, "0 to 100; empty leaves it to the monitor");

    /// The dim below minimum box: empty is off.
    static FrameworkElement DimBelowBox(TextBox box) => OptionalNumber("Dim below minimum", box, "0 to 90: how far the picture may go darker than the monitor's own lowest level; empty is off");

    /// Two monitors with no entry yet whose names differ but where one contains the other's suggested match: Save could give both the same entry.
    static bool NamesOverlap(string a, string b) {
        if (string.Equals(a, b, StringComparison.OrdinalIgnoreCase)) return false;   // the same name shares an entry on purpose
        return a.Contains(ConfigPatch.SuggestMatch(b), StringComparison.OrdinalIgnoreCase) || b.Contains(ConfigPatch.SuggestMatch(a), StringComparison.OrdinalIgnoreCase);
    }
    const string WarmthHelp = "How much warmer (less blue) the picture gets in the evening, following the sun. Far left is off. Off in HDR. Use this or Windows Night light for this monitor, not both.";
    const string NightLightsHelp = "After sunset with the room lights on. Empty keeps Night plus the room-lights boost.";
    /// The "Lights on" row shows only with a lights entity: without one the lights count as off.
    bool ShowsNightLights => SourceTag == "homeAssistant" && lights.Text.Trim() != "";
    /// The typed "Lights on" level, while its row shows; null when empty or not a level.
    /// An untouched box keeps the file's value (a decimal stays a decimal), as Save does.
    double? NightLightsValue(TextBox box, string loaded) =>
        !ShowsNightLights ? null
        : box.Text == loaded ? Num(loaded)
        : ContrastRule.ParseField(box.Text).value is int v ? (double?)v : null;

    FrameworkElement Level(string title, Slider s) {
        var pct = new TextBlock { MinWidth = 44, TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Opacity = 0.75 };
        Typography.SetNumeralAlignment(pct, FontNumeralAlignment.Tabular);
        s.Minimum = 0; s.Maximum = 100; s.SmallChange = 1; s.LargeChange = 10; s.IsSnapToTickEnabled = true; s.TickFrequency = 1;
        s.VerticalAlignment = VerticalAlignment.Center; s.Margin = new Thickness(0, 0, 8, 0);
        System.Windows.Automation.AutomationProperties.SetName(s, title);
        s.ValueChanged += (_, _) => { pct.Text = $"{Whole(s.Value)}%"; Refresh(); };
        pct.Text = $"{Whole(s.Value)}%";
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var l = new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(s, 1); Grid.SetColumn(pct, 2);
        g.Children.Add(l); g.Children.Add(s); g.Children.Add(pct);
        return g;
    }

    // MARK: the draft against the file

    /// The banner above the page: the file changed under unsaved edits (keep them or reload), or the file did not load cleanly.
    void ShowBanner() {
        string? text; (string, Action) first, second;
        if (conflict == Conflict.Fields) {
            text = "config.json changed on disk where you made changes too:\n" + string.Join("\n", conflictList.Select(c => c.Text));
            var shown = conflictList;
            first = ("Use the file's", () => Answer(shown, false)); second = ("Save mine", () => Answer(shown, true));
        } else if (conflict != Conflict.None) {
            text = "Reloading config.json discards your unsaved edits.";
            first = ("Reload", DiscardAndReload); second = ("Keep editing", () => { conflict = Conflict.None; ShowBanner(); });
        } else if (SettingsRule.ProblemBanner(loadProblem) is string problem) {
            text = problem + ". Saving is off until it loads cleanly.";
            first = ("Open file", app.OpenConfig); second = ("Reload", ReloadConfig);
        } else { banner.Visibility = Visibility.Collapsed; UpdateFooter(); return; }
        bannerText.Text = text;
        bannerFirst.Content = first.Item1; bannerSecond.Content = second.Item1;
        bannerFirst.Click -= OnBannerFirst; bannerSecond.Click -= OnBannerSecond;
        bannerAction1 = first.Item2; bannerAction2 = second.Item2;
        bannerFirst.Click += OnBannerFirst; bannerSecond.Click += OnBannerSecond;
        bannerText.Foreground = Palette.Error;
        banner.BorderBrush = Palette.Secondary;
        banner.Visibility = Visibility.Visible;
        UpdateFooter();
    }
    Action bannerAction1 = () => { }, bannerAction2 = () => { };
    void OnBannerFirst(object? s, RoutedEventArgs e) => bannerAction1();
    void OnBannerSecond(object? s, RoutedEventArgs e) => bannerAction2();

    /// Reload config (General, or the banner): shows the file again. With unsaved edits it asks first.
    void ReloadConfig() {
        string? now; try { now = File.Exists(path) ? File.ReadAllText(path) : null; } catch { now = null; }
        if (SettingsRule.DiskAction(now != opened, Dirty, replacesDraft: true) == "ask") { conflict = Conflict.ReloadAsked; ShowBanner(); return; }
        DiscardAndReload();
    }

    /// Shows the file and drops what was typed.
    void DiscardAndReload() {
        app.Reload(); Load(); UpdateFooter();
        Say("Reloaded config.json.", false);
    }

    // MARK: closing

    /// Close, Cancel and Alt+F4 all come here. With unsaved edits the window asks Save, Discard or Keep Editing (SettingsRule.CloseAction).
    void ConfirmClose(System.ComponentModel.CancelEventArgs e) {
        if (closeConfirmed || SettingsRule.CloseAction(Dirty) == "close") return;
        e.Cancel = true;
        // WPF does not allow closing, or showing a dialog, from inside the Closing event: ask once it has returned.
        Dispatcher.BeginInvoke(() => {
            switch (CloseChoice.Ask(this)) {
                case CloseChoice.Result.Save: if (CanSave) Save(); else Say("Saving is off until config.json loads cleanly. Reload it, or discard the changes.", true); break;
                case CloseChoice.Result.Discard: CloseNow(); break;
            }
        });
    }

    void CloseNow() { closeConfirmed = true; Close(); }

    // MARK: state

    string SourceTag => (source.SelectedItem as ComboBoxItem)?.Tag as string ?? "off";

    void Load() {
        try { opened = File.Exists(path) ? File.ReadAllText(path) : null; } catch { opened = null; }
        var (c, loadError) = Config.Load(path);
        // A file that is not valid, or has a value that fails a check, shows defaults here: the banner says so and Save stays off.
        // A source it cannot use yet (no location, no address) is not a problem: typing the missing part here is the fix.
        loadProblem = loadError != null && (opened != null ? Config.Parse(opened).problem is Config.Problem.Json or Config.Problem.Value : File.Exists(path)) ? loadError : null;
        conflict = Conflict.None;
        Populate(c);
        audio = new AudioDraft(opened);
        audioPane.Show(audio);
        status.Text = opened != null && ConfigPatch.HasComments(opened) ? "Saving removes the comments in config.json." : "";
        status.Foreground = Palette.Secondary;
        SourceChanged();
        TakeBaseline();
        ShowBanner(); UpdateFooter();
    }


    /// Puts a config's values in the window.
    void Populate(Config c) {
        string tag = SettingsRule.SourceTag(c.Source, c.Effective == Source.HomeAssistant ? "homeAssistant" : c.Effective == Source.Sun ? "sun" : "off");
        source.SelectedIndex = Math.Max(0, Array.FindIndex(Sources, x => string.Equals(x.tag, tag, StringComparison.OrdinalIgnoreCase)));
        lat.Text = c.Location?.Latitude.ToString("0.00", CultureInfo.InvariantCulture) ?? "";
        lon.Text = c.Location?.Longitude.ToString("0.00", CultureInfo.InvariantCulture) ?? "";
        var h = c.HomeAssistant;
        ShowTokenState(c.TokenName);
        haUrl.Text = haUrlLoaded = h?.Url ?? ""; cover.Text = h?.Cover ?? ""; lights.Text = h?.Lights ?? ""; autoSwitch.Text = h?.AutoSwitch ?? ""; sun.Text = h?.Sun ?? ""; daylightSensor.Text = h?.Light ?? "";
        sleepDelayShown = c.SleepDelay; sleepDelayBox.Text = c.SleepDelay.ToString();
        SyncToggles(() => {
            checkUpdatesBox.IsChecked = c.CheckUpdates ?? true;
            sleepWakeBox.IsChecked = c.WakeOnDevices;
            roomBox.IsChecked = c.Tuning?.Theme?.Room ?? true;
        });
        var set = TuningField.SetValues(c.Tuning);
        loadedTune = set;
        foreach (var (id, r) in tuneRows) r.box.Text = set.TryGetValue(id, out var v) ? Fmt(v) : "";

        monitors.Children.Clear(); rows.Clear(); colors.Clear(); warm.Clear(); shownMons.Clear(); shownEntries.Clear(); matchTexts.Clear();
        var external = ExternalMons();
        if (external.Count == 0) monitors.Children.Add(Card("Monitors", new TextBlock { Text = "No external monitor connected. Plug one in to set its levels.", TextWrapping = TextWrapping.Wrap, Opacity = 0.75 }));
        profileNames = ColorProfiles.FixedNames != null ? Task.FromResult(ColorProfiles.FixedNames) : Task.Run(ColorProfiles.Names);
        AddCards(external, c);
        seenMons = external.Select(x => x.Key).ToHashSet();
    }

    /// The window as it is now is what the file says: a different window later is an unsaved edit.
    void TakeBaseline() {
        loadedBase = BaseSignature(); RebaseRows(); baselineText = opened;
        loadedEdit = BuildEdit(report: false, strict: false);
    }

    List<Mon> ExternalMons() => app.Mons.Where(m => !m.D.Internal).ToList();

    /// One card for each config entry the monitors save into: identical monitors share a card ("Model ×2") that edits the shared entry,
    /// so there is never a second card whose edits would be dropped. Monitors already shown are skipped.
    void AddCards(List<Mon> external, Config c) {
        var matches = (c.Monitors ?? []).Select(x => (string?)x.Match).ToList();
        var groups = MonitorMatch.Groups(external.Select(x => x.D.Friendly).ToList(), matches);
        var created = MonitorMatch.NewEntryMatches(groups.Select(g => external[g[0]].D.Friendly).ToList(), matches);
        for (int gi = 0; gi < groups.Count; gi++) {
            var members = groups[gi].Select(i => external[i]).ToList();
            // A card belongs to its config entry: a monitor that replaces one whose card is still there (it was edited) shares that card.
            if (members.Any(x => shownMons.Contains(x.Key)) || !shownEntries.Add(MonitorMatch.EntryKey(members[0].D.Friendly, matches))) continue;
            foreach (var x in members) shownMons.Add(x.Key);
            matchTexts[members[0].Key] = MonitorMatch.Best(members[0].D.Friendly, matches) is int bi ? matches[bi]!.Trim() : created[gi];
            AddCard(members[0], members.Count, MonitorMatch.CardTitle(members.Select(x => x.D.Friendly).ToList()), external, matches, c);
        }
    }

    /// The monitors change while the window is open: with nothing typed it shows the new set; with edits it keeps every card and
    /// adds the new monitors' (a monitor unplugged keeps its card).
    void CheckMonitors() {
        if (loadedBase == "") return;
        var external = ExternalMons();
        var keys = external.Select(x => x.Key).ToHashSet();
        if (keys.SetEquals(seenMons)) return;
        seenMons = keys;
        if (!Dirty) { Load(); return; }
        // A card that appears later starts as the file has it now, and is compared with the file as it is now.
        string? onDisk; try { onDisk = File.Exists(path) ? File.ReadAllText(path) : null; } catch { onDisk = null; }
        var c = Config.Parse(onDisk).cfg;
        int before = rows.Count;
        AddCards(external, c);
        foreach (var r in rows.Skip(before)) {
            loadedRows[r.mon.Key] = RowSignature(r.mon.Key);
            if (matchTexts.GetValueOrDefault(r.mon.Key) is string mt && ConfigPatch.KeyOfMatch(mt) is string k) baselineText = ConfigPatch.AdoptEntry(k, baselineText, onDisk);
            // A monitor connected later: its card starts as the file has it, so only what is changed on it makes an operation.
            if (loadedEdit != null && MonitorEdit(r.mon.Key, false) is { } me) loadedEdit = loadedEdit with { Monitors = [.. loadedEdit.Monitors, me] };
        }
        SourceChanged(); UpdateFooter();
    }

    /// One card for the monitors that save into the same config entry (`count` of them, titled `title`): the first is `m`, and its
    /// controls stand for all. `matches` are the config entries' matches; `external` every external monitor shown.
    void AddCard(Mon m, int count, string title, IReadOnlyList<Mon> external, List<string?> matches, Config c) {
        var spec = Mon.Match(m.D, c.Monitors);
        var label = new TextBox { Text = !string.IsNullOrWhiteSpace(spec?.Label) ? spec!.Label! : m.D.Friendly };
        label.TextChanged += (_, _) => RebuildCurves();   // the chart's monitor picker shows the names
        var day = new Slider { Value = SliderLevel(spec?.Day, Config.DefaultDay) };
        var blind = new Slider { Value = SliderLevel(spec?.BlindDown, Config.DefaultBlindDown) };
        var night = new Slider { Value = SliderLevel(spec?.Night, Config.DefaultNight) };
        var caption = Hint("");
        bool haLevels = spec?.HomeAssistant is { } mh && (mh.Day != null || mh.BlindDown != null || mh.Night != null || mh.NightLights != null);
        var now = new TextBlock { FontSize = 20, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
        Typography.SetNumeralAlignment(now, FontNumeralAlignment.Tabular);
        var nowRow = new Grid { Margin = new Thickness(0, 6, 0, 0) };
        nowRow.ColumnDefinitions.Add(new ColumnDefinition());
        nowRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(now, 1);
        nowRow.Children.Add(new TextBlock { Text = "Right now", VerticalAlignment = VerticalAlignment.Center }); nowRow.Children.Add(now);
        // Contrast goes over DDC/CI only: no box for a monitor in HDR (SDR white level).
        TextBox? contrast = m.D.Hdr ? null : new TextBox { Text = spec?.Contrast is double ct ? Fmt(ct) : "" };
        var nightLights = new TextBox { Text = spec?.NightLights is double nlv ? Fmt(nlv) : "" };
        nightLights.TextChanged += (_, _) => Refresh();   // "How Daylit decides" and "Right now" use it
        var nightLightsRow = OptionalNumber("Lights on", nightLights, NightLightsHelp);
        // Software dimming uses the display's gamma ramp, which does nothing in HDR: no box there either.
        TextBox? dim = m.D.Hdr || m.SoftCapable ? null : new TextBox { Text = spec?.DimBelow is double db ? Fmt(db) : "" };
        // No hardware control and no HDR: the picture itself can be dimmed (Rules.cs SoftDim).
        CheckBox? soft = m.SoftCapable || m.Soft ? new CheckBox { Content = "Software brightness", IsChecked = spec?.SoftwareDim == true, Margin = new Thickness(0, 4, 0, 4),
            ToolTip = "This monitor has no brightness control Daylit can use. Dim the picture itself instead: 100 is the full picture, 0 keeps 10% of its light. Off while the display is in HDR." } : null;
        rows.Add((m, label, day, blind, night, now, caption, haLevels, contrast, nightLights, nightLightsRow, contrast?.Text ?? "", nightLights.Text, dim, dim?.Text ?? "", soft, spec?.SoftwareDim == true));
        var card = new List<UIElement> { Field("Name", label), Level("Day", day), Level("Blind closed", blind), Level("Night", night), nightLightsRow };
        // Software brightness is a monitor's only brightness control when it has none of its own: it stays in view. The rest is under More.
        if (soft != null) card.Add(soft);
        var more = new List<UIElement>();
        if (contrast != null) more.Add(Contrast(contrast));
        if (dim != null) more.Add(DimBelowBox(dim));
        // Another connected monitor whose name contains this one's match (or the other way round) could take the same entry when
        // Save creates them: the warmth box would then change the wrong monitor or nothing, so it is not offered (the colour
        // pickers keep the rule they had); set `warmth` in config.json for such monitors.
        bool overlaps = MonitorMatch.Best(m.D.Friendly, matches) == null
            && external.Any(o => o != m && MonitorMatch.Best(o.D.Friendly, matches) == null && NamesOverlap(m.D.Friendly, o.D.Friendly));
        if (overlaps) more.Add(Hint("This monitor's name overlaps another monitor's, so evening warmth is set in config.json."));
        else {
        var warmSlider = new Slider { Minimum = 0, Maximum = 100, SmallChange = 1, LargeChange = 10, IsSnapToTickEnabled = true, TickFrequency = 1,
                                      Value = spec?.Warmth is double wv && double.IsFinite(wv) ? Math.Clamp(wv, 0, 100) : 0,
                                      VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0), ToolTip = WarmthHelp };
        System.Windows.Automation.AutomationProperties.SetName(warmSlider, "Evening warmth");
        var warmPct = new TextBlock { MinWidth = 44, TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Opacity = 0.75 };
        var warmNight = new CheckBox { Content = "Only after sunset", IsChecked = spec?.WarmthNightOnly == true, Margin = new Thickness(0, 4, 0, 4),
            ToolTip = "Warm only once the sun has set, instead of from just before sunset." };
        warm[m.Key] = (warmSlider, warmSlider.Value, warmNight, spec?.WarmthNightOnly == true);
        void ShowWarm() { warmPct.Text = warmSlider.Value == 0 ? "Off" : $"{Whole(warmSlider.Value)}%"; warmNight.Visibility = warmSlider.Value > 0 ? Visibility.Visible : Visibility.Collapsed; }
        warmSlider.ValueChanged += (_, _) => ShowWarm();
        ShowWarm();
        var warmRow = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        warmRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
        warmRow.ColumnDefinitions.Add(new ColumnDefinition());
        warmRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var warmLabel = new TextBlock { Text = "Evening warmth", VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(warmSlider, 1); Grid.SetColumn(warmPct, 2);
        warmRow.Children.Add(warmLabel); warmRow.Children.Add(warmSlider); warmRow.Children.Add(warmPct);
        more.Add(warmRow); more.Add(Hint(WarmthHelp)); more.Add(warmNight);
        }
        string? blocked = m.D.SharedGdi ? "Color settings are off while another display has the same screen name (Duplicate mode)."
            : m.D.Hdr ? "Color profiles and presets are off while the display is in HDR."
            : null;
        more.Add(BuildColor(m, spec, blocked).Panel);
        // Open from the start when one of its values is set, so a set value is never hidden.
        bool moreSet = !string.IsNullOrEmpty(contrast?.Text) || !string.IsNullOrEmpty(dim?.Text) || spec?.ColorProfile != null || spec?.ColorProfileDark != null
            || spec?.ColorPreset != null || spec?.ColorPresetDark != null || spec?.ColorByAppearance == true || spec?.Warmth > 0;
        var moreStack = new StackPanel();
        foreach (var u in more) moreStack.Children.Add(u);
        card.Add(new Expander { Header = "More", IsExpanded = moreSet, Margin = new Thickness(0, 6, 0, 0), Content = moreStack });
        card.Add(nowRow); card.Add(caption);
        if (count > 1) card.Add(Hint($"These {count} monitors share one entry in config.json, so everything here applies to all of them."));
        monitors.Children.Add(Card("\uE7F4  " + title, card.ToArray()));
    }

    void SourceChanged() {
        sourceHint.Text = Sources.FirstOrDefault(s => s.tag == SourceTag).hint ?? "";
        // The Home Assistant pane is listed only for that source.
        foreach (ListBoxItem item in nav.Items)
            if (item.Tag as string == "homeAssistant") item.Visibility = SourceTag == "homeAssistant" ? Visibility.Visible : Visibility.Collapsed;
        if (SourceTag != "homeAssistant" && (nav.SelectedItem as ListBoxItem)?.Tag as string == "homeAssistant") nav.SelectedIndex = 1;
        if (lookBox != null) lookBox.IsEnabled = SourceTag != "off";
        RefreshTuningRows();
        Refresh();
    }

    static double? Num(string s) => SettingsRule.ParseNumber(s);

    (double lat, double lon)? Coords =>
        Num(lat.Text) is double a && Num(lon.Text) is double b && a is >= -90 and <= 90 && b is >= -180 and <= 180 ? (a, b) : null;

    /// The level each monitor would have right now with the blind open and the lights off: a preview only.
    void Refresh() {
        RebuildCurves();
        double? elev = Coords is var (a, b) ? Daylit.Sun.Elevation(FixedNow ?? DateTimeOffset.UtcNow, a, b) : null;
        sunNow.Text = elev is double e ? $"Sun now {e:0.0}°" : "";
        foreach (var r in rows) {
            r.nightLightsRow.Visibility = ShowsNightLights ? Visibility.Visible : Visibility.Collapsed;
            // As the app would set it: the typed Lights on level, and the blind and room lights as the last tick saw them
            // (blind open and lights off before a first tick; snapshots always draw that).
            var tick = FixedNow == null ? app.Live : null;
            bool lit = tick?.LightsUsed is { } used && used.TryGetValue(r.mon.Key, out var usedLit) ? usedLit : tick?.Lights ?? false;
            var levels = NightLightsValue(r.nightLights, r.nightLightsLoaded) is double nl ? new[] { r.day.Value, r.blind.Value, r.night.Value, nl } : new[] { r.day.Value, r.blind.Value, r.night.Value };
            r.now.Text = elev is double el ? $"{Rules.Target(levels, tick?.Pos ?? 100, lit, app.Cfg.Tuned.Fraction(el), app.Cfg.Tuned, el < app.Cfg.Tuned.LightsBoostSunBelow, light: FixedNow == null ? app.LightNow : 1)}%" : "–";   // with today's clouds; snapshots stay clear
            var text = elev == null ? "Set a location to see the level right now."
                     : tick == null ? "Right now is a preview with the blind open; nothing changes until you save."
                     : "Right now is a preview with the blind and lights as they are now; nothing changes until you save.";
            if (ShowsNightLights) text += " Lights on: after sunset with the room lights on; empty keeps Night plus the room-lights boost.";
            if (r.haLevels) text += " Home Assistant helpers set these levels; these apply only when it cannot be reached.";
            r.caption.Text = text;
        }
    }

    void Say(string text, bool problem) {
        status.Text = text;
        status.Foreground = problem ? Palette.Error : Palette.Secondary;
    }

    // MARK: actions

    /// The window as an edit, or null when something typed is not valid (`report`: say what in the footer).
    /// One monitor card as an edit: its values, and which of its boxes were changed (an untouched box keeps the file's number).
    SettingsEdit.Monitor? MonitorEdit(string key, bool report) {
        var r = rows.First(x => x.mon.Key == key);
        int? contrast = null;
        bool contrastKeep = false, litKeep = false;
        if (r.contrast != null) {
            var (ok, v, keep) = ContrastRule.ParseField(r.contrast.Text, r.contrastLoaded);
            if (!ok) { if (report) Say($"Contrast for {r.label.Text} is 0 to 100, or empty to leave it unset.", true); return null; }
            contrast = v; contrastKeep = keep;
        }
        int? dimBelow = null; bool dimKeep = true;
        if (r.dim != null) {
            var (dimOk, dimValue, keepDim) = DimBelow.ParseField(r.dim.Text, r.dimLoaded);
            if (!dimOk) { if (report) Say($"Dim below minimum for {r.label.Text} is 0 to {(int)DimBelow.MaxDim}, or empty for off.", true); return null; }
            dimBelow = dimValue; dimKeep = keepDim;
        }
        int? warmth = null; bool warmEditable = false, warmNight = false, warmNightEditable = false;
        if (warm.TryGetValue(r.mon.Key, out var wb)) {
            warmNight = wb.night.IsChecked == true;
            warmEditable = wb.slider.Value != wb.loaded;   // an untouched slider keeps the file's number, a decimal included
            warmth = wb.slider.Value > 0 ? SettingsRule.Percent(wb.slider.Value) : null;   // far left is off: both keys go
            warmNightEditable = warmNight != wb.nightLoaded;
        }
        int? lit = null;
        {   // kept even while the box is hidden by another choice (an edit is not dropped because the source changed)
            // The same rule as contrast: 0 to 100, or empty for none.
            var (litOk, litValue, keepLit) = ContrastRule.ParseField(r.nightLights.Text, r.nightLightsLoaded);
            if (!litOk) { if (report) Say($"Lights on for {r.label.Text} is 0 to 100, or empty to keep Night plus the room-lights boost.", true); return null; }
            lit = litValue; litKeep = keepLit;
        }
        return new SettingsEdit.Monitor(r.mon.D.Friendly, matchTexts.GetValueOrDefault(r.mon.Key) ?? ConfigPatch.SuggestMatch(r.mon.D.Friendly), r.label.Text,
                                          Whole(r.day.Value), Whole(r.blind.Value), Whole(r.night.Value), contrast, r.contrast != null && !contrastKeep,
                                          lit, !litKeep, dimBelow, r.dim != null && !dimKeep,
                                          r.soft?.IsChecked == true, r.soft != null && (r.soft.IsChecked == true) != r.softLoaded, warmth, warmEditable, warmNight, warmNightEditable) {
            ColorEditable = colors.TryGetValue(r.mon.Key, out var cs) && cs.Shown,
            ColorProfile = colors.TryGetValue(r.mon.Key, out var c1) ? ProfileOf(c1.Profile, c1.ProfileShown, c1.LoadedProfile) : null,
            ColorProfileDark = colors.TryGetValue(r.mon.Key, out var c2) ? ProfileOf(c2.ProfileDark, c2.ProfileShown, c2.LoadedProfileDark) : null,
            ColorPreset = colors.TryGetValue(r.mon.Key, out var c3) ? PresetOf(c3.Preset, c3.PresetShown, c3.LoadedPreset) : null,
            ColorPresetDark = colors.TryGetValue(r.mon.Key, out var c4) ? PresetOf(c4.PresetDark, c4.PresetShown, c4.LoadedPresetDark) : null,
            ColorByAppearance = colors.TryGetValue(r.mon.Key, out var c5) && c5.ByAppearance.IsChecked == true };
    }

    /// `strict`: say what is not valid and give up. Not strict (the window as it loaded, to compare against): the three checks that a file
    /// still being completed fails (a source with no location or address yet) are left out.
    SettingsEdit? BuildEdit(bool report, bool strict = true) {
        bool blank = lat.Text.Trim() == "" && lon.Text.Trim() == "";
        if (strict && !blank && Coords == null) { if (report) Say("Latitude is −90 to 90 and longitude −180 to 180, like 51.48 and 0.00.", true); return null; }
        if (strict && SourceTag == "sun" && Coords == null) { if (report) Say("The sun needs a location: type it or use Locate me.", true); return null; }
        if (strict && SourceTag == "homeAssistant" && haUrl.Text.Trim() == "") { if (report) Say("Home Assistant needs its URL.", true); return null; }
        var values = new Dictionary<string, double>();
        foreach (var f in TuningField.All) {
            if (!tuneRows.TryGetValue(f.Id, out var r)) {   // not in the window (timing): keep what the file has
                if (loadedTune.TryGetValue(f.Id, out var kept)) values[f.Id] = kept;
                continue;
            }
            string text = r.box.Text.Trim();
            if (text == "") continue;
            if (loadedTune.TryGetValue(f.Id, out var untouched) && text == Fmt(untouched)) { values[f.Id] = untouched; continue; }   // untouched: the file's own number, not the one the box shows
            if (Num(text) is not double v) { if (report) Say($"{f.Label} {f.Unit}: \"{text}\" is not a number.", true); return null; }
            values[f.Id] = v;
        }
        var mons = new List<SettingsEdit.Monitor>();
        foreach (var r in rows) {
            if (MonitorEdit(r.mon.Key, report) is not { } me) return null;
            mons.Add(me);
        }
        return new SettingsEdit(SourceTag, Coords?.lat, Coords?.lon, mons,
            haUrl.Text, autoSwitch.Text, sun.Text, cover.Text, lights.Text, values, roomBox.IsChecked == true) {
            Light = daylightSensor.Text };
    }

    /// What a Save would write, worked out from the window and the file as they are now.
    sealed record SavePlan(List<ConfigChange> Changes, List<ConfigConflict> Conflicts, string? Newest);

    /// The values the user changed (the window against the window as it loaded), and what the file has done to them since. Null, with the
    /// reason in the footer, when a typed value is not valid or the file cannot be read.
    SavePlan? MakePlan() {
        var changes = new List<ConfigChange>();
        if (SettingsDirty) {
            var edit = BuildEdit(report: true);
            if (edit == null) return null;
            if (loadedEdit == null) { Say("config.json did not load cleanly, so there is nothing to compare your edits with. Reload shows it.", true); return null; }
            try { changes = ConfigPatch.Changes(loadedEdit, edit, baselineText); }
            catch (InvalidDataException e) { Say(e.Message, true); return null; }
        }
        string? now;
        try { now = File.Exists(path) ? File.ReadAllText(path) : null; }
        catch (Exception e) { Say("config.json could not be read: " + e.Message + "; nothing was saved", true); return null; }
        var conflicts = now == opened ? [] : ConfigPatch.Conflicts(changes, baselineText, now, usbDirty: false, audio.ChangedKeys);
        return new SavePlan(changes, conflicts, now);
    }

    /// The conflicts of a plan: none, or all answered already (an answer covers exactly the conflicts it was given), or the banner asks.
    /// Returns the changes to write, or null when the banner is up.
    List<ConfigChange>? Settle(SavePlan p) {
        if (p.Conflicts.Count == 0) { conflict = Conflict.None; return p.Changes; }
        if (answered is { } a && p.Conflicts.All(c => a.Conflicts.Contains(c))) return ConfigPatch.Resolve(p.Changes, p.Conflicts, a.KeepMine);
        answered = null; conflictList = p.Conflicts; conflict = Conflict.Fields;
        ShowBanner();
        return null;
    }

    /// The user's answer to the conflicts shown: it covers those, and the Save goes on (asking again if the file has changed meanwhile).
    void Answer(List<ConfigConflict> list, bool keepMine) {
        answered = (list, keepMine); conflict = Conflict.None;
        ShowBanner();
        Save();
    }

    /// The one write: the changes onto the file as it is now, the result checked to load, then an atomic replace. Nothing is written when
    /// anything is wrong; the file is compared again right before the replace.
    void Save() {
        if (!CanSave) return;
        var p = MakePlan();
        if (p == null) return;
        var changes = Settle(p);
        if (changes == null) return;
        // "Use the file's": those lists are the file's as it is now; the other keeps its edits.
        if (answered is { KeepMine: false } && p.Conflicts.Where(c => c.Audio).Select(c => c.Path.Split('\u001f')[1]).ToList() is { Count: > 0 } dropped) {
            audio.UseFile(dropped, p.Newest);
            audioPane.Show(audio);
        }
        try {
            bool audioSaved = audio.AnyChanged;
            if (ConfigPatch.SaveText(changes, audio, p.Newest) is { } text) {
                string? again = File.Exists(path) ? File.ReadAllText(path) : null;
                if (again != p.Newest) { answered = null; Say("config.json changed while it was being saved. Nothing was written; Save again to check it.", true); return; }
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                string tmp = path + ".tmp";
                File.WriteAllText(tmp, text);
                File.Move(tmp, path, overwrite: true);
            }
            Log.Write($"settings: saved config.json ({changes.Count} change{(changes.Count == 1 ? "" : "s")}{(audioSaved ? ", Audio" : "")})");
            // An address typed in this window is approved for the token, but only if that is what the file holds now (a "keep the file's" answer may have dropped it).
            if (TokenDestinationRule.UrlToApprove(haUrl.Text, haUrlLoaded, Config.Parse(File.ReadAllText(path)).cfg.HomeAssistant?.Url) is { } approve)
                TokenGate.TrustUrlEdit(TokenDestination.Create(approve, tokenName));
            app.Reload();
            CloseNow();
        } catch (InvalidDataException e) {
            Say(e.Message, true);
        } catch (Exception e) {
            Say("config.json could not be read or saved: " + e.Message, true);
        }
    }

    /// One position request through the Windows location service (System.Device in Windows PowerShell),
    /// so the app needs no WinRT runtime. Nothing is tracked; the result is rounded to two decimals.
    async Task Locate() {
        locate.IsEnabled = false; Say("Looking for your location…", false);
        const string script = """
            Add-Type -AssemblyName System.Device
            $w = New-Object System.Device.Location.GeoCoordinateWatcher([System.Device.Location.GeoPositionAccuracy]::Default)
            if (-not $w.TryStart($false, [TimeSpan]::FromSeconds(10))) { 'off'; exit }
            $end = (Get-Date).AddSeconds(15)
            while ($w.Status -ne 'Ready' -and $w.Permission -ne 'Denied' -and (Get-Date) -lt $end) { Start-Sleep -Milliseconds 200 }
            if ($w.Permission -eq 'Denied') { 'denied'; exit }
            $c = $w.Position.Location
            if ($c.IsUnknown) { 'unknown' } else { [string]::Format([cultureinfo]::InvariantCulture, '{0:F2},{1:F2}', $c.Latitude, $c.Longitude) }
            """;
        string answer;
        try {
            using var p = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"), ["-NoProfile", "-NonInteractive", "-Command", script]) {
                RedirectStandardOutput = true, UseShellExecute = false, CreateNoWindow = true })!;
            using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));   // one limit for the whole request
            try {
                var output = p.StandardOutput.ReadToEndAsync(limit.Token);
                await p.WaitForExitAsync(limit.Token);
                answer = (await output).Trim();
            } catch (OperationCanceledException) {
                try { p.Kill(entireProcessTree: true); } catch { }
                answer = "unknown";
            }
        } catch (Exception e) { Log.Write("locate: " + e.Message); answer = "unknown"; }
        locate.IsEnabled = true;
        var parts = answer.Split(',');
        if (parts.Length == 2 && Num(parts[0]) is double a && Num(parts[1]) is double b) {
            lat.Text = a.ToString("0.00", CultureInfo.InvariantCulture); lon.Text = b.ToString("0.00", CultureInfo.InvariantCulture);
            Say("Location found.", false);
        } else if (answer is "denied" or "off") {
            Say("Location is off for desktop apps. Turn it on in Settings → Privacy & security → Location, or type the coordinates.", true);
        } else {
            Say("Could not find your location. Type the coordinates instead.", true);
        }
    }

    /// Whether a token is stored, never the token itself.
    void ShowTokenState(string name) {
        tokenName = name;
        tokenState.Text = (FixedTokenStored ?? Cred.Stored(name)) ? "Token: stored" : "Token: not stored. Use Token… to paste one.";
    }

    void AskToken() {
        var (c, _) = Config.Load(path);
        // The address the file holds as the window opens: a token pasted here is approved for that one only.
        var opened = TokenGate.Destination(c.HomeAssistant);
        var t = TokenDialog.Ask(c.TokenName, opened?.Shown);
        if (t == null) return;
        if (Cred.Write(c.TokenName, "homeassistant", t)) {
            TokenGate.Trust(opened);
            // The token the app uses now only when it is the one the running config names; another name waits for Save.
            if (c.TokenName == app.Cfg.TokenName) app.TokenSaved(t);
            ShowTokenState(c.TokenName); Say("Token saved.", false);
        }
        else Say("Windows could not save the token in Credential Manager.", true);
    }

    /// Checks the URL and the stored token, then that each entity typed here exists.
    async Task Test() {
        var ids = new[] { cover.Text, lights.Text, autoSwitch.Text, sun.Text, daylightSensor.Text }.Select(s => s.Trim()).Where(s => s != "").ToList();
        if (ids.FirstOrDefault(s => !Config.IsEntityId(s)) is { } bad) { Say($"\"{bad}\" is not an entity id like light.office.", true); return; }
        var (c, _) = Config.Load(path);
        var probe = new Config { HomeAssistant = new HaConfig { Url = haUrl.Text.Trim(), TokenName = c.HomeAssistant?.TokenName } };
        // The token goes only to the address already approved on this computer (TokenGate): never the running server's token to
        // an address typed here. A typed one is tried without it; saving it approves it, and then Test sends the token.
        bool withToken = TokenDestinationRule.TestMayUseToken(TokenGate.Destination(probe.HomeAssistant), TokenGate.Remembered);
        string template = ids.Count == 0 ? "ok" : string.Join(" ", ids.Select(id => $"{{{{ '{id}' if states('{id}') in ['unknown', 'unavailable'] else '' }}}}"));
        test.IsEnabled = false; Say("Testing…", false);
        if (!withToken) {
            var why = await HAClient.Probe(probe.HomeAssistant!.Url!);
            test.IsEnabled = true;
            Say(why ?? "Home Assistant answers at this address. Save it so Daylit may send it the token, then test again.", why != null);
            return;
        }
        var answer = await HAClient.CallWithToken(probe, "/api/template", new { template }, Cred.ReadUsable(probe.TokenName));
        test.IsEnabled = true;
        if (answer == null) { Say((HAClient.LastError ?? "Cannot reach Home Assistant") + (HAClient.LastCause != null ? $" ({HAClient.LastCause})" : ""), true); return; }
        var missing = answer.Split(' ', StringSplitOptions.RemoveEmptyEntries).Where(s => s != "ok").ToList();
        if (missing.Count == 0) Say("Connected to Home Assistant.", false);
        else Say("Connected, but not found or unavailable: " + string.Join(", ", missing), true);
    }
}

/// Grey example text over an empty box: Narrator reads the box's own name and help text instead.
sealed class HiddenText : TextBlock {
    protected override System.Windows.Automation.Peers.AutomationPeer? OnCreateAutomationPeer() => null;
}

/// "Save changes to Settings?" with Save, Discard and Keep editing (Esc and the close button keep editing).
static class CloseChoice {
    public enum Result { Save, Discard, Keep }

    public static Result Ask(Window owner) {
        var result = Result.Keep;
        var save = new Button { Content = "Save", IsDefault = true, MinWidth = 90, Margin = new Thickness(0, 0, 8, 0) };
        var discard = new Button { Content = "Discard", MinWidth = 90, Margin = new Thickness(0, 0, 8, 0) };
        var keep = new Button { Content = "Keep editing", IsCancel = true, MinWidth = 110 };
        var w = new Window {
            Title = "Daylit settings", Owner = owner, SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, ShowInTaskbar = false, FontFamily = Palette.Ui, FontSize = 14,
            Content = new StackPanel {
                Margin = new Thickness(24), MaxWidth = 460,
                Children = {
                    new TextBlock { Text = "Save changes to Settings?", FontSize = 16, FontWeight = FontWeights.SemiBold },
                    new TextBlock { Text = "Your changes are lost if you discard them.", TextWrapping = TextWrapping.Wrap, Opacity = 0.75, Margin = new Thickness(0, 8, 0, 20) },
                    new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Children = { save, discard, keep } },
                },
            },
        };
        save.Click += (_, _) => { result = Result.Save; w.DialogResult = true; };
        discard.Click += (_, _) => { result = Result.Discard; w.DialogResult = true; };
        w.ShowDialog();
        return result;
    }
}
