// Settings → Audio (the config key is `audio`): the two ordered lists Daylit picks the default microphone and speakers from. The twin of
// mac/Sources/Daylit/AudioPane.swift. Each row shows the device the entry names now and whether Daylit would use it, from the same check
// as `Daylit --mic`. The lists are a draft that lives in the Settings window: an edit waits for the window's Save, counts as an unsaved
// change when the window closes, and is written in the file's own text by ConfigPatch.SetAudio. The page only reads devices; after a
// save the engine re-picks from the new config. The list logic is in AudioSetup.cs.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace Daylit;

sealed class AudioPane(Action edited, AudioPageState? fixedState) {
    const string Intro = "Daylit can keep the default microphone and speakers on your first choice that is connected. Put the devices you prefer first. Without a list for a direction, Daylit never changes that default device.";
    const string Bluetooth = "Keep Bluetooth headphones under Speakers & headphones, not Microphones. Using their microphone switches them to the low-quality call mode, which makes playback worse too.";
    const string UsbLabel = "Only while this USB device is connected";

    /// The controls of one row that change without the list changing, and where focus can go.
    sealed class RowControls {
        public required TextBlock Now, Status;
        public required Button Up, Down, Remove;
        public required ComboBox Usb;
        public List<AudioUsbChoice> Choices = [];
    }

    public readonly StackPanel Root = new();
    readonly Dictionary<AudioDirection, (List<RowControls> Rows, Button Add)> lists = [];
    readonly TextBlock unsaved = SettingsWindow.Hint("The audio lists here are not saved yet. Save keeps every other setting in config.json.");
    AudioDraft draft = new();
    AudioPageState state = fixedState ?? AudioPageState.Empty;
    AudioPageReader? reader;
    bool filling;   // the pickers are being filled: not an edit

    public void Show(AudioDraft next) { draft = next; Build(); }

    /// Reads Windows only while the page is shown; everything it holds is let go when it is not.
    public void Open(bool open) {
        if (fixedState != null) return;
        if (!open) { reader?.Dispose(); reader = null; return; }
        if (reader != null) return;
        try {
            reader = new AudioPageReader(Root.Dispatcher, () => Read());
            Read();
        } catch (Exception e) { Log.Write("audio: " + e.Message); }
    }

    /// Reads the devices and shows them; false when they could not be read.
    bool Read() {
        if (reader == null) return fixedState != null;
        bool read = true;
        try { state = reader.Read(); } catch (Exception e) { Log.Write("audio: " + e.Message); read = false; }
        Update();
        return read;
    }

    static TextBlock Warning(string text) => new() { Text = "\u26A0 " + text, TextWrapping = TextWrapping.Wrap, Foreground = Palette.Error };

    /// The page from the draft: built again when a list's entries change, never for a change of devices.
    void Build() {
        Root.Children.Clear();
        lists.Clear();
        Root.Children.Add(SettingsWindow.Card(null, new TextBlock { Text = Intro, TextWrapping = TextWrapping.Wrap }, SettingsWindow.Hint(Bluetooth)));
        if (draft.FileProblem is { } changed)
            Root.Children.Add(SettingsWindow.Card(null, Warning($"config.json changed its audio block and it cannot be edited here: {changed} Your edits below are kept, but Save is refused until the file is fixed (Open config file) and reloaded.")));
        if (draft.Problem is { } broken) { Root.Children.Add(SettingsWindow.Card(null, Warning(broken))); return; }
        if (draft.Problems() is { Count: > 0 } problems)
            Root.Children.Add(SettingsWindow.Card(null, [Warning("Daylit ignores the whole audio block until this is fixed in config.json:"),
                .. problems.Select(p => SettingsWindow.Hint(p))]));
        BuildList(AudioDirection.Input, "Microphones", "No list: Daylit never changes the default microphone.");
        BuildList(AudioDirection.Output, "Speakers & headphones", "No list: Daylit never changes the default speakers.");
        if (draft.HasCommunications) Root.Children.Add(SettingsWindow.Hint("The communication device has its own lists (audio.communications), set in the config file."));
        Root.Children.Add(unsaved);
        Update();
    }

