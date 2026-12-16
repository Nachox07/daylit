import XCTest
@testable import DaylitCore

/// The retry decisions run through the same classes the app uses, with a fake clock, fake hardware and a list for the log.
final class RetryQuietTests: XCTestCase {
    private let uhubctlNoHub = "No compatible devices detected!\nRun with -h to get usage info."

    func testMissingHubIsReportedAsNotConnectedWithoutUhubctlsUsageLine() {
        let p = UsbSwitch.listFailure(status: 1, stderr: uhubctlNoHub)
        XCTAssertEqual(p.text, "hub not connected")
        XCTAssertTrue(p.noHub)
    }

    func testOtherUhubctlFailureKeepsItsReasonOnOneLine() {
        let p = UsbSwitch.listFailure(status: 2, stderr: "Permission denied\nRun with -h to get usage info.")
        XCTAssertEqual(p.text, "uhubctl failed (exit 2): Permission denied")
        XCTAssertFalse(p.noHub)
        XCTAssertEqual(UsbSwitch.listFailure(status: 3, stderr: "").text, "uhubctl failed (exit 3)")
    }

    func testFingerprintIgnoresOrderAndChangesWhenADeviceAppears() {
        let a = UsbSeen(id: "05e3:0610", location: "1-1", isHub: true)
        let b = UsbSeen(id: "0fd9:0070", location: "1-1.3", isHub: false)
        XCTAssertEqual(UsbSwitch.fingerprint([a, b]), UsbSwitch.fingerprint([b, a]))
        XCTAssertNotEqual(UsbSwitch.fingerprint([a]), UsbSwitch.fingerprint([a, b]))
    }

    // MARK: USB refresh

    /// A fake Mac: the USB devices ioreg shows (nil: unreadable) and whether the hub is there. Counts the uhubctl runs and logs
    /// the way UsbSwitchRun.status does (one gate over the failure text).
    private final class FakeUsb {
        var fingerprint: String? = "undocked"
        var hubThere = false
        var runs = 0
        var log: [String] = []
        var gate = FailureGate()
        var duringRun: (() -> Void)?
        let probe = MissingHubProbe()
        func tick(at now: Double) {
            probe.refresh(now: now, readFingerprint: { self.fingerprint }, runStatus: {
                runs += 1
                defer { duringRun?() }   // the change happens after uhubctl has answered
                if hubThere { if gate.recovered() { log.append("reachable again") }; return false }
                let p = UsbSwitch.listFailure(status: 1, stderr: uhubctlNoHubText)
                if gate.failed(p.text) { log.append(p.text) }
                return p.noHub
            })
        }
    }
    private static let sample = "No compatible devices detected!\nRun with -h to get usage info."
    private static var uhubctlNoHubText: String { sample }

    func testMissingHubRunsUhubctlOnceAndLogsOneLineAcrossManyTicks() {
        let m = FakeUsb()
        for i in 0..<9 { m.tick(at: Double(i) * 30) }   // 4 minutes of 30 s ticks
        XCTAssertEqual(m.runs, 1)
        XCTAssertEqual(m.log, ["hub not connected"])
    }

    func testHubConnectedAfterTheFailedRunIsFoundOnTheNextTick() {
        let m = FakeUsb()
        m.tick(at: 0)
        m.fingerprint = "docked"; m.hubThere = true
        m.tick(at: 30)
        XCTAssertEqual(m.runs, 2)
        XCTAssertEqual(m.log, ["hub not connected", "reachable again"])
    }

    func testHubConnectingWhileUhubctlRunsIsNotCachedAsMissing() {
        let m = FakeUsb()
        m.duringRun = { m.fingerprint = "docked"; m.hubThere = true }   // the dock appears after the fingerprint was read
        m.tick(at: 0)
        m.duringRun = nil
        m.tick(at: 30)
        XCTAssertEqual(m.runs, 2, "the fingerprint was read before uhubctl, so the connected one differs from the cached one")
        XCTAssertEqual(m.log, ["hub not connected", "reachable again"])
    }

    func testUnreadableFingerprintRunsUhubctlEveryTickWithoutRepeatingTheLine() {
        let m = FakeUsb()
        m.fingerprint = nil
        for i in 0..<4 { m.tick(at: Double(i) * 30) }
        XCTAssertEqual(m.runs, 4)
        XCTAssertEqual(m.log, ["hub not connected"])
    }

    func testFallbackProbeRunsUhubctlEvenWhenNothingChangedAndStaysQuiet() {
        let m = FakeUsb()
        m.tick(at: 0); m.tick(at: 299)
        XCTAssertEqual(m.runs, 1)
        m.tick(at: 300)
        XCTAssertEqual(m.runs, 2)
        XCTAssertEqual(m.log, ["hub not connected"])
    }

    func testInvalidatingTheProbeRunsUhubctlAgain() {
        let m = FakeUsb()
        m.tick(at: 0); m.probe.invalidate(); m.tick(at: 30)   // menu opened, wake, power back or a switch finished
        XCTAssertEqual(m.runs, 2)
    }

