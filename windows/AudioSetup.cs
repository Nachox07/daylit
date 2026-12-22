// Settings → Audio (the config key is `audio`): the two ordered lists as the window edits them, with no COM or WPF. The twin of
// mac/Sources/DaylitCore/AudioSetup.swift, with the same rules and names; tests/parity/audio-setup.json holds the shared cases.
// The draft keeps every entry as the text the file has, so what the page does not show (`uid`, `usbAll`, `usbAbsent`, `input`, `output`,
// `lid`, `host`, unknown keys, `name`) is never rebuilt: it stays as written. Only what the page edits changes an entry's text:
// its place in the list, whether it exists, and `when.usb`. Saving writes only the lists that changed, in the file's own text
// (ConfigPatch.SetAudio); a list left empty is removed, which switches the feature off for that direction. Which device an entry names
// and whether it can be used now is not decided here: AudioPriority.Report is, the same code as `Daylit --mic`.
using System.IO;
using System.Text;
using System.Text.Json;

namespace Daylit;

/// One entry of a list: its text as the file has it (or as written for a new one) and what that decodes to.
sealed record AudioRow(string Raw, AudioEntry Entry) {
    /// The entry or its `when` has a key twice: an edit would change only the first, so the page leaves such an entry alone (read-only,
    /// kept as written) and reports it.
    public bool HasRepeatedKeys => JsonTextEdit.HasRepeatedKeys(Raw, []) || JsonTextEdit.HasRepeatedKeys(Raw, ["when"]);
}

/// What the window shows next to an entry. `Pick`: Daylit's choice from this list, not the default yet (or the default was set by hand to
/// another device).
enum AudioRowState { InUse, Pick, Ready, Skipped }

sealed record AudioRowStatus(AudioRowState State, string Why = "") {
    public string Text => State switch {
        AudioRowState.InUse => "In use", AudioRowState.Pick => "Daylit's pick", AudioRowState.Ready => "Ready", _ => "Skipped: " + Why };
}

/// A USB device attached now, for the prerequisite picker. `Id` is vendor:product, lowercase.
sealed record AudioUsbDevice(string Id, string Name);
sealed record AudioUsbChoice(string Id, string Title);

/// What the page reads from the system. The defaults are what AudioScheduler.Current gives for the console and multimedia roles.
sealed record AudioPageState(AudioWorld World, IReadOnlyList<AudioUsbDevice> Usb, string? DefaultInput, string? DefaultOutput) {
    public static readonly AudioPageState Empty = new(new AudioWorld(), [], null, null);
}

/// One row as the page draws it. `Status` is null while the block has a problem: nothing is applied then.
sealed record AudioRowView(string Title, string Now, AudioRowStatus? Status, IReadOnlyList<string> Extras, bool UsbEditable, string? UsbId);

/// The lists being edited in Settings: part of the window's draft, so they survive showing another page and count as an unsaved edit until
/// they are saved or discarded.
sealed class AudioDraft {
    List<AudioRow> inputs = [], outputs = [];
    List<string> loadedInputs = [], loadedOutputs = [];
    List<string>? blockUnknown;            // keys of the file's audio block that nothing knows: they make Daylit ignore the whole block
    AudioLists? communications;            // not edited here, but a mistake in it also makes Daylit ignore the whole block
    string? communicationsProblem;

    /// Why the file's `audio` block cannot be edited here (a wrong type): the page shows it and changes nothing.
    public string? Problem { get; private set; }
    /// The file's audio block, as it is now, cannot be edited here (set by `UseFile`): the drafts are kept, and saving them is refused.
    public string? FileProblem { get; private set; }
    /// Any edit was made since the file was read, even one undone since: the window refuses a commented file for the rest of the session.
    public bool Touched { get; private set; }
    /// The file has an `audio.communications` block, which this page does not edit.
    public bool HasCommunications { get; private set; }

