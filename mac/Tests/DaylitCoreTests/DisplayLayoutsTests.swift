import XCTest
@testable import DaylitCore

final class DisplayLayoutsTests: XCTestCase {
    func mode(_ id: Int32, _ w: Int, _ h: Int, _ hz: Double = 60) -> DisplayMode {
        DisplayMode(id: id, width: w, height: h, pixelWidth: w, pixelHeight: h, refresh: hz)
    }
    let fhd = DisplayMode(id: 1, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refresh: 60)
    let qhd = DisplayMode(id: 2, width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refresh: 60)

    func d(_ uuid: String, x: Int = 0, y: Int = 0, main: Bool = false, mirrorOf: String? = nil, _ m: DisplayMode? = nil) -> LayoutDisplay {
        LayoutDisplay(uuid: uuid, name: "Screen \(uuid)", x: x, y: y, main: main, mirrorOf: mirrorOf, mode: m ?? fhd)
    }
    /// Main A, B to its right.
    var two: DisplayLayout { DisplayLayout(name: "desk", displays: [d("A", main: true), d("B", x: 1920)]) }
    let hd = DisplayMode(id: 3, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refresh: 60)
    func live(_ uuids: String...) -> [LiveDisplay] { uuids.map { LiveDisplay(uuid: $0, modes: [fhd, qhd, hd]) } }
    func problem(_ r: Result<[LayoutStep], LayoutProblem>) -> LayoutProblem? { if case .failure(let p) = r { return p }; return nil }
    func steps(_ r: Result<[LayoutStep], LayoutProblem>) -> [LayoutStep] { if case .success(let s) = r { return s }; XCTFail("expected a plan: \(r)"); return [] }

    // MARK: planning

    func testALayoutWithEverythingPresentBecomesAStepPerDisplayWhenNothingIsKnownAboutTheCurrentState() {
        let s = steps(DisplayLayouts.plan(two, present: live("A", "B"), current: nil))
        XCTAssertEqual(s.map(\.uuid), ["A", "B"])
        XCTAssertTrue(s.allSatisfy { $0.setMode != nil && $0.place })
    }

    func testOnlyWhatDiffersFromTheCurrentArrangementBecomesAStep() {
        var now = two
        now.displays[1].x = 2560   // B sits elsewhere now
        let s = steps(DisplayLayouts.plan(two, present: live("A", "B"), current: now))
        XCTAssertEqual(s, [LayoutStep(uuid: "B", setMode: nil, place: true, mirrorOf: nil, x: 1920, y: 0)])
    }

