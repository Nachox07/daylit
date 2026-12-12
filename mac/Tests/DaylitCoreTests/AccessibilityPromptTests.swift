import XCTest
@testable import DaylitCore

final class AccessibilityPromptTests: XCTestCase {
    func testTheFirstCheckOfALaunchPrompts() {
        XCTAssertTrue(AccessibilityPrompt.shouldPrompt(alreadyAsked: false))
    }
    func testLaterChecksDoNotPromptAgain() {
        XCTAssertFalse(AccessibilityPrompt.shouldPrompt(alreadyAsked: true))
    }
    func testSettingsLinkOpensTheAccessibilityPane() {
        XCTAssertTrue(AccessibilityPrompt.settingsURL.hasSuffix("Privacy_Accessibility"))
    }
    func testExplainsOnlyWhileMissingAndNotDismissed() {
        XCTAssertTrue(AccessibilityPrompt.shouldExplain(trusted: false, dismissed: false))
        XCTAssertFalse(AccessibilityPrompt.shouldExplain(trusted: false, dismissed: true))
    }
    func testGrantedPermissionNeverExplains() {
        XCTAssertFalse(AccessibilityPrompt.shouldExplain(trusted: true, dismissed: false))
        XCTAssertFalse(AccessibilityPrompt.shouldExplain(trusted: true, dismissed: true))
    }
    func testTheTextNamesWhatWorksWithoutIt() {
        XCTAssertTrue(AccessibilityPrompt.detail.contains("⌃⌥⌘↑/↓"))
    }
}
