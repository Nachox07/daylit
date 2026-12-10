// Monitor detection and brightness control.
//  - HDR on:  Windows "SDR content brightness" (many monitors ignore DDC brightness while HDR is on). Every write is
//             read back; a level Windows did not keep counts as refused (SdrWhite.Took).
//  - HDR off: DDC/CI brightness (VCP 0x10).
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Daylit;

/// One active display path, as Windows sees it (DisplayConfig API).
sealed class Display {
    public string Friendly = "", Gdi = "", DevicePath = "";
    public bool Hdr, Internal;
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

/// DDC/CI brightness through the Monitor Configuration API. All calls are serialised; they are slow.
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
    static readonly object gate = new();

    public static string? DeviceOf(IntPtr hMon) {
        var mi = new MonitorInfoEx { Size = Marshal.SizeOf<MonitorInfoEx>() };
        return GetMonitorInfoW(hMon, ref mi) ? mi.Device : null;
    }
    /// The physical monitor behind a screen name, or the fallback. The caller holds `gate`.
    static T OnPhysical<T>(string gdi, bool single, Func<IntPtr, T> f, T fallback) {
        IntPtr hm = IntPtr.Zero;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) => { if (DeviceOf(h) == gdi) hm = h; return true; }, IntPtr.Zero);
        if (hm == IntPtr.Zero || !GetNumberOfPhysicalMonitorsFromHMONITOR(hm, out uint n) || n == 0 || (single && n != 1)) return fallback;
        var a = new Physical[n];
        if (!GetPhysicalMonitorsFromHMONITOR(hm, n, a)) return fallback;
        try { return f(a[0].H); } finally { DestroyPhysicalMonitors(n, a); }
    }
    static T With<T>(string gdi, Func<IntPtr, T> f, T fallback) {
        lock (gate) return OnPhysical(gdi, false, f, fallback);
    }
    /// Runs `f` on the monitor with this device path, with the check and the operation inside one lock: the path is
    /// looked up now (a screen name can move to another monitor when a dock reconnects), no other display (a laptop
    /// panel too) may share its screen name and it must be a single physical monitor (Duplicate mode is not), or
    /// the fallback comes back and nothing was read or written.
    static T WithIdentity<T>(string key, Func<IntPtr, T> f, T fallback) {
        lock (gate) {
            var all = Native.ActiveDisplays();
            var cur = all.FirstOrDefault(d => d.Key == key);
            if (cur == null || all.Count(d => d.Gdi == cur.Gdi) != 1) return fallback;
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
    public const byte Brightness = 0x10, Contrast = 0x12, Input = 0x60, ColorPreset = 0x14;

    /// The monitor's MCCS capabilities string (the raw buffer; InputRule.Capabilities cuts it at the first NUL), or
    /// null when it does not answer or the monitor is not exactly the one with this device path. The reply takes
    /// seconds and the lock is held for it, so a brightness write waits; it runs on a background thread, only for
    /// monitors whose config lists `inputs`, and once per device path per session after it succeeds.
    public static string? CapabilitiesString(string key) => WithIdentity<string?>(key, h => {
        if (!GetCapabilitiesStringLength(h, out uint len) || len == 0 || len > 16384) return null;
        var buf = new byte[len];
        return CapabilitiesRequestAndCapabilitiesReply(h, buf, len) ? System.Text.Encoding.ASCII.GetString(buf) : null;
    }, null);

    /// Switches the monitor's input (VCP 0x60). Callers send only values from `InputRule.Choices`: nothing here may
    /// guess one. True when the monitor acknowledged the write.
    public static bool SetInput(string key, int v) => InputRule.Valid(v) && WithIdentity(key, h => SetVCPFeature(h, Input, (uint)v), false);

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

    // Inputs (VCP 0x60), opt-in: only a monitor whose config has `inputs` is asked for its capabilities string (in the
    // background, a few seconds after it is seen). Until that read succeeded nothing is offered, so no value is ever
    // sent that the monitor was not seen to list. The answer is kept by the monitor's identity (its device path), so a
    // reconnect does not lose it; a failed read is tried again after 10 s, 60 s, then every 5 minutes.
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, (List<int>? Listed, DateTime At, int Fails, bool Final)> inputLists = new();
    static readonly TimeSpan[] inputRetry = [TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(60), TimeSpan.FromMinutes(5)];
    bool inputsBusy;
    bool WantsInputs => Spec?.Inputs?.Any(c => c?.Value != null) == true;
    /// The inputs to offer and send (InputRule): the configured ones the monitor also lists; none for a monitor that
    /// refused DDC or whose list is not known yet.
    public List<InputChoice> Inputs =>
        WantsInputs && Reads != ReadState.Silent && inputLists.TryGetValue(Key, out var e) && e.Listed != null ? InputRule.Choices(e.Listed, Spec!.Inputs) : [];
    /// Reads the capabilities when they are wanted and not known, then calls `done` on the UI thread. A failed read
    /// is tried again by its own timer (10 s, 60 s, then every 5 minutes) while `alive` says the monitor is still here,
    /// so it does not depend on the tick or on Automatic being on.
    public void EnsureInputs(Action done, Func<bool> alive) {
        if (!WantsInputs || inputsBusy) return;
        if (inputLists.TryGetValue(Key, out var e)) {
            if (e.Listed != null || e.Final) return;   // read, or answered with a string that cannot be read: asking again would say the same
            if (DateTime.UtcNow - e.At < inputRetry[Math.Clamp(e.Fails, 1, inputRetry.Length) - 1]) return;
        }
        inputsBusy = true;
        var key = Key; var label = Label; var ui = SynchronizationContext.Current;
        Task.Run(async () => {
            await Task.Delay(3000);
            List<int>? listed = null; bool answered = false;
            try { if (Ddc.CapabilitiesString(key) is { } text) { answered = true; listed = InputRule.Capabilities(text); } } catch { }
            void Finish(object? _) {
                int fails = listed != null ? 0 : (inputLists.TryGetValue(key, out var old) ? old.Fails : 0) + 1;
                bool final = answered && listed == null;   // answered but unreadable: final for this session
                inputLists[key] = (listed, DateTime.UtcNow, fails, final);
                inputsBusy = false;
                if (listed != null || final || fails == 1)
                    Log.Write(final ? $"display: {label} answered with a capabilities string Daylit cannot read; no inputs are offered"
                              : listed == null ? $"display: {label} did not report its inputs; none are offered until it does"
                              : $"display: {label} lists inputs " + (listed.Count == 0 ? "none" : string.Join(", ", listed)));
                done();
                if (listed != null || final) return;
                var wait = inputRetry[Math.Min(fails, inputRetry.Length) - 1] + TimeSpan.FromMilliseconds(200);
                _ = Task.Delay(wait).ContinueWith(_ => {
                    void Again(object? __) { if (alive()) EnsureInputs(done, alive); }
                    if (ui != null) ui.Post(Again, null); else Again(null);
                });
            }
            if (ui != null) ui.Post(Finish, null); else Finish(null);
        });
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

sealed class ColorMemory {
    public ColorRule.Seen Profile = new(), Preset = new();
}
