// Monitor detection and brightness control.
//  - HDR on:  Windows "SDR content brightness" (many monitors ignore DDC brightness while HDR is on). Every write is
//             read back; a level Windows did not keep counts as refused (SdrWhite.Took).
//  - HDR off: DDC/CI brightness (VCP 0x10).
using System.Buffers.Binary;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Daylit;

/// One active display path, as Windows sees it (DisplayConfig API).
sealed class Display {
    public string Friendly = "", Gdi = "", DevicePath = "";
    public bool Hdr, Internal;
    public bool Primary;   // the main display (its source sits at 0,0); turning it off first moves that role to another display
    /// Another active display (a laptop panel too) has the same screen name: Duplicate mode, or a mirror. Color changes
    /// are not offered then, as for input switching: the name no longer says which monitor is meant.
    public bool SharedGdi;
    internal Native.LUID Adapter;
    internal uint TargetId;
    /// Stable across reboots: the monitor's device path (adapter LUIDs change at every boot), so saved
    /// sync offsets and hand-set levels find the same monitor again.
    public string Key => DevicePath != "" ? DevicePath : $"{Adapter.Hi}:{Adapter.Lo}:{TargetId}";
}

static class Native {
    [StructLayout(LayoutKind.Sequential)] public struct LUID { public uint Lo; public int Hi; }
    [StructLayout(LayoutKind.Sequential)] struct PathSource { public LUID Adapter; public uint Id, ModeIdx, Status; }
    [StructLayout(LayoutKind.Sequential)] struct Rational { public uint N, D; }
    [StructLayout(LayoutKind.Sequential)] struct PathTarget { public LUID Adapter; public uint Id, ModeIdx; public int Tech, Rot, Scale; public Rational Refresh; public int ScanLine, Available; public uint Status; }
    [StructLayout(LayoutKind.Sequential)] struct PathInfo { public PathSource Src; public PathTarget Tgt; public uint Flags; }
    [StructLayout(LayoutKind.Sequential)] struct Header { public int Type, Size; public LUID Adapter; public uint Id; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct TargetName { public Header H; public uint Flags; public int Tech; public ushort Mfg, Product; public uint Connector;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string Friendly; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Path; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SourceName { public Header H; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Gdi; }
    [StructLayout(LayoutKind.Sequential)] struct ColorInfo { public Header H; public uint Value; public int Encoding; public uint Bits; }
    // DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO_2 (Windows 11 24H2+): flag bits, encoding, bits per channel, active color mode.
    [StructLayout(LayoutKind.Sequential)] struct ColorInfo2 { public Header H; public uint Value; public int Encoding; public uint Bits; public int Mode; }
    [StructLayout(LayoutKind.Sequential)] struct WhiteGet { public Header H; public uint Level; }
    [StructLayout(LayoutKind.Sequential)] struct WhiteSet { public Header H; public uint Level; public byte Final; }

    [DllImport("user32")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint np, out uint nm);
    [DllImport("user32")] static extern int QueryDisplayConfig(uint flags, ref uint np, [Out] PathInfo[] paths, ref uint nm, [Out] byte[] modes, IntPtr topology);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref TargetName r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref SourceName r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref ColorInfo r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref ColorInfo2 r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref WhiteGet r);
    [DllImport("user32", EntryPoint = "DisplayConfigSetDeviceInfo")] static extern int Set(ref WhiteSet r);

    const int GET_SOURCE_NAME = 1, GET_TARGET_NAME = 2, GET_ADVANCED_COLOR = 9, GET_SDR_WHITE = 11, GET_ADVANCED_COLOR_2 = 15;
    const int SET_SDR_WHITE = unchecked((int)0xFFFFFFEE);   // undocumented; what the Settings slider uses
    // Output technologies of built-in panels: INTERNAL, DISPLAYPORT_EMBEDDED, UDI_EMBEDDED.
    static bool IsInternal(int tech) => tech == unchecked((int)0x80000000) || tech == 11 || tech == 13;

    static Header H<T>(int type, LUID adapter, uint id) => new() { Type = type, Size = Marshal.SizeOf<T>(), Adapter = adapter, Id = id };

    public static List<Display> ActiveDisplays() {
        var list = new List<Display>();
        if (GetDisplayConfigBufferSizes(2 /* QDC_ONLY_ACTIVE_PATHS */, out uint np, out uint nm) != 0) return list;
        var paths = new PathInfo[np]; var modes = new byte[nm * 64];
        if (QueryDisplayConfig(2, ref np, paths, ref nm, modes, IntPtr.Zero) != 0) return list;
        for (int i = 0; i < np; i++) {
            var p = paths[i];
            var tn = new TargetName { H = H<TargetName>(GET_TARGET_NAME, p.Tgt.Adapter, p.Tgt.Id) };
            var sn = new SourceName { H = H<SourceName>(GET_SOURCE_NAME, p.Src.Adapter, p.Src.Id) };
            var ci = new ColorInfo { H = H<ColorInfo>(GET_ADVANCED_COLOR, p.Tgt.Adapter, p.Tgt.Id) };
            if (Get(ref tn) != 0 || Get(ref sn) != 0) continue;
            list.Add(new Display { Friendly = DisplayName.Label(tn.Friendly, list.Count), Gdi = sn.Gdi ?? "", DevicePath = tn.Path ?? "", Adapter = p.Tgt.Adapter, TargetId = p.Tgt.Id,
                                   Internal = IsInternal(p.Tgt.Tech) || IsInternal(tn.Tech),
                                   Hdr = IsHdr(p.Tgt.Adapter, p.Tgt.Id, ref ci) });
        }
        var main = ScreenOff.PrimaryGdi();
        foreach (var d in list) d.Primary = d.Gdi == main;
        foreach (var d in list) d.SharedGdi = list.Count(x => x.Gdi == d.Gdi) > 1;
        return list;
    }

    /// HDR is on when the active color mode (Windows 11 24H2+) says so. Older systems do not answer that query, and then the
    /// "advanced color enabled" bit does: on 24H2 that bit is also set for wide color with HDR off, so it is not asked first.
    static bool IsHdr(LUID adapter, uint id, ref ColorInfo legacy) {
        var c2 = new ColorInfo2 { H = H<ColorInfo2>(GET_ADVANCED_COLOR_2, adapter, id) };
        int? mode = null;
        try { if (Get(ref c2) == 0 && c2.Mode is >= 0 and <= 2) mode = c2.Mode; } catch { }   // an old Windows: no such request
        if (mode != null) return SdrWhite.IsHdr(mode, 0);
        return Get(ref legacy) == 0 && SdrWhite.IsHdr(null, legacy.Value);
    }

    // SDR content brightness: level 1000..6000 (80..480 nits) = Settings slider 0..100 (SdrWhite).
    public static int? GetSdr(Display d) => GetSdrRaw(d) is uint raw ? SdrWhite.ToPercent(raw) : null;
    /// The raw SDR white level as Windows reports it (above SdrWhite.RawMax only while an HDR boost is in force).
    public static uint? GetSdrRaw(Display d) {
        var w = new WhiteGet { H = H<WhiteGet>(GET_SDR_WHITE, d.Adapter, d.TargetId) };
        return Get(ref w) != 0 ? null : w.Level;
    }
    /// True when Windows accepted the change and, read back, holds it: the request can return success and change nothing.
    /// `extraRaw` (HdrBoost.ExtraRaw) goes above the slider's top; a boost Windows did not keep returns false without
    /// the log line a plain level gets, because Mon.Write says it once and falls back to the plain level.
    public static bool SetSdr(Display d, int v, int extraRaw = 0) {
        uint level = SdrWhite.ToRaw(v, extraRaw);
        bool boost = level > SdrWhite.RawMax;
        var w = new WhiteSet { H = H<WhiteSet>(SET_SDR_WHITE, d.Adapter, d.TargetId), Level = level, Final = 1 };
        if (Set(ref w) != 0) return boost ? false : Failed(d, $"Windows refused SDR white level {w.Level}");
        var now = GetSdrRaw(d);
        if (SdrWhite.TookRaw(level, now)) { sdrFailed.TryRemove(d.Key, out _); return true; }
        return boost ? false : Failed(d, $"it kept SDR white level {SdrWhite.ToPercent(now ?? 0)?.ToString() ?? "unknown"}% after a request for {Math.Clamp(v, 0, 100)}%");
    }
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, string> sdrFailed = new();
    /// Logged once per monitor and reason, not at every tick or slider step.
    static bool Failed(Display d, string why) {
        if (sdrFailed.TryGetValue(d.Key, out var was) && was == why) return false;
        sdrFailed[d.Key] = why;
        Log.Write($"hdr: {d.Friendly}: {why}; brightness has no effect there");
        return false;
    }

    // Taking one display out of the desktop and putting it back (ScreenOff), for this session only: SetDisplayConfig
    // without SDC_SAVE_TO_DATABASE changes what runs now and leaves the layouts Windows keeps for each set of displays
    // untouched, so a restart or a new sign-in brings the display back by itself.
    const uint QDC_ALL_PATHS = 1, QDC_ONLY_ACTIVE_PATHS = 2;
    const uint SDC_TOPOLOGY_SUPPLIED = 0x10, SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x20, SDC_APPLY = 0x80, SDC_ALLOW_CHANGES = 0x400, SDC_ALLOW_PATH_ORDER_CHANGES = 0x2000;
    const uint PATH_ACTIVE = 1, MODE_IDX_INVALID = 0xFFFFFFFF;
    const int ModeSize = 64;   // DISPLAYCONFIG_MODE_INFO: type, id, adapter (8), then the mode (48)
    [DllImport("user32")] static extern int SetDisplayConfig(uint np, [In] PathInfo[] paths, uint nm, [In] byte[]? modes, uint flags);

    /// The paths and modes (raw DISPLAYCONFIG_MODE_INFO records) for these QDC flags, or null.
    static (PathInfo[] Paths, byte[] Modes)? Query(uint flags) {
        for (int tries = 0; tries < 3; tries++) {   // the layout can change between asking for the sizes and the query
            if (GetDisplayConfigBufferSizes(flags, out uint np, out uint nm) != 0) return null;
            var paths = new PathInfo[np]; var modes = new byte[nm * ModeSize];
            int r = QueryDisplayConfig(flags, ref np, paths, ref nm, modes, IntPtr.Zero);
            if (r == 122 /* ERROR_INSUFFICIENT_BUFFER */) continue;
            if (r != 0) return null;
            return (paths[..(int)np], modes[..(int)(nm * ModeSize)]);
        }
        return null;
    }
    /// The device path of the monitor on this target, or null (nothing connected there).
    static string? PathOf(LUID adapter, uint target) {
        var tn = new TargetName { H = H<TargetName>(GET_TARGET_NAME, adapter, target) };
        return Get(ref tn) == 0 && !string.IsNullOrEmpty(tn.Path) ? tn.Path : null;
    }
    static bool Same(LUID a, LUID b) => a.Lo == b.Lo && a.Hi == b.Hi;
    static byte[] Bytes(PathInfo p) => MemoryMarshal.AsBytes(MemoryMarshal.CreateReadOnlySpan(ref p, 1)).ToArray();
    static byte[]? ModeAt(byte[] modes, uint i) => i != MODE_IDX_INVALID && (long)(i + 1) * ModeSize <= modes.Length ? modes[(int)(i * ModeSize)..(int)((i + 1) * ModeSize)] : null;
    /// A saved mode record moved onto another source or target: its id and adapter are the new ones.
    static byte[] Retarget(byte[] mode, uint id, LUID adapter) {
        var m = (byte[])mode.Clone();
        BinaryPrimitives.WriteUInt32LittleEndian(m.AsSpan(4), id);
        BinaryPrimitives.WriteUInt32LittleEndian(m.AsSpan(8), adapter.Lo);
        BinaryPrimitives.WriteInt32LittleEndian(m.AsSpan(12), adapter.Hi);
        return m;
    }

    /// A source mode record's size and place on the desktop; null for another kind of record.
    static (int X, int Y, uint W, uint H)? SourcePlace(byte[] m) => BinaryPrimitives.ReadUInt32LittleEndian(m) == 1 /* SOURCE */
        ? (BinaryPrimitives.ReadInt32LittleEndian(m.AsSpan(28)), BinaryPrimitives.ReadInt32LittleEndian(m.AsSpan(32)),
           BinaryPrimitives.ReadUInt32LittleEndian(m.AsSpan(16)), BinaryPrimitives.ReadUInt32LittleEndian(m.AsSpan(20))) : null;
    /// A source mode record moved by dx,dy on the desktop; any other kind of record comes back as it was.
    static byte[] ShiftSource(byte[] mode, int dx, int dy) {
        if (SourcePlace(mode) is not { } p) return mode;
        var m = (byte[])mode.Clone();
        BinaryPrimitives.WriteInt32LittleEndian(m.AsSpan(28), p.X + dx);
        BinaryPrimitives.WriteInt32LittleEndian(m.AsSpan(32), p.Y + dy);
        return m;
    }
    /// The size and place the active display with this device path has now, read back after a change.
    internal static (int X, int Y, uint W, uint H)? PlaceOf(string key) {
        if (Query(QDC_ONLY_ACTIVE_PATHS) is not var (paths, modes)) return null;
        foreach (var p in paths)
            if (PathOf(p.Tgt.Adapter, p.Tgt.Id) == key && ModeAt(modes, p.Src.ModeIdx) is { } m) return SourcePlace(m);
        return null;
    }

    /// What a display was running when it was taken out: its path and its source and target modes, as Windows gave
    /// them, plus its device path, so it is only ever put back on the same monitor.
    /// When the display was the main one (its source at 0,0), `MainKey` is the device path of the display that took over and
    /// `ShiftX`/`ShiftY` where that display sat before: every other display moved by the opposite amount, so the arrangement
    /// keeps its shape. Records from before this existed have none of the three and read as ever (not the main display).
    internal sealed record SavedPath(string Key, string Path, string? Source, string? Target, string? MainKey = null, int ShiftX = 0, int ShiftY = 0) {
        /// The size and place on the desktop, for the log (null without a source mode).
        public (int X, int Y, uint W, uint H)? Place() => Decode(Source, ModeSize) is { } m ? SourcePlace(m) : null;
        /// Base64 of exactly `size` bytes, else null: the payload comes from a file.
        internal static byte[]? Decode(string? b64, int size) {
            if (b64 == null) return null;
            try { var b = Convert.FromBase64String(b64); return b.Length == size ? b : null; } catch { return null; }
        }
    }

    /// The active paths and modes are still exactly the snapshot a configuration was built from. A display added (or
    /// changed) in between would be missing from that configuration and go dark with nothing recorded.
    static bool Unchanged(PathInfo[] paths, byte[] modes) =>
        Query(QDC_ONLY_ACTIVE_PATHS) is var (now, nowModes) && now.Length == paths.Length
        && Enumerable.Range(0, now.Length).All(i => Bytes(now[i]).AsSpan().SequenceEqual(Bytes(paths[i]))) && nowModes.AsSpan().SequenceEqual(modes);

    /// Takes the one active display with this device path out of the desktop. `ready` gets what is needed to bring it
    /// back and must have stored it (true) before anything changes; false stops here. Null, with `why`, when nothing was
    /// tried: no single active path to that monitor, it is the main display (its source sits at 0,0) and no other display
    /// can take over, or the displays changed between the snapshot and the apply twice in a row. Else whether it was
    /// tried and SetDisplayConfig's answer (0: Windows took it). The other displays keep their paths and modes as they
    /// are, except when the main display goes: the largest other display (DisplayOff.NewMain) is then moved to 0,0, which
    /// is what makes it the main one, and every other display moves by the same amount, all in the same call.
    internal static (bool Tried, int Result)? Detach(string key, Func<SavedPath, bool> ready, out string? why) {
        why = null;
        for (int attempt = 0; attempt < 2; attempt++) {
            if (Query(QDC_ONLY_ACTIVE_PATHS) is not var (paths, modes)) { why = "Windows did not list the displays"; return null; }
            var hits = Enumerable.Range(0, paths.Length).Where(i => PathOf(paths[i].Tgt.Adapter, paths[i].Tgt.Id) == key).ToList();
            if (hits.Count != 1) { why = "it is not one single active display"; return null; }
            var p = paths[hits[0]];
            if (paths.Count(x => Same(x.Src.Adapter, p.Src.Adapter) && x.Src.Id == p.Src.Id) != 1) { why = "it shows the same picture as another display"; return null; }
            string? mainKey = null; int shiftX = 0, shiftY = 0;
            if (ModeAt(modes, p.Src.ModeIdx) is { } sm && SourcePlace(sm) is { X: 0, Y: 0 }) {
                // The main display: another one takes over. Only displays alone on their source, with a known place, are candidates.
                var cands = new List<(DisplayOffCandidate C, int X, int Y)>();
                for (int i = 0; i < paths.Length; i++) {
                    if (i == hits[0] || PathOf(paths[i].Tgt.Adapter, paths[i].Tgt.Id) is not { } k) continue;
                    if (paths.Count(x => Same(x.Src.Adapter, paths[i].Src.Adapter) && x.Src.Id == paths[i].Src.Id) != 1) continue;
                    if (ModeAt(modes, paths[i].Src.ModeIdx) is { } m && SourcePlace(m) is { } at) cands.Add((new DisplayOffCandidate(k, at.W, at.H), at.X, at.Y));
                }
                if (DisplayOff.NewMain(cands.Select(c => c.C).ToList()) is not { } nk) { why = "it is the main display and no other display can take over as the main one"; return null; }
                var chosen = cands.First(c => c.C.Key == nk);
                mainKey = nk; shiftX = chosen.X; shiftY = chosen.Y;
            }
            var saved = new SavedPath(key, Convert.ToBase64String(Bytes(p)), ModeAt(modes, p.Src.ModeIdx) is { } s ? Convert.ToBase64String(s) : null,
                                      ModeAt(modes, p.Tgt.ModeIdx) is { } t ? Convert.ToBase64String(t) : null, mainKey, shiftX, shiftY);
            if (!ready(saved)) return (false, 0);
            // The other paths, with only the modes they use, renumbered.
            var keep = paths.Where((_, i) => i != hits[0]).ToArray();
            var outModes = new List<byte>(); var moved = new Dictionary<uint, uint>();
            uint Keep(uint idx) {
                if (ModeAt(modes, idx) is not { } m) return MODE_IDX_INVALID;
                if (!moved.TryGetValue(idx, out var at)) { at = (uint)(outModes.Count / ModeSize); outModes.AddRange(mainKey != null ? ShiftSource(m, -shiftX, -shiftY) : m); moved[idx] = at; }
                return at;
            }
            for (int i = 0; i < keep.Length; i++) { keep[i].Src.ModeIdx = Keep(keep[i].Src.ModeIdx); keep[i].Tgt.ModeIdx = Keep(keep[i].Tgt.ModeIdx); }
            var arr = outModes.ToArray();
            if (!Unchanged(paths, modes)) continue;   // built from a snapshot that is out of date: build it again once
            return (true, SetDisplayConfig((uint)keep.Length, keep, (uint)(arr.Length / ModeSize), arr, SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES));
        }
        why = "the displays kept changing";
        return null;
    }

    /// Puts a display taken out by Detach back, on the monitor with that device path only: the inactive path Windows
    /// offers to that monitor (on a source no active display uses, the saved one first), with its saved modes; else
    /// with Windows choosing its mode; else with the layout Windows keeps for that set of displays. Every try is
    /// applied only while the active displays are still the snapshot it was built from (rebuilt once). Null, with
    /// `why`, when nothing was tried; else SetDisplayConfig's last answer (0 also when it is active already).
    internal static int? Attach(string key, SavedPath s, out string? why) {
        why = null;
        if (s.Key != key || SavedPath.Decode(s.Path, Marshal.SizeOf<PathInfo>()) is not { } pathBytes) { why = "what was saved for it is not for this monitor"; return null; }
        var old = MemoryMarshal.Read<PathInfo>(pathBytes);
        for (int attempt = 0; attempt < 2; attempt++) {
            if (Query(QDC_ONLY_ACTIVE_PATHS) is not var (active, modes)) { why = "Windows did not list the displays"; return null; }
            if (active.Any(a => PathOf(a.Tgt.Adapter, a.Tgt.Id) == key)) return 0;   // already back
            if (Query(QDC_ALL_PATHS) is not var (all, _)) { why = "Windows did not list the displays"; return null; }
            bool Used(PathInfo c) => active.Any(a => Same(a.Src.Adapter, c.Src.Adapter) && a.Src.Id == c.Src.Id);
            var free = all.Where(c => (c.Flags & PATH_ACTIVE) == 0 && c.Tgt.Available != 0 && !Used(c) && PathOf(c.Tgt.Adapter, c.Tgt.Id) == key).ToList();
            if (free.Count == 0) { why = "it is not connected"; return null; }
            var path = free.FirstOrDefault(c => Same(c.Src.Adapter, old.Src.Adapter) && c.Src.Id == old.Src.Id, free[0]);
            path.Flags |= PATH_ACTIVE;
            path.Tgt.Rot = old.Tgt.Rot; path.Tgt.Scale = old.Tgt.Scale; path.Tgt.Refresh = old.Tgt.Refresh; path.Tgt.ScanLine = old.Tgt.ScanLine;
            if (!Unchanged(active, modes)) continue;   // a display came or went while this was built: build it again once
            int r = -1;
            // A display that was the main one goes back to 0,0 only while the display that took over is still the main one:
            // then every other display moves back by the distance it was moved. Another main (the user chose it) stays, and
            // the saved place, which is 0,0, is not used: it would sit on top of that main display.
            bool wasMain = s.MainKey != null;
            bool mainIntact = wasMain && active.Any(a => PathOf(a.Tgt.Adapter, a.Tgt.Id) == s.MainKey && ModeAt(modes, a.Src.ModeIdx) is { } am && SourcePlace(am) is { X: 0, Y: 0 });
            if ((!wasMain || mainIntact) && SavedPath.Decode(s.Source, ModeSize) is { } src && SavedPath.Decode(s.Target, ModeSize) is { } tgt) {
                uint n = (uint)(modes.Length / ModeSize);
                var back = modes;
                if (mainIntact) {
                    back = new byte[modes.Length];
                    for (int o = 0; o < modes.Length; o += ModeSize) ShiftSource(modes[o..(o + ModeSize)], s.ShiftX, s.ShiftY).CopyTo(back, o);
                }
                var m = back.Concat(Retarget(src, path.Src.Id, path.Src.Adapter)).Concat(Retarget(tgt, path.Tgt.Id, path.Tgt.Adapter)).ToArray();
                var exact = path; exact.Src.ModeIdx = n; exact.Tgt.ModeIdx = n + 1;
                PathInfo[] ps = [.. active, exact];
                r = SetDisplayConfig((uint)ps.Length, ps, (uint)(m.Length / ModeSize), m, SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            }
            if (r != 0 && Unchanged(active, modes)) {
                // The saved modes no longer fit (another display moved, a mode went away): the other displays keep their
                // paths and modes, and Windows picks the returning display's mode and place.
                PathInfo[] ps = [.. active, path];
                ps[^1].Src.ModeIdx = MODE_IDX_INVALID; ps[^1].Tgt.ModeIdx = MODE_IDX_INVALID;
                r = SetDisplayConfig((uint)ps.Length, ps, (uint)(modes.Length / ModeSize), modes, SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            }
            if (r != 0 && Unchanged(active, modes)) {
                // Last: Windows lays the displays out as it keeps them for this set, which Daylit never wrote to (this
                // fails when that set of displays was never saved).
                var topo = active.Append(path).Select(x => { x.Src.ModeIdx = MODE_IDX_INVALID; x.Tgt.ModeIdx = MODE_IDX_INVALID; return x; }).ToArray();
                r = SetDisplayConfig((uint)topo.Length, topo, 0, null, SDC_APPLY | SDC_TOPOLOGY_SUPPLIED | SDC_ALLOW_PATH_ORDER_CHANGES);
            }
            return r;
        }
        why = "the displays kept changing";
        return null;
    }
}

/// The peak light a display reports (DXGI output description 1, the public way to ask), in nits. DXGI names an
/// output by its GDI source, so a display whose source is shared with another active one (clone mode) is not asked.
/// Called through the interfaces' method tables so no COM wrappers are needed; any failure means "unknown",
/// and unknown means no boost.
static class Dxgi {
    [DllImport("dxgi")] static extern int CreateDXGIFactory1(ref Guid riid, out IntPtr factory);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int EnumFn(IntPtr self, uint index, out IntPtr obj);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int QueryFn(IntPtr self, ref Guid iid, out IntPtr obj);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int DescFn(IntPtr self, IntPtr desc);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate uint ReleaseFn(IntPtr self);
    static T Slot<T>(IntPtr obj, int index) where T : Delegate =>
        Marshal.GetDelegateForFunctionPointer<T>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(obj), index * IntPtr.Size));
    static void Release(IntPtr obj) { if (obj != IntPtr.Zero) Slot<ReleaseFn>(obj, 2)(obj); }
    const int QUERY = 0, ENUM_ADAPTERS1 = 12, ENUM_OUTPUTS = 7, GET_DESC1 = 27;   // method table positions
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct OutputDesc1 {   // DXGI_OUTPUT_DESC1, marshaled so the layout is right on 32-bit and 64-bit
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        public int Left, Top, Right, Bottom, AttachedToDesktop, Rotation;
        public IntPtr Monitor;
        public uint BitsPerColor; public int ColorSpace;
        public float RedX, RedY, GreenX, GreenY, BlueX, BlueY, WhiteX, WhiteY, MinLuminance, MaxLuminance, MaxFullFrameLuminance;
    }

    /// Peak nits of the display on this GDI device ("\\.\DISPLAY1"), or null when it is not reported.
    public static double? PeakNits(string gdi) {
        int size = Marshal.SizeOf<OutputDesc1>() + 64;   // room to spare
        IntPtr factory = IntPtr.Zero, desc = Marshal.AllocHGlobal(size);
        try {
            var f1 = new Guid("770aae78-f26f-4dba-a829-253c83d1b387"); var o6 = new Guid("068346e8-aaec-4b84-add7-137f513f77a1");
            if (CreateDXGIFactory1(ref f1, out factory) != 0) return null;
            for (uint a = 0; Slot<EnumFn>(factory, ENUM_ADAPTERS1)(factory, a, out var adapter) == 0; a++) {
                try {
                    for (uint o = 0; Slot<EnumFn>(adapter, ENUM_OUTPUTS)(adapter, o, out var output) == 0; o++) {
                        try {
                            if (Slot<QueryFn>(output, QUERY)(output, ref o6, out var output6) != 0) continue;
                            try {
                                for (int i = 0; i < size; i++) Marshal.WriteByte(desc, i, 0);
                                if (Slot<DescFn>(output6, GET_DESC1)(output6, desc) != 0) continue;
                                var info = Marshal.PtrToStructure<OutputDesc1>(desc);
                                if (!string.Equals(info.DeviceName, gdi, StringComparison.OrdinalIgnoreCase)) continue;
                                float peak = info.MaxLuminance;
                                return float.IsFinite(peak) && peak > 0 ? peak : null;
                            } finally { Release(output6); }
                        } finally { Release(output); }
                    }
                } finally { Release(adapter); }
            }
            return null;
        } catch (Exception) { return null; }
        finally { Release(factory); Marshal.FreeHGlobal(desc); }
    }
}


/// DDC/CI brightness through the Monitor Configuration API. Calls to one screen are serialised (they are slow); calls
/// to different screens are not, so a capabilities read that takes seconds on one monitor never holds up a brightness
/// or volume write to another.
static class Ddc {
    delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, IntPtr rc, IntPtr data);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MonitorInfoEx { public int Size; public RECT Monitor, Work; public uint Flags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Physical { public IntPtr H; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Desc; }

    [DllImport("user32")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc cb, IntPtr data);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfoW(IntPtr h, ref MonitorInfoEx mi);
    [DllImport("dxva2")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h, out uint n);
    [DllImport("dxva2")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h, uint n, [Out] Physical[] a);
    [DllImport("dxva2")] static extern bool DestroyPhysicalMonitors(uint n, Physical[] a);
    [DllImport("dxva2")] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h, byte code, IntPtr type, out uint cur, out uint max);
    [DllImport("dxva2")] static extern bool SetVCPFeature(IntPtr h, byte code, uint v);
    [DllImport("dxva2")] static extern bool GetCapabilitiesStringLength(IntPtr h, out uint len);
    [DllImport("dxva2")] static extern bool CapabilitiesRequestAndCapabilitiesReply(IntPtr h, [Out] byte[] buf, uint len);
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, object> gates = new();
    /// The lock for one screen name: every call that talks to the monitor behind it holds it.
    static object Gate(string gdi) => gates.GetOrAdd(gdi, _ => new object());

