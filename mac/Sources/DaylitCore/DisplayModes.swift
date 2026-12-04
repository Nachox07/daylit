// Resolution, sharp text and refresh rate per display (macOS only): the decisions, with no AppKit or
// CoreGraphics so they can be tested. The app lists the modes macOS offers for a display, this file turns
// them into slider stops, refresh rates and a pick, and runs the "keep this?" countdown that undoes a
// change nobody confirmed. Windows has no twin yet.
import Foundation

/// One mode macOS lists for a display. Points are what the desktop is laid out in; pixels are what the
/// panel shows. More pixels than points means double density ("sharp text", HiDPI).
public struct DisplayMode: Hashable, Sendable, Codable {
    public let id: Int32
    public let width: Int, height: Int, pixelWidth: Int, pixelHeight: Int
    public let refresh: Double
    public let usable: Bool   // macOS says it may be used for the desktop
    public init(id: Int32 = 0, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refresh: Double, usable: Bool = true) {
        self.id = id; self.width = width; self.height = height
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.refresh = refresh; self.usable = usable
    }
    public var hiDPI: Bool { pixelWidth > width }
    public var size: DisplaySize { DisplaySize(width: width, height: height) }
    /// CoreGraphics reports 0 for the rate on some adapters: that is "unknown", never "0 Hz".
    public var knownRefresh: Bool { refresh.isFinite && refresh > 0 }
    /// The same size and density, whatever the rate.
    public func sameShape(as o: DisplayMode) -> Bool {
        width == o.width && height == o.height && pixelWidth == o.pixelWidth && pixelHeight == o.pixelHeight
    }
    /// The same mode, whatever macOS numbered it (it lists some modes twice under different ids). 59.94 Hz
    /// and 60 Hz are different modes.
    public func same(as o: DisplayMode) -> Bool {
        sameShape(as: o) && abs(refresh - o.refresh) < 0.01
    }
}

/// A slider stop: the size the desktop is laid out in, in points.
public struct DisplaySize: Hashable, Sendable {
    public let width: Int, height: Int
    public var text: String { "\(width) × \(height)" }
}

public enum DisplayModes {
    /// The modes that can be chosen at all.
    static func usable(_ modes: [DisplayMode]) -> [DisplayMode] {
        modes.filter { $0.usable && $0.width > 0 && $0.height > 0 && $0.refresh.isFinite }
    }

    /// True when macOS lists any double-density mode. Without one the switch is off: making such modes
    /// needs a virtual screen, which Daylit does not do for a real monitor.
    public static func hasHiDPI(_ modes: [DisplayMode]) -> Bool { usable(modes).contains { $0.hiDPI } }

    /// The panel's own shape. The largest mode usually shows it, but one outlier (a 4096×2160 mode on a
    /// 16:9 TV) would hide it, so of the three largest sizes the shape most modes share wins; a tie goes
    /// to the larger.
    static func nativeAspect(_ modes: [DisplayMode]) -> Double? {
        let singles = usable(modes).filter { !$0.hiDPI }
        let aspects = singles.map { Double($0.width) / Double($0.height) }
        let largest = Array(Set(singles.map(\.size))).sorted { $0.width * $0.height > $1.width * $1.height }.prefix(3)
        var best: (count: Int, aspect: Double)?
        for s in largest {
            let a = Double(s.width) / Double(s.height)
            let count = aspects.filter { abs($0 - a) / a <= 0.02 }.count
            if best == nil || count > best!.count { best = (count, a) }
        }
        return best?.aspect
    }

    /// Slider stops for one density, smallest first. Only sizes with the panel's shape (within 2 %): macOS
    /// also lists stretched 4:3 modes that nobody wants on a wide monitor. Sizes that differ by a pixel of
    /// height (1280×533 and 1280×534) are one stop, the one closest to the panel's shape. When the shape
    /// filter would leave fewer than two stops, every size is offered.
    public static func stops(_ modes: [DisplayMode], hiDPI: Bool) -> [DisplaySize] {
        let all = usable(modes).filter { $0.hiDPI == hiDPI }.map(\.size)
        let unique = Array(Set(all))
        func ordered(_ sizes: [DisplaySize]) -> [DisplaySize] {
            sizes.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
        }
        guard let aspect = nativeAspect(modes) else { return ordered(unique) }
        func off(_ s: DisplaySize) -> Double { abs(Double(s.width) / Double(s.height) - aspect) / aspect }
        let shaped = unique.filter { off($0) <= 0.02 }
        guard shaped.count >= 2 else { return ordered(unique) }
        var byWidth: [Int: DisplaySize] = [:]
        for s in shaped { if let have = byWidth[s.width], off(have) <= off(s) { continue }; byWidth[s.width] = s }
        return ordered(Array(byWidth.values))
    }

