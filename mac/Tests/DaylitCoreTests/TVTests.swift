import XCTest
@testable import DaylitCore

final class TVTests: XCTestCase {
    func testTimeoutCancelsOnlyTheStartThatOwnsTVMode() {
        let cancel = TV.Cancellation(id: "cleanup", startID: "original")
        XCTAssertEqual(TV.Cancellation(cancel.userInfo), cancel)
        XCTAssertNil(TV.Request(cancel.userInfo))
        XCTAssertTrue(cancel.matches(startedBy: "original"))
        XCTAssertFalse(cancel.matches(startedBy: "another-start"))
        XCTAssertFalse(cancel.matches(startedBy: nil))
        XCTAssertNil(TV.Cancellation(["id": "cleanup", "command": "cancel", "start": "../original"]))
    }

    func testTVWaitsThroughAResolutionTrialAndItsRollback() {
        var trials = ModeTrials()
        let mode = DisplayMode(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 60)
        func problem(layoutHoldsScreens: Bool = false) -> String? {
            TV.displayChangeProblem(resolutionBusy: trials.needsTimer, layoutHoldsScreens: layoutHoldsScreens)
        }
        XCTAssertNil(problem())
        XCTAssertNotNil(problem(layoutHoldsScreens: true))
        trials.started("monitor", from: mode, now: 0)
        XCTAssertNotNil(problem())
        trials.revert("monitor")
        XCTAssertNotNil(problem())
        trials.restored("monitor")
        XCTAssertNil(problem())
    }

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

    func testDoesNotMirrorTheExtraVirtualScreens() {
        XCTAssertEqual(TV.mirrorTargets(active: [2, 22, 5, 7, 8], virtual: 22, excluding: [7, 8]), [2, 5])
        XCTAssertEqual(TV.mirrorTargets(active: [2, 22], virtual: 22, excluding: [9]), [2])
    }

