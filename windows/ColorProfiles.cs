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
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsSetUsePerUserProfiles(string device, uint deviceClass, bool use);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsAssociateColorProfileWithDevice(int scope, string profile, string device);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsSetDefaultColorProfile(int scope, string device, int type, int subType, uint id, string profile);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsGetDefaultColorProfileSize(int scope, string device, int type, int subType, uint id, out uint bytes);
    [DllImport("mscms", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool WcsGetDefaultColorProfile(int scope, string device, int type, int subType, uint id, uint bytes, StringBuilder profile);

    const int ScopeSystem = 0, ScopeUser = 1;           // WCS_PROFILE_MANAGEMENT_SCOPE
    const int TypeIcc = 0;                              // CPT_ICC
    const int SubRgbWorkingSpace = 5, SubPerceptual = 0; // CPST_RGB_WORKING_SPACE, CPST_PERCEPTUAL
    const uint ClassMonitor = 0x6D6E7472;               // 'mntr'

    static string ColorDirectory() {
        uint bytes = 520;
        var sb = new StringBuilder(260);
        return GetColorDirectoryW(null, sb, ref bytes) ? sb.ToString() : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "spool", "drivers", "color");
    }

    /// The monitor's registry key, which Windows Color System uses as its device name.
    static string? DeviceKey(string gdi) {
        var dd = new DisplayDevice { Cb = Marshal.SizeOf<DisplayDevice>() };
        return EnumDisplayDevicesW(gdi, 0, ref dd, 0) && dd.DeviceKey != "" ? dd.DeviceKey : null;
    }

    static bool IsDisplayProfile(string file) {
        try {
            var header = new byte[40];
            using var s = File.OpenRead(file);
            return s.Read(header, 0, 40) == 40 && ColorRule.IsDisplayProfile(header);
        } catch { return false; }
    }

    /// The display profiles in the Windows color folder, by file name. Profiles for printers, scanners and other
    /// devices are left out.
    public static string[] Names() {
        if (FixedNames != null) return FixedNames;
        try {
            var dir = ColorDirectory();
            return Directory.EnumerateFiles(dir).Where(f => f.EndsWith(".icm", StringComparison.OrdinalIgnoreCase) || f.EndsWith(".icc", StringComparison.OrdinalIgnoreCase))
                .Where(IsDisplayProfile).Select(f => Path.GetFileName(f)!).OrderBy(n => n, StringComparer.OrdinalIgnoreCase).ToArray();
        } catch { return []; }
    }

    /// The profile the monitor uses now for this user (file name); null when it cannot be read.
    public static string? Current(Display d) {
        if (DeviceKey(d.Gdi) is not string key) return null;
        foreach (int scope in new[] { ScopeUser, ScopeSystem })
            foreach (int sub in new[] { SubRgbWorkingSpace, SubPerceptual }) {
                if (!WcsGetDefaultColorProfileSize(scope, key, TypeIcc, sub, 0, out uint bytes) || bytes <= 2) continue;
                var sb = new StringBuilder((int)bytes / 2 + 1);
                if (WcsGetDefaultColorProfile(scope, key, TypeIcc, sub, 0, bytes, sb) && sb.Length > 0) return Path.GetFileName(sb.ToString());
            }
        return null;
    }

    /// Makes `file` this monitor's profile for the current user. Null on success, else why not.
    public static string? Set(Display d, string file) {
        var full = Path.Combine(ColorDirectory(), file);
        if (!File.Exists(full)) return $"profile \"{file}\" is not installed";
        if (DeviceKey(d.Gdi) is not string key) return "no device key for this monitor";
        InstallColorProfileW(null, full);   // already in the color folder: this registers it, a second time changes nothing
        WcsSetUsePerUserProfiles(key, ClassMonitor, true);
        if (!WcsAssociateColorProfileWithDevice(ScopeUser, file, key)) return $"Windows refused the association (error {Marshal.GetLastWin32Error()})";
        if (!WcsSetDefaultColorProfile(ScopeUser, key, TypeIcc, SubRgbWorkingSpace, 0, file)) return $"Windows refused it as the default (error {Marshal.GetLastWin32Error()})";
        return null;
    }
}

/// DDC color presets (VCP 0x14). Only the values a monitor lists in its capabilities are offered.
static class ColorPresets {
    /// Snapshots show these presets for every monitor.
    public static int[]? Fixed;
    static readonly Dictionary<string, int[]> cache = new();

    /// The presets the monitor lists, read once per run (a capabilities request takes a second or more and holds the
    /// DDC lock), so call it off the UI thread. Empty with HDR on (the monitor ignores DDC then), when it does not
    /// answer, or when it lists none.
    public static int[] For(Display d) {
        if (Fixed != null) return Fixed;
        if (d.Hdr) return [];
        lock (cache) if (cache.TryGetValue(d.Key, out var known)) return known;
        string? caps;
        try { caps = Ddc.Capabilities(d.Gdi); } catch { caps = null; }
        if (caps == null) return [];   // no answer: not remembered, the next Settings window asks again
        var found = ColorRule.PresetsFromCapabilities(caps);
        lock (cache) cache[d.Key] = found;
        return found;
    }
}
