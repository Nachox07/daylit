// TV mode (macOS only): the decisions behind `Daylit --tv on|off|status`, with no AppKit or
// CoreGraphics so they can be tested. The app makes a 16:9 virtual screen, makes it main, mirrors the
// physical monitors onto it and stops automatic brightness until `off` or until the program that
// asked (a streaming host's prep command) exits. Windows has no twin: streaming hosts there bring
// their own virtual display.
import Foundation

public enum TV {
    public enum Command: String, Equatable, Sendable {
        case on, off, status

        /// The words after `--tv`: exactly one of on, off, status (any case).
        public init?(_ args: [String]) {
            guard args.count == 1, let c = Command(rawValue: args[0].lowercased()) else { return nil }
            self = c
        }
    }

    /// The screen TV mode makes: points, refresh rate, and whether pixels are doubled.
    /// The same description the extra virtual screens use (VirtualScreen.swift).
    public typealias Mode = VirtualScreen.Spec

    /// What the user can change, from config.json's optional "tv" block (macOS only). Every key is optional;
    /// a missing one keeps the value TV mode has always used. Numbers are read as Doubles so that a
    /// fractional width is reported as a problem instead of failing the whole file.
    public struct Config: Equatable, Decodable, Sendable {
        public var width: Double?       // points, whole, 640–3840 (default 1920)
        public var height: Double?      // points, whole, 480–2160 (default 1080)
        public var refresh: Double?     // Hz, 24–240 (default 60)
        public var hiDPI: Bool?         // twice the pixels (default true)
        public var dim: Double?         // level the monitors get while TV mode is on, 0–100 (default 0)
        public var grace: Double?       // seconds with no streaming client before TV mode ends, 10–3600 (default 90)
        public init(width: Double? = nil, height: Double? = nil, refresh: Double? = nil, hiDPI: Bool? = nil, dim: Double? = nil, grace: Double? = nil) {
            self.width = width; self.height = height; self.refresh = refresh; self.hiDPI = hiDPI; self.dim = dim; self.grace = grace
        }
    }

    /// The values in use for one run of TV mode: the config's, with a default for every key that is missing or out of range.
    public struct Settings: Equatable, Sendable {
        public var mode: Mode
        public var dim: Int
        public var grace: TimeInterval
        public static let standard = Settings(mode: .tv, dim: 0, grace: 90)
    }

    /// The largest screen in pixels (8K): a bigger one is refused before macOS is asked for it.
    public static let maxPixelsWide = VirtualScreen.maxPixelsWide, maxPixelsHigh = VirtualScreen.maxPixelsHigh

    /// Why `value` is not allowed for `key` ("width", "height", "refresh", "dim", "grace"), or nil. The text names the key
    /// like the rest of the config checks do.
    public static func problem(_ key: String, _ value: Double) -> String? {
        func whole(_ lo: Int, _ hi: Int, _ unit: String) -> String? {
            value.isFinite && value == value.rounded() && value >= Double(lo) && value <= Double(hi) ? nil
                : "config.json: tv.\(key) must be a whole number \(lo)–\(hi)\(unit)"
        }
        func range(_ lo: Double, _ hi: Double, _ unit: String) -> String? {
            value.isFinite && value >= lo && value <= hi ? nil : "config.json: tv.\(key) must be \(Int(lo))–\(Int(hi))\(unit)"
        }
        switch key {
        case "width": return whole(640, 3840, " points")
        case "height": return whole(480, 2160, " points")
        case "refresh": return range(24, 240, " Hz")
        case "dim": return range(0, 100, " (a brightness level)")
        case "grace": return range(10, 3600, " seconds")
        default: return nil
        }
    }