    static readonly AudioDirection[] Directions = [AudioDirection.Input, AudioDirection.Output];
    internal static readonly JsonDocumentOptions Relaxed = new() { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true };

    /// Starts from the file's text.
    public AudioDraft(string? file = null) {
        if (string.IsNullOrEmpty(file)) return;
        // A file with comments cannot be saved by this page anyway, so its text is read without them.
        var text = ConfigPatch.HasComments(file) ? WithoutComments(file) : file;
        JsonDocument doc;
        try { doc = JsonDocument.Parse(text, Relaxed); } catch (JsonException) { return; }   // an unreadable file: the window's own banner says so
        using (doc) {
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return;
            // The config loader reads "Audio" as "audio", the last one winning.
            var blocks = doc.RootElement.EnumerateObject().Where(p => string.Equals(p.Name, "audio", StringComparison.OrdinalIgnoreCase)).ToList();
            if (blocks.Count == 0 || (blocks.Count == 1 && blocks[0].Value.ValueKind == JsonValueKind.Null)) return;
            if (blocks.Count > 1) { Fail("audio appears more than once in config.json"); return; }
            var (name, block) = (blocks[0].Name, blocks[0].Value);
            if (block.ValueKind != JsonValueKind.Object) { Fail("audio in config.json is not an object"); return; }
            if (Directions.Select(Key).FirstOrDefault(k => JsonTextEdit.Count(text, [name], k) > 1) is { } twice) { Fail($"audio.{twice} appears more than once in config.json"); return; }
            var parsed = AudioConfig.Parse(block);
            blockUnknown = parsed.UnknownKeys;
            communications = parsed.Communications;
            HasCommunications = block.TryGetProperty("communications", out var c) && c.ValueKind != JsonValueKind.Null;
            foreach (var d in Directions) {
                var key = Key(d);
                if (!block.TryGetProperty(key, out var list) || list.ValueKind == JsonValueKind.Null) continue;
                if (list.ValueKind != JsonValueKind.Array || JsonTextEdit.Elements(text, [name], key) is not { } texts) { Fail($"audio.{key} in config.json is not a list"); return; }
                var rows = new List<AudioRow>();
                for (int i = 0; i < texts.Count; i++) {
                    if (Decode(texts[i]) is not { } entry) { Fail($"audio.{key} entry {i + 1} in config.json cannot be read"); return; }
                    rows.Add(new AudioRow(texts[i], entry));
                }
                if (d == AudioDirection.Input) { inputs = rows; loadedInputs = texts; } else { outputs = rows; loadedOutputs = texts; }
            }
            // The lists read, so what Parse still refuses is in the communications block.
            communicationsProblem = parsed.DecodeProblem;
        }
    }

    void Fail(string why) {
        Problem = why + "; fix it with Open config file.";
        inputs = []; outputs = []; loadedInputs = []; loadedOutputs = [];
    }

    /// The text with each comment replaced by a space.
    static string WithoutComments(string s) {
        var o = new StringBuilder(s.Length);
        bool inString = false;
        for (int i = 0; i < s.Length; i++) {
            char c = s[i];
            if (inString) {
                o.Append(c);
                if (c == '\\' && i + 1 < s.Length) o.Append(s[++i]);
                else if (c == '"') inString = false;
                continue;
            }
            if (c == '/' && i + 1 < s.Length && s[i + 1] == '/') { while (i + 1 < s.Length && s[i + 1] != '\n') i++; o.Append(' '); continue; }
            if (c == '/' && i + 1 < s.Length && s[i + 1] == '*' && s.IndexOf("*/", i + 2, StringComparison.Ordinal) is int end and >= 0) { i = end + 1; o.Append(' '); continue; }
            if (c == '"') inString = true;
            o.Append(c);
        }
        return o.ToString();
    }

