// Microphone priority (macOS only; windows/ ignores the `micPriority` key for now): an ordered list in config.json that Daylit
// picks the default input from whenever something relevant changed (an input or a USB device came or went, the lid moved, the
// Mac woke). The first entry that has an available input wins, so a good wired mic beats headphones whose mic would force the
// headphones into the low-quality call codec, and the built-in mic is never chosen while the lid is closed (it is cut in hardware).
//
// This file holds the decisions, with no CoreAudio, IOKit or AppKit: the config entries and their checks, which inputs an entry
// matches (the same rule as monitor names, MonitorMatch), whether each is available and why not, and the pick. Reading the
// inputs, listening for changes and setting the default are in Daylit/MicPriority.swift.
import Foundation

/// One line of `micPriority`: `match` as for a monitor (substring, case-insensitive; `=Name` for the whole name) and an optional
/// `whenUsb`, the vendor:product IDs of which at least one must be attached for the entry to count.
public struct MicPriorityEntry: Decodable, Equatable, Sendable {
    public var match: String
    public var whenUsb: [String]?
    public init(match: String, whenUsb: [String]? = nil) { self.match = match; self.whenUsb = whenUsb }
}

public enum MicTransport: String, Equatable, Sendable { case builtIn, usb, bluetooth, virtual, other }

/// An audio input as CoreAudio lists it.
public struct MicInput: Equatable, Sendable {
    public var name: String
    public var uid: String
    public var transport: MicTransport
    public init(name: String, uid: String, transport: MicTransport) { self.name = name; self.uid = uid; self.transport = transport }
}

/// One input that an entry matches, and whether it can be used now (`unavailable` says why not).
public struct MicCandidate: Equatable, Sendable {
    public var input: MicInput
    public var entry: Int
    public var unavailable: String?
    public var available: Bool { unavailable == nil }
}

public enum MicDecision: Equatable, Sendable {
    /// Make this input the default: `entry` is the index in the list, `reason` is for the log.
    case use(MicInput, entry: Int, reason: String)
    /// Leave the default alone.
    case noChange(reason: String)
}

public enum MicPriority {
    /// First problem in the list, or nil. Each entry needs a non-empty match and, when given, a non-empty `whenUsb` of IDs like 0fd9:0070.
    public static func validate(_ list: [MicPriorityEntry]) -> String? {
        let at = "config.json: micPriority "
        for (i, e) in list.enumerated() {
            let n = "entry \(i + 1) "
            let t = e.match.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || (MonitorMatch.exactText(t)?.isEmpty == true) { return at + n + "needs a match (part of the input's name, or =Name for the whole name)" }
            if let u = e.whenUsb {
                if u.isEmpty { return at + n + "has an empty whenUsb: leave it out, or list vendor:product IDs like 0fd9:0070" }
                if let bad = u.first(where: { !UsbSwitch.isDeviceID($0.trimmingCharacters(in: .whitespaces)) }) {
                    return at + n + "whenUsb \"\(bad)\" is not a vendor:product ID like 0fd9:0070"
                }
            }
        }
        return nil
    }

    /// Every (input, entry) pair where the entry's match fits the input, in list order, then input order, each with the reason it
    /// cannot be used now, if so. `usb` is the attached vendor:product IDs (any case). The built-in input is unavailable with the lid closed.
    public static func candidates(inputs: [MicInput], usb: Set<String>, lidClosed: Bool, list: [MicPriorityEntry]) -> [MicCandidate] {
        let attached = Set(usb.map { $0.lowercased() })
        var out: [MicCandidate] = []
        for (i, e) in list.enumerated() {
            for input in inputs where MonitorMatch.best(name: input.name, matches: [e.match]) != nil {
                var why: String?
                if input.transport == .builtIn && lidClosed {
                    why = "built-in microphone is off while the lid is closed"
                } else if let u = e.whenUsb, !u.contains(where: { attached.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }) {
                    why = "none of \(u.joined(separator: ", ")) is attached"
                }
                out.append(MicCandidate(input: input, entry: i, unavailable: why))
            }
        }
        return out
    }

    /// The pick: the first entry with an available input (the current default wins among that entry's inputs, so two inputs of
    /// one entry never swap back and forth). The default being that input already, or no entry having one, changes nothing.
    public static func decide(inputs: [MicInput], usb: Set<String>, lidClosed: Bool, list: [MicPriorityEntry], currentUID: String?) -> MicDecision {
        let all = candidates(inputs: inputs, usb: usb, lidClosed: lidClosed, list: list)
        guard let first = all.first(where: \.available) else { return .noChange(reason: "no entry matches an available input") }
        let sameEntry = all.filter { $0.entry == first.entry && $0.available }
        let pick = sameEntry.first { $0.input.uid == currentUID } ?? first
        if pick.input.uid == currentUID { return .noChange(reason: "\(pick.input.name) is already the default") }
        return .use(pick.input, entry: pick.entry, reason: "entry \(pick.entry + 1) \"\(list[pick.entry].match)\"")
    }

    /// The one log line for a change: `mic: A → B (why)`; `from` is nil when no input was the default.
    public static func logLine(from: String?, to: MicInput, reason: String) -> String {
        "mic: \(from ?? "none") → \(to.name) (\(reason))"
    }
}
