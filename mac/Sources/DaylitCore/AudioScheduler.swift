// When Daylit looks at the default audio devices again, with no CoreAudio or timers (the app feeds it events and a clock, and the tests
// feed it a fake one). Rules:
// - A list is looked at again only when a fact it depends on differs from the last decision: the devices of its direction (and of the other
//   one when a condition names it), the USB IDs, the lid and the computer's name it mentions. A USB keyboard plugged in does not move a
//   default that the user chose by hand. Start, a config change and wake always look.
// - One decision a second after the last event, but never later than 8 s after the first event of a burst, however often events repeat.
// - A default that changes during the wait, and not by Daylit's own write, is a manual choice: that list's pending decision is dropped and
//   its snapshot brought up to date, so a later unrelated event does not bring it back. The exception is a device that appeared in this
//   burst: macOS selecting a newly connected device is not a choice, and Daylit's list should win.
// - The same holds for a default that changes, within 10 s of the last event, to a device the last world read (any event, not only a
//   decision) did not show: a Bluetooth headset is listed before it can be selected, and the default moves the moment it can. That starts
//   or extends the direction's pending decision and counts the device as appeared. A device seen at the last read, or a change long after
//   the last event, stays a manual choice.
// - The app reports both directions on any default notification: a direction whose default is the one last seen did not change, and is
//   ignored (it must not cancel that direction's pending decision).
import Foundation

/// The facts one list's decision depends on.
public struct AudioFacts: Equatable, Sendable {
    public var devices: Set<String>
    public var usb: Set<String>
    public var lidClosed: Bool?
    public var host: String?
}

/// What the scheduler reads from the system.
public protocol AudioProviding: AnyObject {
    func world() -> AudioWorld
    func defaultUID(_ d: AudioDirection) -> String?
}

public final class AudioScheduler {
    public static let quiet: TimeInterval = 1
    public static let deadline: TimeInterval = 8
    static let ownWriteWindow: TimeInterval = 5
    /// How long after an event a default moving to a device the last read did not show still counts as the system reacting to it.
    static let newDeviceWindow: TimeInterval = 10

    struct Pending { var first: TimeInterval; var last: TimeInterval; var appeared: Set<String> = [] }

    private unowned let provider: AudioProviding
    public private(set) var lists: [AudioDirection: [AudioEntry]] = [:]
    private var snapshot: [AudioDirection: AudioFacts] = [:]
    private var pending: [AudioDirection: Pending] = [:]
    private var observed: [AudioDirection: Set<String>] = [:]   // the device UIDs of the most recent world read, per direction
    private var lastEvent: TimeInterval?
    private var seenDefault: [AudioDirection: String?] = [:]
    private var ownWrites: [(d: AudioDirection, uid: String, at: TimeInterval)] = []

    public init(provider: AudioProviding) { self.provider = provider }

    public var hasPending: Bool { !pending.isEmpty }
    public var isOn: Bool { !lists.isEmpty }
    /// Whether the lid and the computer's name need watching: only when some list depends on them.
    public var watchesLid: Bool { lists.contains { $0.key == .input || $0.value.contains { $0.when?.lid != nil } } }
    public var watchesHost: Bool { lists.values.contains { $0.contains { $0.when?.host != nil } } }

    /// A new config: everything pending is forgotten, the snapshots too, and both lists look again.
    public func configure(_ audio: AudioConfig?, now: TimeInterval) {
        lists = [:]; snapshot = [:]; pending = [:]; ownWrites = []; observed = [:]; seenDefault = [:]; lastEvent = nil
        for d in [AudioDirection.input, .output] { if let l = audio?.list(d), !l.isEmpty { lists[d] = l } }
        // The snapshot starts with what is there now, so "appeared in this burst" is never every device that existed before the first decision.
        if isOn {
            let w = provider.world()
            for (d, l) in lists { snapshot[d] = Self.facts(d, l, w); observed[d] = Self.uids(d, w); seenDefault[d] = provider.defaultUID(d) }
        }
        event(.config, now: now)
    }

