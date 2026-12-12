// Turning a monitor's picture off while keeping its USB hub on: which screen may be turned off, what Daylit remembers
// so everything it turned off comes back, and the small state file that survives a crash.
// mac/Sources/DaylitCore/DisplayOff.swift is the twin; tests/parity/display-off.json holds the shared cases.
//
// Why this exists: the monitor's own power button also switches its USB hub (webcam, microphone, Ethernet) off. Taking
// the display out of the desktop instead leaves the monitor with no signal, so it goes to standby with the hub still on.
// On macOS that is a private SkyLight call, on Windows a detach of the display; both are in the app files, never here.
// The DDC power code (0xD6) is deliberately not used: its value 5 is the power button.
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Daylit;

enum DisplayOffProblem { Unknown, AlreadyOff, BuiltIn, OnlyScreen }

/// What a request to turn a screen's picture off comes to. The last screen that shows a picture is never turned off, but
/// putting the displays to sleep is safe there: the PC stays awake and any mouse or key wakes them. So that one refusal
/// becomes a sleep; every other refusal stays.
enum TurnOffAction { TurnOff, SleepScreens, Refused }

/// One active screen that could become the main one, with its size in pixels.
sealed record DisplayOffCandidate(string Key, long Width, long Height);

/// One screen Daylit turned off. `Restore` is a platform payload, opaque here: on macOS the display ID macOS needs to
/// bring it back, on Windows its saved place and mode.
sealed record DisplayOffEntry(
    [property: JsonPropertyName("key")] string Key,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("restore")] string Restore);

/// A screen Daylit had turned off when it was ended by something other than the user choosing Quit (a restart or shutdown,
/// a sign-out, an update or reinstall that stops it). Daylit still turns the screen back on at that exit, for safety, and
/// writes this so the next start can turn it off again. `At` is when Daylit last held it off (seconds since 1970).
/// The user's own Quit, and any Turn on, write nothing: that is the user saying "back on".
sealed record DisplayOffRemembered(string Key, string Name, string Restore, double At) {
    public DisplayOffEntry Entry => new(Key, Name, Restore);
}

