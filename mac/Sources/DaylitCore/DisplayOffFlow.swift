// The order of steps for turning a screen's picture off and back on (macOS), with the system calls passed in as closures so
// the order itself is tested: the recovery record is written before the call, the checks run on the list as it was before
// the operation, and the display number sent to the call is the one from the last reading.
// The calls themselves (SkyLight, CoreGraphics, the state file) are in the app's ScreenOff.swift.
// Windows has its own flow in windows/Displays.cs, built on the same DisplayOff rules.
import Foundation

/// One online screen as the last reading saw it.
public struct ScreenState: Equatable, Sendable {
    public var id: UInt32
    public var uuid: String
    public var name: String
    public var builtIn: Bool
    public var main: Bool
    public var active: Bool       // shows a desktop (not mirrored, not asleep-disabled)
    public var inMirrorSet: Bool  // either end of a mirror pair made in System Settings
    public var asleep: Bool       // the display is asleep (macOS lists no screen as active then, and no display can be changed)
    public init(id: UInt32, uuid: String, name: String, builtIn: Bool = false, main: Bool = false, active: Bool = true, inMirrorSet: Bool = false, asleep: Bool = false) {
        self.id = id; self.uuid = uuid; self.name = name; self.builtIn = builtIn; self.main = main; self.active = active; self.inMirrorSet = inMirrorSet; self.asleep = asleep
    }
}

/// What a system call to enable or disable a display did.
public enum DisplayCall: Equatable, Sendable {
    case done
    /// Nothing was changed.
    case refused(String)
    /// The change was handed over but the end of it failed: it may or may not have been applied.
    case uncertain(String)
}

public enum TurnOffResult: Equatable, Sendable {
    case done(name: String)
    case refused(String)
    case uncertain(name: String, String)
}

public enum RestoreStep: Equatable, Sendable {
    /// That very screen is active already: nothing to send, the record can go.
    case alreadyActive
    /// Send the enable call to this display number.
    case enable(UInt32)
    /// The saved identity is unclear (the number belongs to another monitor, or nothing could be read): do nothing, keep the record.
    case unclear(String)
}

public enum DisplayOffFlow {
    /// While every display sleeps macOS reports no screen as active and refuses to change any display (the final step of a
    /// configuration fails), so nothing may be turned off or on, "active" says nothing, and no record may be cleared.
    public static func allAsleep(_ s: [ScreenState]) -> Bool { !s.isEmpty && s.allSatisfy(\.asleep) }

    public static let asleepText = "The displays are asleep. Wake them first: macOS cannot turn a screen off or on while the displays sleep."

    /// Why `uuid` may not be turned off on this reading, or nil. `off` is what Daylit held off BEFORE this operation.
    public static func check(_ uuid: String, in s: [ScreenState], off: [String]) -> String? {
        if allAsleep(s) || s.first(where: { $0.uuid == uuid })?.asleep == true { return asleepText }
        guard let t = s.first(where: { $0.uuid == uuid }) else { return off.contains(uuid) ? DisplayOffProblem.alreadyOff.text : DisplayOffProblem.unknown.text }
        if t.inMirrorSet { return "That screen is part of a mirror set (System Settings → Displays). Stop mirroring first." }
        return DisplayOff.problem(target: uuid, builtIn: t.builtIn, isMain: t.main, active: s.filter(\.active).map(\.uuid), off: off)?.text
    }