    /// The settings to use and every problem found. A key with a problem falls back to its own default; the others stay.
    public static func settings(_ c: Config?) -> (settings: Settings, problems: [String]) {
        var s = Settings.standard
        var problems: [String] = []
        func pick(_ key: String, _ v: Double?) -> Double? {
            guard let v else { return nil }
            if let p = problem(key, v) { problems.append(p); return nil }
            return v
        }
        let w = pick("width", c?.width), h = pick("height", c?.height)
        let refresh = pick("refresh", c?.refresh), dim = pick("dim", c?.dim), grace = pick("grace", c?.grace)
        s.mode = Mode(width: w.map { Int($0) } ?? s.mode.width, height: h.map { Int($0) } ?? s.mode.height,
                      refresh: refresh ?? s.mode.refresh, hiDPI: c?.hiDPI ?? s.mode.hiDPI)
        // The pixels must fit what macOS can drive: the width and height bounds already stay within it with
        // doubled pixels, so this only guards a later change of those bounds.
        let scale = s.mode.hiDPI ? 2 : 1
        if s.mode.width * scale > maxPixelsWide || s.mode.height * scale > maxPixelsHigh {
            problems.append("config.json: tv.width and tv.height give more than \(maxPixelsWide)x\(maxPixelsHigh) pixels")
            s.mode = Mode(width: Mode.tv.width, height: Mode.tv.height, refresh: s.mode.refresh, hiDPI: s.mode.hiDPI)
        }
        if let dim { s.dim = Int(dim.rounded()) }
        if let grace { s.grace = grace }
        return (s, problems)
    }

    /// One key's change from the settings window: keep the file's value, remove the key (the default), or write a value.
    public enum Change<T: Equatable & Sendable>: Equatable, Sendable { case keep, remove, set(T) }

    /// What the settings window changes in the "tv" block. Keys it leaves at `keep`, and keys it does not know, stay as they are.
    public struct Edit: Equatable, Sendable {
        public var width: Change<Double> = .keep, height: Change<Double> = .keep, refresh: Change<Double> = .keep
        public var dim: Change<Double> = .keep, grace: Change<Double> = .keep
        public var hiDPI: Change<Bool> = .keep
        public init() {}
        var numbers: [(String, Change<Double>)] { [("width", width), ("height", height), ("refresh", refresh), ("dim", dim), ("grace", grace)] }
        public var changesAnything: Bool { numbers.contains { $0.1 != .keep } || hiDPI != .keep }
    }

    /// The name shown in System Settings and in the streaming host's log.
    public static let screenName = "Daylit TV"
    /// `--tv on` must answer within this: a prep command that hangs delays the stream.
    public static let deadline: TimeInterval = 10

    public struct BrightnessRecovery: Codable, Equatable, Sendable {
        public enum Hardware: String, Codable, Sendable { case native, ddc }

        public struct Level: Codable, Equatable, Sendable {
            /// A hardware percentage, or a slider level in records from older versions.
            public let value: Int
            public let hardware: Hardware?
            public let picture: Double?
            public init(value: Int, hardware: Hardware? = nil, picture: Double? = nil) {
                self.value = value; self.hardware = hardware; self.picture = picture
            }

            /// A newer record keeps its hardware path even if the monitor now uses software dimming.
            public func restoreTarget(legacyHardware: Hardware?, dimBelow: Double) -> (via: Hardware, value: Int, picture: Double)? {
                if let hardware { return (hardware, value, picture ?? 1) }
                guard let legacyHardware else { return nil }
                let (level, picture) = DimBelow.split(scale: Double(value), dimBelow: dimBelow)
                return (legacyHardware, level, picture)
            }
        }

        public private(set) var levels: [String: Level]
        public init(levels: [String: Int] = [:]) { self.levels = levels.mapValues { Level(value: $0) } }

        /// A new session may find a monitor that still needs its level from the last one.
        public mutating func save(_ monitor: String, level: Level) {
            if levels[monitor] == nil { levels[monitor] = level }
        }

        public mutating func didRestore(_ monitor: String, succeeded: Bool) {
            if succeeded { levels[monitor] = nil }
        }
    }

    public static func brightnessBeforeDimming(reading: Int?, state: ReadState, applied: Int?) -> Int? {
        reading ?? (state == .writeOnly ? applied : nil)
    }

