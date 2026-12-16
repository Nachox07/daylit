// Microphone priority (macOS only, config key `micPriority`): keeps the default input on the best available entry of the list.
// The decisions are in DaylitCore/Mic.swift. This file reads the inputs (CoreAudio), the attached USB devices (IOKit) and the
// lid, listens for changes, and sets the default input. Without the key Daylit never touches the default input.
//
// It re-picks only after an event (an input or a USB device came or went, the lid moved, the Mac woke, the config changed, or
// Daylit's own USB Power switch finished), a second after the last one so a burst makes one decision. A change of the default
// input by itself is never an event: a choice made in Sound settings stays until the next event.
import AppKit
import Combine
import CoreAudio
import DaylitCore
import IOKit

/// Reads of the system, with no state of their own. `--mic` uses them too, and writes nothing.
enum MicSystem {
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    private static func hasInput(_ id: AudioObjectID) -> Bool {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }

    private static func transport(_ id: AudioObjectID) -> MicTransport {
        var a = address(kAudioDevicePropertyTransportType)
        var t: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &t) == noErr else { return .other }
        switch t {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeVirtual: return .virtual
        default: return .other
        }
    }

    /// Every device that has an input, with its CoreAudio ID.
    static func inputs() -> [(id: AudioObjectID, input: MicInput)] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard hasInput(id), let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return (id, MicInput(name: string(id, kAudioObjectPropertyName) ?? uid, uid: uid, transport: transport(id)))
        }
    }

    static func defaultInputID() -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// The only write of this feature.
    static func setDefaultInput(_ id: AudioObjectID) -> OSStatus {
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        var v = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &v)
    }

    /// The vendor:product IDs of the USB devices attached now (lowercase, `0fd9:0070`).
    static func usbAttached() -> Set<String> {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out = Set<String>()
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            func number(_ k: String) -> Int? { (IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue }
            if let v = number("idVendor"), let p = number("idProduct"), (0...0xFFFF).contains(v), (0...0xFFFF).contains(p) {
                out.insert(String(format: "%04x:%04x", v, p))
            }
        }
        return out
    }
}

@MainActor final class MicController {
    static let shared = MicController()
    private(set) var list: [MicPriorityEntry]?
    private var installed = false
    private var generation = 0
    private var lid = false
    private var watch: Timer?
    private var usbBusy: AnyCancellable?
    private var pending: String?

    /// A new config: an invalid list is logged and ignored (as `usbSwitch`); no list means the input is left alone.
    func configure(_ l: [MicPriorityEntry]?) {
        var next = l
        if let l, let why = MicPriority.validate(l) { Log.write("mic: ignored: \(why)"); next = nil }
        if next?.isEmpty == true { next = nil }
        let changed = next != list
        list = next
        guard next != nil else { generation += 1; watch?.invalidate(); watch = nil; return }   // drops a pick that was waiting
        install()
        startWatch()
        if changed { schedule("config") }
    }

    private func install() {
        guard !installed else { return }
        installed = true
        let queue = DispatchQueue.main
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, queue) { _, _ in
            MainActor.assumeIsolated { MicController.shared.schedule("inputs changed") }
        }
        // USB devices attaching or leaving (the callback runs on the main queue). Each notification needs its iterator drained to arm it.
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, queue)
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            let drain: IOServiceMatchingCallback = { _, iterator in
                while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }
                MainActor.assumeIsolated { MicController.shared.schedule("USB changed") }
            }
            if IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostDevice"), drain, nil, &it) == KERN_SUCCESS {
                while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MicController.shared.schedule("wake") }
        }
        // Daylit's own Webcam & Mic switch: the pick follows once it has finished (the USB notifications above see the devices
        // come and go too, and the settle delay joins them into one decision).
        usbBusy = UsbSwitchController.shared.$busy.removeDuplicates().dropFirst().filter { !$0 }.sink { _ in
            MainActor.assumeIsolated { MicController.shared.schedule("USB Power switched") }
        }
    }

    /// The lid has no notification Daylit already listens to: look at it every 3 s, only while a list is set.
    private func startWatch() {
        guard watch == nil else { return }
        lid = ScreenOff.lidClosed()
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { MicController.shared.checkLid() }
        }
    }

    private func checkLid() {
        let now = ScreenOff.lidClosed()
        if now != lid { lid = now; schedule(now ? "lid closed" : "lid opened") }
    }

    /// One decision a second after the last event.
    func schedule(_ why: String) {
        guard list != nil else { return }
        generation += 1
        let mine = generation
        pending = why
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated { if MicController.shared.generation == mine { MicController.shared.pick() } }
        }
    }

    private func pick() {
        guard let list else { return }
        let all = MicSystem.inputs()
        let current = MicSystem.defaultInputID().flatMap { id in all.first { $0.id == id }?.input }
        let d = MicPriority.decide(inputs: all.map(\.input), usb: MicSystem.usbAttached(), lidClosed: ScreenOff.lidClosed(), list: list, currentUID: current?.uid)
        guard case .use(let input, _, let reason) = d, let target = all.first(where: { $0.input.uid == input.uid }) else { return }
        let status = MicSystem.setDefaultInput(target.id)
        if status == noErr { Log.write(MicPriority.logLine(from: current?.name, to: input, reason: "\(pending ?? "event"): \(reason)")) }
        else { Log.write("mic: could not make \(input.name) the default input (CoreAudio error \(status))") }
    }
}

/// `Daylit --mic`: a dry run. Lists the inputs, what each matches, whether it is available and why not, and the pick. Writes nothing.
enum MicClient {
    @MainActor static func run() -> Int32 {
        let (cfg, problem) = Config.load()
        let problems = cfg.problems(parseError: problem).filter { $0.contains("micPriority") || $0.hasPrefix("config.json is not valid") }
        guard let list = cfg.micPriority, problems.isEmpty else {
            FileHandle.standardError.write(Data(((problems.isEmpty ? ["no micPriority list in \(Config.displayPath): Daylit never changes the default input"] : problems).joined(separator: "\n") + "\n").utf8))
            return 1
        }
        let all = MicSystem.inputs()
        let current = MicSystem.defaultInputID().flatMap { id in all.first { $0.id == id }?.input }
        let usb = MicSystem.usbAttached(), lid = ScreenOff.lidClosed()
        let cands = MicPriority.candidates(inputs: all.map(\.input), usb: usb, lidClosed: lid, list: list)
        let d = MicPriority.decide(inputs: all.map(\.input), usb: usb, lidClosed: lid, list: list, currentUID: current?.uid)
        let rows: [[String: Any]] = all.map { a in
            let mine = cands.filter { $0.input.uid == a.input.uid }
            return ["name": a.input.name, "transport": a.input.transport.rawValue, "default": a.input.uid == current?.uid,
                    "matches": mine.map { ["entry": $0.entry + 1, "match": list[$0.entry].match, "available": $0.available,
                                           "reason": ($0.unavailable ?? "available") as Any] as [String: Any] }]
        }
        var out: [String: Any] = ["lidClosed": lid, "usbAttached": usb.sorted(), "default": (current?.name ?? NSNull()) as Any, "inputs": rows]
        switch d {
        case .use(let i, let entry, let reason): out["pick"] = ["name": i.name, "entry": entry + 1, "reason": reason]; out["change"] = true
        case .noChange(let reason): out["pick"] = NSNull(); out["change"] = false; out["reason"] = reason
        }
        return CLI.emit(out, 0)
    }
}
