// Default audio devices from ordered lists (config key `audio`). mac/Sources/DaylitCore/Audio.swift is the twin, with the same rules,
// names, reasons and log wording; tests/parity/audio.json holds the shared cases. Two independent lists, `inputs` and `outputs`:
// Daylit makes the first eligible entry of each the default device (on Windows for the console and multimedia roles) whenever
// something relevant changed. An entry names a device (`match` as for a monitor, or an exact `uid`, on Windows the endpoint ID) and
// may carry conditions (`when`). A missing or empty list means Daylit never touches that default. Windows also has an optional
// `communications` block with the same two lists for the communications role; macOS ignores it.
//
// This file holds the decisions, with no COM or Win32: the config shape and its checks, which device an entry names, whether it is
// eligible and why not, and the pick. When to decide is in AudioScheduler.cs, applying a decision in AudioEngine.cs, and the
// devices, listeners and the write in AudioDevices.cs.
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Daylit;

/// Conditions of an entry; all of those given must hold.
sealed class AudioWhen {
    public string[]? Usb { get; set; }         // any of these vendor:product IDs is attached
    public string[]? UsbAll { get; set; }      // all of them are attached
    public string[]? UsbAbsent { get; set; }   // none of them is attached
    public string? Input { get; set; }         // an input matching this name is present
    public string? Output { get; set; }        // an output matching this name is present
    public string? Lid { get; set; }           // "open" or "closed"
    public string? Host { get; set; }          // this computer's name
    public List<string>? UnknownKeys;          // a field, not a property: not part of the file
}

/// One line of a list: the device by `match` (a monitor's rule: part of the name, any case; `=Name` for the whole name) or by its
/// exact `uid`, an optional `name` for the log and `--mic`, and optional conditions.
sealed class AudioEntry {
    public string? Name { get; set; }
    public string? Match { get; set; }
    public string? Uid { get; set; }
    public AudioWhen? When { get; set; }
    public List<string>? UnknownKeys;
}

/// The two lists of `audio.communications` (Windows only).
sealed class AudioLists {
    public AudioEntry[]? Inputs { get; set; }
    public AudioEntry[]? Outputs { get; set; }
    public List<string>? UnknownKeys;
}

/// The `audio` block.
[JsonConverter(typeof(AudioConfigJson))]
sealed class AudioConfig {
    public AudioEntry[]? Inputs { get; set; }
    public AudioEntry[]? Outputs { get; set; }
    public AudioLists? Communications { get; set; }
    public List<string>? UnknownKeys;
    public string? DecodeProblem;

    public AudioEntry[] List(AudioDirection d) => (d == AudioDirection.Input ? Inputs : Outputs) ?? [];
    /// The communications lists as a block of their own, for their own scheduler; null without one.
    public AudioConfig? CommunicationsBlock => Communications is { } c ? new AudioConfig { Inputs = c.Inputs, Outputs = c.Outputs } : null;
    public bool HasLists => List(AudioDirection.Input).Length > 0 || List(AudioDirection.Output).Length > 0;

    /// Never throws: a wrong type anywhere in the block disables it (`Validate` reports why) instead of making the whole config unreadable.
    public static AudioConfig Parse(JsonElement e) {
        var c = new AudioConfig();
        if (e.ValueKind != JsonValueKind.Object) { c.DecodeProblem = "audio must be an object with inputs and outputs lists"; return c; }
        c.Inputs = Entries(e, "inputs", "audio.inputs", c);
        c.Outputs = Entries(e, "outputs", "audio.outputs", c);
        c.UnknownKeys = Unknown(e, "inputs", "outputs", "communications");
        if (Present(e, "communications") is { } m) {
            if (m.ValueKind != JsonValueKind.Object) c.DecodeProblem ??= "audio.communications must be an object with inputs and outputs lists";
            else c.Communications = new AudioLists {
                Inputs = Entries(m, "inputs", "audio.communications.inputs", c),
                Outputs = Entries(m, "outputs", "audio.communications.outputs", c),
                UnknownKeys = Unknown(m, "inputs", "outputs"),
            };
        }
        return c;
    }

    // Keys are matched as written, as on the Mac: "Usb" is an unknown key, so one file means the same on both.
    static JsonElement? Present(JsonElement o, string key) => o.TryGetProperty(key, out var v) && v.ValueKind != JsonValueKind.Null ? v : null;

    static List<string>? Unknown(JsonElement o, params string[] known) {
        var extra = o.EnumerateObject().Select(p => p.Name).Where(n => !known.Contains(n, StringComparer.Ordinal)).Distinct().Order(StringComparer.Ordinal).ToList();
        return extra.Count == 0 ? null : extra;
    }