    /// An entry's text as an entry (trailing commas, which the file may have, are fine), read as the loader reads it.
    static AudioEntry? Decode(string raw) {
        try {
            using var doc = JsonDocument.Parse("{\"inputs\":[" + raw + "\n]}", Relaxed);
            var c = AudioConfig.Parse(doc.RootElement);
            return c.DecodeProblem == null ? c.Inputs![0] : null;
        } catch (JsonException) { return null; }
    }

    public static string Key(AudioDirection d) => d == AudioDirection.Input ? "inputs" : "outputs";
    public IReadOnlyList<AudioRow> Rows(AudioDirection d) => d == AudioDirection.Input ? inputs : outputs;
    public AudioEntry[] Entries(AudioDirection d) => Rows(d).Select(r => r.Entry).ToArray();
    public bool Changed(AudioDirection d) => !Rows(d).Select(r => r.Raw).SequenceEqual(d == AudioDirection.Input ? loadedInputs : loadedOutputs);
    /// A list differs from what the file says.
    public bool AnyChanged => Changed(AudioDirection.Input) || Changed(AudioDirection.Output);
    /// The keys (`inputs`, `outputs`) whose lists differ from the file's.
    public List<string> ChangedKeys => Directions.Where(Changed).Select(Key).ToList();

    /// What makes Daylit ignore the whole `audio` block as it would be saved now (an invalid condition, an unknown key): the same checks as
    /// `--check-config`. While there is one, the lists' status is not shown, as nothing is applied.
    public List<string> Problems() {
        var c = new AudioConfig {
            Inputs = inputs.Count == 0 ? null : Entries(AudioDirection.Input), Outputs = outputs.Count == 0 ? null : Entries(AudioDirection.Output),
            Communications = communications, UnknownKeys = blockUnknown, DecodeProblem = communicationsProblem };
        var result = AudioPriority.Validate(c);
        foreach (var d in Directions)
            for (int i = 0; i < Rows(d).Count; i++)
                if (Rows(d)[i].HasRepeatedKeys) result.Add($"config.json: audio.{Key(d)} entry {i + 1} has a key more than once");
        return result;
    }

    /// "Use the file's" for some lists: those lists become what `text` has now, the other list keeps its edits.
    public void UseFile(IReadOnlyCollection<string> keys, string? text) {
        var fresh = new AudioDraft(text);
        FileProblem = fresh.Problem;
        if (fresh.Problem != null) return;   // neither list is replaced: the edits stay, and cannot be saved until the file is fixed
        if (keys.Contains(Key(AudioDirection.Input))) { inputs = fresh.inputs; loadedInputs = fresh.loadedInputs; }
        if (keys.Contains(Key(AudioDirection.Output))) { outputs = fresh.outputs; loadedOutputs = fresh.loadedOutputs; }
        blockUnknown = fresh.blockUnknown; communications = fresh.communications; communicationsProblem = fresh.communicationsProblem;
        HasCommunications = fresh.HasCommunications;
    }

    void Edit(AudioDirection d, Action<List<AudioRow>> change) {
        if (Problem != null) return;
        Touched = true;
        change(d == AudioDirection.Input ? inputs : outputs);
    }

    void Append(AudioDirection d, string raw) {
        if (Decode(raw) is { } entry) Edit(d, rows => rows.Add(new AudioRow(raw, entry)));
    }

    /// Adds a device by its exact name, at the end of the list.
    public void Add(AudioDirection d, string deviceName) => Append(d, $"{{ \"match\": {JsonTextEdit.Quote("=" + deviceName)} }}");

    /// Adds a device that is present now: by its exact name, or, when another device of this direction has the same name (which `=Name`
    /// could not tell apart), by its endpoint ID, with the name as the entry's label.
    public void Add(AudioDirection d, AudioDevice device, IReadOnlyList<AudioDevice> present) {
        var name = MonitorMatch.Fold(device.Name);
        if (present.Count(x => MonitorMatch.Fold(x.Name) == name) > 1)
            Append(d, $"{{ \"name\": {JsonTextEdit.Quote(device.Name)}, \"uid\": {JsonTextEdit.Quote(device.Uid)} }}");
        else Add(d, device.Name);
    }

