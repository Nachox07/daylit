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
        XCTAssertTrue(AccessibilityPrompt.shouldExplain(trusted: false, dismissed: false, hasControllableMonitor: true))
        XCTAssertFalse(AccessibilityPrompt.shouldExplain(trusted: false, dismissed: true, hasControllableMonitor: true))
    }
    func testGrantedPermissionNeverExplains() {
        XCTAssertFalse(AccessibilityPrompt.shouldExplain(trusted: true, dismissed: false, hasControllableMonitor: true))
    }
    func testNoControllableMonitorNeverExplainsOrOffers() {
        XCTAssertFalse(AccessibilityPrompt.shouldExplain(trusted: false, dismissed: false, hasControllableMonitor: false))
        XCTAssertFalse(AccessibilityPrompt.shouldOffer(trusted: false, hasControllableMonitor: false))
    }
    func testSettingsOfferIgnoresNotNow() {
        XCTAssertTrue(AccessibilityPrompt.shouldOffer(trusted: false, hasControllableMonitor: true))
        XCTAssertFalse(AccessibilityPrompt.shouldOffer(trusted: true, hasControllableMonitor: true))
    }
    func testDetailNamesTheRegisteredShortcut() {
        let d = AccessibilityPrompt.detail(shortcuts: "⌃⌥⌘↑ / ↓")
        XCTAssertTrue(d.contains("⌃⌥⌘↑ / ↓"))
        XCTAssertTrue(d.contains("lets your keyboard's brightness keys control your external monitors"))
    }
    func testDetailPromisesNoShortcutWhenNoneIsRegistered() {
        for none in [nil, ""] as [String?] {
            let d = AccessibilityPrompt.detail(shortcuts: none)
            XCTAssertFalse(d.contains("⌃"))
            XCTAssertTrue(d.contains("sliders"))
        }
    }
}
