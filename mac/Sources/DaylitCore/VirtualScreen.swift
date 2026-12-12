// Extra virtual screens (macOS only): the decisions behind the "Screens…" window and
// `Daylit --screen add|list|remove`, with no AppKit or CoreGraphics so they can be tested. TV mode
// uses the same `Spec` and mode list, so there is one place that knows how a virtual screen is described.
// Virtual screens live as long as the Daylit process (that is how CGVirtualDisplay works); nothing is saved.
import Foundation

public enum VirtualScreen {
    /// One screen: points, refresh rate, and whether pixels are doubled. TV mode's `TV.Mode` is this type.
    public struct Spec: Equatable, Sendable {
        public let width: Int, height: Int, refresh: Double, hiDPI: Bool
        public init(width: Int, height: Int, refresh: Double, hiDPI: Bool) {
            self.width = width; self.height = height; self.refresh = refresh; self.hiDPI = hiDPI
        }
        public var scale: Int { hiDPI ? 2 : 1 }
        public var pixelWidth: Int { width * scale }
        public var pixelHeight: Int { height * scale }
        /// "1920x1080 HiDPI, 60 Hz"
        public var summary: String { "\(width)x\(height)\(hiDPI ? " HiDPI" : ""), \(Int(refresh.rounded())) Hz" }
    }

    public struct Size: Equatable, Sendable {
        public let width: Int, height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    /// The most pixels macOS can drive (8K): a bigger screen is refused before macOS is asked for it.
    public static let maxPixelsWide = 7680, maxPixelsHigh = 4320
    public static let minWidth = 320, minHeight = 240
    public static let minRefresh = 24.0, maxRefresh = 240.0
    /// Each screen holds a framebuffer; a handful is plenty for sharing, recording or a headless setup.
    public static let maxScreens = 4
    public static let defaultSpec = Spec(width: 1920, height: 1080, refresh: 60, hiDPI: false)

    /// Why `s` cannot be made, in a sentence for the user, or nil.
    public static func problem(_ s: Spec) -> String? {
        guard s.refresh.isFinite, s.refresh >= minRefresh, s.refresh <= maxRefresh else {
            return "The refresh rate must be \(Int(minRefresh))–\(Int(maxRefresh)) Hz."
        }
        guard s.width >= minWidth, s.height >= minHeight else {
            return "The screen must be at least \(minWidth)x\(minHeight) points."
        }
        guard s.width <= maxPixelsWide, s.height <= maxPixelsHigh,
              s.pixelWidth <= maxPixelsWide, s.pixelHeight <= maxPixelsHigh else {
            let maxW = maxPixelsWide / s.scale, maxH = maxPixelsHigh / s.scale
            return "The screen can be at most \(maxW)x\(maxH) points\(s.hiDPI ? " with HiDPI (twice the pixels)" : "")."
        }
        return nil
    }

    /// "1920x1080" (also "1920X1080" or "1920×1080") as a size; nil for anything else.
    public struct ParseError: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    public static func parseSize(_ text: String) -> Size? {
        let parts = text.lowercased().replacingOccurrences(of: "×", with: "x").split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else { return nil }
        return Size(width: w, height: h)
    }

    /// The modes handed to macOS, in order. The first one decides whether macOS brings the screen online:
    /// measured on macOS 27, a list that starts with the full-size mode leaves the screen created but
    /// offline. So it starts with a smaller mode (two thirds), then the wanted one; the app switches to the
    /// wanted mode once the screen is up.
    public static func modeList(width: Int, height: Int) -> [Size] {
        [Size(width: width * 2 / 3, height: height * 2 / 3), Size(width: width, height: height)]
    }

    /// What macOS reports after the switch matches the spec. A rate of 0 means "not reported" (virtual
    /// screens often do that), so it is accepted; otherwise within 1 Hz.
    public static func modeIsRight(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refresh: Double, want: Spec) -> Bool {
        guard width == want.width, height == want.height,
              pixelWidth == want.pixelWidth, pixelHeight == want.pixelHeight else { return false }
        return refresh == 0 || abs(refresh - want.refresh) < 1
    }