    public static string? DeviceOf(IntPtr hMon) {
        var mi = new MonitorInfoEx { Size = Marshal.SizeOf<MonitorInfoEx>() };
        return GetMonitorInfoW(hMon, ref mi) ? mi.Device : null;
    }
    /// The physical monitor behind a screen name, or the fallback. The caller holds that name's Gate.
    static T OnPhysical<T>(string gdi, bool single, Func<IntPtr, T> f, T fallback) {
        IntPtr hm = IntPtr.Zero;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) => { if (DeviceOf(h) == gdi) hm = h; return true; }, IntPtr.Zero);
        if (hm == IntPtr.Zero || !GetNumberOfPhysicalMonitorsFromHMONITOR(hm, out uint n) || n == 0 || (single && n != 1)) return fallback;
        var a = new Physical[n];
        if (!GetPhysicalMonitorsFromHMONITOR(hm, n, a)) return fallback;
        try { return f(a[0].H); } finally { DestroyPhysicalMonitors(n, a); }
    }
    static T With<T>(string gdi, Func<IntPtr, T> f, T fallback) {
        lock (Gate(gdi)) return OnPhysical(gdi, false, f, fallback);
    }
    /// Runs `f` on the monitor with this device path, with the check and the operation inside one lock: the path is
    /// looked up now (a screen name can move to another monitor when a dock reconnects), no other display (a laptop
    /// panel too) may share its screen name and it must be a single physical monitor (Duplicate mode is not), or
    /// the fallback comes back and nothing was read or written.
    static T WithIdentity<T>(string key, Func<IntPtr, T> f, T fallback) {
        // Which screen name to lock is found first; inside that lock the path is looked up again and must still be on it.
        if (Native.ActiveDisplays().FirstOrDefault(d => d.Key == key) is not { } first) return fallback;
        lock (Gate(first.Gdi)) {
            var all = Native.ActiveDisplays();
            var cur = all.FirstOrDefault(d => d.Key == key);
            if (cur == null || cur.Gdi != first.Gdi || all.Count(d => d.Gdi == cur.Gdi) != 1) return fallback;
            return OnPhysical(cur.Gdi, true, f, fallback);
        }
    }
    public static int? Get(string gdi) => With<int?>(gdi, h =>
        GetVCPFeatureAndVCPFeatureReply(h, 0x10, IntPtr.Zero, out uint c, out uint m) && m > 0 && c <= m ? (int)Math.Round(c * 100.0 / m) : null, null);
    /// True when the monitor acknowledged the write. Without a readable maximum, 100 is assumed (the usual VCP 0x10 range).
    public static bool Set(string gdi, int v, byte code = Brightness) => With(gdi, h => {
        uint m = GetVCPFeatureAndVCPFeatureReply(h, code, IntPtr.Zero, out _, out uint max) && max > 0 ? max : 100;
        return SetVCPFeature(h, code, (uint)Math.Round(v * m / 100.0));
    }, false);
    public const byte Brightness = 0x10, Contrast = 0x12, Input = 0x60, ColorPreset = 0x14, Volume = VolumeRule.Code;

    /// The monitor's MCCS capabilities string (the raw buffer; InputRule.Capabilities cuts it at the first NUL), or
    /// null when it does not answer or the monitor is not exactly the one with this device path. The reply takes
    /// seconds and that screen's lock is held for it, so a write to the same monitor waits (others do not); it runs on
    /// a background thread for every monitor (inputs and volume both come from it), once per device path per session
    /// after it succeeds and at most three times per connection when it does not (Mon.EnsureCaps).
    public static string? CapabilitiesString(string key) => WithIdentity<string?>(key, h => {
        if (!GetCapabilitiesStringLength(h, out uint len) || len == 0 || len > 16384) return null;
        var buf = new byte[len];
        return CapabilitiesRequestAndCapabilitiesReply(h, buf, len) ? System.Text.Encoding.ASCII.GetString(buf) : null;
    }, null);

    /// Switches the monitor's input (VCP 0x60). Callers send only values from `InputRule.Choices`: nothing here may
    /// guess one. True when the monitor acknowledged the write.
    public static bool SetInput(string key, int v) => InputRule.Valid(v) && WithIdentity(key, h => SetVCPFeature(h, Input, (uint)v), false);

    /// The speaker volume (VCP 0x62) on the monitor's own scale, or null when it does not answer or is not exactly the
    /// monitor with this device path. VolumeRule.Percent turns it into a percent and drops a garbled answer.
    public static (int Cur, int Max)? GetVolume(string key) => WithIdentity<(int, int)?>(key, h =>
        GetVCPFeatureAndVCPFeatureReply(h, Volume, IntPtr.Zero, out uint c, out uint m) ? ((int)Math.Min(c, int.MaxValue), (int)Math.Min(m, int.MaxValue)) : null, null);

    /// Sets the speaker volume to `percent`. The monitor's scale is read first, in the same lock, so the raw value
    /// always fits the monitor that gets it; without that read nothing is written. True when the monitor acknowledged.
    public static bool SetVolume(string key, int percent) => WithIdentity(key, h =>
        GetVCPFeatureAndVCPFeatureReply(h, Volume, IntPtr.Zero, out _, out uint max)
        && SetVCPFeature(h, Volume, (uint)VolumeRule.Raw(percent, (int)Math.Min(max, int.MaxValue))), false);

    /// The monitor's raw value for a code (no scaling), e.g. its color preset; null when it does not answer or is not
    /// exactly the monitor with this device path.
    public static int? GetRaw(string key, byte code) => WithIdentity<int?>(key, h =>
        GetVCPFeatureAndVCPFeatureReply(h, code, IntPtr.Zero, out uint c, out _) ? (int)c : null, null);
    /// True when the monitor acknowledged the write of a raw value (not scaled to 0–100). Callers send only values
    /// they checked (ColorRule.PresetToSend); the identity is checked again here, inside the lock.
    public static bool SetRaw(string key, byte code, int v) => v is >= 0 and <= 255 && WithIdentity(key, h => SetVCPFeature(h, code, (uint)v), false);
}

