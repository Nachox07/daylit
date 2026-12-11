// Sleep Screens with a wait, a guard against an accidental wake and a wake when a keyboard or mouse comes back.
// The decisions are in DaylitCore (SleepScreensRule, DeviceWake); this file runs them. windows/SleepScreens.cs is the twin.
import AppKit
import DaylitCore
import IOKit.hid
import IOKit.pwr_mgt

/// What choosing Sleep Screens did.
enum SleepRequest {
    case slept               // the displays were told to sleep now (no wait)
    case waiting(Int)        // the wait started: the screens sleep in this many seconds
    case cancelled           // a wait was running and this cancelled it
    case failed(String)

    var error: String? { if case .failed(let why) = self { return why }; return nil }
}

/// Sleep Screens: waits `sleepScreens.delay` seconds (so the keyboard and mouse can be switched off first), sleeps the displays,
/// then watches for two things while they sleep. A wake within 2 s that was not a key press is put back to sleep once (a touch or
/// nudge right after the click). A keyboard or mouse that disconnected during the sleep and connects again wakes them.
@MainActor final class SleepScreens {
    static let shared = SleepScreens()

    /// True during the wait: the menu offers Cancel Sleep Screens and the menu-bar icon is a moon.
    private(set) var waiting = false
    private var timer: Timer?
    private var asleep = false                   // put to sleep by this class and not seen awake since
    private var sleptAt = 0.0                    // system uptime
    private var retried = false
    private var wakingItself = false             // the wake in progress is ours (a device came back)
    private var devices = DeviceWake(enabled: false)
    private var watcher: HIDWatcher?
    private var observer: NSObjectProtocol?
    private var assertion = IOPMAssertionID(0)

    /// The gear menu's title for the item.
    var menuTitle: String { waiting ? "Cancel Sleep Screens" : "Sleep Screens" }

    /// Choosing Sleep Screens (menu, shortcut, the last screen's Turn Off): starts the wait, or cancels it when one is running
    /// (`cancelIfWaiting`). With a wait of 0 the displays sleep at once.
    @discardableResult func request(cancelIfWaiting: Bool = true) -> SleepRequest {
        let config = Config.load().0
        let delay = config.sleepDelay
        if waiting {
            guard cancelIfWaiting else { return .waiting(delay) }
            cancel(); return .cancelled
        }
        if delay == 0 { return sleepNow(config) }
        waiting = true
        showWaiting(true)
        Log.write("display sleep: waiting \(delay) s before sleeping the screens; choosing Sleep Screens again cancels")
        timer = Timer.scheduledTimer(withTimeInterval: Double(delay), repeats: false) { _ in
            MainActor.assumeIsolated { SleepScreens.shared.waitOver() }
        }
        return .waiting(delay)
    }

    private func cancel() {
        timer?.invalidate(); timer = nil
        waiting = false; showWaiting(false)
        Log.write("display sleep: cancelled before the screens slept")
    }

    private func waitOver() {
        timer = nil; waiting = false; showWaiting(false)
        if let why = sleepNow(Config.load().0).error { NSSound.beep(); Log.write("display sleep: after the wait: \(why)") }
    }

    private func showWaiting(_ on: Bool) {
        guard let b = StatusController.shared?.item.button else { return }
        b.image = NSImage(systemSymbolName: on ? "moon.zzz" : "sun.max", accessibilityDescription: "Daylit")
        b.toolTip = on ? "Daylit: the screens go to sleep soon. Choose Sleep Screens again to cancel." : nil
    }

