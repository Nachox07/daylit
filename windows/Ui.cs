// The tray flyout, the on-screen indicator, the token prompt and the global hotkeys.
// WPF with the Fluent theme (Application.ThemeMode) for the controls; the flyout gets the Mica Alt
// backdrop on Windows 11 22H2+ (with transparency effects on) and a solid colour elsewhere.
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shell;
using System.Windows.Threading;
using Microsoft.Win32;
using WF = System.Windows.Forms;
using WI = System.Windows.Input;

namespace Daylit;

/// Colours not covered by the Fluent control styles, following the system light/dark setting.
static class Palette {
    static SolidColorBrush B(uint argb) { var b = new SolidColorBrush(Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb)); b.Freeze(); return b; }
    public static bool Dark => Theme.Dark;
    public static Brush Text => Dark ? B(0xFFFFFFFF) : B(0xE4000000);
    public static Brush Secondary => Dark ? B(0xC5FFFFFF) : B(0x9E000000);
    public static Brush Card => Dark ? B(0x0DFFFFFF) : B(0xB3FFFFFF);
    public static Brush CardBorder => Dark ? B(0x19000000) : B(0x0F000000);
    public static Brush Solid => Dark ? B(0xFF2C2C2C) : B(0xFFF3F3F3);
    public static Brush Osd => Dark ? B(0xF02C2C2C) : B(0xF5F9F9F9);
    public static Brush Track => Dark ? B(0x8BFFFFFF) : B(0x72000000);
    public static Brush Error => Dark ? B(0xFFFF99A4) : B(0xFFC42B1C);
    /// The Windows accent colour (DWM stores it as ABGR).
    public static Brush Accent {
        get {
            if (Theme.Force == null && Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\DWM", "AccentColor", null) is int abgr) {
                uint v = unchecked((uint)abgr);
                var b = new SolidColorBrush(Color.FromRgb((byte)v, (byte)(v >> 8), (byte)(v >> 16))); b.Freeze(); return b;
            }
            return Dark ? B(0xFF4CC2FF) : B(0xFF005FB8);
        }
    }
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    public static readonly FontFamily Ui = new("Segoe UI Variable Text, Segoe UI");
    public const string Monitor = "", SunLow = "", SunHigh = "", Gear = "";
    public const string Speaker = "\uE767";
}

sealed class Flyout : Window {
    readonly Controller app;
    readonly StackPanel rows = new();
    readonly TextBlock offHint, autoSub, error;
    readonly CheckBox auto;
    readonly Grid autoRow;
    readonly Border suggestCard;      // a change of levels Daylit noticed (Suggest.cs), shown only while one is pending
    readonly TextBlock suggestText;
    readonly StackPanel updateBox;     // "Daylit X.Y.Z is available" (Update.cs), shown only while a newer version waits
    readonly TextBlock updateText, updateNotes, updateNote;
    readonly Button whatsNew;
    readonly List<Border> cards = new();
    readonly List<(Mon m, Slider s, TextBlock pct, TextBlock note, Border card, Button member, Slider? vol, TextBlock? volPct)> rowViews = new();
    Button? link;
    IntPtr hwnd;
    bool syncing;

