// Color profiles per monitor (Windows Color System, the user's own association) and DDC color presets
// (VCP 0x14, only those a monitor lists in its capabilities). The macOS twin has profiles only: m1ddc cannot
// read capabilities or write that code.
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Daylit;

static class ColorProfiles {
    /// Snapshots show these names instead of whatever this PC has installed.
    public static string[]? FixedNames;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DisplayDevice {
        public int Cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }
    /// ENUMTYPEW: which profiles to list (here: those associated with one device).
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct EnumType {
        public uint Size, Version, Fields;
        public string? DeviceName;
        public uint MediaType, Dithering, Resolution0, Resolution1, CmmType, Class, DataColorSpace, ConnectionSpace, Signature,
                    Platform, ProfileFlags, Manufacturer, Model, Attributes, RenderingIntent, Creator, DeviceClass;
    }
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string? device, uint index, ref DisplayDevice dd, uint flags);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool GetColorDirectoryW(string? machine, StringBuilder buffer, ref uint bytes);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool InstallColorProfileW(string? machine, string profile);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsGetUsePerUserProfiles(string device, uint deviceClass, [MarshalAs(UnmanagedType.Bool)] out bool use);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsSetUsePerUserProfiles(string device, uint deviceClass, [MarshalAs(UnmanagedType.Bool)] bool use);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsAssociateColorProfileWithDevice(int scope, string profile, string device);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsDisassociateColorProfileFromDevice(int scope, string profile, string device);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsSetDefaultColorProfile(int scope, string device, int type, int subType, uint id, string profile);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsGetDefaultColorProfileSize(int scope, string device, int type, int subType, uint id, out uint bytes);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsGetDefaultColorProfile(int scope, string device, int type, int subType, uint id, uint bytes, StringBuilder profile);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsEnumColorProfilesSize(int scope, ref EnumType record, out uint bytes);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsEnumColorProfiles(int scope, ref EnumType record, byte[] buffer, uint bytes, out uint count);

    const int ScopeSystem = 0, ScopeUser = 1;   // WCS_PROFILE_MANAGEMENT_SCOPE
    const int TypeIcc = 0;                      // CPT_ICC
    const int SubNone = 4;                      // CPST_NONE: the subtype of a device's default ICC profile
    const uint ClassMonitor = 0x6D6E7472;       // 'mntr'
    const uint EnumVersion = 0x0300, EnumDeviceName = 1;   // ENUM_TYPE_VERSION, ET_DEVICENAME

    static string ColorDirectory() {
        uint bytes = 520;
        var sb = new StringBuilder(260);
        return GetColorDirectoryW(null, sb, ref bytes) ? sb.ToString() : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "spool", "drivers", "color");
    }

    /// The monitor's registry key, which Windows Color System uses as its device name. Found by the monitor's device
    /// path (not its screen name, which two mirrored monitors share); null when the path is unknown or not found.
    static string? DeviceKey(Display d) {
        if (d.DevicePath == "") return null;
        for (uint i = 0; i < 16; i++) {
            var dd = new DisplayDevice { Cb = Marshal.SizeOf<DisplayDevice>() };
            if (!EnumDisplayDevicesW(d.Gdi, i, ref dd, 1 /* EDD_GET_DEVICE_INTERFACE_NAME */)) break;
            if (string.Equals(dd.DeviceID, d.DevicePath, StringComparison.OrdinalIgnoreCase) && dd.DeviceKey != "") return dd.DeviceKey;
        }
        return null;
    }

    static bool IsDisplayProfile(string file) {
        try {
            var header = new byte[40];
            using var s = File.OpenRead(file);
            return s.Read(header, 0, 40) == 40 && ColorRule.IsDisplayProfile(header);
        } catch { return false; }
    }

    /// The RGB display profiles in the Windows color folder, by file name. Reads every file: scan once per use, off the
    /// UI thread.
    public static string[] Names() {
        if (FixedNames != null) return FixedNames;
        try {
            var dir = ColorDirectory();
            return Directory.EnumerateFiles(dir).Where(f => f.EndsWith(".icm", StringComparison.OrdinalIgnoreCase) || f.EndsWith(".icc", StringComparison.OrdinalIgnoreCase))
                .Where(IsDisplayProfile).Select(f => Path.GetFileName(f)!).OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToArray();
        } catch { return []; }
    }

    /// The profile the monitor uses now for this user (file name); null when it cannot be read.
    public static string? Current(Display d) => DeviceKey(d) is string key ? CurrentOf(key) : null;

    static string? CurrentOf(string key) {
        foreach (int scope in new[] { ScopeUser, ScopeSystem }) {
            if (!WcsGetDefaultColorProfileSize(scope, key, TypeIcc, SubNone, 0, out uint bytes) || bytes <= 2) continue;
            var sb = new StringBuilder((int)bytes / 2 + 1);
            if (WcsGetDefaultColorProfile(scope, key, TypeIcc, SubNone, 0, bytes, sb) && sb.Length > 0) return Path.GetFileName(sb.ToString());
        }
        return null;
    }

    /// The profile files associated with the device for this user.
    static List<string>? Associated(string key) {
        var rec = new EnumType { Version = EnumVersion, Fields = EnumDeviceName, DeviceName = key };
        rec.Size = (uint)Marshal.SizeOf<EnumType>();
        if (!WcsEnumColorProfilesSize(ScopeUser, ref rec, out uint bytes)) return null;
        if (bytes <= 2) return [];
        var buf = new byte[bytes];
        if (!WcsEnumColorProfiles(ScopeUser, ref rec, buf, bytes, out _)) return null;
        return Encoding.Unicode.GetString(buf).Split('\0', StringSplitOptions.RemoveEmptyEntries).Select(Path.GetFileName).Select(n => n!).ToList();
    }

    /// What Daylit changed for a monitor, so that a failed change and a cleared choice put back only that.
    sealed class Undo {
        public bool PerUserWas;                      // use-per-user-profiles before Daylit first turned it on
        public string? DefaultWas;                   // the default profile before Daylit first set one
        public readonly HashSet<string> Added = new(StringComparer.OrdinalIgnoreCase);   // associations Daylit made
    }
    static readonly Dictionary<string, Undo> undo = new();

    /// Makes `file` this monitor's profile for the current user. Null on success, else why not. A step that fails puts
    /// back what this call already changed (the per-user mode it turned on, the association it added), so a refused
    /// profile leaves nothing behind.
    public static string? Set(Display d, string file) {
        var full = Path.Combine(ColorDirectory(), file);
        if (!File.Exists(full)) return $"profile \"{file}\" is not installed";
        if (DeviceKey(d) is not string key) return "no device key for this monitor";
        InstallColorProfileW(null, full);   // already in the color folder: this registers it, a second time changes nothing
        if (!WcsGetUsePerUserProfiles(key, ClassMonitor, out bool perUserWas)) perUserWas = false;
        var defaultWas = CurrentOf(key);
        bool perUserTurnedOn = false, associated = false;
        void Rollback() {
            if (associated) WcsDisassociateColorProfileFromDevice(ScopeUser, file, key);
            if (perUserTurnedOn) WcsSetUsePerUserProfiles(key, ClassMonitor, false);
        }
        if (!perUserWas) {
            if (!WcsSetUsePerUserProfiles(key, ClassMonitor, true)) return $"Windows refused per-user profiles (error {Marshal.GetLastWin32Error()})";
            perUserTurnedOn = true;
        }
        if (Associated(key) is not { } already) { Rollback(); return "could not list the profiles of this monitor"; }
        if (!already.Contains(file, StringComparer.OrdinalIgnoreCase)) {
            if (!WcsAssociateColorProfileWithDevice(ScopeUser, file, key)) { int e = Marshal.GetLastWin32Error(); Rollback(); return $"Windows refused the association (error {e})"; }
            associated = true;
        }
        if (!WcsSetDefaultColorProfile(ScopeUser, key, TypeIcc, SubNone, 0, file)) { int e = Marshal.GetLastWin32Error(); Rollback(); return $"Windows refused it as the default (error {e})"; }
        lock (undo) {
            if (!undo.TryGetValue(key, out var u)) undo[key] = u = new Undo { PerUserWas = perUserWas, DefaultWas = defaultWas };
            if (associated) u.Added.Add(file);
        }
        return null;
    }

    /// True while Daylit has changed any monitor's profile and not put it back (a cheap check before asking which one).
    public static bool AnyChanges { get { lock (undo) return undo.Count > 0; } }

    /// True when Daylit has changed this monitor's profile and not put it back.
    public static bool HasChanges(Display d) => DeviceKey(d) is string key && Has(key);
    static bool Has(string key) { lock (undo) return undo.ContainsKey(key); }

    /// Puts back what Daylit changed for this monitor: removes the associations it added, restores the default profile it
    /// found and the per-user mode it found. Nothing else is touched. Null on success, else why not.
    public static string? Restore(Display d) {
        if (DeviceKey(d) is not string key) return "no device key for this monitor";
        Undo? u;
        lock (undo) undo.TryGetValue(key, out u);
        if (u == null) return null;
        string? problem = null;
        if (u.DefaultWas != null && !string.Equals(CurrentOf(key), u.DefaultWas, StringComparison.OrdinalIgnoreCase)
            && !WcsSetDefaultColorProfile(ScopeUser, key, TypeIcc, SubNone, 0, u.DefaultWas)) problem = $"Windows would not put back \"{u.DefaultWas}\"";
        foreach (var file in u.Added.ToList())
            if (WcsDisassociateColorProfileFromDevice(ScopeUser, file, key)) u.Added.Remove(file);
            else problem ??= $"Windows would not remove the association with \"{file}\"";
        if (!u.PerUserWas && !WcsSetUsePerUserProfiles(key, ClassMonitor, false)) problem ??= "Windows would not turn per-user profiles back off";
        if (problem == null) lock (undo) undo.Remove(key);
        return problem;
    }
}

/// DDC color presets (VCP 0x14). Only the values a monitor lists in its capabilities are offered, and only those are sent.
static class ColorPresets {
    /// Snapshots show these presets for every monitor.
    public static int[]? Fixed;
    static readonly Dictionary<string, List<int>> cache = new();

    /// The presets the monitor lists, read once per run and monitor (a capabilities request takes seconds and holds the
    /// DDC lock), so call it off the UI thread. null when the monitor did not answer or its answer cannot be read:
    /// nothing is offered or sent then, and the next call asks again. Empty with HDR on (the monitor ignores DDC then) or
    /// when it lists none.
    public static List<int>? For(Display d) {
        if (Fixed != null) return Fixed.ToList();
        if (d.Hdr || d.SharedGdi) return [];
        lock (cache) if (cache.TryGetValue(d.Key, out var known)) return known;
        string? caps;
        try { caps = Ddc.Capabilities(d.Key); } catch { caps = null; }
        if (caps == null || ColorRule.PresetsFromCapabilities(caps) is not { } found) return null;
        lock (cache) cache[d.Key] = found;
        return found;
    }
}
