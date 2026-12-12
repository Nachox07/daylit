import XCTest
@testable import DaylitCore

final class VirtualScreenTests: XCTestCase {
    private func spec(_ w: Int, _ h: Int, hiDPI: Bool = false, refresh: Double = 60) -> VirtualScreen.Spec {
        VirtualScreen.Spec(width: w, height: h, refresh: refresh, hiDPI: hiDPI)
    }

    func testAcceptsCommonSizes() {
        XCTAssertNil(VirtualScreen.problem(spec(1920, 1080)))
        XCTAssertNil(VirtualScreen.problem(spec(3840, 2160, hiDPI: true)))
        XCTAssertNil(VirtualScreen.problem(spec(7680, 4320)))
        XCTAssertNil(VirtualScreen.problem(spec(1024, 768, refresh: 24)))
    }

    func testRefusesTooSmallAndTooBigScreens() {
        XCTAssertNotNil(VirtualScreen.problem(spec(100, 100)))
        XCTAssertNotNil(VirtualScreen.problem(spec(1920, 100)))
        XCTAssertNotNil(VirtualScreen.problem(spec(7681, 1080)))
        XCTAssertNotNil(VirtualScreen.problem(spec(1920, 4321)))
    }

    func testHiDPIDoublesThePixelsAgainstTheLimit() {
        XCTAssertNotNil(VirtualScreen.problem(spec(7680, 4320, hiDPI: true)))
        XCTAssertNotNil(VirtualScreen.problem(spec(3841, 2160, hiDPI: true)))
        XCTAssertTrue(VirtualScreen.problem(spec(7680, 4320, hiDPI: true))!.contains("3840x2160"))
    }

    func testRefusesAnOutOfRangeOrNonFiniteRefreshRate() {
        XCTAssertNotNil(VirtualScreen.problem(spec(1920, 1080, refresh: 10)))
        XCTAssertNotNil(VirtualScreen.problem(spec(1920, 1080, refresh: 500)))
        XCTAssertNotNil(VirtualScreen.problem(spec(1920, 1080, refresh: .nan)))
        XCTAssertNotNil(VirtualScreen.problem(spec(1920, 1080, refresh: .infinity)))
    }

    func testModeListStartsAtTwoThirdsThenFullSize() {
        XCTAssertEqual(VirtualScreen.modeList(width: 1920, height: 1080),
                       [VirtualScreen.Size(width: 1280, height: 720), VirtualScreen.Size(width: 1920, height: 1080)])
        XCTAssertEqual(VirtualScreen.modeList(width: 1001, height: 601).last, VirtualScreen.Size(width: 1001, height: 601))
        XCTAssertEqual(VirtualScreen.modeList(width: 1001, height: 601).first, VirtualScreen.Size(width: 667, height: 400))
    }

    func testTVModeUsesTheSameDescriptionAndModeCheck() {
        XCTAssertEqual(TV.Mode.tv, VirtualScreen.Spec(width: 1920, height: 1080, refresh: 60, hiDPI: true))
        XCTAssertTrue(TV.modeIsRight(width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 0, want: .tv))
        XCTAssertFalse(TV.modeIsRight(width: 1280, height: 720, pixelWidth: 2560, pixelHeight: 1440, refresh: 60, want: .tv))
    }

    func testModeCheckNeedsTheRightPixelsAndAcceptsAnUnreportedRate() {
        let want = spec(2560, 1440)
        XCTAssertTrue(VirtualScreen.modeIsRight(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refresh: 0, want: want))
        XCTAssertTrue(VirtualScreen.modeIsRight(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refresh: 59.94, want: want))
        XCTAssertFalse(VirtualScreen.modeIsRight(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refresh: 60, want: want))
        XCTAssertFalse(VirtualScreen.modeIsRight(width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refresh: 30, want: want))
    }

    func testParsesSizesInSeveralSpellings() {
        XCTAssertEqual(VirtualScreen.parseSize("1920x1080"), VirtualScreen.Size(width: 1920, height: 1080))
        XCTAssertEqual(VirtualScreen.parseSize("1920X1080"), VirtualScreen.Size(width: 1920, height: 1080))
        XCTAssertEqual(VirtualScreen.parseSize("1920×1080"), VirtualScreen.Size(width: 1920, height: 1080))
        XCTAssertNil(VirtualScreen.parseSize("1920"))
        XCTAssertNil(VirtualScreen.parseSize("1920x"))
        XCTAssertNil(VirtualScreen.parseSize("0x1080"))
        XCTAssertNil(VirtualScreen.parseSize("axb"))
        XCTAssertNil(VirtualScreen.parseSize("1x2x3"))
    }