    public Flyout(Controller app) {
        this.app = app;
        Title = "Daylit";
        WindowStyle = WindowStyle.None; ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; Topmost = true;
        Width = 340; SizeToContent = SizeToContent.Height;
        Left = -32000; Top = -32000;   // first shown off-screen, then moved next to the tray in pixels
        FontFamily = Palette.Ui; FontSize = 14;
        // A frameless window that still gets the DWM shadow, rounded corners and backdrop.
        WindowChrome.SetWindowChrome(this, new WindowChrome {
            CaptionHeight = 0, GlassFrameThickness = new Thickness(-1), ResizeBorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(0), UseAeroCaptionButtons = false });

        // Daily controls only: the monitors and Automatic. Everything set once lives in the gear menu.
        var root = new StackPanel { Margin = new Thickness(16, 14, 16, 16) };

        var header = new Grid { Margin = new Thickness(0, 0, 0, 12) };
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        link = LinkButton();
        Grid.SetColumn(link, 1);
        header.Children.Add(link);
        header.Children.Add(new TextBlock { Text = "Daylit", FontSize = 15, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
        var gear = new Button { Content = new TextBlock { Text = Palette.Gear, FontFamily = Palette.Icons, FontSize = 14 },
                                Padding = new Thickness(8, 6, 8, 6), ToolTip = "Settings" };
        System.Windows.Automation.AutomationProperties.SetName(gear, "Settings");
        gear.Click += (_, _) => GearMenu(gear);
        Grid.SetColumn(gear, 2);
        header.Children.Add(gear);
        root.Children.Add(header);

        root.Children.Add(rows);

        offHint = Small("Set a location or Home Assistant in the config file (gear menu) for automatic brightness.");
        offHint.Margin = new Thickness(2, 4, 2, 0);
        root.Children.Add(offHint);

        // "Automatic": a label, a one-line caption with what it is following, and a switch on the right.
        autoRow = new Grid { Margin = new Thickness(2, 4, 0, 0) };
        autoRow.ColumnDefinitions.Add(new ColumnDefinition());
        autoRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        autoSub = Small("");
        autoSub.TextWrapping = TextWrapping.NoWrap; autoSub.TextTrimming = TextTrimming.CharacterEllipsis;
        var autoText = new StackPanel { VerticalAlignment = VerticalAlignment.Center,
                                        Children = { new TextBlock { Text = "Automatic", FontWeight = FontWeights.SemiBold }, autoSub } };
        auto = new CheckBox { Style = SwitchStyle.Value, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 0, 0) };
        System.Windows.Automation.AutomationProperties.SetName(auto, "Automatic brightness");
        // Checked/Unchecked, not Click: UI Automation (Narrator, Voice Access, agents) toggles without a click.
        OnToggle(auto, on => app.SetAuto(on));
        auto.Checked += (_, _) => PaintSwitch(auto); auto.Unchecked += (_, _) => PaintSwitch(auto);
        Grid.SetColumn(auto, 1);
        autoRow.Children.Add(autoText); autoRow.Children.Add(auto);
        root.Children.Add(autoRow);

        // A change of levels Daylit noticed from repeated hand changes (Suggest.cs). Nothing changes without Apply.
        suggestText = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) };
        var apply = new Button { Content = "Apply", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 0, 8, 0),
                                 ToolTip = "Set the new level. A level from Home Assistant changes there; otherwise in config.json." };
        apply.Click += (_, _) => app.ApplySuggestion();
        var notNow = new Button { Content = "Not now", Padding = new Thickness(12, 4, 12, 4), ToolTip = "No suggestion for this monitor for 7 days" };
        notNow.Click += (_, _) => app.DismissSuggestion();
        suggestCard = Card(new StackPanel { Children = { suggestText, new StackPanel { Orientation = Orientation.Horizontal, Children = { apply, notNow } } } });
        suggestCard.Margin = new Thickness(0, 12, 0, 0);
        suggestCard.Visibility = Visibility.Collapsed;
        root.Children.Add(suggestCard);

        // A newer Daylit: one line, Download (the release page), What's new and Not now. Release notes are plain text.
        updateText = new TextBlock { FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
        var download = new Button { Content = "Download", FontSize = 12, Padding = new Thickness(10, 3, 10, 3), Margin = new Thickness(0, 0, 6, 0), ToolTip = "Open the release page" };
        download.Click += (_, _) => app.DownloadUpdate();
        whatsNew = new Button { Content = "What's new", FontSize = 12, Padding = new Thickness(10, 3, 10, 3), Margin = new Thickness(0, 0, 6, 0) };
        whatsNew.Click += (_, _) => app.ToggleUpdateNotes();
        var later = new Button { Content = "Not now", FontSize = 12, Padding = new Thickness(10, 3, 10, 3), ToolTip = "Not for this version; a newer one shows again" };
        later.Click += (_, _) => app.DismissUpdate();
        updateNotes = Small(""); updateNotes.Margin = new Thickness(0, 8, 0, 0);
        updateBox = new StackPanel { Margin = new Thickness(2, 12, 2, 0), Visibility = Visibility.Collapsed, Children = {
            updateText,
            new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 0), Children = { download, whatsNew, later } },
            updateNotes } };
        root.Children.Add(updateBox);
        updateNote = Small(""); updateNote.Margin = new Thickness(2, 10, 2, 0); updateNote.Visibility = Visibility.Collapsed;
        root.Children.Add(updateNote);

        error = Small(""); error.Margin = new Thickness(2, 10, 2, 0);
        root.Children.Add(error);

        Content = root;
        SourceInitialized += (_, _) => { hwnd = new WindowInteropHelper(this).Handle; ApplyTheme(); };
        Deactivated += (_, _) => Hide();
        SizeChanged += (_, _) => { if (IsVisible) PlaceAtTray(); };   // grows with the monitor list
        ApplyTheme();
        Rebuild();
    }

    /// A Windows 11-style switch for a CheckBox (WPF's Fluent theme has no ToggleSwitch). Its colours
    /// come from Background / BorderBrush / Foreground, set by PaintSwitch from our palette.
    static readonly Lazy<Style> SwitchStyle = new(() => (Style)System.Windows.Markup.XamlReader.Parse("""
        <Style xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="CheckBox">
          <Setter Property="Cursor" Value="Hand"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="CheckBox">
                <Grid Background="Transparent">
                  <Border Width="40" Height="20" CornerRadius="10" BorderThickness="1"
                          BorderBrush="{TemplateBinding BorderBrush}" Background="{TemplateBinding Background}"/>
                  <Ellipse x:Name="Knob" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Width="12" Height="12" HorizontalAlignment="Left"
                           Margin="5,0,0,0" Fill="{TemplateBinding Foreground}"/>
                </Grid>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsChecked" Value="True">
                    <Setter TargetName="Knob" Property="Margin" Value="23,0,0,0"/>
                  </Trigger>
                  <Trigger Property="IsEnabled" Value="False">
                    <Setter Property="Opacity" Value="0.5"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Style>
        """));

    static void PaintSwitch(CheckBox c) {
        bool on = c.IsChecked == true;
        c.Background = on ? Palette.Accent : Brushes.Transparent;
        c.BorderBrush = on ? Palette.Accent : Palette.Secondary;
        c.Foreground = on ? Brushes.White : Palette.Secondary;
    }

    static TextBlock Small(string t) => new() { Text = t, FontSize = 12, TextWrapping = TextWrapping.Wrap, Foreground = Palette.Secondary, Tag = "secondary" };

    Border Card(UIElement child) {
        var b = new Border { Child = child, CornerRadius = new CornerRadius(8), Padding = new Thickness(12, 10, 12, 10),
                             BorderThickness = new Thickness(1), Background = Palette.Card, BorderBrush = Palette.CardBorder };
        cards.Add(b);
        return b;
    }

    void OnToggle(CheckBox c, Action<bool> set) {
        c.Checked += (_, _) => { if (!syncing) set(true); };
        c.Unchecked += (_, _) => { if (!syncing) set(false); };
    }

    void GearMenu(Button anchor) {
        var m = new ContextMenu { PlacementTarget = anchor, Placement = PlacementMode.Bottom };
        MenuItem Item(string text, Action a, string? keys = null) { var i = new MenuItem { Header = text, InputGestureText = keys ?? "" }; i.Click += (_, _) => a(); return i; }   // the gesture text is display only: the global hotkey does the work
        MenuItem Check(string text, bool on, Action<bool> set) {
            var i = new MenuItem { Header = text, IsCheckable = true, IsChecked = on };
            i.Click += (_, _) => set(i.IsChecked);
            return i;
        }
        // The monitors' items (turn off, inputs: flat with one monitor, a submenu each with more), then what is turned off.
        var mm = app.GetMonitorMenus();
        if (mm.Flat) { foreach (var g in mm.Monitors) foreach (var (text, run, keys) in g.Items) m.Items.Add(Item(text, run, keys)); }
        else {
            foreach (var g in mm.Monitors) {
                var sub = new MenuItem { Header = g.Name };
                foreach (var (text, run, keys) in g.Items) sub.Items.Add(Item(text, run, keys));
                m.Items.Add(sub);
            }
        }
        foreach (var (text, run, keys) in mm.TurnOn) m.Items.Add(Item(text, run, keys));
        if (m.Items.Count > 0) m.Items.Add(new Separator());
        m.Items.Add(Item(Theme.Dark ? "Switch to light mode" : "Switch to dark mode", app.ToggleDark, app.ThemeKeyOk ? Settings.ThemeKey.ToString() : null));
        var look = Check("Light or dark mode from daylight", Settings.AutoLook, app.SetLook);
        look.IsEnabled = app.Source != Source.Off;
        m.Items.Add(look);
        m.Items.Add(new Separator());
        m.Items.Add(Item("Settings…", app.ShowSettings));
        m.Items.Add(Item("Keyboard shortcuts…", app.EditShortcuts));
        m.Items.Add(Item("Check for updates…", () => _ = app.CheckForUpdates(manual: true)));
        m.Items.Add(new Separator());
        m.Items.Add(Item("Quit Daylit", app.Quit));
        m.IsOpen = true;
    }

    /// The round link button in the header next to the gear: one switch for every monitor, however many there are.
    Button LinkButton() {
        var b = new Button {
            Width = 26, Height = 26, Padding = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center,
            Content = new TextBlock { Text = "", FontFamily = Palette.Icons, FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
        };
        b.Template = (ControlTemplate)System.Windows.Markup.XamlReader.Parse("""
            <ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="Button">
              <Border CornerRadius="13" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1">
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
            </ControlTemplate>
            """);
        b.Cursor = WI.Cursors.Hand;
        b.Click += (_, _) => app.SetSync(!Settings.SyncMonitors || !app.SyncAll);   // a partial group: link them all
        System.Windows.Automation.AutomationProperties.SetName(b, "Sync monitors");
        return b;
    }

    void StyleLink() {
        if (link == null) return;
        bool on = Settings.SyncMonitors, all = app.SyncAll, many = app.Mons.Count > 2;
        link.Visibility = app.Mons.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        // Filled: all linked. Accent outline: some taken out of the group. Plain: off.
        link.Background = on && all ? Palette.Accent : Brushes.Transparent;
        link.BorderBrush = on ? Palette.Accent : Brushes.Transparent;
        link.Foreground = on && all ? Brushes.White : on ? Palette.Accent : Palette.Secondary;
        link.ToolTip = !on ? "Link monitors: brightness changes apply to every monitor, keeping how much brighter each one is."
                     : all ? "Monitors linked. Click to unlink." + (many ? " The link on each monitor takes it out of the group." : "")
                     : "Some monitors linked. Click to link them all.";
        System.Windows.Automation.AutomationProperties.SetHelpText(link, !on ? "Off" : all ? "On" : "Some");
        foreach (var r in rowViews) {
            bool member = app.IsLinked(r.m);
            r.card.BorderBrush = member ? Palette.Accent : Palette.CardBorder;
            r.member.Visibility = on && many ? Visibility.Visible : Visibility.Collapsed;
            r.member.Foreground = member ? Palette.Accent : Palette.Secondary;
            r.member.Opacity = member ? 1 : 0.5;
            r.member.ToolTip = member ? "Linked. Click to move this monitor on its own." : "Not linked. Click to link it with the others.";
            System.Windows.Automation.AutomationProperties.SetHelpText(r.member, member ? "On" : "Off");
        }
    }

    string KeysHint {
        get {
            string keys = Shortcut.Pair(Settings.Up, Settings.Down);
            string hint = app.HotkeysOk ? $"{keys}: the screen with the active window. Add Shift for fine steps."
                                        : $"{keys} are taken by another app. Change them in the gear menu.";
            return app.ThemeKeyOk ? hint : $"{hint} {Settings.ThemeKey} (light/dark) is taken by another app; change it in the gear menu.";
        }
    }

    /// One card per detected monitor; called when the monitor list or the config changes.
    public void Rebuild() {
        foreach (var r in rowViews) cards.Remove(r.card);
        rows.Children.Clear(); rowViews.Clear();
        if (app.Mons.Count == 0) {
            var none = Small("No external monitors. Plug one in and Daylit takes over; the built-in screen stays with Windows.");
            none.Margin = new Thickness(2, 0, 2, 4);
            rows.Children.Add(none);
        }
        for (int i = 0; i < app.Mons.Count; i++) {
            var m = app.Mons[i];
            var top = new Grid { Margin = new Thickness(0, 0, 0, 4) };
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            top.ColumnDefinitions.Add(new ColumnDefinition());
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var icon = new TextBlock { Text = Palette.Monitor, FontFamily = Palette.Icons, FontSize = 16, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 10, 0) };
            var name = new TextBlock { Text = m.Label, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            var note = Small(""); note.VerticalAlignment = VerticalAlignment.Center; note.Margin = new Thickness(8, 0, 8, 0); note.TextWrapping = TextWrapping.NoWrap;
            // "manual ✕": a hand-set level follows the automatic one at its distance until sunset; a click goes back to automatic.
            note.MouseLeftButtonUp += (_, e) => { if (m.Manual) { app.Resume(m); e.Handled = true; } };
            var pct = new TextBlock { Text = "–", VerticalAlignment = VerticalAlignment.Center, MinWidth = 40, TextAlignment = TextAlignment.Right };
            Typography.SetNumeralAlignment(pct, FontNumeralAlignment.Tabular);
            // With three or more monitors linked: leave or rejoin the group, one monitor at a time.
            var member = new Button { Content = new TextBlock { Text = "\uE71B", FontFamily = Palette.Icons, FontSize = 12 },
                                      Padding = new Thickness(4), Margin = new Thickness(0, 0, 6, 0), Background = Brushes.Transparent,
                                      BorderThickness = new Thickness(0), VerticalAlignment = VerticalAlignment.Center, Cursor = WI.Cursors.Hand,
                                      Visibility = Visibility.Collapsed };
            System.Windows.Automation.AutomationProperties.SetName(member, $"Link {m.Label}");
            member.Click += (_, _) => app.ToggleMember(m);
            Grid.SetColumn(name, 1); Grid.SetColumn(note, 2); Grid.SetColumn(member, 3); Grid.SetColumn(pct, 4);
            top.Children.Add(icon); top.Children.Add(name); top.Children.Add(note); top.Children.Add(member); top.Children.Add(pct);

            var bottom = new Grid();
            bottom.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            bottom.ColumnDefinitions.Add(new ColumnDefinition());
            bottom.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var low = new TextBlock { Text = Palette.SunLow, FontFamily = Palette.Icons, FontSize = 12, VerticalAlignment = VerticalAlignment.Center, Foreground = Palette.Secondary, Tag = "secondary" };
            var high = new TextBlock { Text = Palette.SunHigh, FontFamily = Palette.Icons, FontSize = 16, VerticalAlignment = VerticalAlignment.Center, Foreground = Palette.Secondary, Tag = "secondary" };
            var s = new Slider { Minimum = 0, Maximum = 100, SmallChange = 1, LargeChange = 6, TickFrequency = 1, IsSnapToTickEnabled = true,
                                 IsMoveToPointEnabled = true, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 8, 0) };
            System.Windows.Automation.AutomationProperties.SetName(s, $"{m.Label} brightness");   // screen readers and agents
            s.ToolTipOpening += (_, _) => s.ToolTip = KeysHint;
            s.ToolTip = KeysHint;
            s.GotMouseCapture += (_, _) => { Glide.Stop(s); m.Dragging = true; };
            s.LostMouseCapture += (_, _) => { m.Dragging = false; slowLogged = false; };
            s.ValueChanged += (_, e) => {
                if (syncing || Glide.Moving) return;
                Glide.Stop(s);   // the hand (mouse or arrow keys) wins over a glide
                int v = (int)Math.Round(e.NewValue);
                pct.Text = v + "%";
                var took = System.Diagnostics.Stopwatch.StartNew();
                app.UserSet(m, v);
                // Evidence for a drag that stutters: one line per drag when a step of the handler itself took long.
                if (took.ElapsedMilliseconds >= 8 && !slowLogged) { slowLogged = true; Log.Write($"slow: slider step on {m.Label} took {took.ElapsedMilliseconds} ms ({m.Control})"); }
            };
            Grid.SetColumn(s, 1); Grid.SetColumn(high, 2);
            bottom.Children.Add(low); bottom.Children.Add(s); bottom.Children.Add(high);

            var body = new StackPanel { Children = { top, bottom } };
            // The monitor's speakers (VCP 0x62): a row of its own, only for a monitor that reports a volume.
            Slider? vol = null; TextBlock? volPct = null;
            if (m.Volume != null) {
                var volRow = new Grid { Margin = new Thickness(0, 6, 0, 0) };
                volRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                volRow.ColumnDefinitions.Add(new ColumnDefinition());
                volRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var speaker = new TextBlock { Text = Palette.Speaker, FontFamily = Palette.Icons, FontSize = 14, VerticalAlignment = VerticalAlignment.Center, Foreground = Palette.Secondary, Tag = "secondary" };
                var vp = new TextBlock { Text = "–", VerticalAlignment = VerticalAlignment.Center, MinWidth = 40, TextAlignment = TextAlignment.Right, FontSize = 12, Foreground = Palette.Secondary, Tag = "secondary" };
                Typography.SetNumeralAlignment(vp, FontNumeralAlignment.Tabular);
                var v = new Slider { Minimum = 0, Maximum = 100, SmallChange = 1, LargeChange = VolumeRule.Step, TickFrequency = 1, IsSnapToTickEnabled = true,
                                     IsMoveToPointEnabled = true, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 8, 0),
                                     ToolTip = $"{Shortcut.VolumeUpKey} / {Shortcut.VolumeDownKey.KeyText}: the volume of the screen with the active window." };
                System.Windows.Automation.AutomationProperties.SetName(v, $"{m.Label} volume");
                v.ValueChanged += (_, e) => {
                    if (syncing) return;
                    int x = (int)Math.Round(e.NewValue);
                    vp.Text = x + "%";
                    app.UserVolume(m, x);
                };
                Grid.SetColumn(v, 1); Grid.SetColumn(vp, 2);
                volRow.Children.Add(speaker); volRow.Children.Add(v); volRow.Children.Add(vp);
                body.Children.Add(volRow);
                vol = v; volPct = vp;
            }
            var card = Card(body);
            rows.Children.Add(card);
            rowViews.Add((m, s, pct, note, card, member, vol, volPct));
            if (i < app.Mons.Count - 1) {
                rows.Children.Add(new Border { Height = 10 });   // the gap between cards
            }
        }
        Sync();
    }

    /// Copies the controller's state into the controls. Never moves a slider the user is holding.
    bool slowLogged;
    public void Sync() {
        // Rebuilt for another monitor list, or when a monitor's volume row comes or goes.
        if (rowViews.Count != app.Mons.Count || rowViews.Where((r, i) => !ReferenceEquals(r.m, app.Mons[i]) || (r.vol != null) != (r.m.Volume != null)).Any()) { Rebuild(); return; }
        syncing = true;
        try {
            foreach (var (m, s, pct, note, card, _, vol, volPct) in rowViews) {
                // The volume asked for while it is on its way, else the one the monitor confirmed; never under the hand.
                if (vol != null && volPct != null && m.Volume is int cv && !vol.IsMouseCaptureWithin) {
                    int shown = m.VolumeAsked ?? cv;
                    vol.Value = shown; volPct.Text = shown + "%";
                }
                s.IsEnabled = m.Usable;
                card.Opacity = m.Usable ? 1 : 0.55;
                note.Cursor = m.Manual ? WI.Cursors.Hand : null;
                note.ToolTip = m.Manual ? "Set by hand: follows the automatic level this far from it until the sun sets. Click to go back to automatic."
                    : m.D.Hdr ? (m.SdrFailing ? "HDR is on and Windows did not keep the SDR white level Daylit asked for. See daylit.log." : "HDR is on: brightness goes through Windows' SDR content brightness, not DDC/CI.") : null;
                note.Text = m.Soft ? (m.Manual ? "manual ✕" : "software dimming") : m.Untried ? "level not reported" : m.Reads == ReadState.Silent ? "refused (DDC/CI off?)"
                          : !m.On ? "no control: turn on HDR, or DDC/CI in its menu" : m.Manual ? "manual ✕" : m.D.Hdr ? (m.SdrFailing ? "HDR: change not kept" : "HDR")
                          : m.Reads == ReadState.WriteOnly ? "no readback" : "";
                if (m.Cur is int c) {
                    // A level from a hotkey glides at once, like the Mac's: only the hand on the slider holds it back.
                    bool held = s.IsMouseCaptureWithin || m.Dragging || (!m.ByKey && (DateTime.UtcNow - m.UserTouched).TotalSeconds < 1.5);
                    if (!held) Glide.To(s, Math.Clamp(c, 0, 100), animate: IsVisible && SystemParameters.ClientAreaAnimation);
                    pct.Text = (held ? (int)Math.Round(s.Value) : c) + "%";
                } else { pct.Text = "–"; if (m.Untried && !s.IsMouseCaptureWithin) Glide.To(s, 50, animate: false); }
            }
            StyleLink();
            bool automatic = app.Source != Source.Off;
            offHint.Visibility = automatic ? Visibility.Collapsed : Visibility.Visible;
            autoRow.Visibility = automatic ? Visibility.Visible : Visibility.Collapsed;
            auto.IsChecked = app.AutoOn;
            PaintSwitch(auto);
            autoSub.Text = app.Subtitle;
            autoSub.ToolTip = app.Subtitle == "" ? null : app.Subtitle;
            autoSub.Visibility = app.Subtitle == "" ? Visibility.Collapsed : Visibility.Visible;
            var sg = app.Suggestion;
            var sgMon = sg is { } pending ? app.Mons.FirstOrDefault(x => x.Key == pending.Monitor) : null;
            suggestCard.Visibility = sg != null && sgMon != null ? Visibility.Visible : Visibility.Collapsed;
            suggestText.Text = sg != null && sgMon != null ? sg.Sentence(sgMon.Label) : "";
            var up = app.UpdateShown ? app.Update : null;
            updateBox.Visibility = up != null ? Visibility.Visible : Visibility.Collapsed;
            updateText.Text = up != null ? $"Daylit {up.Version} is available" : "";
            whatsNew.Visibility = up is { Changes.Count: > 0 } ? Visibility.Visible : Visibility.Collapsed;
            whatsNew.Content = app.UpdateExpanded ? "Hide what's new" : "What's new";
            var (items, more) = UpdateCheck.Shown(up?.Changes ?? []);
            updateNotes.Text = string.Join("\n", items.Select(c => "• " + c)) + (more > 0 ? $"\nand {more} more" : "");
            updateNotes.Visibility = up != null && app.UpdateExpanded && items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            updateNote.Text = up == null ? app.UpdateNote ?? "" : "";
            updateNote.Visibility = updateNote.Text == "" ? Visibility.Collapsed : Visibility.Visible;
            string problem = string.Join("\n", new[] { app.Error, app.SuggestError }.Where(t => !string.IsNullOrEmpty(t)));   // an Apply that failed stays until the next suggestion action
            error.Text = problem;
            error.Visibility = problem == "" ? Visibility.Collapsed : Visibility.Visible;
        } finally { syncing = false; }
    }

    /// Re-reads light/dark: our colours, the window frame and the backdrop. The Fluent controls follow by themselves.
    public void ApplyTheme() {
        Foreground = Palette.Text;
        foreach (var c in cards) { c.Background = Palette.Card; c.BorderBrush = Palette.CardBorder; }
        StyleLink();
        PaintSwitch(auto);
        foreach (var t in FindSecondary(this)) t.Foreground = t == error ? Palette.Error : Palette.Secondary;
        error.Foreground = Palette.Error;
        if (hwnd == IntPtr.Zero) { Background = Win.HasBackdrop ? Brushes.Transparent : Palette.Solid; return; }
        Win.DarkFrame(hwnd, Theme.Dark);
        Win.RoundCorners(hwnd);
        if (Win.Backdrop(hwnd)) {
            Background = Brushes.Transparent;
            if (HwndSource.FromHwnd(hwnd)?.CompositionTarget is { } ct) ct.BackgroundColor = Colors.Transparent;
        } else Background = Palette.Solid;
    }

    static IEnumerable<TextBlock> FindSecondary(DependencyObject o) {
        foreach (var child in LogicalTreeHelper.GetChildren(o).OfType<DependencyObject>()) {
            if (child is TextBlock { Tag: "secondary" } t) yield return t;
            foreach (var x in FindSecondary(child)) yield return x;
        }
    }

    public void ShowAtTray() {
        Sync();
        if (!IsVisible) Show();
        ApplyTheme();
        PlaceAtTray();
        Activate();
    }

    /// Next to the tray: the corner of the working area beside the taskbar, on the screen under the cursor.
    void PlaceAtTray() {
        if (hwnd == IntPtr.Zero) return;
        var scr = WF.Screen.FromPoint(WF.Cursor.Position);
        var wa = scr.WorkingArea; var b = scr.Bounds;   // physical pixels (per-monitor DPI aware process)
        Win.Place(hwnd, (w, h) => {
            int gap = (int)Math.Round(12 * VisualTreeHelper.GetDpi(this).DpiScaleX);
            int x = wa.Left > b.Left ? wa.Left + gap : wa.Right - w - gap;
            int y = wa.Top > b.Top ? wa.Top + gap : wa.Bottom - h - gap;
            return (x, y);
        });
    }
}