    static AudioEntry[]? Entries(JsonElement o, string key, string at, AudioConfig c) {
        if (Present(o, key) is not { } list) return null;
        try { return list.EnumerateArray().Select(Entry).ToArray(); }
        catch (InvalidOperationException) {   // EnumerateArray, EnumerateObject and GetString on the wrong kind of value
            c.DecodeProblem ??= at + " is not a list of entries with text for match, uid, name, lists of USB IDs in usb, usbAll and usbAbsent, and text elsewhere in when";
            return null;
        }
    }

    static string Text(JsonElement v) => v.ValueKind == JsonValueKind.String ? v.GetString()! : throw new InvalidOperationException("not text");
    static string? OptText(JsonElement o, string key) => Present(o, key) is { } v ? Text(v) : null;
    static string[]? Texts(JsonElement o, string key) => Present(o, key) is { } v ? v.EnumerateArray().Select(Text).ToArray() : null;

    static AudioEntry Entry(JsonElement e) {
        if (e.ValueKind != JsonValueKind.Object) throw new InvalidOperationException("not an entry");
        AudioWhen? when = null;
        if (Present(e, "when") is { } w) {
            if (w.ValueKind != JsonValueKind.Object) throw new InvalidOperationException("not conditions");
            when = new AudioWhen {
                Usb = Texts(w, "usb"), UsbAll = Texts(w, "usbAll"), UsbAbsent = Texts(w, "usbAbsent"),
                Input = OptText(w, "input"), Output = OptText(w, "output"), Lid = OptText(w, "lid"), Host = OptText(w, "host"),
                UnknownKeys = Unknown(w, "usb", "usbAll", "usbAbsent", "input", "output", "lid", "host"),
            };
        }
        return new AudioEntry { Name = OptText(e, "name"), Match = OptText(e, "match"), Uid = OptText(e, "uid"), When = when,
                                UnknownKeys = Unknown(e, "name", "match", "uid", "when") };
    }
}

sealed class AudioConfigJson : JsonConverter<AudioConfig> {
    public override AudioConfig Read(ref Utf8JsonReader reader, Type type, JsonSerializerOptions options) {
        using var doc = JsonDocument.ParseValue(ref reader);
        return AudioConfig.Parse(doc.RootElement);
    }
    public override void Write(Utf8JsonWriter writer, AudioConfig c, JsonSerializerOptions options) {
        writer.WriteStartObject();
        if (c.Inputs != null) { writer.WritePropertyName("inputs"); JsonSerializer.Serialize(writer, c.Inputs, options); }
        if (c.Outputs != null) { writer.WritePropertyName("outputs"); JsonSerializer.Serialize(writer, c.Outputs, options); }
        if (c.Communications != null) { writer.WritePropertyName("communications"); JsonSerializer.Serialize(writer, c.Communications, options); }
        writer.WriteEndObject();
    }
}

enum AudioDirection { Input, Output }
/// Windows' three default-device roles. Console and multimedia follow `inputs`/`outputs`; communications only its own block.
enum AudioRole { Console, Multimedia, Communications }
enum AudioTransport { BuiltIn, Usb, Bluetooth, Virtual, Other }

/// An active audio endpoint. `Uid` is its endpoint ID.
sealed record AudioDevice(string Name, string Uid, AudioTransport Transport);

/// Everything a decision reads.
sealed record AudioWorld {
    public IReadOnlyList<AudioDevice> Inputs { get; init; } = [];
    public IReadOnlyList<AudioDevice> Outputs { get; init; } = [];
    public IReadOnlyCollection<string>? Usb { get; init; } = [];  // attached vendor:product IDs, any case; null when they could not be read
    public bool LidClosed { get; init; }                          // false on a computer without a lid
    public string Host { get; init; } = "";                       // this computer's name
    public IReadOnlyList<AudioDevice> Devices(AudioDirection d) => d == AudioDirection.Input ? Inputs : Outputs;
}

/// What became of one entry: the device it names (when one is found) and whether it can be used now, with the reason if not.
sealed record AudioEntryReport(int Index, string Label, AudioDevice? Device, bool Eligible, string Why);

/// Make `Device` the default (`Entry` is its index in the list, `Reason` is for the log), or leave the default alone (`Device` null).
sealed record AudioDecision(AudioDevice? Device, int Entry, string Reason) {
    public static AudioDecision Use(AudioDevice device, int entry, string reason) => new(device, entry, reason);
    public static AudioDecision NoChange(string reason) => new(null, -1, reason);
}

static partial class AudioPriority {
    /// Why an entry with a USB condition is skipped while the USB devices are unknown: an empty list would satisfy `usbAbsent`.
    public const string UsbUnknown = "the USB devices could not be read";

    // MARK: config checks