    func testNamesStartAtOneAndReuseTheLowestFreeNumber() {
        XCTAssertEqual(VirtualScreen.nextNumber(used: []), 1)
        XCTAssertEqual(VirtualScreen.nextNumber(used: [1, 2]), 3)
        XCTAssertEqual(VirtualScreen.nextNumber(used: [2, 3]), 1)
        XCTAssertEqual(VirtualScreen.name(number: 2), "Daylit Screen 2")
    }

    func testEachScreenGetsItsOwnSerialApartFromTVMode() {
        XCTAssertNotEqual(VirtualScreen.serial(number: 1), VirtualScreen.serial(number: 2))
        XCTAssertNotEqual(VirtualScreen.serial(number: 1), 1)
    }

    func testPicksTheNextSerialNoLeftoverScreenHolds() {
        XCTAssertEqual(VirtualScreen.freeSerial(preferred: 101, used: []), 101)
        XCTAssertEqual(VirtualScreen.freeSerial(preferred: 101, used: [101, 102]), 103)
        XCTAssertEqual(VirtualScreen.freeSerial(preferred: 101, used: [102]), 101)
        XCTAssertEqual(VirtualScreen.freeSerial(preferred: 1, used: [1]), 2)
    }

    private func display(builtIn: Bool = false, vendor: UInt32 = 0x10ac, model: UInt32 = 0, daylit: Bool = false) -> VirtualScreen.DisplayInfo {
        VirtualScreen.DisplayInfo(isBuiltIn: builtIn, vendor: vendor, model: model, isDaylitScreen: daylit)
    }

    func testAMonitorWithAVendorCountsAsPhysical() {
        XCTAssertTrue(VirtualScreen.hasPhysicalDisplay([display()]))
        XCTAssertTrue(VirtualScreen.hasPhysicalDisplay([display(daylit: true), display(vendor: 0x10ac)]))
    }

    func testTheBuiltInPanelCountsAsPhysicalWhateverItsVendor() {
        XCTAssertTrue(VirtualScreen.hasPhysicalDisplay([display(builtIn: true, vendor: 0)]))
    }

    func testOnlyDaylitScreensMeansNoMonitor() {
        XCTAssertFalse(VirtualScreen.hasPhysicalDisplay([display(vendor: 0x4459, daylit: true), display(vendor: 0x4459, daylit: true)]))
        XCTAssertFalse(VirtualScreen.hasPhysicalDisplay([display(builtIn: true, daylit: true)]))
    }

    func testDisplaysWithNoVendorAreNotPhysical() {
        XCTAssertFalse(VirtualScreen.hasPhysicalDisplay([display(vendor: 0)]))
        XCTAssertFalse(VirtualScreen.hasPhysicalDisplay([display(vendor: 0xFFFF_FFFF)]))
        XCTAssertFalse(VirtualScreen.hasPhysicalDisplay([]))
    }

    func testTheHeadlessPlaceholderDoesNotCountAsAMonitor() {
        let placeholder = display(vendor: 0x756E_6B6E, model: 0x7669_7274)
        XCTAssertFalse(VirtualScreen.hasPhysicalDisplay([placeholder]))
        XCTAssertTrue(VirtualScreen.hasPhysicalDisplay([placeholder, display()]))
        XCTAssertTrue(VirtualScreen.hasPhysicalDisplay([display(vendor: placeholder.vendor)]))
        XCTAssertTrue(VirtualScreen.hasPhysicalDisplay([display(model: placeholder.model)]))
    }

    func testForceIsParsedAndTravelsInTheRequest() {
        XCTAssertEqual(try? VirtualScreen.parse(["add", "1920x1080", "--force"]).get(), .add(spec(1920, 1080), force: true))
        XCTAssertEqual(try? VirtualScreen.parse(["add", "1920x1080"]).get(), .add(spec(1920, 1080), force: false))
        let r = VirtualScreen.Request(id: "abc", action: .add(spec(1920, 1080), force: true))
        XCTAssertEqual(VirtualScreen.Request(r.userInfo), r)
        let plain = VirtualScreen.Request(id: "abc", action: .add(spec(1920, 1080)))
        XCTAssertEqual(VirtualScreen.Request(plain.userInfo), plain)
    }