/// The brightness indicator shown by the hotkeys, centred near the bottom of that monitor. Like Windows' own: it
/// fades in, the bar glides to each new level (a held key retargets the glide mid-way) and it fades out a moment
/// after the last press. With animations off in Windows (Settings → Accessibility → Visual effects) the bar jumps.
/// How a panel slider moves to a level set from outside it (keys, hotkeys, automatic): it glides like the indicator's
/// bar, and a new level mid-way retargets the glide. Its first level, a hidden panel or animations off: it jumps.
/// The glide runs on an attached value that copies itself into the slider, so the slider's own value is never held
/// by an animation and the hand can always take it.
static class Glide {
    /// The times and the curve are Rules.cs Motion, shared with the Mac (tests/parity/motion.json).
    public static readonly TimeSpan Duration = TimeSpan.FromSeconds(Motion.GlideSeconds);
    public static readonly IEasingFunction Ease = new GlideEase();
    static readonly DependencyProperty ShownProperty = DependencyProperty.RegisterAttached("Shown", typeof(double), typeof(Glide),
        new PropertyMetadata(0.0, (d, e) => Copy((Slider)d, (double)e.NewValue)));
    static readonly DependencyProperty TargetProperty = DependencyProperty.RegisterAttached("Target", typeof(double), typeof(Glide),
        new PropertyMetadata(double.NaN));
    static readonly DependencyProperty RunningProperty = DependencyProperty.RegisterAttached("Running", typeof(bool), typeof(Glide),
        new PropertyMetadata(false));

