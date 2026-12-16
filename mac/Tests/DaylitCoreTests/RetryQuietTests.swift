import XCTest
@testable import DaylitCore

final class RetryQuietTests: XCTestCase {
    private let uhubctlNoHub = "No compatible devices detected!\nRun with -h to get usage info."

    /// What the 30 s status read does with a gate and a sink for the log.
    private func tick(_ gate: inout FailureGate, _ log: inout [String], failure: String?) {
        if let failure { if gate.failed(failure) { log.append(failure) } }
        else if gate.recovered() { log.append("reachable again") }
    }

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

    func testMissingHubLogsOneLineAcrossManyTicks() {
        var gate = FailureGate(), log: [String] = []
        for _ in 0..<10 { tick(&gate, &log, failure: UsbSwitch.listFailure(status: 1, stderr: uhubctlNoHub).text) }
        XCTAssertEqual(log, ["hub not connected"])
    }

    func testHubComingBackLogsOnceAndTheNextMissingLogsAgain() {
        var gate = FailureGate(), log: [String] = []
        for _ in 0..<3 { tick(&gate, &log, failure: "hub not connected") }
        for _ in 0..<3 { tick(&gate, &log, failure: nil) }
        for _ in 0..<3 { tick(&gate, &log, failure: "hub not connected") }
        XCTAssertEqual(log, ["hub not connected", "reachable again", "hub not connected"])
    }

    func testAChangedFailureIsLoggedEvenWhileTheLastOneRepeats() {
        var gate = FailureGate(), log: [String] = []
        tick(&gate, &log, failure: "a"); tick(&gate, &log, failure: "a"); tick(&gate, &log, failure: "b")
        XCTAssertEqual(log, ["a", "b"])
    }

    func testFingerprintIgnoresOrderAndChangesWhenADeviceAppears() {
        let a = UsbSeen(id: "05e3:0610", location: "1-1", isHub: true)
        let b = UsbSeen(id: "0fd9:0070", location: "1-1.3", isHub: false)
        XCTAssertEqual(UsbSwitch.fingerprint([a, b]), UsbSwitch.fingerprint([b, a]))
        XCTAssertNotEqual(UsbSwitch.fingerprint([a]), UsbSwitch.fingerprint([a, b]))
    }

    /// The lid-check timer (every second) with a screen that will not come back.
    private func runTimer(_ retry: inout RestoreRetry, ticks: Int, log: inout [String]) {
        for _ in 0..<ticks where retry.timerMayTry {
            log.append("did not come back")   // the restore ran and failed
            retry.attemptFailed()
        }
    }

    func testMissingScreenIsTriedOnceAcrossManyTimerTicks() {
        var retry = RestoreRetry(), log: [String] = []
        runTimer(&retry, ticks: 300, log: &log)
        XCTAssertEqual(log.count, 1)
    }

    func testScreenChangeOrWakeAllowsOneMoreAttemptThenQuietAgain() {
        var retry = RestoreRetry(), log: [String] = []
        runTimer(&retry, ticks: 20, log: &log)
        retry.trigger()   // a display change or a wake
        runTimer(&retry, ticks: 20, log: &log)
        XCTAssertEqual(log.count, 2)
    }
}
