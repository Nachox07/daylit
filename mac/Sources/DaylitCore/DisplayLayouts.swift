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
    public init(uuid: String, name: String, x: Int, y: Int, main: Bool = false, mirrorOf: String? = nil, mode: DisplayMode) {
        self.uuid = uuid; self.name = name; self.x = x; self.y = y; self.main = main; self.mirrorOf = mirrorOf; self.mode = mode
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
    public init(uuid: String, modes: [DisplayMode]) { self.uuid = uuid; self.modes = modes }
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
        case .busy: return "Finish the screen change that is waiting, turn displays back on, and leave TV mode first."
        }
    }
    private static func list(_ n: [String]) -> String { n.count <= 2 ? n.joined(separator: " and ") : n.prefix(2).joined(separator: ", ") + " and \(n.count - 2) more" }
}

public enum DisplayLayouts {
    public static let maxLayouts = 20
    public static let maxNameLength = 40
    /// Positions beyond this are damage, not a desktop.
    static let limit = 1_000_000

    public static func describe(_ m: DisplayMode) -> String {
        "\(m.width)x\(m.height)\(m.hiDPI ? " sharp" : "")" + (m.knownRefresh ? " \(DisplayModes.rateText(m.refresh))" : "")
    }

    // MARK: validating and planning

    /// The steps that turn what is connected into `layout`, or the reason it cannot be done. Checked in full
    /// before anything is touched: every saved display is connected and every connected one is in the layout
    /// (a display left out could overlap), exactly one non-mirrored display is main at 0,0, mirrors point at a
    /// non-mirrored display of the layout, every non-mirrored display's exact mode is listed, and no two
    /// screens overlap. With `current` only what differs becomes a step; with nil every display is set.
    public static func plan(_ layout: DisplayLayout, present: [LiveDisplay], current: DisplayLayout?) -> Result<[LayoutStep], LayoutProblem> {
        let ds = layout.displays
        guard !ds.isEmpty else { return .failure(.empty) }
        let uuids = ds.map(\.uuid)
        guard Set(uuids).count == uuids.count, !uuids.contains(""),
              ds.allSatisfy({ abs($0.x) <= limit && abs($0.y) <= limit }) else { return .failure(.unreadable) }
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

        // Each non-mirrored display's mode, as macOS lists it.
        var picks: [String: DisplayMode] = [:]
        for d in solo {
            guard let pick = DisplayModes.exact(DisplayModes.usable(live[d.uuid]!.modes), d.mode) else {
                return .failure(.modeUnavailable(d.name, describe(d.mode)))
            }
            picks[d.uuid] = pick
        }
        // Screens are laid out in points; two that share any area would hide each other's corner.
        for i in solo.indices { for j in solo.indices where j > i {
            let a = solo[i], b = solo[j], ma = picks[a.uuid]!, mb = picks[b.uuid]!
            if a.x < b.x + mb.width, b.x < a.x + ma.width, a.y < b.y + mb.height, b.y < a.y + ma.height { return .failure(.overlap(a.name, b.name)) }
        } }

        var steps: [LayoutStep] = []
        for d in ds {
            let was = current?.display(d.uuid)
            var setMode = picks[d.uuid]   // a mirrored display keeps its mode
            if let was, was.mirrorOf == nil, let p = setMode, was.mode.same(as: p) { setMode = nil }
            let place = was == nil || was!.mirrorOf != d.mirrorOf || (d.mirrorOf == nil && (was!.x != d.x || was!.y != d.y))
            if setMode != nil || place {
                steps.append(LayoutStep(uuid: d.uuid, setMode: setMode, place: place, mirrorOf: d.mirrorOf, x: d.x, y: d.y))
            }
        }
        return .success(steps)
    }

    /// True when the layout already is the current arrangement: nothing to try, no countdown.
    public static func isSame(_ layout: DisplayLayout, as current: DisplayLayout) -> Bool {
        guard layout.displays.count == current.displays.count else { return false }
        for d in layout.displays {
            guard let c = current.display(d.uuid), c.mirrorOf == d.mirrorOf else { return false }
            if d.mirrorOf == nil && (c.x != d.x || c.y != d.y || c.main != d.main || !c.mode.same(as: d.mode)) { return false }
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
        return Array(f.layouts.filter { !$0.displays.isEmpty && cleanName($0.name) != nil && seen.insert($0.name.lowercased()).inserted }.prefix(maxLayouts))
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

/// The displays Daylit turned off, with where each sat so it can come back. Held in memory only: the change
/// is for this app, so macOS brings them all back by itself when Daylit quits or crashes.
public struct TurnedOff: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        public let name: String
        public let x: Int, y: Int
        public init(name: String, x: Int, y: Int) { self.name = name; self.x = x; self.y = y }
    }
    public private(set) var places: [String: Place] = [:]
    public init() {}
    public var isEmpty: Bool { places.isEmpty }
    public func contains(_ uuid: String) -> Bool { places[uuid] != nil }

    /// Call once macOS accepted the change; `d` is the display as it was before.
    public mutating func turnedOff(_ d: LayoutDisplay) { places[d.uuid] = Place(name: d.name, x: d.x, y: d.y) }
    public mutating func turnedOn(_ uuid: String) { places[uuid] = nil }
    /// Forgets displays that are gone or no longer mirror (someone changed it in System Settings). The uuids dropped.
    @discardableResult public mutating func reconcile(with current: DisplayLayout) -> [String] {
        let gone = places.keys.filter { current.display($0)?.mirrorOf == nil }.sorted()
        for u in gone { places[u] = nil }
        return gone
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
    /// The user pressed Keep in time: the layout that was tried (the caller now saves it for good).
    public mutating func keep(now: Double) -> DisplayLayout? {
        guard canKeep(now: now), let t = trying else { return nil }
        trying = nil
        return t.applied
    }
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