    func testAChangedModeIsPlannedWithTheModeMacOSListsNotTheSavedOne() {
        var want = two
        want.displays[0].mode = DisplayMode(id: 99, width: 1280, height: 720, pixelWidth: 1280, pixelHeight: 720, refresh: 60)   // another id for the same mode
        let s = steps(DisplayLayouts.plan(want, present: live("A", "B"), current: two))
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].setMode?.id, 3)
        XCTAssertFalse(s[0].place)
    }

    func testALayoutNeedingADisplayThatIsNotConnectedIsRefusedByName() {
        let r = DisplayLayouts.plan(two, present: live("A"), current: nil)
        XCTAssertEqual(problem(r), .missing(["Screen B"]))
        XCTAssertTrue(problem(r)!.text.contains("Screen B"))
    }

    func testAConnectedDisplayTheLayoutDoesNotKnowRefusesTheLayout() {
        XCTAssertEqual(problem(DisplayLayouts.plan(two, present: live("A", "B", "C"), current: nil)), .extra(1))
    }

    func testAModeMacOSNoLongerListsRefusesTheWholeLayout() {
        var want = two
        want.displays[1].mode = mode(7, 3840, 2160, 144)
        XCTAssertEqual(problem(DisplayLayouts.plan(want, present: live("A", "B"), current: nil)), .modeUnavailable("Screen B", "3840x2160 144 Hz"))
    }

    func testAModeThatIsListedButNotUsableForTheDesktopIsRefused() {
        let unusable = DisplayMode(id: 5, width: 1920, height: 1080, pixelWidth: 1920, pixelHeight: 1080, refresh: 60, usable: false)
        let present = [LiveDisplay(uuid: "A", modes: [fhd]), LiveDisplay(uuid: "B", modes: [unusable])]
        XCTAssertNotNil(problem(DisplayLayouts.plan(two, present: present, current: nil)))
    }

    func testANearRefreshRateIsNotAnExactMode() {
        var want = two
        want.displays[0].mode = mode(1, 1920, 1080, 59.94)
        XCTAssertNotNil(problem(DisplayLayouts.plan(want, present: live("A", "B"), current: nil)))
    }

    func testTheMainDisplayMustBeExactlyOneAtTheOrigin() {
        var none = two; none.displays[0].main = false
        XCTAssertNotNil(problem(DisplayLayouts.plan(none, present: live("A", "B"), current: nil)))
        var two2 = two; two2.displays[1].main = true
        XCTAssertEqual(problem(DisplayLayouts.plan(two2, present: live("A", "B"), current: nil)), .unreadable)
        var off = two; off.displays[0].x = 10
        XCTAssertEqual(problem(DisplayLayouts.plan(off, present: live("A", "B"), current: nil)), .badMain("Screen A"))
    }

    func testAMirrorMustPointAtAnotherNonMirroredDisplayOfTheLayout() {
        for bad in [d("B", mirrorOf: "B"), d("B", mirrorOf: "Z"), d("B", mirrorOf: "C")] {
            let l = DisplayLayout(name: "x", displays: [d("A", main: true), bad, d("C", mirrorOf: "A")])
            XCTAssertNotNil(problem(DisplayLayouts.plan(l, present: live("A", "B", "C"), current: nil)), "\(bad)")
        }
    }

    func testAMirroredDisplayNeedsNeitherAPositionNorAListedMode() {
        let l = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", mirrorOf: "A", mode(8, 640, 480, 30))])
        let s = steps(DisplayLayouts.plan(l, present: live("A", "B"), current: nil))
        XCTAssertEqual(s.last, LayoutStep(uuid: "B", setMode: nil, place: true, mirrorOf: "A", x: 0, y: 0))
    }

    func testScreensThatWouldOverlapRefuseTheLayout() {
        let l = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", x: 1000)])
        XCTAssertEqual(problem(DisplayLayouts.plan(l, present: live("A", "B"), current: nil)), .overlap("Screen A", "Screen B"))
    }

    func testScreensThatOnlyTouchDoNotOverlap() {
        let l = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", x: 1920), d("C", y: 1080)])
        XCTAssertNil(problem(DisplayLayouts.plan(l, present: live("A", "B", "C"), current: nil)))
    }

    func testDamagedLayoutsAreRefused() {
        XCTAssertEqual(problem(DisplayLayouts.plan(DisplayLayout(name: "x", displays: []), present: [], current: nil)), .empty)
        let dup = DisplayLayout(name: "x", displays: [d("A", main: true), d("A", x: 1920)])
        XCTAssertEqual(problem(DisplayLayouts.plan(dup, present: live("A"), current: nil)), .unreadable)
        let far = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", x: 9_999_999)])
        XCTAssertEqual(problem(DisplayLayouts.plan(far, present: live("A", "B"), current: nil)), .unreadable)
    }

    func testALayoutThatAlreadyIsTheCurrentArrangementIsTheSame() {
        XCTAssertTrue(DisplayLayouts.isSame(two, as: two))
        var other = two; other.displays[1].x = 2000
        XCTAssertFalse(DisplayLayouts.isSame(two, as: other))
        var mirrored = two; mirrored.displays[1].mirrorOf = "A"
        XCTAssertFalse(DisplayLayouts.isSame(two, as: mirrored))
        var otherMain = two; otherMain.displays[0].main = false; otherMain.displays[1].main = true
        XCTAssertFalse(DisplayLayouts.isSame(two, as: otherMain))
    }

    // MARK: the saved list

    func testNamesAreTrimmedCollapsedAndCut() {
        XCTAssertEqual(DisplayLayouts.cleanName("  Desk \n  setup "), "Desk setup")
        XCTAssertNil(DisplayLayouts.cleanName("   "))
        XCTAssertEqual(DisplayLayouts.cleanName(String(repeating: "x", count: 100))?.count, DisplayLayouts.maxNameLength)
    }

    func testSavingUnderAnExistingNameReplacesItInPlaceIgnoringCase() {
        let a = DisplayLayout(name: "Desk", displays: two.displays), b = DisplayLayout(name: "Couch", displays: two.displays)
        var changed = a; changed.displays[1].x = 2000; changed.name = "desk"
        let list = DisplayLayouts.saving(changed, into: [a, b])
        XCTAssertEqual(list?.map(\.name), ["desk", "Couch"])
        XCTAssertEqual(list?[0].displays[1].x, 2000)
    }

    func testTheListHoldsAtMostTwentyLayouts() {
        let full = (0..<DisplayLayouts.maxLayouts).map { DisplayLayout(name: "L\($0)", displays: two.displays) }
        XCTAssertNil(DisplayLayouts.saving(DisplayLayout(name: "new", displays: two.displays), into: full))
        XCTAssertNotNil(DisplayLayouts.saving(DisplayLayout(name: "l3", displays: two.displays), into: full))
    }

    func testDeletingRemovesOnlyTheNamedLayout() {
        let list = [DisplayLayout(name: "Desk", displays: two.displays), DisplayLayout(name: "Couch", displays: two.displays)]
        XCTAssertEqual(DisplayLayouts.removing("desk", from: list).map(\.name), ["Couch"])
    }

    func testLayoutsSurviveSavingAndReading() {
        let data = DisplayLayouts.encode([two])!
        XCTAssertEqual(DisplayLayouts.decode(data), [two])
    }

    func testUnreadableDataIsNilAndBadEntriesAreDropped() {
        XCTAssertNil(DisplayLayouts.decode(Data("nope".utf8)))
        let list = [two, DisplayLayout(name: "  ", displays: two.displays), DisplayLayout(name: "empty", displays: []), DisplayLayout(name: "DESK", displays: two.displays)]
        XCTAssertEqual(DisplayLayouts.decode(DisplayLayouts.encode(list)!)?.map(\.name), ["desk"])
    }

    // MARK: turning a display off

    func testASecondaryDisplayIsTurnedOffByMirroringItIntoTheMainDisplay() {
        XCTAssertEqual(TurnOff.target(of: "B", in: two), .success("A"))
    }

    func testTheMainDisplayCannotBeTurnedOff() {
        XCTAssertEqual(TurnOff.target(of: "A", in: two), .failure(.isMain))
    }

    func testTheLastActiveDisplayCannotBeTurnedOff() {
        let one = DisplayLayout(name: "x", displays: [d("A", main: true)])
        XCTAssertEqual(TurnOff.target(of: "A", in: one), .failure(.onlyScreen))
        let mirrored = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", mirrorOf: "A")])
        XCTAssertEqual(TurnOff.target(of: "A", in: mirrored), .failure(.isMirrored))
    }

    func testADisplayThatIsAlreadyMirroringOrUnknownCannotBeTurnedOff() {
        let mirrored = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", mirrorOf: "A")])
        XCTAssertEqual(TurnOff.target(of: "B", in: mirrored), .failure(.alreadyOff))
        XCTAssertEqual(TurnOff.target(of: "Z", in: two), .failure(.unknown))
    }

    func testADisplayOthersMirrorCannotBeTurnedOff() {
        let l = DisplayLayout(name: "x", displays: [d("A", main: true), d("B", x: 1920), d("C", mirrorOf: "B")])
        XCTAssertEqual(TurnOff.target(of: "B", in: l), .failure(.isMirrored))
    }

    func testTurnedOffDisplaysAreForgottenOnceTheyAreGoneOrNoLongerMirror() {
        var t = TurnedOff()
        t.turnedOff(two.displays[1])
        XCTAssertTrue(t.contains("B"))
        var mirrored = two; mirrored.displays[1].mirrorOf = "A"
        XCTAssertEqual(t.reconcile(with: mirrored), [])
        XCTAssertTrue(t.contains("B"))
        XCTAssertEqual(t.reconcile(with: two), ["B"])   // back on, changed elsewhere
        XCTAssertTrue(t.isEmpty)
        t.turnedOff(two.displays[1])
        XCTAssertEqual(t.reconcile(with: DisplayLayout(name: "x", displays: [two.displays[0]])), ["B"])   // unplugged
    }

    func testTurnedOffRemembersWhereTheDisplayWas() {
        var t = TurnedOff()
        t.turnedOff(two.displays[1])
        XCTAssertEqual(t.places["B"], TurnedOff.Place(name: "Screen B", x: 1920, y: 0))
        t.turnedOn("B")
        XCTAssertNil(t.places["B"])
    }

    // MARK: the trial

    func testALayoutTrialGoesBackToTheArrangementFromBeforeWhenTimeRunsOut() {
        var t = LayoutTrial()
        var before = two; before.displays[1].x = 2000
        XCTAssertTrue(t.started(name: "desk", applied: two, previous: before, now: 100))
        XCTAssertEqual(t.secondsLeft(now: 100.2), 15)
        XCTAssertFalse(t.tick(now: 110))
        XCTAssertTrue(t.tick(now: 115))
        XCTAssertEqual(t.pending, before)
        XCTAssertFalse(t.isTrying)
        XCTAssertTrue(t.needsTimer)
        t.restored()
        XCTAssertFalse(t.needsTimer)
    }

    func testKeepingInTimeReturnsTheLayoutToSaveAndLateKeepIsRefused() {
        var t = LayoutTrial()
        t.started(name: "desk", applied: two, previous: two, now: 0)
        XCTAssertNil(t.keep(now: 15))
        XCTAssertEqual(t.keep(now: 14), two)
        XCTAssertFalse(t.needsTimer)
    }

    func testGoBackQueuesTheRollbackAndAnotherTrialWaitsForIt() {
        var t = LayoutTrial()
        var before = two; before.displays[1].x = 2000
        t.started(name: "desk", applied: two, previous: before, now: 0)
        XCTAssertFalse(t.started(name: "again", applied: two, previous: two, now: 1))   // one at a time
        t.revert()
        XCTAssertEqual(t.pending, before)
        XCTAssertFalse(t.started(name: "again", applied: two, previous: two, now: 2))   // the rollback is not applied yet
        t.restored()
        XCTAssertTrue(t.started(name: "again", applied: two, previous: two, now: 3))
    }
}