    void BuildList(AudioDirection d, string title, string empty) {
        var entries = draft.Entries(d);
        var controls = new List<RowControls>();
        var add = new Button { Content = "Add a device\u2026", HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 6, 0, 0) };
        AutomationProperties.SetName(add, "Add a device to " + title);
        add.Click += (_, _) => AddMenu(d, add);
        var children = new List<UIElement>();
        if (entries.Length == 0) children.Add(new TextBlock { Text = empty, TextWrapping = TextWrapping.Wrap, Opacity = 0.75 });
        for (int i = 0; i < entries.Length; i++) children.Add(BuildRow(d, i, entries.Length, AudioSetup.Title(entries[i], i), controls));
        children.Add(add);
        lists[d] = (controls, add);
        Root.Children.Add(SettingsWindow.Card(title, [.. children]));
    }

    static Button Glyph(string glyph, string name, string tip) {
        var b = new Button { Content = new TextBlock { Text = glyph, FontFamily = Palette.Icons }, ToolTip = tip, Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Top };
        AutomationProperties.SetName(b, name);
        return b;
    }

    FrameworkElement BuildRow(AudioDirection d, int i, int count, string title, List<RowControls> controls) {
        var row = draft.Rows(d)[i];
        var now = SettingsWindow.Hint("");
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, FontSize = 12 };
        var names = new StackPanel { Margin = new Thickness(0, 0, 8, 0), Children = { new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap, FontWeight = FontWeights.SemiBold }, now, status } };
        var up = Glyph("\uE70E", $"Move {title} up", "Move up");
        var down = Glyph("\uE70D", $"Move {title} down", "Move down");
        var remove = Glyph("\uE738", $"Remove {title}", "Remove from the list");
        up.IsEnabled = i > 0;
        down.IsEnabled = i < count - 1;
        up.Click += (_, _) => Move(d, i, -1);
        down.Click += (_, _) => Move(d, i, 1);
        remove.Click += (_, _) => Remove(d, i);
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition());
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Children = { up, down, remove } };
        Grid.SetColumn(buttons, 1);
        head.Children.Add(names); head.Children.Add(buttons);

        var usb = new ComboBox { MinWidth = 260, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 4, 0, 0) };
        AutomationProperties.SetName(usb, $"{UsbLabel}, for {title}");
        usb.SelectionChanged += (_, _) => {
            if (filling || usb.SelectedItem is not ComboBoxItem { Tag: string id }) return;
            draft.SetUsb(d, i, id == "" ? null : id);
            edited();
            Root.Dispatcher.BeginInvoke(Update);   // not inside the picker's own event: Update may refill it
        };
        usb.DropDownClosed += (_, _) => Update();   // devices that changed while it was open
        controls.Add(new RowControls { Now = now, Status = status, Up = up, Down = down, Remove = remove, Usb = usb });

        var panel = new StackPanel { Margin = new Thickness(0, 0, 0, 14), Children = { head, SettingsWindow.Hint(UsbLabel), usb } };
        if (AudioSetup.Extras(row) is { Count: > 0 } extras)
            panel.Children.Add(SettingsWindow.Hint($"More conditions set in the config file: {string.Join(", ", extras)}. Saving keeps them."));
        return panel;
    }

    static Brush StatusBrush(AudioRowState s) => s switch {
        AudioRowState.InUse => new SolidColorBrush(Palette.Dark ? Color.FromRgb(0x6C, 0xCB, 0x5F) : Color.FromRgb(0x0F, 0x7B, 0x0F)),
        AudioRowState.Pick => Palette.Accent,
        AudioRowState.Skipped => new SolidColorBrush(Palette.Dark ? Color.FromRgb(0xFC, 0xB0, 0x4E) : Color.FromRgb(0x9D, 0x5D, 0x00)),
        _ => Palette.Secondary,
    };

    /// What depends on the devices, set in place so keyboard focus stays where it is.
    void Update() {
        unsaved.Visibility = draft.AnyChanged ? Visibility.Visible : Visibility.Collapsed;
        foreach (var (d, list) in lists) {
            var views = AudioSetup.Rows(draft, d, state);
            for (int i = 0; i < views.Count && i < list.Rows.Count; i++) {
                var (v, c) = (views[i], list.Rows[i]);
                c.Now.Text = v.Now;
                c.Status.Text = v.Status?.Text ?? "";
                c.Status.Visibility = v.Status == null ? Visibility.Collapsed : Visibility.Visible;
                if (v.Status is { } s) c.Status.Foreground = StatusBrush(s.State);
                // Tab only visits the controls, so each one also says where its row is and how it stands.
                var help = $"Entry {i + 1} of {views.Count}. {v.Now}{(v.Status == null ? "" : ". " + v.Status.Text)}";
                foreach (var control in new Control[] { c.Up, c.Down, c.Remove, c.Usb }) AutomationProperties.SetHelpText(control, help);
                c.Usb.IsEnabled = v.UsbEditable;
                Fill(c, v.UsbId);
            }
        }
    }

    void Fill(RowControls c, string? current) {
        if (c.Usb.IsDropDownOpen) return;
        List<AudioUsbChoice> choices = [new("", "Any time"), .. AudioSetup.UsbChoices(state.Usb, current)];
        filling = true;
        try {
            if (!choices.SequenceEqual(c.Choices)) {
                c.Choices = choices;
                c.Usb.Items.Clear();
                foreach (var choice in choices) c.Usb.Items.Add(new ComboBoxItem { Content = choice.Title, Tag = choice.Id });
            }
            c.Usb.SelectedIndex = Math.Max(0, c.Choices.FindIndex(x => x.Id == (current ?? "")));
        } finally { filling = false; }
    }

    /// A list changed: the page is built again and focus is put on a control once it is on screen.
    void Edited(Func<Control?> focus) {
        Build();
        edited();
        Root.Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () => { focus()?.Focus(); });
    }

    void Move(AudioDirection d, int i, int by) {
        draft.Move(d, i, by);
        // Focus follows the moved entry; at an end its button is off, so the other direction's takes it.
        Edited(() => {
            var rows = lists[d].Rows;
            if (i + by < 0 || i + by >= rows.Count) return null;
            var (same, other) = by < 0 ? (rows[i + by].Up, rows[i + by].Down) : (rows[i + by].Down, rows[i + by].Up);
            return same.IsEnabled ? same : other;
        });
    }

    void Remove(AudioDirection d, int i) {
        draft.Remove(d, i);
        // The entry that took its place, else the one before it, else the list's Add button.
        Edited(() => lists[d] is var (rows, add) && rows.Count > 0 ? rows[Math.Min(i, rows.Count - 1)].Remove : add);
    }

    void AddMenu(AudioDirection d, Button button) {
        Read();
        var present = state.World.Devices(d);
        var current = d == AudioDirection.Input ? state.DefaultInput : state.DefaultOutput;
        var menu = new ContextMenu { PlacementTarget = button, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (var device in AudioSetup.Addable(present, draft.Entries(d))) {
            var name = AudioSetup.AddTitle(device, present, current);
            var item = new MenuItem { Header = new TextBlock { Text = name } };   // a text block: an underscore in a name stays
            AutomationProperties.SetName(item, name);
            item.Click += (_, _) => {
                if (!Read() || !draft.AddChosen(d, device.Uid, state.World.Devices(d))) return;   // gone meanwhile: the page shows what is there now
                Edited(() => lists[d].Add);
            };
            menu.Items.Add(item);
        }
        if (menu.Items.Count == 0) menu.Items.Add(new MenuItem { Header = "No other device is connected", IsEnabled = false });
        menu.IsOpen = true;
    }
}
