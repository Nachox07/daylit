// The brightness keys need macOS's Accessibility permission. Daylit never shows macOS's dialog at launch:
// the panel (and Settings → Keyboard Shortcuts) explains first, and only the "Allow Brightness Keys…"
// button asks. The AX calls live in the app.
import Foundation

public enum AccessibilityPrompt {
    /// Whether the panel shows the explanation: only while the permission is missing and the user has not said "Not now".
    public static func shouldExplain(trusted: Bool, dismissed: Bool) -> Bool { !trusted && !dismissed }

    /// Whether the button should show macOS's own dialog now (the first press of a launch). Later presses go
    /// straight to System Settings, because macOS shows its dialog each time an app asks.
    public static func shouldPrompt(alreadyAsked: Bool) -> Bool { !alreadyAsked }

    /// The panel's title line while the permission is missing.
    public static let message = "Brightness keys need Accessibility permission"
    /// The explanation under it: what needs the permission and what works without it.
    public static let detail = "Your keyboard's brightness keys change the monitor with the active window. macOS only lets an app see those keys with Accessibility permission. The shortcuts ⌃⌥⌘↑/↓, the sliders and everything else work without it."
    /// The button that asks.
    public static let buttonTitle = "Allow Brightness Keys…"
    /// Where the permission lives, for the button after macOS has been asked once.
    public static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
}
