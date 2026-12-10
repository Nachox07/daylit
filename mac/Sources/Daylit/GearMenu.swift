// The gear menu's items, defined once. The panel's gear button draws them with SwiftUI (`GearMenuContent`) and a
// right-click on the menu-bar icon draws the same list as an NSMenu (`GearMenu.nsMenu`), so the two cannot drift.
import SwiftUI
import AppKit
import DaylitCore

/// One line of the gear menu.
enum GearEntry {
    /// `opensPanel`: its only feedback is shown in the panel, so the icon menu opens the panel after it.
    case button(String, opensPanel: Bool = false, () -> Void)
    case toggle(String, isOn: Bool, enabled: Bool = true, set: (Bool) -> Void)
    case divider
}

@MainActor enum GearMenu {
    /// What the menu holds right now (it depends on the model: TV mode, source, battery).
    static func entries(_ m: Daylit) -> [GearEntry] {
        var e: [GearEntry] = [.button("Settings…") { SettingsWindow.show(m) }, .divider]
        // Everything about the screens themselves, together: the window, turning pictures off and on, TV mode, then inputs.
        e.append(.button("Screens…") { ScreensWindow.show() })
        // Turn a screen's picture off while its USB stays on (ScreenOff.swift): only the screens that may be turned off now,
        // and "Turn On" for each one Daylit holds off. Daylit turns them all back on when it quits.
        let power = ScreenOff.shared
        // The last screen that shows a picture cannot be turned off (the Mac would sleep with the lid closed), so its item says
        // "Sleep": it puts the screens to sleep instead. Without such an item, "Sleep Screens" is offered once.
        var sleepShown = false
        for mon in m.mons {
            if power.problem(mon.uuid) == nil { e.append(.button("Turn Off \(mon.label) (Keep USB)") { ScreenOff.report(power.turnOff(mon.uuid)) }) }
            else if power.sleepsInstead(mon.uuid) {
                sleepShown = true
                e.append(.button("Sleep \(mon.label)") { ScreenOff.report(DisplaySleep.now()) })
            }
        }
        if !sleepShown { e.append(.button("Sleep Screens") { ScreenOff.report(DisplaySleep.now()) }) }
        for off in power.list.entries { e.append(.button("Turn On \(off.name)") { ScreenOff.report(power.turnOn(off.key)) }) }
        if m.tvOn { e.append(.button("Turn Off TV Mode") { TVMode.shared.stop("turned off from the menu") }) }
        else { e.append(.button("Turn On TV Mode") { TVMode.shared.turnOnFromMenu() }) }
        // "Switch to HDMI 1" for each monitor with inputs to offer; with several monitors the monitor's name goes first.
        let shown = m.mons.filter { !m.inputChoices($0).isEmpty }
        if !shown.isEmpty {
            e.append(.divider)
            let labels = InputRule.menuLabels(shown.map(\.label))
            for (n, mon) in shown.enumerated() {
                for c in m.inputChoices(mon) {
                    e.append(.button((shown.count > 1 ? "\(labels[n]): " : "") + "Switch to \(c.name)") { m.switchInput(mon.id, to: c.value) })
                }
            }
        }
        e.append(.divider)
        e.append(.button(m.dark ? "Switch to Light Mode" : "Switch to Dark Mode", opensPanel: true) { m.toggleDark() })
        e.append(.toggle("Light or Dark Mode from Daylight", isOn: m.lookOn, enabled: m.source != .off) { m.setLook($0) })
        if m.hasBattery { e.append(.toggle("Pause on Battery", isOn: m.pauseOnBattery) { m.setPause($0) }) }
        e.append(.toggle("Open at Login", isOn: m.login) { m.setLogin($0) })
        e.append(.divider)
        e.append(.button("Keyboard Shortcuts…") { ShortcutsWindow.show() })
        if m.source == .homeAssistant { e.append(.button("Home Assistant Token…") { TokenWindow.show(m) }) }
        e.append(.button("Open Config File…") { m.openConfig() })
        e.append(.button("Reload Config") { m.reload() })
        e.append(.button("Check for Updates…", opensPanel: true) { Task { await m.checkForUpdates(manual: true) } })
        e.append(.divider)
        e.append(.button("Quit Daylit") { NSApp.terminate(nil) })
        return e
    }

    /// The same items as a menu, for the menu-bar icon's right-click.
    static func nsMenu(_ m: Daylit) -> NSMenu {
        let menu = NSMenu(title: "Daylit")
        menu.autoenablesItems = false
        for e in entries(m) {
            switch e {
            case .divider:
                menu.addItem(.separator())
            case .button(let title, let opensPanel, let run):
                menu.addItem(item(title, state: nil, enabled: true) {
                    run()
                    if opensPanel { StatusController.shared?.show() }
                })
            case .toggle(let title, let isOn, let enabled, let set):
                menu.addItem(item(title, state: isOn, enabled: enabled) { set(!isOn) })
            }
        }
        return menu
    }

    private static func item(_ title: String, state: Bool?, enabled: Bool, run: @escaping () -> Void) -> NSMenuItem {
        let t = Runner(run)
        let i = NSMenuItem(title: title, action: #selector(Runner.fire), keyEquivalent: "")
        i.target = t; i.representedObject = t   // a menu item's target is weak: the item keeps it alive
        i.isEnabled = enabled
        if let state { i.state = state ? .on : .off }
        return i
    }

    private final class Runner: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }
}

/// The gear button's menu content, drawn from `GearMenu.entries`.
struct GearMenuContent: View {
    @ObservedObject var m: Daylit
    var body: some View {
        let entries = GearMenu.entries(m)
        ForEach(entries.indices, id: \.self) { i in
            switch entries[i] {
            case .divider: Divider()
            case .button(let title, _, let run): Button(title, action: run)
            case .toggle(let title, let isOn, let enabled, let set):
                Toggle(title, isOn: Binding(get: { isOn }, set: set)).disabled(!enabled)
            }
        }
    }
}
