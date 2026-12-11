// Brightness keys (event tap, needs Accessibility) and the global keyboard shortcuts (Carbon hot keys).
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DaylitCore

enum Focus {
    /// The managed external display holding the focused window, or nil (built-in screen or an
    /// unsupported one). nil leaves the brightness key to macOS, so the laptop screen works natively.
    @MainActor static func managedMonitor() -> CGDirectDisplayID? {
        guard let id = screenID(), let m = Keys.shared.model,
              m.mons.contains(where: { $0.id == id && $0.control != .none }) else { return nil }
        return id
    }
    /// Display holding the frontmost app's front window (falls back to the mouse).
    static func screenID() -> CGDirectDisplayID? {
        var point: CGPoint? = nil
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
           let w = list.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
           let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) {
            point = CGPoint(x: r.midX, y: r.midY)
        }
        if point == nil, let e = CGEvent(source: nil) { point = e.location }
        guard let p = point else { return nil }
        var id: CGDirectDisplayID = 0; var n: UInt32 = 0
        guard CGGetDisplaysWithPoint(p, 1, &id, &n) == .success, n > 0 else { return nil }
        return id
    }
}

final class Keys {
    static let shared = Keys()
    weak var model: Daylit?
    var tap: CFMachPort?

    private var asked = false

    /// Asks for Accessibility once per launch (macOS shows its dialog), then checks quietly every 5 s
    /// until it is granted. Until then the panel shows a hint instead of the dialog coming back.
    @MainActor func start(_ m: Daylit) {
        model = m
        if AccessibilityPrompt.shouldPrompt(alreadyAsked: asked) {
            asked = true
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        let trusted = AXIsProcessTrusted()
        m.accessibilityNeeded = !trusted
        if !trusted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.start(m) }   // retry silently until granted
            return
        }
        guard tap == nil else { return }
        let cb: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = Keys.shared.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            // Apple Magic Keyboard: brightness keys arrive as plain key events, keycode 144 (up) / 145 (down).
            if type == .keyDown || type == .keyUp {
                let kc = event.getIntegerValueField(.keyboardEventKeycode)
                guard kc == 144 || kc == 145, let id = MainActor.assumeIsolated({ Focus.managedMonitor() }) else {
                    return Unmanaged.passUnretained(event)
                }
                if type == .keyDown {
                    let f = event.flags
                    let fine = f.contains(.maskAlternate) && f.contains(.maskShift)
                    DispatchQueue.main.async { Keys.shared.model?.key(up: kc == 144, fine: fine, on: id) }
                }
                return nil
            }
            // Other keyboards: NX_SYSDEFINED media-key events, key codes 2 (up) / 3 (down).
            guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
                return Unmanaged.passUnretained(event)
            }
            let code = (ns.data1 & 0xFFFF0000) >> 16
            let down = ((ns.data1 & 0xFF00) >> 8) == 0xA
            guard code == 2 || code == 3 else { return Unmanaged.passUnretained(event) }
            guard let id = MainActor.assumeIsolated({ Focus.managedMonitor() }) else { return Unmanaged.passUnretained(event) }
            if down {
                let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
                DispatchQueue.main.async { Keys.shared.model?.key(up: code == 2, fine: fine, on: id) }
            }
            return nil   // swallow, so macOS does not also act on it
        }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: CGEventMask((1 << 14) | (1 << 10) | (1 << 11)), callback: cb, userInfo: nil)
        if let t = tap {
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
        }
    }
}

/// Global shortcuts through Carbon's RegisterEventHotKey: no Accessibility permission needed, and the
/// key press is consumed. Up, down, and each with Shift for steps of 1; plus one for light/dark mode.
@MainActor final class HotKeys {
    static let shared = HotKeys()
    struct Combo: Codable, Equatable {
        var key: UInt32          // virtual key code (kVK_*)
        var mods: UInt32         // Carbon modifiers: cmdKey, optionKey, controlKey
        var char: String         // what the key shows, e.g. "↑"
        var text: String {
            (mods & UInt32(controlKey) != 0 ? "⌃" : "") + (mods & UInt32(optionKey) != 0 ? "⌥" : "")
                + (mods & UInt32(cmdKey) != 0 ? "⌘" : "") + char
        }
        /// The same keys as a menu item shows them (display only: the global hot key does the work), or nil for a key a menu cannot draw.
        var menuKey: (key: String, mods: NSEvent.ModifierFlags)? {
            let special: [String: Int] = ["↑": NSUpArrowFunctionKey, "↓": NSDownArrowFunctionKey, "←": NSLeftArrowFunctionKey, "→": NSRightArrowFunctionKey,
                                          "⇞": NSPageUpFunctionKey, "⇟": NSPageDownFunctionKey, "↖": NSHomeFunctionKey, "↘": NSEndFunctionKey]
            let k = special[char].flatMap { UnicodeScalar($0).map { String(Character($0)) } } ?? char.lowercased()
            guard k.count == 1 else { return nil }
            var f: NSEvent.ModifierFlags = []
            if mods & UInt32(controlKey) != 0 { f.insert(.control) }
            if mods & UInt32(optionKey) != 0 { f.insert(.option) }
            if mods & UInt32(cmdKey) != 0 { f.insert(.command) }
            return (k, f)
        }
    }
    static let mods = UInt32(controlKey | optionKey | cmdKey)
    static let defaultUp = Combo(key: UInt32(kVK_UpArrow), mods: mods, char: "↑")
    static let defaultDown = Combo(key: UInt32(kVK_DownArrow), mods: mods, char: "↓")
    static let defaultTheme = Combo(key: UInt32(kVK_ANSI_D), mods: mods, char: "D")
    /// Sends the monitor to its configured `switchTo` input. Fixed (not in the shortcuts window) and registered only
    /// while some monitor has a `switchTo` that it may be sent to, so it never takes the combination from another app for nothing.
    static let inputCombo = Combo(key: UInt32(kVK_ANSI_I), mods: mods, char: FixedShortcut.switchInput.key)

