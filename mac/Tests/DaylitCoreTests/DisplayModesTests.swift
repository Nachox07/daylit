import XCTest
@testable import DaylitCore

final class DisplayModesTests: XCTestCase {
    func m(_ id: Int32, _ w: Int, _ h: Int, hi: Bool = false, _ hz: Double = 60, usable: Bool = true) -> DisplayMode {
        DisplayMode(id: id, width: w, height: h, pixelWidth: hi ? w * 2 : w, pixelHeight: hi ? h * 2 : h, refresh: hz, usable: usable)
    }

    /// An ultrawide like the real one: stretched 4:3 modes, a 533/534 pair, doubled modes, several rates.
    var wide: [DisplayMode] {
        [m(1, 3840, 1600, 144), m(2, 800, 600), m(3, 1024, 768, 144),
         m(4, 1280, 533, 144), m(5, 1280, 534, 144), m(6, 1920, 800, 144), m(7, 2560, 1066, 60),
         m(8, 1280, 533, hi: true, 144), m(9, 1280, 533, hi: true, 60), m(10, 1504, 627, hi: true, 144), m(11, 1920, 800, hi: true, 144)]
    }

    func testStopsAreSortedSmallestFirstAndKeepOnlyThePanelsShape() {
        let s = DisplayModes.stops(wide, hiDPI: false).map(\.width)
        XCTAssertEqual(s, [1280, 1920, 2560, 3840])
    }

    func testSizesOnePixelApartBecomeOneStop() {
        let s = DisplayModes.stops(wide, hiDPI: false).filter { $0.width == 1280 }
        XCTAssertEqual(s.count, 1)
    }

    func testSharpTextStopsListOnlyDoubleDensityModes() {
        XCTAssertEqual(DisplayModes.stops(wide, hiDPI: true).map(\.width), [1280, 1504, 1920])
    }

    func testEverySizeIsOfferedWhenTheShapeFilterWouldLeaveOneStop() {
        let few = [m(1, 1920, 1080), m(2, 1024, 768)]
        XCTAssertEqual(DisplayModes.stops(few, hiDPI: false).count, 2)
    }

    func testModesMacOSDoesNotAllowAreNeverOffered() {
        let modes = [m(1, 1920, 1080), m(2, 1280, 720, usable: false), m(3, 1600, 900)]
        XCTAssertEqual(DisplayModes.stops(modes, hiDPI: false).map(\.width), [1600, 1920])
    }

    func testSharpTextCanSwitchInBothDirectionsWithUsableModes() {
        XCTAssertTrue(DisplayModes.canSwitchDensity(wide, fromHiDPI: false))
        XCTAssertTrue(DisplayModes.canSwitchDensity(wide, fromHiDPI: true))
    }

    func testSharpTextCannotSwitchWithoutAUsableModeAtTheOtherDensity() {
        let standard = m(1, 1920, 1080)
        let sharp = m(2, 1280, 720, hi: true)
        XCTAssertFalse(DisplayModes.canSwitchDensity([standard], fromHiDPI: false))
        XCTAssertFalse(DisplayModes.canSwitchDensity([sharp], fromHiDPI: true))
        XCTAssertFalse(DisplayModes.canSwitchDensity([standard, m(3, 1280, 720, hi: true, usable: false)], fromHiDPI: false))
        XCTAssertFalse(DisplayModes.canSwitchDensity([sharp, m(4, 1920, 1080, usable: false)], fromHiDPI: true))
    }

    func testRatesAreListedOnceLowestFirstAndFiftyNinePointNineFourIsItsOwnRate() {
        let modes = [m(1, 1920, 1080, 60), m(2, 1920, 1080, 59.94), m(3, 1920, 1080, 144), m(4, 1920, 1080, 60), m(5, 1280, 720, 30)]
        let r = DisplayModes.rates(modes, size: DisplaySize(width: 1920, height: 1080), hiDPI: false)
        XCTAssertEqual(r, [59.94, 60, 144])
    }

    func testPickKeepsTheWantedRateWhenTheSizeHasIt() {
        let p = DisplayModes.pick(wide, size: DisplaySize(width: 1280, height: 533), hiDPI: true, refresh: 60)
        XCTAssertEqual(p?.id, 9)
    }

    func testPickTakesTheNearestRateWhenTheSizeLacksTheWantedOne() {
        let p = DisplayModes.pick(wide, size: DisplaySize(width: 1920, height: 800), hiDPI: false, refresh: 60)
        XCTAssertEqual(p?.id, 6)
    }

