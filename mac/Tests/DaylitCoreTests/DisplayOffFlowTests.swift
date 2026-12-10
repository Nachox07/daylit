import XCTest
@testable import DaylitCore

final class DisplayOffFlowTests: XCTestCase {
    let main = ScreenState(id: 1, uuid: "A", name: "Main", main: true)
    let dell = ScreenState(id: 2, uuid: "B", name: "Dell")

    /// A fake system: the screens it reads, the files it "writes" and the calls it receives.
    final class Fake {
        var reads: [[ScreenState]]
        var calls: [UInt32] = []
        var saved: [DisplayOff.List] = []
        var writeOK = true
        var callResult: DisplayCall = .done
        init(_ reads: [[ScreenState]]) { self.reads = reads }
        func read() -> [ScreenState] { reads.count > 1 ? reads.removeFirst() : reads[0] }
        func persist(_ l: DisplayOff.List) -> Bool { if writeOK { saved.append(l) }; return writeOK }
        func disable(_ id: UInt32) -> DisplayCall { calls.append(id); return callResult }
    }

    func run(_ f: Fake, list: inout DisplayOff.List, blocked: String? = nil) -> TurnOffResult {
        let out = DisplayOffFlow.turnOff("B", list: list, blocked: blocked, read: f.read, persist: f.persist, disable: f.disable)
        list = out.list
        return out.result
    }

    func testThePersistedListIsTheOneTheFlowIsGivenNotTheCallersCopy() {
        // The app keeps the list in a property that only changes when the flow returns. A persist that read that property
        // would write the OLD list (empty) before the disable call and delete the recovery file: it must write its argument.
        final class Owner { var list = DisplayOff.List() }
        let owner = Owner(), f = Fake([[main, dell]])
        var writtenBeforeTheCall: [String]?
        let out = DisplayOffFlow.turnOff("B", list: owner.list, blocked: nil, read: f.read,
                                         persist: { given in
            if f.calls.isEmpty { writtenBeforeTheCall = given.keys }   // what a real persist would put on disk
            return true
        }, disable: { id in
            XCTAssertEqual(writtenBeforeTheCall, ["B"], "the record on disk already names the screen when it is disabled")
            XCTAssertTrue(owner.list.isEmpty, "the caller's own copy is still the old one during the call")
            return f.disable(id)
        })
        owner.list = out.list
        XCTAssertEqual(owner.list.keys, ["B"])
    }

