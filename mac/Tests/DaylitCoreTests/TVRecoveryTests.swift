import XCTest
@testable import DaylitCore

final class TVRecoveryTests: XCTestCase {
    func testFailedRestoreSurvivesRestart() throws {
        var recovery = TV.BrightnessRecovery(levels: ["one": 70, "two": 50, "three": 80])
        var written: [String: Int] = [:]
        func write(_ monitor: String, _ level: Int) -> Bool {
            guard monitor != "two" else { return false }
            written[monitor] = level
            return true
        }
        for monitor in ["one", "two"] {   // three is disconnected
            let succeeded = try write(monitor, XCTUnwrap(recovery.levels[monitor]))
            recovery.didRestore(monitor, succeeded: succeeded)
        }
        XCTAssertEqual(written, ["one": 70])
        XCTAssertEqual(recovery.levels, ["two": 50, "three": 80])

        var afterRestart = TV.BrightnessRecovery(levels: recovery.levels)
        afterRestart.didRestore("two", succeeded: true)
        XCTAssertEqual(afterRestart.levels, ["three": 80])
        afterRestart.didRestore("three", succeeded: true)
        XCTAssertTrue(afterRestart.levels.isEmpty)
    }

    func testNewSessionKeepsPendingLevelsAndSavesNewMonitors() {
        var recovery = TV.BrightnessRecovery(levels: ["pending": 85, "absent": 60])
        recovery.save("pending", level: 0)
        recovery.save("new", level: 75)
        XCTAssertEqual(recovery.levels, ["pending": 85, "absent": 60, "new": 75])
    }

    func testDimmingBaselineNeedsAReadingOrAConfirmedWriteOnlyLevel() {
        XCTAssertNil(TV.brightnessBeforeDimming(reading: nil, state: .unknown, applied: nil))
        XCTAssertNil(TV.brightnessBeforeDimming(reading: nil, state: .readable, applied: 50))
        XCTAssertNil(TV.brightnessBeforeDimming(reading: nil, state: .writeOnly, applied: nil))
        XCTAssertEqual(TV.brightnessBeforeDimming(reading: nil, state: .writeOnly, applied: 85), 85)
        XCTAssertEqual(TV.brightnessBeforeDimming(reading: 72, state: .writeOnly, applied: 85), 72)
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
        XCTAssertEqual(TV.restoreLayout(back, present: [LiveDisplay(uuid: "monitor", modes: near + [sameMode])], current: current)
            .map(\.setMode), [sameMode])
        XCTAssertTrue(TV.restoreLayout(back, present: [LiveDisplay(uuid: "monitor", modes: near)], current: current).isEmpty)
    }
}