    func testTheNoMonitorWarningSaysWhatMayHappen() {
        XCTAssertTrue(VirtualScreen.noMonitorWarning.contains("No monitor is plugged in"))
        XCTAssertTrue(VirtualScreen.noMonitorWarning.contains("restart"))
    }

    func testPhysicalSizeFollowsThePointSize() {
        let a = VirtualScreen.millimeters(width: 1920, height: 1080), b = VirtualScreen.millimeters(width: 3840, height: 2160)
        XCTAssertEqual(b.width, a.width * 2, accuracy: 0.001)
        XCTAssertEqual(a.width / a.height, 1920.0 / 1080.0, accuracy: 0.001)
    }

    func testCaptureKeepsSmallScreensAndShrinksBigOnesKeepingTheAspect() {
        XCTAssertEqual(VirtualScreen.captureSize(sourceWidth: 1920, sourceHeight: 1080), VirtualScreen.Size(width: 1920, height: 1080))
        XCTAssertEqual(VirtualScreen.captureSize(sourceWidth: 5120, sourceHeight: 2880), VirtualScreen.Size(width: 2560, height: 1440))
        XCTAssertEqual(VirtualScreen.captureSize(sourceWidth: 0, sourceHeight: 0), VirtualScreen.Size(width: 2, height: 2))
        let odd = VirtualScreen.captureSize(sourceWidth: 3001, sourceHeight: 1999)
        XCTAssertEqual(odd.width % 2, 0); XCTAssertEqual(odd.height % 2, 0)
    }

    // MARK: command line

    func testParsesAddWithOptions() {
        XCTAssertEqual(try? VirtualScreen.parse(["add", "1920x1080"]).get(), .add(spec(1920, 1080)))
        XCTAssertEqual(try? VirtualScreen.parse(["add", "2560x1440", "--hidpi", "--refresh", "120"]).get(), .add(spec(2560, 1440, hiDPI: true, refresh: 120)))
        XCTAssertEqual(try? VirtualScreen.parse(["ADD", "1280x720", "--HiDPI"]).get(), .add(spec(1280, 720, hiDPI: true)))
    }

    func testParsesListAndRemove() {
        XCTAssertEqual(try? VirtualScreen.parse(["list"]).get(), .list)
        XCTAssertEqual(try? VirtualScreen.parse(["remove", "2"]).get(), .remove(2))
    }

    func testRejectsBadCommandLines() {
        for args in [[], ["bogus"], ["add"], ["add", "big"], ["add", "1920x1080", "--refresh"], ["add", "1920x1080", "--refresh", "fast"],
                     ["add", "1920x1080", "--wide"], ["list", "extra"], ["remove"], ["remove", "x"], ["remove", "0"], ["remove", "1", "2"]] {
            if case .success = VirtualScreen.parse(args) { XCTFail("accepted \(args)") }
        }
    }

    func testAddOnTheCommandLineRefusesASizeThatIsNotAllowed() {
        if case .success = VirtualScreen.parse(["add", "8000x4000"]) { XCTFail("accepted a size over the limit") }
        if case .success = VirtualScreen.parse(["add", "3840x2160", "--hidpi", "--refresh", "60", "--refresh", "1"]) { XCTFail("accepted a bad refresh rate") }
    }

    func testRequestsSurviveTheNotificationRoundTrip() {
        for action in [VirtualScreen.Action.list, .remove(3), .add(spec(2560, 1440, hiDPI: true, refresh: 144))] {
            let r = VirtualScreen.Request(id: "abc", action: action)
            XCTAssertEqual(VirtualScreen.Request(r.userInfo), r)
        }
    }

    func testRequestsFromOutsideAreChecked() {
        XCTAssertNil(VirtualScreen.Request([:]))
        XCTAssertNil(VirtualScreen.Request(["id": "", "action": "list"]))
        XCTAssertNil(VirtualScreen.Request(["id": String(repeating: "x", count: 65), "action": "list"]))
        XCTAssertNil(VirtualScreen.Request(["id": "a", "action": "explode"]))
        XCTAssertNil(VirtualScreen.Request(["id": "a", "action": "remove", "number": "-1"]))
        XCTAssertNil(VirtualScreen.Request(["id": "a", "action": "add", "width": "1920"]))
        XCTAssertNil(VirtualScreen.Request(["id": "a", "action": "add", "width": "x", "height": "1", "refresh": "60", "hidpi": "0"]))
    }
}
