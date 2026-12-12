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

        init(off: [Entry], heldWhileAsleep: [String]?) { self.off = off; self.heldWhileAsleep = heldWhileAsleep }
        enum CodingKeys: String, CodingKey { case off, heldWhileAsleep }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            off = try c.decode([Entry].self, forKey: .off)
            heldWhileAsleep = (try? c.decodeIfPresent([String].self, forKey: .heldWhileAsleep)) ?? nil
        }
    }

    /// The file for these entries. There is no boot or session stamp on purpose: after a restart or logout the system brings the
    /// screens back itself, and an entry is cleared only when that same monitor (by UUID) is seen active, so a stale entry is
    /// harmless and one whose identity cannot be resolved is simply kept. `heldWhileAsleep` is written once, at quit, for the
    /// screens held off on purpose when the displays were asleep and the restore could not run (see `launchPlan`).
    public static func encode(_ list: List, heldWhileAsleep: [String] = []) -> Data? {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? e.encode(File(off: list.entries, heldWhileAsleep: heldWhileAsleep.isEmpty ? nil : heldWhileAsleep))
    }

    /// The screens recorded; nil when the file cannot be read. A bad or repeated entry is dropped and the list is cut to `maxEntries`.
    public static func decode(_ data: Data) -> [Entry]? { decodeRecord(data)?.entries }

    /// The screens recorded and which of them the earlier Daylit held off on purpose while the displays slept; nil when unreadable.
    public static func decodeRecord(_ data: Data) -> (entries: [Entry], heldWhileAsleep: Set<String>)? {
        guard let f = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        var seen = Set<String>()
        let entries = Array(f.off.filter { !$0.key.isEmpty && !$0.restore.isEmpty && seen.insert($0.key).inserted }.prefix(maxEntries))
        return (entries, Set(f.heldWhileAsleep ?? []))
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
    public static func launchPlan(_ entries: [Entry], held: Set<String>, active: [String]) -> LaunchPlan {
        var plan = LaunchPlan(held: [], recover: [], back: [])
        for e in entries {
            if held.contains(e.key), active.contains(e.key) { plan.back.append(e) }
            else if held.contains(e.key), canVerifyLater(e) { plan.held.append(e) }
            else { plan.recover.append(e) }
        }
        return plan
    }
}
