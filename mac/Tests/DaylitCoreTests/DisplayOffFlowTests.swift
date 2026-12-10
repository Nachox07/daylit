import XCTest
@testable import DaylitCore

final class DisplayOffFlowTests: XCTestCase {
    let main = ScreenState(id: 1, uuid: "A", name: "Main", main: true)
    let dell = ScreenState(id: 2, uuid: "B", name: "Dell", x: 1920)

    /// A fake system: the screens it reads, the files it "writes" and the calls it receives.
    final class Fake {
        var reads: [[ScreenState]]
        var calls: [UInt32] = []
        var saved: [DisplayOff.List] = []
        var writeOK = true
        var callResult: DisplayCall = .done
        var moves: [[OriginMove]] = []
        var moveResult: DisplayCall = .done
        init(_ reads: [[ScreenState]]) { self.reads = reads }
        func read() -> [ScreenState] { reads.count > 1 ? reads.removeFirst() : reads[0] }
        func persist(_ l: DisplayOff.List) -> Bool { if writeOK { saved.append(l) }; return writeOK }
        func disable(_ id: UInt32) -> DisplayCall { calls.append(id); return callResult }
        func move(_ m: [OriginMove]) -> DisplayCall { moves.append(m); return moveResult }
    }

    /// Turns off the screen `uuid` (the main one by default), with the fake handling the main screen move too.
    func runTarget(_ uuid: String, _ f: Fake, list: inout DisplayOff.List) -> TurnOffResult {
        let out = DisplayOffFlow.turnOff(uuid, list: list, blocked: nil, read: f.read, persist: f.persist, disable: f.disable, move: f.move)
        list = out.list
        return out.result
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

    func testWithNoScreenLeftOnlyAHardwareMatchBringsAScreenBack() {
        let e = DisplayOff.Entry(key: "B", name: "Dell", restore: DisplayOffFlow.restorePayload(2, "4268-41586-810176066"))
        XCTAssertEqual(DisplayOffFlow.restoreStep(e, screens: [], uuidOf: { _ in nil }, identityOf: { _ in "4268-41586-810176066" }), .enable(2))
        guard case .unclear = DisplayOffFlow.restoreStep(e, screens: [], uuidOf: { _ in nil }, identityOf: { _ in "1-2-3" }) else { return XCTFail("another monitor") }
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [], trusted: true, uuidOf: { _ in nil }) else { return XCTFail("trust alone is not enough") }
    }

    func testNothingReadMeansUnclear() {
        guard case .unclear = DisplayOffFlow.restoreStep(entry, screens: [], uuidOf: { _ in nil }) else { return XCTFail("empty reading") }
    }

    // MARK: turning off the main screen

    /// The screens as they read once `dell` has become the main one (everything moved left by dell's x).
    func afterPromotion() -> [ScreenState] {
        var a = main, b = dell
        a.main = false; a.x = -1920
        b.main = true; b.x = 0
        return [a, b]
    }

    func testTheMainScreenIsTurnedOffAfterAnotherOneBecomesMain() {
        let f = Fake([[main, dell], [main, dell], afterPromotion()]); var list = DisplayOff.List()
        XCTAssertEqual(runTarget("A", f, list: &list), .done(name: "Main"))
        XCTAssertEqual(f.moves, [[OriginMove(id: 1, x: -1920, y: 0), OriginMove(id: 2, x: 0, y: 0)]], "every active screen moves so the new main is at 0,0")
        XCTAssertEqual(f.calls, [1])
        XCTAssertEqual(list.entry("A")?.restore, "1 main=B@1920,0")
        XCTAssertEqual(f.saved.first?.entry("A")?.restore, "1 main=B@1920,0", "the record naming the new main was on disk before anything changed")
    }

    func testTheLargestOtherScreenTakesOver() {
        var big = ScreenState(id: 3, uuid: "C", name: "Big", x: 3840); big.width = 3840; big.height = 2160
        var after = [main, dell, big]; after[0].main = false; after[2].main = true
        let f = Fake([[main, dell, big], [main, dell, big], after]); var list = DisplayOff.List()
        XCTAssertEqual(runTarget("A", f, list: &list), .done(name: "Main"))
        XCTAssertEqual(list.entry("A")?.restore, "1 main=C@3840,0")
    }