    private func sleepNow(_ config: Config) -> SleepRequest {
        if let why = DisplaySleep.now() { return .failed(why) }
        end()   // a sleep still being watched from before
        asleep = true; retried = false; wakingItself = false
        sleptAt = ProcessInfo.processInfo.systemUptime
        devices = DeviceWake(enabled: config.wakeOnDevices)
        devices.sleepBegan()
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            // A short pause: the input that woke the screens is counted a moment after the notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { SleepScreens.shared.screensWoke() } }
        }
        if config.wakeOnDevices {
            let w = HIDWatcher(removed: { [weak self] id, name in
                guard let self, self.asleep else { return }
                self.devices.removed(id)
                Log.write("display sleep: \(name) disconnected; the screens wake when it connects again")
            }, added: { [weak self] id, name in
                guard let self, self.asleep, self.devices.added(id) else { return }
                self.wake("\(name) connected again")
            })
            w.start(); watcher = w
        }
        Log.write("display sleep: screens asleep; guard on for \(Int(SleepScreensRule.guardWindow)) s\(config.wakeOnDevices ? ", waking when a keyboard or mouse that goes away comes back" : "")")
        return .slept
    }

    /// The screens came on. Within the guard window, from a mouse move or touch: back to sleep, once. Otherwise they stay on.
    private func screensWoke() {
        guard asleep else { return }
        if wakingItself { Log.write("display sleep: the screens woke"); end(); return }
        let after = ProcessInfo.processInfo.systemUptime - sleptAt
        let input = SleepScreensRule.lastInput(mouseAgo: Self.ago(Self.mouseEvents), keyAgo: Self.ago(Self.keyEvents))
        let name = input == .key ? "a key press" : input == .pointer ? "a mouse move or click" : "no input it could see"
        guard SleepScreensRule.shouldSleepAgain(wokeAfter: after, input: input, alreadyRetried: retried) else {
            Log.write("display sleep: the screens woke \(String(format: "%.1f", after)) s after sleeping (\(name)); leaving them on")
            end(); return
        }
        retried = true
        Log.write("display sleep: the screens woke \(String(format: "%.1f", after)) s after sleeping (\(name)); putting them back to sleep once")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                let me = SleepScreens.shared
                if let why = DisplaySleep.now() { Log.write("display sleep: could not sleep them again: \(why)"); me.end() }
                else { me.sleptAt = ProcessInfo.processInfo.systemUptime }
            }
        }
    }

    /// Wakes the displays the way a key press would (a user-activity assertion, level local).
    private func wake(_ why: String) {
        wakingItself = true
        let r = IOPMAssertionDeclareUserActivity("Daylit: \(why)" as CFString, kIOPMUserActiveLocal, &assertion)
        Log.write("display sleep: \(why); waking the screens (IOPMAssertionDeclareUserActivity \(r == kIOReturnSuccess ? "ok" : "returned \(r)"))")
        if r != kIOReturnSuccess { wakingItself = false }
    }

    private func end() {
        asleep = false; wakingItself = false
        devices.sleepEnded()
        watcher?.stop(); watcher = nil
        if let o = observer { NSWorkspace.shared.notificationCenter.removeObserver(o); observer = nil }
    }

    private static let mouseEvents: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged]
    private static let keyEvents: [CGEventType] = [.keyDown, .flagsChanged]
    /// Seconds since the newest event of these types, nil when none is on record.
    private static func ago(_ types: [CGEventType]) -> Double? {
        let v = types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.filter { $0.isFinite && $0 >= 0 }
        return v.min()
    }
}

/// Tells when a keyboard or mouse connects or disconnects (IOHIDManager, matching by usage). The manager is never opened, so
/// it needs no Input Monitoring permission and sees no keystroke: it only hears devices come and go.
@MainActor final class HIDWatcher {
    private var manager: IOHIDManager?
    private let removed: (String, String) -> Void
    private let added: (String, String) -> Void
    /// What each device was called when it connected: a disconnecting device may no longer answer for its properties.
    private var known: [UInt: (id: String, name: String)] = [:]

    init(removed: @escaping (String, String) -> Void, added: @escaping (String, String) -> Void) { self.removed = removed; self.added = added }

    func start() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let page = kHIDPage_GenericDesktop
        let matching: [[String: Any]] = [[kIOHIDDeviceUsagePageKey: page, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard],
                                         [kIOHIDDeviceUsagePageKey: page, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse]]
        IOHIDManagerSetDeviceMatchingMultiple(m, matching as CFArray)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            MainActor.assumeIsolated { Unmanaged<HIDWatcher>.fromOpaque(ctx).takeUnretainedValue().came(device) }
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            MainActor.assumeIsolated { Unmanaged<HIDWatcher>.fromOpaque(ctx).takeUnretainedValue().went(device) }
        }, me)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = m
    }

    func stop() {
        guard let m = manager else { return }
        IOHIDManagerRegisterDeviceMatchingCallback(m, nil, nil); IOHIDManagerRegisterDeviceRemovalCallback(m, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = nil; known = [:]
    }

    /// The device's identity: its transport and serial number (a Bluetooth device's address), else its name and location.
    private static func identity(_ d: IOHIDDevice) -> (id: String, name: String) {
        func text(_ k: String) -> String? { (IOHIDDeviceGetProperty(d, k as CFString) as? CustomStringConvertible).map { "\($0)" } }
        let name = text(kIOHIDProductKey) ?? "A keyboard or mouse", transport = text(kIOHIDTransportKey) ?? "?"
        if let s = text(kIOHIDSerialNumberKey), !s.isEmpty { return ("\(transport)|\(s)", name) }
        return ("\(transport)|\(name)|\(text(kIOHIDLocationIDKey) ?? "")", name)
    }

    private func came(_ d: IOHIDDevice) {
        let who = Self.identity(d)
        known[UInt(bitPattern: Unmanaged.passUnretained(d).toOpaque())] = who
        added(who.id, who.name)
    }

    private func went(_ d: IOHIDDevice) {
        let key = UInt(bitPattern: Unmanaged.passUnretained(d).toOpaque())
        let who = known.removeValue(forKey: key) ?? Self.identity(d)
        removed(who.id, who.name)
    }
}