    func testPickWithNoRateTakesTheHighest() {
        XCTAssertEqual(DisplayModes.pick(wide, size: DisplaySize(width: 1280, height: 533), hiDPI: true, refresh: nil)?.id, 8)
    }

    func testPickBetweenTwoEquallyNearRatesTakesTheHigher() {
        let modes = [m(1, 1920, 1080, 60), m(2, 1920, 1080, 100)]
        XCTAssertEqual(DisplayModes.pick(modes, size: DisplaySize(width: 1920, height: 1080), hiDPI: false, refresh: 80)?.id, 2)
    }

    func testPickIsNilWhenTheSizeAndDensityDoNotExist() {
        XCTAssertNil(DisplayModes.pick(wide, size: DisplaySize(width: 3840, height: 1600), hiDPI: true, refresh: 60))
        XCTAssertNil(DisplayModes.pick(wide, size: DisplaySize(width: 1, height: 1), hiDPI: false, refresh: 60))
    }

    func testPickIgnoresANonFiniteRate() {
        XCTAssertNotNil(DisplayModes.pick(wide, size: DisplaySize(width: 1920, height: 800), hiDPI: false, refresh: .nan))
    }

    func testTheSliderStartsOnTheStopNearestTheCurrentSize() {
        let stops = DisplayModes.stops(wide, hiDPI: false)
        XCTAssertEqual(DisplayModes.nearestStop(stops, to: DisplaySize(width: 1900, height: 800)), 1)
        XCTAssertNil(DisplayModes.nearestStop([], to: DisplaySize(width: 1, height: 1)))
    }

    func testTheSameModeUnderTwoIdsIsTheSameMode() {
        XCTAssertTrue(m(1, 1920, 1080, 60).same(as: m(2, 1920, 1080, 60)))
        XCTAssertFalse(m(1, 1920, 1080, 59.94).same(as: m(2, 1920, 1080, 60)))
        XCTAssertFalse(m(1, 1920, 1080).same(as: m(1, 1920, 1080, hi: true)))
    }

    func testRateText() {
        XCTAssertEqual(DisplayModes.rateText(144), "144 Hz")
        XCTAssertEqual(DisplayModes.rateText(59.94), "59.94 Hz")
    }

    // MARK: the "Keep this?" countdown

    let good = DisplayMode(id: 1, width: 3840, height: 1600, pixelWidth: 3840, pixelHeight: 1600, refresh: 144)
    let other = DisplayMode(id: 2, width: 1920, height: 800, pixelWidth: 1920, pixelHeight: 800, refresh: 144)

    func testAChangeNobodyConfirmsGoesBackWhenTheTimeIsUp() {
        var s = ModeSession()
        s.applied(from: good, now: 100)
        XCTAssertNil(s.tick(now: 114.9))
        XCTAssertEqual(s.tick(now: 115), good)
        XCTAssertFalse(s.isTrying)
    }

    func testTheCountdownRoundsUpAndNeverGoesBelowZero() {
        var s = ModeSession()
        XCTAssertNil(s.secondsLeft(now: 0))
        s.applied(from: good, now: 100)
        XCTAssertEqual(s.secondsLeft(now: 100), 15)
        XCTAssertEqual(s.secondsLeft(now: 100.2), 15)
        XCTAssertEqual(s.secondsLeft(now: 114.5), 1)
        XCTAssertEqual(s.secondsLeft(now: 500), 0)
    }

    func testKeepingStopsTheCountdownAndNothingGoesBack() {
        var s = ModeSession()
        s.applied(from: good, now: 0)
        s.keep(now: 1)
        XCTAssertNil(s.tick(now: 1000))
        XCTAssertNil(s.secondsLeft(now: 1))
    }

    func testRevertGoesBackAtOnceAndIsNotRemembered() {
        var s = ModeSession()
        s.applied(from: good, now: 0)
        XCTAssertEqual(s.revert(), good)
        XCTAssertFalse(s.canUndo)
        XCTAssertNil(s.revert())
    }

    func testASecondChangeBeforeConfirmingStillRevertsToTheModeThatWorked() {
        var s = ModeSession()
        s.applied(from: good, now: 0)
        s.applied(from: other, now: 10)   // the display now shows the first, unconfirmed change
        XCTAssertEqual(s.secondsLeft(now: 10), 15)
        XCTAssertEqual(s.tick(now: 25), good)
    }

    func testUndoGoesBackThroughKeptChangesNewestFirst() {
        var s = ModeSession()
        s.applied(from: good, now: 0); s.keep(now: 1)
        s.applied(from: other, now: 0); s.keep(now: 1)
        XCTAssertEqual(s.undoTarget, other); s.undone()
        XCTAssertEqual(s.undoTarget, good); s.undone()
        XCTAssertNil(s.undoTarget)
    }

