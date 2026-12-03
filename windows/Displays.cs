// Monitor detection and brightness control.
//  - HDR on:  Windows "SDR content brightness" (many monitors ignore DDC brightness while HDR is on).
//  - HDR off: DDC/CI brightness (VCP 0x10).
using System.IO;
using System.Runtime.InteropServices;

namespace Daylit;

/// One active display path, as Windows sees it (DisplayConfig API).
sealed class Display {
    public string Friendly = "", Gdi = "", DevicePath = "";
    public bool Hdr, Internal;
    public bool SharedSource;   // another active display path uses the same GDI source (clone mode): DXGI cannot tell them apart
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
    [StructLayout(LayoutKind.Sequential)] struct WhiteGet { public Header H; public uint Level; }
    [StructLayout(LayoutKind.Sequential)] struct WhiteSet { public Header H; public uint Level; public byte Final; }

    [DllImport("user32")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint np, out uint nm);
    [DllImport("user32")] static extern int QueryDisplayConfig(uint flags, ref uint np, [Out] PathInfo[] paths, ref uint nm, [Out] byte[] modes, IntPtr topology);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref TargetName r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref SourceName r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref ColorInfo r);
    [DllImport("user32", EntryPoint = "DisplayConfigGetDeviceInfo")] static extern int Get(ref WhiteGet r);
    [DllImport("user32", EntryPoint = "DisplayConfigSetDeviceInfo")] static extern int Set(ref WhiteSet r);

    const int GET_SOURCE_NAME = 1, GET_TARGET_NAME = 2, GET_ADVANCED_COLOR = 9, GET_SDR_WHITE = 11;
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
                                   Hdr = Get(ref ci) == 0 && (ci.Value & 2) != 0 });
        }
        foreach (var d in list) d.SharedSource = d.Gdi != "" && list.Count(x => x.Gdi == d.Gdi) > 1;
        return list;
    }

    /// The most Daylit asks above the slider's top (raw units; 1000 = 80 nits).
    public const int MaxExtraRaw = 20000;
    // SDR content brightness: level 1000..6000 (80..480 nits) = Settings slider 0..100.
    public static int? GetSdr(Display d) => GetSdrRaw(d) is uint raw ? LevelOf(raw) : null;
    /// The raw SDR white level, as Windows reports it (above PlainTopRaw only while a boost is in force).
    public static uint? GetSdrRaw(Display d) {
        var w = new WhiteGet { H = H<WhiteGet>(GET_SDR_WHITE, d.Adapter, d.TargetId) };
        return Get(ref w) == 0 && w.Level >= 1000 ? w.Level : null;
    }
    /// The raw level of the slider's top (100), and the position a raw level shows on the slider: a boosted level reads as the top.
    public const int PlainTopRaw = 6000;
    public static int LevelOf(uint raw) => Math.Min(100, (int)Math.Round((raw - 1000) / 50.0, MidpointRounding.AwayFromZero));
    /// True when Windows accepted the change. `extraRaw` (HdrBoost.ExtraRaw) goes above the slider's top, 1000 per 80 nits.
    public static bool SetSdr(Display d, int v, int extraRaw = 0) {
        int level = 1000 + Math.Clamp(v, 0, 100) * 50 + (v >= 100 ? Math.Clamp(extraRaw, 0, MaxExtraRaw) : 0);
        var w = new WhiteSet { H = H<WhiteSet>(SET_SDR_WHITE, d.Adapter, d.TargetId), Level = (uint)level, Final = 1 };
        return Set(ref w) == 0;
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
    static readonly object gate = new();

    public static string? DeviceOf(IntPtr hMon) {
        var mi = new MonitorInfoEx { Size = Marshal.SizeOf<MonitorInfoEx>() };
        return GetMonitorInfoW(hMon, ref mi) ? mi.Device : null;
    }
    static T With<T>(string gdi, Func<IntPtr, T> f, T fallback) {
        lock (gate) {
            IntPtr hm = IntPtr.Zero;
            EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) => { if (DeviceOf(h) == gdi) hm = h; return true; }, IntPtr.Zero);
            if (hm == IntPtr.Zero || !GetNumberOfPhysicalMonitorsFromHMONITOR(hm, out uint n) || n == 0) return fallback;
            var a = new Physical[n];
            if (!GetPhysicalMonitorsFromHMONITOR(hm, n, a)) return fallback;
            try { return f(a[0].H); } finally { DestroyPhysicalMonitors(n, a); }
        }
    }
    public static int? Get(string gdi) => With<int?>(gdi, h =>
        GetVCPFeatureAndVCPFeatureReply(h, 0x10, IntPtr.Zero, out uint c, out uint m) && m > 0 && c <= m ? (int)Math.Round(c * 100.0 / m) : null, null);
    /// True when the monitor acknowledged the write. Without a readable maximum, 100 is assumed (the usual VCP 0x10 range).
    public static bool Set(string gdi, int v, byte code = Brightness) => With(gdi, h => {
        uint m = GetVCPFeatureAndVCPFeatureReply(h, code, IntPtr.Zero, out _, out uint max) && max > 0 ? max : 100;
        return SetVCPFeature(h, code, (uint)Math.Round(v * m / 100.0));
    }, false);
    public const byte Brightness = 0x10, Contrast = 0x12;
}

