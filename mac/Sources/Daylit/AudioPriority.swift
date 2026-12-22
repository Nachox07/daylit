// Default audio devices from ordered lists (config key `audio`; on Windows windows/AudioEngine.cs and AudioDevices.cs): keeps the default input and output on the first eligible
// entry of their lists. The decisions are in DaylitCore/Audio.swift and when to decide in DaylitCore/AudioScheduler.swift. This file
// reads the devices (CoreAudio), the attached USB devices (IOKit), the lid and the computer's name, listens for changes, and sets the
// defaults. Without a list Daylit never touches that default.
//
// A list is looked at again only when a fact it depends on changed (see AudioScheduler), so plugging in a keyboard never undoes a
// choice made in Sound settings. A device of Daylit's own USB Power switch does not count as attached while that switch is off.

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

    private static func flag(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = address(selector, scope: scope)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr && v != 0
    }

    /// Alive, with channels in that direction, and one macOS lets be the default there (some virtual devices are not).
    static func selectable(_ id: AudioObjectID, _ d: AudioDirection) -> Bool {
        flag(id, kAudioDevicePropertyDeviceIsAlive) && hasChannels(id, d) && flag(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope(d))
    }

    static func uid(of id: AudioObjectID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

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
            guard selectable(id, d), let uid = uid(of: id) else { return nil }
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

    /// The vendor:product IDs of the USB devices attached now (lowercase, `0fd9:0070`); nil when IOKit would not list them.
    static func usbAttached() -> Set<String>? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return nil }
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

    /// The USB devices attached now with the name they report, for Settings → Audio's prerequisite picker. Read-only, like `usbAttached`.
    static func usbDevices() -> [AudioUsbDevice] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [AudioUsbDevice] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            func property(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            guard let v = (property("idVendor") as? NSNumber)?.intValue, let p = (property("idProduct") as? NSNumber)?.intValue,
                  (0...0xFFFF).contains(v), (0...0xFFFF).contains(p) else { continue }
            let id = String(format: "%04x:%04x", v, p)
            let name = ((property("USB Product Name") as? String) ?? (property("kUSBProductString") as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(AudioUsbDevice(id: id, name: name?.isEmpty == false ? name! : "USB device"))
        }
        return out
    }

    /// The computer's name as System Settings shows it.
    static func hostName() -> String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? ProcessInfo.processInfo.hostName }

    /// `switchDevices` and `switchState`: Daylit's USB Power group and what it knows of it (off devices that macOS still lists are not attached).
    @MainActor static func world(switchDevices: [String] = [], switchState: UsbState? = nil) -> AudioWorld {
        AudioWorld(inputs: devices(.input).map(\.device), outputs: devices(.output).map(\.device),
                   usb: AudioPriority.attached(listed: usbAttached(), switchDevices: switchDevices, switchState: switchState),
                   lidClosed: ScreenOff.lidClosed(), host: hostName())
    }
}

@MainActor final class AudioController: AudioProviding {
    static let shared = AudioController()
    private(set) var config: AudioConfig?
    private lazy var scheduler = AudioScheduler(provider: self)
    private var aliveWatch: [AudioDirection: (id: AudioObjectID, block: AudioObjectPropertyListenerBlock)] = [:]
    private var watch: Timer?
    private var settle: Timer?
    private var lid = false
    private var host = ""
    private var usbBusy: AnyCancellable?
    private var wakeObserver: NSObjectProtocol?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var usbPort: IONotificationPortRef?
    private var usbIterators: [io_iterator_t] = []
    private var managed = false   // the default listener is registered, so the lists may be acted on
    private var lastStay: [AudioDirection: String] = [:]   // the last "stays put" line of each direction, so only a different outcome is logged
    private var told = Set<String>()   // problems already logged, so a repeating one is logged once

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    nonisolated func world() -> AudioWorld {
        MainActor.assumeIsolated {
            let u = UsbSwitchController.shared
            return AudioSystem.world(switchDevices: u.config.map(UsbSwitch.deviceIDs) ?? [], switchState: u.state)
        }
    }
    nonisolated func defaultUID(_ d: AudioDirection) -> String? { AudioSystem.defaultID(d).flatMap(AudioSystem.uid(of:)) }

    private func note(_ line: String) { if told.insert(line).inserted { Log.write(line) } }

