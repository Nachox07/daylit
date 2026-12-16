// The gear menu's items, defined once. The panel's gear button draws them with SwiftUI (`GearMenuContent`) and a
// right-click on the menu-bar icon draws the same list as an NSMenu (`GearMenu.nsMenu`), so the two cannot drift.
import SwiftUI
import AppKit
import DaylitCore

/// One line of the gear menu.
indirect enum GearEntry {
    /// `opensPanel`: its only feedback is shown in the panel, so the icon menu opens the panel after it.
    /// `keys`: the global shortcut that does the same thing, shown beside the item (display only; see `Shown.fromShortcut`).
    case button(String, opensPanel: Bool = false, keys: HotKeys.Combo? = nil, () -> Void)
    case toggle(String, isOn: Bool, enabled: Bool = true, set: (Bool) -> Void)
    /// A monitor's own actions, under its name.
    case submenu(String, [GearEntry])
    case divider
}

/// A shortcut shown beside a menu item is text and nothing else: no item anywhere gets a `keyEquivalent` or a SwiftUI
/// `keyboardShortcut`, so AppKit has no binding that could run the action when the global hot key is pressed (a key equivalent
/// would be a second, real binding next to the hot key, and the two could both fire). The Mac menu draws the keys as a
/// right-aligned tab in the item's attributed title; the panel's SwiftUI menu adds them to the title in brackets.
@MainActor enum Shown {
    /// "Title (⌃⌥⌘D)" for the SwiftUI menu.
    static func title(_ title: String, _ keys: HotKeys.Combo?) -> String { keys.map { "\(title) (\($0.text))" } ?? title }

    /// Draws `keys` at the right edge of each labelled item of `menu`, aligned in one column, in the menu's own font.
    static func align(_ menu: NSMenu) {
        let font = NSFont.menuFont(ofSize: 0)
        let labelled = menu.items.filter { ($0.representedObject as? GearMenu.Runner)?.keys != nil }
        guard !labelled.isEmpty else { return }
        let widest = menu.items.filter { !$0.isSeparatorItem }.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .right, location: ceil(widest) + 40)]
        for i in labelled {
            guard let keys = (i.representedObject as? GearMenu.Runner)?.keys else { continue }
            let t = NSMutableAttributedString(string: i.title + "\t", attributes: [.font: font, .paragraphStyle: para])
            t.append(NSAttributedString(string: keys.text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]))
            i.attributedTitle = t
        }
    }
}

@MainActor enum GearMenu {
    /// Sleep Screens, or Cancel Sleep Screens during the wait. Each does only what its title says, also when the menu stays open
    /// past the end of the wait.
    static func sleepItem(keys: HotKeys.Combo? = nil) -> GearEntry {
        SleepScreens.shared.waiting ? .button("Cancel Sleep Screens", keys: keys) { SleepScreens.shared.cancelWait() }
                                    : .button("Sleep Screens", keys: keys) { ScreenOff.report(SleepScreens.shared.request(cancelIfWaiting: false).error) }
    }