    /// True while a glide writes the slider: its ValueChanged is not the user's.
    public static bool Moving { get; private set; }

    public static void To(Slider s, double v, bool animate) {
        var target = (double)s.GetValue(TargetProperty);
        s.SetValue(TargetProperty, v);
        if (s.Value == v && !(bool)s.GetValue(RunningProperty)) return;
        if (!animate || double.IsNaN(target) || !Motion.Glides(s.Value, v)) { Stop(s); Copy(s, v); return; }
        if ((bool)s.GetValue(RunningProperty) && target == v) return;   // already on its way there
        var a = new DoubleAnimation(s.Value, v, Duration) { EasingFunction = Ease };
        a.Completed += (_, _) => s.SetValue(RunningProperty, false);
        s.SetValue(RunningProperty, true);
        s.BeginAnimation(ShownProperty, a);
    }

    /// Ends a glide where it is, without a jump.
    public static void Stop(Slider s) {
        if (!(bool)s.GetValue(RunningProperty) && !s.HasAnimatedProperties) return;
        s.SetValue(RunningProperty, false);
        var now = s.Value;
        s.SetValue(ShownProperty, now);
        s.BeginAnimation(ShownProperty, null);
        Copy(s, now);
    }

    /// The glide's in-between values are not whole points: the slider's snap to whole ticks would turn a smooth
    /// glide into steps, so it is off for the copy and back on for the hand.
    static void Copy(Slider s, double v) {
        Moving = true;
        var snap = s.IsSnapToTickEnabled;
        try { s.IsSnapToTickEnabled = false; s.Value = v; } finally { s.IsSnapToTickEnabled = snap; Moving = false; }
    }
}

