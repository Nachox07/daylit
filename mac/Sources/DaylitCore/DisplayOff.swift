// Turning a monitor's picture off while keeping its USB hub on: which screen may be turned off, what Daylit remembers
// so everything it turned off comes back, and the small state file that survives a crash.
// windows/DisplayOff.cs is the twin; tests/parity/display-off.json holds the shared cases.
//
// Why this exists: the monitor's own power button also switches its USB hub (webcam, microphone, Ethernet) off. Taking
// the display out of the desktop instead leaves the monitor with no signal, so it goes to standby with the hub still on.
// On macOS that is a private SkyLight call, on Windows a detach of the display; both are in the app files, never here.
// The DDC power code (0xD6) is deliberately not used: its value 5 is the power button.
import Foundation

public enum DisplayOffProblem: Error, Equatable, Sendable {
    case unknown, alreadyOff, builtIn, onlyScreen

    public var text: String {
        switch self {
        case .unknown: return "That screen is not connected."
        case .alreadyOff: return "That screen is already turned off."
        case .builtIn: return "The built-in screen cannot be turned off here."
        case .onlyScreen: return "The last active screen cannot be turned off."
        }
    }
}

/// What a request to turn a screen's picture off comes to. The last screen that shows a picture is never turned off (with
/// a closed lid and no screen left the Mac would sleep within seconds and drop Ethernet and USB), but putting the displays
/// to sleep is safe there: the Mac stays awake and any mouse or key wakes them. So that one refusal becomes a sleep.
public enum TurnOffAction: Equatable, Sendable {
    case turnOff
    case sleepScreens
    case refused(DisplayOffProblem)
}

public enum DisplayOff {
    /// Said once when a turn-off became a sleep, and the help text of every "sleep the screens" control.
    public static let sleptInsteadText = "That's the only screen left, so Daylit put the screens to sleep instead; move the mouse to wake them."
    public static let sleepHelp = "Puts every screen to sleep, the way the computer does when idle. It stays awake, so network and USB keep working. Move the mouse or press a key to wake the screens."

    /// What a turn-off of `target` comes to: the same rules as `problem`, except that `onlyScreen` (the last active screen,
    /// also the one external screen left behind a closed lid) means "sleep the screens instead". Every other refusal stays.
    public static func action(target: String, builtIn: Bool, active: [String], off: [String]) -> TurnOffAction {
        switch problem(target: target, builtIn: builtIn, active: active, off: off) {
        case nil: return .turnOff
        case .onlyScreen?: return .sleepScreens
        case let p?: return .refused(p)
        }
    }

    /// What the state file keeps at most: a person has a handful of screens.
    public static let maxEntries = 16

    /// Why `target` may not be turned off, or nil when it may. `active` are the screens that show a desktop right now
    /// (online, not mirrored, not a virtual screen, not already off); `off` those Daylit turned off. The last active
    /// screen is never turned off, so a picture always stays somewhere. The main screen may be turned off like any other: Daylit
    /// first makes another active screen the main one (`newMain`), so no rule here depends on which screen is main.
    public static func problem(target: String, builtIn: Bool, active: [String], off: [String]) -> DisplayOffProblem? {
        if off.contains(target) { return .alreadyOff }
        guard active.contains(target) else { return .unknown }
        if builtIn { return .builtIn }
        return active.count >= 2 ? nil : .onlyScreen
    }

    /// One active screen that could become the main one, with its size in points.
    public struct Candidate: Equatable, Sendable {
        public var key: String, width: Int, height: Int
        public init(key: String, width: Int, height: Int) { self.key = key; self.width = width; self.height = height }
    }

    /// Which screen becomes the main one when the main screen is turned off: the largest by area, and on a tie the one whose
    /// key sorts first, so the same screens always give the same answer. `others` are the active screens except the target
    /// (and none in a mirror set). Nil when there is none.
    public static func newMain(_ others: [Candidate]) -> String? {
        others.min { a, b in
            let x = a.width * a.height, y = b.width * b.height
            return x != y ? x > y : a.key < b.key
        }?.key
    }