    /// Every problem in the block (empty when fine); unknown keys are problems so a misspelling is not silently ignored.
    public static List<string> Validate(AudioConfig c) {
        if (c.DecodeProblem is { } p) return ["config.json: " + p];
        var result = new List<string>();
        if (c.UnknownKeys is { } u) result.Add($"config.json: audio has unknown key{Plural(u)} {string.Join(", ", u)}");
        ValidateList(c.Inputs, "audio.inputs", result);
        ValidateList(c.Outputs, "audio.outputs", result);
        if (c.Communications is { } m) {
            if (m.UnknownKeys is { } mu) result.Add($"config.json: audio.communications has unknown key{Plural(mu)} {string.Join(", ", mu)}");
            ValidateList(m.Inputs, "audio.communications.inputs", result);
            ValidateList(m.Outputs, "audio.communications.outputs", result);
        }
        return result;
    }

    static string Plural(List<string> l) => l.Count > 1 ? "s" : "";

    static void ValidateList(AudioEntry[]? list, string name, List<string> result) {
        for (int i = 0; i < (list?.Length ?? 0); i++) result.AddRange(Validate(list![i], $"config.json: {name} entry {i + 1}"));
    }

    static bool IsEmptyMatch(string trimmed) => trimmed.Length == 0 || MonitorMatch.ExactText(trimmed) is { Length: 0 };

    public static bool IsDeviceId(string s) => DeviceId().IsMatch(s);
    [GeneratedRegex(@"^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}\z")] private static partial Regex DeviceId();

    static List<string> Validate(AudioEntry e, string at) {
        var result = new List<string>();
        if (e.UnknownKeys is { } u) result.Add($"{at} has unknown key{Plural(u)} {string.Join(", ", u)}");
        string? m = e.Match?.Trim(), id = e.Uid?.Trim();
        if ((m == null) == (id == null)) result.Add($"{at} needs either match or uid");
        else if (m != null && IsEmptyMatch(m)) result.Add($"{at}: match is empty");
        else if (id is { Length: 0 }) result.Add($"{at}: uid is empty");
        if (e.When is not { } w) return result;
        if (w.UnknownKeys is { } wu) result.Add($"{at}: when has unknown key{Plural(wu)} {string.Join(", ", wu)}");
        foreach (var (key, ids) in new[] { ("usb", w.Usb), ("usbAll", w.UsbAll), ("usbAbsent", w.UsbAbsent) }) {
            if (ids == null) continue;
            if (ids.Length == 0) result.Add($"{at}: when.{key} is empty: leave it out, or list vendor:product IDs like 0fd9:0070");
            else if (ids.FirstOrDefault(x => !IsDeviceId(x.Trim())) is { } bad) result.Add($"{at}: when.{key} \"{bad}\" is not a vendor:product ID like 0fd9:0070");
        }
        foreach (var (key, v) in new[] { ("input", w.Input), ("output", w.Output), ("host", w.Host) }) {
            if (v?.Trim() is { } t && (t.Length == 0 || (key != "host" && IsEmptyMatch(t)))) result.Add($"{at}: when.{key} is empty");
        }
        if (w.Lid is { } l && l != "open" && l != "closed") result.Add($"{at}: when.lid must be \"open\" or \"closed\"");
        return result;
    }

    // MARK: decisions

    static HashSet<string> Ids(IEnumerable<string> l) => l.Select(x => x.Trim().ToLowerInvariant()).ToHashSet();
    static bool Named(IEnumerable<AudioDevice> devices, string match) => devices.Any(d => MonitorMatch.Best(d.Name, [match]) != null);

    /// The first condition of `when` that does not hold, or null. `own` is the candidate's ID: a device never satisfies its own
    /// "another device is present" condition.
    static string? FailedCondition(AudioWhen w, AudioWorld world, string? own) {
        if (world.Usb == null && (w.Usb != null || w.UsbAll != null || w.UsbAbsent != null)) return UsbUnknown;
        var attached = Ids(world.Usb ?? []);
        if (w.Usb is { } any && !attached.Overlaps(Ids(any))) return $"none of {string.Join(", ", any)} is attached";
        if (w.UsbAll is { } all && !Ids(all).IsSubsetOf(attached)) return $"not all of {string.Join(", ", all)} are attached";
        if (w.UsbAbsent is { } none && attached.Overlaps(Ids(none))) return $"one of {string.Join(", ", none)} is attached";
        if (w.Input is { } i && !Named(world.Inputs.Where(d => d.Uid != own), i)) return $"no other input matching \"{i}\" is present";
        if (w.Output is { } o && !Named(world.Outputs.Where(d => d.Uid != own), o)) return $"no other output matching \"{o}\" is present";
        if (w.Lid is { } l && (l == "closed") != world.LidClosed) return $"the lid is {(world.LidClosed ? "closed" : "open")}";
        if (w.Host is { } h && MonitorMatch.Fold(h) != MonitorMatch.Fold(world.Host)) return $"this computer is not \"{h}\"";
        return null;
    }

