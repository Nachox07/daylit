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
    public ColorUndoRecord Clone() => new() { PerUserWas = PerUserWas, DefaultWas = DefaultWas, Last = Last, Added = [.. Added] };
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