/// Motion.Ease as a WPF easing function (EaseIn mode: the curve is used as it is, not mirrored).
sealed class GlideEase : EasingFunctionBase {
    public GlideEase() { EasingMode = EasingMode.EaseIn; }
    protected override double EaseInCore(double normalizedTime) => Motion.Ease(normalizedTime);
    protected override Freezable CreateInstanceCore() => new GlideEase();
}

sealed class Osd : Window {
    /// The level the bar shows right now, animated towards the real one.
    static readonly DependencyProperty ShownProperty = DependencyProperty.Register(nameof(Shown), typeof(double), typeof(Osd),
        new PropertyMetadata(0.0, (d, e) => ((Osd)d).SetBar((double)e.NewValue)));
    double Shown { get => (double)GetValue(ShownProperty); set => SetValue(ShownProperty, value); }
    string shownOn = "";   // the monitor (GDI name) the bar shows: names can repeat
    bool fadingOut;
    readonly TextBlock label = new() { FontSize = 14, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    readonly TextBlock pct = new() { FontSize = 14, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock icon = new() { Text = Palette.SunHigh, FontFamily = Palette.Icons, FontSize = 16, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 10, 0) };
    readonly Border panel, track = new() { Height = 4, CornerRadius = new CornerRadius(2) }, fill = new() { Height = 4, CornerRadius = new CornerRadius(2) };
    readonly Grid bar = new() { Margin = new Thickness(0, 10, 0, 0) };
    readonly DispatcherTimer hideT = new() { Interval = TimeSpan.FromSeconds(Motion.HoldSeconds) };
    IntPtr hwnd;

    public Osd() {
        WindowStyle = WindowStyle.None; AllowsTransparency = true; Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; Topmost = true; ShowActivated = false; Focusable = false;
        Width = 260; SizeToContent = SizeToContent.Height; Left = -32000; Top = -32000;
        Opacity = 0;   // the first Flash fades it in
        FontFamily = Palette.Ui;
        var top = new Grid();
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.ColumnDefinitions.Add(new ColumnDefinition());
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(label, 1); Grid.SetColumn(pct, 2);
        Typography.SetNumeralAlignment(pct, FontNumeralAlignment.Tabular);
        top.Children.Add(icon); top.Children.Add(label); top.Children.Add(pct);
        bar.ColumnDefinitions.Add(new ColumnDefinition());
        bar.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumnSpan(track, 2);
        bar.Children.Add(track); bar.Children.Add(fill);
        panel = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(16, 12, 16, 14), BorderThickness = new Thickness(1),
                             Child = new StackPanel { Children = { top, bar } } };
        Content = panel;
        SourceInitialized += (_, _) => { hwnd = new WindowInteropHelper(this).Handle; Win.MakeOverlay(hwnd); };
        hideT.Tick += (_, _) => {
            hideT.Stop();
            fadingOut = true;
            var fade = new DoubleAnimation(0, TimeSpan.FromSeconds(Motion.FadeOutSeconds)) { EasingFunction = Glide.Ease };
            fade.Completed += (_, _) => { if (!hideT.IsEnabled) Hide(); };
            BeginAnimation(OpacityProperty, fade);
        };
    }

    public void Flash(string name, int v, string gdi) {
        var motion = SystemParameters.ClientAreaAnimation;
        // Shown again (hidden or fading out), or another monitor: start at the new level, no glide from the old one.
        // Not Opacity: during the fade-in it is still low, and a held key would make the bar jump.
        var appearing = !IsVisible || fadingOut || gdi != shownOn;
        shownOn = gdi; fadingOut = false;
        Fill(name, v, animate: motion && !appearing);
        if (appearing && motion) BeginAnimation(OpacityProperty, new DoubleAnimation(1, TimeSpan.FromSeconds(Motion.FadeInSeconds)) { EasingFunction = Glide.Ease });
        else { BeginAnimation(OpacityProperty, null); Opacity = 1; }
        if (!IsVisible) Show();
        var b = (WF.Screen.AllScreens.FirstOrDefault(s => s.DeviceName == gdi) ?? WF.Screen.PrimaryScreen!).Bounds;
        if (hwnd != IntPtr.Zero) Win.Place(hwnd, (w, h) => (b.Left + (b.Width - w) / 2, b.Bottom - (int)(b.Height * 0.12) - h));
        hideT.Stop(); hideT.Start();
    }

    /// The indicator's content alone, filled in and detached from the window (snapshots).
    public FrameworkElement Detach(string name, int v) { Fill(name, v); Content = null; panel.Width = Width; return panel; }