    func testOnlyUuidLikeRequestIdsBecomeFileNames() {
        XCTAssertTrue(TV.isSafeRequestID("3F2504E0-4F89-41D3-9A0C-0305E82C3301"))
        XCTAssertFalse(TV.isSafeRequestID(""))
        XCTAssertFalse(TV.isSafeRequestID("../../etc/passwd"))
        XCTAssertFalse(TV.isSafeRequestID("a/b"))
        XCTAssertFalse(TV.isSafeRequestID("a.json"))
        XCTAssertFalse(TV.isSafeRequestID(String(repeating: "a", count: 65)))
        XCTAssertNil(TV.Request(["id": "../x", "command": "on"]))
        XCTAssertNil(VirtualScreen.Request(["id": "a/b", "action": "list"]))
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

    // MARK: the "tv" settings

    func testNoTVBlockGivesTheOldValues() {
        let (s, problems) = TV.settings(nil)
        XCTAssertEqual(s, TV.Settings.standard)
        XCTAssertEqual(s.mode, TV.Mode(width: 1920, height: 1080, refresh: 60, hiDPI: true))
        XCTAssertEqual(s.dim, 0); XCTAssertEqual(s.grace, 90)
        XCTAssertEqual(problems, [])
    }

    func testEveryKeyCanBeChanged() {
        let c = TV.Config(width: 1280, height: 720, refresh: 30, hiDPI: false, dim: 15, grace: 300)
        let (s, problems) = TV.settings(c)
        XCTAssertEqual(s.mode, TV.Mode(width: 1280, height: 720, refresh: 30, hiDPI: false))
        XCTAssertEqual(s.dim, 15); XCTAssertEqual(s.grace, 300)
        XCTAssertEqual(problems, [])
    }

    func testTheBoundsAreAllowed() {
        for c in [TV.Config(width: 640, height: 480, refresh: 24, dim: 0, grace: 10), TV.Config(width: 3840, height: 2160, refresh: 240, dim: 100, grace: 3600)] {
            XCTAssertEqual(TV.settings(c).problems, [])
        }
        XCTAssertEqual(TV.settings(TV.Config(width: 3840, height: 2160)).settings.mode.width, 3840)   // 7680x4320 pixels
    }

    func testAKeyOutOfRangeFallsBackAloneAndIsReported() {
        let (s, problems) = TV.settings(TV.Config(width: 4000, height: 720, refresh: 10, dim: 101, grace: 5))
        XCTAssertEqual(s.mode, TV.Mode(width: 1920, height: 720, refresh: 60, hiDPI: true))
        XCTAssertEqual(s.dim, 0); XCTAssertEqual(s.grace, 90)
        XCTAssertEqual(problems.count, 4)
        XCTAssertTrue(problems.contains("config.json: tv.width must be a whole number 640–3840 points"))
        XCTAssertTrue(problems.contains("config.json: tv.grace must be 10–3600 seconds"))
    }

    func testNonFiniteAndFractionalValuesAreProblems() {
        XCTAssertNotNil(TV.problem("width", .nan))
        XCTAssertNotNil(TV.problem("height", .infinity))
        XCTAssertNotNil(TV.problem("width", 1920.5))
        XCTAssertNotNil(TV.problem("refresh", .nan))
        XCTAssertNotNil(TV.problem("dim", -.infinity))
        XCTAssertNotNil(TV.problem("grace", .nan))
        XCTAssertNil(TV.problem("refresh", 59.94))
        XCTAssertNil(TV.problem("nothing", 1))
    }

    func testDimIsRoundedToALevel() {
        XCTAssertEqual(TV.settings(TV.Config(dim: 33.6)).settings.dim, 34)
    }

    func testTheTVBlockReadsFromConfigJSON() throws {
        let (c, err) = Config.parse(Data(#"{"tv": {"width": 1280, "hiDPI": false, "later": 1}}"#.utf8))
        XCTAssertNil(err)
        XCTAssertEqual(c?.tv, TV.Config(width: 1280, hiDPI: false))
    }

    func testABadTVValueDoesNotDropTheSource() {
        let (c, err) = Config.parse(Data(#"{"source": "sun", "location": {"latitude": 1, "longitude": 2}, "tv": {"width": 5}}"#.utf8))
        XCTAssertNil(err)   // reported by --check-config through TV.settings, not by validate()
        XCTAssertEqual(c?.resolvedSource().0, .sun)
        XCTAssertEqual(TV.settings(c?.tv).problems.count, 1)
    }

    // MARK: saving the "tv" settings

    private func edit(_ t: TV.Edit?) -> SettingsEdit { var e = SettingsEdit(source: "off"); e.tv = t; return e }
    private func tv(_ d: Data) throws -> [String: Any] { (try JSONSerialization.jsonObject(with: d) as! [String: Any])["tv"] as? [String: Any] ?? [:] }

    func testSavingKeepsUnknownKeysAndUntouchedValues() throws {
        var t = TV.Edit(); t.width = .set(1280)
        let out = try ConfigPatch.apply(edit(t), to: Data(#"{"tv": {"refresh": 59.94, "later": [1], "height": 720}}"#.utf8))
        let d = try tv(out)
        XCTAssertEqual(d["width"] as? Int, 1280)
        XCTAssertEqual(d["height"] as? Int, 720)
        XCTAssertEqual((d["refresh"] as? NSDecimalNumber)?.stringValue ?? (d["refresh"] as? Double).map { "\($0)" }, "59.94")
        XCTAssertNotNil(d["later"])
        XCTAssertTrue(String(decoding: out, as: UTF8.self).contains("59.94"))
    }

    func testSavingWithoutATVEditLeavesTheBlockAlone() throws {
        let original = #"{"tv": {"width": 99999, "dim": 7}}"#
        let out = try ConfigPatch.apply(edit(nil), to: Data(original.utf8))
        XCTAssertEqual((try tv(out))["width"] as? Int, 99999)
        var t = TV.Edit(); t.hiDPI = .keep
        XCTAssertEqual((try tv(try ConfigPatch.apply(edit(t), to: Data(original.utf8))))["dim"] as? Int, 7)
    }

    func testRemoveDropsTheKeyAndAnEmptyBlock() throws {
        var t = TV.Edit(); t.width = .remove; t.hiDPI = .remove
        let out = try ConfigPatch.apply(edit(t), to: Data(#"{"tv": {"width": 1280, "hiDPI": false}}"#.utf8))
        XCTAssertNil((try JSONSerialization.jsonObject(with: out) as! [String: Any])["tv"])
    }

    func testHiDPIFalseIsWritten() throws {
        var t = TV.Edit(); t.hiDPI = .set(false)
        XCTAssertEqual((try tv(try ConfigPatch.apply(edit(t), to: nil)))["hiDPI"] as? Bool, false)
    }

    func testSavingARefusesAValueOutOfRange() {
        var t = TV.Edit(); t.grace = .set(2)
        XCTAssertThrowsError(try ConfigPatch.apply(edit(t), to: nil))
        var u = TV.Edit(); u.width = .set(.nan)
        XCTAssertThrowsError(try ConfigPatch.apply(edit(u), to: nil))
    }

    func testSavingATVEditIntoANonObjectIsRefused() {
        var t = TV.Edit(); t.dim = .set(10)
        XCTAssertThrowsError(try ConfigPatch.apply(edit(t), to: Data(#"{"tv": 5}"#.utf8)))
    }
}
