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
    public init(id: UInt32, uuid: String, name: String, builtIn: Bool = false, main: Bool = false, active: Bool = true, inMirrorSet: Bool = false) {
        self.id = id; self.uuid = uuid; self.name = name; self.builtIn = builtIn; self.main = main; self.active = active; self.inMirrorSet = inMirrorSet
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
    /// Why `uuid` may not be turned off on this reading, or nil. `off` is what Daylit held off BEFORE this operation.
    public static func check(_ uuid: String, in s: [ScreenState], off: [String]) -> String? {
        guard let t = s.first(where: { $0.uuid == uuid }) else { return off.contains(uuid) ? DisplayOffProblem.alreadyOff.text : DisplayOffProblem.unknown.text }
        if t.inMirrorSet { return "That screen is part of a mirror set (System Settings → Displays). Stop mirroring first." }
        return DisplayOff.problem(target: uuid, builtIn: t.builtIn, isMain: t.main, active: s.filter(\.active).map(\.uuid), off: off)?.text
    }

    /// Turns the screen off. `blocked` is why nothing may change right now (another process owns the screens, TV mode, a trial).
    /// Order: check, write the record, read the screens again and check again against the list from before, then call with the
    /// display number of that last reading. A refused call puts the list back; an unclear one keeps the record.
    public static func turnOff(_ uuid: String, list: inout DisplayOff.List, blocked: String?, read: () -> [ScreenState],
                               persist: (DisplayOff.List) -> Bool, disable: (UInt32) -> DisplayCall) -> TurnOffResult {
        if let b = blocked { return .refused(b) }
        let first = read()
        if let why = check(uuid, in: first, off: list.keys) { return .refused(why) }
        guard let t = first.first(where: { $0.uuid == uuid }) else { return .refused(DisplayOffProblem.unknown.text) }
        let before = list
        list.turnedOff(DisplayOff.Entry(key: uuid, name: t.name, restore: String(t.id)))
        guard persist(list) else {
            list = before
            return .refused("Daylit could not write its recovery record, so it did not turn the screen off (nothing was changed).")
        }
        // The screens may have moved since the check (a plug, a change in System Settings): the final topology decides.
        let last = read()
        if let why = check(uuid, in: last, off: before.keys) {
            list = before; _ = persist(list)
            return .refused(why)
        }
        guard let f = last.first(where: { $0.uuid == uuid }) else { list = before; _ = persist(list); return .refused(DisplayOffProblem.unknown.text) }
        if f.id != t.id {
            list.turnedOff(DisplayOff.Entry(key: uuid, name: f.name, restore: String(f.id)))
            guard persist(list) else {
                list = before; _ = persist(list)
                return .refused("Daylit could not write its recovery record, so it did not turn the screen off (nothing was changed).")
            }
        }
        switch disable(f.id) {
        case .done: return .done(name: f.name)
        case .refused(let e):
            list = before; _ = persist(list)
            return .refused("macOS refused: \(e). Nothing was changed.")
        case .uncertain(let e):
            return .uncertain(name: f.name, e)
        }
    }

    /// What to do to bring back the screen with `entry`: by its identity (UUID), never by a number that may belong to another
    /// monitor now. `uuidOf` reads who owns a display number right now (nil when it cannot be read).
    public static func restoreStep(_ entry: DisplayOff.Entry, screens s: [ScreenState], uuidOf: (UInt32) -> String?) -> RestoreStep {
        if let here = s.first(where: { $0.uuid == entry.key }) {
            return here.active ? .alreadyActive : .enable(here.id)   // seen but inactive: its CURRENT number, not the old one
        }
        guard !s.isEmpty else { return .unclear("no screen could be read yet") }
        guard let saved = UInt32(entry.restore) else { return .unclear("its saved display number is not readable") }
        if let owner = s.first(where: { $0.id == saved }) { return .unclear("display number \(saved) now belongs to \(owner.name)") }
        if let who = uuidOf(saved), who != entry.key { return .unclear("display number \(saved) now belongs to another monitor") }
        return .enable(saved)
    }
}