    /// True when nothing shows a desktop any more while Daylit still holds screens off (the others were unplugged or
    /// went to sleep for good): everything comes back at once so the user is never left with a dark Mac.
    public static func mustRestoreNow(active: Int, off: Int) -> Bool { off > 0 && active == 0 }

    /// One screen Daylit turned off. `restore` is a platform payload, opaque here: on macOS the display ID macOS needs to
    /// bring it back (plus, when it was the main screen, which screen took over: see DisplayOffFlow.RestorePayload), on Windows its saved place and mode.
    public struct Entry: Codable, Equatable, Sendable {
        public var key: String
        public var name: String
        public var restore: String
        public init(key: String, name: String, restore: String) { self.key = key; self.name = name; self.restore = restore }
    }

    /// The screens Daylit holds off, in the order they were turned off.
    public struct List: Equatable, Sendable {
        public private(set) var entries: [Entry] = []
        public init(_ entries: [Entry] = []) { self.entries = entries }
        public var isEmpty: Bool { entries.isEmpty }
        public var keys: [String] { entries.map(\.key) }
        public func contains(_ key: String) -> Bool { entries.contains { $0.key == key } }
        public func entry(_ key: String) -> Entry? { entries.first { $0.key == key } }

        /// Call once the system accepted the change. A screen turned off twice is kept once (the latest record).
        public mutating func turnedOff(_ e: Entry) {
            entries.removeAll { $0.key == e.key }
            entries.append(e)
        }
        public mutating func turnedOn(_ key: String) { entries.removeAll { $0.key == key } }

        /// A screen that is online again was brought back by the system (unplugged and plugged, or woken): it is no
        /// longer held off. Returns those, for the log.
        @discardableResult public mutating func reconcile(online: [String]) -> [Entry] {
            let back = entries.filter { online.contains($0.key) }
            entries.removeAll { online.contains($0.key) }
            return back
        }
    }

    /// Which screen a typed name means: an exact name (any case) wins, else a part of a name; one hit or nothing/many.
    public enum Pick: Equatable, Sendable { case one(Int), none, many }
    public static func pick(match: String, names: [String]) -> Pick {
        let m = match.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !m.isEmpty else { return .none }
        let exact = names.indices.filter { names[$0].lowercased() == m }
        if exact.count == 1 { return .one(exact[0]) }
        if exact.count > 1 { return .many }
        let part = names.indices.filter { names[$0].lowercased().contains(m) }
        return part.count == 1 ? .one(part[0]) : part.isEmpty ? .none : .many
    }

    // MARK: the state file

    private struct File: Codable {
        var off: [Entry]
        /// Keys of the screens a Daylit that quit while every display was asleep was holding off on purpose and could not restore.
        /// Absent in other files. Read leniently: anything that is not a list of text is ignored, and never costs the `off` entries.
        var heldWhileAsleep: [String]?
        /// Screens a Daylit that was ended by something other than the user's Quit had turned off (see `Remembered`).
        /// Absent in other files. Read leniently: one bad item means nothing is remembered, and never costs the `off` entries.
        var remembered: [Remembered]?