/// Software dimming below the monitor's lowest level (Rules.cs DimBelow): the display's gamma ramp multiplied by a
/// factor. The ramp in force is saved the first time (also in a small file, so a Daylit that was killed or crashed
/// puts it back at the next start) and the dimmed ramps are that ramp times the factor.
/// Windows does not restore a ramp when a process ends, so every exit path calls RestoreAll. It also refuses a
/// ramp that darkens the picture by much more than half (SetDeviceGammaRamp returns false) unless the policy
/// value GdiIcmGammaRange is set; a refused ramp is a failed write, never a partial one.
/// Ramps do nothing while the display is in HDR, so Mon does not use this there.
static class Gamma {
    [DllImport("gdi32", CharSet = CharSet.Unicode)] static extern IntPtr CreateDCW(string driver, string device, string? port, IntPtr data);
    [DllImport("gdi32")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32")] static extern bool GetDeviceGammaRamp(IntPtr dc, [Out] ushort[] ramp);
    [DllImport("gdi32")] static extern bool SetDeviceGammaRamp(IntPtr dc, ushort[] ramp);
    const int Size = 3 * 256;
    static readonly object gate = new();
    static readonly Dictionary<string, ushort[]> saved = new();     // by GDI device name (DISPLAY1 and so on)
    static readonly Dictionary<string, double> applied = new();
    static readonly string File_ = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", "gamma.json");

    static bool Get(string gdi, ushort[] ramp) => With(gdi, dc => GetDeviceGammaRamp(dc, ramp));
    static bool Set(string gdi, ushort[] ramp) => With(gdi, dc => SetDeviceGammaRamp(dc, ramp));
    static bool With(string gdi, Func<IntPtr, bool> f) {
        IntPtr dc = CreateDCW("DISPLAY", gdi, null, IntPtr.Zero);
        if (dc == IntPtr.Zero) return false;
        try { return f(dc); } catch { return false; } finally { DeleteDC(dc); }
    }

    /// The picture factor now in force on this display (1 = none).
    public static double Applied(string gdi) { lock (gate) return applied.GetValueOrDefault(gdi, 1.0); }

    /// Dims the display to `factor` (1 puts it back). True only when Windows took the ramp.
    public static bool Apply(string gdi, double factor) {
        lock (gate) {
            if (factor >= 1) return Restore(gdi);
            if (!saved.TryGetValue(gdi, out var orig)) {
                orig = new ushort[Size];
                if (!Get(gdi, orig)) return false;
                saved[gdi] = orig;
                Persist();   // before the first dim, so a crash after it can be undone
            }
            var ramp = new ushort[Size];
            for (int i = 0; i < Size; i++) ramp[i] = (ushort)Math.Round(orig[i] * Math.Clamp(factor, 0, 1), MidpointRounding.AwayFromZero);
            if (!Set(gdi, ramp)) { Restore(gdi); return false; }
            applied[gdi] = factor;
            return true;
        }
    }

    /// Puts one display's ramp back. True when it is back (or was never changed).
    public static bool Restore(string gdi) {
        lock (gate) {
            if (!saved.TryGetValue(gdi, out var orig)) { applied.Remove(gdi); return true; }
            if (!Set(gdi, orig)) return false;
            saved.Remove(gdi); applied.Remove(gdi); Persist();
            return true;
        }
    }

    /// Every display Daylit dimmed back to its own ramp: quit, crash and every other way out.
    public static void RestoreAll() {
        lock (gate) foreach (var gdi in saved.Keys.ToList()) Restore(gdi);
    }

    /// The dimming again, after a display change or wake that may have reset the ramps. Not what a refusal may do twice:
    /// a ramp that fails here is left to the next write.
    public static void Reapply() {
        lock (gate) foreach (var (gdi, f) in applied.ToList()) {
            if (!saved.TryGetValue(gdi, out var orig)) continue;
            var ramp = new ushort[Size];
            for (int i = 0; i < Size; i++) ramp[i] = (ushort)Math.Round(orig[i] * Math.Clamp(f, 0, 1), MidpointRounding.AwayFromZero);
            Set(gdi, ramp);
        }
    }

    /// At start: ramps a Daylit that did not exit cleanly left dimmed go back.
    public static void RecoverAfterCrash() {
        lock (gate) {
            try {
                if (!File.Exists(File_)) return;
                var left = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, ushort[]>>(File.ReadAllText(File_));
                foreach (var (gdi, ramp) in left ?? new()) if (ramp.Length == Size && Set(gdi, ramp)) Log.Write($"gamma: put {gdi} back after an unclean exit");
                File.Delete(File_);
            } catch (Exception e) { Log.Write("gamma: " + e.Message); }
        }
    }

    static void Persist() {
        try {
            if (saved.Count == 0) { File.Delete(File_); return; }
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            File.WriteAllText(File_, System.Text.Json.JsonSerializer.Serialize(saved));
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
    public ReadState Reads = ReadState.Unknown; // DDC only: does it report its level (Rules.cs)
    public bool WriteFailing;                  // the last automatic write was refused (logged once, retried each tick)
    public int? Applied;                       // DDC: the level the monitor last took (ReadRules.AppliedAfter)
    public int? ContrastSet;                    // contrast written since the last display change, wake or reload (ContrastRule)
    public volatile bool CapChanged;            // software dimming was refused and Dim got smaller: the hand-set bookkeeping on the old scale is void
    double learned = -1, learnedFor;            // the dimBelow Windows took, when it refused the configured one (learnedFor: configured then)
    /// A DDC monitor that has not reported its level yet can still be tried with the slider.
    public bool Untried => !D.Hdr && Reads == ReadState.Unknown && Cur == null;
    public bool Usable => (Cur != null || Untried) && Reads.Usable();
    // Slider and hotkey values: the newest one waiting, and whether a write is under way. One write at a time,
    // always the newest value, so the screen follows a drag as fast as DDC allows.
    readonly object writeLock = new();
    int? want; bool writing; int started;   // started: writes taken by the worker, so a completion knows a newer one began

    public Mon(Display d, MonitorConfig? spec) { D = d; Spec = spec; }
    public string Key => D.Key;
    public string Label => !string.IsNullOrWhiteSpace(Spec?.Label) ? Spec!.Label! : D.Friendly != "" ? D.Friendly : D.Gdi.Replace(@"\\.\", "");
    public bool On => Cur != null;
    public double[]? HaLevels;                 // Home Assistant's last raw row [day, blindDown, night, nightLights] (-1: none), merged with the local levels each tick in the sun fallback
    public double Day => Spec?.Day ?? Config.DefaultDay;
    public double BlindDown => Spec?.BlindDown ?? Config.DefaultBlindDown;
    public double Night => Spec?.Night ?? Config.DefaultNight;
    public double? NightLights => Spec?.NightLights;
    /// The local levels: [day, blindDown, night], with nightLights as a fourth when the config sets it.
    public double[] LocalLevels => NightLights is double nl ? new[] { Day, BlindDown, Night, nl } : new[] { Day, BlindDown, Night };

    /// Software dimming below the monitor's lowest level in force for this monitor (DimBelow): the config value, 0 in HDR
    /// (gamma ramps do nothing there), and less once Windows has refused a ramp that dark.
    public double Dim {
        get {
            if (D.Hdr) return 0;
            double cfg = DimBelow.Effective(Spec?.DimBelow);
            return learned >= 0 && learnedFor == cfg ? Math.Min(cfg, learned) : cfg;
        }
    }
    /// Windows refused the ramp: try less next time (DimBelow.NextAfterRefusal).
    void Refused() {
        double was = Dim;
        learnedFor = DimBelow.Effective(Spec?.DimBelow); learned = DimBelow.NextAfterRefusal(was);
        CapChanged = true;
        Log.Write($"display: {Label} refused software dimming of {was:0}%; it may go down to {learned:0}% from now on (see docs/setup.md#dim-below-minimum)");
    }

    /// The monitor's level as a position on its scale: DDC or SDR white level, with the picture factor in force.
    public int? Read() {
        if (!D.Hdr) return Ddc.Get(D.Gdi) is int h ? DimBelow.Scale(h, Gamma.Applied(D.Gdi), Dim) : null;
        if (Native.GetSdrRaw(D) is not uint raw) return null;
        // What Windows really holds decides: above the slider's top is a boost (kept on record so it can be undone, and ended
        // by the tick when none is wanted); at or below it there is none, whatever was thought.
        BoostRaw = (int)Math.Max(0, (long)raw - Native.PlainTopRaw);
        if (BoostRaw > 0) BoostRecord.Note(D); else BoostRecord.Clear(Key);
        return Native.LevelOf(raw);
    }
    /// An automatic level; false when the monitor did not take it. `extraRaw` (HdrBoost.ExtraRaw) is the HDR boost above
    /// the slider's top: only a level of 100 takes it. A refused boost is replaced by the plain level and not tried again
    /// for this monitor until a display change or a config reload.
    public bool Write(int v, int extraRaw = 0) {
        if (!D.Hdr) {
            bool done = WriteScale(v);
            if (done) BoostRaw = 0;
            return done;
        }
        int extra = v >= 100 && !BoostRefused ? Math.Clamp(extraRaw, 0, Native.MaxExtraRaw) : 0;
        if (extra > 0) {
            // Marked before the write, under the same lock as quit's restore: a crash after it can be undone at the next
            // start, and nothing is boosted once the app is quitting.
            switch (BoostRecord.TryBoost(D, v, extra)) {
                case true:
                    if (extra != BoostRaw) Log.Write($"hdr boost: {Label} asks for +{extra / 1000.0 * 80:0} nits above the slider's top (SDR white level {Native.PlainTopRaw + extra})");
                    BoostRaw = extra;
                    return true;
                case null: return false;   // quitting
                default:
                    BoostRefused = true;
                    Log.Write($"hdr boost: Windows refused SDR white level {Native.PlainTopRaw + extra} for {Label}; keeping the slider's top and not trying the boost again until a display change or reload");
                    break;
            }
        }
        bool ok = Native.SetSdr(D, v);
        if (ok) {
            if (BoostRaw > 0) Log.Write($"hdr boost: {Label} back at the slider's top");
            BoostRaw = 0; BoostRecord.Clear(Key);
        }
        return ok;
    }
    /// The HDR boost Daylit last put above the slider's top (HdrBoost.ExtraRaw units); 0 = none.
    public int BoostRaw;
    public bool BoostRefused;          // Windows refused a boosted level: no more boost for this monitor until ResetBoost
    public bool BoostHeldFirst = true; // a new monitor object (start, replug): a level set by hand before cannot be told apart, so no boost until the target changes
    public bool HandSet;               // moved with the slider, keys or a link since the last tick (the tick turns it into BoostHeldAt)
    public int? BoostHeldAt;           // a hand-set level: no boost until the automatic target is no longer this one (HdrBoost.StillHeld)
    double? peak; bool peakFailed;
    /// The display's reported peak light in nits (Dxgi), asked only when `hdrBoost` is set and not for a display that shares its source
    /// with another. A failed answer is not kept past the next display change, HDR toggle or reload (ResetBoost).
    public double? PeakNits() {
        if (!D.Hdr || BoostRefused || D.SharedSource || HdrBoost.Effective(Spec?.HdrBoost) <= 0) return null;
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
    /// `v` is a position on the scale: the hardware level over DDC, plus a picture factor below the hardware's lowest.
    /// Darker: the picture first, then the hardware; brighter: the other way round. A refused picture step is a failed
    /// write, and with the picture first the hardware stays where it was.
    bool WriteScale(int v) {
        string gdi = D.Gdi;
        var (hw, f) = DimBelow.Split(v, Dim);
        bool darker = f < Gamma.Applied(gdi);
        bool Picture() {
            if (f == Gamma.Applied(gdi)) return true;
            if (Gamma.Apply(gdi, f)) return true;
            Refused();
            return false;
        }
        if (darker && !Picture()) return false;
        return Ddc.Set(gdi, hw) && (darker || Picture());
    }
    /// For sliders and hotkeys: HDR applies at once; DDC is slow, so a value that arrives during a write waits
    /// for it and only the newest waiting value is sent.
    public void WriteSoon(int v, Action? reverted = null) {
        var d = D;
        HandSet = true;
        if (d.Hdr) { if (Native.SetSdr(d, v)) { BoostRaw = 0; BoostRecord.Clear(Key); } return; }   // by hand: the slider's own range, no boost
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
