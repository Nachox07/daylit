// The parts of the color-profile code with no Win32 call, so the tests can run them on any OS: the layout of the
// ENUMTYPEW record Windows Color System reads, and the small file that remembers what Daylit changed for a monitor.
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;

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
    public bool ProfileDone { get; set; }      // Daylit's own profile has been taken off the monitor
    public string? AfterOurs { get; set; }     // what the monitor showed right after that ("" none): a retry to turn per-user off goes on only while it still shows that
    public DateTime? PendingAt { get; set; }   // when a value was last sent and not confirmed (UTC): pending values older than 7 days are dropped
    /// Only in records written by older versions (true: per-user profiles were on before Daylit). `Migrate` turns it into PerUserTurnedOn.
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? PerUserWas { get; set; }
    public string? DefaultWas { get; set; }    // the default profile (file name) before Daylit first set one
    public string? Last { get; set; }          // the profile Daylit installed (read back)
    public string? Pending { get; set; }       // the profile Daylit is writing, not confirmed yet
    public List<string> ProfilesConfirmed { get; set; } = new();   // every profile Daylit has confirmed on this monitor (light and dark mode alternate): each reads as Daylit's
    public List<string> Added { get; set; } = new();   // associations Daylit made
    public int? PresetWas { get; set; }        // the DDC color preset (VCP 0x14) the monitor had before Daylit first sent one (always read, never guessed); kept until a confirmed restore or a confirmed change by the user
    public int? PresetLast { get; set; }       // the preset Daylit installed (read back)
    public List<int> PresetsConfirmed { get; set; } = new();   // every preset Daylit has confirmed on this monitor, for the same reason
    public List<int> PresetPendings { get; set; } = new();   // presets Daylit sent that the monitor has not been seen to show yet (a slow monitor takes a while): each still reads as Daylit's
    public bool HasProfileWork => Last != null || Pending != null || Added.Count > 0 || PerUserTurnedOn;
    public bool HasPresetWork => PresetLast != null || PresetPendings.Count > 0;
    public bool IsEmpty => !HasProfileWork && !HasPresetWork;
    /// An old record (PerUserWas) says per-user profiles were off before Daylit when it is false: Daylit turned them on.
    public void Migrate() { if (PerUserWas == false) PerUserTurnedOn = true; PerUserWas = null; }

    /// Before Daylit sends preset `sending` while the monitor shows `was`: the first change remembers `was` as the original;
    /// the sent value is pending until the monitor is seen to show it. True when it was already pending (an earlier attempt).
    public bool BeforePresetSend(int was, int sending) {
        if (!HasPresetWork) PresetWas = was;
        PendingAt = DateTime.UtcNow;
        bool already = PresetPendings.Contains(sending);
        if (!already) PresetPendings.Add(sending);
        return already;
    }

    /// After the send, with what the monitor shows now (`shown`, null: no answer) and what it showed before (`original`).
    /// Only exactly `sent` is Daylit's. The old value, or no answer, is unknown (a slow monitor), never a refusal: everything stays
    /// pending and is confirmed by a later read. A refusal drops `sent` from the pending list only when it was not already
    /// pending from an earlier attempt, and never touches PresetWas.
    public void AfterPresetSend(bool wrote, int? shown, int sent, int original, bool alreadyPending) {
        if (!wrote) { if (!alreadyPending) PresetPendings.Remove(sent); return; }
        if (shown == sent) { PresetLast = sent; if (!PresetsConfirmed.Contains(sent)) PresetsConfirmed.Add(sent); PresetPendings.Clear(); return; }
        if (shown == null || shown == original) return;   // unknown
        PresetPendings.Remove(sent);                      // it shows something else: that is not Daylit's
    }

    public static readonly TimeSpan PendingLife = TimeSpan.FromDays(7);

    /// A value sent and never seen to show is not kept for ever: after 7 days the pending values are dropped.
    public void ExpirePending(DateTime now) {
        if (PendingAt is not { } at || now - at <= PendingLife) return;
        Pending = null; PresetPendings.Clear(); PendingAt = null;
    }

    /// After a profile write that Windows accepted: what the monitor shows now (`ok`: the read worked) against what it showed
    /// before the write (`old`). Exactly `file` is Daylit's. The old value (a slow monitor) or an unreadable monitor is unknown:
    /// the value stays pending until a later read shows it. Anything else is not Daylit's. Returns true when the record changed.
    public bool AfterProfileWrite(string file, bool ok, string? shown, string? old) {
        if (!ok) return false;
        if (ColorRule.Same(shown, file)) { Last = file; if (!ProfilesConfirmed.Contains(file, StringComparer.OrdinalIgnoreCase)) ProfilesConfirmed.Add(file); Pending = null; return true; }
        if (ColorRule.Same(shown, old)) return false;
        Pending = null;
        return true;
    }

    public ColorUndoRecord Clone() => new() { Name = Name, PerUserTurnedOn = PerUserTurnedOn, DefaultWas = DefaultWas, Last = Last, Pending = Pending, ProfilesConfirmed = [.. ProfilesConfirmed], PresetsConfirmed = [.. PresetsConfirmed], Added = [.. Added],
        PresetWas = PresetWas, PresetLast = PresetLast, PresetPendings = [.. PresetPendings], ProfileDone = ProfileDone, AfterOurs = AfterOurs, PendingAt = PendingAt };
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
    public static string? Run(ColorUndoRecord u, IColorOs os, bool withProfile = true, bool withPreset = true, DateTime? now = null) {
        var r = RunKind(u, os, withProfile, withPreset, now);
        return r.Kind == RestoreKind.Done ? null : r.Why ?? "not put back";
    }

    public static RestoreResult RunKind(ColorUndoRecord u, IColorOs os, bool withProfile = true, bool withPreset = true, DateTime? now = null) {
        RestoreResult? bad = null;
        u.ExpirePending(now ?? DateTime.UtcNow);
        if (withProfile && u.HasProfileWork) {
            var r = Profile(u, os);
            if (r.Kind == RestoreKind.Done) { u.Last = null; u.Pending = null; u.ProfilesConfirmed.Clear(); u.ProfileDone = false; u.AfterOurs = null; } else bad = r;   // done: a retry for the preset alone must not look at it again
        }
        if (withPreset && u.HasPresetWork) {
            var r = Preset(u, os);
            if (r.Kind == RestoreKind.Done) { u.PresetLast = null; u.PresetsConfirmed.Clear(); u.PresetPendings.Clear(); } else bad ??= r;
        }
        return bad ?? new(RestoreKind.Done);
    }

    static RestoreResult Profile(ColorUndoRecord u, IColorOs os) {
        var now = os.CurrentDefault();
        if (!now.Readable) return new(RestoreKind.RetryLater, "could not read the monitor's current profile (the record stays, to be tried again)");
        // A value was sent and not seen to show yet (a slow monitor may still show it): while the monitor shows anything but that value
        // nothing is decided, even when it shows a value Daylit confirmed earlier. The record and the pending value stay and a later
        // read settles it. (A user who later picks exactly the value Daylit asked for is treated as Daylit's: they cannot be told apart.)
        if (u.Pending != null && !ColorRule.Same(now.Name, u.Pending)) return new(RestoreKind.RetryLater, "a profile Daylit sent is not showing yet; kept until a later read decides");
        bool mine = new[] { u.Last, u.Pending }.Concat(u.ProfilesConfirmed).Any(v => ColorRule.RestoreStep(v, now.Name, true) == ColorRule.RestoreStepKind.Restore);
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
            // The call's answer is not trusted alone: Windows has answered "no" while the association was in fact gone (seen on a real PC,
            // with the profile still the user's default). What counts is the list read back: gone is done; still there is the failure.
            bool refused = !os.Disassociate(file);
            if (os.Associated() is not { } left) { problem ??= refused ? new(RestoreKind.Failed, $"Windows would not remove the association with \"{file}\"") : new(RestoreKind.RetryLater, $"Windows did not say whether \"{file}\" is still associated"); continue; }
            if (left.Contains(file, StringComparer.OrdinalIgnoreCase)) problem ??= new(RestoreKind.Failed, refused ? $"Windows would not remove the association with \"{file}\"" : $"\"{file}\" was still associated afterwards");
            else u.Added.Remove(file);
        }
        if (mine && problem == null) {   // Daylit's profile is off the monitor: remember what shows now, to tell a later change by the user from it
            var after = os.CurrentDefault();
            if (after.Readable) { u.ProfileDone = true; u.AfterOurs = after.Name ?? ""; }
        }
        if (u.PerUserTurnedOn) {   // its own record field; the current profile is re-checked on every try
            bool ours = mine || (u.ProfileDone && ColorRule.Same(now.Name, u.AfterOurs));
            if (!ours) u.PerUserTurnedOn = false;   // the user chose their own profile: turning per-user off would hide it, so that part of the record is dropped
            else if (os.PerUserOn() is not bool on) problem ??= new(RestoreKind.RetryLater, "Windows did not say whether per-user profiles are on");
            else if (on && !os.SetPerUser(false)) problem ??= new(RestoreKind.Failed, "Windows would not turn per-user profiles back off");
            else if (on && os.PerUserOn() is not false) problem ??= new(RestoreKind.Failed, "per-user profiles were not off afterwards");
            else u.PerUserTurnedOn = false;
        }
        return problem ?? new(RestoreKind.Done);
    }

    static RestoreResult Preset(ColorUndoRecord u, IColorOs os) {
        if (os.ReadPreset() is not int now) return new(RestoreKind.RetryLater, "the monitor did not answer for its color preset (the record stays, to be tried again)");
        // Same rule as for profiles: while a sent value is unconfirmed and the monitor shows anything else (the original, or an earlier
        // confirmed value of the other mode), nothing is decided. A user who picks exactly a pending value is treated as Daylit's.
        if (u.PresetPendings.Count > 0 && !u.PresetPendings.Contains(now)) return new(RestoreKind.RetryLater, "a preset Daylit sent is not showing yet; kept until a later read decides");
        bool mine = now == u.PresetLast || u.PresetsConfirmed.Contains(now) || u.PresetPendings.Contains(now);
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
            if (d == null) return new(StringComparer.OrdinalIgnoreCase);
            foreach (var r in d.Values) r.Migrate();
            return new(d, StringComparer.OrdinalIgnoreCase);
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

/// Small pure helpers for Quit.
static class QuitHelp {
    /// Label by display identity (`Display.Key`: device path, or adapter and target ids when there is none). The first one wins,
    /// so two displays that share a key can never make Quit throw.
    public static Dictionary<string, string> LabelsByKey(IEnumerable<(string Key, string Label)> items) {
        var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (k, l) in items) d.TryAdd(k, l);
        return d;
    }

    /// True once the one quit deadline has passed (or is reached): nothing new is started after that.
    public static bool Expired(DateTime? by, DateTime now) => by is { } t && t <= now;

    /// The same in milliseconds: the smaller of the wait's own timeout and the time left to the deadline (never negative).
    public static double WaitMs(int ownMs, DateTime by, DateTime now) => Math.Min(ownMs, Math.Max(0, (by - now).TotalMilliseconds));

    /// How long a wait may last: what was asked, but never past the one deadline Quit and the process exit share.
    public static double WaitSeconds(double asked, DateTime? by, DateTime now) =>
        by is { } t ? Math.Min(asked, Math.Max(0, (t - now).TotalSeconds)) : asked;
}