/// What the start does about one remembered screen on the current enumeration.
enum RememberStep {
    /// Not seen active yet, or it is the last screen that shows a picture: look again after the next enumeration.
    Wait,
    /// Seen active and another screen shows a picture: turn it off now.
    TurnOff,
    /// Never going to apply (already held off, or a built-in screen): forget it.
    Drop,
}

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
        _ => "The last active screen cannot be turned off.",
    };

    /// Why `target` may not be turned off, or null when it may. `active` are the screens that show a desktop right now
    /// (attached, not a duplicate, not already off); `off` those Daylit turned off. The last active screen is never
    /// turned off, so a picture always stays somewhere. The main screen may be turned off like any other: Daylit first makes
    /// another active screen the main one (NewMain), so no rule here depends on which screen is main.
    public static DisplayOffProblem? Problem(string target, bool builtIn, IReadOnlyCollection<string> active, IReadOnlyCollection<string> off) {
        if (off.Contains(target)) return DisplayOffProblem.AlreadyOff;
        if (!active.Contains(target)) return DisplayOffProblem.Unknown;
        if (builtIn) return DisplayOffProblem.BuiltIn;
        return active.Count >= 2 ? null : DisplayOffProblem.OnlyScreen;
    }

    /// Said once when a turn-off became a sleep, and the help text of every "sleep the screens" control.
    public const string SleptInsteadText = "That's the only screen left, so Daylit put the screens to sleep instead; move the mouse to wake them.";
    public const string SleepHelp = "Puts every screen to sleep, the way the computer does when idle. It stays awake, so network and USB keep working. Move the mouse or press a key to wake the screens.";

    /// What a turn-off of `target` comes to: the same rules as Problem, except that OnlyScreen (the last active screen)
    /// means "sleep the screens instead". Every other refusal stays (ask Problem for which one).
    public static TurnOffAction Action(string target, bool builtIn, IReadOnlyCollection<string> active, IReadOnlyCollection<string> off) =>
        Problem(target, builtIn, active, off) switch { null => TurnOffAction.TurnOff, DisplayOffProblem.OnlyScreen => TurnOffAction.SleepScreens, _ => TurnOffAction.Refused };

    /// Which screen becomes the main one when the main screen is turned off: the largest by area, and on a tie the one whose
    /// key sorts first (ordinal), so the same screens always give the same answer. `others` are the active screens except the
    /// target. Null when there is none.
    public static string? NewMain(IReadOnlyList<DisplayOffCandidate> others) =>
        others.OrderByDescending(c => c.Width * c.Height).ThenBy(c => c.Key, StringComparer.Ordinal).FirstOrDefault()?.Key;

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

    /// How long a screen stays remembered after Daylit last held it off, so an old memory cannot surprise the user: 7 days.
    public const double RememberFor = 7 * 24 * 3600;

    /// What stays remembered: not past RememberFor, not dated in the future (a clock that moved), no repeated or empty key,
    /// none named in `skip`, at most MaxEntries.
    public static List<DisplayOffRemembered> StillRemembered(IEnumerable<DisplayOffRemembered> r, double now, IReadOnlyCollection<string>? skip = null) {
        var seen = new HashSet<string>();
        return r.Where(x => x.Key.Length > 0 && x.Restore.Length > 0 && double.IsFinite(x.At) && x.At <= now && now - x.At <= RememberFor
                            && (skip == null || !skip.Contains(x.Key)) && seen.Add(x.Key)).Take(MaxEntries).ToList();
    }

    /// `active` are the screens that show a picture now, `off` those Daylit holds off. A screen is turned off only once it is seen
    /// active, and never when that would leave no screen with a picture (Daylit never sleeps or darkens the last screen at start).
    public static RememberStep RememberedStep(string target, bool builtIn, IReadOnlyCollection<string> active, IReadOnlyCollection<string> off) {
        if (off.Contains(target)) return RememberStep.Drop;
        if (!active.Contains(target)) return RememberStep.Wait;
        return Action(target, builtIn, active, off) switch { TurnOffAction.TurnOff => RememberStep.TurnOff, TurnOffAction.SleepScreens => RememberStep.Wait, _ => RememberStep.Drop };
    }

    /// Whether the monitor seen now is the one a memory names: the hardware identity saved with it (the monitor's own manufacturer,
    /// product and serial, read from its EDID) equals the one read now. Nothing saved means never; nothing readable now means look
    /// again later; a different one means the memory is about another monitor (a swap on the same port reuses the device path).
    public enum RememberIdentity { Same, Unreadable, Other }
    public static RememberIdentity RememberedIdentity(string? saved, string? now) =>
        saved == null ? RememberIdentity.Other : now == null ? RememberIdentity.Unreadable : now == saved ? RememberIdentity.Same : RememberIdentity.Other;

    /// What an exit remembers: when it was not the user's Quit, every screen still held off, plus any earlier memory not applied
    /// yet (its time kept, so the 7 days count from when Daylit last held the screen off). The user's own Quit remembers nothing.
    public static List<DisplayOffRemembered> RememberAtQuit(bool userQuit, IEnumerable<DisplayOffEntry> held, IEnumerable<DisplayOffRemembered> pending, double now) =>
        userQuit ? new() : StillRemembered(held.Select(e => new DisplayOffRemembered(e.Key, e.Name, e.Restore, now)).Concat(pending), now);

    // The state file.
    sealed class FileModel {
        [JsonPropertyName("off")] public List<DisplayOffEntry?>? Off { get; set; }
        [JsonPropertyName("remembered")] public JsonElement? Remembered { get; set; }
    }

    /// The file for these entries. There is no boot or session stamp on purpose: after a restart or logout the system brings the
    /// screens back itself, and an entry is cleared only when that same monitor (by device path) is seen active, so a stale entry
    /// is harmless and one whose identity cannot be resolved is simply kept.
    public static string Encode(DisplayOffList list, IReadOnlyCollection<DisplayOffRemembered>? remembered = null) {
        var o = new JsonObject { ["off"] = JsonSerializer.SerializeToNode(list.Entries) };
        if (remembered is { Count: > 0 }) o["remembered"] = new JsonArray(remembered.Take(MaxEntries).Select(r => (JsonNode)new JsonObject { ["key"] = r.Key, ["name"] = r.Name, ["restore"] = r.Restore, ["at"] = r.At }).ToArray());
        return o.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
    }

    /// The screens a quit that was not the user's remembered, read leniently: anything that is not a list of well-formed items
    /// (one bad item included) means nothing is remembered, and never costs the `off` entries. Empty when the text cannot be read.
    public static List<DisplayOffRemembered> DecodeRemembered(string text) {
        try {
            var f = JsonSerializer.Deserialize<FileModel>(text);
            if (f?.Remembered is not { ValueKind: JsonValueKind.Array } a) return [];
            var r = new List<DisplayOffRemembered>();
            foreach (var x in a.EnumerateArray()) {
                if (x.ValueKind != JsonValueKind.Object) return [];
                if (!x.TryGetProperty("key", out var k) || k.ValueKind != JsonValueKind.String || !x.TryGetProperty("name", out var n) || n.ValueKind != JsonValueKind.String
                    || !x.TryGetProperty("restore", out var re) || re.ValueKind != JsonValueKind.String || !x.TryGetProperty("at", out var at) || at.ValueKind != JsonValueKind.Number) return [];
                r.Add(new DisplayOffRemembered(k.GetString()!, n.GetString()!, re.GetString()!, at.GetDouble()));
            }
            return r;
        } catch (JsonException) { return []; }
    }

    /// The screens recorded: null when the file cannot be read. A bad or repeated entry is dropped and the list is cut to `MaxEntries`.
    public static List<DisplayOffEntry>? Decode(string text) {
        FileModel? f;
        try { f = JsonSerializer.Deserialize<FileModel>(text); } catch (JsonException) { return null; }
        if (f?.Off is null) return null;
        var seen = new HashSet<string>();
        return f.Off.Where(e => e is { Key.Length: > 0, Restore.Length: > 0 } && seen.Add(e.Key)).Select(e => e!).Take(MaxEntries).ToList();
    }
}
