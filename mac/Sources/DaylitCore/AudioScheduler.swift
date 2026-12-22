// When Daylit looks at the default audio devices again (windows/AudioScheduler.cs is the twin), with no CoreAudio or timers (the app feeds it events and a clock, and the tests
// feed it a fake one). Rules:
// - A list is looked at again only when a fact it depends on differs from the last decision: the devices of its direction (and of the other
//   one when a condition names it), the USB IDs, the lid and the computer's name it mentions. A USB keyboard plugged in does not move a
//   default that the user chose by hand. Start, a config change and wake always look.
// - One decision a second after the last event, but never later than 8 s after the first event of a burst, however often events repeat.
// - A default that changes during the wait, and not by Daylit's own write, is a manual choice: that list's pending decision is dropped and
//   its snapshot brought up to date, so a later unrelated event does not bring it back. The exception is a device that appeared in this
//   burst: macOS selecting a newly connected device is not a choice, and Daylit's list should win.
// - The scheduler notes when it first saw each device (every world read: events, decisions, default changes and the app's periodic
//   `refresh`). A default that changes to a device first seen within 10 s (or not listed yet) is macOS selecting a newly available device,
//   not a choice: a Bluetooth headset is listed before it can be selected, and the default may move before or after the device-list
//   notification. That starts or extends the direction's pending decision. Any other change is manual: the pending decision is dropped and
//   the snapshot brought up to date, pending or not, so a later unrelated event does not undo the choice.
// - A default that moves away from a device that is no longer there is macOS's fallback, not a choice: nothing is dropped, and the
//   device's own event decides.
// - The app reports both directions on any default notification: a direction whose default is the one last reported did not change.
import Foundation

/// The facts one list's decision depends on.
public struct AudioFacts: Equatable, Sendable {
    public var devices: Set<String>
    public var usb: Set<String>?   // nil: a list names USB devices and they could not be read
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
    /// How long a device counts as newly available after it was first seen.
    static let newDeviceWindow: TimeInterval = 10

    struct Pending { var first: TimeInterval; var last: TimeInterval; var appeared: Set<String> = [] }

    private unowned let provider: AudioProviding
    public private(set) var lists: [AudioDirection: [AudioEntry]] = [:]
    private var snapshot: [AudioDirection: AudioFacts] = [:]
    private var pending: [AudioDirection: Pending] = [:]
    private var firstSeen: [AudioDirection: [String: TimeInterval]] = [:]   // when each device of each direction was first seen
    private var lastReported: [AudioDirection: String?] = [:]
    private var ownWrites: [(d: AudioDirection, uid: String, at: TimeInterval)] = []

    public init(provider: AudioProviding) { self.provider = provider }

    public var hasPending: Bool { !pending.isEmpty }
    public var isOn: Bool { !lists.isEmpty }
    /// Whether the lid and the computer's name need watching: only when some list depends on them.
    public var watchesLid: Bool { lists.contains { $0.key == .input || $0.value.contains { $0.when?.lid != nil } } }
    public var watchesHost: Bool { lists.values.contains { $0.contains { $0.when?.host != nil } } }

    /// A new config: everything pending is forgotten, the snapshots too, and both lists look again.
    public func configure(_ audio: AudioConfig?, now: TimeInterval) {
        lists = [:]; snapshot = [:]; pending = [:]; ownWrites = []; firstSeen = [:]; lastReported = [:]
        for d in [AudioDirection.input, .output] { if let l = audio?.list(d), !l.isEmpty { lists[d] = l } }
        // The snapshot starts with what is there now, so "appeared in this burst" is never every device that existed before the first decision.
        if isOn {
            let w = provider.world()
            for (d, l) in lists { snapshot[d] = Self.facts(d, l, w); lastReported[d] = provider.defaultUID(d) }
            _ = read(w, now: -.infinity)   // what is there at the start is not new
        }
        event(.config, now: now)
    }

    public func event(_ e: AudioEvent, now: TimeInterval) {
        guard isOn else { return }
        let w = provider.world()
        let new = read(w, now: now)
        for (d, list) in lists {
            if e == .wake { lastReported[d] = provider.defaultUID(d) }
            if !e.forces, Self.facts(d, list, w) == snapshot[d] {
                // Nothing differs from the last decision, but a device that came back while a decision waits must still count as appeared.
                if var p = pending[d], !new[d, default: []].isEmpty { p.last = now; p.appeared.formUnion(new[d, default: []]); pending[d] = p }
                continue
            }
            var p = pending[d] ?? Pending(first: now, last: now)
            p.last = now
            p.appeared.formUnion(new[d, default: []])
            pending[d] = p
        }
    }

