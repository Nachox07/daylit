import XCTest
@testable import DaylitCore

/// What the next launch does with the screens an earlier Daylit left in display-off.json.
final class DisplayOffLaunchTests: XCTestCase {
    let b = DisplayOff.Entry(key: "B", name: "Dell", restore: "2")
    let c = DisplayOff.Entry(key: "C", name: "Other", restore: "3")

    func testQuitWhileAsleepKeepsTheScreenHeldOff() {
        let p = DisplayOff.launchPlan([b], quitWhileAsleep: true, active: ["A"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [b], recover: [], back: []))
    }

    func testAnyOtherLeftOffScreenIsBroughtBack() {
        let p = DisplayOff.launchPlan([b, c], quitWhileAsleep: false, active: ["A"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [], recover: [b, c], back: []))
    }

    func testAScreenAlreadyActiveIsBackNotHeld() {
        let p = DisplayOff.launchPlan([b, c], quitWhileAsleep: true, active: ["A", "B"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [c], recover: [], back: [b]))
    }

    func testAScreenActiveWithoutTheFlagStaysARecovery() {
        let p = DisplayOff.launchPlan([b], quitWhileAsleep: false, active: ["A", "B"])
        XCTAssertEqual(p.recover, [b], "today's path: turnOn sees it active and clears it")
    }

    func testTheFlagRoundTripsThroughTheFile() throws {
        let list = DisplayOff.List([b])
        let data = try XCTUnwrap(DisplayOff.encode(list, quitWhileAsleep: true))
        let r = try XCTUnwrap(DisplayOff.decodeRecord(data))
        XCTAssertEqual(r.entries, [b]); XCTAssertTrue(r.quitWhileAsleep)
    }

    func testAFileWrittenNormallyHasNoFlag() throws {
        let data = try XCTUnwrap(DisplayOff.encode(DisplayOff.List([b])))
        XCTAssertFalse(try XCTUnwrap(DisplayOff.decodeRecord(data)).quitWhileAsleep)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("quitWhileAsleep"))
    }

    func testAnOldFileWithoutTheFlagBehavesAsToday() throws {
        let old = Data(#"{"off":[{"key":"B","name":"Dell","restore":"2"}]}"#.utf8)
        let r = try XCTUnwrap(DisplayOff.decodeRecord(old))
        XCTAssertEqual(r.entries, [b]); XCTAssertFalse(r.quitWhileAsleep)
        XCTAssertEqual(DisplayOff.decode(old), [b])
    }

    func testHeldScreensStillComeBackWhenNoScreenShowsAPicture() {
        // The takeover changes nothing in the safety rule: with nothing showing, every held screen is restored.
        let gone = ScreenState(id: 1, uuid: "A", name: "Main", main: true, active: false, asleep: false)
        XCTAssertTrue(DisplayOffFlow.mustRestoreAll([gone], off: 1))
    }
}
