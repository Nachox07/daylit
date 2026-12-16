// Default audio devices from ordered lists (macOS only, config key `audio`): keeps the default input and output on the first eligible
// entry of their lists. The decisions are in DaylitCore/Audio.swift. This file reads the devices (CoreAudio), the attached USB devices
// (IOKit), the lid and the computer's name, listens for changes, and sets the defaults. Without a list Daylit never touches that default.
//
// It re-picks only after an event (a device came or went, a USB device came or went, the lid moved, the Mac woke, the config
// changed, or Daylit's own USB Power switch finished), a second after the last one so a burst makes one decision, and after a
// USB power-on up to 8 s for the devices to come back. A change of a default by itself is never an event: a choice made in
// Sound settings stays until the next one, and Daylit's own write does not start another pick.
import AppKit
import Combine
import CoreAudio
import DaylitCore
import IOKit
import SystemConfiguration

/// Reads of the system, with no state of their own. `--mic` uses them too, and writes nothing.
enum AudioSystem {
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func scope(_ d: AudioDirection) -> AudioObjectPropertyScope { d == .input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput }
    private static func defaultSelector(_ d: AudioDirection) -> AudioObjectPropertySelector {
        d == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    private static func hasChannels(_ id: AudioObjectID, _ d: AudioDirection) -> Bool {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope: scope(d))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return false }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).contains { $0.mNumberChannels > 0 }
    }

    private static func transport(_ id: AudioObjectID) -> AudioTransport {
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

    /// Every device with channels in that direction, with its CoreAudio ID.
    static func devices(_ d: AudioDirection) -> [(id: AudioObjectID, device: AudioDevice)] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard hasChannels(id, d), let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return (id, AudioDevice(name: string(id, kAudioObjectPropertyName) ?? uid, uid: uid, transport: transport(id)))
        }
    }

    static func defaultID(_ d: AudioDirection) -> AudioObjectID? {
        var a = address(defaultSelector(d))
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// The only write of this feature.
    static func setDefault(_ d: AudioDirection, _ id: AudioObjectID) -> OSStatus {
        var a = address(defaultSelector(d))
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

    /// The computer's name as System Settings shows it.
    static func hostName() -> String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ProcessInfo.processInfo.hostName }

    @MainActor static func world() -> AudioWorld {
        AudioWorld(inputs: devices(.input).map(\.device), outputs: devices(.output).map(\.device), usb: usbAttached(),
                   lidClosed: ScreenOff.lidClosed(), host: hostName())
    }
}

@MainActor final class AudioController {
    static let shared = AudioController()
    private(set) var config: AudioConfig?
    private var installed = false
    private var lid = false
    private var host = ""
    private var watch: Timer?
    private var settle: Timer?
    private var usbBusy: AnyCancellable?
    private var lastEvent = Date.distantPast
    private var waitStart: Date?
    private var waitingFor = Set<String>()
    private var why = "event"
    private var told = Set<String>()   // diagnostics already logged, so an unchanged problem is logged once

    /// A new config: an invalid block is logged and ignored (as `usbSwitch`); no list means that default is left alone.
    func configure(_ c: AudioConfig?) {
        var next = c
        if let c { let problems = AudioPriority.validate(c); if !problems.isEmpty { Log.write("audio: ignored: \(problems.joined(separator: "; "))"); next = nil } }
        if next?.list(.input).isEmpty == true && next?.list(.output).isEmpty == true { next = nil }
        let changed = next != config
        config = next
        guard next != nil else { watch?.invalidate(); watch = nil; settle?.invalidate(); settle = nil; return }
        install()
        startWatch()
        if changed { told = []; event(.config) }
    }