    /// Looks at the devices without deciding anything (the app's periodic check), so one that became selectable silently gets its first-seen time.
    public func refresh(now: TimeInterval) { if isOn { _ = read(provider.world(), now: now) } }

    /// Notes the first-seen time of the devices of both directions and forgets those that are gone. Returns the ones first seen now.
    private func read(_ w: AudioWorld, now: TimeInterval) -> [AudioDirection: Set<String>] {
        var new: [AudioDirection: Set<String>] = [:]
        for d in [AudioDirection.input, .output] {
            let here = Self.uids(d, w), before = firstSeen[d] ?? [:]
            new[d] = here.subtracting(before.keys)
            firstSeen[d] = Dictionary(uniqueKeysWithValues: here.map { ($0, before[$0] ?? now) })
        }
        return new
    }

    private static func uids(_ d: AudioDirection, _ w: AudioWorld) -> Set<String> { Set(w.devices(d).map(\.uid)) }

    /// Before deciding: reports each managed direction's current default, so a pick whose notification is still queued cancels the
    /// decision it would otherwise be lost under. Returns both directions' defaults as they are now.
    public func reportDefaults(now: TimeInterval) -> [AudioDirection: String?] {
        var seen: [AudioDirection: String?] = [:]
        for d in [AudioDirection.input, .output] {
            let uid = provider.defaultUID(d)
            seen[d] = .some(uid)
            if lists[d] != nil { defaultChanged(d, uid: uid, now: now) }
        }
        return seen
    }

    /// Right before writing: the same entry must still win with the same device on a newer read; else nothing is written and the
    /// direction is decided again.
    public func stillWins(_ d: AudioDirection, device: AudioDevice, entry: Int, world: AudioWorld, now: TimeInterval) -> Bool {
        guard let list = lists[d] else { return false }
        if case .use(let again, let index, _) = AudioPriority.decide(d, list: list, world: world, currentUID: nil), again.uid == device.uid, index == entry { return true }
        retry(d, now: now)
        return false
    }

    /// A decision that could not be applied because the facts moved under it: look again, after the usual settling.
    public func retry(_ d: AudioDirection, now: TimeInterval) { if lists[d] != nil { pending[d] = Pending(first: now, last: now) } }

    /// Daylit is about to write this default: its own notification is not a manual choice.
    public func willWrite(_ d: AudioDirection, uid: String, now: TimeInterval) { ownWrites.append((d, uid, now)) }

    /// A default changed (the app's listener). Returns whether it was a manual choice that dropped a pending decision.
    @discardableResult
    public func defaultChanged(_ d: AudioDirection, uid: String?, now: TimeInterval) -> Bool {
        if let last = lastReported[d], last == uid { return false }   // this direction did not change: the app reports both on any notification
        let was = lastReported[d] ?? nil
        lastReported[d] = uid
        ownWrites.removeAll { now - $0.at > Self.ownWriteWindow }
        if let i = ownWrites.firstIndex(where: { $0.d == d && $0.uid == uid }) { ownWrites.remove(at: i); return false }
        guard let list = lists[d] else { return false }
        let world = provider.world()
        let new = read(world, now: now)
        if let was, !Self.uids(d, world).contains(was) { return false }   // what it was is gone: macOS's fallback
        if let uid, pending[d]?.appeared.contains(uid) == true || new[d, default: []].contains(uid) || now - (firstSeen[d]?[uid] ?? now) <= Self.newDeviceWindow {
            var p = pending[d] ?? Pending(first: now, last: now)
            if !p.appeared.contains(uid) { p.last = now }
            p.appeared.insert(uid)
            pending[d] = p
            return false
        }
        let dropped = pending[d] != nil
        pending[d] = nil
        snapshot[d] = Self.facts(d, list, world)
        return dropped
    }

    /// The decisions that are due now. The caller applies each `.use` and calls `willWrite` first.
    public func due(now: TimeInterval) -> [AudioDirection: AudioDecision] {
        var out: [AudioDirection: AudioDecision] = [:]
        let ready = pending.filter { _, p in now - p.first >= Self.deadline || now - p.last >= Self.quiet }.keys
        guard !ready.isEmpty else { return out }
        let world = provider.world()
        _ = read(world, now: now)
        for d in ready {
            guard let list = lists[d] else { pending[d] = nil; continue }
            pending[d] = nil
            snapshot[d] = Self.facts(d, list, world)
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
        let usb = world.usb.map { Set($0.map { $0.lowercased() }).intersection(wanted) } ?? (wanted.isEmpty ? [] : nil)
        return AudioFacts(devices: devices, usb: usb,
                          lidClosed: d == .input || conds.contains { $0.lid != nil } ? world.lidClosed : nil,
                          host: conds.contains { $0.host != nil } ? MonitorMatch.fold(world.host) : nil)
    }
}