    /// The refresh rates one size offers, lowest first, each once (59.94 and 60 are two).
    public static func rates(_ modes: [DisplayMode], size: DisplaySize, hiDPI: Bool) -> [Double] {
        var seen = Set<Int>(), out: [Double] = []   // 59.94 and 60 are two rates
        for m in usable(modes) where m.knownRefresh && m.size == size && m.hiDPI == hiDPI && seen.insert(Int((m.refresh * 100).rounded())).inserted { out.append(m.refresh) }
        return out.sorted()
    }

    /// The mode for a size, density and refresh rate. With no rate (or an unknown one: 0), or one this size lacks, the nearest
    /// rate (the higher when two are equally near). Nil when macOS lists no such size and density.
    public static func pick(_ modes: [DisplayMode], size: DisplaySize, hiDPI: Bool, refresh: Double?) -> DisplayMode? {
        let fits = usable(modes).filter { $0.size == size && $0.hiDPI == hiDPI }
        guard !fits.isEmpty else { return nil }
        guard let refresh, refresh.isFinite, refresh > 0 else { return fits.max { ($0.refresh, -Double($0.id)) < ($1.refresh, -Double($1.id)) } }
        let known = fits.filter(\.knownRefresh)   // a mode with no known rate never beats one that has it
        return (known.isEmpty ? fits : known).min { a, b in
            let da = abs(a.refresh - refresh), db = abs(b.refresh - refresh)
            if da != db { return da < db }
            if a.refresh != b.refresh { return a.refresh > b.refresh }
            return a.id < b.id
        }
    }

    /// The listed mode that is exactly `want` (size, pixels and rate, within 0.01 Hz), for putting a saved
    /// mode back: never a near one. A mode macOS lists twice under two ids is one mode; the same id wins.
    public static func exact(_ modes: [DisplayMode], _ want: DisplayMode) -> DisplayMode? {
        modes.filter { $0.same(as: want) }.min { a, b in
            if (a.id == want.id) != (b.id == want.id) { return a.id == want.id }
            return a.id < b.id
        }
    }

    /// The stop closest to `size` (by points), for placing the slider on the current mode. Nil with no stops.
    public static func nearestStop(_ stops: [DisplaySize], to size: DisplaySize) -> Int? {
        stops.indices.min { abs(stops[$0].width * stops[$0].height - size.width * size.height) < abs(stops[$1].width * stops[$1].height - size.width * size.height) }
    }

    /// "144 Hz" or "59.94 Hz".
    public static func rateText(_ hz: Double) -> String {
        guard hz.isFinite, hz > 0 else { return "" }
        return hz == hz.rounded() ? "\(Int(hz)) Hz" : String(format: "%.2f Hz", hz)
    }
}

/// The "Keep this?" safety for one display. A change is tried first; unless the user confirms within
/// `window` seconds it goes back to the mode that worked. Time is passed in, so the countdown is testable.
public struct ModeSession: Equatable, Sendable {
    public static let window: Double = 15
    public static let historyLimit = 10

    public enum State: Equatable, Sendable {
        case idle
        case trying(previous: DisplayMode, deadline: Double)
    }
    public private(set) var state: State = .idle
    /// Modes the user kept before, newest last: what Undo goes back to.
    public private(set) var history: [DisplayMode] = []
    public init() {}

    public var isTrying: Bool { if case .trying = state { return true }; return false }
    public var canUndo: Bool { !isTrying && !history.isEmpty }

    /// A change macOS accepted (a refused one never gets here) while the display showed `current`. A second change before the first was
    /// confirmed keeps the first one's `previous`: that is the last mode known to show a picture.
    public mutating func applied(from current: DisplayMode, now: Double) {
        let previous: DisplayMode
        if case .trying(let p, _) = state { previous = p } else { previous = current }
        state = .trying(previous: previous, deadline: now + Self.window)
    }

    /// Keep is still allowed: a change waits and its time is not up (the revert is about to run).
    public func canKeep(now: Double) -> Bool {
        guard case .trying(_, let deadline) = state else { return false }
        return now < deadline
    }

    /// The user pressed Keep: the old mode joins the history. Refused (false) once the time is up.
    @discardableResult public mutating func keep(now: Double) -> Bool {
        guard canKeep(now: now), case .trying(let previous, _) = state else { return false }
        history.append(previous)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        state = .idle
        return true
    }

    /// The user pressed Revert: the mode to go back to. History is unchanged.
    public mutating func revert() -> DisplayMode? {
        guard case .trying(let previous, _) = state else { return nil }
        state = .idle
        return previous
    }

    /// Called about once a second. The mode to go back to when the time ran out, else nil.
    public mutating func tick(now: Double) -> DisplayMode? {
        guard case .trying(_, let deadline) = state, now >= deadline else { return nil }
        return revert()
    }

