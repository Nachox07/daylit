// Display layouts and turning a display off (macOS only): the decisions, with no AppKit or CoreGraphics so
// they can be tested. A layout is the arrangement of every connected display (which one is main, where each
// sits, what mirrors what, and each display's mode), keyed by display UUID. Applying one is all or nothing:
// it is checked first, against what is connected right now, and a layout that cannot be applied in full
// changes nothing. Turning a display off means mirroring it into the main display (public API, reversible);
// the rules for what may be turned off are here too. Windows has no twin yet.
import Foundation

/// One display inside a layout. `x`, `y` are in points, main display at 0,0 (how macOS places displays).
/// A mirrored display has no place of its own: `mirrorOf` is the UUID of the display it copies.
public struct LayoutDisplay: Codable, Equatable, Hashable, Sendable {
    public var uuid: String
    public var name: String
    public var x: Int, y: Int
    public var main: Bool
    public var mirrorOf: String?
    public var mode: DisplayMode
    /// The display is turned a quarter: its bounds are the mode's height by its width. Daylit cannot rotate.
    public var rotated: Bool
    /// Older saved layouts only have `rotated` and cannot distinguish opposite turns.
    public var rotation: Double?
    public init(uuid: String, name: String, x: Int, y: Int, main: Bool = false, mirrorOf: String? = nil, mode: DisplayMode, rotated: Bool = false, rotation: Double? = nil) {
        self.uuid = uuid; self.name = name; self.x = x; self.y = y; self.main = main; self.mirrorOf = mirrorOf; self.mode = mode; self.rotated = rotated
        self.rotation = rotation
    }

    func matchesRotation(_ angle: Double?, rotated: Bool) -> Bool {
        if let rotation, let angle { return rotation == angle }
        return self.rotated == rotated
    }
    /// Width and height on the desktop, in points, as the screen sits (rotation included).
    public func size(of m: DisplayMode? = nil) -> (w: Int, h: Int) {
        let m = m ?? mode
        return quarterTurn ? (m.height, m.width) : (m.width, m.height)
    }

    fileprivate var quarterTurn: Bool { rotation.map(Self.swapsAxes) ?? rotated ?? false }
    private static func swapsAxes(_ angle: Double) -> Bool { abs(angle.truncatingRemainder(dividingBy: 180)) == 90 }

    fileprivate func matchesRotation(_ angle: Double) -> Bool {
        rotation.map { $0 == angle } ?? (quarterTurn == Self.swapsAxes(angle))
    }
}

public struct DisplayLayout: Codable, Equatable, Sendable {
    public var name: String
    public var displays: [LayoutDisplay]
    public init(name: String, displays: [LayoutDisplay]) { self.name = name; self.displays = displays }
    public func display(_ uuid: String) -> LayoutDisplay? { displays.first { $0.uuid == uuid } }
}

/// A display that is connected right now, with every mode macOS lists for it.
public struct LiveDisplay: Equatable, Sendable {
    public let uuid: String
    public let modes: [DisplayMode]
    public let rotated: Bool
    public let rotation: Double?
    public init(uuid: String, modes: [DisplayMode], rotated: Bool = false, rotation: Double? = nil) {
        self.uuid = uuid; self.modes = modes; self.rotated = rotated; self.rotation = rotation
    }
}

/// What has to change on one display. A nil `setMode` leaves the mode alone; `place` says whether its
/// mirroring and position are set.
public struct LayoutStep: Equatable, Sendable {
    public let uuid: String
    public let setMode: DisplayMode?   // a mode macOS lists (its own id), never just the saved one
    public let place: Bool
    public let mirrorOf: String?
    public let x: Int, y: Int
    public init(uuid: String, setMode: DisplayMode?, place: Bool, mirrorOf: String?, x: Int, y: Int) {
        self.uuid = uuid; self.setMode = setMode; self.place = place; self.mirrorOf = mirrorOf; self.x = x; self.y = y
    }
}

