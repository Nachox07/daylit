// Resolution, sharp text and refresh rate per display (macOS only): the decisions, with no AppKit or
// CoreGraphics so they can be tested. The app lists the modes macOS offers for a display, this file turns
// them into slider stops, refresh rates and a pick, and runs the "keep this?" countdown that undoes a
// change nobody confirmed. Windows has no twin yet.
import Foundation

/// One mode macOS lists for a display. Points are what the desktop is laid out in; pixels are what the
/// panel shows. More pixels than points means double density ("sharp text", HiDPI).
public struct DisplayMode: Hashable, Sendable {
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
    /// The same mode, whatever macOS numbered it: macOS lists some modes twice under different ids.
    public func same(as o: DisplayMode) -> Bool {
        width == o.width && height == o.height && pixelWidth == o.pixelWidth && pixelHeight == o.pixelHeight
            && Int(refresh.rounded()) == Int(o.refresh.rounded())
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

    /// The panel's own shape: the largest single-density mode's width over height.
    static func nativeAspect(_ modes: [DisplayMode]) -> Double? {
        usable(modes).filter { !$0.hiDPI }.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            .map { Double($0.width) / Double($0.height) }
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

    /// The refresh rates one size offers, lowest first, each once (59.94 and 60 count as one).
    public static func rates(_ modes: [DisplayMode], size: DisplaySize, hiDPI: Bool) -> [Double] {
        var seen = Set<Int>(), out: [Double] = []
        for m in usable(modes) where m.size == size && m.hiDPI == hiDPI && seen.insert(Int(m.refresh.rounded())).inserted { out.append(m.refresh) }
        return out.sorted()
    }

    /// The mode for a size, density and refresh rate. With no rate, or one this size lacks, the nearest
    /// rate (the higher when two are equally near). Nil when macOS lists no such size and density.
    public static func pick(_ modes: [DisplayMode], size: DisplaySize, hiDPI: Bool, refresh: Double?) -> DisplayMode? {
        let fits = usable(modes).filter { $0.size == size && $0.hiDPI == hiDPI }
        guard !fits.isEmpty else { return nil }
        guard let refresh, refresh.isFinite else { return fits.max { ($0.refresh, -Double($0.id)) < ($1.refresh, -Double($1.id)) } }
        return fits.min { a, b in
            let da = abs(a.refresh - refresh), db = abs(b.refresh - refresh)
            if da != db { return da < db }
            if a.refresh != b.refresh { return a.refresh > b.refresh }
            return a.id < b.id
        }
    }

    /// The stop closest to `size` (by points), for placing the slider on the current mode. Nil with no stops.
    public static func nearestStop(_ stops: [DisplaySize], to size: DisplaySize) -> Int? {
        stops.indices.min { abs(stops[$0].width * stops[$0].height - size.width * size.height) < abs(stops[$1].width * stops[$1].height - size.width * size.height) }
    }

    /// "144 Hz" or "59.94 Hz".
    public static func rateText(_ hz: Double) -> String {
        hz == hz.rounded() ? "\(Int(hz)) Hz" : String(format: "%.2f Hz", hz)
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

    /// The user pressed Keep: the old mode joins the history.
    public mutating func keep() {
        guard case .trying(let previous, _) = state else { return }
        history.append(previous)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        state = .idle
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

    /// The mode Undo goes back to. Not while a change waits for its answer (Revert is that). The mode is
    /// taken off the history, and applying it needs no countdown: it showed a picture before.
    public mutating func undo() -> DisplayMode? {
        guard canUndo else { return nil }
        return history.removeLast()
    }
}