    /// More fixed shortcuts, each registered only while it can do something (same reason as the input one): monitor
    /// volume up and down, turning a monitor's picture off or back on, and putting every screen to sleep.
    struct Fixed {
        let id: UInt32
        let combo: Combo
        let what: String
        var wanted = false
        var ref: EventHotKeyRef?
    }
    var fixed: [Fixed] = [
        Fixed(id: 7, combo: Combo(key: UInt32(kVK_RightArrow), mods: mods, char: FixedShortcut.volumeUp.key), what: "volume up"),
        Fixed(id: 8, combo: Combo(key: UInt32(kVK_LeftArrow), mods: mods, char: FixedShortcut.volumeDown.key), what: "volume down"),
        Fixed(id: 9, combo: Combo(key: UInt32(kVK_ANSI_O), mods: mods, char: FixedShortcut.turnOff.key), what: "turn a screen off or on"),
        Fixed(id: 10, combo: Combo(key: UInt32(kVK_ANSI_S), mods: mods, char: FixedShortcut.sleep.key), what: "put the screens to sleep"),
        Fixed(id: 11, combo: Combo(key: UInt32(kVK_ANSI_U), mods: mods, char: FixedShortcut.usb.key), what: "turn the USB switch off or on"),
    ]
    var fixedAction: ((UInt32) -> Void)?

    /// The fixed shortcut's combination, whether or not it is registered right now.
    func combo(_ s: FixedShortcut) -> Combo {
        if s == .switchInput { return Self.inputCombo }
        let id: UInt32 = [.volumeUp: 7, .volumeDown: 8, .turnOff: 9, .sleep: 10, .usb: 11][s] ?? 0
        return fixed.first { $0.id == id }?.combo ?? Self.inputCombo
    }
    /// The combination only while it is registered, so a menu never shows a key that does nothing (taken by another app, or
    /// nothing for it to act on).
    func live(_ s: FixedShortcut) -> Combo? {
        if s == .switchInput { return inputRef != nil ? Self.inputCombo : nil }
        let c = combo(s)
        return fixed.contains { $0.combo == c && $0.ref != nil } ? c : nil
    }
    /// The light/dark combination while it is registered.
    var liveTheme: Combo? { themeRef != nil ? theme : nil }

    var up: Combo = load("hotkeyUp") ?? defaultUp
    var down: Combo = load("hotkeyDown") ?? defaultDown
    var theme: Combo = load("hotkeyTheme") ?? defaultTheme
    var ok = false
    var themeOk = false
    var themeRef: EventHotKeyRef?
    var inputRef: EventHotKeyRef?
    var inputWanted = false
    /// The shortcuts window is open: every hot key is released so pressing one records it, and stays so until it closes.
    var editing = false
    var inputAction: (() -> Void)?
    var refs: [EventHotKeyRef] = []
    var handler: EventHandlerRef?
    var action: ((Bool, Bool) -> Void)?   // (up, fine)
    var themeAction: (() -> Void)?