/// Software dimming (Rules.cs DimBelow and SoftDim): the display's gamma ramp multiplied by a factor. The ramp in force
/// is saved the first time (also in a small file, so a Daylit that was killed or crashed puts it back at the next
/// start) and the dimmed ramps are that ramp times the factor.
/// Everything is keyed by the monitor's device path, never by the DISPLAYn name: after a dock reshuffle DISPLAY2 can
/// be another monitor, so a ramp is only ever put on the display whose path matches, found by enumerating first.
/// Windows does not restore a ramp when a process ends, so every exit path calls RestoreAll. It also refuses a
/// ramp that darkens the picture by much more than half (SetDeviceGammaRamp returns false) unless the policy
/// value GdiIcmGammaRange is set, and can return true without installing one: every set is read back, and a ramp
/// that is not the one installed counts as refused. A refused ramp is a failed write, never a partial one.
/// Ramps do nothing while the display is in HDR, so nothing is written there.
static class Gamma {
    [DllImport("gdi32", CharSet = CharSet.Unicode)] static extern IntPtr CreateDCW(string driver, string device, string? port, IntPtr data);
    [DllImport("gdi32")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32")] static extern bool GetDeviceGammaRamp(IntPtr dc, [Out] ushort[] ramp);
    [DllImport("gdi32")] static extern bool SetDeviceGammaRamp(IntPtr dc, ushort[] ramp);
    const int Size = 3 * 256;
    const int Tolerance = 512;   // of 65535: a driver may round a ramp to its own steps
    static readonly object gate = new();
    static readonly Dictionary<string, ushort[]> saved = new();     // by device path: the original ramp of a display Daylit dimmed
    static readonly Dictionary<string, double> applied = new();     // the factor actually installed
    static readonly Dictionary<string, string> at = new();          // the GDI name each ramp of ours was installed on
    static readonly Dictionary<string, ushort[]> pending = new();   // originals still to put back: a crashed run's, or an unplugged monitor's
    static readonly string File_ = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", "gamma.json");

    static bool Get(string gdi, ushort[] ramp) => With(gdi, dc => GetDeviceGammaRamp(dc, ramp));
    static bool With(string gdi, Func<IntPtr, bool> f) {
        IntPtr dc = CreateDCW("DISPLAY", gdi, null, IntPtr.Zero);
        if (dc == IntPtr.Zero) return false;
        try { return f(dc); } catch { return false; } finally { DeleteDC(dc); }
    }
    /// What putting a ramp on a display came to: Refused is Windows saying no (a ramp that is too dark, or one it did not
    /// install), Error is anything else (no device context, a failed read), Stopped is another program's doing (see Verify).
    public enum Put { Ok, Refused, Error, Stopped }
    static readonly HashSet<string> stopped = new();                // by device path: another program keeps changing the ramp
    static readonly Dictionary<string, DateTime> foreignAt = new(); // when the ramp was last found changed by another program
    public static bool IsStopped(Display d) { lock (gate) return stopped.Contains(d.Key); }
    /// A config reload: Daylit may dim this display again.
    public static void Resume(Display d) { lock (gate) stopped.Remove(d.Key); }
    static bool Close(ushort[] a, ushort[] b) { for (int i = 0; i < Size; i++) if (Math.Abs(a[i] - b[i]) > Tolerance) return false; return true; }
    static ushort[] Scaled(ushort[] orig, double f) {
        var ramp = new ushort[Size];
        for (int i = 0; i < Size; i++) ramp[i] = (ushort)Math.Round(orig[i] * Math.Clamp(f, 0, 1), MidpointRounding.AwayFromZero);
        return ramp;
    }
    /// Sets the ramp and reads it back: Ok only when what the display holds now is that ramp. Every way a ramp is put on a
    /// display (dimming, restoring, crash recovery) goes through here.
    static Put Install(string gdi, ushort[] ramp) {
        IntPtr dc = CreateDCW("DISPLAY", gdi, null, IntPtr.Zero);
        if (dc == IntPtr.Zero) return Put.Error;
        try {
            if (!SetDeviceGammaRamp(dc, ramp)) return Put.Refused;
            var now = new ushort[Size];
            if (!GetDeviceGammaRamp(dc, now)) return Put.Error;
            return Close(now, ramp) ? Put.Ok : Put.Refused;
        } catch { return Put.Error; } finally { DeleteDC(dc); }
    }

    /// The picture factor now installed on this display (1 = none).
    public static double Applied(Display d) { lock (gate) return applied.GetValueOrDefault(d.Key, 1.0); }

    /// Dims the display to `factor` (1 puts it back). Ok only when Windows took the ramp and holds it. A refused ramp leaves
    /// the one before it in place (no flash of full light).
    public static Put Apply(Display d, double factor) {
        lock (gate) {
            if (factor >= 1) return Restore(d) ? Put.Ok : Put.Error;
            if (d.Hdr) return Put.Error;
            string key = d.Key;
            if (stopped.Contains(key)) return Put.Stopped;
            if (!saved.TryGetValue(key, out var orig)) {
                // A ramp left by a crashed run is the original: what the display holds now is already dimmed.
                if (pending.Remove(key, out var left)) orig = left;
                else { orig = new ushort[Size]; if (!Get(d.Gdi, orig)) return Put.Error; }
                saved[key] = orig;
                Persist();   // before the first dim, so a crash after it can be undone
            }
            var r = Install(d.Gdi, Scaled(orig, factor));
            if (r != Put.Ok) {
                if (applied.TryGetValue(key, out var prev)) Install(d.Gdi, Scaled(orig, prev)); else Restore(d);
                return r;
            }
            applied[key] = factor; at[key] = d.Gdi;
            return Put.Ok;
        }
    }

    /// Puts one display's ramp back. True when it is back (or was never changed).
    public static bool Restore(Display d) {
        lock (gate) {
            string key = d.Key;
            if (!saved.TryGetValue(key, out var orig)) { applied.Remove(key); at.Remove(key); return true; }
            if (Install(d.Gdi, orig) != Put.Ok) return false;   // kept (and in the file) until it is verified back
            saved.Remove(key); applied.Remove(key); at.Remove(key); Persist();
            return true;
        }
    }

    /// A monitor that is gone: its ramp goes back if it is still connected, else its original waits (in memory and in the
    /// file) for the next time that monitor shows up.
    public static void Detach(string key, IReadOnlyList<Display> current) {
        lock (gate) {
            if (current.FirstOrDefault(x => x.Key == key) is Display d) { Restore(d); return; }
            if (at.TryGetValue(key, out var gdi)) ResetStale(key, gdi, current);   // its name may be another monitor's by now
            if (saved.Remove(key, out var orig)) pending[key] = orig;
            applied.Remove(key); at.Remove(key); Persist();
        }
    }

    /// Every display Daylit dimmed back to its own ramp: quit, crash and every other way out. The displays are
    /// enumerated again first, so a ramp never goes to a display that took over the name.
    public static void RestoreAll() {
        List<Display> now;
        try { now = Native.ActiveDisplays(); } catch { now = new(); }
        lock (gate) foreach (var key in saved.Keys.ToList()) Detach(key, now);
    }

    /// A ramp of ours on `gdi` that now belongs to another monitor (not dimmed by us) is taken off with the default ramp.
    static void ResetStale(string key, string gdi, IReadOnlyList<Display> current) {
        var holder = current.FirstOrDefault(x => x.Gdi == gdi);
        if (holder == null || holder.Key == key || applied.ContainsKey(holder.Key) || holder.Hdr) return;
        var linear = new ushort[Size];
        for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) linear[c * 256 + i] = (ushort)(i * 257);
        Install(gdi, linear);
        Log.Write($"gamma: {gdi} now belongs to another monitor; its ramp was reset");
    }

