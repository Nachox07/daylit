// The parts of the color-profile code with no Win32 call, so the tests can run them on any OS: the layout of the
// ENUMTYPEW record Windows Color System reads, and the small file that remembers what Daylit changed for a monitor.
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Daylit;

/// ENUMTYPEW: which profiles to list (here: those associated with one device). The layout must match the Windows
/// header exactly (96 bytes on x64), or Windows reads past the record: `dwAttributes` and `dwResolution` are two
/// numbers each.
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
struct EnumType {
    public uint Size, Version, Fields;
    public string? DeviceName;
    public uint MediaType, Dithering, Resolution0, Resolution1, CmmType, Class, DataColorSpace, ConnectionSpace, Signature,
                Platform, ProfileFlags, Manufacturer, Model, Attributes0, Attributes1, RenderingIntent, Creator, DeviceClass;
}

/// What Daylit changed for one monitor's color profile and preset, so that putting back touches only that. Kept on disk,
/// so it survives a quit, a crash or a restart. `Last` / `PresetLast` are what Daylit installed, as read back after its write
/// (never just what it asked for); `Pending` / `PresetPending` are a write that was started and not yet confirmed, so a crash
/// or a failed save in between cannot make Daylit's own value look like the user's.
sealed class ColorUndoRecord {
    public string? Name { get; set; }          // the monitor's name, for the log when it is not connected
    public bool PerUserTurnedOn { get; set; }  // Daylit turned per-user profiles on, so it turns them off again (checked on its own, whatever the profile shows)
    public string? DefaultWas { get; set; }    // the default profile (file name) before Daylit first set one
    public string? Last { get; set; }          // the profile Daylit installed (read back)
    public string? Pending { get; set; }       // the profile Daylit is writing, not confirmed yet
    public List<string> Added { get; set; } = new();   // associations Daylit made
    public int? PresetWas { get; set; }        // the DDC color preset (VCP 0x14) the monitor had before Daylit first sent one (always read, never guessed)
    public int? PresetLast { get; set; }       // the preset Daylit installed (read back)
    public int? PresetPending { get; set; }    // the preset Daylit is sending, not confirmed yet
    public bool HasProfileWork => Last != null || Pending != null || Added.Count > 0 || PerUserTurnedOn;
    public bool HasPresetWork => PresetLast != null || PresetPending != null;
    public bool IsEmpty => !HasProfileWork && !HasPresetWork;
    public ColorUndoRecord Clone() => new() { Name = Name, PerUserTurnedOn = PerUserTurnedOn, DefaultWas = DefaultWas, Last = Last, Pending = Pending, Added = [.. Added],
        PresetWas = PresetWas, PresetLast = PresetLast, PresetPending = PresetPending };
}

/// One lock per key (a monitor's device path), so a slow monitor never holds up another.
sealed class KeyedLocks {
    readonly Dictionary<string, object> locks = new(StringComparer.OrdinalIgnoreCase);
    public object For(string key) { lock (locks) { if (!locks.TryGetValue(key, out var o)) locks[key] = o = new object(); return o; } }
}

/// The Windows calls that putting a monitor's colors back needs, so the order of steps can be tested with a fake.
interface IColorOs {
    /// The default profile now (file name); `Readable` false when Windows did not answer (or answered in a way that cannot be
    /// told from "no answer"): that is never taken for a change made by the user.
    (bool Readable, string? Name) CurrentDefault();
    /// Whether per-user profiles are on for the monitor; null when Windows did not answer.
    bool? PerUserOn();
    bool SetDefault(string file);
    /// The profile files associated with the monitor for this user; null when Windows did not answer.
    List<string>? Associated();
    bool Disassociate(string file);
    bool SetPerUser(bool on);
    /// The monitor's DDC color preset; null when it does not answer.
    int? ReadPreset();
    bool WritePreset(int value);
}

enum RestoreKind { Done, RetryLater, Failed }
sealed record RestoreResult(RestoreKind Kind, string? Why = null);

/// Puts back what Daylit changed for one monitor, and only that. The profile part, the per-user switch and the preset part are
/// independent: one failing never stops, or is mistaken for, another. A part leaves the record only when it is done: the original
/// was read back, or a SUCCESSFUL read showed something that is not what Daylit installed (the user's own change, which wins).
/// A failed or unclear read, or a refused step, keeps the record to be tried again, and a refused put-back of the original
/// leaves Daylit's own profile and associations in place, so the next try still recognises it. `u` is changed to what is left;
/// the caller deletes the record when `u.IsEmpty` and the result is Done.
static class ColorRestorer {
    public static string? Run(ColorUndoRecord u, IColorOs os, bool withProfile = true, bool withPreset = true) {
        var r = RunKind(u, os, withProfile, withPreset);
        return r.Kind == RestoreKind.Done ? null : r.Why ?? "not put back";
    }

    public static RestoreResult RunKind(ColorUndoRecord u, IColorOs os, bool withProfile = true, bool withPreset = true) {
        RestoreResult? bad = null;
        if (withProfile && u.HasProfileWork) {
            var r = Profile(u, os);
            if (r.Kind == RestoreKind.Done) { u.Last = null; u.Pending = null; } else bad = r;   // done: a retry for the preset alone must not look at it again
        }
        if (withPreset && u.HasPresetWork) {
            var r = Preset(u, os);
            if (r.Kind == RestoreKind.Done) { u.PresetLast = null; u.PresetPending = null; } else bad ??= r;
        }
        return bad ?? new(RestoreKind.Done);
    }