    public func event(_ e: AudioEvent, now: TimeInterval) {
        guard isOn else { return }
        if e != .lid && e != .host { lastEvent = now }
        let w = provider.world()
        for (d, list) in lists {
            let now_ = Self.uids(d, w)
            let appearedNow = now_.subtracting(observed[d] ?? [])
            observed[d] = now_
            if e == .wake { seenDefault[d] = provider.defaultUID(d) }
            if !e.forces, Self.facts(d, list, w) == snapshot[d] {
                // Nothing differs from the last decision, but a device that came back while a decision waits must still count as appeared.
                if var p = pending[d], !appearedNow.isEmpty { p.last = now; p.appeared.formUnion(appearedNow); pending[d] = p }
                continue
            }
            var p = pending[d] ?? Pending(first: now, last: now)
            p.last = now
            p.appeared.formUnion(appearedNow)
            pending[d] = p
        }
    }

    private static func uids(_ d: AudioDirection, _ w: AudioWorld) -> Set<String> { Set(w.devices(d).map(\.uid)) }

    /// Daylit is about to write this default: its own notification is not a manual choice.
    public func willWrite(_ d: AudioDirection, uid: String, now: TimeInterval) { ownWrites.append((d, uid, now)); seenDefault[d] = uid }

    /// A default changed (the app's listener). Returns whether it was a manual choice that dropped a pending decision.
    @discardableResult
    public func defaultChanged(_ d: AudioDirection, uid: String?, now: TimeInterval) -> Bool {
        ownWrites.removeAll { now - $0.at > Self.ownWriteWindow }
        if let i = ownWrites.firstIndex(where: { $0.d == d && $0.uid == uid }) { ownWrites.remove(at: i); return false }
        guard let list = lists[d] else { return false }
        if let last = seenDefault[d], last == uid { return false }   // this direction did not change: the app reports both on any notification
        seenDefault[d] = uid
        if let uid, pending[d]?.appeared.contains(uid) == true { return false }
        if let uid, let t = lastEvent, now - t <= Self.newDeviceWindow, !(observed[d] ?? []).contains(uid) {
            var p = pending[d] ?? Pending(first: now, last: now)
            p.last = now
            p.appeared.insert(uid)
            pending[d] = p
            return false
        }
        let world = provider.world()
        observed[d] = Self.uids(d, world)
        guard pending[d] != nil else { return false }
        pending[d] = nil
        snapshot[d] = Self.facts(d, list, world)
        return true
    }

    /// The decisions that are due now. The caller applies each `.use` and calls `willWrite` first.
    public func due(now: TimeInterval) -> [AudioDirection: AudioDecision] {
        var out: [AudioDirection: AudioDecision] = [:]
        let ready = pending.filter { _, p in now - p.first >= Self.deadline || now - p.last >= Self.quiet }.keys
        guard !ready.isEmpty else { return out }
        let world = provider.world()
        for d in ready {
            guard let list = lists[d] else { pending[d] = nil; continue }
            pending[d] = nil
            snapshot[d] = Self.facts(d, list, world)
            observed[d] = Self.uids(d, world)
            out[d] = AudioPriority.decide(d, list: list, world: world, currentUID: provider.defaultUID(d))
        }
        return out
    }

    public static func facts(_ d: AudioDirection, _ list: [AudioEntry], _ world: AudioWorld) -> AudioFacts {
        let conds = list.compactMap(\.when)
        let wanted = Set(conds.flatMap { ($0.usb ?? []) + ($0.usbAll ?? []) + ($0.usbAbsent ?? []) }.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        var devices = Set(world.devices(d).map { (d == .input ? "in:" : "out:") + $0.uid })
        if conds.contains(where: { $0.input != nil }) { devices.formUnion(world.inputs.map { "in:" + $0.uid }) }
        if conds.contains(where: { $0.output != nil }) { devices.formUnion(world.outputs.map { "out:" + $0.uid }) }
        return AudioFacts(devices: devices, usb: Set(world.usb.map { $0.lowercased() }).intersection(wanted),
                          lidClosed: d == .input || conds.contains { $0.lid != nil } ? world.lidClosed : nil,
                          host: conds.contains { $0.host != nil } ? MonitorMatch.fold(world.host) : nil)
    }
}