    func testUndoIsNotAvailableWhileAChangeWaitsForItsAnswer() {
        var s = ModeSession()
        s.applied(from: good, now: 0); s.keep(now: 1)
        s.applied(from: other, now: 0)
        XCTAssertFalse(s.canUndo)
        XCTAssertNil(s.undoTarget)
    }

    func testTheHistoryKeepsTheNewestTen() {
        var s = ModeSession()
        for i in 0..<15 {
            s.applied(from: DisplayMode(id: Int32(i), width: 100 + i, height: 100, pixelWidth: 100 + i, pixelHeight: 100, refresh: 60), now: 0)
            s.keep(now: 1)
        }
        XCTAssertEqual(s.history.count, 10)
        XCTAssertEqual(s.undoTarget?.width, 114)
    }

    func testKeepingWithNothingWaitingChangesNothing() {
        var s = ModeSession()
        s.keep(now: 1)
        XCTAssertFalse(s.canUndo)
    }

    func testAKeepAfterTheDeadlineIsRefusedAndTheRevertStillRuns() {
        var s = ModeSession()
        s.applied(from: good, now: 0)
        XCTAssertTrue(s.canKeep(now: 14.9))
        XCTAssertFalse(s.canKeep(now: 15))
        XCTAssertFalse(s.keep(now: 15))
        XCTAssertEqual(s.tick(now: 15), good)
        XCTAssertFalse(s.canUndo)
    }

    // MARK: unknown rate, duplicate modes, panel shape

    func testAnUnknownRateOfZeroIsNeverPickedAsTheSlowest() {
        let modes = [m(1, 1920, 1080, 0), m(2, 1920, 1080, 60)]
        let size = DisplaySize(width: 1920, height: 1080)
        XCTAssertEqual(DisplayModes.pick(modes, size: size, hiDPI: false, refresh: 0)?.id, 2)
        XCTAssertEqual(DisplayModes.rates(modes, size: size, hiDPI: false), [60])
        XCTAssertEqual(DisplayModes.rateText(0), "")
        XCTAssertFalse(m(1, 1920, 1080, 0).knownRefresh)
    }

    func testPuttingAModeBackNeedsTheExactMode() {
        let modes = [m(1, 1920, 1080, 60), m(2, 1920, 1080, 59.94), m(3, 1920, 1080, 60), m(4, 1280, 720, 60)]
        XCTAssertEqual(DisplayModes.exact(modes, m(9, 1920, 1080, 59.94))?.id, 2)
        XCTAssertEqual(DisplayModes.exact(modes, m(3, 1920, 1080, 60))?.id, 3)
        XCTAssertEqual(DisplayModes.exact(modes, m(9, 1920, 1080, 60))?.id, 1)
        XCTAssertNil(DisplayModes.exact(modes, m(9, 1920, 1080, 75)), "no closest rate")
        XCTAssertNil(DisplayModes.exact(modes, m(9, 800, 600, 60)))
    }

    func testAKnownRateIsNeverLostToAModeWithNoRate() {
        let modes = [m(1, 1920, 1080, 0), m(2, 1920, 1080, 144)]
        XCTAssertEqual(DisplayModes.pick(modes, size: DisplaySize(width: 1920, height: 1080), hiDPI: false, refresh: 10)?.id, 2)
        XCTAssertEqual(DisplayModes.pick(modes, size: DisplaySize(width: 1920, height: 1080), hiDPI: false, refresh: 144)?.id, 2)
    }

    func testAnOutlierLargestModeDoesNotDisableTheShapeFilter() {
        let tv = [m(1, 4096, 2160, 24), m(2, 3840, 2160, 60), m(3, 2560, 1440, 60), m(4, 1920, 1080, 60), m(5, 1280, 720, 60), m(6, 1024, 768, 60), m(7, 800, 600, 60)]
        XCTAssertEqual(DisplayModes.stops(tv, hiDPI: false).map(\.width), [1280, 1920, 2560, 3840])
    }

    // MARK: several displays and rollbacks

