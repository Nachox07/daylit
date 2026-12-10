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

    /// The default profile of the device: the user's own while per-user profiles are on for it, else the system's (what
    /// every program sees then).
    static string? CurrentOf(string key) {
        bool perUser = WcsGetUsePerUserProfiles(key, ClassMonitor, out bool on) && on;
        foreach (int scope in perUser ? new[] { ScopeUser, ScopeSystem } : new[] { ScopeSystem }) {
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

    // What Daylit changed, by monitor device path, kept on disk (ColorUndoStore) so a quit, a crash or a restart does not
    // lose it: clearing the choice later still puts back only what Daylit changed.
    static Dictionary<string, ColorUndoRecord>? records;
    static Dictionary<string, ColorUndoRecord> Records { get { lock (typeof(ColorProfiles)) return records ??= ColorUndoStore.Load(ColorUndoStore.PathName); } }
    static void Save() { lock (typeof(ColorProfiles)) ColorUndoStore.Save(ColorUndoStore.PathName, Records); }

    /// Makes `file` this monitor's profile for the current user. Null on success, else why not. What Daylit is about to change
    /// is written to the undo file first, and nothing is written to Windows when that fails. A step that fails puts back what
    /// this call already changed (the per-user mode it turned on, the association it added, the record), so a refused profile
    /// leaves nothing behind.
    public static string? Set(Display d, string file) {
        var full = Path.Combine(ColorDirectory(), file);
        if (!File.Exists(full)) return $"profile \"{file}\" is not installed";
        if (DeviceKey(d) is not string key) return "no device key for this monitor";
        InstallColorProfileW(null, full);   // already in the color folder: this registers it, a second time changes nothing
        if (!WcsGetUsePerUserProfiles(key, ClassMonitor, out bool perUserWas)) perUserWas = false;
        var defaultWas = CurrentOf(key);
        if (Associated(key) is not { } already) return "could not list the profiles of this monitor";
        bool willAssociate = !already.Contains(file, StringComparer.OrdinalIgnoreCase);

        ColorUndoRecord? previous;
        lock (typeof(ColorProfiles)) {
            Records.TryGetValue(d.DevicePath, out previous);
            var next = previous?.Clone() ?? new ColorUndoRecord { PerUserWas = perUserWas, DefaultWas = defaultWas };
            next.Last = file;
            if (willAssociate && !next.Added.Contains(file, StringComparer.OrdinalIgnoreCase)) next.Added.Add(file);
            Records[d.DevicePath] = next;
            if (!ColorUndoStore.Save(ColorUndoStore.PathName, Records)) {   // no record, no write
                if (previous != null) Records[d.DevicePath] = previous; else Records.Remove(d.DevicePath);
                return "could not save what Daylit is about to change, so nothing was changed";
            }
        }
        bool perUserTurnedOn = false, associated = false;
        string? Fail(string why) {
            if (associated) WcsDisassociateColorProfileFromDevice(ScopeUser, file, key);
            if (perUserTurnedOn) WcsSetUsePerUserProfiles(key, ClassMonitor, false);
            lock (typeof(ColorProfiles)) {
                if (previous != null) Records[d.DevicePath] = previous; else Records.Remove(d.DevicePath);
                ColorUndoStore.Save(ColorUndoStore.PathName, Records);
            }
            return why;
        }
        if (!perUserWas) {
            if (!WcsSetUsePerUserProfiles(key, ClassMonitor, true)) return Fail($"Windows refused per-user profiles (error {Marshal.GetLastWin32Error()})");
            perUserTurnedOn = true;
        }
        if (willAssociate) {
            if (!WcsAssociateColorProfileWithDevice(ScopeUser, file, key)) return Fail($"Windows refused the association (error {Marshal.GetLastWin32Error()})");
            associated = true;
        }
        if (!WcsSetDefaultColorProfile(ScopeUser, key, TypeIcc, SubNone, 0, file)) return Fail($"Windows refused it as the default (error {Marshal.GetLastWin32Error()})");
        return null;
    }

    /// True while Daylit has changed any monitor's profile and not put it back (a cheap check before asking which one).
    public static bool AnyChanges { get { lock (typeof(ColorProfiles)) return Records.Count > 0; } }

    /// True when Daylit has changed this monitor's profile and not put it back.
    public static bool HasChanges(Display d) { lock (typeof(ColorProfiles)) return d.DevicePath != "" && Records.ContainsKey(d.DevicePath); }

    /// Puts back what Daylit changed for this monitor, and only that:
    ///  - the profile Daylit set is replaced by the default it found, but only while it is still the default (a profile
    ///    picked by hand since stays), and only when per-user profiles were already on (when they were off, Daylit's own
    ///    turning them on is undone below, which brings the system default back; nothing is written into the user scope);
    ///  - the associations Daylit added are removed, except one the user has since made the default;
    ///  - per-user profiles go back off when Daylit turned them on and the default is not a hand pick.
    /// Null on success, else why not. The record stays until everything it holds is put back.
    public static string? Restore(Display d) {
        if (DeviceKey(d) is not string key) return "no device key for this monitor";
        ColorUndoRecord? u;
        lock (typeof(ColorProfiles)) Records.TryGetValue(d.DevicePath, out u);
        if (u == null) return null;
        string? problem = null;
        var current = CurrentOf(key);
        if (current == null) return "could not read the monitor's current profile (the record stays, to be tried again)";   // not the same as "no profile": nothing is consumed
        bool mine = ColorRule.ShouldRestore(u.Last, current);
        if (mine && u.PerUserWas && u.DefaultWas != null && !ColorRule.Same(current, u.DefaultWas)
            && !WcsSetDefaultColorProfile(ScopeUser, key, TypeIcc, SubNone, 0, u.DefaultWas)) problem = $"Windows would not put back \"{u.DefaultWas}\"";
        foreach (var file in u.Added.ToList()) {
            if (!mine && ColorRule.Same(file, current)) { u.Added.Remove(file); continue; }   // the user's own default now: keep it
            if (WcsDisassociateColorProfileFromDevice(ScopeUser, file, key)) u.Added.Remove(file);
            else problem ??= $"Windows would not remove the association with \"{file}\"";
        }
        if (!u.PerUserWas && mine && !WcsSetUsePerUserProfiles(key, ClassMonitor, false)) problem ??= "Windows would not turn per-user profiles back off";
        if (problem == null) lock (typeof(ColorProfiles)) Records.Remove(d.DevicePath);
        Save();
        return problem;
    }
}

/// DDC color presets (VCP 0x14). Only the values a monitor lists in its capabilities are offered, and only those are sent.
static class ColorPresets {
    /// Snapshots show these presets for every monitor.
    public static int[]? Fixed;
    static readonly Dictionary<string, List<int>> cache = new();
    static readonly Dictionary<string, DateTime> failed = new();
    static readonly TimeSpan retryAfter = TimeSpan.FromMinutes(5);

    /// The presets the monitor lists, read once per run and monitor (a capabilities request takes seconds and holds the
    /// DDC lock), so call it off the UI thread. null when the monitor did not answer or its answer cannot be read:
    /// nothing is offered or sent then, and it is asked again after 5 minutes. Empty with HDR on (the monitor ignores DDC then) or
    /// when it lists none.
    public static List<int>? For(Display d) {
        if (Fixed != null) return Fixed.ToList();
        if (d.Hdr || d.SharedGdi) return [];
        lock (cache) {
            if (cache.TryGetValue(d.Key, out var known)) return known;
            if (failed.TryGetValue(d.Key, out var at) && DateTime.UtcNow - at < retryAfter) return null;   // a request that failed is not repeated at every Settings window
        }
        string? caps;
        try { caps = Ddc.CapabilitiesString(d.Key); } catch { caps = null; }
        if (caps == null || ColorRule.PresetsFromCapabilities(caps) is not { } found) { lock (cache) failed[d.Key] = DateTime.UtcNow; return null; }
        lock (cache) cache[d.Key] = found;
        return found;
    }
}