    func testInvalidationDuringARunIsNotOverwrittenByItsResult() {
        let m = FakeUsb()
        m.duringRun = { m.probe.invalidate() }
        m.tick(at: 0)
        m.duringRun = nil
        m.tick(at: 30)
        XCTAssertEqual(m.runs, 2)
    }

    func testMissingHubAfterRecoveryLogsAgain() {
        let m = FakeUsb()
        m.tick(at: 0)
        m.fingerprint = "docked"; m.hubThere = true; m.tick(at: 30)
        m.fingerprint = "undocked"; m.hubThere = false; m.tick(at: 60); m.tick(at: 90)
        XCTAssertEqual(m.log, ["hub not connected", "reachable again", "hub not connected"])
    }

    // MARK: display-off restore

    /// A fake Mac with a screen that comes back after `failBefore` failed attempts (nil: never) and a 1 s timer.
    private final class FakeScreens {
        let restore = NoScreenRestore()
        var attempts = 0
        var log: [String] = []
        var failBefore: Int? = nil
        var reason = "display off: DELL: macOS refused"
        var inAttempt: (() -> Void)?
        var allBack: Bool { failBefore.map { attempts > $0 } ?? false }
        @discardableResult func run(fromTimer: Bool, at now: Double) -> Bool {
            restore.run(fromTimer: fromTimer, now: now, attempt: {
                attempts += 1
                inAttempt?()
                if let f = failBefore, attempts > f { return nil }
                return reason
            }, write: { log.append($0) })
        }
        func timer(seconds: Int, from start: Double = 0) { for s in 0..<seconds where !allBack { run(fromTimer: true, at: start + Double(s)) } }
    }

    func testScreenThatNeverComesBackIsRetriedWithBackoffAndLogsOnce() {
        let m = FakeScreens()
        m.timer(seconds: 1200)   // the 18 minutes of the report, one timer tick a second
        XCTAssertEqual(m.attempts, 7, "at 0, 4, 19, 79, 379, 679 and 979 s")
        XCTAssertEqual(m.log, ["display off: DELL: macOS refused"])
    }

    func testTransientFailureThenSuccessEndsTheRetriesAndLogsTheFailureOnce() {
        let m = FakeScreens()
        m.failBefore = 2
        m.timer(seconds: 600)
        XCTAssertEqual(m.attempts, 3)
        XCTAssertEqual(m.log.count, 1)
    }

    func testTriggerClearsTheBackoffForTheNextTimerTick() {
        let m = FakeScreens()
        m.run(fromTimer: true, at: 0)
        m.run(fromTimer: true, at: 10)        // backed off until 4 s, so this one ran
        m.run(fromTimer: true, at: 11)        // backed off 15 s: waits
        XCTAssertEqual(m.attempts, 2)
        m.restore.trigger()                   // a display change or a wake
        m.run(fromTimer: true, at: 15)
        XCTAssertEqual(m.attempts, 3)
    }

    func testTriggerDuringAnAttemptIsNotLost() {
        let m = FakeScreens()
        m.inAttempt = { m.restore.trigger() }   // a screen notification while the restore waits for the screen
        m.run(fromTimer: false, at: 0)
        m.inAttempt = nil
        m.run(fromTimer: true, at: 3)           // no back-off: the trigger re-armed it
        XCTAssertEqual(m.attempts, 2)
    }

    func testTriggersInTheSameBurstAreOneAttempt() {
        let m = FakeScreens()
        m.run(fromTimer: false, at: 0); m.run(fromTimer: false, at: 1); m.run(fromTimer: false, at: 2)
        XCTAssertEqual(m.attempts, 1)
        m.run(fromTimer: false, at: 3)
        XCTAssertEqual(m.attempts, 2)
        XCTAssertEqual(m.log.count, 1)
    }

    func testADifferentFailureReasonIsLogged() {
        let m = FakeScreens()
        m.run(fromTimer: false, at: 0)
        m.reason = "display off: DELL: could not be identified"
        m.run(fromTimer: false, at: 10)
        XCTAssertEqual(m.log.count, 2)
    }

    /// Two screens await recovery: one comes back at once, the other refuses a few times. With no screen notification at all, the
    /// timer keeps retrying the second one (back-off, not "no other screen is left") until it is back, with one line per failure.
    func testStubbornScreenIsRetriedByTheTimerAfterAnotherOneCameBack() {
        let restore = NoScreenRestore()
        var waiting: Set<String> = ["A", "B"], refusals = 0, log: [String] = [], attempts = 0
        for s in 0..<600 where !waiting.isEmpty {
            restore.run(fromTimer: true, now: Double(s), attempt: {
                attempts += 1
                waiting.remove("A")
                if refusals < 3 { refusals += 1; return "display off: \(waiting.count) screen(s) still to bring back: B refused" }
                waiting.removeAll()
                return nil
            }, write: { log.append($0) })
        }
        XCTAssertTrue(waiting.isEmpty)
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(log.count, 1)
    }
}