    /// After a display change or wake: `current` is the fresh enumeration. The dimming goes back on only for the same
    /// device path, wherever its name went; a display in HDR gets nothing (its ramp goes back); a ramp of ours left on
    /// a name that now belongs to another monitor is taken off with the default ramp; originals that were waiting for
    /// their monitor are put back when it is here.
    public static void Reapply(IReadOnlyList<Display> current) {
        lock (gate) {
            stopped.Clear();   // a display change: another go
            foreach (var (key, gdi) in at.ToList()) ResetStale(key, gdi, current);
            foreach (var key in saved.Keys.ToList()) {
                var d = current.FirstOrDefault(x => x.Key == key);
                if (d == null) { Detach(key, current); continue; }
                if (d.Hdr) { Restore(d); continue; }
                if (!applied.TryGetValue(key, out var f)) continue;
                if (Install(d.Gdi, Scaled(saved[key], f)) == Put.Ok) at[key] = d.Gdi;
                else { applied.Remove(key); at.Remove(key); Log.Write($"gamma: could not set the ramp again on {d.Gdi}"); }   // the next write tries
            }
            foreach (var (key, orig) in pending.ToList())
                if (current.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(d.Gdi, orig) == Put.Ok) { pending.Remove(key); Persist(); }
        }
    }

    /// The ramp installed is the one Daylit set: another program (a colour profile loader, night light) may have replaced
    /// it. If not, it is set again; if that fails the display counts as undimmed.
    public static void Verify(Display d) {
        lock (gate) {
            string key = d.Key;
            if (!applied.TryGetValue(key, out var f) || !saved.TryGetValue(key, out var orig) || d.Hdr) return;
            var now = new ushort[Size];
            if (!Get(d.Gdi, now) || Close(now, Scaled(orig, f))) return;
            // Another program replaced the ramp. The first time it counts as the display's new original and the factor goes
            // on top; if it changes again within 10 minutes Daylit stops dimming this display rather than fight.
            if (foreignAt.TryGetValue(key, out var t) && DateTime.UtcNow - t < TimeSpan.FromMinutes(10)) {
                saved.Remove(key); applied.Remove(key); at.Remove(key); stopped.Add(key); Persist();
                Log.Write($"gamma: {d.Gdi} changed again by another program within 10 minutes; software dimming is off for it until a display change or reload");
                return;
            }
            foreignAt[key] = DateTime.UtcNow;
            Log.Write($"gamma: {d.Gdi} was changed by another program; its ramp is now the original and the dimming goes on top");
            saved[key] = now; Persist();
            if (Install(d.Gdi, Scaled(now, f)) != Put.Ok) { applied.Remove(key); at.Remove(key); }
        }
    }