    func testATrialThatTimesOutBecomesAPendingRollbackUntilItIsApplied() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        XCTAssertEqual(t.tick(now: 14), [])
        XCTAssertEqual(t.tick(now: 15), ["A"])
        XCTAssertFalse(t.anyTrying)
        XCTAssertEqual(t.due(present: ["A"]), [ModeTrials.Restore(uuid: "A", mode: good)])
        XCTAssertEqual(t.due(present: ["A"]).count, 1, "a failed apply leaves it pending")
        XCTAssertTrue(t.needsTimer)
        t.restored("A")
        XCTAssertFalse(t.needsTimer)
    }

    func testARollbackWaitsForItsDisplayWithNoExpiry() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        _ = t.tick(now: 15)
        XCTAssertTrue(t.due(present: []).isEmpty)
        XCTAssertTrue(t.due(present: ["B"]).isEmpty, "another monitor never gets A's rollback")
        _ = t.tick(now: 100_000)
        XCTAssertEqual(t.due(present: ["A"]).count, 1)
    }

    func testGoBackQueuesTheRollbackAndKeepsNothingInHistory() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        t.revert("A")
        XCTAssertEqual(t.due(present: ["A"]).first?.mode, good)
        XCTAssertFalse(t.session("A").canUndo)
    }

    func testAMissingDisplayKeepsItsTrialAliveUntilTheDeadline() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        XCTAssertEqual(t.tick(now: 5), [])
        XCTAssertTrue(t.anyTrying)
    }

    func testANewChoiceOnTheDisplayDropsItsPendingRollback() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        t.revert("A")
        XCTAssertTrue(t.started("A", from: other, now: 5))
        XCTAssertTrue(t.due(present: ["A"]).isEmpty)
    }

    func testAPendingRollbackBlocksEveryOtherDisplay() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        t.revert("A")
        XCTAssertFalse(t.canChange("B"))
        XCTAssertFalse(t.started("B", from: other, now: 1))
        XCTAssertTrue(t.canChange("A"))
        t.restored("A")
        XCTAssertTrue(t.canChange("B"))
    }

    func testOnlyOneDisplayMayTryAChangeAtATime() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        XCTAssertFalse(t.canChange("B"))
        XCTAssertFalse(t.started("B", from: other, now: 1))
        t.keep("A", now: 1)
        XCTAssertTrue(t.canChange("B"))
    }

    func testASecondChangeOnADisplayAlreadyTryingIsRefusedSoTheOriginalStaysTheRollback() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        XCTAssertFalse(t.started("A", from: other, now: 5))
        _ = t.tick(now: 15)
        XCTAssertEqual(t.due(present: ["A"]).first?.mode, good)
    }

    func testEachDisplayHasItsOwnUndoHistory() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0); t.keep("A", now: 1)
        t.started("B", from: other, now: 2); t.keep("B", now: 3)
        XCTAssertEqual(t.undoTarget("A"), good)
        t.undone("A")
        XCTAssertNil(t.undoTarget("A"))
        XCTAssertEqual(t.undoTarget("B"), other)
    }

    func testUndoKeepsItsHistoryEntryUntilTheSwitchWorked() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0); t.keep("A", now: 1)
        XCTAssertEqual(t.undoTarget("A"), good)
        XCTAssertEqual(t.undoTarget("A"), good, "asking is not enough: a refused switch can be tried again")
        t.undone("A")
        XCTAssertNil(t.undoTarget("A"))
    }

    func testUndoWaitsWhileAnotherDisplayTriesAChange() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0); t.keep("A", now: 1)
        t.started("B", from: other, now: 2)
        XCTAssertNil(t.undoTarget("A"))
    }

    func testTwoTimedOutDisplaysEachKeepTheirOwnRollback() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        _ = t.tick(now: 15)
        t.restored("A")
        t.started("B", from: other, now: 16)
        _ = t.tick(now: 31)
        XCTAssertEqual(t.due(present: ["A", "B"]), [ModeTrials.Restore(uuid: "B", mode: other)])
    }

    func testANewTrialOverAPendingRollbackGoesBackToTheModeThatWorked() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        t.revert("A")                                   // rollback to `good` is queued, screen still shows another mode
        XCTAssertTrue(t.started("A", from: other, now: 5))   // `other` is only what the screen shows now
        _ = t.tick(now: 20)
        XCTAssertEqual(t.due(present: ["A"]).first?.mode, good)
    }

    func testARollbackForAnAbsentDisplayIsDroppedSoItNeverBlocksTheOthers() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        _ = t.tick(now: 15)
        XCTAssertFalse(t.canChange("B"))
        XCTAssertEqual(t.dropAbsent(present: ["B"]), ["A"])
        XCTAssertTrue(t.canChange("B"))
        XCTAssertFalse(t.needsTimer)
        XCTAssertTrue(t.dropAbsent(present: ["B"]).isEmpty)
    }

    func testAPresentDisplaysRollbackIsNotDropped() {
        var t = ModeTrials()
        t.started("A", from: good, now: 0)
        t.revert("A")
        XCTAssertTrue(t.dropAbsent(present: ["A"]).isEmpty)
        XCTAssertFalse(t.canChange("B"))
    }
}