    func testANonMainScreenMakesNoMove() {
        let f = Fake([[main, dell]]); var list = DisplayOff.List()
        XCTAssertEqual(runTarget("B", f, list: &list), .done(name: "Dell"))
        XCTAssertTrue(f.moves.isEmpty)
        XCTAssertEqual(list.entry("B")?.restore, "2")
    }

    func testTheMainScreenIsNotTurnedOffWhenNoOtherScreenCanTakeOver() {
        var mirrored = dell; mirrored.inMirrorSet = true
        var f = Fake([[main, mirrored]]); var list = DisplayOff.List()
        guard case .refused = runTarget("A", f, list: &list) else { return XCTFail("the only other screen is in a mirror set") }
        XCTAssertTrue(f.moves.isEmpty); XCTAssertTrue(f.calls.isEmpty)
        f = Fake([[main]])
        XCTAssertEqual(runTarget("A", f, list: &list), .refused(DisplayOffProblem.onlyScreen.text))
        XCTAssertTrue(f.moves.isEmpty); XCTAssertTrue(f.calls.isEmpty)
    }

    func testNothingIsTurnedOffWhenTheNewMainDoesNotTakeOver() {
        let f = Fake([[main, dell]]); f.moveResult = .refused("no"); var list = DisplayOff.List()   // the reading never shows dell as main
        guard case .refused = runTarget("A", f, list: &list) else { return XCTFail("expected a refusal") }
        XCTAssertTrue(f.calls.isEmpty, "the screen is not disabled while it is still the main one")
        XCTAssertTrue(list.isEmpty)
        XCTAssertTrue(f.saved.last?.isEmpty ?? false, "the record was taken back")
    }

    func testARefusedDisableGivesTheMainRoleBack() {
        let f = Fake([[main, dell], [main, dell], afterPromotion(), afterPromotion()]); f.callResult = .refused("nope"); var list = DisplayOff.List()
        XCTAssertEqual(runTarget("A", f, list: &list), .refused("macOS refused: nope. Nothing was changed."))
        XCTAssertEqual(f.moves.count, 2)
        XCTAssertEqual(f.moves.last, [OriginMove(id: 1, x: 0, y: 0), OriginMove(id: 2, x: 1920, y: 0)], "back to the arrangement from before")
        XCTAssertTrue(list.isEmpty)
    }

    func testAnUnclearDisableWithTheScreenStillShownGivesTheMainRoleBack() {
        let f = Fake([[main, dell], [main, dell], afterPromotion(), afterPromotion()]); f.callResult = .uncertain("late"); var list = DisplayOff.List()
        guard case .refused = runTarget("A", f, list: &list) else { return XCTFail("still active, so nothing was turned off") }
        XCTAssertEqual(f.moves.count, 2)
        XCTAssertTrue(list.isEmpty)
    }

    func testAnUnclearDisableWithTheScreenGoneKeepsTheMoveAndTheRecord() {
        var gone = afterPromotion(); gone.removeFirst()
        let f = Fake([[main, dell], [main, dell], afterPromotion(), gone]); f.callResult = .uncertain("late"); var list = DisplayOff.List()
        XCTAssertEqual(runTarget("A", f, list: &list), .uncertain(name: "Main", "late"))
        XCTAssertEqual(f.moves.count, 1, "the main screen is not given back while the screen may be off")
        XCTAssertEqual(list.keys, ["A"])
    }

    // MARK: giving the main role back

    func testTheMainScreenComesBackAsMainWhenTheScreenThatTookOverIsStillMain() {
        let e = DisplayOff.Entry(key: "A", name: "Main", restore: "1 main=B@1920,0")
        var back = main; back.main = false; back.x = 1920   // macOS put it somewhere beside the new main
        var now = dell; now.main = true; now.x = 0
        XCTAssertEqual(DisplayOffFlow.restoreMain(e, screens: [back, now]),
                       [OriginMove(id: 1, x: 0, y: 0), OriginMove(id: 2, x: 1920, y: 0)])
    }

    func testAMainScreenChosenMeanwhileIsLeftAlone() {
        let e = DisplayOff.Entry(key: "A", name: "Main", restore: "1 main=B@1920,0")
        var back = main; back.main = false
        let third = ScreenState(id: 3, uuid: "C", name: "Third", main: true)
        var now = dell; now.main = false
        XCTAssertNil(DisplayOffFlow.restoreMain(e, screens: [back, now, third]), "C is main now, not the screen Daylit chose")
        var sameBack = main; sameBack.main = true
        XCTAssertNil(DisplayOffFlow.restoreMain(e, screens: [sameBack, now]), "it already came back as main")
    }

