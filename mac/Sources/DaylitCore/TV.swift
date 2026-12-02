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
    public struct Mode: Equatable, Sendable {
        public let width: Int, height: Int, refresh: Double, hiDPI: Bool
        public static let tv = Mode(width: 1920, height: 1080, refresh: 60, hiDPI: true)
    }

    /// The name shown in System Settings and in the streaming host's log.
    public static let screenName = "Daylit TV"
    /// `--tv on` must answer within this: a prep command that hangs delays the stream.
    public static let deadline: TimeInterval = 10

    /// What macOS reports after the change matches what was asked for. A rate of 0 means "not
    /// reported" (virtual screens often do that), so it is accepted; otherwise within 1 Hz.
    public static func modeIsRight(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refresh: Double, want: Mode) -> Bool {
        let scale = want.hiDPI ? 2 : 1
        guard width == want.width, height == want.height,
              pixelWidth == want.width * scale, pixelHeight == want.height * scale else { return false }
        return refresh == 0 || abs(refresh - want.refresh) < 1
    }

    /// Every active screen except the virtual one gets mirrored, so every window shows on the TV.
    public static func mirrorTargets(active: [UInt32], virtual: UInt32) -> [UInt32] {
        active.filter { $0 != virtual }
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

    // MARK: messages between the command line and the running app (distributed notifications)

    public static let requestName = "app.daylit.mac.tv"
    public static let answerName = "app.daylit.mac.tv.answer"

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
            guard let id = info["id"] as? String, !id.isEmpty, id.count <= 64,
                  let c = (info["command"] as? String).flatMap(Command.init(rawValue:)) else { return nil }
            self.id = id; command = c
            watch = (info["watch"] as? String).flatMap(Int32.init).flatMap { $0 > 1 ? $0 : nil }
        }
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