    static func load(_ k: String) -> Combo? {
        UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode(Combo.self, from: $0) }
    }
    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(up), forKey: "hotkeyUp")
        UserDefaults.standard.set(try? JSONEncoder().encode(down), forKey: "hotkeyDown")
        UserDefaults.standard.set(try? JSONEncoder().encode(theme), forKey: "hotkeyTheme")
    }
    /// "⌃⌥⌘↑ / ↓" when both share modifiers.
    var pairText: String { up.mods == down.mods ? "\(up.text) / \(down.char)" : "\(up.text) / \(down.text)" }

    func start(_ act: @escaping (Bool, Bool) -> Void, theme toggle: @escaping () -> Void, input: @escaping () -> Void, fixed run: @escaping (UInt32) -> Void) {
        action = act; themeAction = toggle; inputAction = input; fixedAction = run
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if id == 5 { HotKeys.shared.themeAction?() } else if id == 6 { HotKeys.shared.inputAction?() } else if id >= 7 { HotKeys.shared.fixedAction?(id) } else { HotKeys.shared.action?(id == 1 || id == 3, id >= 3) }
            } }
            return noErr
        }, 1, &spec, nil, &handler)
        registerAll()
    }

    /// Brightness and light/dark are registered apart, so a taken theme combination never stops the brightness ones.
    func registerAll(log: Bool = true) {
        ok = register(up, down)
        themeOk = registerTheme(theme)
        registerInput(log: log)
        registerFixed(log: log)
        guard log else { return }
        Log.write("hotkeys: \(pairText)" + (ok ? "" : " are taken by another app"))
        if !themeOk { Log.write("hotkeys: \(theme.text) (light/dark) is taken by another app") }
    }

    /// Light/dark mode, hot key id 5 (no Shift variant). False (and not registered) if taken.
    @discardableResult func registerTheme(_ c: Combo) -> Bool {
        if let r = themeRef { UnregisterEventHotKey(r); themeRef = nil }
        var ref: EventHotKeyRef?
        let st = RegisterEventHotKey(c.key, c.mods, EventHotKeyID(signature: 0x444C_5954 /* DLYT */, id: 5),
                                     GetApplicationEventTarget(), 0, &ref)
        guard st == noErr, let ref else { return false }
        themeRef = ref
        return true
    }

    /// The input hotkey, id 6: registered while `inputWanted`, otherwise released. Nothing before `start` installs the handler.
    func registerInput(log: Bool = true) {
        guard handler != nil, !editing else { return }
        if let r = inputRef { UnregisterEventHotKey(r); inputRef = nil }
        guard inputWanted else { return }
        var ref: EventHotKeyRef?
        let st = RegisterEventHotKey(Self.inputCombo.key, Self.inputCombo.mods, EventHotKeyID(signature: 0x444C_5954 /* DLYT */, id: 6),
                                     GetApplicationEventTarget(), 0, &ref)
        if st == noErr, let ref { inputRef = ref }
        else if log {
            let c = Self.inputCombo
            func same(_ o: Combo) -> Bool { o.key == c.key && o.mods == c.mods }
            let mine = same(up) || same(down) ? "your brightness shortcut" : same(theme) ? "your light/dark shortcut" : nil
            Log.write("hotkeys: \(c.text) (switch input) is " + (mine.map { "used by \($0)" } ?? "taken by another app"))
        }
    }

    /// Says whether the fixed shortcut `id` has anything to do; it is registered or released to match.
    func want(_ id: UInt32, _ on: Bool) {
        guard let i = fixed.firstIndex(where: { $0.id == id }), fixed[i].wanted != on else { return }
        fixed[i].wanted = on
        registerFixed()
    }

    /// The fixed shortcuts (ids 7 to 11): registered while wanted, otherwise released. Nothing before `start` installs the handler.
    func registerFixed(log: Bool = true) {
        guard handler != nil, !editing else { return }
        for i in fixed.indices {
            if let r = fixed[i].ref { UnregisterEventHotKey(r); fixed[i].ref = nil }
            guard fixed[i].wanted else { continue }
            let c = fixed[i].combo
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(c.key, c.mods, EventHotKeyID(signature: 0x444C_5954 /* DLYT */, id: fixed[i].id), GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let ref { fixed[i].ref = ref }
            else if log { Log.write("hotkeys: \(c.text) (\(fixed[i].what)) is taken by another app") }
        }
    }

    /// Registers all four; false (and nothing registered) if any is taken or not allowed.
    @discardableResult func register(_ u: Combo, _ d: Combo) -> Bool {
        unregister()
        let shift = UInt32(shiftKey)
        for (i, (c, extra)) in [(u, 0), (d, 0), (u, shift), (d, shift)].enumerated() {
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(c.key, c.mods | UInt32(extra), EventHotKeyID(signature: 0x444C_5954 /* DLYT */, id: UInt32(i + 1)),
                                         GetApplicationEventTarget(), 0, &ref)
            guard st == noErr, let ref else { unregister(); return false }
            refs.append(ref)
        }
        return true
    }
    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }; refs = []
        if let r = themeRef { UnregisterEventHotKey(r); themeRef = nil }
        if let r = inputRef { UnregisterEventHotKey(r); inputRef = nil }
        for i in fixed.indices { if let r = fixed[i].ref { UnregisterEventHotKey(r); fixed[i].ref = nil } }
    }

    /// Tries new shortcuts live. Returns what is taken ("brightness", "light/dark"); empty means saved.
    /// On failure nothing stays registered; the shortcuts window re-registers the saved ones when it closes.
    func apply(_ u: Combo, _ d: Combo, _ t: Combo) -> [String] {
        unregister()
        var taken: [String] = []
        if !register(u, d) { taken.append("brightness") }
        if !registerTheme(t) { taken.append("light/dark") }
        if taken.isEmpty { up = u; down = d; theme = t; ok = true; themeOk = true; save(); registerInput(); registerFixed(); Log.write("hotkeys: \(pairText), \(theme.text) (light/dark)"); return [] }
        unregister()   // the window is still open: re-recording the old combination must record, not fire
        return taken
    }
}