    /// The physical size reported to macOS: about 110 pixels per inch at the point size, so text is a normal size.
    public static func millimeters(width: Int, height: Int) -> (width: Double, height: Double) {
        (Double(width) / 110 * 25.4, Double(height) / 110 * 25.4)
    }

    /// The name shown in System Settings and in screen-sharing pickers.
    public static func name(number: Int) -> String { "Daylit Screen \(number)" }

    /// The lowest number not in use, so a removed screen's name comes back.
    public static func nextNumber(used: [Int]) -> Int {
        var n = 1
        while used.contains(n) { n += 1 }
        return n
    }

    /// A different serial per screen, so macOS keeps each one's arrangement apart. TV mode uses 1.
    public static func serial(number: Int) -> UInt32 { UInt32(100 + max(0, min(number, 1000))) }

    /// The serial to use: `preferred`, or the next one that no online Daylit screen holds. macOS refuses a second
    /// display with the same vendor, model and serial, which is what a screen left over from an earlier Daylit
    /// (still online, and not ours to release) would cause.
    public static func freeSerial(preferred: UInt32, used: [UInt32]) -> UInt32 {
        var s = preferred
        while used.contains(s) && s < UInt32.max { s += 1 }
        return s
    }

    // MARK: a Mac with no monitor

    /// What the app reads about one online display, so "is it a real monitor?" can be decided (and tested) here.
    public struct DisplayInfo: Equatable, Sendable {
        public let isBuiltIn: Bool, vendor: UInt32, model: UInt32, isDaylitScreen: Bool
        public init(isBuiltIn: Bool, vendor: UInt32, model: UInt32, isDaylitScreen: Bool) {
            self.isBuiltIn = isBuiltIn; self.vendor = vendor; self.model = model; self.isDaylitScreen = isDaylitScreen
        }
    }

    /// macOS lists a stand-in display ("unkn" / "virt") when no real screen is left.
    public static func isPlaceholder(vendor: UInt32, model: UInt32) -> Bool {
        vendor == 0x756E_6B6E && model == 0x7669_7274
    }

    /// A real monitor or the built-in panel. An external monitor with no EDID vendor can also trigger the warning.
    public static func isPhysical(_ d: DisplayInfo) -> Bool {
        if d.isDaylitScreen || isPlaceholder(vendor: d.vendor, model: d.model) { return false }
        return d.isBuiltIn || (d.vendor != 0 && d.vendor != 0xFFFF_FFFF)
    }

    /// Is any online display physical? With none, macOS may keep a new virtual screen until the Mac restarts.
    public static func hasPhysicalDisplay(_ displays: [DisplayInfo]) -> Bool { displays.contains(where: isPhysical) }

    /// Said before a virtual screen is added when no monitor is plugged in (the window asks first; the command line refuses without `--force`).
    public static let noMonitorWarning = "No monitor is plugged in. macOS may keep this screen until you restart, even after you remove it or quit Daylit."

    /// Presets for the window's menu.
    public static let presets: [(label: String, size: Size)] = [
        ("1280x720", Size(width: 1280, height: 720)), ("1920x1080", Size(width: 1920, height: 1080)),
        ("2560x1440", Size(width: 2560, height: 1440)), ("3840x2160", Size(width: 3840, height: 2160)),
        ("1920x1200", Size(width: 1920, height: 1200)), ("1024x768", Size(width: 1024, height: 768)),
    ]

    // MARK: the picture-in-picture window

    /// What to ask ScreenCaptureKit for: the screen's own pixels, but no wider than `maxWidth` (the window is a
    /// preview, and a 6K stream into a small window wastes power), same aspect, even numbers.
    public static func captureSize(sourceWidth: Int, sourceHeight: Int, maxWidth: Int = 2560) -> Size {
        guard sourceWidth > 0, sourceHeight > 0 else { return Size(width: 2, height: 2) }
        let scale = min(1.0, Double(maxWidth) / Double(sourceWidth))
        func even(_ v: Double) -> Int { max(2, Int(v.rounded()) / 2 * 2) }
        return Size(width: even(Double(sourceWidth) * scale), height: even(Double(sourceHeight) * scale))
    }

    // MARK: command line: `Daylit --screen add 1920x1080 [--hidpi] [--refresh 60] | list | remove <number>`