    static RestoreResult Profile(ColorUndoRecord u, IColorOs os) {
        var now = os.CurrentDefault();
        if (!now.Readable) return new(RestoreKind.RetryLater, "could not read the monitor's current profile (the record stays, to be tried again)");
        bool mine = ColorRule.RestoreStep(u.Last, now.Name, true) == ColorRule.RestoreStepKind.Restore
                 || ColorRule.RestoreStep(u.Pending, now.Name, true) == ColorRule.RestoreStepKind.Restore;
        RestoreResult? problem = null;
        // With per-user profiles off before, turning them off again (below) brings the original back; nothing is written into the user scope.
        if (mine && !u.PerUserTurnedOn && u.DefaultWas != null && !ColorRule.Same(now.Name, u.DefaultWas)) {
            // A refused put-back stops here: Daylit's profile stays the default and associated, so the next try still sees it as Daylit's.
            if (!os.SetDefault(u.DefaultWas)) return new(RestoreKind.Failed, $"Windows would not put back \"{u.DefaultWas}\"");
            var back = os.CurrentDefault();
            if (!back.Readable) return new(RestoreKind.RetryLater, "could not read the monitor's profile after putting the original back");
            if (!ColorRule.RestoredAs(u.DefaultWas, back.Name)) return new(RestoreKind.Failed, $"Windows did not show \"{u.DefaultWas}\" as the default afterwards");
        }
        foreach (var file in u.Added.ToList()) {
            if (!mine && ColorRule.Same(file, now.Name)) { u.Added.Remove(file); continue; }   // the user's own default now: keep it
            if (os.Associated() is not { } before) { problem ??= new(RestoreKind.RetryLater, $"Windows did not say whether \"{file}\" is associated"); continue; }
            if (!before.Contains(file, StringComparer.OrdinalIgnoreCase)) { u.Added.Remove(file); continue; }   // already absent is as good as removed
            if (!os.Disassociate(file)) { problem ??= new(RestoreKind.Failed, $"Windows would not remove the association with \"{file}\""); continue; }
            if (os.Associated() is not { } left) { problem ??= new(RestoreKind.RetryLater, $"Windows did not say whether \"{file}\" is still associated"); continue; }
            if (left.Contains(file, StringComparer.OrdinalIgnoreCase)) problem ??= new(RestoreKind.Failed, $"\"{file}\" was still associated afterwards");
            else u.Added.Remove(file);
        }
        if (u.PerUserTurnedOn) {   // its own record field: never decided from what the profile shows
            if (os.PerUserOn() is not bool on) problem ??= new(RestoreKind.RetryLater, "Windows did not say whether per-user profiles are on");
            else if (on && !os.SetPerUser(false)) problem ??= new(RestoreKind.Failed, "Windows would not turn per-user profiles back off");
            else if (on && os.PerUserOn() is not false) problem ??= new(RestoreKind.Failed, "per-user profiles were not off afterwards");
            else u.PerUserTurnedOn = false;
        }
        return problem ?? new(RestoreKind.Done);
    }

    static RestoreResult Preset(ColorUndoRecord u, IColorOs os) {
        if (os.ReadPreset() is not int now) return new(RestoreKind.RetryLater, "the monitor did not answer for its color preset (the record stays, to be tried again)");
        bool mine = now == u.PresetLast || now == u.PresetPending;
        if (mine && u.PresetWas is int was && was != now) {   // still what Daylit installed: put the original back
            if (!os.WritePreset(was)) return new(RestoreKind.Failed, "the monitor would not take its original color preset back");
            if (os.ReadPreset() is not int back) return new(RestoreKind.RetryLater, "the monitor did not answer after taking its original color preset back");
            if (back != was) return new(RestoreKind.Failed, "the monitor did not show its original color preset afterwards");
        }
        return new(RestoreKind.Done);   // put back, or changed by the user since (theirs wins), or nothing was known to put back
    }
}

static class ColorUndoStore {
    public static readonly string PathName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", "color-undo.json");

    /// The records by monitor device path; empty when there is no file or it cannot be read.
    public static Dictionary<string, ColorUndoRecord> Load(string path) {
        try {
            if (!File.Exists(path)) return new(StringComparer.OrdinalIgnoreCase);
            var d = JsonSerializer.Deserialize<Dictionary<string, ColorUndoRecord>>(File.ReadAllText(path));
            return d == null ? new(StringComparer.OrdinalIgnoreCase) : new(d, StringComparer.OrdinalIgnoreCase);
        } catch { return new(StringComparer.OrdinalIgnoreCase); }
    }

    /// Writes the records; the file is removed when there are none. False when it could not be written.
    public static bool Save(string path, Dictionary<string, ColorUndoRecord> records) {
        try {
            if (records.Count == 0) { if (File.Exists(path)) File.Delete(path); return true; }
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var tmp = path + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(records, new JsonSerializerOptions { WriteIndented = true }));
            File.Move(tmp, path, overwrite: true);
            return true;
        } catch { return false; }
    }
}