    /// The Add menu's click: `present` is read again then, as devices can come and go while the menu is open (a namesake arriving turns
    /// `=Name` ambiguous). Nothing is added, and false returned, when the chosen endpoint is gone.
    public bool AddChosen(AudioDirection d, string uid, IReadOnlyList<AudioDevice> present) {
        if (present.FirstOrDefault(x => x.Uid == uid) is not { } device) return false;
        Add(d, device, present);
        return true;
    }

    public void Remove(AudioDirection d, int i) => Edit(d, rows => { if (i >= 0 && i < rows.Count) rows.RemoveAt(i); });

    /// Moves an entry up (`by` -1) or down (+1); at an end nothing happens.
    public void Move(AudioDirection d, int i, int by) => Edit(d, rows => {
        int j = i + by;
        if (i >= 0 && i < rows.Count && j >= 0 && j < rows.Count) (rows[i], rows[j]) = (rows[j], rows[i]);
    });

    /// Sets, or with null removes, the one USB device an entry needs (`when.usb`), touching nothing else in the entry's text.
    public void SetUsb(AudioDirection d, int i, string? id) {
        if (i < 0 || i >= Rows(d).Count || Rows(d)[i].HasRepeatedKeys) return;
        var t = Rows(d)[i].Raw;
        if (id != null) {
            var list = $"[{JsonTextEdit.Quote(id)}]";
            if (!JsonTextEdit.Put(ref t, ["when"], "usb", list) && !JsonTextEdit.Put(ref t, [], "when", $"{{ \"usb\": {list} }}")) return;   // also replaces a `when` that was null
        } else {
            JsonTextEdit.Put(ref t, ["when"], "usb", null);
            if (JsonTextEdit.IsEmpty(t, ["when"])) JsonTextEdit.Put(ref t, [], "when", null);
        }
        if (Decode(t) is { } entry) Edit(d, rows => rows[i] = new AudioRow(t, entry));
    }
}

static class AudioSetup {
    /// What an entry is called in the list: its name, else the device it names (an exact `=Name` without the `=`), else its uid.
    public static string Title(AudioEntry e, int index) {
        if (e.Name?.Trim() is { Length: > 0 } n) return n;
        if (e.Match?.Trim() is { Length: > 0 } m) return MonitorMatch.ExactText(m) ?? m;
        if (e.Uid?.Trim() is { Length: > 0 } u) return u;
        return $"Entry {index + 1}";
    }

    /// In use (usable, and its device is the actual default), Daylit's pick (the first usable entry, when it is not the default), Ready
    /// (usable, further down), or Skipped with the reason `Daylit --mic` gives.
    public static List<AudioRowStatus> Statuses(IReadOnlyList<AudioEntryReport> reports, string? currentUid) {
        bool picked = false;
        return reports.Select(r => {
            if (!r.Eligible) return new AudioRowStatus(AudioRowState.Skipped, r.Why);
            bool first = !picked;
            picked = true;
            if (r.Device is { } dev && dev.Uid == currentUid) return new AudioRowStatus(AudioRowState.InUse);
            return new AudioRowStatus(first ? AudioRowState.Pick : AudioRowState.Ready);
        }).ToList();
    }

    /// The settings of an entry the page does not edit, by the name they have in the file. They are kept as they are on save.
    public static List<string> Extras(AudioRow r) {
        var e = r.Entry;
        var result = new List<string>();
        if (e.Uid != null) result.Add("uid");
        if (e.When is { } w) {
            if (w.Usb?.Length > 1) result.Add("usb (several)");
            if (w.UsbAll != null) result.Add("usbAll");
            if (w.UsbAbsent != null) result.Add("usbAbsent");
            if (w.Input != null) result.Add("input");
            if (w.Output != null) result.Add("output");
            if (w.Lid != null) result.Add("lid");
            if (w.Host != null) result.Add("host");
            result.AddRange(w.UnknownKeys ?? []);
        }
        result.AddRange(e.UnknownKeys ?? []);
        if (r.HasRepeatedKeys) result.Add("repeated keys");
        return result;
    }