    void Fill(string name, int v, bool animate = false) {
        panel.Background = Palette.Osd; panel.BorderBrush = Palette.CardBorder;
        Foreground = Palette.Text; track.Background = Palette.Track; fill.Background = Palette.Accent;
        label.Text = name; pct.Text = v + "%";
        if (animate) {
            // No From: a key held down starts each glide where the last one is, so it never jumps back.
            BeginAnimation(ShownProperty, new DoubleAnimation(v, Glide.Duration) { EasingFunction = Glide.Ease });
        } else {
            BeginAnimation(ShownProperty, null);
            Shown = v;
            SetBar(v);   // also when Shown already had this value (the callback runs only on a change)
        }
    }

    void SetBar(double v) {
        bar.ColumnDefinitions[0].Width = new GridLength(Math.Max(v, 0.0001), GridUnitType.Star);
        bar.ColumnDefinitions[1].Width = new GridLength(Math.Max(100 - v, 0.0001), GridUnitType.Star);
        fill.Visibility = v > 0.5 ? Visibility.Visible : Visibility.Hidden;
    }
}

static class TokenDialog {
    public static string? Ask(string target) {
        var box = new PasswordBox { Margin = new Thickness(0, 12, 0, 16), MinWidth = 400 };
        var save = new Button { Content = "Save", IsDefault = true, MinWidth = 90, Margin = new Thickness(0, 0, 8, 0) };
        var cancel = new Button { Content = "Cancel", IsCancel = true, MinWidth = 90 };
        var w = new Window {
            Title = "Daylit — Home Assistant token", SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, Topmost = true, FontFamily = Palette.Ui, FontSize = 14,
            Content = new StackPanel {
                Margin = new Thickness(24), MaxWidth = 460,
                Children = {
                    new TextBlock { Text = "Paste a Home Assistant long-lived access token (your profile → Security).", TextWrapping = TextWrapping.Wrap },
                    new TextBlock { Text = $"It is stored in Windows Credential Manager as \"{target}\", never in config.json.", TextWrapping = TextWrapping.Wrap, FontSize = 12, Opacity = 0.75, Margin = new Thickness(0, 6, 0, 0) },
                    box,
                    new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Children = { save, cancel } },
                },
            },
        };
        save.Click += (_, _) => w.DialogResult = true;
        w.Loaded += (_, _) => box.Focus();
        return w.ShowDialog() == true && box.Password.Trim().Length > 0 ? box.Password.Trim() : null;
    }
}