        init(off: [Entry], heldWhileAsleep: [String]?, remembered: [Remembered]?) { self.off = off; self.heldWhileAsleep = heldWhileAsleep; self.remembered = remembered }
        enum CodingKeys: String, CodingKey { case off, heldWhileAsleep, remembered }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            off = try c.decode([Entry].self, forKey: .off)
            heldWhileAsleep = (try? c.decodeIfPresent([String].self, forKey: .heldWhileAsleep)) ?? nil
            remembered = (try? c.decodeIfPresent([Remembered].self, forKey: .remembered)) ?? nil
        }
    }

    /// The file for these entries. There is no boot or session stamp on purpose: after a restart or logout the system brings the
    /// screens back itself, and an entry is cleared only when that same monitor (by UUID) is seen active, so a stale entry is
    /// harmless and one whose identity cannot be resolved is simply kept. `heldWhileAsleep` is written once, at quit, for the
    /// screens held off on purpose when the displays were asleep and the restore could not run (see `launchPlan`).
    public static func encode(_ list: List, heldWhileAsleep: [String] = [], remembered: [Remembered] = []) -> Data? {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? e.encode(File(off: list.entries, heldWhileAsleep: heldWhileAsleep.isEmpty ? nil : heldWhileAsleep,
                                  remembered: remembered.isEmpty ? nil : Array(remembered.prefix(maxEntries))))
    }

    /// The screens recorded; nil when the file cannot be read. A bad or repeated entry is dropped and the list is cut to `maxEntries`.
    public static func decode(_ data: Data) -> [Entry]? { decodeRecord(data)?.entries }

    /// The screens recorded and which of them the earlier Daylit held off on purpose while the displays slept; nil when unreadable.
    public static func decodeRecord(_ data: Data) -> (entries: [Entry], heldWhileAsleep: Set<String>, remembered: [Remembered])? {
        guard let f = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        var seen = Set<String>()
        let entries = Array(f.off.filter { !$0.key.isEmpty && !$0.restore.isEmpty && seen.insert($0.key).inserted }.prefix(maxEntries))
        return (entries, Set(f.heldWhileAsleep ?? []), f.remembered ?? [])
    }

    // MARK: launch after a quit that could not restore

    /// What the next launch does with the screens an earlier Daylit left in the file.
    public struct LaunchPlan: Equatable, Sendable {
        /// Taken over as held off, as if turned off in this run: listed, shown with "Turn On", restored at the next quit.
        public var held: [Entry]
        /// Brought back now, and retried until each is seen active (a crash, or a quit whose restore failed with the displays awake).
        public var recover: [Entry]
        /// Already seen active: back; only its main-screen move may still need undoing, then forget it.
        public var back: [Entry]
        /// Remembered screens (see `Remembered`) to turn off again once each is seen active and identified.
        public var again: [Remembered] = []
    }

    /// A screen Daylit had turned off when it was ended by something other than the user choosing Quit (an update or reinstall
    /// that stops it, a logout, a restart or shutdown). Daylit still turns the screen back on at that quit, for safety, and
    /// writes this so the next launch can turn it off again. `at` is when Daylit last held it off (seconds since 1970).
    /// The user's own Quit, and any Turn On, write nothing: that is the user saying "back on".
    public struct Remembered: Codable, Equatable, Sendable {
        public var key: String
        public var name: String
        public var restore: String
        public var at: Double
        public init(key: String, name: String, restore: String, at: Double) { self.key = key; self.name = name; self.restore = restore; self.at = at }
        public init(_ e: Entry, at: Double) { self.init(key: e.key, name: e.name, restore: e.restore, at: at) }
        public var entry: Entry { Entry(key: key, name: name, restore: restore) }
    }

    /// How long a screen stays remembered after Daylit last held it off, so an old memory (a monitor that was moved to another
    /// desk, a habit that changed) cannot surprise the user: 7 days.
    public static let rememberFor: Double = 7 * 24 * 3600

    /// What stays remembered: not past `rememberFor`, not dated in the future (a clock that moved), no repeated or empty key,
    /// none named in `skip`, at most `maxEntries`. The platform adds its own proof of identity on top (`canVerifyLater` on macOS).
    public static func stillRemembered(_ r: [Remembered], now: Double, skip: Set<String> = []) -> [Remembered] {
        var seen = Set<String>()
        return Array(r.filter {
            !$0.key.isEmpty && !$0.restore.isEmpty && $0.at.isFinite && $0.at <= now && now - $0.at <= rememberFor
                && !skip.contains($0.key) && seen.insert($0.key).inserted
        }.prefix(maxEntries))
    }

    /// What the launch does about one remembered screen on the current reading.
    public enum RememberStep: Equatable, Sendable {
        /// Not seen active yet, or it is the last screen that shows a picture: look again at the next display change.
        case wait
        /// Seen active and another screen shows a picture: turn it off now.
        case turnOff
        /// Never going to apply (already held off, or a built-in screen): forget it.
        case drop
    }

    /// `active` are the screens that show a picture now, `off` those Daylit holds off. A screen is turned off only once it is seen
    /// active, and never when that would leave no screen with a picture (Daylit never sleeps or darkens the last screen at launch).
    public static func rememberedStep(target: String, builtIn: Bool, active: [String], off: [String]) -> RememberStep {
        if off.contains(target) { return .drop }
        guard active.contains(target) else { return .wait }
        switch action(target: target, builtIn: builtIn, active: active, off: off) {
        case .turnOff: return .turnOff
        case .sleepScreens: return .wait
        case .refused: return .drop
        }
    }

    /// Whether the screen seen now is the monitor a memory names: its hardware identity (vendor-model-serial, read from the live
    /// display) equals the one saved with the memory. Without a saved identity nothing is ever turned off; a screen whose identity
    /// cannot be read yet is looked at again later, and a different one means the memory is about another monitor.
    public enum RememberIdentity: Equatable, Sendable { case same, unreadable, other }
    public static func rememberedIdentity(_ r: Remembered, now: String?) -> RememberIdentity {
        rememberedIdentity(saved: RestorePayload.parse(r.restore).identity, now: now)
    }
    /// The same rule on the two readings: nothing saved means never; nothing readable now means look again later.
    public static func rememberedIdentity(saved: String?, now: String?) -> RememberIdentity {
        guard let saved else { return .other }
        guard let now else { return .unreadable }
        return now == saved ? .same : .other
    }

    /// What a quit remembers: when it was not the user's Quit, every screen in `held` (the caller leaves out the ones it could not
    /// identify later), plus any earlier memory not yet applied (its `at` kept, so the 7 days count from when Daylit last held the screen off).
    /// The user's own Quit remembers nothing.
    public static func rememberAtQuit(userQuit: Bool, held: [Entry], pending: [Remembered], now: Double) -> [Remembered] {
        guard !userQuit else { return [] }
        let fresh = held.map { Remembered($0, at: now) }
        return stillRemembered(fresh + pending, now: now)
    }

    /// Whether Turn On could later prove this saved screen is the monitor it names: its record carries a hardware identity
    /// (vendor-model-serial). Without one `DisplayOffFlow.restoreStep` refuses to touch it, so it must not be taken over.
    public static func canVerifyLater(_ e: Entry) -> Bool { RestorePayload.parse(e.restore).identity != nil }

    /// A screen the user turned off stays off when Daylit was only restarted while the displays slept: the restore at quit could
    /// not run (macOS refuses every change while all displays sleep), and bringing the screen back at the next launch would light
    /// it up on wake. So a screen named in `held` (the file's `heldWhileAsleep`) that is not active yet and can be verified later
    /// is taken over as `held`. Every other screen (a crash, an old file, a quit with the displays awake, a screen that was still
    /// awaiting recovery, one without an identity) is `recover`ed as before. A held screen already `active` is `back`.
    /// The safety rules do not change: `DisplayOffFlow.mustRestoreAll` still brings everything back when no screen shows a picture.
    ///
    /// `remembered` (the file's list from a quit that was not the user's) becomes `again`: the ones still valid (`stillRemembered`,
    /// `now` in seconds since 1970), verifiable, and not already taken over as `held`.
    public static func launchPlan(_ entries: [Entry], held: Set<String>, active: [String],
                                  remembered: [Remembered] = [], now: Double = Date().timeIntervalSince1970) -> LaunchPlan {
        var plan = LaunchPlan(held: [], recover: [], back: [])
        for e in entries {
            if held.contains(e.key), active.contains(e.key) { plan.back.append(e) }
            else if held.contains(e.key), canVerifyLater(e) { plan.held.append(e) }
            else { plan.recover.append(e) }
        }
        plan.again = stillRemembered(remembered, now: now, skip: Set(plan.held.map(\.key))).filter { canVerifyLater($0.entry) }
        return plan
    }
}