    /// The prerequisite the picker edits: the entry's one `when.usb` ID. False when the file lists several (they stay, read-only).
    public static bool UsbEditable(AudioRow r) => (r.Entry.When?.Usb?.Length ?? 0) <= 1 && !r.HasRepeatedKeys;
    /// Trimmed and lowercase, as the runtime compares IDs; the file keeps its own spelling until the picker changes it.
    public static string? UsbId(AudioEntry e) => e.When?.Usb is [var first, ..] ? Normalized(first) : null;
    static string Normalized(string id) => id.Trim().ToLowerInvariant();

    /// The picker's choices: the USB devices attached now by name, and the entry's current device even when it is not attached.
    public static List<AudioUsbChoice> UsbChoices(IReadOnlyList<AudioUsbDevice> attached, string? current) {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var result = attached.OrderBy(d => d.Name.ToLowerInvariant(), StringComparer.Ordinal).ThenBy(d => d.Id, StringComparer.Ordinal)
            .Where(d => seen.Add(Normalized(d.Id)))
            .Select(d => new AudioUsbChoice(Normalized(d.Id), $"{d.Name} ({Normalized(d.Id)})")).ToList();
        if (current != null && Normalized(current) is var c && !seen.Contains(c)) result.Add(new AudioUsbChoice(c, $"Not connected ({c})"));
        return result;
    }

    /// The attached USB devices from Windows' device instances: one per vendor:product ID, named by the device itself rather than by one
    /// of its interfaces (`&MI_00`).
    public static List<AudioUsbDevice> UsbDevices(IEnumerable<(string InstanceId, string? Name)> instances) =>
        instances.Select(i => (Id: AudioPriority.UsbIds([i.InstanceId]).FirstOrDefault(), Interface: i.InstanceId.Contains("&MI_", StringComparison.OrdinalIgnoreCase), Name: i.Name?.Trim()))
            .Where(i => i.Id != null)
            .GroupBy(i => i.Id!)
            .Select(g => new AudioUsbDevice(g.Key, g.OrderBy(i => string.IsNullOrEmpty(i.Name)).ThenBy(i => i.Interface).First().Name is { Length: > 0 } n ? n : "USB device"))
            .ToList();

    /// The devices the Add menu offers: those present now that the list does not name yet, exactly or by `uid`. A name two devices share
    /// names neither of them, so both are still offered.
    public static List<AudioDevice> Addable(IReadOnlyList<AudioDevice> devices, IReadOnlyList<AudioEntry> list) {
        var names = list.Select(e => MonitorMatch.ExactText(e.Match?.Trim())).Where(n => n != null).Select(n => MonitorMatch.Fold(n!)).ToHashSet(StringComparer.Ordinal);
        var uids = list.Select(e => e.Uid?.Trim()).Where(u => u != null).ToHashSet(StringComparer.Ordinal);
        var counts = devices.GroupBy(d => MonitorMatch.Fold(d.Name)).ToDictionary(g => g.Key, g => g.Count());
        return devices.Where(d => !uids.Contains(d.Uid) && !(counts[MonitorMatch.Fold(d.Name)] == 1 && names.Contains(MonitorMatch.Fold(d.Name)))).ToList();
    }

    /// What the Add menu calls a device. Devices with one name are numbered, and the current default says so, to tell them apart.
    public static string AddTitle(AudioDevice device, IReadOnlyList<AudioDevice> present, string? currentUid) {
        var same = present.Where(x => MonitorMatch.Fold(x.Name) == MonitorMatch.Fold(device.Name)).ToList();
        if (same.Count < 2) return device.Name;
        return $"{device.Name} ({same.IndexOf(device) + 1} of {same.Count}{(device.Uid == currentUid ? ", the default now" : "")})";
    }

