// The brightness keys need macOS's Accessibility permission. Daylit never shows macOS's dialog at launch:
// the panel (and Settings → Keyboard Shortcuts) explains first, and only the "Allow Brightness Keys…"
// button asks. The AX calls live in the app.
import Foundation

public enum AccessibilityPrompt {
    /// Whether to explain: only while the permission is missing, a monitor Daylit controls is connected (the
    /// permission does nothing for the built-in screen, which macOS handles itself) and the user has not said "Not now".
    public static func shouldExplain(trusted: Bool, dismissed: Bool, hasControllableMonitor: Bool) -> Bool {
        !trusted && !dismissed && hasControllableMonitor
    }

    /// Whether the Settings pane offers the button: as above, but "Not now" only hides the panel's hint.
    public static func shouldOffer(trusted: Bool, hasControllableMonitor: Bool) -> Bool {
        !trusted && hasControllableMonitor
    }

    /// Whether the button should show macOS's own dialog now (the first press of a launch). Later presses go
    /// straight to System Settings, because macOS shows its dialog each time an app asks.
    public static func shouldPrompt(alreadyAsked: Bool) -> Bool { !alreadyAsked }

    /// The panel's title line while the permission is missing.
    public static let message = "Brightness keys need Accessibility permission"
    /// The explanation under it. `shortcuts` is the brightness shortcut that is registered right now (for example
    /// "⌃⌥⌘↑ / ↓"), or nil when none is (registration failed or another app owns it): then only the sliders are named.
    public static func detail(shortcuts: String?) -> String {
        let base = "Allowing it lets your keyboard's brightness keys control your external monitors."
        guard let s = shortcuts, !s.isEmpty else { return base + " Without it the sliders still work." }
        return base + " Without it, the shortcut \(s) and the sliders still work."
    }
    /// The button that asks.
    public static let buttonTitle = "Allow Brightness Keys…"
    /// Where the permission lives, for the button after macOS has been asked once.
    public static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
}