    public static func displayChangeProblem(resolutionBusy: Bool, layoutHoldsScreens: Bool) -> String? {
        if resolutionBusy { return "a resolution change is waiting to be kept or undone (Settings → Resolution)" }
        if layoutHoldsScreens { return "a display layout is waiting for Keep, or a screen is turned off (Settings → Screens)" }
        return nil
    }

    public enum LayoutRecovery: Equatable, Sendable {
        case restored
        case pending([LayoutStep])
    }

    public static func restoreLayout(_ back: DisplayLayout, present: [LiveDisplay], current: DisplayLayout) -> LayoutRecovery {
        if DisplayLayouts.isSame(back, as: current) { return .restored }
        if case .success(let steps) = DisplayLayouts.plan(back, present: present, current: current) { return .pending(steps) }
        return .pending(DisplayLayouts.partialRollback(back, present: present, current: current).steps)
    }

    /// What macOS reports after the change matches what was asked for. A rate of 0 means "not
    /// reported" (virtual screens often do that), so it is accepted; otherwise within 1 Hz.
    public static func modeIsRight(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refresh: Double, want: Mode) -> Bool {
        VirtualScreen.modeIsRight(width: width, height: height, pixelWidth: pixelWidth, pixelHeight: pixelHeight, refresh: refresh, want: want)
    }

    /// Every active screen except the TV's own gets mirrored, so every window shows on the TV. Daylit's extra
    /// virtual screens (`excluding`) are left alone: mirroring one would make it a copy of the TV and break
    /// the screen sharing or recording it was made for.
    public static func mirrorTargets(active: [UInt32], virtual: UInt32, excluding extra: [UInt32] = []) -> [UInt32] {
        active.filter { $0 != virtual && !extra.contains($0) }
    }