    /// Whole seconds left, counted up (14.2 s left reads 15), or nil when nothing waits.
    public func secondsLeft(now: Double) -> Int? {
        guard case .trying(_, let deadline) = state else { return nil }
        return max(0, Int((deadline - now).rounded(.up)))
    }

    /// The mode Undo goes back to, left in the history until the switch worked (`undone()`). Not while a
    /// change waits for its answer. No countdown: it showed a picture before.
    public var undoTarget: DisplayMode? { canUndo ? history.last : nil }
    public mutating func undone() { if canUndo { history.removeLast() } }
}

/// Every display's "Keep this?" session, keyed by the display's UUID: a numeric display id can be reused by
/// another monitor, and a monitor that briefly drops out after a mode change comes back under the same UUID.
/// A trial that ends (Go Back, or time up) becomes a pending rollback: it stays until it was applied
/// (`restored`), the user picks something else on that display, or Daylit quits. While any display has a
/// trial or a rollback waiting, no other display may change: keeping one change saves the whole layout, and
/// that must never save another display's untested mode.
public struct ModeTrials: Equatable, Sendable {
    public private(set) var sessions: [String: ModeSession] = [:]
    public private(set) var pending: [String: DisplayMode] = [:]
    public init() {}

    public func session(_ uuid: String) -> ModeSession { sessions[uuid] ?? ModeSession() }
    public var anyTrying: Bool { sessions.values.contains { $0.isTrying } }
    /// No display is trying a change, and no other display has a rollback waiting.
    public func canChange(_ uuid: String) -> Bool { !anyTrying && !pending.keys.contains { $0 != uuid } }
    public func canUndo(_ uuid: String) -> Bool { canChange(uuid) && pending[uuid] == nil && session(uuid).canUndo }
    /// The timer runs while a change waits or a rollback has not been applied yet.
    public var needsTimer: Bool { anyTrying || !pending.isEmpty }

    /// A change macOS accepted on `uuid`. Refused while any display is mid-trial, so the original mode
    /// stays the rollback target. Any rollback waiting for this display is dropped: the user chose again.
    @discardableResult public mutating func started(_ uuid: String, from current: DisplayMode, now: Double) -> Bool {
        guard canChange(uuid) else { return false }
        var s = session(uuid)
        // A rollback still waiting means the screen shows an unconfirmed mode: the new trial goes back to
        // the mode that worked, not to that one.
        s.applied(from: pending[uuid] ?? current, now: now)
        sessions[uuid] = s
        pending[uuid] = nil
        return true
    }
    public func canKeep(_ uuid: String, now: Double) -> Bool { session(uuid).canKeep(now: now) }
    @discardableResult public mutating func keep(_ uuid: String, now: Double) -> Bool {
        var s = session(uuid); let ok = s.keep(now: now); sessions[uuid] = s; return ok
    }
    /// Go Back: the trial ends and its rollback is queued (see `due`).
    public mutating func revert(_ uuid: String) {
        var s = session(uuid)
        if let back = s.revert() { pending[uuid] = back }
        sessions[uuid] = s
    }
    /// Once a second: trials whose time is up become pending rollbacks. The uuids that expired.
    public mutating func tick(now: Double) -> [String] {
        var out: [String] = []
        for uuid in sessions.keys.sorted() {
            var s = sessions[uuid]!
            guard let back = s.tick(now: now) else { continue }
            sessions[uuid] = s
            pending[uuid] = back
            out.append(uuid)
        }
        return out
    }

    public struct Restore: Equatable, Sendable {
        public let uuid: String, mode: DisplayMode
        public init(uuid: String, mode: DisplayMode) { self.uuid = uuid; self.mode = mode }
    }
    /// Rollbacks whose display is present (decided by UUID from a fresh read). They stay pending until `restored`.
    public func due(present: Set<String>) -> [Restore] {
        pending.keys.sorted().filter { present.contains($0) }.map { Restore(uuid: $0, mode: pending[$0]!) }
    }
    public mutating func restored(_ uuid: String) { pending[uuid] = nil }
    /// Rollbacks for displays that are gone: dropped, so they cannot block the others forever. The trial was
    /// for this app only, so macOS puts the old mode back by itself. The uuids dropped.
    public mutating func dropAbsent(present: Set<String>) -> [String] {
        let gone = pending.keys.filter { !present.contains($0) }.sorted()
        for u in gone { pending[u] = nil }
        return gone
    }

    /// What Undo goes back to, and the call that drops it from the history once the switch worked.
    public func undoTarget(_ uuid: String) -> DisplayMode? { canUndo(uuid) ? session(uuid).undoTarget : nil }
    public mutating func undone(_ uuid: String) {
        guard canUndo(uuid) else { return }
        var s = session(uuid); s.undone(); sessions[uuid] = s
    }
}