    private func install() {
        guard !installed else { return }
        installed = true
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, DispatchQueue.main) { _, _ in
            MainActor.assumeIsolated { AudioController.shared.event(.deviceList) }
        }
        // USB devices attaching or leaving (the callback runs on the main queue). Each notification needs its iterator drained to arm it.
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            let drain: IOServiceMatchingCallback = { _, iterator in
                while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }
                MainActor.assumeIsolated { AudioController.shared.event(.usb) }
            }
            if IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostDevice"), drain, nil, &it) == KERN_SUCCESS {
                while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AudioController.shared.event(.wake) }
        }
        // Daylit's own USB Power switch: when it finishes, wait (bounded) for the devices it powered on to enumerate again.
        // The state is read on the next turn: the published flag changes just before the controller stores the new state.
        usbBusy = UsbSwitchController.shared.$busy.removeDuplicates().dropFirst().filter { !$0 }.sink { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let u = UsbSwitchController.shared
                    let wait = AudioPriority.waitingFor(usbState: u.state, devices: u.config.map(UsbSwitch.deviceIDs) ?? [], attached: AudioSystem.usbAttached())
                    AudioController.shared.event(.usbPower, waitingFor: wait)
                }
            }
        }
    }

    /// The lid and the computer's name have no notification Daylit already listens to: look every 3 s, only while a list is set.
    private func startWatch() {
        guard watch == nil else { return }
        lid = ScreenOff.lidClosed(); host = AudioSystem.hostName()
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { AudioController.shared.checkWatched() }
        }
    }

    private func checkWatched() {
        let l = ScreenOff.lidClosed(), h = AudioSystem.hostName()
        if l != lid { lid = l; event(.lid) }
        if h != host { host = h; event(.host) }
    }

    /// An event: one decision after the settle time (and, after a USB power-on, once the devices are back or 8 s have passed).
    func event(_ e: AudioEvent, waitingFor wait: Set<String> = []) {
        guard config != nil, AudioPriority.shouldRepick(after: e) else { return }
        lastEvent = Date(); why = "\(e)"
        if !wait.isEmpty { waitingFor.formUnion(wait); waitStart = waitStart ?? lastEvent }
        guard settle == nil else { return }
        settle = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { AudioController.shared.tick() }
        }
    }

    private func tick() {
        let attached = waitingFor.isEmpty ? [] : AudioSystem.usbAttached()
        guard AudioPriority.ready(now: Date().timeIntervalSinceReferenceDate, lastEvent: lastEvent.timeIntervalSinceReferenceDate,
                                  waitStart: waitStart?.timeIntervalSinceReferenceDate, waitingFor: waitingFor, attached: attached) else { return }
        settle?.invalidate(); settle = nil; waitStart = nil; waitingFor = []
        pick()
    }

    private func pick() {
        guard let config else { return }
        let world = AudioSystem.world()
        for d in [AudioDirection.input, .output] {
            let list = config.list(d)
            if list.isEmpty { continue }
            for r in AudioPriority.report(d, list: list, world: world) where r.why.hasPrefix("ambiguous") {
                let line = "audio: \(d.rawValue) entry \(r.index + 1) \"\(r.label)\" skipped: \(r.why)"
                if told.insert(line).inserted { Log.write(line) }
            }
            let all = AudioSystem.devices(d)
            let current = AudioSystem.defaultID(d).flatMap { id in all.first { $0.id == id }?.device }
            guard case .use(let dev, _, let reason) = AudioPriority.decide(d, list: list, world: world, currentUID: current?.uid),
                  let target = all.first(where: { $0.device.uid == dev.uid }) else { continue }
            let status = AudioSystem.setDefault(d, target.id)
            if status == noErr { Log.write(AudioPriority.logLine(d, from: current?.name, to: dev, reason: "\(why): \(reason)")) }
            else { Log.write("audio: could not make \(dev.name) the default \(d.rawValue) (CoreAudio error \(status))") }
        }
    }
}

/// `Daylit --mic`: a dry run of both lists. Lists each entry, whether it is eligible and why not, and the pick. Writes nothing.
enum MicClient {
    @MainActor static func run() -> Int32 {
        let (cfg, problem) = Config.load()
        let problems = cfg.problems(parseError: problem).filter { $0.contains("audio") || $0.hasPrefix("config.json is not valid") }
        guard let audio = cfg.audio, problems.isEmpty, !(audio.list(.input).isEmpty && audio.list(.output).isEmpty) else {
            FileHandle.standardError.write(Data(((problems.isEmpty ? ["no audio.inputs or audio.outputs list in \(Config.displayPath): Daylit never changes the default devices"] : problems).joined(separator: "\n") + "\n").utf8))
            return 1
        }
        let world = AudioSystem.world()
        var out: [String: Any] = ["host": world.host, "lidClosed": world.lidClosed, "usbAttached": world.usb.sorted()]
        for d in [AudioDirection.input, .output] {
            let list = audio.list(d)
            let all = AudioSystem.devices(d)
            let current = AudioSystem.defaultID(d).flatMap { id in all.first { $0.id == id }?.device }
            let reports = AudioPriority.report(d, list: list, world: world)
            var section: [String: Any] = ["devices": all.map { ["name": $0.device.name, "uid": $0.device.uid, "transport": $0.device.transport.rawValue, "default": $0.device.uid == current?.uid] as [String: Any] },
                                          "default": (current?.name ?? NSNull()) as Any,
                                          "entries": reports.map { ["entry": $0.index + 1, "label": $0.label, "device": ($0.device?.name ?? NSNull()) as Any, "eligible": $0.eligible, "why": $0.why] as [String: Any] }]
            if list.isEmpty { section["note"] = "no list: Daylit never changes the default \(d.rawValue)" }
            else {
                switch AudioPriority.decide(d, list: list, world: world, currentUID: current?.uid) {
                case .use(let dev, let entry, let reason): section["pick"] = ["name": dev.name, "entry": entry + 1, "reason": reason]; section["change"] = true
                case .noChange(let reason): section["pick"] = NSNull(); section["change"] = false; section["reason"] = reason
                }
            }
            out[d.rawValue + "s"] = section
        }
        return CLI.emit(out, 0)
    }
}
