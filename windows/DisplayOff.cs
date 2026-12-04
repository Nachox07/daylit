// Turning a monitor's picture off while keeping its USB hub on: which screen may be turned off, what Daylit remembers
// so everything it turned off comes back, and the small state file that survives a crash.
// mac/Sources/DaylitCore/DisplayOff.swift is the twin; tests/parity/display-off.json holds the shared cases.
//
// Why this exists: the monitor's own power button also switches its USB hub (webcam, microphone, Ethernet) off. Taking
// the display out of the desktop instead leaves the monitor with no signal, so it goes to standby with the hub still on.
// On macOS that is a private SkyLight call, on Windows a detach of the display; both are in the app files, never here.
// The DDC power code (0xD6) is deliberately not used: its value 5 is the power button.
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Daylit;

enum DisplayOffProblem { Unknown, AlreadyOff, BuiltIn, IsMain, OnlyScreen }

/// One screen Daylit turned off. `Restore` is a platform payload, opaque here: on macOS the display ID macOS needs to
/// bring it back, on Windows its saved place and mode.
sealed record DisplayOffEntry(
    [property: JsonPropertyName("key")] string Key,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("restore")] string Restore);

/// The screens Daylit holds off, in the order they were turned off.
sealed class DisplayOffList {
    public List<DisplayOffEntry> Entries { get; private set; } = [];
    public DisplayOffList(IEnumerable<DisplayOffEntry>? entries = null) { if (entries != null) Entries = entries.ToList(); }
    public bool IsEmpty => Entries.Count == 0;
    public List<string> Keys => Entries.Select(e => e.Key).ToList();
    public bool Contains(string key) => Entries.Any(e => e.Key == key);
    public DisplayOffEntry? Entry(string key) => Entries.FirstOrDefault(e => e.Key == key);

    /// Call once the system accepted the change. A screen turned off twice is kept once (the latest record).
    public void TurnedOff(DisplayOffEntry e) { Entries.RemoveAll(x => x.Key == e.Key); Entries.Add(e); }
    public void TurnedOn(string key) => Entries.RemoveAll(x => x.Key == key);

    /// A screen that is online again was brought back by the system (unplugged and plugged, or woken): it is no
    /// longer held off. Returns those, for the log.
    public List<DisplayOffEntry> Reconcile(IReadOnlyCollection<string> online) {
        var back = Entries.Where(e => online.Contains(e.Key)).ToList();
        Entries.RemoveAll(e => online.Contains(e.Key));
        return back;
    }
}

static class DisplayOff {
    /// What the state file keeps at most: a person has a handful of screens.
    public const int MaxEntries = 16;

    public static string Text(DisplayOffProblem p) => p switch {
        DisplayOffProblem.Unknown => "That screen is not connected.",
        DisplayOffProblem.AlreadyOff => "That screen is already turned off.",
        DisplayOffProblem.BuiltIn => "The built-in screen cannot be turned off here.",
        DisplayOffProblem.IsMain => "The main screen cannot be turned off. Make another screen the main one first.",
        _ => "The last active screen cannot be turned off.",
    };

    /// Why `target` may not be turned off, or null when it may. `active` are the screens that show a desktop right now
    /// (attached, not a duplicate, not already off); `off` those Daylit turned off. The last active screen is never
    /// turned off, so a picture always stays somewhere.
    public static DisplayOffProblem? Problem(string target, bool builtIn, bool isMain, IReadOnlyCollection<string> active, IReadOnlyCollection<string> off) {
        if (off.Contains(target)) return DisplayOffProblem.AlreadyOff;
        if (!active.Contains(target)) return DisplayOffProblem.Unknown;
        if (builtIn) return DisplayOffProblem.BuiltIn;
        if (isMain) return DisplayOffProblem.IsMain;
        return active.Count >= 2 ? null : DisplayOffProblem.OnlyScreen;
    }

    /// True when nothing shows a desktop any more while Daylit still holds screens off (the others were unplugged or
    /// went to sleep for good): everything comes back at once so the user is never left with a dark PC.
    public static bool MustRestoreNow(int active, int off) => off > 0 && active == 0;

    /// Which screen a typed name means: an exact name (any case) wins, else a part of a name. Index of the one hit,
    /// -1 for nothing, -2 for several.
    public static int Pick(string match, IReadOnlyList<string> names) {
        var m = match.Trim().ToLowerInvariant();
        if (m.Length == 0) return -1;
        var exact = Enumerable.Range(0, names.Count).Where(i => names[i].ToLowerInvariant() == m).ToList();
        if (exact.Count == 1) return exact[0];
        if (exact.Count > 1) return -2;
        var part = Enumerable.Range(0, names.Count).Where(i => names[i].ToLowerInvariant().Contains(m)).ToList();
        return part.Count == 1 ? part[0] : part.Count == 0 ? -1 : -2;
    }

    // The state file.
    sealed class FileModel {
        [JsonPropertyName("boot")] public long Boot { get; set; }
        [JsonPropertyName("off")] public List<DisplayOffEntry?>? Off { get; set; }
    }

    /// The file for these entries. `boot` is the time the computer started (seconds): a restart brings every screen back
    /// by itself, so a file from an earlier start is worth nothing.
    public static string Encode(DisplayOffList list, long boot) =>
        JsonSerializer.Serialize(new FileModel { Boot = boot, Off = list.Entries.Cast<DisplayOffEntry?>().ToList() }, new JsonSerializerOptions { WriteIndented = true });

    /// The screens to bring back at launch: null when the file cannot be read, empty when it is from an earlier start
    /// of the computer. A bad or repeated entry is dropped and the list is cut to `MaxEntries`.
    public static List<DisplayOffEntry>? Decode(string text, long boot) {
        FileModel? f;
        try { f = JsonSerializer.Deserialize<FileModel>(text); } catch (JsonException) { return null; }
        if (f?.Off is null) return null;
        if (f.Boot != boot) return [];
        var seen = new HashSet<string>();
        return f.Off.Where(e => e is { Key.Length: > 0, Restore.Length: > 0 } && seen.Add(e.Key)).Select(e => e!).Take(MaxEntries).ToList();
    }
}