    public static let usage = "usage: Daylit --screen add <width>x<height> [--hidpi] [--refresh <Hz>] [--force] | list | remove <number>"

    public enum Action: Equatable, Sendable {
        /// `force`: add even with no monitor plugged in (`--force`).
        case add(Spec, force: Bool = false), list, remove(Int)
        public var isAdd: Bool { if case .add = self { return true } else { return false } }
    }

    /// The words after `--screen`; the text names what is wrong.
    public static func parse(_ args: [String]) -> Result<Action, ParseError> {
        guard let first = args.first?.lowercased() else { return .failure(ParseError(usage)) }
        let rest = Array(args.dropFirst())
        switch first {
        case "list": return rest.isEmpty ? .success(.list) : .failure(ParseError(usage))
        case "remove":
            guard rest.count == 1, let n = Int(rest[0]), n > 0 else { return .failure(ParseError(usage)) }
            return .success(.remove(n))
        case "add":
            guard let sizeText = rest.first, let size = parseSize(sizeText) else { return .failure(ParseError("the size must look like 1920x1080\n" + usage)) }
            var hiDPI = false, force = false, refresh = defaultSpec.refresh
            var i = 1
            while i < rest.count {
                switch rest[i].lowercased() {
                case "--hidpi": hiDPI = true
                case "--force": force = true
                case "--refresh":
                    guard i + 1 < rest.count, let r = Double(rest[i + 1]) else { return .failure(ParseError("--refresh needs a number of Hz\n" + usage)) }
                    refresh = r; i += 1
                default: return .failure(ParseError(usage))
                }
                i += 1
            }
            let spec = Spec(width: size.width, height: size.height, refresh: refresh, hiDPI: hiDPI)
            if let p = problem(spec) { return .failure(ParseError(p)) }
            return .success(.add(spec, force: force))
        default: return .failure(ParseError(usage))
        }
    }

    // MARK: messages between the command line and the running app (distributed notifications)
    // The answer is a `TV.Answer` (id, ok, message): the same shape, so one type, delivered the same way (a file).

    public static let requestName = "app.daylit.mac.screen"
    /// How long the command line waits for the answer once the app is running: creating a screen takes a few
    /// seconds at most. Starting the app has its own wait, so a slow launch does not eat into this.
    public static let answerWait: TimeInterval = 15

    /// While TV mode is on (or starting) the screen arrangement is TV mode's: adding or removing a screen then would fight it.
    public static let refusedDuringTV = "TV mode is on. Turn it off before adding or removing virtual screens."

    public struct Request: Equatable, Sendable {
        public let id: String, action: Action
        public init(id: String, action: Action) { self.id = id; self.action = action }

        /// Notification user info carries strings only, so nothing here depends on how numbers travel.
        public var userInfo: [String: String] {
            var d = ["id": id]
            switch action {
            case .list: d["action"] = "list"
            case .remove(let n): d["action"] = "remove"; d["number"] = String(n)
            case .add(let s, let force):
                d["action"] = "add"; d["width"] = String(s.width); d["height"] = String(s.height)
                d["refresh"] = String(s.refresh); d["hidpi"] = s.hiDPI ? "1" : "0"; d["force"] = force ? "1" : "0"
            }
            return d
        }

        /// Anyone on this Mac can post the notification, so everything in it is checked (the app also checks `problem`).
        public init?(_ info: [AnyHashable: Any]) {
            guard let id = info["id"] as? String, TV.isSafeRequestID(id), let a = info["action"] as? String else { return nil }
            self.id = id
            switch a {
            case "list": action = .list
            case "remove":
                guard let n = (info["number"] as? String).flatMap(Int.init), n > 0 else { return nil }
                action = .remove(n)
            case "add":
                guard let w = (info["width"] as? String).flatMap(Int.init), let h = (info["height"] as? String).flatMap(Int.init),
                      let r = (info["refresh"] as? String).flatMap(Double.init), let hi = info["hidpi"] as? String else { return nil }
                action = .add(Spec(width: w, height: h, refresh: r, hiDPI: hi == "1"), force: info["force"] as? String == "1")
            default: return nil
            }
        }
    }
}
