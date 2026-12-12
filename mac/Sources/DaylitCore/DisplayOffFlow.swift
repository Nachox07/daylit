// The order of steps for turning a screen's picture off and back on (macOS), with the system calls passed in as closures so
// the order itself is tested: the recovery record is written before the call, the checks run on the list as it was before
// the operation, and the display number sent to the call is the one from the last reading.
// The main screen may be turned off too: another active screen is made the main one first (the largest, see
// DisplayOff.newMain; every screen moves by the same amount so the arrangement keeps its shape), and the record says which
// screen took over and where it was. When the screen comes back, and that screen is still the main one, the move is undone.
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
    public var x: Int, y: Int, width: Int, height: Int   // place and size on the desktop, in points
    /// The built-in screen with the lid closed. macOS may still list it as online or even active, but it shows nothing, so it
    /// is neither a screen that keeps a picture somewhere nor one that can take over as main (see `shows`).
    public var lidShut: Bool = false
    /// Shows a picture a person can see: active, and not a built-in panel behind a closed lid.
    public var shows: Bool { active && !lidShut }
    public init(id: UInt32, uuid: String, name: String, builtIn: Bool = false, main: Bool = false, active: Bool = true, inMirrorSet: Bool = false, asleep: Bool = false,
                x: Int = 0, y: Int = 0, width: Int = 1920, height: Int = 1080, lidShut: Bool = false) {
        self.id = id; self.uuid = uuid; self.name = name; self.builtIn = builtIn; self.main = main; self.active = active; self.inMirrorSet = inMirrorSet; self.asleep = asleep
        self.x = x; self.y = y; self.width = width; self.height = height; self.lidShut = lidShut
    }
}

/// A display's new place on the desktop, in points.
public struct OriginMove: Equatable, Sendable {
    public var id: UInt32, x: Int, y: Int
    public init(id: UInt32, x: Int, y: Int) { self.id = id; self.x = x; self.y = y }
}

/// Which screen took over as main when the main screen was turned off, and where it sat before (the main screen was at 0,0).
public struct MainMove: Equatable, Sendable {
    public var uuid: String, x: Int, y: Int
    public init(uuid: String, x: Int, y: Int) { self.uuid = uuid; self.x = x; self.y = y }
}

/// The macOS restore payload as text: the display number, then (each optional, in this order) the monitor's hardware identity
/// ("4268-41586-810176066": a disabled display has no UUID, but macOS still reports vendor, model and serial) and, when the
/// screen was the main one, "main=<uuid of the screen that took over>@<its x>,<its y>". Records from before either part
/// existed ("3", "3 4268-41586-810176066") read the same as ever.
public struct RestorePayload: Equatable, Sendable {
    public var id: UInt32?
    public var identity: String?
    public var main: MainMove?

    public static func parse(_ text: String) -> RestorePayload {
        let parts = text.split(separator: " ").map(String.init)
        var p = RestorePayload()
        p.id = parts.first.flatMap { UInt32($0) }
        for part in parts.dropFirst() {
            if part.hasPrefix("main="), let at = part.lastIndex(of: "@") {
                let uuid = String(part[part.index(part.startIndex, offsetBy: 5)..<at])
                let xy = part[part.index(after: at)...].split(separator: ",", omittingEmptySubsequences: false)
                if !uuid.isEmpty, xy.count == 2, let x = Int(xy[0]), let y = Int(xy[1]) { p.main = MainMove(uuid: uuid, x: x, y: y) }
            } else if p.identity == nil { p.identity = part }
        }
        return p
    }