    func testAnEligibleSecondaryReachesTheCallExactlyOnceAfterTheRecordIsWritten() {
        let f = Fake([[main, dell]]); var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .done(name: "Dell"))
        XCTAssertEqual(f.calls, [2])
        XCTAssertEqual(list.keys, ["B"])
        XCTAssertEqual(f.saved.last?.keys, ["B"], "the record was on disk when the call was made")
    }

    func testTheCheckIsMadeAgainstTheListFromBeforeTheOperation() {
        // The bug this guards: the target was added to the list first and then judged "already off".
        let f = Fake([[main, dell], [main, dell]]); var list = DisplayOff.List()
        _ = run(f, list: &list)
        XCTAssertEqual(f.calls.count, 1)
    }

    func testAScreenAlreadyOffIsNotCalledAgain() {
        let f = Fake([[main]]); var list = DisplayOff.List([DisplayOff.Entry(key: "B", name: "Dell", restore: "2")])
        XCTAssertEqual(run(f, list: &list), .refused(DisplayOffProblem.alreadyOff.text))
        XCTAssertTrue(f.calls.isEmpty)
    }

    func testNoCallWhenTheRecordCannotBeWritten() {
        let f = Fake([[main, dell]]); f.writeOK = false; var list = DisplayOff.List()
        guard case .refused = run(f, list: &list) else { return XCTFail("expected a refusal") }
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(list.isEmpty)
    }

    func testNoCallWhenTheLastScreenWouldGo() {
        let f = Fake([[dell]]); var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .refused(DisplayOffProblem.onlyScreen.text))
        XCTAssertTrue(f.calls.isEmpty)
    }

    func testNoCallWhenTheScreensChangedBeforeTheLastCheck() {
        let f = Fake([[main, dell], [dell]]); var list = DisplayOff.List()   // the main screen went away in between
        XCTAssertEqual(run(f, list: &list), .refused(DisplayOffProblem.onlyScreen.text))
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(list.isEmpty)
        XCTAssertTrue(f.saved.last?.isEmpty ?? false, "the record was taken back")
    }

    func testTheCallGetsTheDisplayNumberFromTheLastReading() {
        var moved = dell; moved.id = 7
        let f = Fake([[main, dell], [main, moved]]); var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .done(name: "Dell"))
        XCTAssertEqual(f.calls, [7])
        XCTAssertEqual(list.entry("B")?.restore, "7")
        XCTAssertEqual(f.saved.last?.entry("B")?.restore, "7")
    }

    func testARefusedCallPutsTheListBack() {
        let f = Fake([[main, dell]]); f.callResult = .refused("nope"); var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .refused("macOS refused: nope. Nothing was changed."))
        XCTAssertTrue(list.isEmpty)
    }

    func testMirrorSetsAndBlockedStatesMakeNoCall() {
        var mirrored = dell; mirrored.inMirrorSet = true
        var f = Fake([[main, mirrored]]); var list = DisplayOff.List()
        guard case .refused = run(f, list: &list) else { return XCTFail("mirror set") }
        XCTAssertTrue(f.calls.isEmpty)
        f = Fake([[main, dell]])
        XCTAssertEqual(run(f, list: &list, blocked: "busy"), .refused("busy"))
        XCTAssertTrue(f.calls.isEmpty)
    }

    // MARK: display sleep (macOS lists no screen as active and refuses every change)

    func asleepScreens() -> [ScreenState] {
        var a = main, b = dell
        a.active = false; a.asleep = true; b.active = false; b.asleep = true
        return [a, b]
    }

    func testNothingIsTurnedOffWhileTheDisplaysSleepAndTheReasonSaysSo() {
        let f = Fake([asleepScreens()]); var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .refused(DisplayOffFlow.asleepText))
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(list.isEmpty)
        XCTAssertTrue(f.saved.isEmpty, "no record was even written")
    }

    func testAnUnclearAnswerWhileTheDisplaysSleepLeavesNoStaleRecord() {
        // The screens fell asleep between the check and the call: the final step fails (1014) and nothing was turned off.
        let f = Fake([[main, dell], [main, dell], asleepScreens()]); f.callResult = .uncertain("CGCompleteDisplayConfiguration returned 1014")
        var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .refused(DisplayOffFlow.asleepText))
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertTrue(list.isEmpty)
        XCTAssertTrue(f.saved.last?.isEmpty ?? false, "the record was taken back")
    }

    func testAnUnclearAnswerWithTheScreenStillActiveIsNotRecorded() {
        let f = Fake([[main, dell]]); f.callResult = .uncertain("late"); var list = DisplayOff.List()
        guard case .refused = run(f, list: &list) else { return XCTFail("the screen is still shown, so it was not turned off") }
        XCTAssertTrue(list.isEmpty)
    }

    func testAnUnclearAnswerWithTheScreenGoneKeepsTheRecord() {
        let f = Fake([[main, dell], [main, dell], [main]]); f.callResult = .uncertain("late"); var list = DisplayOff.List()
        XCTAssertEqual(run(f, list: &list), .uncertain(name: "Dell", "late"))
        XCTAssertEqual(list.keys, ["B"])
    }

    func testNothingIsRestoredOrJudgedActiveWhileTheDisplaysSleep() {
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: asleepScreens(), uuidOf: { _ in "B" }) else { return XCTFail("asleep") }
        XCTAssertTrue(DisplayOffFlow.allAsleep(asleepScreens()))
        XCTAssertFalse(DisplayOffFlow.allAsleep([main, dell]))
        XCTAssertFalse(DisplayOffFlow.allAsleep([]), "no reading is not sleep")
    }

    // MARK: bringing a screen back

    let entry = DisplayOff.Entry(key: "B", name: "Dell", restore: "2")

    func testAnActiveScreenNeedsNothing() {
        XCTAssertEqual(DisplayOffFlow.restoreStep(entry, screens: [main, dell], uuidOf: { _ in nil }), .alreadyActive)
    }

    func testAVisibleInactiveScreenIsEnabledUnderItsCurrentNumber() {
        var back = dell; back.id = 9; back.active = false
        XCTAssertEqual(DisplayOffFlow.restoreStep(entry, screens: [main, back], uuidOf: { _ in nil }), .enable(9))
    }

    func testAnAbsentScreenIsEnabledUnderItsSavedNumberOnlyOnAPositiveMatchOrWhenTrusted() {
        XCTAssertEqual(DisplayOffFlow.restoreStep(entry, screens: [main], uuidOf: { _ in "B" }), .enable(2))
        XCTAssertEqual(DisplayOffFlow.restoreStep(entry, screens: [main], trusted: true, uuidOf: { _ in nil }), .enable(2))
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [main], uuidOf: { _ in nil }) else { return XCTFail("no proof, not trusted") }
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [main], trusted: true, uuidOf: { _ in "C" }) else { return XCTFail("contradicted") }
    }

    func testASavedNumberThatBelongsToAnotherMonitorIsLeftAlone() {
        let other = ScreenState(id: 2, uuid: "C", name: "LG")
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [main, other], uuidOf: { _ in nil }) else { return XCTFail("visible owner") }
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [main], uuidOf: { _ in "C" }) else { return XCTFail("reverse mapping") }
    }

    func testATurnedOffScreenIsConfirmedByItsHardwareIdentityWhenItsUUIDCannotBeRead() {
        let e = DisplayOff.Entry(key: "B", name: "Dell", restore: DisplayOffFlow.restorePayload(2, "4268-41586-810176066"))
        XCTAssertEqual(e.restore, "2 4268-41586-810176066")
        XCTAssertEqual(DisplayOffFlow.restoreStep(e, screens: [main], uuidOf: { _ in nil }, identityOf: { _ in "4268-41586-810176066" }), .enable(2))
        guard case .unclear = DisplayOffFlow.restoreStep(e, screens: [main], uuidOf: { _ in nil }, identityOf: { _ in "4268-41586-1" }) else { return XCTFail("another monitor") }
        guard case .unclear = DisplayOffFlow.restoreStep(e, screens: [main], uuidOf: { _ in nil }, identityOf: { _ in nil }) else { return XCTFail("no identity now") }
        guard case .unclear = DisplayOffFlow.restoreStep(e, screens: [main], uuidOf: { _ in "C" }, identityOf: { _ in "4268-41586-810176066" }) else { return XCTFail("the UUID wins") }
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [main], uuidOf: { _ in nil }, identityOf: { _ in "x" }) else { return XCTFail("old entries carry no identity") }
        guard case .unclear = DisplayOffFlow.restoreStep(e, screens: [main], trusted: true, uuidOf: { _ in nil }, identityOf: { _ in "4268-41586-1" }) else { return XCTFail("a mismatch beats trust") }
    }

    func testTheRestorePayloadIsTheNumberAloneWithoutAnIdentity() {
        XCTAssertEqual(DisplayOffFlow.restorePayload(3, nil), "3")
        XCTAssertEqual(DisplayOffFlow.restorePayload(3, ""), "3")
    }

    func testNothingReadMeansUnclear() {
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [], uuidOf: { _ in nil }) else { return XCTFail("empty reading") }
    }
}