    func testNoMainMoveWithoutAMoveInTheRecordOrWhileTheScreenIsNotShown() {
        var now = dell; now.main = true
        var back = main; back.main = false
        XCTAssertNil(DisplayOffFlow.restoreMain(DisplayOff.Entry(key: "A", name: "Main", restore: "1"), screens: [back, now]))
        back.active = false
        XCTAssertNil(DisplayOffFlow.restoreMain(DisplayOff.Entry(key: "A", name: "Main", restore: "1 main=B@1920,0"), screens: [back, now]))
        XCTAssertNil(DisplayOffFlow.restoreMain(DisplayOff.Entry(key: "A", name: "Main", restore: "1 main=B@1920,0"), screens: [asleepScreens()[0], asleepScreens()[1]]))
    }

    // MARK: the restore payload

    func testThePayloadCarriesTheIdentityAndTheMainMoveAndOldRecordsStillRead() {
        let m = MainMove(uuid: "B-1", x: -1920, y: 40)
        XCTAssertEqual(DisplayOffFlow.restorePayload(3, "1-2-3", m), "3 1-2-3 main=B-1@-1920,40")
        XCTAssertEqual(DisplayOffFlow.restorePayload(3, nil, m), "3 main=B-1@-1920,40")
        XCTAssertEqual(RestorePayload.parse("3 1-2-3 main=B-1@-1920,40"), RestorePayload(id: 3, identity: "1-2-3", main: m))
        XCTAssertEqual(RestorePayload.parse("3 main=B-1@-1920,40"), RestorePayload(id: 3, identity: nil, main: m))
        XCTAssertEqual(RestorePayload.parse("3 1-2-3"), RestorePayload(id: 3, identity: "1-2-3", main: nil))
        XCTAssertEqual(RestorePayload.parse("7"), RestorePayload(id: 7, identity: nil, main: nil))
        XCTAssertNil(RestorePayload.parse("3 main=B@x,y").main, "a damaged move is ignored")
        XCTAssertNil(RestorePayload.parse("nope").id)
    }

    func testAMainMoveInThePayloadDoesNotBreakTheIdentityProof() {
        let e = DisplayOff.Entry(key: "A", name: "Main", restore: DisplayOffFlow.restorePayload(1, "4268-41586-810176066", MainMove(uuid: "B", x: 1920, y: 0)))
        XCTAssertEqual(DisplayOffFlow.restoreStep(e, screens: [dell], uuidOf: { _ in nil }, identityOf: { _ in "4268-41586-810176066" }), .enable(1))
        guard case .unclear = DisplayOffFlow.restoreStep(e, screens: [dell], uuidOf: { _ in nil }, identityOf: { _ in "4268-41586-1" }) else { return XCTFail("another monitor") }
    }

    // MARK: a closed lid

    /// The built-in panel with the lid closed: macOS may still list it as active, but it shows nothing.
    var shutPanel: ScreenState { ScreenState(id: 9, uuid: "L", name: "Built-in", builtIn: true, lidShut: true) }

    func testNoScreenLeftWhenOnlyTheClosedLidPanelRemains() {
        XCTAssertTrue(DisplayOffFlow.mustRestoreAll([shutPanel], off: 1), "the Dell is off and the Alienware was unplugged")
        XCTAssertFalse(DisplayOffFlow.mustRestoreAll([shutPanel, main], off: 1), "an external screen still shows")
        var open = shutPanel; open.lidShut = false
        XCTAssertFalse(DisplayOffFlow.mustRestoreAll([open], off: 1), "with the lid open the built-in panel is a screen")
        XCTAssertFalse(DisplayOffFlow.mustRestoreAll([shutPanel], off: 0), "nothing is held off")
    }

