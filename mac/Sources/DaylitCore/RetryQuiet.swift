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

/// While uhubctl finds no hub, the 30 s timer must not spawn it each time. It looks at a cheap fingerprint of the USB devices
/// instead and runs uhubctl only when that changes, when the fingerprint cannot be read, when something invalidates the
/// cache (menu opened, wake, power back, a switch), or as a bounded fallback every `fallbackEvery` seconds.
/// The fingerprint is read BEFORE uhubctl runs: a device that appears during the run then always differs from the cached one.
public final class MissingHubProbe: @unchecked Sendable {
    public static let fallbackEvery: Double = 300
    private let lock = NSLock()
    private var cached: String?
    private var lastRun: Double = -.infinity
    private var generation = 0
    public init() {}

    /// Forget "the hub is missing": the next refresh runs uhubctl.
    public func invalidate() { lock.lock(); cached = nil; generation += 1; lock.unlock() }

    /// One refresh, off the main thread. `readFingerprint` is ioreg's summary (nil: unreadable), `runStatus` runs uhubctl and
    /// returns true when it found no hub. Returns whether uhubctl ran.
    @discardableResult
    public func refresh(now: Double, readFingerprint: () -> String?, runStatus: () -> Bool) -> Bool {
        let fp = readFingerprint()
        lock.lock()
        let gen = generation
        let skip = cached != nil && fp == cached && now - lastRun < Self.fallbackEvery
        lock.unlock()
        if skip { return false }
        let missing = runStatus()
        lock.lock()
        lastRun = now
        if gen == generation { cached = missing ? fp : nil }
        lock.unlock()
        return true
    }
}

/// The display-off restore that runs when no other screen is left. It is tried from a 1 s timer and from real triggers (a screen
/// change, a wake). A failed attempt backs the timer off (4 s, 15 s, 60 s, then every 5 min); a trigger that arrives at any time,
/// also while an attempt is running, clears the back-off. One failed attempt is one log line, and the same line is not repeated.
public final class NoScreenRestore {
    public static let delays: [Double] = [4, 15, 60, 300]
    public static let burst: Double = 3   // triggers that arrive together are one attempt
    private var failures = 0
    private var nextAt: Double = -.infinity
    private var lastTry: Double = -.infinity
    private var pending = false
    private var gate = FailureGate()
    public init() {}

    /// A screen change or a wake: the restore may work now. Safe to call from inside an attempt (it re-arms after it).
    public func trigger() { pending = true; failures = 0; nextAt = -.infinity }

    /// Runs `attempt` unless the burst limit or (for the timer) the back-off says wait. `attempt` returns nil when every screen
    /// is back, or one line saying why not. `write` gets the line to log, once per distinct failure. Returns whether it ran.
    @discardableResult
    public func run(fromTimer: Bool, now: Double, attempt: () -> String?, write: (String) -> Void) -> Bool {
        guard now - lastTry >= Self.burst else { return false }
        if fromTimer, now < nextAt { return false }
        lastTry = now
        pending = false
        if let why = attempt() {
            if gate.failed(why) { write(why) }
            if pending { pending = false; failures = 0; nextAt = -.infinity }   // a trigger came during the attempt
            else { nextAt = now + Self.delays[min(failures, Self.delays.count - 1)]; failures += 1 }
        } else {
            _ = gate.recovered(); failures = 0; nextAt = -.infinity; pending = false
        }
        return true
    }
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