    /// Turns the screen off. `blocked` is why nothing may change right now (another process owns the screens, TV mode, a trial).
    /// Order: check, write the record, read the screens again and check again against the list from before, then call with the
    /// display number of that last reading. A refused call puts the list back; an unclear one keeps the record.
    ///
    /// The list goes in and comes back as a value, and `persist` writes the list it is GIVEN: nothing reads the caller's own copy
    /// while the flow runs (a property read during an inout access still holds the old value and would persist it).
    public static func turnOff(_ uuid: String, list: DisplayOff.List, blocked: String?, read: () -> [ScreenState],
                               persist: (DisplayOff.List) -> Bool, disable: (UInt32) -> DisplayCall,
                               identity: (UInt32) -> String? = { _ in nil }) -> (result: TurnOffResult, list: DisplayOff.List) {
        if let b = blocked { return (.refused(b), list) }
        let first = read()
        if let why = check(uuid, in: first, off: list.keys) { return (.refused(why), list) }
        guard let t = first.first(where: { $0.uuid == uuid }) else { return (.refused(DisplayOffProblem.unknown.text), list) }
        let noRecord = "Daylit could not write its recovery record, so it did not turn the screen off (nothing was changed)."
        var now = list
        now.turnedOff(DisplayOff.Entry(key: uuid, name: t.name, restore: restorePayload(t.id, identity(t.id))))
        guard persist(now) else { return (.refused(noRecord), list) }
        // The screens may have moved since the check (a plug, a change in System Settings): the final topology decides.
        let last = read()
        if let why = check(uuid, in: last, off: list.keys) {
            _ = persist(list)
            return (.refused(why), list)
        }
        guard let f = last.first(where: { $0.uuid == uuid }) else { _ = persist(list); return (.refused(DisplayOffProblem.unknown.text), list) }
        if f.id != t.id {
            now.turnedOff(DisplayOff.Entry(key: uuid, name: f.name, restore: restorePayload(f.id, identity(f.id))))
            guard persist(now) else { _ = persist(list); return (.refused(noRecord), list) }
        }
        switch disable(f.id) {
        case .done: return (.done(name: f.name), now)
        case .refused(let e):
            _ = persist(list)
            return (.refused("macOS refused: \(e). Nothing was changed."), list)
        case .uncertain(let e):
            // The last step failed. If the displays are asleep, or that screen is still shown as active, nothing was turned off:
            // no stale record. Otherwise it may have been applied and the record stays until that screen is seen active again.
            let after = read()
            if allAsleep(after) || after.first(where: { $0.uuid == uuid })?.active == true {
                _ = persist(list)
                return (.refused(allAsleep(after) ? asleepText : "macOS gave an unclear answer (\(e)) and the screen is still on. Nothing was changed."), list)
            }
            return (.uncertain(name: f.name, e), now)
        }
    }

    /// What to do to bring back the screen with `entry`: by its identity (UUID), never by a number that may belong to another
    /// monitor now. `uuidOf` reads who owns a display number right now (nil when it cannot be read).
    /// A screen that is not visible is enabled by its saved number only on a POSITIVE match (`uuidOf` returns this entry's UUID),
    /// or when `trusted`: the entry was made by this very process, which read the number from a live screen a moment ago.
    /// Anything else is "unclear" and the entry is kept.
    /// The macOS restore payload: the display number, then the monitor's hardware identity when it has one
    /// ("3 4268-41586-810176066"). A disabled display has no UUID, but macOS still reports its vendor, model and serial.
    public static func restorePayload(_ id: UInt32, _ identity: String?) -> String {
        guard let i = identity, !i.isEmpty, !i.contains(" ") else { return String(id) }
        return "\(id) \(i)"
    }

    /// `identityOf` reads a display number's hardware identity (vendor, model, serial) right now; it is the proof used when the
    /// UUID cannot be read, which is always the case for a display that is turned off.
    public static func restoreStep(_ entry: DisplayOff.Entry, screens s: [ScreenState], trusted: Bool = false, uuidOf: (UInt32) -> String?,
                                   identityOf: (UInt32) -> String? = { _ in nil }) -> RestoreStep {
        if allAsleep(s) { return .unclear("the displays are asleep") }   // nothing can change, and nothing may be judged "active" now
        if let here = s.first(where: { $0.uuid == entry.key }) {
            return here.active ? .alreadyActive : .enable(here.id)   // seen but inactive: its CURRENT number, not the old one
        }
        guard !s.isEmpty else { return .unclear("no screen could be read yet") }
        let parts = entry.restore.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first, let saved = UInt32(first) else { return .unclear("its saved display number is not readable") }
        let savedIdentity = parts.count > 1 ? parts[1] : nil
        if let owner = s.first(where: { $0.id == saved }) { return .unclear("display number \(saved) now belongs to \(owner.name)") }
        guard let who = uuidOf(saved) else {
            if let want = savedIdentity, let now = identityOf(saved) {
                return now == want ? .enable(saved) : .unclear("display number \(saved) now belongs to another monitor")
            }
            if trusted { return .enable(saved) }
            return .unclear("its saved display number cannot be confirmed to be this monitor")
        }
        return who == entry.key ? .enable(saved) : .unclear("display number \(saved) now belongs to another monitor")
    }
}