/// Why a layout cannot be applied. Whatever it is, nothing was changed.
public enum LayoutProblem: Error, Equatable, Sendable {
    case empty
    case unreadable                       // duplicate display, several main displays, positions out of range
    case missing([String])                // names of saved displays that are not connected
    case extra(Int)                       // connected displays the layout does not know
    case badMain(String)
    case badMirror(String)
    case modeUnavailable(String, String)  // display name, the mode as text
    case overlap(String, String)
    case disconnected(String)             // a screen that touches no other: macOS would move it
    case rotationChanged(String)          // turned differently now than when saved: Daylit cannot rotate
    case busy                             // another trial is waiting, a display is turned off, TV mode is on

    public var text: String {
        switch self {
        case .empty: return "The layout has no displays."
        case .unreadable: return "The layout is damaged and cannot be applied."
        case .missing(let n): return "\(Self.list(n)) \(n.count == 1 ? "is" : "are") not connected, so the layout was not applied."
        case .extra(let n): return "\(n) connected display\(n == 1 ? " is" : "s are") not in the layout, so it was not applied."
        case .badMain(let n): return "\(n) cannot be the main display in this layout, so it was not applied."
        case .badMirror(let n): return "\(n) cannot mirror the display the layout names, so it was not applied."
        case .modeUnavailable(let n, let m): return "\(n) no longer lists \(m), so the layout was not applied."
        case .overlap(let a, let b): return "\(a) and \(b) would overlap, so the layout was not applied."
        case .disconnected(let n): return "\(n) would not touch any other screen, so the layout was not applied."
        case .rotationChanged(let n): return "\(n) is turned differently than when the layout was saved, so it was not applied."
        case .busy: return "Finish the screen change that is waiting, turn displays back on, and leave TV mode first."
        }
    }
    private static func list(_ n: [String]) -> String { n.count <= 2 ? n.joined(separator: " and ") : n.prefix(2).joined(separator: ", ") + " and \(n.count - 2) more" }
}

public enum DisplayLayouts {
    public static let maxLayouts = 20
    public static let maxNameLength = 40
    /// Positions and sizes beyond this are damage, not a desktop. Checked before any arithmetic (abs(Int.min) traps).
    static let limit = 100_000

    /// Every number in the layout is inside `limit`: positions, and each display's mode size.
    public static func sane(_ l: DisplayLayout) -> Bool {
        func ok(_ v: Int) -> Bool { v >= -limit && v <= limit }
        return l.displays.allSatisfy { d in
            ok(d.x) && ok(d.y) && [d.mode.width, d.mode.height, d.mode.pixelWidth, d.mode.pixelHeight].allSatisfy { $0 >= 1 && $0 <= limit }
        }
    }

    public static func describe(_ m: DisplayMode) -> String {
        "\(m.width)x\(m.height)\(m.hiDPI ? " sharp" : "")" + (m.knownRefresh ? " \(DisplayModes.rateText(m.refresh))" : "")
    }

    // MARK: validating and planning

