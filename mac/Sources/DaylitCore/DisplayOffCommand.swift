// `Daylit --display list | off <screen> | on <screen> | sleep` (macOS only): the words after the flag and the message the command
// line posts to the running app. The app has to do the work, never the command line process: a screen turned off
// needs a Daylit that stays alive to turn it back on when it quits.
// The answer is a `TV.Answer`, the same shape and delivery (a file) as `--tv` and `--screen`.
import Foundation

public enum DisplayOffCommand {
    public static let usage = "usage: Daylit --display list | off <screen name> | on <screen name> | sleep   (changes the real screens: run it only when the user asks)"
    public static let requestName = "app.daylit.mac.display"
    /// How long the command line waits for the answer once the app is running.
    public static let answerWait: TimeInterval = 15

    public enum Action: Equatable, Sendable {
        case list, off(String), on(String), sleep
    }

    public struct ParseError: Error, Equatable, Sendable {
        public let message: String
        init(_ m: String) { message = m }
    }

    /// The words after `--display`; the text names what is wrong. A screen name may be several words.
    public static func parse(_ args: [String]) -> Result<Action, ParseError> {
        guard let first = args.first?.lowercased() else { return .failure(ParseError(usage)) }
        let rest = args.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        switch first {
        case "list": return args.count == 1 ? .success(.list) : .failure(ParseError(usage))
        case "off": return rest.isEmpty ? .failure(ParseError("off needs a screen name\n" + usage)) : .success(.off(rest))
        case "on": return rest.isEmpty ? .failure(ParseError("on needs a screen name\n" + usage)) : .success(.on(rest))
        case "sleep": return args.count == 1 ? .success(.sleep) : .failure(ParseError(usage))
        default: return .failure(ParseError(usage))
        }
    }

    public struct Request: Equatable, Sendable {
        public let id: String, action: Action
        public init(id: String, action: Action) { self.id = id; self.action = action }

        /// Notification user info carries strings only.
        public var userInfo: [String: String] {
            switch action {
            case .list: return ["id": id, "action": "list"]
            case .off(let m): return ["id": id, "action": "off", "match": m]
            case .on(let m): return ["id": id, "action": "on", "match": m]
            case .sleep: return ["id": id, "action": "sleep"]
            }
        }

        /// Anyone on this Mac can post the notification, so everything in it is checked.
        public init?(_ info: [AnyHashable: Any]) {
            guard let id = info["id"] as? String, TV.isSafeRequestID(id), let a = info["action"] as? String else { return nil }
            self.id = id
            let match = (info["match"] as? String).map { String($0.prefix(200)) }
            switch a {
            case "list": action = .list
            case "off": guard let m = match, !m.isEmpty else { return nil }; action = .off(m)
            case "on": guard let m = match, !m.isEmpty else { return nil }; action = .on(m)
            case "sleep": action = .sleep
            default: return nil
            }
        }
    }
}