    /// At start: ramps a Daylit that did not exit cleanly left dimmed go back, each on the display with the same device
    /// path. One that cannot be put back (its monitor is not connected, in HDR, or the ramp is refused) stays in the file.
    public static void RecoverAfterCrash() {
        List<Display> now;
        try { now = Native.ActiveDisplays(); } catch { now = new(); }
        lock (gate) {
            try {
                if (!File.Exists(File_)) return;
                var left = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, ushort[]>>(File.ReadAllText(File_)) ?? new();
                foreach (var (key, ramp) in left) {
                    if (ramp.Length != Size) continue;
                    if (key.StartsWith("DISPLAY") || key.StartsWith(@"\\.\DISPLAY")) { Log.Write($"gamma: dropped a saved ramp that was kept by display name ({key})"); continue; }   // an older file: the name may be another monitor now
                    if (now.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(d.Gdi, ramp) == Put.Ok) Log.Write($"gamma: put {d.Gdi} back after an unclean exit");
                    else pending[key] = ramp;
                }
                Persist();
            } catch (Exception e) { Log.Write("gamma: " + e.Message); }
        }
    }

    static void Persist() {
        try {
            var all = new Dictionary<string, ushort[]>(pending);
            foreach (var (k, v) in saved) all[k] = v;
            if (all.Count == 0) { File.Delete(File_); return; }
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            File.WriteAllText(File_, System.Text.Json.JsonSerializer.Serialize(all));
        } catch { }   // the dimming still works; only the crash recovery is lost
    }
}

/// Monitors whose SDR white level Daylit raised above the slider's top (HdrBoost), kept in a small file by device path
/// so a Daylit that was killed or crashed puts the plain level back at the next start. Windows keeps the level after a
/// process ends, so every exit path calls RestoreAll. Written before a boost, removed once the plain level is back.
static class BoostRecord {
    static readonly object gate = new();
    static readonly Dictionary<string, Display> active = new();   // by Display.Key: what to write the plain level to
    static readonly HashSet<string> pending = new();              // boosted monitors that are not here (unplugged, or HDR off): put right when they return
    static bool closed;                                           // RestoreAll ran: nothing is boosted any more
    static readonly string File_ = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", "hdrboost.json");

    public static bool Has(string key) { lock (gate) return active.ContainsKey(key) || pending.Contains(key); }
    /// Notes a boost that is in force (not after RestoreAll).
    public static void Note(Display d) { lock (gate) { if (closed) return; bool added = active.TryAdd(d.Key, d) && !pending.Contains(d.Key); active[d.Key] = d; if (added) Persist(); } }
    public static void Clear(string key) { lock (gate) if (active.Remove(key) | pending.Remove(key)) Persist(); }
    /// Boosts: true when Windows took it, false when it refused, null when the app is quitting. The record is written before the level.
    public static bool? TryBoost(Display d, int v, int extra) {
        lock (gate) {
            if (closed) return null;
            Note(d);
            return Native.SetSdr(d, v, extra);
        }
    }
    /// A monitor that left while boosted: its record stays, until the plain level is written on its return.
    public static void Unplugged(string key) {
        lock (gate) { if (active.Remove(key)) pending.Add(key); }
    }
    /// A monitor is back (or HDR came on): a boost recorded for it goes back to the plain level. Kept while HDR is off.
    public static void RetryPending(IEnumerable<Display> found) {
        lock (gate) {
            bool changed = false;
            foreach (var d in found.Where(d => d.Hdr && pending.Contains(d.Key)).ToList()) {
                if (!Native.SetSdr(d, 100)) continue;
                pending.Remove(d.Key); changed = true;
                Log.Write($"hdr boost: {d.Friendly} is back; plain level restored after an earlier boost");
            }
            if (changed) Persist();
        }
    }

    /// Every boosted monitor back to the plain level: quit, crash and every other way out.
    public static void RestoreAll() {
        lock (gate) {
            closed = true;
            foreach (var (key, d) in active.ToList()) if (Native.SetSdr(d, 100)) active.Remove(key);
            Persist();
        }
    }

    /// At start: a record left by a Daylit that did not exit cleanly means a monitor may still be boosted. The plain level goes first,
    /// before anything else is decided. A monitor that is absent, or has HDR off, keeps its record and is put right when it returns
    /// (RetryPending); a refusal on a present HDR display keeps it too.
    public static void RecoverAfterCrash() {
        try {
            if (!File.Exists(File_)) return;
            lock (gate) {
                foreach (var k in System.Text.Json.JsonSerializer.Deserialize<List<string>>(File.ReadAllText(File_)) ?? new()) pending.Add(k);
                Persist();
            }
            RetryPending(Native.ActiveDisplays());
        } catch { }
    }

    static void Persist() {
        try {
            var keys = active.Keys.Concat(pending).Distinct().ToList();
            if (keys.Count == 0) { File.Delete(File_); return; }
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            File.WriteAllText(File_, System.Text.Json.JsonSerializer.Serialize(keys));
        } catch { }   // the boost still works; only the crash recovery is lost
    }
}

/// A detected external monitor plus its settings from config.json (if any entry matches).
sealed class Mon {
    public Display D;
    public MonitorConfig? Spec;
    public int? Cur, LastSet, LastTarget, Published;
    public int? Offset; public double? OffsetSun, OffsetAt;   // a hand-set level as a distance from the target (Rules.Decide)
    public bool PublishedManual;                // the manual flag last sent to Home Assistant
    public int? PublishedLight;                 // and the sky's clearness, in tenths
    public bool Dragging;                       // its panel slider is held with the mouse
    public bool Touched;                        // moved with the slider or keys since the last tick
    public double? RemoteSeen;                 // last_changed of the HA "set" helper already acted on
    public double? RemoteValue;                // its value then
    public bool Manual;                        // automatic mode is holding a hand-set value
    public DateTime UserTouched;               // last slider / hotkey change; ticks leave the slider alone just after
    public bool ByKey;                         // that change came from a hotkey: the open panel glides to it at once instead of waiting out UserTouched
    public ReadState Reads = ReadState.Unknown; // DDC only: does it report its level (Rules.cs)
    public bool WriteFailing;                  // the last automatic write was refused (logged once, retried each tick)
    public int? Applied;                       // DDC: the level the monitor last took (ReadRules.AppliedAfter)
    public int? ContrastSet;                    // contrast written since the last display change, wake or reload (ContrastRule)
    /// What was last settled for the color profile / preset, kept by device path for the whole run: a change by hand in
    /// the same stretch is held, also across an unplug and plug back in.
    public ColorMemory Color {
        get { lock (colorMemory) { if (!colorMemory.TryGetValue(Key, out var c)) colorMemory[Key] = c = new ColorMemory(); return c; } }
    }
    static readonly Dictionary<string, ColorMemory> colorMemory = new();
    public bool RestoreFailed;                                        // putting the profile back failed: not tried again until the next display change, wake or reload
    public ColorRule.Seen? FailedProfile, FailedPreset;               // the settlement a refused write was for: not retried until the next display change, wake or reload
    public volatile bool CapChanged;            // software dimming was refused and Dim got smaller: the hand-set bookkeeping on the old scale is void
    double learned = -1, learnedFor;            // the dimBelow Windows took, when it refused the configured one (learnedFor: configured then)
    /// A DDC monitor that has not reported its level yet can still be tried with the slider.
    public bool Untried => !D.Hdr && !Soft && Reads == ReadState.Unknown && Cur == null;
    public bool Usable => Soft || (Cur != null || Untried) && Reads.Usable();
    // Slider and hotkey values: the newest one waiting, and whether a write is under way. One write at a time,
    // always the newest value, so the screen follows a drag as fast as DDC allows.
    readonly object writeLock = new();
    int? want; bool writing; int started;   // started: writes taken by the worker, so a completion knows a newer one began

