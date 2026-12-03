// Monitor detection and brightness control.
//  - HDR on:  Windows "SDR content brightness" (many monitors ignore DDC brightness while HDR is on).
//  - HDR off: DDC/CI brightness (VCP 0x10).
using System.Runtime.InteropServices;

namespace Daylit;

/// One active display path, as Windows sees it (DisplayConfig API).
sealed class Display {
    public string Friendly = "", Gdi = "", DevicePath = "";
    public bool Hdr, Internal;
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
        return list;
    }

    // SDR content brightness: level 1000..6000 (80..480 nits) = Settings slider 0..100.
    public static int? GetSdr(Display d) {
        var w = new WhiteGet { H = H<WhiteGet>(GET_SDR_WHITE, d.Adapter, d.TargetId) };
        if (Get(ref w) != 0 || w.Level < 1000) return null;
        return (int)Math.Round((w.Level - 1000) / 50.0, MidpointRounding.AwayFromZero);
    }
    /// True when Windows accepted the change.
    public static bool SetSdr(Display d, int v) {
        var w = new WhiteSet { H = H<WhiteSet>(SET_SDR_WHITE, d.Adapter, d.TargetId), Level = (uint)(1000 + Math.Clamp(v, 0, 100) * 50), Final = 1 };
        return Set(ref w) == 0;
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
    public const byte Brightness = 0x10, Contrast = 0x12, Input = 0x60;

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

    public int? Read() => D.Hdr ? Native.GetSdr(D) : Ddc.Get(D.Gdi);
    /// An automatic level; false when the monitor did not take it.
    public bool Write(int v) => D.Hdr ? Native.SetSdr(D, v) : Ddc.Set(D.Gdi, v);
    /// For sliders and hotkeys: HDR applies at once; DDC is slow, so a value that arrives during a write waits
    /// for it and only the newest waiting value is sent.
    public void WriteSoon(int v, Action? reverted = null) {
        var d = D;
        if (d.Hdr) { Native.SetSdr(d, v); return; }
        var ui = SynchronizationContext.Current;   // the answer is recorded on the UI thread
        lock (writeLock) { want = v; if (writing) return; writing = true; }
        Task.Run(() => {
            while (true) {
                int x, seq;
                lock (writeLock) { if (want is not int w) { writing = false; return; } x = w; want = null; seq = ++started; }
                bool ok = Ddc.Set(d.Gdi, x);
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
