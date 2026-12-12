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

/// What Daylit changed for one monitor's color profile, so that clearing the choice puts back only that. Kept on disk,
/// so it survives a quit, a crash or a restart.
sealed class ColorUndoRecord {
    public bool PerUserWas { get; set; }       // use-per-user-profiles before Daylit first turned it on
    public string? DefaultWas { get; set; }    // the default profile (file name) before Daylit first set one
    public string? Last { get; set; }          // the profile Daylit set last
    public List<string> Added { get; set; } = new();   // associations Daylit made
    public int? PresetWas { get; set; }        // the DDC color preset (VCP 0x14) the monitor had before Daylit first sent one; null: it could not be read
    public int? PresetLast { get; set; }       // the preset Daylit sent last; null: none to put back
    public bool IsEmpty => Last == null && Added.Count == 0 && PresetLast == null;
    public ColorUndoRecord Clone() => new() { PerUserWas = PerUserWas, DefaultWas = DefaultWas, Last = Last, Added = [.. Added], PresetWas = PresetWas, PresetLast = PresetLast };
}

/// The Windows calls that putting a monitor's colors back needs, so the order of steps can be tested with a fake.
interface IColorOs {
    /// The default profile now (file name); `Readable` false when Windows did not answer.
    (bool Readable, string? Name) CurrentDefault();
    bool PerUserOn();
    bool SetDefault(string file);
    /// The profile files associated with the monitor for this user; null when Windows did not answer.
    List<string>? Associated();
    bool Disassociate(string file);
    bool SetPerUser(bool on);
    /// The monitor's DDC color preset; null when it does not answer.
    int? ReadPreset();
    bool WritePreset(int value);
}

/// Puts back what Daylit changed for one monitor, and only that, deleting nothing the monitor still shows as Daylit's. Every
/// step is read back: a part leaves the record only when Windows (or the monitor) shows the original. The caller deletes
/// the record when this returns null and nothing is left in it (`IsEmpty`); any text means "kept, try again later" (or "refused").
static class ColorRestorer {
    public static string? Run(ColorUndoRecord u, IColorOs os, bool withPreset = true) {
        string? problem = null;
        if (u.Last != null || u.Added.Count > 0) {
            problem = Profile(u, os);
            if (problem == null) u.Last = null;   // the profile part is done: a retry for the preset alone must not look at it again
        }
        if (withPreset && u.PresetLast != null) problem ??= Preset(u, os);
        return problem;
    }

    static string? Profile(ColorUndoRecord u, IColorOs os) {
        var now = os.CurrentDefault();
        if (!now.Readable) return "could not read the monitor's current profile (the record stays, to be tried again)";   // not the same as "no profile": nothing is consumed
        string? problem = null;
        bool mine = ColorRule.RestoreStep(u.Last, now.Name, true) == ColorRule.RestoreStepKind.Restore;
        if (mine && u.PerUserWas && u.DefaultWas != null && !ColorRule.Same(now.Name, u.DefaultWas)) {
            if (!os.SetDefault(u.DefaultWas)) problem = $"Windows would not put back \"{u.DefaultWas}\"";
            else if (!ColorRule.RestoredAs(u.DefaultWas, os.CurrentDefault().Name)) problem = $"Windows did not show \"{u.DefaultWas}\" as the default afterwards";
        }
        foreach (var file in u.Added.ToList()) {
            if (!mine && ColorRule.Same(file, now.Name)) { u.Added.Remove(file); continue; }   // the user's own default now: keep it
            if (!os.Disassociate(file)) { problem ??= $"Windows would not remove the association with \"{file}\""; continue; }
            if (os.Associated() is not { } left) { problem ??= $"Windows did not say whether \"{file}\" is still associated"; continue; }
            if (left.Contains(file, StringComparer.OrdinalIgnoreCase)) problem ??= $"\"{file}\" was still associated afterwards";
            else u.Added.Remove(file);
        }
        if (!u.PerUserWas && mine) {
            if (!os.SetPerUser(false)) problem ??= "Windows would not turn per-user profiles back off";
            else if (os.PerUserOn()) problem ??= "per-user profiles were still on afterwards";
        }
        return problem;
    }

    static string? Preset(ColorUndoRecord u, IColorOs os) {
        if (os.ReadPreset() is not int now) return "the monitor did not answer for its color preset (the record stays, to be tried again)";
        if (now == u.PresetLast && u.PresetWas is int was && was != now) {   // still Daylit's: put the original back
            if (!os.WritePreset(was)) return "the monitor would not take its original color preset back";
            if (os.ReadPreset() != was) return "the monitor did not show its original color preset afterwards";
        }
        u.PresetLast = null;   // put back, or changed by the user since (theirs wins), or nothing was known to put back
        return null;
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