    public static func text(_ id: UInt32, _ identity: String?, _ main: MainMove? = nil) -> String {
        var out = String(id)
        if let i = identity, !i.isEmpty, !i.contains(" ") { out += " " + i }
        if let m = main, !m.uuid.isEmpty, !m.uuid.contains(" "), !m.uuid.contains("@") { out += " main=\(m.uuid)@\(m.x),\(m.y)" }
        return out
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

public enum TurnOffPlan: Equatable, Sendable {
    case turnOff
    case sleepScreens
    case refused(String)
}

public enum DisplayOffFlow {
    /// While every display sleeps macOS reports no screen as active and refuses to change any display (the final step of a
    /// configuration fails), so nothing may be turned off or on, "active" says nothing, and no record may be cleared.
    /// A built-in panel behind a closed lid is left out: it sleeps with the lid, which says nothing about the screens that matter
    /// (a Mac in clamshell mode whose last external screen was just unplugged has only that sleeping panel left, and Daylit must
    /// still try to bring its screens back, not wait for a wake that comes too late).
    public static func allAsleep(_ s: [ScreenState]) -> Bool { let r = s.filter { !$0.lidShut }; return !r.isEmpty && r.allSatisfy(\.asleep) }

    /// True when every screen Daylit holds off must come back now: nothing that shows a picture is left (the others were
    /// unplugged, or the only one left is the built-in panel behind a closed lid, which the Mac is about to sleep with).
    /// Never while the displays sleep: nothing can be changed and nothing is judged then.
    public static func mustRestoreAll(_ s: [ScreenState], off: Int) -> Bool {
        !allAsleep(s) && DisplayOff.mustRestoreNow(active: s.filter(\.shows).count, off: off)
    }

    /// The screens that keep a picture for the launch turn-off of remembered screens: they show one and Daylit does not hold them off.
    /// A screen Daylit has just turned off can still be listed active for a moment, and there it must not count as the picture that
    /// stays. Ordinary Turn Off does not use this: a held screen that is visibly back (replugged) does count there.
    public static func picture(_ s: [ScreenState], off: [String]) -> [String] { s.filter(\.shows).map(\.uuid).filter { !off.contains($0) } }

    public static let asleepText = "The displays are asleep. Wake them first: macOS cannot turn a screen off or on while the displays sleep."

    /// Why `uuid` may not be turned off on this reading, or nil. `off` is what Daylit held off BEFORE this operation.
    public static func check(_ uuid: String, in s: [ScreenState], off: [String]) -> String? {
        if allAsleep(s) || s.first(where: { $0.uuid == uuid })?.asleep == true { return asleepText }
        guard let t = s.first(where: { $0.uuid == uuid }) else { return off.contains(uuid) ? DisplayOffProblem.alreadyOff.text : DisplayOffProblem.unknown.text }
        if t.inMirrorSet { return "That screen is part of a mirror set (System Settings → Displays). Stop mirroring first." }
        if let why = DisplayOff.problem(target: uuid, builtIn: t.builtIn, active: s.filter(\.shows).map(\.uuid), off: off)?.text { return why }
        if t.main && newMain(replacing: uuid, in: s) == nil { return "No other screen can take over as the main one (the others are mirrored), so this screen cannot be turned off." }
        return nil
    }

    /// What asking to turn `uuid` off comes to on this reading: turn it off, put the screens to sleep instead (it is only
    /// refused because it is the last screen that shows a picture, a closed lid counted), or refuse with the reason.
    /// Sleeping is never offered while the displays already sleep, for a mirrored screen or one that is not there.
    public static func plan(_ uuid: String, in s: [ScreenState], off: [String]) -> TurnOffPlan {
        guard let why = check(uuid, in: s, off: off) else { return .turnOff }
        guard !allAsleep(s), let t = s.first(where: { $0.uuid == uuid }), !t.asleep, !t.inMirrorSet,
              DisplayOff.action(target: uuid, builtIn: t.builtIn, active: s.filter(\.shows).map(\.uuid), off: off) == .sleepScreens else { return .refused(why) }
        return .sleepScreens
    }

    /// The active screen that takes over when the main screen `uuid` is turned off (see DisplayOff.newMain). Screens in a
    /// mirror set stay out: moving one end of a mirror pair is not something Daylit does.
    public static func newMain(replacing uuid: String, in s: [ScreenState]) -> ScreenState? {
        let others = s.filter { $0.shows && !$0.inMirrorSet && $0.uuid != uuid }
        guard let key = DisplayOff.newMain(others.map { DisplayOff.Candidate(key: $0.uuid, width: $0.width, height: $0.height) }) else { return nil }
        return others.first { $0.uuid == key }
    }

    /// What the record says when `t` is turned off on this reading: who takes over as main, if `t` is the main screen.
    static func mainMove(_ t: ScreenState, in s: [ScreenState]) -> MainMove? {
        guard t.main, let n = newMain(replacing: t.uuid, in: s) else { return nil }
        return MainMove(uuid: n.uuid, x: n.x, y: n.y)
    }

    /// Every active screen, the one being turned off included, moves so that `n` sits at 0,0: that is what makes it the main one.
    /// All keep their place relative to each other. Screens that are mirrored follow the screen they mirror.
    public static func promotion(_ n: ScreenState, in s: [ScreenState]) -> [OriginMove] {
        s.filter(\.active).map { OriginMove(id: $0.id, x: $0.x - n.x, y: $0.y - n.y) }
    }

    /// The moves that make the entry's screen the main one again, or nil when they must not be made: the entry carries no move,
    /// the screen is not shown active yet, or the screen that took over is no longer the main one (the user, a layout or macOS
    /// chose another main meanwhile: that choice stays). The screen goes to 0,0 and every other active screen moves back by the
    /// distance the new main was from it.
    public static func restoreMain(_ entry: DisplayOff.Entry, screens s: [ScreenState]) -> [OriginMove]? {
        guard !allAsleep(s), let mv = RestorePayload.parse(entry.restore).main,
              let t = s.first(where: { $0.uuid == entry.key }), t.active, !t.main,
              let n = s.first(where: { $0.uuid == mv.uuid }), n.main, n.active else { return nil }
        return [OriginMove(id: t.id, x: 0, y: 0)] + s.filter { $0.active && $0.uuid != entry.key }.map { OriginMove(id: $0.id, x: $0.x + mv.x, y: $0.y + mv.y) }
    }

    /// Turns the screen off. `blocked` is why nothing may change right now (another process owns the screens, TV mode, a trial).
    /// Order: check, write the record, read the screens again and check again against the list from before, then call with the
    /// display number of that last reading. A refused call puts the list back; an unclear one keeps the record.
    ///
    /// The list goes in and comes back as a value, and `persist` writes the list it is GIVEN: nothing reads the caller's own copy
    /// while the flow runs (a property read during an inout access still holds the old value and would persist it).
    public static func turnOff(_ uuid: String, list: DisplayOff.List, blocked: String?, read: () -> [ScreenState],
                               persist: (DisplayOff.List) -> Bool, disable: (UInt32) -> DisplayCall,
                               identity: (UInt32) -> String? = { _ in nil },
                               move: ([OriginMove]) -> DisplayCall = { _ in .refused("moving the main screen is not available") }) -> (result: TurnOffResult, list: DisplayOff.List) {
        if let b = blocked { return (.refused(b), list) }
        let first = read()
        if let why = check(uuid, in: first, off: list.keys) { return (.refused(why), list) }
        guard let t = first.first(where: { $0.uuid == uuid }) else { return (.refused(DisplayOffProblem.unknown.text), list) }
        let noRecord = "Daylit could not write its recovery record, so it did not turn the screen off (nothing was changed)."
        var now = list
        now.turnedOff(DisplayOff.Entry(key: uuid, name: t.name, restore: restorePayload(t.id, identity(t.id), mainMove(t, in: first))))
        guard persist(now) else { return (.refused(noRecord), list) }
        // The screens may have moved since the check (a plug, a change in System Settings): the final topology decides.
        let last = read()
        if let why = check(uuid, in: last, off: list.keys) {
            _ = persist(list)
            return (.refused(why), list)
        }
        guard let f = last.first(where: { $0.uuid == uuid }) else { _ = persist(list); return (.refused(DisplayOffProblem.unknown.text), list) }
        let record = DisplayOff.Entry(key: uuid, name: f.name, restore: restorePayload(f.id, identity(f.id), mainMove(f, in: last)))
        if record != now.entry(uuid) {
            now.turnedOff(record)
            guard persist(now) else { _ = persist(list); return (.refused(noRecord), list) }
        }
        // The main screen: another screen becomes the main one first, in its own configuration, and is checked on a new reading.
        // From here a failure puts the main screen back (`undo`), and the record, written above, covers a crash in between.
        var promoted = false
        if f.main, let n = newMain(replacing: uuid, in: last) {
            _ = move(promotion(n, in: last))
            let after = read()
            guard !allAsleep(after), after.first(where: { $0.uuid == n.uuid })?.main == true else {
                _ = persist(list)
                return (.refused(allAsleep(after) ? asleepText : "macOS did not make \(n.name) the main screen, so \(f.name) was not turned off. Nothing was changed."), list)
            }
            promoted = true
        }
        func undo() {
            guard promoted, let o = restoreMain(record, screens: read()) else { return }
            _ = move(o)
        }
        switch disable(f.id) {
        case .done: return (.done(name: f.name), now)
        case .refused(let e):
            undo()
            _ = persist(list)
            return (.refused("macOS refused: \(e). Nothing was changed."), list)
        case .uncertain(let e):
            // The last step failed. If the displays are asleep, or that screen is still shown as active, nothing was turned off:
            // no stale record. Otherwise it may have been applied and the record stays until that screen is seen active again.
            let after = read()
            if allAsleep(after) || after.first(where: { $0.uuid == uuid })?.active == true {
                undo()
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
    public static func restorePayload(_ id: UInt32, _ identity: String?, _ main: MainMove? = nil) -> String { RestorePayload.text(id, identity, main) }

    /// `identityOf` reads a display number's hardware identity (vendor, model, serial) right now; it is the proof used when the
    /// UUID cannot be read, which is always the case for a display that is turned off.
    public static func restoreStep(_ entry: DisplayOff.Entry, screens s: [ScreenState], trusted: Bool = false, uuidOf: (UInt32) -> String?,
                                   identityOf: (UInt32) -> String? = { _ in nil }) -> RestoreStep {
        if allAsleep(s) { return .unclear("the displays are asleep") }   // nothing can change, and nothing may be judged "active" now
        if let here = s.first(where: { $0.uuid == entry.key }) {
            return here.active ? .alreadyActive : .enable(here.id)   // seen but inactive: its CURRENT number, not the old one
        }
        let payload = RestorePayload.parse(entry.restore)
        guard let saved = payload.id else { return .unclear("its saved display number is not readable") }
        let savedIdentity = payload.identity
        // No screen in the reading (a failed read, or a closed lid with every external screen off, where macOS lists only its
        // placeholder): only a positive proof that the saved number is this very monitor is enough, never trust alone.
        if s.isEmpty {
            if let who = uuidOf(saved) { return who == entry.key ? .enable(saved) : .unclear("display number \(saved) now belongs to another monitor") }
            let now = identityOf(saved)
            if let want = savedIdentity, now == want { return .enable(saved) }
            return .unclear("no screen could be read yet (display \(saved) reads as \(now ?? "nothing"), saved \(savedIdentity ?? "nothing"))")
        }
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
