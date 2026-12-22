// The Windows side of audio device priority: the active endpoints (IMMDeviceEnumerator), the attached USB devices (CfgMgr32), the
// lid, the notifications that make Daylit look again, the default-device write (IPolicyConfig) and `Daylit --mic`. The decisions are
// in Audio.cs, AudioScheduler.cs and AudioEngine.cs; mac/Sources/Daylit/AudioPriority.swift is the twin. No administrator rights.
//
// Windows has no official way to set the default device. IPolicyConfig is the undocumented interface other tools use: a Windows
// update could break it, and then Daylit leaves the device alone.
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows.Threading;
using Microsoft.Win32;
using WF = System.Windows.Forms;

namespace Daylit;

// MARK: Core Audio (the methods are in vtable order; the ones never called only hold their place)

[StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid Format; public uint Id; }
[StructLayout(LayoutKind.Sequential)] struct PropVariant { public ushort Type, R1, R2, R3; public IntPtr Value, Value2; }

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorClass { }

[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int flow, uint stateMask, out IMMDeviceCollection devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
    [PreserveSig] int RegisterEndpointNotificationCallback(IMMNotificationClient client);
    [PreserveSig] int UnregisterEndpointNotificationCallback(IMMNotificationClient client);
}

[ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceCollection {
    [PreserveSig] int GetCount(out uint count);
    [PreserveSig] int Item(uint index, out IMMDevice device);
}

[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    [PreserveSig] int Activate(ref Guid iid, int context, IntPtr parameters, out IntPtr result);
    [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
    [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
}

[ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyStore {
    [PreserveSig] int GetCount(out uint count);
    [PreserveSig] int GetAt(uint index, out PropertyKey key);
    [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
}

/// Windows calls these on its own threads.
[ComImport, Guid("7991EEC9-7E89-4D85-8390-6C703CEC60C0"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMNotificationClient {
    [PreserveSig] int OnDeviceStateChanged([MarshalAs(UnmanagedType.LPWStr)] string id, uint state);
    [PreserveSig] int OnDeviceAdded([MarshalAs(UnmanagedType.LPWStr)] string id);
    [PreserveSig] int OnDeviceRemoved([MarshalAs(UnmanagedType.LPWStr)] string id);
    [PreserveSig] int OnDefaultDeviceChanged(int flow, int role, [MarshalAs(UnmanagedType.LPWStr)] string? id);
    [PreserveSig] int OnPropertyValueChanged([MarshalAs(UnmanagedType.LPWStr)] string id, PropertyKey key);
}

/// Only posts to the UI thread: calling back into the enumerator from inside a notification can deadlock.
sealed class AudioNotifications(Dispatcher ui, Action devices, Action defaults) : IMMNotificationClient {
    int Post(Action a) { ui.BeginInvoke(a); return 0; }
    public int OnDeviceStateChanged(string id, uint state) => Post(devices);
    public int OnDeviceAdded(string id) => Post(devices);
    public int OnDeviceRemoved(string id) => Post(devices);
    public int OnDefaultDeviceChanged(int flow, int role, string? id) => Post(defaults);
    public int OnPropertyValueChanged(string id, PropertyKey key) => 0;
}

/// Reads of the system. `--mic` uses it too.
sealed class WindowsAudioSystem : IAudioSystem {
    const uint Active = 1;
    static readonly Guid Device = new("A45C254E-DF1C-4EFD-8020-67D146A850E0");
    static readonly PropertyKey FriendlyName = new() { Format = Device, Id = 14 }, EnumeratorName = new() { Format = Device, Id = 24 };
    static readonly PropertyKey FormFactor = new() { Format = new("1DA5D803-D492-4EDD-8C23-E0C0FFEE7F0E"), Id = 0 };

    [DllImport("ole32")] static extern int PropVariantClear(ref PropVariant value);
    [DllImport("cfgmgr32", CharSet = CharSet.Unicode)] static extern int CM_Get_Device_ID_List_SizeW(out uint length, string filter, uint flags);
    [DllImport("cfgmgr32", CharSet = CharSet.Unicode)] static extern int CM_Get_Device_ID_ListW(string filter, [Out] char[] buffer, uint length, uint flags);
    [DllImport("cfgmgr32", CharSet = CharSet.Unicode)] static extern int CM_Locate_DevNodeW(out uint node, string instanceId, uint flags);
    [DllImport("cfgmgr32", CharSet = CharSet.Unicode)] static extern int CM_Get_DevNode_PropertyW(uint node, ref PropertyKey key, out uint type, [Out] byte[] buffer, ref uint size, uint flags);
    static readonly PropertyKey Description = new() { Format = Device, Id = 2 };
    static readonly PropertyKey BusReportedName = new() { Format = new("540B947E-8B40-45BC-A8A2-6A0B894CBDA2"), Id = 4 };

    readonly Action<string> log;
    readonly HashSet<string> told = [];
    IMMDeviceEnumerator? enumerator;
    public bool LidClosed;   // from the lid notification; a computer without a lid never sends "closed"

    public WindowsAudioSystem(Action<string> log) => this.log = log;

    IMMDeviceEnumerator Enumerator => enumerator ??= (IMMDeviceEnumerator)new MMDeviceEnumeratorClass();

    void Note(string line) { if (told.Add(line)) log(line); }

    // eRender 0, eCapture 1: the direction comes from the flow, never from the name.
    static int Flow(AudioDirection d) => d == AudioDirection.Input ? 1 : 0;

    public AudioWorld World() => new() {
        Inputs = Devices(AudioDirection.Input), Outputs = Devices(AudioDirection.Output), Usb = UsbAttached(),
        LidClosed = LidClosed, Host = System.Net.Dns.GetHostName(),
    };

    public string? DefaultUid(AudioDirection d, AudioRole role) {
        try {
            if (Enumerator.GetDefaultAudioEndpoint(Flow(d), (int)role, out var device) < 0) return null;   // no default at all
            try { return device.GetId(out var id) < 0 ? null : id; }
            finally { Marshal.ReleaseComObject(device); }
        } catch (Exception e) { Note("audio: could not read the default device: " + e.Message); return null; }
    }

    List<AudioDevice> Devices(AudioDirection d) {
        var result = new List<AudioDevice>();
        try {
            Marshal.ThrowExceptionForHR(Enumerator.EnumAudioEndpoints(Flow(d), Active, out var devices));
            try {
                Marshal.ThrowExceptionForHR(devices.GetCount(out var count));
                for (uint i = 0; i < count; i++) {
                    if (devices.Item(i, out var device) < 0) continue;   // gone while being listed
                    try { if (Read(device) is { } found) result.Add(found); }
                    finally { Marshal.ReleaseComObject(device); }
                }
            } finally { Marshal.ReleaseComObject(devices); }
        } catch (Exception e) { Note("audio: could not list the audio devices: " + e.Message); }
        return result;
    }

    static AudioDevice? Read(IMMDevice device) {
        if (device.GetId(out var id) < 0 || device.OpenPropertyStore(0 /* STGM_READ */, out var store) < 0) return null;
        try {
            var name = Value(store, FriendlyName) as string;
            return new AudioDevice(string.IsNullOrWhiteSpace(name) ? id : name, id,
                                   AudioPriority.Transport(Value(store, EnumeratorName) as string, Value(store, FormFactor) as int?));
        } finally { Marshal.ReleaseComObject(store); }
    }

    static object? Value(IPropertyStore store, PropertyKey key) {
        if (store.GetValue(ref key, out var v) < 0) return null;
        try {
            return v.Type switch { 31 /* VT_LPWSTR */ => Marshal.PtrToStringUni(v.Value), 19 /* VT_UI4 */ => unchecked((int)v.Value.ToInt64()), _ => null };
        } finally { PropVariantClear(ref v); }
    }

    /// The vendor:product IDs of every USB device attached now, audio or not (`when.usb`); null when Windows would not list them.
    HashSet<string>? UsbAttached() => UsbInstances() is { } ids ? AudioPriority.UsbIds(ids) : null;

    /// The USB devices attached now with the name they report, for Settings → Audio's prerequisite picker. Read-only.
    public List<AudioUsbDevice> UsbDevices() => AudioSetup.UsbDevices((UsbInstances() ?? []).Select(id => (id, UsbName(id))));

    /// The product name a device gives on the bus, else Windows' description of it.
    static string? UsbName(string instanceId) {
        if (CM_Locate_DevNodeW(out var node, instanceId, 0) != 0) return null;
        foreach (var key in new[] { BusReportedName, FriendlyName, Description }) {
            var k = key;
            var buffer = new byte[1024];
            uint size = (uint)buffer.Length;
            if (CM_Get_DevNode_PropertyW(node, ref k, out var type, buffer, ref size, 0) == 0 && type == 0x12 /* DEVPROP_TYPE_STRING */)
                if (System.Text.Encoding.Unicode.GetString(buffer, 0, (int)size).TrimEnd('\0') is { Length: > 0 } name) return name;
        }
        return null;
    }

    /// Lets go of the enumerator, for a short-lived reader.
    public void Release() {
        if (enumerator != null) Marshal.ReleaseComObject(enumerator);
        enumerator = null;
    }

    string[]? UsbInstances() {
        const uint flags = 0x1 /* FILTER_ENUMERATOR */ | 0x100 /* FILTER_PRESENT */;
        // The list can grow between the two calls (CR_BUFFER_SMALL): ask again.
        for (int attempt = 0; attempt < 3; attempt++) {
            if (CM_Get_Device_ID_List_SizeW(out var length, "USB", flags) != 0) break;
            var buffer = new char[length];
            int status = CM_Get_Device_ID_ListW("USB", buffer, length, flags);
            if (status == 0) return new string(buffer).Split('\0', StringSplitOptions.RemoveEmptyEntries);
            if (status != 0x1A /* CR_BUFFER_SMALL */) break;
        }
        Note("audio: could not list the USB devices");
        return null;
    }

    /// False when Windows would not report changes: then a choice made by hand could not be told from Daylit's own.
    public bool Watch(IMMNotificationClient client) {
        try {
            if (Enumerator.RegisterEndpointNotificationCallback(client) >= 0) return true;
            Note("audio: Windows would not report device changes; the default devices are left alone until the next reload");
            return false;
        }
        catch (Exception e) { Note("audio: could not listen for device changes: " + e.Message); return false; }
    }

    public void Unwatch(IMMNotificationClient client) {
        try { enumerator?.UnregisterEndpointNotificationCallback(client); } catch (Exception e) { Note("audio: " + e.Message); }
    }
}

/// The undocumented interface behind "set as default". Only SetDefaultEndpoint is called.
[ComImport, Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPolicyConfig {
    void GetMixFormat(); void GetDeviceFormat(); void ResetDeviceFormat(); void SetDeviceFormat();
    void GetProcessingPeriod(); void SetProcessingPeriod(); void GetShareMode(); void SetShareMode();
    void GetPropertyValue(); void SetPropertyValue();
    [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
}

[ComImport, Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")] class PolicyConfigClass { }

sealed class PolicyConfigSetter : IAudioDefaultSetter {
    public void SetDefault(string uid, AudioRole role) {
        var policy = (IPolicyConfig)new PolicyConfigClass();   // throws when this Windows has no such class or interface
        try { Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(uid, (int)role)); }
        finally { Marshal.ReleaseComObject(policy); }
    }

    /// Whether the interface loads (`--mic`). Calls nothing on it.
    public static bool Loads() {
        try { var o = new PolicyConfigClass(); bool ok = o is IPolicyConfig; Marshal.ReleaseComObject(o); return ok; }
        catch (Exception) { return false; }
    }
}

/// A message-only window for the lid (GUID_LIDSWITCH_STATE_CHANGE; Windows sends the current state right after registering) and for
/// USB devices coming and going.
sealed class AudioHardwareWatch : WF.NativeWindow, IDisposable {
    [StructLayout(LayoutKind.Sequential)] struct DeviceInterfaceFilter { public int Size, DeviceType, Reserved; public Guid Class; public short Name; }
    [DllImport("user32", SetLastError = true)] static extern IntPtr RegisterPowerSettingNotification(IntPtr recipient, ref Guid setting, uint flags);
    [DllImport("user32")] static extern bool UnregisterPowerSettingNotification(IntPtr handle);
    [DllImport("user32", SetLastError = true)] static extern IntPtr RegisterDeviceNotificationW(IntPtr recipient, ref DeviceInterfaceFilter filter, uint flags);
    [DllImport("user32")] static extern bool UnregisterDeviceNotification(IntPtr handle);
    static Guid LidSwitch = new("BA3E0F4D-B817-4094-A2D1-D56379E6A0F3");

    readonly Action<bool> onLid;
    readonly Action onUsb;
    IntPtr lid, usb;

    public AudioHardwareWatch(Action<bool> onLid, Action onUsb, Action<string> log) {
        this.onLid = onLid; this.onUsb = onUsb;
        try { Register(log); } catch { Dispose(); throw; }   // a half-made watch has nobody to dispose it
    }

    void Register(Action<string> log) {
        CreateHandle(new WF.CreateParams { Parent = new IntPtr(-3) });   // HWND_MESSAGE
        lid = RegisterPowerSettingNotification(Handle, ref LidSwitch, 0 /* DEVICE_NOTIFY_WINDOW_HANDLE */);
        if (lid == IntPtr.Zero) log("audio: Windows would not report the lid; it counts as open");
        var filter = new DeviceInterfaceFilter { Size = Marshal.SizeOf<DeviceInterfaceFilter>(), DeviceType = 5 /* DEVICEINTERFACE */,
                                                 Class = new("A5DCBF10-6530-11D2-901F-00C04FB951ED") /* GUID_DEVINTERFACE_USB_DEVICE */ };
        usb = RegisterDeviceNotificationW(Handle, ref filter, 0);
        if (usb == IntPtr.Zero) log("audio: Windows would not report USB devices coming and going");
    }

    protected override void WndProc(ref WF.Message m) {
        if (m.Msg == 0x0218 /* WM_POWERBROADCAST */ && m.WParam.ToInt64() == 0x8013 && m.LParam != IntPtr.Zero) {
            if (Marshal.PtrToStructure<Guid>(m.LParam) == LidSwitch && Marshal.ReadInt32(m.LParam, 16) >= 1) onLid(Marshal.ReadByte(m.LParam, 20) == 0);
        } else if (m.Msg == 0x0219 /* WM_DEVICECHANGE */ && m.WParam.ToInt64() is 0x8000 or 0x8004) onUsb();   // arrived, removed
        base.WndProc(ref m);
    }

    public void Dispose() {
        if (lid != IntPtr.Zero) { UnregisterPowerSettingNotification(lid); lid = IntPtr.Zero; }
        if (usb != IntPtr.Zero) { UnregisterDeviceNotification(usb); usb = IntPtr.Zero; }
        if (Handle != IntPtr.Zero) DestroyHandle();
    }
}

/// What Settings → Audio reads while its page is open, and tells it when to read again. It has only the reading side, so it cannot set a
/// default. Made, used and disposed on the UI thread.
sealed class AudioPageReader : IDisposable {
    readonly WindowsAudioSystem system = new(Log.Write);
    readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(250) };   // one read for a burst of notifications
    readonly DispatcherTimer poll = new() { Interval = TimeSpan.FromSeconds(3) };            // only when Windows would not report changes
    readonly AudioNotifications client;
    readonly AudioHardwareWatch? hardware;
    readonly bool watching;
    bool disposed;

    public AudioPageReader(Dispatcher ui, Action changed) {
        void Later() { if (!disposed) { settle.Stop(); settle.Start(); } }   // a notification posted before Dispose may still arrive
        settle.Tick += (_, _) => { settle.Stop(); changed(); };
        poll.Tick += (_, _) => changed();
        client = new AudioNotifications(ui, Later, Later);
        try {
            watching = system.Watch(client);
            hardware = new AudioHardwareWatch(closed => { system.LidClosed = closed; Later(); }, Later, Log.Write);
            if (!watching) poll.Start();
        } catch {
            Dispose();   // nobody else gets this object to dispose it: the registration would stay
            throw;
        }
    }

    public AudioPageState Read() {
        string? Current(AudioDirection d) => AudioScheduler.Current([system.DefaultUid(d, AudioRole.Console), system.DefaultUid(d, AudioRole.Multimedia)]);
        return new AudioPageState(system.World(), system.UsbDevices(), Current(AudioDirection.Input), Current(AudioDirection.Output));
    }

    public void Dispose() {
        if (disposed) return;
        disposed = true;
        settle.Stop(); poll.Stop();
        if (watching) system.Unwatch(client);
        hardware?.Dispose();
        system.Release();
    }
}

/// Feeds the engine while a list is configured. Everything runs on the UI thread.
sealed class AudioController : IDisposable {
    readonly Dispatcher ui;
    readonly WindowsAudioSystem system;
    readonly AudioEngine engine;
    readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(250) };
    readonly DispatcherTimer refresh = new() { Interval = TimeSpan.FromSeconds(3) };   // a device that became usable without a notification gets its first-seen time
    AudioNotifications? client;   // kept alive for as long as it is registered
    AudioHardwareWatch? hardware;

    static double Now => Environment.TickCount64 / 1000.0;

    public AudioController(Dispatcher ui) {
        this.ui = ui;
        system = new WindowsAudioSystem(Log.Write);
        engine = new AudioEngine(system, new PolicyConfigSetter(), Log.Write);
        settle.Tick += (_, _) => Run(() => engine.Tick(Now));
        refresh.Tick += (_, _) => Run(() => engine.Refresh(Now));
    }

    public void Configure(AudioConfig? c) => Run(() => {
        if (AudioEngine.Usable(c) == null) { engine.Configure(c, Now); Uninstall(); return; }
        // Without the notifications a manual choice could not be told from Daylit's own: nothing is managed until they register.
        engine.Configure(Install() ? c : null, Now);
    });

    bool Install() {
        if (client == null) {
            var next = new AudioNotifications(ui, () => Event(AudioEvent.DeviceList), () => Run(() => engine.DefaultsMaybeChanged(Now)));
            if (!system.Watch(next)) return false;
            client = next;
            hardware = new AudioHardwareWatch(closed => { if (closed != system.LidClosed) { system.LidClosed = closed; Event(AudioEvent.Lid); } },
                                              () => Event(AudioEvent.Usb), Log.Write);
            SystemEvents.PowerModeChanged += OnPower;
            refresh.Start();
        }
        return true;
    }

    void Uninstall() {
        if (client == null) return;
        SystemEvents.PowerModeChanged -= OnPower;
        system.Unwatch(client); client = null;
        hardware?.Dispose(); hardware = null;
        refresh.Stop(); settle.Stop();
    }

    void OnPower(object? s, PowerModeChangedEventArgs e) { if (e.Mode == PowerModes.Resume) ui.BeginInvoke(() => Event(AudioEvent.Wake)); }

    void Event(AudioEvent e) => Run(() => engine.Event(e, Now));

    /// Audio must never take the app down; then the settle timer runs while a decision waits.
    void Run(Action a) {
        try { a(); } catch (Exception e) { Log.Write("audio: " + e.Message); }
        if (client != null && engine.HasPending) settle.Start(); else settle.Stop();
    }

    public void Dispose() => Uninstall();

    /// `Daylit --mic`: a dry run of the lists. Writes nothing. Null and the problems when there is nothing to report.
    public static (string? json, string problems) DryRun() {
        var (cfg, problem) = Config.Load();
        // Only the audio block counts here: an unrelated problem elsewhere in the file does not stop a dry run.
        var problems = Config.IsUnreadable(problem) ? [problem!] : cfg.Audio is { } a ? AudioPriority.Validate(a) : [];
        if (problems.Count > 0 || AudioEngine.Usable(cfg.Audio) is not { } audio)
            return (null, problems.Count > 0 ? string.Join(Environment.NewLine, problems)
                : $"no audio.inputs or audio.outputs list in {Config.DisplayPath}: Daylit never changes the default devices");
        var system = new WindowsAudioSystem(Console.Error.WriteLine);
        // The lid's state arrives as a message right after registering; a computer without a lid may send none.
        bool told = false;
        using (new AudioHardwareWatch(closed => { system.LidClosed = closed; told = true; }, () => { }, Console.Error.WriteLine))
            for (int i = 0; i < 25 && !told; i++) { WF.Application.DoEvents(); Thread.Sleep(20); }
        var report = AudioEngine.DryRun(system, audio);
        report["canSetDefault"] = PolicyConfigSetter.Loads();   // only whether the interface loads
        return (report.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }), "");
    }
}