/// Ctrl+Alt+PageUp/PageDown (+Shift for fine steps), registered on a message-only window, and the keyboard's
/// brightness keys through Raw Input (+Shift for fine steps too). The keyboard's keys send no auto-repeat, so a held one
/// is repeated here on a timer (KeyRepeat) until its release report.
/// The WPF dispatcher pumps its messages like any other window's.
sealed class HotkeyWindow : WF.NativeWindow, IDisposable {
    [DllImport("user32")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32")] static extern bool UnregisterHotKey(IntPtr h, int id);
    readonly Action<bool, bool> on;
    readonly Action onTheme, onInput, onPicture, onSleep;
    readonly Action<bool> onVolume;

    public HotkeyWindow(Action<bool, bool> on, Action onTheme, Action onInput, Action<bool> onVolume, Action onPicture, Action onSleep) {
        this.on = on;
        this.onTheme = onTheme;
        this.onInput = onInput;
        this.onVolume = onVolume;
        this.onPicture = onPicture;
        this.onSleep = onSleep;
        repeat.Tick += (_, _) => Repeat();
        CreateHandle(new WF.CreateParams { Parent = new IntPtr(-3) });   // HWND_MESSAGE
        // The keyboard's own brightness keys (HID consumer control, page 0x0C usage 0x01), even while another app
        // has the focus. Windows' own handler leaves external monitors alone, so the two don't fight.
        var dev = new[] { new RawInputDevice { UsagePage = 0x0C, Usage = 0x01, Flags = 0x100 | 0x2000 /* RIDEV_INPUTSINK | RIDEV_DEVNOTIFY: also told when a keyboard goes away */, Target = Handle } };
        if (!RegisterRawInputDevices(dev, 1, (uint)Marshal.SizeOf<RawInputDevice>())) Log.Write("keys: the keyboard's brightness keys are not available");
    }

    [StructLayout(LayoutKind.Sequential)] struct RawInputDevice { public ushort UsagePage, Usage; public uint Flags; public IntPtr Target; }
    [DllImport("user32", SetLastError = true)] static extern bool RegisterRawInputDevices(RawInputDevice[] d, uint n, uint size);
    [DllImport("user32")] static extern uint GetRawInputData(IntPtr input, uint command, IntPtr data, ref uint size, uint headerSize);
    [DllImport("user32")] static extern uint GetRawInputDeviceInfo(IntPtr device, uint command, IntPtr data, ref uint size);
    [DllImport("hid")] static extern int HidP_GetUsages(int type, ushort page, ushort collection, [Out] ushort[] usages, ref uint length,
                                                          IntPtr preparsed, IntPtr report, uint reportLength);
    [DllImport("user32")] static extern short GetAsyncKeyState(int vk);
    readonly Dictionary<IntPtr, IntPtr> preparsed = [];
    readonly Dictionary<IntPtr, ushort[]> lastUsages = [];
    readonly WF.Timer repeat = new();
    readonly System.Diagnostics.Stopwatch heldFor = new();
    IntPtr heldDevice; bool heldUp;

    /// Starts repeating a held key after the system keyboard delay.
    void StartRepeat(IntPtr device, bool up) {
        heldDevice = device; heldUp = up; heldFor.Restart();
        repeat.Interval = KeyRepeat.DelayMs(System.Windows.SystemParameters.KeyboardDelay);
        repeat.Start();
    }
    void StopRepeat() { repeat.Stop(); heldFor.Reset(); heldDevice = IntPtr.Zero; }
    void Repeat() {
        if (KeyRepeat.Expired((int)heldFor.ElapsedMilliseconds)) { StopRepeat(); return; }
        repeat.Interval = KeyRepeat.IntervalMs(System.Windows.SystemParameters.KeyboardSpeed);
        on(heldUp, GetAsyncKeyState(0x10 /* VK_SHIFT */) < 0);
    }

    /// One WM_INPUT: the brightness usages in the report, acted on when one is newly pressed.
    void RawInput(IntPtr input) {
        uint header = (uint)(8 + 2 * IntPtr.Size), size = 0;
        if (GetRawInputData(input, 0x10000003 /* RID_INPUT */, IntPtr.Zero, ref size, header) != 0 || size == 0) return;
        var buf = Marshal.AllocHGlobal((int)size);
        try {
            if (GetRawInputData(input, 0x10000003, buf, ref size, header) != size) return;
            if (Marshal.ReadInt32(buf, 0) != 2 /* RIM_TYPEHID */) return;
            if (size < header + 8) return;
            var device = Marshal.ReadIntPtr(buf, 8);
            int each = Marshal.ReadInt32(buf, (int)header), count = Marshal.ReadInt32(buf, (int)header + 4);
            if (each <= 0 || count <= 0 || (long)each * count > size - header - 8) return;   // sizes that don't fit the buffer
            for (int i = 0; i < count; i++) {
                var report = buf + (int)header + 8 + i * each;
                var now = Usages(device, report, each);
                var before = lastUsages.GetValueOrDefault(device, []);
                lastUsages[device] = now;
                if (BrightnessKeys.Pressed(before, now) is bool up) {
                    on(up, GetAsyncKeyState(0x10 /* VK_SHIFT */) < 0);
                    StartRepeat(device, up);
                } else if (device == heldDevice && BrightnessKeys.Held(now) != heldUp) StopRepeat();   // released, or the other key took over
            }
        } finally { Marshal.FreeHGlobal(buf); }
    }

    ushort[] Usages(IntPtr device, IntPtr report, int length) {
        if (!preparsed.TryGetValue(device, out var pp)) {
            if (preparsed.Count >= 16) {   // a dock or switch that reconnects the keyboard gives it a new handle each time
                foreach (var old in preparsed.Values) if (old != IntPtr.Zero) Marshal.FreeHGlobal(old);
                preparsed.Clear(); lastUsages.Clear();
            }
            uint n = 0;
            GetRawInputDeviceInfo(device, 0x20000005 /* RIDI_PREPARSEDDATA */, IntPtr.Zero, ref n);
            pp = IntPtr.Zero;
            if (n > 0) {
                pp = Marshal.AllocHGlobal((int)n);
                if (GetRawInputDeviceInfo(device, 0x20000005, pp, ref n) == unchecked((uint)-1)) { Marshal.FreeHGlobal(pp); pp = IntPtr.Zero; }
            }
            preparsed[device] = pp;
        }
        if (pp == IntPtr.Zero) return [];
        var list = new ushort[32]; uint len = (uint)list.Length;
        // A report Windows can't parse (another report id, too many keys at once) says nothing about brightness.
        return HidP_GetUsages(0 /* HidP_Input */, 0x0C, 0, list, ref len, pp, report, (uint)length) == 0x00110000 /* HIDP_STATUS_SUCCESS */
            ? list[..(int)Math.Min(len, (uint)list.Length)] : [];
    }
    /// Registers up/down and their Shift variants (fine steps). False if any is taken.
    public bool Register(Shortcut up, Shortcut down) {
        Unregister();
        uint S = (uint)Shortcut.Shift;
        return RegisterHotKey(Handle, 1, (uint)up.Mods, (uint)up.Vk) & RegisterHotKey(Handle, 2, (uint)down.Mods, (uint)down.Vk)
             & RegisterHotKey(Handle, 3, (uint)up.Mods | S, (uint)up.Vk) & RegisterHotKey(Handle, 4, (uint)down.Mods | S, (uint)down.Vk);
    }
    /// Light/dark mode: id 5, no Shift variant. False if taken.
    public bool RegisterTheme(Shortcut t) {
        UnregisterHotKey(Handle, 5);
        return RegisterHotKey(Handle, 5, (uint)t.Mods, (uint)t.Vk);
    }
    /// The fixed hotkeys: 6 switch input, 7 and 8 volume up and down (they repeat while held), 9 picture off or on.
    /// False if taken.
    public bool RegisterFixed(int id, Shortcut s, bool repeat = false) {
        UnregisterHotKey(Handle, id);
        return RegisterHotKey(Handle, id, (uint)s.Mods | (repeat ? 0u : 0x4000u /* MOD_NOREPEAT */), (uint)s.Vk);
    }
    public void UnregisterFixed(int id) => UnregisterHotKey(Handle, id);
    public void Unregister() { for (int i = 1; i <= 10; i++) UnregisterHotKey(Handle, i); }
    protected override void WndProc(ref WF.Message m) {
        if (m.Msg == 0x0312 /* WM_HOTKEY */) {
            int id = (int)m.WParam;
            if (id == 5) onTheme(); else if (id == 6) onInput(); else if (id is 7 or 8) onVolume(id == 7); else if (id == 9) onPicture(); else if (id == 10) onSleep();
            else on(id is 1 or 3, id >= 3);
        }
        else if (m.Msg == 0x00FF /* WM_INPUT */) RawInput(m.LParam);
        else if (m.Msg == 0x00FE /* WM_INPUT_DEVICE_CHANGE */ && (int)m.WParam == 2 /* GIDC_REMOVAL */ && m.LParam == heldDevice) StopRepeat();
        base.WndProc(ref m);
    }
    public void Dispose() {
        StopRepeat(); repeat.Dispose(); Unregister(); DestroyHandle();
        foreach (var pp in preparsed.Values) if (pp != IntPtr.Zero) Marshal.FreeHGlobal(pp);
        preparsed.Clear();
    }
}

/// A key plus modifiers, in RegisterHotKey terms (MOD_ALT 1, MOD_CONTROL 2, MOD_SHIFT 4, MOD_WIN 8).
readonly record struct Shortcut(int Mods, int Vk) {
    public const int Alt = 1, Ctrl = 2, Shift = 4, Win = 8;
    public static readonly Shortcut DefaultUp = new(Ctrl | Alt, 0x21), DefaultDown = new(Ctrl | Alt, 0x22);   // PgUp, PgDn
    public static readonly Shortcut DefaultTheme = new(Ctrl | Alt, 0x44);   // D
    /// Sends the monitor to its `switchTo` input. Fixed (not in the shortcuts dialog).
    public static readonly Shortcut InputKey = new(Ctrl | Alt, 0x49);   // I
    /// The volume of the monitor with the active window, one step up or down. Fixed.
    public static readonly Shortcut VolumeUpKey = new(Ctrl | Alt, 0x27), VolumeDownKey = new(Ctrl | Alt, 0x25);   // →, ←
    /// Turns the picture of the monitor with the active window off (USB kept on), or every one Daylit turned off back on. Fixed.
    public static readonly Shortcut PictureKey = new(Ctrl | Alt, 0x4F);   // O
    /// Puts every screen to sleep (the PC stays awake; a mouse move or key wakes them). Fixed, always registered.
    public static readonly Shortcut SleepKey = new(Ctrl | Alt, 0x53);   // S

    /// The fixed shortcut for a row of the list (ShortcutList). The USB switch is macOS only, so it has none here.
    public static Shortcut Of(FixedShortcut s) => s switch {
        FixedShortcut.Sleep => SleepKey, FixedShortcut.TurnOff => PictureKey, FixedShortcut.SwitchInput => InputKey,
        FixedShortcut.VolumeUp => VolumeUpKey, FixedShortcut.VolumeDown => VolumeDownKey, _ => throw new ArgumentOutOfRangeException(nameof(s)),
    };

    public string ModsText {
        get {
            var p = new List<string>();
            if ((Mods & Win) != 0) p.Add("Win");
            if ((Mods & Ctrl) != 0) p.Add("Ctrl");
            if ((Mods & Alt) != 0) p.Add("Alt");
            if ((Mods & Shift) != 0) p.Add("Shift");
            return string.Join("+", p);
        }
    }
    public string KeyText => Vk switch {
        0x21 => "PgUp", 0x22 => "PgDn", 0x25 => "←", 0x26 => "↑", 0x27 => "→", 0x28 => "↓",
        0xBB => "+", 0xBD => "-", 0x6B => "Num +", 0x6D => "Num -",
        >= 0x30 and <= 0x39 => ((char)Vk).ToString(), >= 0x41 and <= 0x5A => ((char)Vk).ToString(),
        _ => WI.KeyInterop.KeyFromVirtualKey(Vk).ToString(),
    };
    public override string ToString() => ModsText == "" ? KeyText : $"{ModsText}+{KeyText}";
    /// "Ctrl+Alt+PgUp / PgDn" when both share modifiers, else both in full.
    public static string Pair(Shortcut up, Shortcut down) => up.Mods == down.Mods ? $"{up} / {down.KeyText}" : $"{up} / {down}";
}

/// Pick the hotkeys: click a box, press the combination. Brighter and Dimmer change the screen with the active
/// window (Shift adds fine steps); the third row switches light and dark mode.
static class ShortcutDialog {
    /// tryApply registers the shortcuts and returns null, or what another app owns ("brightness", "light/dark").
    public static void Edit(Shortcut up, Shortcut down, Shortcut theme, List<ShortcutRow> fixedRows, Func<Shortcut, Shortcut, Shortcut, string?> tryApply) {
        Shortcut newUp = up, newDown = down, newTheme = theme;
        var error = new TextBlock { Foreground = Palette.Error, TextWrapping = TextWrapping.Wrap, FontSize = 12, Margin = new Thickness(0, 4, 0, 0), Visibility = Visibility.Collapsed };
        void Fail(string? msg) { error.Text = msg ?? ""; error.Visibility = msg == null ? Visibility.Collapsed : Visibility.Visible; }

        TextBox Capture(Func<Shortcut> get, Action<Shortcut> set, string shiftMsg = "Leave Shift out: it is added automatically for steps of 1.") {
            var box = new TextBox { Text = get().ToString(), IsReadOnly = true, IsReadOnlyCaretVisible = false, MinWidth = 220, Cursor = WI.Cursors.Hand };
            box.PreviewKeyDown += (_, e) => {
                var k = e.Key == WI.Key.System ? e.SystemKey : e.Key;
                var km = WI.Keyboard.Modifiers;
                if (km == WI.ModifierKeys.None && k is WI.Key.Tab or WI.Key.Escape or WI.Key.Enter) return;   // keep dialog navigation
                e.Handled = true;
                if (k is WI.Key.LeftCtrl or WI.Key.RightCtrl or WI.Key.LeftAlt or WI.Key.RightAlt or WI.Key.LeftShift or WI.Key.RightShift or WI.Key.LWin or WI.Key.RWin) return;
                int mods = (km.HasFlag(WI.ModifierKeys.Control) ? Shortcut.Ctrl : 0) | (km.HasFlag(WI.ModifierKeys.Alt) ? Shortcut.Alt : 0) | (km.HasFlag(WI.ModifierKeys.Windows) ? Shortcut.Win : 0);
                if (km.HasFlag(WI.ModifierKeys.Shift)) { Fail(shiftMsg); return; }
                if (mods == 0) { Fail("Use Ctrl, Alt or Win with the key, so it does not clash with typing."); return; }
                var sc = new Shortcut(mods, WI.KeyInterop.VirtualKeyFromKey(k));
                set(sc); box.Text = sc.ToString(); Fail(null);
            };
            box.GotKeyboardFocus += (_, _) => box.SelectAll();
            return box;
        }
        var upBox = Capture(() => newUp, v => newUp = v);
        var downBox = Capture(() => newDown, v => newDown = v);
        var themeBox = Capture(() => newTheme, v => newTheme = v, "Leave Shift out: Brighter and Dimmer use it for steps of 1.");

        Grid Row(string label, TextBox box) {
            var g = new Grid { Margin = new Thickness(0, 6, 0, 0) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
            g.ColumnDefinitions.Add(new ColumnDefinition());
            var t = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(box, 1);
            g.Children.Add(t); g.Children.Add(box);
            return g;
        }
        // One row per fixed shortcut: what it does on the left, its keys on the right; a row that has nothing to act on yet is greyed.
        Grid FixedList(List<ShortcutRow> rows) {
            var g = new Grid { Margin = new Thickness(0, 6, 0, 0) };
            g.ColumnDefinitions.Add(new ColumnDefinition());
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            for (int n = 0; n < rows.Count; n++) {
                var r = rows[n];
                g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                var what = new StackPanel { Margin = new Thickness(0, 4, 12, 4), Opacity = r.Available ? 1 : 0.5 };
                what.Children.Add(new TextBlock { Text = r.Title, TextWrapping = TextWrapping.Wrap });
                what.Children.Add(new TextBlock { Text = r.Note ?? r.Detail, TextWrapping = TextWrapping.Wrap, FontSize = 12, Opacity = 0.75 });
                var keys = new TextBlock { Text = Shortcut.Of(r.Shortcut).ToString(), FontFamily = new FontFamily("Consolas"), VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 4, 0, 0), Opacity = r.Available ? 1 : 0.5 };
                Grid.SetRow(what, n); Grid.SetRow(keys, n); Grid.SetColumn(keys, 1);
                g.Children.Add(what); g.Children.Add(keys);
            }
            return g;
        }
        var reset = new Button { Content = "Reset to defaults", MinWidth = 90 };
        var save = new Button { Content = "Save", IsDefault = true, MinWidth = 90, Margin = new Thickness(0, 0, 8, 0) };
        var cancel = new Button { Content = "Cancel", IsCancel = true, MinWidth = 90 };
        var buttons = new Grid { Margin = new Thickness(0, 18, 0, 0) };
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        buttons.ColumnDefinitions.Add(new ColumnDefinition());
        var right = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Children = { save, cancel } };
        Grid.SetColumn(right, 1);
        buttons.Children.Add(reset); buttons.Children.Add(right);