    public Mon(Display d, MonitorConfig? spec) { D = d; Spec = spec; }
    public string Key => D.Key;
    public string Label => !string.IsNullOrWhiteSpace(Spec?.Label) ? Spec!.Label! : D.Friendly != "" ? D.Friendly : D.Gdi.Replace(@"\\.\", "");
    public bool On => Cur != null;

    // The capabilities string (MCCS), read for every monitor in the background a few seconds after it is seen: it says
    // which inputs (VCP 0x60) and whether a speaker volume (VCP 0x62) the monitor has. An answer is kept by the
    // monitor's identity (its device path), so a reconnect does not ask again. A monitor that does not answer is asked
    // at most three times per connection (after 3 s, then 10 s and 60 s later), and again only after a display change
    // or wake (ResetCaps): the reply holds that monitor's DDC lock for seconds. Inputs stay opt-in: only a monitor
    // whose config has `inputs` offers any, and only once the read succeeded, so no value is ever sent that the
    // monitor was not seen to list.
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, (List<int>? Listed, HashSet<int>? Features, bool Final)> caps = new();
    static readonly TimeSpan[] capsRetry = [TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(60)];
    const int CapsTries = 3;
    bool capsBusy;
    int capsFails;   // reads with no answer on this connection (since it was seen, or the last ResetCaps)
    bool WantsInputs => Spec?.Inputs?.Any(c => c?.Value != null) == true;
    /// The inputs to offer and send (InputRule): the configured ones the monitor also lists; none for a monitor that
    /// refused DDC or whose list is not known yet.
    public List<InputChoice> Inputs =>
        WantsInputs && Reads != ReadState.Silent && caps.TryGetValue(Key, out var e) && e.Listed != null ? InputRule.Choices(e.Listed, Spec!.Inputs) : [];
    /// A display change or wake: a monitor that never answered gets another three tries (the next EnsureCaps), and so
    /// does a volume read that did not answer (its budget and its 30 s wait start over).
    public void ResetCaps() {
        if (!capsBusy) capsFails = 0;
        if (!volumeBusy) { volumeTries = 0; volumeTriedAt = default; }
    }
    /// Reads the capabilities when they are not known, then checks for a volume, and calls `done` on the UI thread
    /// when either may have changed what is offered. A failed read is tried again by its own timer while `alive` says
    /// the monitor is still here, so it does not depend on the tick or on Automatic; after three it waits for ResetCaps.
    public void EnsureCaps(Action done, Func<bool> alive) {
        if (capsBusy) return;
        // Read, or answered with a string that cannot be read: asking again would say the same.
        if (caps.TryGetValue(Key, out var e)) { ProbeVolume(e.Features, done, alive); return; }
        if (capsFails >= CapsTries) return;
        capsBusy = true;
        var key = Key; var label = Label; var ui = SynchronizationContext.Current; bool wantsInputs = WantsInputs;
        var delay = capsFails == 0 ? TimeSpan.FromSeconds(3) : capsRetry[Math.Min(capsFails, capsRetry.Length) - 1];
        Task.Run(async () => {
            await Task.Delay(delay);
            if (!await OnUi(ui, alive)) { capsBusy = false; return; }   // gone while waiting: nothing to ask
            List<int>? listed = null; HashSet<int>? features = null; bool answered = false;
            try { if (Ddc.CapabilitiesString(key) is { } text) { answered = true; listed = InputRule.Capabilities(text); features = InputRule.Features(text); } } catch { }
            void Finish(object? _) {
                bool final = answered && listed == null;   // answered but unreadable: final for this session
                capsBusy = false;
                if (answered) caps[key] = (listed, features, final); else capsFails++;
                if (final) Log.Write($"display: {label} answered with a capabilities string Daylit cannot read" + (wantsInputs ? "; no inputs are offered" : ""));
                else if (!answered && capsFails == 1) Log.Write(wantsInputs ? $"display: {label} did not report its inputs; none are offered until it does"
                                                                            : $"display: {label} did not send its capabilities; trying again later");
                else if (!answered && capsFails == CapsTries) Log.Write($"display: {label} did not send its capabilities {CapsTries} times; asking again after the next display change or wake");
                else if (listed != null && wantsInputs) Log.Write($"display: {label} lists inputs " + (listed.Count == 0 ? "none" : string.Join(", ", listed)));
                done();
                if (!alive()) return;
                if (answered) { ProbeVolume(features, done, alive); return; }
                EnsureCaps(done, alive);   // the next try waits its own delay inside
            }
            if (ui != null) ui.Post(Finish, null); else Finish(null);
        });
    }
    /// Runs `alive` on the UI thread (where the monitor list lives) and returns its answer.
    static Task<bool> OnUi(SynchronizationContext? ui, Func<bool> alive) {
        if (ui == null) return Task.FromResult(alive());
        var t = new TaskCompletionSource<bool>();
        ui.Post(_ => { try { t.SetResult(alive()); } catch { t.SetResult(false); } }, null);
        return t.Task;
    }

    // Speaker volume (VCP 0x62, VolumeRule): offered only when the capabilities list it (or cannot be read) AND a read
    // of the volume answers with a value on the monitor's own scale. The read runs in the background, never in the
    // tick; one that fails is tried twice more, at least 30 s apart, when the monitor is next looked at.
    int? volume;
    bool volumeBusy; int volumeTries; DateTime volumeTriedAt;
    /// The volume the monitor last confirmed, in percent; null when it has none to offer (or refused DDC).
    public int? Volume { get => Reads == ReadState.Silent ? null : volume; set => volume = value; }   // set: snapshots only
    /// The newest volume asked for (slider or keys) that has not failed: the next key press steps from it.
    public int? VolumeAsked;
    void ProbeVolume(HashSet<int>? features, Action done, Func<bool> alive) {
        if (volume != null || volumeBusy || volumeTries >= 3 || DateTime.UtcNow - volumeTriedAt < TimeSpan.FromSeconds(30)) return;
        if (!VolumeRule.Offered(features, true)) return;   // not listed: never asked
        volumeBusy = true; volumeTries++; volumeTriedAt = DateTime.UtcNow;
        var key = Key; var label = Label; var ui = SynchronizationContext.Current;
        Task.Run(() => {
            int? pct = null;
            try { if (Ddc.GetVolume(key) is var (c, m)) pct = VolumeRule.Percent(c, m); } catch { }
            void Finish(object? _) {
                volumeBusy = false;
                if (!alive()) return;   // unplugged (or reshuffled) during the read
                if (VolumeRule.Offered(features, pct != null)) {
                    volume = pct;
                    Log.Write($"display: {label} has a speaker volume, now {pct}%");
                    done();
                } else if (volumeTries == 1 && features != null) Log.Write($"display: {label} lists a volume but did not report it; it is not offered");
            }
            if (ui != null) ui.Post(Finish, null); else Finish(null);
        });
    }

    // Volume writes: one at a time, always the newest value, and at most one every 150 ms so a drag does not flood
    // DDC (the last value of a drag is always sent). A failed write leaves Volume where the monitor last confirmed.
    static readonly TimeSpan volumeGap = TimeSpan.FromMilliseconds(150);
    readonly object volumeLock = new();
    int? volumeWant; bool volumeWriting, volumeFailing;
    /// Sends `v` soon (Ddc.SetVolume finds the monitor again by its device path) and calls `done` on the UI thread
    /// with what the monitor said.
    public void WriteVolumeSoon(int v, Action<bool> done) {
        VolumeAsked = v;
        var ui = SynchronizationContext.Current; var key = Key;
        lock (volumeLock) { volumeWant = v; if (volumeWriting) return; volumeWriting = true; }
        Task.Run(async () => {
            var last = DateTime.MinValue;
            while (true) {
                var wait = last + volumeGap - DateTime.UtcNow;
                if (wait > TimeSpan.Zero) await Task.Delay(wait);
                int x;
                lock (volumeLock) { if (volumeWant is not int w) { volumeWriting = false; return; } x = w; volumeWant = null; }
                last = DateTime.UtcNow;
                bool ok; try { ok = Ddc.SetVolume(key, x); } catch { ok = false; }
                if (ui != null) ui.Post(_ => Record(ok, x), null); else Record(ok, x);
            }
        });
        void Record(bool ok, int sent) {
            bool newer; lock (volumeLock) newer = volumeWant != null;
            if (ok) volume = sent;
            else if (!newer) VolumeAsked = null;   // the next key press steps from what the monitor confirmed
            if (ok == volumeFailing) {
                volumeFailing = !ok;
                Log.Write(ok ? $"display: {Label} takes volume again" : $"display: {Label} did not take volume {sent}%, or it is not the same single monitor any more");
            }
            done(ok);
        }
    }
    public double[]? HaLevels;                 // Home Assistant's last raw row [day, blindDown, night, nightLights] (-1: none), merged with the local levels each tick in the sun fallback
    public double Day => Spec?.Day ?? Config.DefaultDay;
    public double BlindDown => Spec?.BlindDown ?? Config.DefaultBlindDown;
    public double Night => Spec?.Night ?? Config.DefaultNight;
    public double? NightLights => Spec?.NightLights;
    /// The local levels: [day, blindDown, night], with nightLights as a fourth when the config sets it.
    public double[] LocalLevels => NightLights is double nl ? new[] { Day, BlindDown, Night, nl } : new[] { Day, BlindDown, Night };

    /// Software brightness (SoftDim): config `softwareDim`, the display not in HDR (gamma ramps do nothing there), and no
    /// DDC/CI answer (the last read failed and the monitor is not one that takes writes without reporting).
    /// Then the picture is all Daylit changes on this monitor.
    public bool Soft => Spec?.SoftwareDim == true && !D.Hdr && noDdc;
    /// A monitor that never answers DDC/CI, with HDR off: the that never answers DDC/CI, with HDR off. The settings box is shown for it (config or not).
    public bool SoftCapable => !D.Hdr && noDdc;
    volatile bool noDdc;   // set by Read (SoftDim.NoHardware): DDC/CI has not answered for a while and the monitor never did
    int readFails;         // DDC reads in a row that failed
    volatile bool softActive;   // a ramp of software brightness is installed (not one for dimBelow)
    int? softWant;              // the level software brightness last took: put back if the ramp is lost
    bool softStarted;           // the level from before a restart was put back
    /// DDC came back (or software brightness was turned off): the hand-set bookkeeping on the software scale is void.
    public volatile bool ControlChanged;
    /// Config reload: nothing of software brightness is carried over (the ramp itself is restored by the caller).
    public void ResetSoft() { HdrViaDdc = false; sdrFails = 0; SdrFailing = false; softActive = false; softWant = null; softStarted = false; noDdc = false; readFails = 0; }
    /// Software dimming in force for this monitor: below the monitor's lowest level (DimBelow), or all of the scale
    /// when it is Soft (SoftDim.MaxDepth). The config value, 0 in HDR (gamma ramps do nothing there), and less once
    /// Windows has refused a ramp that dark.
    public double Dim {
        get {
            if (D.Hdr) return 0;
            double cfg = Soft ? SoftDim.MaxDepth : DimBelow.Effective(Spec?.DimBelow);
            return learned >= 0 && learnedFor == cfg ? Math.Min(cfg, learned) : cfg;
        }
    }
    /// Windows refused the ramp: try less next time (DimBelow.NextAfterRefusal).
    void Refused() {
        double was = Dim;
        learnedFor = Soft ? SoftDim.MaxDepth : DimBelow.Effective(Spec?.DimBelow); learned = Soft ? SoftDim.NextAfterRefusal(was) : DimBelow.NextAfterRefusal(was);
        CapChanged = true;
        Log.Write($"display: {Label} refused software dimming of {was:0}%; it may go down to {learned:0}% from now on (see docs/setup.md#dim-below-minimum)");
    }

    /// The monitor's level as a position on its scale: DDC or SDR white level, with the picture factor in force.
    public int? Read() {
        if (D.Hdr) {
            noDdc = false; LeaveSoft();
            if (HdrViaDdc) return Ddc.Get(D.Gdi);
            if (Native.GetSdrRaw(D) is not uint raw) return null;
            // What Windows really holds decides: above the slider's top is a boost (kept on record so it can be undone, and ended
            // by the tick when none is wanted); at or below it there is none, whatever was thought.
            BoostRaw = SdrWhite.ExtraOf(raw);
            if (BoostRaw > 0) BoostRecord.Note(D); else BoostRecord.Clear(Key);
            return SdrWhite.ToPercent(raw);
        }
        if (Gamma.Applied(D) < 1) Gamma.Verify(D);   // another program may have replaced the ramp
        if (Ddc.Get(D.Gdi) is int h) { noDdc = false; readFails = 0; LeaveSoft(); return DimBelow.Scale(h, Gamma.Applied(D), Dim); }
        readFails++;
        noDdc = SoftDim.NoHardware(readFails, Reads == ReadState.Readable, Reads == ReadState.WriteOnly, WriteFailing, noDdc);   // latched: a soft write that works must not undo it
        if (!Soft) { LeaveSoft(); return null; }
        if (!softStarted) {   // after a restart the picture is at full light but the saved hold remembers a level: put it back
            softStarted = true;
            if (SoftDim.StartLevel(LastSet) is int start) WriteSoft(start);
        }
        if (Gamma.IsStopped(D)) softWant = null;   // another program keeps changing the ramp: hands off
        // Something took the ramp off: put the level back rather than let the full picture read as a change by hand.
        else if (softWant is int w && Gamma.Applied(D) >= 1 && SoftDim.Factor(w, Dim) < 1) WriteSoft(w);
        return SoftDim.Scale(Gamma.Applied(D), Dim);   // the factor in force is the level
    }
    /// DDC answers again (or the box was turned off): the ramp goes back before the hardware level is read or set, and
    /// what was held on the software scale is void, so the jump is not read as a level set by hand.
    void LeaveSoft() {
        if (!softActive) return;
        Gamma.Restore(D); softActive = false; softWant = null; softStarted = false; ControlChanged = true;
        Log.Write($"display: {Label} no longer uses software brightness");
    }
    /// An automatic level; false when the monitor did not take it. `extraRaw` (HdrBoost.ExtraRaw) is the HDR boost above
    /// the slider's top: only a level of 100 on the SDR white level takes it, through the same write and read-back as any level.
    /// A boost Windows does not keep is logged once, replaced by the plain level and not tried again for this monitor until a
    /// display change or a config reload (never a reason to leave the SDR white level for DDC/CI).
    public bool Write(int v, int extraRaw = 0) {
        int extra = D.Hdr && !HdrViaDdc && v >= 100 && !BoostRefused ? Math.Clamp(extraRaw, 0, SdrWhite.MaxExtraRaw) : 0;
        if (extra > 0) {
            // Marked before the write, under the same lock as quit's restore: a crash after it can be undone at the next
            // start, and nothing is boosted once the app is quitting.
            switch (BoostRecord.TryBoost(D, v, extra)) {
                case true:
                    if (extra != BoostRaw) Log.Write($"hdr boost: {Label} asks for +{extra / 1000.0 * 80:0} nits above the slider's top (SDR white level {SdrWhite.RawMax + extra})");
                    BoostRaw = extra; sdrFails = 0; SdrFailing = false;
                    return true;
                case null: return false;   // quitting
                default:
                    BoostRefused = true;
                    Log.Write($"hdr boost: Windows did not keep SDR white level {SdrWhite.RawMax + extra} for {Label} (it reports {Native.GetSdrRaw(D)?.ToString() ?? "unknown"}); keeping the slider's top and not trying the boost again until a display change or reload");
                    break;
            }
        }
        bool ok = D.Hdr ? WriteHdr(v) : Soft ? WriteSoft(v) : WriteScale(v);
        if (ok) {
            if (BoostRaw > 0) Log.Write($"hdr boost: {Label} back at the plain level");
            BoostRaw = 0; BoostRecord.Clear(Key);
        }
        return ok;
    }
    /// The HDR boost Daylit last put above the slider's top (HdrBoost.ExtraRaw units); 0 = none.
    public int BoostRaw;
    public bool BoostRefused;          // Windows did not keep a boosted level: no more boost for this monitor until ResetBoost
    public bool BoostHeldFirst = true; // a new monitor object (start, replug): a level set by hand before cannot be told apart, so no boost until the target changes
    public bool HandSet;               // moved with the slider, keys or a link since the last tick (the tick turns it into BoostHeldAt)
    public int? BoostHeldAt;           // a hand-set level: no boost until the automatic target is no longer this one (HdrBoost.StillHeld)
    double? peak; bool peakFailed;
    /// The display's reported peak light in nits (Dxgi), asked only when `hdrBoost` is set and not for a display that shares its source
    /// with another. A failed answer is not kept past the next display change, HDR toggle or reload (ResetBoost).
    public double? PeakNits() {
        if (!D.Hdr || HdrViaDdc || BoostRefused || D.SharedGdi || HdrBoost.Effective(Spec?.HdrBoost) <= 0) return null;
        if (peak == null && !peakFailed) {
            peak = Dxgi.PeakNits(D.Gdi); peakFailed = peak == null;
            Log.Write($"hdr boost: {Label} reports a peak of {(peak is double p ? $"{p:0} nits" : "unknown (no boost)")}");
        }
        return peak;
    }
    /// Forget what was learned about the boost (a refusal, the peak): after a display change, an HDR toggle or a reload.
    public void ResetBoost() { BoostRefused = false; peak = null; peakFailed = false; }
    /// Puts the plain white level back and forgets the boost record. Failing while HDR is on keeps the record, so quit and the next start try again.
    public void RestoreBoost() {
        if (BoostRaw == 0 && !BoostRecord.Has(Key)) return;
        bool ok = Native.SetSdr(D, 100);
        BoostRaw = 0;
        if (ok) BoostRecord.Clear(Key); else BoostRecord.Unplugged(Key);   // refused (or HDR off): kept, and put right when it can be
    }
    /// The SDR white level was asked for and Windows did not keep it (the panel says so).
    public volatile bool SdrFailing;
    /// With HDR on, DDC/CI is used because Windows kept none of the SDR white levels asked for (see WriteHdr).
    public volatile bool HdrViaDdc;
    int sdrFails;
    /// The control brightness goes through now, as the log and `--list-monitors` name it.
    public string Control => D.Hdr ? (HdrViaDdc ? "ddc" : "sdr-white-level") : Soft ? "software" : "ddc";
    /// HDR on: the SDR white level, read back after each write. When Windows keeps none of two levels in a row, the
    /// monitor is tried over DDC/CI instead (some accept it in HDR) and the log says so; a display change, HDR toggle or reload tries the SDR level again.
    bool WriteHdr(int v) {
        if (!HdrViaDdc) {
            if (Native.SetSdr(D, v)) { sdrFails = 0; SdrFailing = false; return true; }
            if (!SdrWhite.GiveUp(++sdrFails)) { SdrFailing = true; return false; }
            HdrViaDdc = true;
            Log.Write($"hdr: {Label} did not keep the SDR white level twice in a row; trying DDC/CI instead until the next display change or reload");
        }
        bool ok = Ddc.Set(D.Gdi, v);
        SdrFailing = !ok;
        return ok;
    }
    /// Software brightness: only the picture changes. A refused ramp is a failed write (and the depth shrinks, see Refused).
    bool WriteSoft(int v) {
        if (Gamma.IsStopped(D)) return true;   // off for this display on purpose (see Gamma.Verify): not a failed write
        // A refused ramp steps back to the next depth Windows allows right away, so the picture never jumps to full light.
        for (int tries = 0; tries < 12; tries++) {
            double f = SoftDim.Factor(v, Dim);
            if (f == Gamma.Applied(D)) { softWant = v; softActive = f < 1; return true; }
            var r = Gamma.Apply(D, f);
            if (r == Gamma.Put.Ok) { softWant = v; softActive = f < 1; return true; }
            if (r == Gamma.Put.Stopped) return true;
            if (r != Gamma.Put.Refused) return false;   // a transient failure is not a reason to dim less
            Refused();
        }
        return false;
    }
    /// `v` is a position on the scale: the hardware level over DDC, plus a picture factor below the hardware's lowest.
    /// Darker: the picture first, then the hardware; brighter: the other way round. A refused picture step is a failed
    /// write, and with the picture first the hardware stays where it was.
    bool WriteScale(int v) {
        string gdi = D.Gdi;
        var (hw, f) = DimBelow.Split(v, Dim);
        bool darker = f < Gamma.Applied(D);
        bool Picture() {
            if (f == Gamma.Applied(D)) return true;
            var r = Gamma.Apply(D, f);
            if (r is Gamma.Put.Ok or Gamma.Put.Stopped) return true;
            if (r == Gamma.Put.Refused) Refused();   // only a refused ramp (too dark) shrinks the depth
            return false;
        }
        if (darker && !Picture()) return false;
        return Ddc.Set(gdi, hw) && (darker || Picture());
    }
    // HDR, on the UI thread (the call takes about 1 ms): a slider drag asks many times a second and every level change makes
    // Windows re-compose the screen, so writes are spaced SdrWrites.MinGapMs apart. The newest level waits for its turn
    // on a timer, so the last one of a drag is always written. Nothing here waits on another thread.
    readonly System.Diagnostics.Stopwatch hdrSince = new();
    int? hdrWant; System.Windows.Threading.DispatcherTimer? hdrTimer;
    void HdrSoon(int v, Action? reverted) {
        hdrWant = v;
        int wait = hdrSince.IsRunning ? SdrWrites.WaitMs(hdrSince.ElapsedMilliseconds) : 0;
        if (wait > 0) {
            if (hdrTimer == null) {
                hdrTimer = new System.Windows.Threading.DispatcherTimer();
                hdrTimer.Tick += (_, _) => { hdrTimer.Stop(); HdrFlush(reverted); };
            }
            if (!hdrTimer.IsEnabled) { hdrTimer.Interval = TimeSpan.FromMilliseconds(wait); hdrTimer.Start(); }
            return;
        }
        HdrFlush(reverted);
    }
    void HdrFlush(Action? reverted) {
        if (hdrWant is not int v) return;
        hdrWant = null; hdrSince.Restart();
        if (WriteHdr(v)) { BoostRaw = 0; BoostRecord.Clear(Key); }
        else { Cur = Native.GetSdr(D) ?? Cur; UserTouched = default; reverted?.Invoke(); }
    }
    /// For sliders and hotkeys: HDR applies at once; DDC is slow, so a value that arrives during a write waits
    /// for it and only the newest waiting value is sent.
    public void WriteSoon(int v, Action? reverted = null) {
        var d = D;
        HandSet = true;
        if (d.Hdr) { HdrSoon(v, reverted); return; }   // by hand: the slider's own range, no boost
        if (Soft) {   // a ramp is instant: no worker. A refused one puts the slider back where the picture really is.
            if (!WriteSoft(v)) { Cur = SoftDim.Scale(Gamma.Applied(D), Dim); UserTouched = default; Log.Write($"display: {Label} did not take software brightness {v}%; the slider is back at {Cur}%"); reverted?.Invoke(); }
            return;
        }   // a colour ramp is instant: no worker
        var ui = SynchronizationContext.Current;   // the answer is recorded on the UI thread
        lock (writeLock) { want = v; if (writing) return; writing = true; }
        Task.Run(() => {
            while (true) {
                int x, seq;
                lock (writeLock) { if (want is not int w) { writing = false; return; } x = w; want = null; seq = ++started; }
                bool ok = WriteScale(x);
                if (ui != null) ui.Post(_ => Record(ok, x, seq), null); else Record(ok, x, seq);
            }
        });
        // A monitor that never reports its level keeps the slider as its only record, so a refused write puts the
        // slider back where the monitor really is. Not over a newer value still waiting, or a slider still held.
        void Record(bool ok, int sent, int seq) {
            bool newer; lock (writeLock) newer = want != null || started != seq;
            if (Reads.RevertAfterUserWrite(ok, Applied) is int back && !newer && !Dragging) {
                Cur = back;
                UserTouched = default;   // the panel shows the model again at once, not 1.5 s after the last change
                Log.Write($"display: {Label} did not take brightness {sent}%; the slider is back at {back}%");
                reverted?.Invoke();
            }
            Applied = ReadRules.AppliedAfter(ok, sent, Applied);
            var after = Reads.AfterUserWrite(ok);
            if (after == Reads) return;
            Reads = after;
            Log.Write(after == ReadState.WriteOnly ? $"display: {Label} accepts brightness but doesn't report it (write-only)"
                                                   : $"display: {Label} did not accept a brightness change");
        }
    }

    public static MonitorConfig? Match(Display d, MonitorConfig[]? specs) =>
        specs != null && MonitorMatch.Best(d.Friendly, specs.Select(s => s.Match)) is int i ? specs[i] : null;
}

/// Turning a monitor's picture off while its USB hub stays on (DisplayOff.cs has the rules and the state file format).
/// The display is taken out of the desktop: Windows stops sending it a signal, so the monitor goes to standby the way
/// it does with the computer asleep, and its hub (webcam, microphone, Ethernet) keeps power. The monitor's own power
/// button and the DDC power code (0xD6) would switch the hub off too, so neither is ever used.
/// The change is for this session only (Native.Detach: SetDisplayConfig without saving to Windows' layout database),
/// so a restart or a new sign-in brings the display back by itself. Daylit brings it back when it quits, when nothing
/// else shows a desktop, and at the next start after a crash (the state file is %LOCALAPPDATA%\Daylit\display-off.json,
/// written before every change). Everything here is slow and broadcasts a display change to every window: callers run
/// it off the UI thread, except at exit, where no other thread may be waiting for the UI.
static class ScreenOff {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DisplayDevice {
        public uint Cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public uint StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string? device, uint i, ref DisplayDevice dd, uint flags);
    const uint PRIMARY = 0x4;