    public static string Word(AudioDirection d) => d == AudioDirection.Input ? "input" : "output";

    /// One report per entry, in list order.
    public static List<AudioEntryReport> Report(AudioDirection d, IReadOnlyList<AudioEntry> list, AudioWorld world) {
        var devices = world.Devices(d);
        return list.Select((e, i) => {
            var label = e.Name ?? e.Match ?? e.Uid ?? $"entry {i + 1}";
            AudioEntryReport R(AudioDevice? dev, bool ok, string why) => new(i, label, dev, ok, why);
            var found = e.Uid is { } u ? devices.Where(x => x.Uid == u.Trim()).ToList()
                      : e.Match is { } m ? devices.Where(x => MonitorMatch.Best(x.Name, [m]) != null).ToList()
                      : [];
            if (found.Count == 0) return R(null, false, $"no live {Word(d)} device matches");
            if (found.Count > 1) return R(null, false, $"ambiguous: matches {string.Join(", ", found.Select(x => x.Name))}; use =Name or uid");
            var one = found[0];
            if (e.When is { } w && FailedCondition(w, world, one.Uid) is { } why) return R(one, false, why);
            if (d == AudioDirection.Input && one.Transport == AudioTransport.BuiltIn && world.LidClosed) return R(one, false, "built-in microphone is off while the lid is closed");
            return R(one, true, "eligible");
        }).ToList();
    }

    /// The pick: the first eligible entry. Already the default, or no eligible entry, changes nothing.
    public static AudioDecision Decide(AudioDirection d, IReadOnlyList<AudioEntry> list, AudioWorld world, string? currentUid) {
        var first = Report(d, list, world).FirstOrDefault(r => r.Eligible);
        if (first?.Device is not { } dev) return AudioDecision.NoChange("no entry has an eligible device");
        if (dev.Uid == currentUid) return AudioDecision.NoChange($"{dev.Name} is already the default");
        return AudioDecision.Use(dev, first.Index, $"entry {first.Index + 1} \"{first.Label}\"");
    }

    /// The one log line for a change; `from` is null when nothing was the default.
    public static string LogLine(AudioDirection d, string? from, AudioDevice to, string reason) =>
        $"audio: {Word(d)} {from ?? "none"} → {to.Name} ({reason})";

    /// The one log line for a direction that stays put because no entry is eligible, with each entry's reason (the ones `--mic` prints).
    /// Null when an entry is eligible (staying then is normal) or the list is empty (Daylit does not manage that direction).
    public static string? StayLine(AudioDirection d, string? current, IReadOnlyList<AudioEntryReport> reports) {
        if (reports.Count == 0 || reports.Any(r => r.Eligible)) return null;
        var why = string.Join("; ", reports.Select(r => $"{r.Label}: {r.Why}"));
        return current == null ? $"audio: no default {Word(d)} and nothing is ready ({why})"
                               : $"audio: {Word(d)} stays on {current} — nothing else is ready ({why})";
    }

    // MARK: what Windows reports

    /// Where an endpoint comes from, from its device's enumerator name and form factor (PKEY_AudioEndpoint_FormFactor; 8 is S/PDIF,
    /// 9 a display's audio). BuiltIn means the computer's own sound hardware, jacks included: Windows does not tell them apart.
    public static AudioTransport Transport(string? enumerator, int? formFactor) {
        var e = enumerator?.Trim().ToUpperInvariant() ?? "";
        if (e == "USB") return AudioTransport.Usb;
        if (e.StartsWith("BTH", StringComparison.Ordinal)) return AudioTransport.Bluetooth;
        if (e is "ROOT" or "SWD" or "SW") return AudioTransport.Virtual;
        if (e is "HDAUDIO" or "INTELAUDIO" or "SOUNDWIRE") return formFactor is 8 or 9 ? AudioTransport.Other : AudioTransport.BuiltIn;
        return AudioTransport.Other;
    }

    /// The vendor:product IDs (lowercase) in a list of USB device instance IDs such as `USB\VID_1234&PID_5678\ABC`.
    public static HashSet<string> UsbIds(IEnumerable<string> instanceIds) =>
        instanceIds.Select(s => Instance().Match(s)).Where(m => m.Success).Select(m => $"{m.Groups[1].Value}:{m.Groups[2].Value}".ToLowerInvariant()).ToHashSet();
    [GeneratedRegex(@"^USB\\VID_([0-9A-F]{4})&PID_([0-9A-F]{4})", RegexOptions.IgnoreCase)] private static partial Regex Instance();
}
