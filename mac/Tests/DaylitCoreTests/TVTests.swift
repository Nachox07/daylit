import XCTest
@testable import DaylitCore

final class TVTests: XCTestCase {
    func testParsesTheThreeCommands() {
        XCTAssertEqual(TV.Command(["on"]), .on)
        XCTAssertEqual(TV.Command(["OFF"]), .off)
        XCTAssertEqual(TV.Command(["status"]), .status)
    }

    func testRejectsAMissingOrUnknownCommand() {
        XCTAssertNil(TV.Command([]))
        XCTAssertNil(TV.Command(["toggle"]))
        XCTAssertNil(TV.Command(["on", "extra"]))
    }

    func testWatchesTheNearestAncestorThatIsNotAShell() {
        let chain = [TV.Process(pid: 900, name: "sh"), TV.Process(pid: 800, name: "bash"), TV.Process(pid: 700, name: "Sunshine"), TV.Process(pid: 1, name: "launchd")]
        XCTAssertEqual(TV.watched(chain), 700)
    }

    func testShellNamesMatchWithALoginDashAndAnyCase() {
        let chain = [TV.Process(pid: 900, name: "-zsh"), TV.Process(pid: 800, name: "ENV"), TV.Process(pid: 700, name: "streamer")]
        XCTAssertEqual(TV.watched(chain), 700)
    }

    func testWatchesNothingWhenOnlyShellsAndLaunchdAreAbove() {
        XCTAssertNil(TV.watched([TV.Process(pid: 900, name: "zsh"), TV.Process(pid: 1, name: "launchd")]))
        XCTAssertNil(TV.watched([]))
    }

    func testMirrorsEveryOtherActiveScreen() {
        XCTAssertEqual(TV.mirrorTargets(active: [2, 22, 5], virtual: 22), [2, 5])
        XCTAssertEqual(TV.mirrorTargets(active: [22], virtual: 22), [])
    }

    func testTheModeMustBeTheOneAskedFor() {
        let want = TV.Mode.tv
        XCTAssertTrue(TV.modeIsRight(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 60, want: want))
        XCTAssertTrue(TV.modeIsRight(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 59.94, want: want))
        XCTAssertFalse(TV.modeIsRight(width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refresh: 60, want: want))
        XCTAssertFalse(TV.modeIsRight(width: 3840, height: 1600, pixelWidth: 3840, pixelHeight: 1600, refresh: 60, want: want))
        XCTAssertFalse(TV.modeIsRight(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 30, want: want))
    }

    func testAModeThatReportsNoRefreshRateStillCounts() {
        // Virtual and some external displays report 0 Hz.
        XCTAssertTrue(TV.modeIsRight(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 0, want: .tv))
    }

    func testAnAnswerMatchesOnlyItsOwnRequest() {
        let a = TV.Answer(id: "abc", ok: true, message: "on")
        XCTAssertEqual(TV.Answer(a.userInfo), a)
        XCTAssertNil(TV.Answer(["id": "abc"]))
        let r = TV.Request(id: "abc", command: .on, watch: 700)
        XCTAssertEqual(TV.Request(r.userInfo), r)
        XCTAssertEqual(TV.Request(TV.Request(id: "x", command: .off, watch: nil).userInfo)?.watch, nil)
        XCTAssertNil(TV.Request(["id": "abc", "command": "toggle"]))
    }

    func testAWatchedProcessIdMustBeAPositiveNumber() {
        XCTAssertNil(TV.Request(["id": "a", "command": "on", "watch": "-5"])?.watch)
        XCTAssertNil(TV.Request(["id": "a", "command": "on", "watch": "lots"])?.watch)
        XCTAssertEqual(TV.Request(["id": "a", "command": "on", "watch": "42"])?.watch, 42)
    }

    func testReadsConnectsAndDisconnectsFromTheHostLog() {
        XCTAssertEqual(TV.client("[2026-01-01 20:17:58.653]: Info: CLIENT CONNECTED"), .connected)
        XCTAssertEqual(TV.client("[2026-01-01 21:27:35.590]: Info: CLIENT DISCONNECTED"), .disconnected)
        XCTAssertEqual(TV.client("[2026-01-01 21:28:47.465]: Info: New streaming session started [active sessions: 1]"), .connected)
        XCTAssertEqual(TV.client("Info: something ended [active sessions: 0]"), .disconnected)
        XCTAssertNil(TV.client("[2026-01-01 21:27:35.558]: Warning: sendmsg() failed: 49"))
        XCTAssertNil(TV.client("Info: Executing Do Cmd: [/bin/true]"))
    }

    func testReadsAResumeStartingAndTheAppBeingQuit() {
        XCTAssertEqual(TV.client("[2026-01-01 11:35:53.981]: Info: // Testing for available encoders, this may generate errors. You can safely ignore those errors. //"), .preparing)
        XCTAssertEqual(TV.client("[2026-01-01 11:35:53.981]: Info: Display device configuration is disabled. Reverting any active display device configuration."), .preparing)
        XCTAssertEqual(TV.client("[2026-01-01 11:36:37.880]: Info: Executing Undo Cmd: [/x/Daylit --tv off]"), .appQuit)
    }

    func testKeepsAnUnfinishedLineForTheNextRead() {
        var rest: [UInt8] = []
        XCTAssertEqual(TV.lines(&rest, adding: Array("one\ntw".utf8)), ["one"])
        XCTAssertEqual(TV.lines(&rest, adding: Array("o\n\nthree".utf8)), ["two"])
        XCTAssertEqual(rest, Array("three".utf8))
    }

    func testDropsALineThatNeverEnds() {
        var rest: [UInt8] = []
        XCTAssertEqual(TV.lines(&rest, adding: [UInt8](repeating: 65, count: 20), maxLine: 10), [])
        XCTAssertEqual(rest, [])
    }

    func testFindsTheHostLogAmongItsOpenFiles() {
        XCTAssertEqual(TV.hostLog(["/dev/null", "/x/.config/sunshine/sunshine.log", "/x/a.log"]), "/x/.config/sunshine/sunshine.log")
        XCTAssertNil(TV.hostLog(["/dev/null", "/x/sunshine.log.1"]))
    }
}
