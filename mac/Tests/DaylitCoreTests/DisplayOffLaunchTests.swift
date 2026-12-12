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

    // MARK: remembering a screen across a quit that was not the user's

    let now = 1_000_000.0
    func mem(_ e: DisplayOff.Entry, ago: Double = 60) -> DisplayOff.Remembered { DisplayOff.Remembered(e, at: now - ago) }

    func testARememberedScreenIsTurnedOffAgainAtLaunch() {
        let p = DisplayOff.launchPlan([], held: [], active: ["A", "B"], remembered: [mem(b)], now: now)
        XCTAssertEqual(p.again, [mem(b)])
        XCTAssertTrue(p.recover.isEmpty && p.held.isEmpty)
    }

    func testAMemoryExpiresAfterSevenDays() {
        XCTAssertEqual(DisplayOff.launchPlan([], held: [], active: [], remembered: [mem(b, ago: 7 * 86400)], now: now).again.count, 1)
        XCTAssertTrue(DisplayOff.launchPlan([], held: [], active: [], remembered: [mem(b, ago: 7 * 86400 + 1)], now: now).again.isEmpty)
    }

    func testAMemoryDatedInTheFutureIsForgotten() {
        XCTAssertTrue(DisplayOff.launchPlan([], held: [], active: [], remembered: [mem(b, ago: -10)], now: now).again.isEmpty)
    }

    func testAScreenWithNoIdentityIsNeverRemembered() {
        XCTAssertTrue(DisplayOff.launchPlan([], held: [], active: [], remembered: [mem(noSerial)], now: now).again.isEmpty)
    }

    func testAScreenAlreadyHeldWhileAsleepIsNotAlsoRemembered() {
        let p = DisplayOff.launchPlan([b], held: ["B"], active: ["A"], remembered: [mem(b), mem(c)], now: now)
        XCTAssertEqual(p.held, [b]); XCTAssertEqual(p.again, [mem(c)])
    }

    func testTheIdentityMustMatchBeforeAScreenIsTurnedOff() {
        XCTAssertEqual(DisplayOff.rememberedIdentity(mem(b), now: "4268-41586-810176066"), .same)
        XCTAssertEqual(DisplayOff.rememberedIdentity(mem(b), now: "4268-41586-1"), .other)
        XCTAssertEqual(DisplayOff.rememberedIdentity(mem(b), now: nil), .unreadable)
        XCTAssertEqual(DisplayOff.rememberedIdentity(mem(noSerial), now: "x"), .other)
    }

    func testTheUsersQuitForgetsAndAnyOtherQuitRemembers() {
        XCTAssertEqual(DisplayOff.rememberAtQuit(userQuit: true, held: [b], pending: [mem(c)], now: now), [])
        XCTAssertEqual(DisplayOff.rememberAtQuit(userQuit: false, held: [b], pending: [], now: now), [DisplayOff.Remembered(b, at: now)])
        XCTAssertEqual(DisplayOff.rememberAtQuit(userQuit: false, held: [], pending: [mem(c)], now: now), [mem(c)], "an unapplied memory keeps its time")
    }

    func testTheMemoryRoundTripsAndABadOneMeansNothingRemembered() throws {
        let data = try XCTUnwrap(DisplayOff.encode(DisplayOff.List(), remembered: [mem(b)]))
        let r = try XCTUnwrap(DisplayOff.decodeRecord(data))
        XCTAssertTrue(r.entries.isEmpty); XCTAssertEqual(r.remembered, [mem(b)])
        for bad in [#""x""#, "5", #"[{"key":"B"}]"#, #"[{"key":"B","name":"n","restore":"2","at":"soon"}]"#, "null"] {
            let d = Data(#"{"off":[{"key":"B","name":"Dell","restore":"2"}],"remembered":\#(bad)}"#.utf8)
            let rec = try XCTUnwrap(DisplayOff.decodeRecord(d), bad)
            XCTAssertEqual(rec.entries.map(\.key), ["B"], bad); XCTAssertTrue(rec.remembered.isEmpty, bad)
        }
    }

    func testAScreenJustTurnedOffDoesNotCountAsThePictureThatStays() {
        // B was detached a moment ago and macOS still lists it active: with only A besides, C must not be turned off.
        let a = ScreenState(id: 1, uuid: "A", name: "Main", main: true)
        let b = ScreenState(id: 2, uuid: "B", name: "Dell")
        let c = ScreenState(id: 3, uuid: "C", name: "Other")
        XCTAssertEqual(DisplayOffFlow.picture([a, b, c], off: ["B"]), ["A", "C"])
        XCTAssertEqual(DisplayOff.rememberedStep(target: "C", builtIn: false, active: DisplayOffFlow.picture([b, c], off: ["B"]), off: ["B"]), .wait)
    }

    func testOrdinaryTurnOffCountsAHeldScreenThatIsVisiblyBack() {
        // B was turned off and replugged within the grace period: it shows a desktop but is still on the list. Turning off A is
        // still a turn off (B is a picture that stays), never a sleep of every screen.
        let a = ScreenState(id: 1, uuid: "A", name: "Main", main: true)
        let b = ScreenState(id: 2, uuid: "B", name: "Dell")
        XCTAssertEqual(DisplayOffFlow.plan("A", in: [a, b], off: ["B"]), .turnOff)
    }
}