    public struct Process: Equatable, Sendable {
        public let pid: Int32, name: String
        public init(pid: Int32, name: String) { self.pid = pid; self.name = name }
    }

    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "login"]

    /// The program to watch: the nearest ancestor (parent first) that is not a shell. A prep command
    /// runs under `sh -c`, so this is the streaming host; when it exits, TV mode turns itself off.
    /// launchd (pid 1) is never watched: it would mean nobody to watch.
    public static func watched(_ chain: [Process]) -> Int32? {
        for p in chain where p.pid > 1 {
            var n = p.name.lowercased()
            if n.hasPrefix("-") { n.removeFirst() }   // a login shell
            if !shells.contains(n) { return p.pid }
        }
        return nil
    }

    // MARK: the streaming host's log (Sunshine)

    /// A client that leaves without quitting the app keeps the host's session, and the host runs no "undo"
    /// command, so the TV screen would stay up all night. While TV mode is on, the host's log is read for
    /// connects and disconnects; with no client for this long, TV mode ends. Long enough for a reconnect.
    public static let grace: TimeInterval = 90   // the default; the config's tv.grace replaces it

    public enum Client: Equatable, Sendable {
        case connected, disconnected
        /// The host starts setting up a session (launch or resume), before the client connects and before
        /// it picks the screen to capture.
        case preparing
        /// The host ran the app's "undo" command: the app was quit, so there is nothing to resume.
        case appQuit
    }

    /// What one log line says about clients, if anything. Sunshine writes `CLIENT CONNECTED`,
    /// `CLIENT DISCONNECTED`, `New streaming session started [active sessions: N]`, `Executing Undo Cmd`, and
    /// at the start of each launch or resume it tests its encoders (`Testing for available encoders`).
    public static func client(_ line: Substring) -> Client? {
        if line.contains("Executing Undo Cmd") { return .appQuit }
        if line.contains("Testing for available encoders") || line.contains("Display device configuration is disabled") { return .preparing }
        if line.contains("CLIENT DISCONNECTED") { return .disconnected }
        if line.contains("CLIENT CONNECTED") { return .connected }
        if let r = line.range(of: "[active sessions: ") {
            let n = Int(line[r.upperBound...].prefix { $0.isNumber }) ?? 0
            return n > 0 ? .connected : .disconnected
        }
        return nil
    }

    /// Splits newly read bytes into complete lines; the unfinished end stays in `rest` for the next read.
    /// A line longer than `maxLine` is dropped, so a log without newlines cannot grow memory.
    public static func lines(_ rest: inout [UInt8], adding new: [UInt8], maxLine: Int = 65_536) -> [Substring] {
        rest += new
        guard let last = rest.lastIndex(of: 10) else {
            if rest.count > maxLine { rest.removeAll() }
            return []
        }
        let done = String(decoding: rest[..<last], as: UTF8.self)
        rest.removeSubrange(...last)
        if rest.count > maxLine { rest.removeAll() }
        return done.split(separator: "\n", omittingEmptySubsequences: true)
    }

    /// The log the host has open for writing, picked from its open files.
    public static func hostLog(_ openFiles: [String]) -> String? {
        openFiles.first { ($0 as NSString).lastPathComponent.lowercased() == "sunshine.log" }
    }

    // MARK: messages between the command line and the running app (distributed notifications)

    // The answer does not travel in a notification (anyone could post one): the app writes it to a file in
    // Daylit's own folder and the command line reads it there (AnswerFiles in TVMode.swift).

    public static let requestName = "app.daylit.mac.tv"

    /// A request id becomes a file name, and anyone on this Mac can post the notification: only letters,
    /// digits and dashes (a UUID), at most 64.
    public static func isSafeRequestID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    public struct Request: Equatable, Sendable {
        public let id: String, command: Command, watch: Int32?
        public init(id: String, command: Command, watch: Int32?) { self.id = id; self.command = command; self.watch = watch }

        /// Notification user info carries strings only, so nothing here depends on how numbers travel.
        public var userInfo: [String: String] {
            var d = ["id": id, "command": command.rawValue]
            if let watch { d["watch"] = String(watch) }
            return d
        }

        /// Anyone on this Mac can post the notification, so everything in it is checked.
        public init?(_ info: [AnyHashable: Any]) {
            guard let id = info["id"] as? String, TV.isSafeRequestID(id),
                  let c = (info["command"] as? String).flatMap(Command.init(rawValue:)) else { return nil }
            self.id = id; command = c
            watch = (info["watch"] as? String).flatMap(Int32.init).flatMap { $0 > 1 ? $0 : nil }
        }
    }

    /// Cleanup for a timed-out start. An ordinary off has no request to match.
    public struct Cancellation: Equatable, Sendable {
        public let id: String, startID: String
        public init(id: String, startID: String) { self.id = id; self.startID = startID }
        public var userInfo: [String: String] { ["id": id, "command": "cancel", "start": startID] }

        public init?(_ info: [AnyHashable: Any]) {
            guard info["command"] as? String == "cancel",
                  let id = info["id"] as? String, TV.isSafeRequestID(id),
                  let startID = info["start"] as? String, TV.isSafeRequestID(startID), id != startID else { return nil }
            self.init(id: id, startID: startID)
        }

        public func matches(startedBy: String?) -> Bool { startID == startedBy }
    }

    public struct Answer: Equatable, Sendable {
        public let id: String, ok: Bool, message: String
        public init(id: String, ok: Bool, message: String) { self.id = id; self.ok = ok; self.message = message }
        public var userInfo: [String: String] { ["id": id, "ok": ok ? "1" : "0", "message": message] }
        public init?(_ info: [AnyHashable: Any]) {
            guard let id = info["id"] as? String, let ok = info["ok"] as? String, let message = info["message"] as? String else { return nil }
            self.id = id; self.ok = ok == "1"; self.message = message
        }
    }
}

extension VirtualScreen.Spec {
    /// The screen TV mode makes.
    public static let tv = VirtualScreen.Spec(width: 1920, height: 1080, refresh: 60, hiDPI: true)
}