    /// The rows of one direction as the page draws them.
    public static List<AudioRowView> Rows(AudioDraft draft, AudioDirection d, AudioPageState state) {
        var rows = draft.Rows(d);
        var reports = AudioPriority.Report(d, draft.Entries(d), state.World);
        // Nothing is applied while the block has a problem: no status is better than a false "Ready".
        var statuses = draft.Problems().Count == 0 ? Statuses(reports, d == AudioDirection.Input ? state.DefaultInput : state.DefaultOutput) : null;
        return rows.Select((r, i) => new AudioRowView(Title(r.Entry, i), reports[i].Device is { } dev ? "Now: " + dev.Name : "Now: no matching device",
            statuses?[i], Extras(r), UsbEditable(r), UsbId(r.Entry))).ToList();
    }
}

static partial class ConfigPatch {
    /// The file's top-level members with this name, whatever its case (the loader reads "Audio" as "audio").
    static List<JsonTextEdit.Member> AudioMembers(string text) =>
        JsonTextEdit.Members(text, text.Length - text.TrimStart().Length)?.Members.Where(m => string.Equals(m.Key, "audio", StringComparison.OrdinalIgnoreCase)).ToList() ?? [];

    /// Refuses, before anything is written, a file the audio lists cannot be edited in: one with comments (an edit elsewhere in the same
    /// save would already have removed them) or with a repeated `audio`, `inputs` or `outputs` key. The window asks this first when the
    /// Audio lists have edits, whatever else is saved with them.
    public static void CheckAudioEditable(string? text) {
        if (string.IsNullOrEmpty(text)) return;
        if (HasComments(text)) throw new InvalidDataException("config.json has comments, which this change would remove; edit audio with Open config file");
        var blocks = AudioMembers(text);
        string? twice = blocks.Count > 1 ? "audio" : blocks.Count == 1 && new[] { "inputs", "outputs" }.FirstOrDefault(k => JsonTextEdit.Count(text, [blocks[0].Key], k) > 1) is { } key ? "audio." + key : null;
        if (twice != null) throw new InvalidDataException($"{twice} appears more than once in config.json; fix it with Open config file");
    }