    /// What the menu holds right now (it depends on the model: monitors, screens turned off, TV mode, source).
    /// The order: each monitor's own actions, the screens that are off, TV mode and Screens…; light and dark mode;
    /// Settings…, Keyboard Shortcuts…, Check for Updates…; Quit. What is set once (pause on battery, open at login,
    /// the token, the config file) lives in Settings.
    static func entries(_ m: Daylit) -> [GearEntry] {
        var e: [GearEntry] = []
        // Per monitor: Turn Off (Keep USB) while it may be turned off (ScreenOff.swift), and Switch to <input> for each input
        // to offer. With one monitor the items are listed flat; with more, each monitor with an action has a submenu named after it.
        let power = ScreenOff.shared
        // The last screen that shows a picture cannot be turned off (the Mac would sleep with the lid closed), so that monitor's
        // item says "Sleep Screens" and puts the screens to sleep instead. Without such an item, "Sleep Screens" is offered once.
        var sleepShown = false
        let hot = HotKeys.shared
        // A shortcut is shown only on the item it acts on. Turn-off and input act on one monitor each: the one with the active window.
        let candidates = m.mons.indices.filter { power.problem(m.mons[$0].uuid) == nil }
        let focusedMon = Focus.screenID().flatMap { f in m.mons.firstIndex { $0.id == f } }
        let target = m.turnOffTargetNow()
        let powerTarget = ShortcutList.powerTarget(heldOff: power.list.entries.count, candidates: candidates, focused: focusedMon, targetShown: target.shown, targetHeld: target.held)
        let inputMon = m.inputHotkeyMonitor()
        let sleepKeys = hot.live(.sleep)
        let actions: [(name: String, items: [GearEntry])] = m.mons.enumerated().map { n, mon in
            var items: [GearEntry] = []
            if power.problem(mon.uuid) == nil {
                items.append(.button("Turn Off (Keep USB)", keys: powerTarget == .screen(n) ? hot.live(.turnOff) : nil) { ScreenOff.report(power.turnOff(mon.uuid)) })
            }
            else if power.sleepsInstead(mon.uuid) { sleepShown = true; items.append(sleepItem(keys: sleepKeys)) }
            let sent = inputMon?.id == mon.id ? InputRule.target(switchTo: mon.switchTo, in: m.inputChoices(mon)) : nil
            for c in m.inputChoices(mon) { items.append(.button("Switch to \(c.name)", keys: sent == c.value ? hot.live(.switchInput) : nil) { m.switchInput(mon.id, to: c.value) }) }
            return (mon.label, items)
        }
        let labels = InputRule.menuLabels(actions.map(\.name))
        if InputRule.menuIsFlat(monitorCount: m.mons.count + power.list.entries.count) {   // a screen held off is still a screen
            e += actions.flatMap(\.items)
        } else {
            for (n, a) in actions.enumerated() where !a.items.isEmpty { e.append(.submenu(labels[n], a.items)) }
        }
        // A screen Daylit holds off comes back from here, not from a submenu: it is not in the monitor list while it is off.
        for (n, off) in power.list.entries.enumerated() { e.append(.button("Turn On \(off.name)", keys: powerTarget == .restore(n) ? hot.live(.turnOff) : nil) { ScreenOff.report(power.turnOn(off.key)) }) }
        if !sleepShown { e.append(sleepItem(keys: sleepKeys)) }
        // USB Power (config usbSwitch): the title follows the ports' real state, read in the background when the menu is built.
        let usb = UsbSwitchController.shared
        usb.recheckInstalled()   // uhubctl installed or removed since the last time
        if usb.enabled {
            usb.refresh()
            // Unknown state is shown as such ("Checking…", "unavailable") and offers no switch; a known one switches the way its label says.
            switch usb.menuAction {
            case .lookAgain: e.append(.button(usb.menuTitle) { usb.lookAgain() })
            case .openSettings: e.append(.button(usb.menuTitle) { SettingsWindow.show(m, pane: .usb) })
            case .turnOn, .turnOff: let turnOn = usb.menuAction == .turnOn
                e.append(.button(usb.menuTitle, keys: usb.stateIsFresh ? hot.live(.usb) : nil) { usb.request(on: turnOn) })
            }
        }
        if !e.isEmpty { e.append(.divider) }
        if m.tvOn { e.append(.button("Turn Off TV Mode") { TVMode.shared.stop("turned off from the menu") }) }
        else { e.append(.button("Turn On TV Mode") { TVMode.shared.turnOnFromMenu() }) }
        e.append(.button("Screens…") { SettingsWindow.show(m, pane: .screens) })
        e.append(.divider)
        e.append(.button(m.dark ? "Switch to Light Mode" : "Switch to Dark Mode", opensPanel: true, keys: hot.liveTheme) { m.toggleDark() })
        e.append(.toggle("Light or Dark Mode from Daylight", isOn: m.lookOn, enabled: m.source != .off) { m.setLook($0) })
        e.append(.divider)
        e.append(.button("Settings…") { SettingsWindow.show(m) })
        e.append(.button("Keyboard Shortcuts…") { SettingsWindow.show(m, pane: .shortcuts) })
        e.append(.button("Check for Updates…", opensPanel: true) { Task { await m.checkForUpdates(manual: true) } })
        e.append(.divider)
        e.append(.button("Quit Daylit") { NSApp.terminate(nil) })
        return e
    }

    /// The same items as a menu, for the menu-bar icon's right-click.
    static func nsMenu(_ m: Daylit) -> NSMenu {
        UsbSwitchController.shared.invalidateProbe(askNow: false)   // a real menu open: uhubctl is asked again (entries() stays free of side effects)
        return build(entries(m), title: "Daylit")
    }

    private static func build(_ entries: [GearEntry], title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false   // a submenu is a menu of its own: it needs the flag too
        for e in entries {
            switch e {
            case .divider:
                menu.addItem(.separator())
            case .button(let title, let opensPanel, let keys, let run):
                let i = item(title, state: nil, enabled: true) {
                    run()
                    if opensPanel { StatusController.shared?.show() }
                }
                (i.representedObject as? GearMenu.Runner)?.keys = keys   // drawn by Shown.align below, never bound
                menu.addItem(i)
            case .toggle(let title, let isOn, let enabled, let set):
                menu.addItem(item(title, state: isOn, enabled: enabled) { set(!isOn) })
            case .submenu(let title, let inner):
                let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                i.submenu = build(inner, title: title)
                menu.addItem(i)
            }
        }
        Shown.align(menu)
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

    fileprivate final class Runner: NSObject {
        var keys: HotKeys.Combo?
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }
}

/// The gear button's menu content, drawn from `GearMenu.entries`.
struct GearMenuContent: View {
    @ObservedObject var m: Daylit
    @ObservedObject var usb = UsbSwitchController.shared   // the item's title follows the ports
    var body: some View { GearEntries(entries: GearMenu.entries(m)).onAppear { usb.invalidateProbe(askNow: false); usb.refresh() } }
}

/// A list of gear entries; a submenu draws its own list the same way.
struct GearEntries: View {
    let entries: [GearEntry]
    var body: some View {
        ForEach(entries.indices, id: \.self) { i in
            switch entries[i] {
            case .divider: Divider()
            case .button(let title, _, let keys, let run): Button(Shown.title(title, keys), action: run)
            case .toggle(let title, let isOn, let enabled, let set):
                Toggle(title, isOn: Binding(get: { isOn }, set: set)).disabled(!enabled)
            case .submenu(let title, let inner): Menu(title) { GearEntries(entries: inner) }
            }
        }
    }
}
