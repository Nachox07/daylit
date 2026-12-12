import XCTest
@testable import DaylitCore

/// What the next launch does with the screens an earlier Daylit left in display-off.json.
final class DisplayOffLaunchTests: XCTestCase {
    let b = DisplayOff.Entry(key: "B", name: "Dell", restore: "2 4268-41586-810176066")
    let c = DisplayOff.Entry(key: "C", name: "Other", restore: "3 4268-41586-5")
    let noSerial = DisplayOff.Entry(key: "N", name: "Plain", restore: "4")

    func testAHeldScreenStaysHeldOff() {
        let p = DisplayOff.launchPlan([b], held: ["B"], active: ["A"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [b], recover: [], back: []))
    }

    func testAnyOtherLeftOffScreenIsBroughtBack() {
        let p = DisplayOff.launchPlan([b, c], held: [], active: ["A"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [], recover: [b, c], back: []))
    }

    func testOnlyTheNamedScreenIsHeld() {
        let p = DisplayOff.launchPlan([b, c], held: ["B"], active: ["A"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [b], recover: [c], back: []), "a screen awaiting recovery at quit stays a recovery")
    }

    func testAHeldScreenAlreadyActiveIsBack() {
        let p = DisplayOff.launchPlan([b, c], held: ["B", "C"], active: ["A", "B"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [c], recover: [], back: [b]))
    }

    func testAScreenActiveWithoutTheNoteStaysARecovery() {
        let p = DisplayOff.launchPlan([b], held: [], active: ["A", "B"])
        XCTAssertEqual(p.recover, [b], "today's path: turnOn sees it active and clears it")
    }

    func testAScreenWithNoIdentityIsNotTakenOver() {
        let p = DisplayOff.launchPlan([noSerial], held: ["N"], active: ["A"])
        XCTAssertEqual(p, DisplayOff.LaunchPlan(held: [], recover: [noSerial], back: []))
    }

    func testTheNoteRoundTripsThroughTheFile() throws {
        let data = try XCTUnwrap(DisplayOff.encode(DisplayOff.List([b, c]), heldWhileAsleep: ["B"]))
        let r = try XCTUnwrap(DisplayOff.decodeRecord(data))
        XCTAssertEqual(r.entries, [b, c]); XCTAssertEqual(r.heldWhileAsleep, ["B"])
    }

    func testAFileWrittenNormallyHasNoNote() throws {
        let data = try XCTUnwrap(DisplayOff.encode(DisplayOff.List([b])))
        XCTAssertTrue(try XCTUnwrap(DisplayOff.decodeRecord(data)).heldWhileAsleep.isEmpty)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("heldWhileAsleep"))
    }

    func testAnOldFileWithoutTheNoteBehavesAsToday() throws {
        let old = Data(#"{"off":[{"key":"B","name":"Dell","restore":"2"}]}"#.utf8)
        let r = try XCTUnwrap(DisplayOff.decodeRecord(old))
        XCTAssertEqual(r.entries.map(\.key), ["B"]); XCTAssertTrue(r.heldWhileAsleep.isEmpty)
    }

    func testABadNoteNeverDropsTheEntries() throws {
        for bad in [#""true""#, "true", "1", "null", #"{"a":1}"#, #"[1,2]"#] {
            let data = Data(#"{"off":[{"key":"B","name":"Dell","restore":"2"}],"heldWhileAsleep":\#(bad)}"#.utf8)
            let r = try XCTUnwrap(DisplayOff.decodeRecord(data), bad)
            XCTAssertEqual(r.entries.map(\.key), ["B"], bad); XCTAssertTrue(r.heldWhileAsleep.isEmpty, bad)
        }
    }

    func testHeldScreensStillComeBackWhenNoScreenShowsAPicture() {
        // The takeover changes nothing in the safety rule: with nothing showing, every held screen is restored.
        let gone = ScreenState(id: 1, uuid: "A", name: "Main", main: true, active: false, asleep: false)
        XCTAssertTrue(DisplayOffFlow.mustRestoreAll([gone], off: 1))
    }
}