    /// The file with only the `audio` lists the draft changed rewritten, in the file's own text: everything else stays as written, the
    /// entries too (a changed entry differs only in what the page edits). A list left empty is removed, and the `audio` block with it when
    /// nothing else is in it (`communications` or an unknown key keeps it). Refuses a file with comments, one that is not a JSON object, an
    /// `audio` that is not an object, and a result that would not be a valid config.
    public static string SetAudio(AudioDraft draft, string? original) {
        if (draft.FileProblem is { } p) throw new InvalidDataException("the audio block in config.json changed and cannot be edited here: " + p);
        var t = string.IsNullOrEmpty(original) ? "{}" : original;
        CheckAudioEditable(t);
        string name = "audio";
        bool hasBlock = false;
        try {
            using var doc = JsonDocument.Parse(t, AudioDraft.Relaxed);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) throw new InvalidDataException("config.json is not a JSON object");
            if (AudioMembers(t) is [var member]) {
                name = member.Key;
                var block = doc.RootElement.GetProperty(name);
                if (block.ValueKind is not (JsonValueKind.Object or JsonValueKind.Null)) throw new InvalidDataException("audio must be an object; fix it with Open config file");
                hasBlock = block.ValueKind == JsonValueKind.Object;
            }
        } catch (JsonException) { throw new InvalidDataException("config.json is not a JSON object"); }
        static InvalidDataException Stuck() => new("config.json could not be edited in place; fix it with Open config file");
        foreach (var d in new[] { AudioDirection.Input, AudioDirection.Output }) {
            if (!draft.Changed(d)) continue;
            var key = AudioDraft.Key(d);
            var rows = draft.Rows(d);
            if (rows.Count == 0) {
                if (hasBlock && !JsonTextEdit.Put(ref t, [name], key, null)) throw Stuck();
            } else {
                if (!hasBlock) {
                    if (!JsonTextEdit.Put(ref t, [], name, "{}")) throw Stuck();   // also replaces a null
                    hasBlock = true;
                }
                var nl = JsonTextEdit.NewLine(t);
                var list = "[" + nl + string.Join("," + nl, rows.Select(r => "      " + r.Raw)) + nl + "    ]";
                if (!JsonTextEdit.Put(ref t, [name], key, list)) throw Stuck();
            }
        }
        if (hasBlock && JsonTextEdit.IsEmpty(t, [name])) JsonTextEdit.Put(ref t, [], name, null);
        try { using var check = JsonDocument.Parse(t, AudioDraft.Relaxed); } catch (JsonException) { throw Stuck(); }
        Check(t);
        return t;
    }

    /// What Save writes: the other pages' changes (which rewrite the file as plain JSON) with the Audio lists, or null when there is
    /// nothing to write. The `audio` block is put back in its own text either way, so no save reformats it.
    public static string? SaveText(IReadOnlyList<ConfigChange> changes, AudioDraft audio, string? newest) {
        if (newest != null && string.IsNullOrWhiteSpace(newest) && (changes.Count > 0 || audio.AnyChanged)) throw new InvalidDataException(SettingsRule.EmptyFileProblem);
        // Also after "Use the file's" undid the edit, as on the Mac.
        if (audio.AnyChanged || (audio.Touched && changes.Count > 0)) CheckAudioEditable(newest);
        var withAudio = audio.AnyChanged ? SetAudio(audio, newest) : null;
        if (changes.Count == 0) return withAudio;
        var written = ApplyChanges(changes, newest);
        return (withAudio ?? newest) is { } from ? KeepAudioText(written, from) : written;
    }

    /// `written` with the `audio` block exactly as `from` has it.
    static string KeepAudioText(string written, string from) {
        if (HasComments(from)) return written;   // a save that already drops comments, and never one with audio edits
        var source = AudioMembers(from);
        var target = AudioMembers(written);
        if (source.Count > 1 || target.Count > 1) return written;
        if (source.Count == 1) JsonTextEdit.Put(ref written, [], target.Count == 1 ? target[0].Key : source[0].Key, from[source[0].ValueStart..source[0].ValueEnd]);
        else if (target.Count == 1) JsonTextEdit.Put(ref written, [], target[0].Key, null);
        return written;
    }

    /// The audio lists with unsaved edits (`keys`) that the file has changed since the window loaded it.
    static IEnumerable<ConfigConflict> AudioConflicts(string? baseline, string? current, IReadOnlyList<string> keys) {
        static JsonElement? List(string? text, string key) {
            if (string.IsNullOrWhiteSpace(text)) return null;
            try {
                using var doc = JsonDocument.Parse(text, AudioDraft.Relaxed);
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
                var block = doc.RootElement.EnumerateObject().LastOrDefault(p => string.Equals(p.Name, "audio", StringComparison.OrdinalIgnoreCase)).Value;
                return block.ValueKind == JsonValueKind.Object && block.TryGetProperty(key, out var list) ? list.Clone() : null;
            } catch (JsonException) { return null; }
        }
        foreach (var k in keys) {
            var was = List(baseline, k);
            var now = List(current, k);
            if (was is { } a ? now is { } b && JsonElement.DeepEquals(a, b) : now == null) continue;
            var theirs = now is { } t ? JsonSerializer.Serialize(t, new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }) : null;
            yield return new ConfigConflict("Audio " + k, theirs, "your list", Join(["audio", k]), Audio: true);
        }
    }
}
