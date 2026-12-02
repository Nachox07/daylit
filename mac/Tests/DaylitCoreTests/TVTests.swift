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
}
