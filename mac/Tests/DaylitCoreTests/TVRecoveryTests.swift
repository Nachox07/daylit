import XCTest
@testable import DaylitCore

final class TVRecoveryTests: XCTestCase {
    func testFailedRestoreSurvivesRestart() throws {
        var recovery = TV.BrightnessRecovery()
        recovery.save("one", level: .init(value: 70, hardware: .native))
        recovery.save("two", level: .init(value: 50, hardware: .ddc, picture: 1))
        recovery.save("three", level: .init(value: 80, hardware: .ddc, picture: 1))
        var written: [String: Int] = [:]
        func write(_ monitor: String, _ level: Int) -> Bool {
            guard monitor != "two" else { return false }
            written[monitor] = level
            return true
        }
        for monitor in ["one", "two"] {   // three is disconnected
            let succeeded = try write(monitor, XCTUnwrap(recovery.levels[monitor]).value)
            recovery.didRestore(monitor, succeeded: succeeded)
        }
        XCTAssertEqual(written, ["one": 70])
        XCTAssertEqual(recovery.levels.mapValues(\.value), ["two": 50, "three": 80])

        let data = try PropertyListEncoder().encode(recovery)
        var afterRestart = try PropertyListDecoder().decode(TV.BrightnessRecovery.self, from: data)
        XCTAssertEqual(afterRestart, recovery)
        XCTAssertEqual(afterRestart.levels["two"]?.hardware, .ddc)
        afterRestart.didRestore("two", succeeded: true)
        XCTAssertEqual(afterRestart.levels.mapValues(\.value), ["three": 80])
        afterRestart.didRestore("three", succeeded: true)
        XCTAssertTrue(afterRestart.levels.isEmpty)
    }

    func testNewSessionKeepsPendingLevelsAndSavesNewMonitors() {
        var recovery = TV.BrightnessRecovery(levels: ["pending": 85, "absent": 60])
        recovery.save("pending", level: .init(value: 0, hardware: .ddc))
        recovery.save("new", level: .init(value: 75, hardware: .ddc))
        XCTAssertEqual(recovery.levels.mapValues(\.value), ["pending": 85, "absent": 60, "new": 75])
        XCTAssertNil(recovery.levels["pending"]?.hardware, "Older records use the slider scale")
    }

    func testDimmingBaselineNeedsAReadingOrAConfirmedWriteOnlyLevel() {
        XCTAssertNil(TV.brightnessBeforeDimming(reading: nil, state: .unknown, applied: nil))
        XCTAssertNil(TV.brightnessBeforeDimming(reading: nil, state: .readable, applied: 50))
        XCTAssertNil(TV.brightnessBeforeDimming(reading: nil, state: .writeOnly, applied: nil))
        XCTAssertEqual(TV.brightnessBeforeDimming(reading: nil, state: .writeOnly, applied: 85), 85)
        XCTAssertEqual(TV.brightnessBeforeDimming(reading: 72, state: .writeOnly, applied: 85), 72)
    }

    func testSuccessfulDDCRestoreGivesAWriteOnlyMonitorItsNextBaseline() {
        let state = ReadState.unknown.afterUserWrite(ok: true)
        let applied = ReadState.appliedAfter(ok: true, sent: 75, applied: nil)
        XCTAssertEqual(state, .writeOnly)
        XCTAssertEqual(TV.brightnessBeforeDimming(reading: nil, state: state, applied: applied), 75)
    }

    func testDDCRestoreKeepsItsHardwareTargetWhenSoftwareDimmingTakesOver() throws {
        var recovery = TV.BrightnessRecovery()
        recovery.save("monitor", level: .init(value: 61, hardware: .ddc, picture: 1))
        let saved = try XCTUnwrap(recovery.levels["monitor"])
        let target = try XCTUnwrap(saved.restoreTarget(legacyHardware: nil, dimBelow: 0))
        XCTAssertEqual(target.via, .ddc)
        XCTAssertEqual(target.value, 61)
        recovery.didRestore("monitor", succeeded: false)
        XCTAssertEqual(recovery.levels["monitor"], saved)
        recovery.didRestore("monitor", succeeded: true)
        XCTAssertNil(recovery.levels["monitor"])
    }

    func testRestoreSelectsTheOriginalSizeDensityAndRefresh() {
        let original = DisplayMode(id: 1, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refresh: 144)
        let sameMode = DisplayMode(id: 2, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refresh: 144)
        let tvMode = DisplayMode(id: 3, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refresh: 60)
        let lowDensity = DisplayMode(id: 4, width: 2560, height: 1440, pixelWidth: 2560, pixelHeight: 1440, refresh: 144)
        let lowRate = DisplayMode(id: 5, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, refresh: 60)
        let back = DisplayLayout(name: "", displays: [
            LayoutDisplay(uuid: "monitor", name: "Monitor", x: 0, y: 0, main: true, mode: original)
        ])
        var current = back
        current.displays[0].mode = tvMode
        let near = [tvMode, lowDensity, lowRate]
        let missing = [LiveDisplay(uuid: "monitor", modes: near)]
        XCTAssertEqual(TV.restoreLayout(back, present: missing, current: current), .pending([]))

        let available = [LiveDisplay(uuid: "monitor", modes: near + [sameMode])]
        guard case .pending(let steps) = TV.restoreLayout(back, present: available, current: current) else {
            return XCTFail("The original mode has not been applied yet")
        }
        XCTAssertEqual(steps.map(\.setMode), [sameMode])
        current.displays[0].mode = sameMode
        XCTAssertEqual(TV.restoreLayout(back, present: available, current: current), .restored)
    }
}