    /// A new config: an invalid block is logged and ignored (as `usbSwitch`); no list means that default is left alone.
    func configure(_ c: AudioConfig?) {
        var next = c
        if let c { let problems = AudioPriority.validate(c); if !problems.isEmpty { Log.write("audio: ignored: \(problems.joined(separator: "; "))"); next = nil } }
        if next?.list(.input).isEmpty == true && next?.list(.output).isEmpty == true { next = nil }
        let changed = next != config
        config = next
        guard next != nil else { uninstall(); scheduler.configure(nil, now: now); return }
        install()   // retries whatever could not be registered the last time
        // Without the default listener a manual choice could not be told from Daylit's own: nothing is managed until it registers.
        let on = defaultListener != nil
        if changed || on != managed {
            if changed { told = []; lastStay = [:] }
            managed = on
            scheduler.configure(on ? next : nil, now: now); watchAlive(); arm()
        }
        startWatch()
    }

    // MARK: listeners

    private func install() {
        let main = DispatchQueue.main
        if deviceListener == nil {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { AudioController.shared.event(.deviceList) } }
            let st = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, main, block)
            if st == noErr { deviceListener = block } else { note("audio: could not listen for device changes (CoreAudio error \(st)); will retry") }
        }
        if defaultListener == nil {
            var ok = true
            let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { AudioController.shared.defaultsMaybeChanged() } }
            for sel in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
                var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                let st = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, main, block)
                if st != noErr { ok = false; note("audio: could not listen for default changes (CoreAudio error \(st)); will retry") }
            }
            if ok { defaultListener = block } else { removeDefaultListener(block) }
        }
        if usbPort == nil { installUsb() }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AudioController.shared.event(.wake) }
            }
        }
        // The USB Power switch going on or off (it re-reads its state every 30 s and after each switch, `--usb` included) changes which devices count as attached.
        if usbBusy == nil {
            usbBusy = UsbSwitchController.shared.$state.removeDuplicates().dropFirst().sink { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { AudioController.shared.event(.usb) } }
            }
        }
    }

    /// Both notifications (attach, detach) or none: a half-registered listener would miss a detach and keep a silent input selected.
    private func installUsb() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { note("audio: could not listen for USB changes; will retry"); return }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        var its: [io_iterator_t] = []
        let callback: IOServiceMatchingCallback = { _, iterator in
            while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }
            MainActor.assumeIsolated { AudioController.shared.event(.usb) }
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0   // each notification needs its iterator drained to arm it
            guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostDevice"), callback, nil, &it) == KERN_SUCCESS else {
                its.forEach { IOObjectRelease($0) }; IONotificationPortDestroy(port)
                note("audio: could not listen for USB changes; will retry"); return
            }
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            its.append(it)
        }
        usbPort = port; usbIterators = its
    }

    private func removeDefaultListener(_ block: @escaping AudioObjectPropertyListenerBlock) {
        for sel in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main, block)
        }
    }

    /// The last list went away: stop listening and give back what was registered.
    private func uninstall() {
        if let b = deviceListener {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main, b)
            deviceListener = nil
        }
        if let b = defaultListener { removeDefaultListener(b); defaultListener = nil }
        usbIterators.forEach { IOObjectRelease($0) }; usbIterators = []
        if let p = usbPort { IONotificationPortDestroy(p); usbPort = nil }
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); wakeObserver = nil }
        usbBusy = nil
        for (_, w) in aliveWatch { removeAlive(w.id, w.block) }; aliveWatch = [:]
        watch?.invalidate(); watch = nil; settle?.invalidate(); settle = nil
    }

    // MARK: events

    /// The lid and the computer's name have no notification Daylit already listens to: look every 3 s, only for what a list uses.
    private func startWatch() {
        guard watch == nil else { return }
        lid = ScreenOff.lidClosed(); host = AudioSystem.hostName()
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { AudioController.shared.checkWatched() }
        }
    }

    private func checkWatched() {
        scheduler.refresh(now: now)   // a device that became selectable without a notification gets its first-seen time
        if scheduler.watchesLid { let l = ScreenOff.lidClosed(); if l != lid { lid = l; event(.lid) } }
        if scheduler.watchesHost { let h = AudioSystem.hostName(); if h != host { host = h; event(.host) } }
    }

    func event(_ e: AudioEvent) {
        guard config != nil else { return }
        scheduler.event(e, now: now)
        arm()
    }

    /// The default of a direction changed: Daylit's own write, the system reacting to an event, or a manual choice.
    private func defaultsMaybeChanged() {
        for d in [AudioDirection.input, .output] { scheduler.defaultChanged(d, uid: defaultUID(d), now: now) }
        watchAlive()
        arm()
    }

    /// A default that dies (unplugged, powered off) may not leave the device list at once: listen to the current default of each
    /// managed direction for it, and look again when it does. Re-registered when the default changes.
    private func watchAlive() {
        for d in [AudioDirection.input, .output] {
            let id = scheduler.lists[d] == nil ? nil : AudioSystem.defaultID(d)
            if aliveWatch[d]?.id == id { continue }
            if let w = aliveWatch[d] { removeAlive(w.id, w.block); aliveWatch[d] = nil }
            guard let id else { continue }
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { AudioController.shared.event(.deviceList) } }
            let st = AudioObjectAddPropertyListenerBlock(id, &a, DispatchQueue.main, block)
            if st == noErr { aliveWatch[d] = (id, block) } else { note("audio: could not watch the default \(d.rawValue) device (CoreAudio error \(st))") }
        }
    }

    private func removeAlive(_ id: AudioObjectID, _ block: @escaping AudioObjectPropertyListenerBlock) {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(id, &a, DispatchQueue.main, block)
    }

    private func arm() {
        guard scheduler.hasPending, settle == nil else { return }
        settle = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { AudioController.shared.tick() } }
    }

    // MARK: deciding

    private func tick() {
        let seen = scheduler.reportDefaults(now: now)
        let decisions = scheduler.due(now: now)
        if !scheduler.hasPending { settle?.invalidate(); settle = nil }
        guard !decisions.isEmpty else { return }
        for (d, decision) in decisions { apply(d, decision, defaultAtStart: seen[d] ?? nil) }
        watchAlive()
        arm()   // a decision put back to be made again needs the timer, stopped above
    }

    private func apply(_ d: AudioDirection, _ decision: AudioDecision, defaultAtStart: String?) {
        guard let list = config?.list(d) else { return }
        let fresh = world()   // newer than the decision's read
        for r in AudioPriority.report(d, list: list, world: fresh) where r.why.hasPrefix("ambiguous") || r.why == AudioPriority.usbUnknown {
            note("audio: \(d.rawValue) entry \(r.index + 1) \"\(r.label)\" skipped: \(r.why)")
        }
        let all = AudioSystem.devices(d)
        guard case .use(let dev, let entry, let reason) = decision else {
            let current = AudioSystem.defaultID(d).flatMap { id in all.first { $0.id == id }?.device }
            let line = AudioPriority.stayLine(d, current: current?.name, reports: AudioPriority.report(d, list: list, world: fresh))
            if let line { if lastStay[d] != line { lastStay[d] = line; Log.write(line) } } else { lastStay[d] = nil }
            return
        }
        lastStay[d] = nil
        // Right before writing: the facts may have moved since the decision was read, and the device may have gone or stopped being selectable.
        guard scheduler.stillWins(d, device: dev, entry: entry, world: fresh, now: now) else { return }
        guard let target = all.first(where: { $0.device.uid == dev.uid }), AudioSystem.selectable(target.id, d) else { scheduler.retry(d, now: now); return }
        let current = AudioSystem.defaultID(d).flatMap { id in all.first { $0.id == id }?.device }
        if current?.uid == dev.uid { return }
        // Someone else changed the default while this ran (its notification is queued behind us): that is their choice, do not overwrite it.
        if defaultUID(d) != defaultAtStart { return }
        let status = AudioSystem.setDefault(d, target.id)
        if status == noErr { scheduler.willWrite(d, uid: dev.uid, now: now) }   // the notification arrives after this turn
        if status == noErr { Log.write(AudioPriority.logLine(d, from: current?.name, to: dev, reason: reason)) }
        else { Log.write("audio: could not make \(dev.name) the default \(d.rawValue) (CoreAudio error \(status))") }
    }
}

/// `Daylit --mic`: a dry run of both lists. Lists each entry, whether it is eligible and why not, and the pick. Writes nothing.
enum MicClient {
    @MainActor static func run() -> Int32 {
        let (cfg, problem) = Config.load()
        // Only the audio block counts here: an unrelated problem elsewhere in the file (a bad Home Assistant URL) does not stop a dry run.
        let problems = Config.isUnreadable(problem) ? [problem!] : cfg.audio.map(AudioPriority.validate) ?? []
        guard let audio = cfg.audio, problems.isEmpty, !(audio.list(.input).isEmpty && audio.list(.output).isEmpty) else {
            FileHandle.standardError.write(Data(((problems.isEmpty ? ["no audio.inputs or audio.outputs list in \(Config.displayPath): Daylit never changes the default devices"] : problems).joined(separator: "\n") + "\n").utf8))
            return 1
        }
        let world = AudioSystem.world()
        var out: [String: Any] = ["host": world.host, "lidClosed": world.lidClosed, "usbAttached": world.usb.map { $0.sorted() as Any } ?? NSNull()]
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