    /// The steps that turn what is connected into `layout`, or the reason it cannot be done. Checked in full
    /// before anything is touched: every saved display is connected and every connected one is in the layout
    /// (a display left out could overlap), exactly one non-mirrored display is main at 0,0, mirrors point at a
    /// non-mirrored display of the layout, every display's exact mode is listed, and no two
    /// screens overlap. With `current` only what differs becomes a step; with nil every display is set.
    public static func plan(_ layout: DisplayLayout, present: [LiveDisplay], current: DisplayLayout?) -> Result<[LayoutStep], LayoutProblem> {
        let ds = layout.displays
        guard !ds.isEmpty else { return .failure(.empty) }
        let uuids = ds.map(\.uuid)
        guard Set(uuids).count == uuids.count, !uuids.contains(""), sane(layout) else { return .failure(.unreadable) }
        let live = Dictionary(present.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        let missing = ds.filter { live[$0.uuid] == nil }.map(\.name)
        if !missing.isEmpty { return .failure(.missing(missing)) }
        let extra = Set(live.keys).subtracting(uuids).count
        if extra > 0 { return .failure(.extra(extra)) }

        let solo = ds.filter { $0.mirrorOf == nil }
        let mains = solo.filter(\.main)
        if mains.count > 1 || ds.contains(where: { $0.mirrorOf != nil && $0.main }) { return .failure(.unreadable) }
        guard let main = mains.first else { return .failure(.badMain((solo.first ?? ds[0]).name)) }
        guard main.x == 0, main.y == 0 else { return .failure(.badMain(main.name)) }
        for d in ds {
            guard let t = d.mirrorOf else { continue }
            guard t != d.uuid, let target = ds.first(where: { $0.uuid == t }), target.mirrorOf == nil else { return .failure(.badMirror(d.name)) }
        }

        for d in solo {
            let l = live[d.uuid]!
            if !d.matchesRotation(l.rotation, rotated: l.rotated) { return .failure(.rotationChanged(d.name)) }
        }
        // Each display's mode (mirrored ones too), as macOS lists it.
        var picks: [String: DisplayMode] = [:]
        for d in ds {
            guard let pick = DisplayModes.exact(DisplayModes.usable(live[d.uuid]!.modes), d.mode) else {
                return .failure(.modeUnavailable(d.name, describe(d.mode)))
            }
            picks[d.uuid] = pick
        }
        // Screens are laid out in points, rotation included; two that share any area would hide each other's
        // corner, and one that touches no other is moved by macOS (so the layout would not come out as saved).
        let rects = solo.map { d -> Rect in let sz = d.size(of: picks[d.uuid]); return Rect(name: d.name, x: d.x, y: d.y, w: sz.w, h: sz.h) }
        for i in rects.indices { for j in rects.indices where j > i {
            let a = rects[i], b = rects[j]
            if a.x < b.x + b.w, b.x < a.x + a.w, a.y < b.y + b.h, b.y < a.y + a.h { return .failure(.overlap(a.name, b.name)) }
        } }
        if let lost = unreachable(rects) { return .failure(.disconnected(lost)) }

        var steps: [LayoutStep] = []
        for d in ds {
            let was = current?.display(d.uuid)
            var setMode = picks[d.uuid]
            if let was, let p = setMode, was.mode.same(as: p) { setMode = nil }
            let place = was == nil || was!.mirrorOf != d.mirrorOf || (d.mirrorOf == nil && (was!.x != d.x || was!.y != d.y))
            if setMode != nil || place {
                steps.append(LayoutStep(uuid: d.uuid, setMode: setMode, place: place, mirrorOf: d.mirrorOf, x: d.x, y: d.y))
            }
        }
        return .success(steps)
    }

    struct Rect { let name: String; let x: Int, y: Int, w: Int, h: Int }
    /// Two screens touch when they share an edge over some length (a shared corner is not enough).
    static func touch(_ a: Rect, _ b: Rect) -> Bool {
        let sideBySide = (a.x + a.w == b.x || b.x + b.w == a.x) && a.y < b.y + b.h && b.y < a.y + a.h
        let stacked = (a.y + a.h == b.y || b.y + b.h == a.y) && a.x < b.x + b.w && b.x < a.x + a.w
        return sideBySide || stacked
    }
    /// The name of a screen not connected to the first one through touching screens, or nil.
    static func unreachable(_ r: [Rect]) -> String? {
        guard !r.isEmpty else { return nil }
        var seen: Set<Int> = [0], queue = [0]
        while let i = queue.popLast() {
            for j in r.indices where !seen.contains(j) && touch(r[i], r[j]) { seen.insert(j); queue.append(j) }
        }
        return r.indices.first { !seen.contains($0) }.map { r[$0].name }
    }

    /// What a rollback could do when the screens changed under a trial (a monitor plugged in or out).
    public struct Partial: Equatable, Sendable {
        public let steps: [LayoutStep]
        /// False while a display's original mode or rotation is unavailable: the rollback must stay pending.
        public let complete: Bool
    }

    /// What can still be put back: the steps for displays that are in both `back` and `current`. A display
    /// whose exact mode is not listed is left entirely as it is (never unmirrored or moved with the wrong mode)
    /// and makes the result incomplete. A mirror of a display that is gone cannot be restored and is skipped.
    public static func partialRollback(_ back: DisplayLayout, present: [LiveDisplay], current: DisplayLayout) -> Partial {
        let live = Dictionary(present.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        let here = Set(current.displays.map(\.uuid))
        var steps: [LayoutStep] = []
        var complete = true
        for d in back.displays {
            guard let was = current.display(d.uuid), let l = live[d.uuid] else { continue }
            if let t = d.mirrorOf, !here.contains(t) { continue }   // its target is gone: leave it as it is
            if d.mirrorOf == nil, !d.matchesRotation(l.rotation, rotated: l.rotated) { complete = false; continue }
            guard let p = DisplayModes.exact(DisplayModes.usable(l.modes), d.mode) else {
                if !was.mode.same(as: d.mode) || was.mirrorOf != d.mirrorOf { complete = false }
                continue
            }
            let setMode: DisplayMode? = was.mode.same(as: p) ? nil : p
            let place = was.mirrorOf != d.mirrorOf || (d.mirrorOf == nil && (was.x != d.x || was.y != d.y))
            if setMode != nil || place { steps.append(LayoutStep(uuid: d.uuid, setMode: setMode, place: place, mirrorOf: d.mirrorOf, x: d.x, y: d.y)) }
        }
        return Partial(steps: steps, complete: complete)
    }

    /// True when the layout already is the current arrangement: nothing to try, no countdown.
    public static func isSame(_ layout: DisplayLayout, as current: DisplayLayout) -> Bool {
        guard layout.displays.count == current.displays.count else { return false }
        for d in layout.displays {
            guard let c = current.display(d.uuid), c.mirrorOf == d.mirrorOf else { return false }
            if !c.mode.same(as: d.mode) { return false }
            if d.mirrorOf == nil && (c.x != d.x || c.y != d.y || c.main != d.main || !d.matchesRotation(c.rotation, rotated: c.rotated)) { return false }
        }
        return true
    }

    // MARK: the saved list

    /// A name worth keeping: trimmed, inner whitespace collapsed, at most `maxNameLength`, not empty.
    public static func cleanName(_ raw: String) -> String? {
        let one = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let cut = String(one.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? nil : cut
    }

    /// The list with `layout` saved: the same name (any case) is replaced in place, a new one goes last.
    /// Nil when the list is full.
    public static func saving(_ layout: DisplayLayout, into list: [DisplayLayout]) -> [DisplayLayout]? {
        var out = list
        if let i = out.firstIndex(where: { $0.name.caseInsensitiveCompare(layout.name) == .orderedSame }) { out[i] = layout; return out }
        guard out.count < maxLayouts else { return nil }
        out.append(layout)
        return out
    }
    public static func removing(_ name: String, from list: [DisplayLayout]) -> [DisplayLayout] {
        list.filter { $0.name.caseInsensitiveCompare(name) != .orderedSame }
    }

    private struct File: Codable { var layouts: [DisplayLayout] }
    public static func encode(_ list: [DisplayLayout]) -> Data? {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? e.encode(File(layouts: list))
    }
    /// The saved layouts; nil when the data cannot be read (the caller keeps the file as it is). Layouts
    /// with a bad name or no displays are dropped, and the list is cut to `maxLayouts`.
    public static func decode(_ data: Data) -> [DisplayLayout]? {
        guard let f = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        var seen = Set<String>()
        return Array(f.layouts.filter { !$0.displays.isEmpty && sane($0) && cleanName($0.name) != nil && seen.insert($0.name.lowercased()).inserted }.prefix(maxLayouts))
    }
}

// MARK: turning a display off

public enum TurnOffProblem: Error, Equatable, Sendable {
    case unknown, alreadyOff, isMain, isMirrored, onlyScreen

    public var text: String {
        switch self {
        case .unknown: return "That screen is not connected."
        case .alreadyOff: return "That screen is already mirroring another one."
        case .isMain: return "The main screen cannot be turned off. Make another screen main in System Settings → Displays first."
        case .isMirrored: return "Another screen mirrors this one. Turn that one back on first."
        case .onlyScreen: return "The last active screen cannot be turned off."
        }
    }
}

public enum TurnOff {
    /// The display `uuid` is mirrored into: the main display. Refused for the main display, one that already
    /// mirrors, one that others mirror, and whenever it would leave no active screen (fewer than two
    /// non-mirrored displays), so a turned-off screen always leaves a picture somewhere.
    public static func target(of uuid: String, in current: DisplayLayout) -> Result<String, TurnOffProblem> {
        guard let d = current.display(uuid) else { return .failure(.unknown) }
        if d.mirrorOf != nil { return .failure(.alreadyOff) }
        if current.displays.contains(where: { $0.mirrorOf == uuid }) { return .failure(.isMirrored) }
        let active = current.displays.filter { $0.mirrorOf == nil }
        guard active.count >= 2 else { return .failure(.onlyScreen) }
        guard !d.main else { return .failure(.isMain) }
        guard let main = active.first(where: \.main) else { return .failure(.onlyScreen) }
        return .success(main.uuid)
    }
}

/// The displays Daylit turned off, with how each looked so it can come back exactly. Held in memory only: the
/// change is for this app, so macOS brings them all back by itself when Daylit quits or crashes.
public struct TurnedOff: Equatable, Sendable {
    /// How long a turn-off may go unconfirmed (macOS not yet reporting the mirror) before the display, seen
    /// extended and not mirroring since, is forgotten. Long, so a late mirror still finds its record.
    public static let grace: Double = 10

    public struct Place: Equatable, Sendable {
        public let name: String
        /// Where it sat; nil once the main display changed (the position meant something else).
        public var x: Int?, y: Int?
        public let mode: DisplayMode       // its own exact mode
        public let mainUUID: String        // the display it mirrors, and the mode that one had
        public let mainMode: DisplayMode
        public let since: Double
        public var confirmed = false       // macOS reported the mirror at least once
        public init(name: String, x: Int?, y: Int?, mode: DisplayMode, mainUUID: String, mainMode: DisplayMode, since: Double) {
            self.name = name; self.x = x; self.y = y; self.mode = mode; self.mainUUID = mainUUID; self.mainMode = mainMode; self.since = since
        }
    }
    public private(set) var places: [String: Place] = [:]
    public init() {}
    public var isEmpty: Bool { places.isEmpty }
    public func contains(_ uuid: String) -> Bool { places[uuid] != nil }

    /// Call once macOS accepted the change; `d` and `main` are the displays as they were before it.
    public mutating func turnedOff(_ d: LayoutDisplay, main: LayoutDisplay, now: Double) {
        // The main display's mode from before the FIRST turn-off: once one screen is mirrored into it, its
        // current mode may be a lowered one that the mirror forced.
        let original = places.values.first { $0.mainUUID == main.uuid }?.mainMode ?? main.mode
        places[d.uuid] = Place(name: d.name, x: d.x, y: d.y, mode: d.mode, mainUUID: main.uuid, mainMode: original, since: now)
    }
    public mutating func turnedOn(_ uuid: String) { places[uuid] = nil }

    /// Brings the list in line with what macOS reports. Forgotten: a display that is unplugged; one that no
    /// longer mirrors, once the mirror was seen or `grace` seconds passed (macOS may report it late). A display
    /// that stays turned off while the main display changed loses its stored position. The uuids forgotten.
    @discardableResult public mutating func reconcile(with current: DisplayLayout, now: Double) -> [String] {
        var gone: [String] = []
        let main = current.displays.first { $0.mirrorOf == nil && $0.main }?.uuid
        for u in places.keys.sorted() {
            guard var p = places[u], let d = current.display(u) else { places[u] = nil; gone.append(u); continue }
            if d.mirrorOf != nil { p.confirmed = true }
            else if p.confirmed || now - p.since >= Self.grace { places[u] = nil; gone.append(u); continue }
            if d.mirrorOf != nil, main != p.mainUUID { p.x = nil; p.y = nil }
            places[u] = p
        }
        return gone
    }

    public enum TurnOnProblem: Error, Equatable, Sendable {
        case notOff                    // not turned off by Daylit, not mirrored now, or not connected
        case modeUnavailable(String)   // name of the screen whose original mode is not listed right now

        public var text: String {
            switch self {
            case .notOff: return "That screen is not turned off any more."
            case .modeUnavailable(let n): return "\(n)'s original resolution is not available right now, so it stays turned off. Try again in a moment."
            }
        }
    }

    /// The steps that bring `uuid` back: its own exact mode and place, and the main display's original mode.
    /// With a position stored it goes there. Without one (the main display changed) it goes at the right of
    /// the rightmost screen that is there, next to it and never overlapping. If an original mode is not listed
    /// right now nothing is done and the record stays, so Turn On can be tried again (never unmirrored at the
    /// wrong mode).
    public func turnOnSteps(_ uuid: String, current: DisplayLayout, present: [LiveDisplay]) -> Result<[LayoutStep], TurnOnProblem> {
        guard let p = places[uuid], let d = current.display(uuid), d.mirrorOf != nil else { return .failure(.notOff) }
        let live = Dictionary(present.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        guard let own = live[uuid] else { return .failure(.notOff) }
        let active = current.displays.filter { $0.mirrorOf == nil }
        var x = 0, y = 0
        if let px = p.x, let py = p.y { x = px; y = py }
        else {
            guard let right = active.max(by: { $0.x + $0.size().w < $1.x + $1.size().w }) else { return .failure(.notOff) }
            x = right.x + right.size().w; y = right.y
        }
        var steps: [LayoutStep] = []
        if let m = active.first(where: { $0.uuid == p.mainUUID }), let l = live[m.uuid], !m.mode.same(as: p.mainMode) {
            guard let pick = DisplayModes.exact(DisplayModes.usable(l.modes), p.mainMode) else { return .failure(.modeUnavailable(m.name)) }
            steps.append(LayoutStep(uuid: m.uuid, setMode: pick, place: false, mirrorOf: nil, x: m.x, y: m.y))
        }
        guard let mine = DisplayModes.exact(DisplayModes.usable(own.modes), p.mode) else { return .failure(.modeUnavailable(p.name)) }
        steps.append(LayoutStep(uuid: uuid, setMode: mine, place: true, mirrorOf: nil, x: x, y: y))
        return .success(steps)
    }
}

// MARK: trying a layout

/// The "Keep this?" safety for a layout. It is applied for this app only; unless confirmed within
/// `ModeSession.window` seconds it goes back to the arrangement from before. A rollback stays pending until
/// it was applied (`restored`) or dropped.
public struct LayoutTrial: Equatable, Sendable {
    public struct Trying: Equatable, Sendable {
        public let name: String
        public let applied: DisplayLayout
        public let previous: DisplayLayout
        public let deadline: Double
    }
    public private(set) var trying: Trying?
    public private(set) var pending: DisplayLayout?
    public init() {}

    public var isTrying: Bool { trying != nil }
    public var canStart: Bool { trying == nil && pending == nil }
    public var needsTimer: Bool { trying != nil || pending != nil }

    @discardableResult public mutating func started(name: String, applied: DisplayLayout, previous: DisplayLayout, now: Double) -> Bool {
        guard canStart else { return false }
        trying = Trying(name: name, applied: applied, previous: previous, deadline: now + ModeSession.window)
        return true
    }
    public func canKeep(now: Double) -> Bool { trying.map { now < $0.deadline } ?? false }
    /// The user pressed Keep in time. The trial is closed here, before the caller saves anything: a Keep after
    /// the deadline is refused, and a time-up cannot revert while the (slow) save runs.
    public mutating func keep(now: Double) -> Trying? {
        guard canKeep(now: now), let t = trying else { return nil }
        trying = nil
        return t
    }
    /// The save after Keep failed: go back to the arrangement from before.
    public mutating func queueRollback(_ previous: DisplayLayout) { pending = previous }
    /// Go Back: the rollback is queued.
    public mutating func revert() {
        guard let t = trying else { return }
        trying = nil; pending = t.previous
    }
    /// About once a second: true when the time ran out and the rollback was queued.
    public mutating func tick(now: Double) -> Bool {
        guard let t = trying, now >= t.deadline else { return false }
        revert(); return true
    }
    public func secondsLeft(now: Double) -> Int? { trying.map { max(0, Int(($0.deadline - now).rounded(.up))) } }
    public mutating func restored() { pending = nil }
}
