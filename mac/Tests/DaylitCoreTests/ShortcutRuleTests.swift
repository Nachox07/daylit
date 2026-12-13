import XCTest
@testable import DaylitCore

final class ShortcutRuleTests: XCTestCase {
    func testDistinctCombinationsDoNotClash() {
        XCTAssertNil(ShortcutRule.clash([(126, 4096), (125, 4096), (2, 4096)]))
    }
    func testTheFirstPairWithTheSameKeyAndModifiersIsReported() {
        let c = ShortcutRule.clash([(126, 4096), (125, 4096), (126, 4096)])
        XCTAssertEqual(c?.first, 0)
        XCTAssertEqual(c?.second, 2)
    }
    func testTheSameKeyWithOtherModifiersIsNotAClash() {
        XCTAssertNil(ShortcutRule.clash([(2, 4096), (2, 6144)]))
    }
}

final class ShortcutListTests: XCTestCase {
    func testTheListHasNoUsbRowWithoutASwitch() {
        XCTAssertFalse(ShortcutList.rows(inputSwitching: true, volume: true, usbName: nil).contains { $0.shortcut == .usb })
        XCTAssertTrue(ShortcutList.rows(inputSwitching: false, volume: true, usbName: "Desk").contains { $0.shortcut == .usb })
    }
    func testOnlyTheInputRowCanBeGreyed() {
        let off = ShortcutList.rows(inputSwitching: false, volume: true, usbName: "Desk").filter { !$0.available }
        XCTAssertEqual(off.map(\.shortcut), [.switchInput])
        XCTAssertEqual(off.first?.note, ShortcutList.inputNote)
    }
    func testEveryShortcutHasItsOwnKey() {
        let keys = FixedShortcut.allCases.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
    }
}


final class ShortcutKeyNameTests: XCTestCase {
    func testTabAndEscapeHaveReadableNames() {
        XCTAssertEqual(ShortcutRecording.keyName(code: 48, characters: "\t"), "⇥")
        XCTAssertEqual(ShortcutRecording.keyName(code: 53, characters: "\u{1B}"), "⎋")
    }
    func testArrowsAndLettersKeepTheirNames() {
        XCTAssertEqual(ShortcutRecording.keyName(code: 126, characters: "\u{F700}"), "↑")
        XCTAssertEqual(ShortcutRecording.keyName(code: 40, characters: "k"), "K")
    }
    func testAControlCharacterIsNeverShown() {
        XCTAssertEqual(ShortcutRecording.keyName(code: 999, characters: "\u{03}"), "?")
        XCTAssertEqual(ShortcutRecording.keyName(code: 999, characters: nil), "?")
    }
}