    // `op` is held for a whole change (seconds); `gate` only for a quick look at the list, so the UI thread never waits
    // behind a change that is broadcasting to its windows.
    static readonly object op = new(), gate = new();
    static readonly DisplayOffList list = new();
    static readonly string File_ = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", "display-off.json");

    // One rule clears an entry: its monitor (by device path) is seen active in two enumerations in a row, both taken at
    // least 10 s after the last change Daylit made to it. Nothing else does: not a restore that Windows accepted, not
    // one sighting right after a change (a detach can still be completing), not the boot (a stale entry after a
    // restart is harmless: the monitor is seen active and the entry clears). Per entry, in memory only:
    //  - On: Daylit wants it back (Turn on, quit, a crashed run's file, no other screen left); while it is not seen
    //    active it is attached again, at most every 10 s. Off: held off on purpose.
    //  - Changed: the last detach or attach Daylit made; Shown: the last enumeration since then saw it active;
    //    Streak: settled enumerations in a row that saw it active.
    sealed class Track { public bool On; public DateTime Changed; public bool Shown; public int Streak; public string? LastWhy; }
    static readonly Dictionary<string, Track> track = [];
    static readonly TimeSpan Settle = TimeSpan.FromSeconds(10);
    static Track TrackOf(string key) => track.TryGetValue(key, out var t) ? t : track[key] = new Track { Changed = DateTime.UtcNow };