        var w = new Window {
            Title = "Daylit — keyboard shortcuts", SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, Topmost = true, FontFamily = Palette.Ui, FontSize = 14,
            Content = new StackPanel {
                Margin = new Thickness(24), MaxWidth = 460,
                Children = {
                    new TextBlock { Text = "Click a box and press the new combination.", TextWrapping = TextWrapping.Wrap },
                    new TextBlock { Text = "Brighter and Dimmer change the screen with the active window; hold Shift as well for fine steps of 1 instead of 6. The third one switches light and dark mode.", TextWrapping = TextWrapping.Wrap, FontSize = 12, Opacity = 0.75, Margin = new Thickness(0, 4, 0, 8) },
                    Row("Brighter", upBox), Row("Dimmer", downBox), Row("Light / dark mode", themeBox),
                    new Separator { Margin = new Thickness(0, 14, 0, 0) },
                    new TextBlock { Text = "Fixed shortcuts", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 0) },
                    new TextBlock { Text = "These cannot be changed.", FontSize = 12, Opacity = 0.75 },
                    FixedList(fixedRows),
                    error, buttons,
                },
            },
        };
        reset.Click += (_, _) => { newUp = Shortcut.DefaultUp; newDown = Shortcut.DefaultDown; newTheme = Shortcut.DefaultTheme; upBox.Text = newUp.ToString(); downBox.Text = newDown.ToString(); themeBox.Text = newTheme.ToString(); Fail(null); };
        save.Click += (_, _) => {
            var clash = ShortcutRule.Clash([(newUp.Mods, newUp.Vk), (newDown.Mods, newDown.Vk), (newTheme.Mods, newTheme.Vk), (Shortcut.InputKey.Mods, Shortcut.InputKey.Vk),
                                            (Shortcut.VolumeUpKey.Mods, Shortcut.VolumeUpKey.Vk), (Shortcut.VolumeDownKey.Mods, Shortcut.VolumeDownKey.Vk), (Shortcut.PictureKey.Mods, Shortcut.PictureKey.Vk), (Shortcut.SleepKey.Mods, Shortcut.SleepKey.Vk)]);
            if (clash is { } c) {
                string[] names = ["Brighter", "Dimmer", "Light / dark mode", $"Switch input ({Shortcut.InputKey}, fixed)",
                                  $"Volume up ({Shortcut.VolumeUpKey}, fixed)", $"Volume down ({Shortcut.VolumeDownKey}, fixed)", $"Picture off / on ({Shortcut.PictureKey}, fixed)", $"Sleep screens ({Shortcut.SleepKey}, fixed)"];
                Fail($"{names[c.Item1]} and {names[c.Item2]} need different combinations.");
                return;
            }
            var taken = tryApply(newUp, newDown, newTheme);
            if (taken != null) { Fail($"The {taken} shortcut is taken by another app or by Windows. Try another."); return; }
            w.DialogResult = true;
        };
        w.ShowDialog();
    }
}
