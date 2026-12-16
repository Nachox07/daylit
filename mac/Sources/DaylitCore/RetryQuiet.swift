// Failures that repeat on a timer must not fill the log. These are the pure rules the Mac app uses for that: a failure is
// logged once and then stays quiet until the situation changes. The I/O (uhubctl, ioreg, SkyLight, the log) is in Daylit/.
import Foundation

/// Logs a failure once. The same text on the next tick is a repeat; a different text is news; a success after a failure
/// is worth one line ("back"), then the next failure is news again.
public struct FailureGate: Equatable, Sendable {
    private var last: String?
    public init() {}

    /// True when this failure should be written to the log: the first one, or one that differs from the last written.
    public mutating func failed(_ text: String) -> Bool {
        if last == text { return false }
        last = text
        return true
    }

    /// True when a failure had been logged and this success ends it (write one recovery line).
    public mutating func recovered() -> Bool {
        defer { last = nil }
        return last != nil
    }
}

/// The restore of screens held off, when no other screen is left, runs from a once-a-second timer. After a failed attempt the
/// timer stops trying; only a real trigger (a screen change, a wake, a new launch) opens it again.
public struct RestoreRetry: Equatable, Sendable {
    public private(set) var failed = false
    public init() {}
    /// The timer may try only while the last attempt did not fail.
    public var timerMayTry: Bool { !failed }
    public mutating func attemptFailed() { failed = true }
    /// A screen reconfiguration, a wake, or nothing left to restore.
    public mutating func trigger() { failed = false }
}

extension UsbSwitch {
    /// What a failed `uhubctl` run means. "No compatible devices detected" is the hub not being connected (the Mac is undocked), not
    /// a failure of uhubctl. uhubctl's second line ("Run with -h to get usage info.") is dropped: it is not part of the reason.
    public static func listFailure(status: Int32, stderr: String) -> UsbProblem {
        let lines = stderr.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Run with -h") }
        if lines.contains(where: { $0.contains("No compatible devices detected") }) { return UsbProblem("hub not connected", noHub: true) }
        return UsbProblem("uhubctl failed (exit \(status))" + (lines.isEmpty ? "" : ": " + lines.joined(separator: " ")))
    }

    /// A cheap summary of the USB devices ioreg shows. While a hub is missing, uhubctl is asked again only when this changes.
    public static func fingerprint(_ seen: [UsbSeen]) -> String {
        seen.map { "\($0.location)|\($0.id)" }.sorted().joined(separator: ",")
    }
}