    /// Every entry, also one that is back but not settled yet.
    public static List<DisplayOffEntry> Entries { get { lock (gate) return list.Entries.ToList(); } }
    /// The entries whose screen is not seen active: what the menus offer to turn on, what counts as off for the rules.
    public static List<DisplayOffEntry> Off { get { lock (gate) return list.Entries.Where(e => !TrackOf(e.Key).Shown).ToList(); } }
    public static bool AnyOff { get { lock (gate) return list.Entries.Any(e => !TrackOf(e.Key).Shown); } }
    public static bool IsEmpty { get { lock (gate) return list.IsEmpty; } }
    /// Some screen Daylit wants back does not show yet (RetryWanted has work).
    public static bool AnyWanted { get { lock (gate) return list.Entries.Any(e => TrackOf(e.Key) is { On: true, Shown: false }); } }
    /// Something on the list is not settled yet: worth enumerating again soon (the controller's short timer).
    public static bool NeedsWatching {
        get { lock (gate) return list.Entries.Select(e => TrackOf(e.Key)).Any(t => t.On || t.Streak > 0 || DateTime.UtcNow - t.Changed < 3 * Settle); }
    }

    /// The screens that show a desktop: attached and not a duplicate (two displays on one source cannot be taken out
    /// alone, so neither counts). The ones Daylit turned off are not attached, so they are not here.
    public static List<string> Active(IReadOnlyList<Display> all) =>
        all.GroupBy(d => d.Gdi).Where(g => g.Count() == 1).Select(g => g.First().Key).ToList();

    /// The GDI name of the main display, or null.
    public static string? PrimaryGdi() {
        for (uint i = 0; ; i++) {
            var a = new DisplayDevice { Cb = (uint)Marshal.SizeOf<DisplayDevice>() };
            if (!EnumDisplayDevicesW(null, i, ref a, 0)) return null;
            if ((a.StateFlags & PRIMARY) != 0) return a.DeviceName;
        }
    }

    static Native.SavedPath? Parse(string restore) {
        try { return System.Text.Json.JsonSerializer.Deserialize<Native.SavedPath>(restore); } catch { return null; }
    }

    /// Takes the display with this device path out of the desktop. Null when Windows took it, else why not (for the log
    /// and the caller). Refuses whatever DisplayOff.Problem refuses, and anything when the state file cannot be written
    /// first; a call Windows does not take changes nothing here.
    public static string? TurnOff(string key, string name) {
        lock (op) {
            var all = Native.ActiveDisplays();
            var d = all.FirstOrDefault(x => x.Key == key);
            List<DisplayOffEntry> before; List<string> off;
            lock (gate) { before = list.Entries.ToList(); off = list.Entries.Where(e => !TrackOf(e.Key).Shown).Select(e => e.Key).ToList(); }
            if (DisplayOff.Problem(key, d?.Internal ?? true, Active(all), off) is { } problem) {
                Log.Write($"display off: {name} not turned off: {DisplayOff.Text(problem)}");
                return DisplayOff.Text(problem);
            }
            DisplayOffEntry? entry = null; bool stored = false;
            var r = Native.Detach(key, saved => {
                entry = new DisplayOffEntry(key, name, System.Text.Json.JsonSerializer.Serialize(saved));
                // In the file before the change: a crash right after it must still bring the screen back at the next start.
                var next = new DisplayOffList(before); next.TurnedOff(entry);
                lock (gate) stored = Persist(next);
                var at = saved.Place() is { } p ? $", {p.W}x{p.H} at {p.X},{p.Y}" : "";
                var main = saved.MainKey != null ? $"; it was the main display, so another one becomes the main one first ({saved.ShiftX},{saved.ShiftY} moves to 0,0)" : "";
                if (stored) Log.Write($"display off: taking {name} ({d!.Gdi}{at}) out of the desktop{main}");
                return stored;
            }, out var why);
            if (r is not var (tried, result)) {
                if (stored) lock (gate) Persist(list);   // written for a change that was not made
                Log.Write($"display off: {name} not turned off: {why}; nothing changed");
                return why != null && why.StartsWith("it is the main display") ? "No other screen can take over as the main one, so the main screen cannot be turned off." : "Windows did not turn that screen off.";
            }
            if (!tried) {
                Log.Write($"display off: {name} not turned off: the state file could not be written, so it might not come back after a crash");
                return "Daylit could not save what it needs to turn that screen back on.";
            }
            if (result != 0) {
                lock (gate) Persist(list);
                Log.Write($"display off: Windows did not take {name} out ({result}); nothing changed");
                return "Windows did not turn that screen off.";
            }
            lock (gate) { list.TurnedOff(entry!); track[key] = new Track { On = false, Changed = DateTime.UtcNow }; Persist(list); }
            Log.Write(Gone(key) ? $"display off: {name} is off, its USB stays on" : $"display off: Windows took {name} out; it still shows for now and stays on the list");
            return null;
        }
    }

    /// For the log only: the display has left the active ones within 3 s. Nothing is cleared or recorded from this.
    static bool Gone(string key) {
        for (int i = 0; i < 12; i++) {
            if (i > 0) Thread.Sleep(250);
            if (!Native.ActiveDisplays().Any(x => x.Key == key)) return true;
        }
        return false;
    }

    /// Brings one screen back (an explicit Turn on, also while a detach may still be completing). True when Windows
    /// took the attach; the entry is cleared later, once the monitor is seen active in settled enumerations.
    public static bool TurnOn(string key) { lock (op) return Attach(key, "asked", force: true); }

    /// Every screen on the list is wanted back and attached now. Waits at most 10 s for a change under way (at exit
    /// this runs on the UI thread, which that change may be broadcasting to). Returns how many Windows did not take.
    public static int RestoreAll(string why) {
        List<string> keys; lock (gate) keys = list.Keys;
        if (keys.Count == 0) return 0;
        if (!Monitor.TryEnter(op, TimeSpan.FromSeconds(10))) { Log.Write($"display off: another change is still under way; nothing brought back ({why})"); return keys.Count; }
        try { return keys.Count(k => !Attach(k, why, force: true)); } finally { Monitor.Exit(op); }
    }

    /// Screens Daylit wants back that are not seen active are attached again, at most every 10 s each: a monitor that
    /// shows up late (a dock after start), or a detach that completed after a Turn on. Called after every enumeration.
    public static void RetryWanted() {
        List<string> keys;
        lock (gate) keys = list.Entries.Where(e => TrackOf(e.Key) is { On: true, Shown: false } t && DateTime.UtcNow - t.Changed >= Settle).Select(e => e.Key).ToList();
        if (keys.Count == 0) return;
        lock (op) foreach (var k in keys) Attach(k, "again", force: false);
    }

    /// Marks the entry wanted on and attaches it on its own monitor (Native.Attach finds it by device path). The caller
    /// holds `op`. A failure is logged when its reason changes, so a retry every 10 s does not fill the log.
    static bool Attach(string key, string why, bool force) {
        DisplayOffEntry? e; Track t;
        lock (gate) { e = list.Entry(key); if (e == null) return true; t = TrackOf(key); t.On = true; }
        string? problem; int? r;
        if (Parse(e.Restore) is not { } saved) { problem = "what Daylit saved for it cannot be read"; r = null; }
        else { r = Native.Attach(key, saved, out problem); if (r is int code && code != 0) problem = $"Windows refused ({code})"; }
        lock (gate) { t.Changed = DateTime.UtcNow; t.Shown = false; t.Streak = 0; }
        if (r == 0) {
            t.LastWhy = null;
            var now = Native.PlaceOf(key);
            Log.Write($"display off: bringing {e.Name} back ({why})" + (now is { } n ? $", {n.W}x{n.H} at {n.X},{n.Y}" : ""));
            return true;
        }
        if (force || problem != t.LastWhy) Log.Write($"display off: {e.Name} not back ({why}): {problem}; it stays on the list");
        t.LastWhy = problem;
        return false;
    }

    /// After an enumeration taken at `seenAt`: notes which entries show, and clears the ones that have settled as
    /// active (the rule above). An enumeration from before an entry's last change says nothing about it.
    public static List<DisplayOffEntry> Observe(IReadOnlyCollection<string> online, DateTime seenAt) {
        lock (gate) {
            var back = new List<DisplayOffEntry>();
            foreach (var e in list.Entries) {
                var t = TrackOf(e.Key);
                if (seenAt < t.Changed) continue;
                t.Shown = online.Contains(e.Key);
                t.Streak = !t.Shown ? 0 : seenAt - t.Changed >= Settle ? t.Streak + 1 : t.Streak;
                if (t.Streak >= 2) back.Add(e);
            }
            foreach (var e in back) { list.TurnedOn(e.Key); track.Remove(e.Key); Log.Write($"display off: {e.Name} is on again"); }
            if (back.Count > 0) Persist(list);
            return back;
        }
    }

    /// At start: the screens a Daylit that did not exit cleanly (or that quit before they had settled) left on the list
    /// are wanted back. One already active is attached as a no-op and clears once seen; one whose monitor is not here yet
    /// is tried again after every enumeration until it shows.
    public static void RecoverAfterCrash() {
        string text;
        try { if (!File.Exists(File_)) return; text = File.ReadAllText(File_); } catch (Exception e) { Log.Write("display off: " + e.Message); return; }
        var entries = DisplayOff.Decode(text);
        if (entries == null) { Log.Write("display off: the state file cannot be read; removed"); Delete(); return; }
        if (entries.Count == 0) { Delete(); return; }
        lock (gate) foreach (var e in entries) { list.TurnedOff(e); track[e.Key] = new Track { On = true, Changed = DateTime.MinValue }; }
        int left = RestoreAll("left on the list by the last run");
        Log.Write($"display off: {entries.Count} screen(s) on the list from the last run; {left} not back yet"
                  + (left > 0 ? ", tried again after every display change until each shows" : ""));
    }

    /// Written whole to a new file and moved over the old one, so a crash never leaves half a file; none when empty.
    /// False when it could not be written (or removed).
    static bool Persist(DisplayOffList l) {
        try {
            if (l.IsEmpty) { if (File.Exists(File_)) File.Delete(File_); return true; }
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            var tmp = File_ + ".tmp";
            File.WriteAllText(tmp, DisplayOff.Encode(l));
            File.Move(tmp, File_, true);
            return true;
        } catch (Exception e) { Log.Write("display off: could not save the state file: " + e.Message); return false; }
    }
    static void Delete() { try { File.Delete(File_); } catch { } }
}

sealed class ColorMemory {
    public ColorRule.Seen Profile = new(), Preset = new();
}
