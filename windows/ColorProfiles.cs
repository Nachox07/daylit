// Color profiles per monitor (Windows Color System, the user's own association) and DDC color presets
// (VCP 0x14, only those a monitor lists in its capabilities). The macOS twin has profiles only: m1ddc cannot
// read capabilities or write that code.
using System.IO;
using System.Threading;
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
    public static string? Current(Display d) => DeviceKey(d) is string key ? ReadDefault(key).Name : null;

    internal static string? CurrentOf(string key) => ReadDefault(key).Name;

    const int ErrorFileNotFound = 2, ErrorNotFound = 1168;

    /// The default profile of the device: the user's own while per-user profiles are on for it, else the system's (what
    /// every program sees then). `Ok` is false when a call failed in a way that is not "there is none here": that is not
    /// the same as no profile, and the restore never takes it for a change by the user. `Name` is null with `Ok` when
    /// no scope has a default.
    internal static (bool Ok, string? Name) ReadDefault(string key) {
        if (!WcsGetUsePerUserProfiles(key, ClassMonitor, out bool on)) return (false, null);
        foreach (int scope in on ? new[] { ScopeUser, ScopeSystem } : new[] { ScopeSystem }) {
            if (!WcsGetDefaultColorProfileSize(scope, key, TypeIcc, SubNone, 0, out uint bytes)) {
                int err = Marshal.GetLastWin32Error();
                if (err is ErrorFileNotFound or ErrorNotFound) continue;   // none in this scope
                return (false, null);
            }
            if (bytes <= 2) continue;
            var sb = new StringBuilder((int)bytes / 2 + 1);
            if (!WcsGetDefaultColorProfile(scope, key, TypeIcc, SubNone, 0, bytes, sb)) return (false, null);
            if (sb.Length > 0) return (true, Path.GetFileName(sb.ToString()));
        }
        return (true, null);
    }

    /// The profile files associated with the device for this user.
    internal static List<string>? Associated(string key) {
        var rec = new EnumType { Version = EnumVersion, Fields = EnumDeviceName, DeviceName = key };
        rec.Size = (uint)Marshal.SizeOf<EnumType>();
        if (!WcsEnumColorProfilesSize(ScopeUser, ref rec, out uint bytes)) return null;
        if (bytes <= 2) return [];
        var buf = new byte[bytes];
        if (!WcsEnumColorProfiles(ScopeUser, ref rec, buf, bytes, out _)) return null;
        return Encoding.Unicode.GetString(buf).Split('\0', StringSplitOptions.RemoveEmptyEntries).Select(Path.GetFileName).Select(n => n!).ToList();
    }

    // What Daylit changed, by monitor device path, kept on disk (ColorUndoStore) so a quit, a crash or a restart does not
    // lose it: clearing the choice later still puts back only what Daylit changed. `recLock` guards the dictionary and the
    // file; each monitor has its own lock (`LockFor`) for the steps that read, write and record together.
    static Dictionary<string, ColorUndoRecord>? records;
    static readonly object recLock = new();
    static Dictionary<string, ColorUndoRecord> Records { get { lock (recLock) return records ??= ColorUndoStore.Load(ColorUndoStore.PathName); } }
    static bool Save() { lock (recLock) return ColorUndoStore.Save(ColorUndoStore.PathName, Records); }
    /// A copy of the monitor's record, or null; `known` is false when the record lock could not be had within `ms`.
    static ColorUndoRecord? Peek(Display d, out bool known, int ms = 2000) {
        known = false;
        if (d.DevicePath == "" || !Monitor.TryEnter(recLock, ms)) return null;
        try { known = true; return Records.TryGetValue(d.DevicePath, out var r) ? r.Clone() : null; } finally { Monitor.Exit(recLock); }
    }
    /// Keeps `r` as the monitor's record (removed when nothing is left in it) and saves; false when it could not be saved.
    static bool Keep(Display d, ColorUndoRecord r) { lock (recLock) { if (r.IsEmpty) Records.Remove(d.DevicePath); else Records[d.DevicePath] = r; return ColorUndoStore.Save(ColorUndoStore.PathName, Records); } }

    static readonly KeyedLocks monitorLocks = new();
    /// Held while this monitor's profile or preset is being written or put back, from reading what is there to saving the
    /// record. Quit takes it too (after `Closing`), so a write that got in first has saved its record before Quit looks.
    public static object LockFor(Display d) => monitorLocks.For(d.DevicePath != "" ? d.DevicePath : d.Key);
    /// Set by Quit before it puts colors back: nothing is written after that.
    public static volatile bool Closing;

    /// Makes `file` this monitor's profile for the current user. Null on success, else why not. Every read it needs for
    /// the record (per-user switch, current default, associations) must succeed first, or nothing is changed. What Daylit is
    /// about to change is written to the undo file before Windows is touched, and nothing is written to Windows when that
    /// fails. A step that fails puts back what this call already changed, so a refused profile leaves nothing behind. The
    /// profile counts as Daylit's only when Windows then shows exactly `file` (one short retry if it still shows the old one).
    public static string? Set(Display d, string file) {
        var gate = LockFor(d);
        if (!Monitor.TryEnter(gate, 5000)) return "another color step was under way; tried again later";
        try {
            if (Closing) return "Daylit is quitting";   // checked with the lock held: a Quit that began meanwhile finds the record this call saves
            return SetLocked(d, file);
        } finally { Monitor.Exit(gate); }
    }

    static string? SetLocked(Display d, string file) {
        var full = Path.Combine(ColorDirectory(), file);
        if (!File.Exists(full)) return $"profile \"{file}\" is not installed";
        if (DeviceKey(d) is not string key) return "no device key for this monitor";
        InstallColorProfileW(null, full);   // already in the color folder: this registers it, a second time changes nothing
        if (!WcsGetUsePerUserProfiles(key, ClassMonitor, out bool perUserWas)) return "could not read whether per-user profiles are on, so its colors are left alone this time";
        var def = ReadDefault(key);
        if (!def.Ok) return "could not read the monitor's current profile, so its colors are left alone this time";
        if (Associated(key) is not { } already) return "could not list the profiles of this monitor, so its colors are left alone this time";
        bool willAssociate = !already.Contains(file, StringComparer.OrdinalIgnoreCase);

        var previous = Peek(d, out bool known, 5000);
        if (!known) return "could not reach the record of what Daylit changed, so nothing was changed";
        var next = previous?.Clone() ?? new ColorUndoRecord();
        next.Name = d.Friendly;
        if (!next.HasProfileWork) next.DefaultWas = def.Name;   // the first profile change: what was there before it
        if (!perUserWas) next.PerUserTurnedOn = true;
        next.Pending = file;
        next.PendingAt = DateTime.UtcNow;
        next.ProfileDone = false;
        next.AfterOurs = null;
        if (willAssociate && !next.Added.Contains(file, StringComparer.OrdinalIgnoreCase)) next.Added.Add(file);
        if (!Keep(d, next)) {   // no record, no write
            Keep(d, previous ?? new ColorUndoRecord());
            return "could not save what Daylit is about to change, so nothing was changed";
        }
        bool perUserTurnedOn = false, associated = false;
        string? Fail(string why) {
            if (associated) WcsDisassociateColorProfileFromDevice(ScopeUser, file, key);
            if (perUserTurnedOn) WcsSetUsePerUserProfiles(key, ClassMonitor, false);
            Keep(d, previous ?? new ColorUndoRecord());   // if this save fails the record still says "pending": that only ever reads as Daylit's own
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
        var shown = ReadDefault(key);
        if (shown.Ok && !ColorRule.Same(shown.Name, file) && ColorRule.Same(shown.Name, def.Name)) { Thread.Sleep(250); shown = ReadDefault(key); }
        var after = Peek(d, out _, 5000);
        if (after != null && after.AfterProfileWrite(file, shown.Ok, shown.Name, def.Name)) Keep(d, after);   // the old value or no answer stays pending
        return null;
    }

    /// True while Daylit has changed any monitor's profile or preset and not put it back (a cheap check before asking which one).
    public static bool AnyChanges { get { lock (recLock) return Records.Count > 0; } }

    /// True when the record holds something the given parts would put back (a cheap check before touching Windows).
    public static bool NeedsRestore(Display d, bool withProfile, bool withPreset) {
        var u = Peek(d, out _);
        return u != null && ((withProfile && u.HasProfileWork) || (withPreset && u.HasPresetWork));
    }

    /// Remembers the monitor's color preset before Daylit first sends one. `was` is what the monitor shows now and must have
    /// been read (the caller does not send when it could not be). Call with `LockFor(d)` held, and report the write with
    /// `PresetWritten`. Ok is false when the record could not be saved: then nothing is sent. AlreadyPending: this value was
    /// sent before and not yet seen to show.
    public static (bool Ok, bool AlreadyPending) RememberPreset(Display d, int was, int sending) {
        if (d.DevicePath == "") return (false, false);
        var previous = Peek(d, out bool known, 5000);
        if (!known) return (false, false);
        var next = previous?.Clone() ?? new ColorUndoRecord();
        next.Name = d.Friendly;
        bool already = next.BeforePresetSend(was, sending);   // pending before the write: a crash in between still leaves a record
        if (Keep(d, next)) return (true, already);
        Keep(d, previous ?? new ColorUndoRecord());
        return (false, already);
    }

    /// After the send (ColorUndoRecord.AfterPresetSend has the rules: an unchanged or unreadable monitor is "unknown", never "refused").
    /// A failed save here is harmless: the record still says "pending", which only ever reads as Daylit's own.
    public static void PresetWritten(Display d, bool wrote, int? shown, int sent, int original, bool alreadyPending) {
        var u = Peek(d, out _, 5000);
        if (u == null) return;
        u.AfterPresetSend(wrote, shown, sent, original, alreadyPending);
        Keep(d, u);
    }

    /// Windows' side of `IColorOs` for one monitor. `Writes` counts what it changed.
    sealed class Os(Display d, string key) : IColorOs {
        public int Writes;
        public (bool Readable, string? Name) CurrentDefault() { var c = ReadDefault(key); return (c.Ok, c.Name); }
        public bool? PerUserOn() => WcsGetUsePerUserProfiles(key, ClassMonitor, out bool on) ? on : null;
        public bool SetDefault(string file) { Writes++; return WcsSetDefaultColorProfile(ScopeUser, key, TypeIcc, SubNone, 0, file); }
        public List<string>? Associated() => ColorProfiles.Associated(key);
        public bool Disassociate(string file) { Writes++; return WcsDisassociateColorProfileFromDevice(ScopeUser, file, key); }
        public bool SetPerUser(bool on) { Writes++; return WcsSetUsePerUserProfiles(key, ClassMonitor, on); }
        public int? ReadPreset() { try { return Ddc.GetRaw(d.Key, Ddc.ColorPreset); } catch { return null; } }
        public bool WritePreset(int value) { Writes++; try { return Ddc.SetRaw(d.Key, Ddc.ColorPreset, value); } catch { return false; } }
    }

    /// Puts back what Daylit changed for this monitor, and only that (ColorRestorer has the steps; each is read back).
    /// Problem is null when what was asked for is done: the record stays until everything it holds is put back. The preset part
    /// does not need the color-management device key. `Wrote` says whether anything was changed. Waits up to `wait` for the
    /// monitor's lock.
    public static (string? Problem, bool Wrote) Restore(Display d, bool withProfile = true, bool withPreset = true, TimeSpan? wait = null) {
        var gate = LockFor(d);
        var waitFor = wait ?? TimeSpan.FromSeconds(3);
        if (waitFor <= TimeSpan.Zero) return ("no time left; kept for the next launch", false);   // a zero wait is a skip, not a try
        if (!Monitor.TryEnter(gate, waitFor)) return ("colors were being changed; kept to be tried again", false);
        try {
            var u = Peek(d, out bool known);
            if (!known) return ("could not reach the record; kept to be tried again", false);
            if (u == null) return (null, false);
            string? keyProblem = null;
            string? key = null;
            if (withProfile && u.HasProfileWork) {
                key = DeviceKey(d);
                if (key == null) { keyProblem = "no device key for this monitor"; withProfile = false; }
            } else withProfile = false;
            var os = new Os(d, key ?? "");
            var problem = ColorRestorer.Run(u, os, withProfile, withPreset) ?? keyProblem;
            if (!Keep(d, u) && problem == null) problem = "could not save the record after putting colors back";
            return (problem, os.Writes > 0);
        } finally { Monitor.Exit(gate); }
    }

    /// Quit: stops new color writes, then puts back every monitor in `monitors`, all at once off the UI thread, all within
    /// the one deadline `by` (Quit's, shared with the screens). A monitor in HDR, one sharing its screen name, one that did not finish in time and one that is not
    /// in the list (unplugged, or turned off and not back) keeps its record: it is kept at the next start, and put back at
    /// the next Quit or when its choice is cleared. Returns what was not put back, for the log.
    public static List<string> RestoreAtQuit(IEnumerable<(Display D, string Label)> monitors, DateTime by) {
        Closing = true;
        int Ms(int own) => (int)QuitHelp.WaitMs(own, by, DateTime.UtcNow);   // every wait is the smaller of its own timeout and the time left
        var list = monitors.ToList();
        var left = new List<string>();
        var work = new List<(string Label, Task<string?> Task)>();
        foreach (var (d, label) in list) {
            if (d.Hdr || d.SharedGdi) { if (Peek(d, out bool k, Ms(2000)) != null || !k) left.Add($"{label}: HDR or a shared screen name"); continue; }
            work.Add((label, Task.Run(() => {
                try { return Restore(d, wait: TimeSpan.FromMilliseconds(Ms(3000))).Problem; } catch (Exception e) { return e.Message; }
            })));
        }
        try { Task.WaitAll(work.Select(w => (Task)w.Task).ToArray(), Ms(int.MaxValue)); } catch { }
        foreach (var (label, task) in work) {
            if (!task.IsCompleted) left.Add($"{label}: not finished in time");
            else if (task.Result is string why) left.Add($"{label}: {why}");
        }
        var present = new HashSet<string>(list.Select(m => m.D.DevicePath).Where(p => p != ""), StringComparer.OrdinalIgnoreCase);
        if (Monitor.TryEnter(recLock, Ms(500))) {
            try { foreach (var (path, r) in Records) if (!present.Contains(path) && !r.IsEmpty) left.Add($"{(string.IsNullOrEmpty(r.Name) ? "a monitor" : r.Name)}: not connected"); }
            finally { Monitor.Exit(recLock); }
        }
        return left;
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