    func testTheClosedLidPanelAsleepDoesNotBlockTheRestore() {
        var asleepPanel = shutPanel; asleepPanel.asleep = true; asleepPanel.active = false
        XCTAssertFalse(DisplayOffFlow.allAsleep([asleepPanel]), "a closed lid sleeps its panel: that is not the displays sleeping")
        XCTAssertTrue(DisplayOffFlow.mustRestoreAll([asleepPanel], off: 1))
        var a = main, b = dell
        a.asleep = true; b.asleep = true
        XCTAssertTrue(DisplayOffFlow.allAsleep([asleepPanel, a, b]), "real display sleep still counts")
        XCTAssertFalse(DisplayOffFlow.mustRestoreAll([asleepPanel, a, b], off: 1), "and still blocks the rule")
    }

    func testTheOnlyExternalScreenIsNotTurnedOffWithTheLidClosed() {
        let panel = shutPanel
        var onlyDell = dell; onlyDell.main = true
        let f = Fake([[panel, onlyDell]]); var list = DisplayOff.List()
        XCTAssertEqual(runTarget("B", f, list: &list), .refused(DisplayOffProblem.onlyScreen.text))
        XCTAssertTrue(f.calls.isEmpty); XCTAssertTrue(f.moves.isEmpty); XCTAssertTrue(list.isEmpty)
    }

    func testTheClosedLidPanelNeverTakesOverAsMain() {
        let panel = shutPanel
        var bigPanel = panel; bigPanel.width = 8000; bigPanel.height = 5000
        XCTAssertEqual(DisplayOffFlow.newMain(replacing: "A", in: [main, dell, bigPanel])?.uuid, "B")
        XCTAssertNil(DisplayOffFlow.newMain(replacing: "A", in: [main, bigPanel]))
        guard let why = DisplayOffFlow.check("A", in: [main, bigPanel], off: []) else { return XCTFail("the lid is shut: A is the last screen") }
        XCTAssertEqual(why, DisplayOffProblem.onlyScreen.text)
    }

    func testWithTheLidOpenTheBuiltInPanelMayTakeOverAsMain() {
        var panel = shutPanel; panel.lidShut = false
        XCTAssertEqual(DisplayOffFlow.newMain(replacing: "A", in: [main, panel])?.uuid, "L")
    }

    // MARK: turn-off that becomes a sleep

    func testTheOnlyScreenLeftSleepsInsteadOfBeingTurnedOff() {
        XCTAssertEqual(DisplayOffFlow.plan("B", in: [dell], off: []), .sleepScreens)
    }

    func testTheOnlyScreenBehindAClosedLidSleepsInsteadOfBeingTurnedOff() {
        let panel = ScreenState(id: 9, uuid: "L", name: "Built-in", builtIn: true, main: true, lidShut: true)
        XCTAssertEqual(DisplayOffFlow.plan("B", in: [panel, dell], off: []), .sleepScreens)
    }

    func testAScreenThatMayBeTurnedOffStillIs() {
        XCTAssertEqual(DisplayOffFlow.plan("B", in: [main, dell], off: []), .turnOff)
    }

    func testOtherRefusalsAreNotTurnedIntoASleep() {
        var panel = main; panel.builtIn = true
        XCTAssertEqual(DisplayOffFlow.plan("A", in: [panel, dell], off: []), .refused(DisplayOffProblem.builtIn.text))
        var mirrored = dell; mirrored.inMirrorSet = true
        guard case .refused = DisplayOffFlow.plan("B", in: [mirrored], off: []) else { return XCTFail("a mirror set is refused") }
        XCTAssertEqual(DisplayOffFlow.plan("B", in: [dell], off: ["B"]), .refused(DisplayOffProblem.alreadyOff.text))
        XCTAssertEqual(DisplayOffFlow.plan("Z", in: [dell], off: []), .refused(DisplayOffProblem.unknown.text))
    }

    func testNothingSleepsWhileTheDisplaysAlreadySleep() {
        var asleep = dell; asleep.asleep = true; asleep.active = false
        XCTAssertEqual(DisplayOffFlow.plan("B", in: [asleep], off: []), .refused(DisplayOffFlow.asleepText))
    }

    func testTheActionNamesTheSameDecisionAsTheProblem() {
        XCTAssertEqual(DisplayOff.action(target: "a", builtIn: false, active: ["a"], off: ["b"]), .sleepScreens)
        XCTAssertEqual(DisplayOff.action(target: "b", builtIn: false, active: ["a", "b"], off: []), .turnOff)
        XCTAssertEqual(DisplayOff.action(target: "a", builtIn: true, active: ["a"], off: []), .refused(.builtIn))
    }
}
