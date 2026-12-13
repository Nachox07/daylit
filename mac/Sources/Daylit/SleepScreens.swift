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
/// then watches for two things while they sleep. A wake within 2 s that no key press belongs to is put back to sleep once (a touch
/// or nudge right after the click). A keyboard or mouse that disconnected within a minute of the sleep and connects again wakes
/// them. Every timer and retry carries the sleep's session number: one from an earlier sleep does nothing.
@MainActor final class SleepScreens {
    static let shared = SleepScreens()

    /// True during the wait: the menu offers Cancel Sleep Screens and the menu-bar icon is a moon.
    private(set) var waiting = false
    private var timer: Timer?
    private var session = 0                      // bumped when a sleep starts and when one ends
    private var asleep = false                   // put to sleep by this class and not seen awake since
    private var sleptAt = 0.0                    // system uptime
    private var retried = false
    private var wakingItself = false             // the wake in progress is ours (a device came back)
    /// The config in use (Model's last good one), set at launch. Sleep Screens never reads the file itself.
    var configInUse: () -> Config? = { nil }
    private var devices = DeviceWake(enabled: false)
    private var watcher: HIDWatcher?
    private var observer: NSObjectProtocol?
    private var assertion = IOPMAssertionID(0)

    /// Choosing Sleep Screens from the shortcut: starts the wait, or cancels it when one is running. A menu item built during
    /// the wait calls `cancelWait()` and one built before it calls this with `cancelIfWaiting: false`, so a stale item never
    /// does the opposite of its title. With a wait of 0 the displays sleep at once.
    @discardableResult func request(cancelIfWaiting: Bool = true) -> SleepRequest {
        let config = configInUse() ?? Config()
        let delay = SleepScreensRule.settings(inUse: config).delay
        if waiting {
            guard cancelIfWaiting else { return .waiting(delay) }
            cancelWait(); return .cancelled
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

    /// Only cancels: does nothing when no wait is running.
    func cancelWait() {
        guard waiting else { return }
        timer?.invalidate(); timer = nil
        waiting = false; showWaiting(false)
        Log.write("display sleep: cancelled before the screens slept")
    }

    private func waitOver() {
        guard waiting else { return }
        timer = nil; waiting = false; showWaiting(false)
        _ = sleepNow(configInUse() ?? Config())
    }

    private func showWaiting(_ on: Bool) {
        guard let b = StatusController.shared?.item.button else { return }
        b.image = NSImage(systemSymbolName: on ? "moon.zzz" : "sun.max", accessibilityDescription: "Daylit")
        b.toolTip = on ? "Daylit: the screens go to sleep soon. Choose Sleep Screens again to cancel." : nil
    }

    /// Starts a sleep: the displays are asked off the main thread (pmset can take seconds), and watching starts once they slept.
    private func sleepNow(_ config: Config) -> SleepRequest {
        end()
        let id = session
        Task.detached {
            let why = DisplaySleep.now()
            await MainActor.run { SleepScreens.shared.slept(id, config, why) }
        }
        return .slept
    }

    private func slept(_ id: Int, _ config: Config, _ why: String?) {
        guard id == session else { return }   // ended or replaced while pmset ran
        if let why { Log.write("display sleep: \(why)"); NSSound.beep(); ScreenOff.report(why); return }
        asleep = true; retried = false; wakingItself = false
        sleptAt = ProcessInfo.processInfo.systemUptime
        devices = DeviceWake(enabled: config.wakeOnDevices)
        devices.sleepBegan()
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SleepScreens.shared.woke(id, at: ProcessInfo.processInfo.systemUptime) }
        }
        if config.wakeOnDevices {
            let w = HIDWatcher(removed: { [weak self] key, name in
                guard let self, self.asleep, id == self.session else { return }
                let after = ProcessInfo.processInfo.systemUptime - self.sleptAt
                self.devices.removed(key, afterSleep: after)
                if self.devices.armed.contains(key) { Log.write("display sleep: \(name) disconnected \(Int(after)) s after sleeping; the screens wake when it connects again") }
            }, added: { [weak self] key, name in
                guard let self, self.asleep, id == self.session, self.devices.added(key) else { return }
                self.wake("\(name) connected again")
            })
            w.start(); watcher = w
        }
        Log.write("display sleep: screens asleep; guard on for \(Int(SleepScreensRule.guardWindow)) s\(config.wakeOnDevices ? ", waking when a keyboard or mouse switched off within \(Int(DeviceWake.armWindow)) s comes back" : "")")
    }

    /// The screens came on at `wakeAt` (system uptime). The 2 s guard is measured to that moment; a short pause then lets the
    /// input that woke them be counted.
    private func woke(_ id: Int, at wakeAt: Double) {
        guard asleep, id == session else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { SleepScreens.shared.judge(id, wakeAt: wakeAt) } }
    }

    private func keyPressed(since wakeAt: Double) -> Bool {
        SleepScreensRule.keyDuringWake(keyAgo: Self.ago(Self.keyEvents), sinceWake: ProcessInfo.processInfo.systemUptime - wakeAt)
    }

    /// Within the guard window and no key press: back to sleep, once. Otherwise they stay on.
    private func judge(_ id: Int, wakeAt: Double) {
        guard asleep, id == session else { return }
        if wakingItself { Log.write("display sleep: the screens woke"); end(); return }
        let after = wakeAt - sleptAt
        let key = keyPressed(since: wakeAt)
        guard SleepScreensRule.shouldSleepAgain(wokeAfter: after, keyPressed: key, alreadyRetried: retried) else {
            Log.write("display sleep: the screens woke \(String(format: "%.1f", after)) s after sleeping (\(key ? "a key press" : "not within the guard or already retried")); leaving them on")
            end(); return
        }
        retried = true
        Log.write("display sleep: the screens woke \(String(format: "%.1f", after)) s after sleeping with no key press; putting them back to sleep once")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                let me = SleepScreens.shared
                guard me.asleep, id == me.session else { return }
                if me.keyPressed(since: wakeAt) { Log.write("display sleep: a key was pressed meanwhile; leaving the screens on"); me.end(); return }
                Task.detached {
                    let why = DisplaySleep.now()
                    await MainActor.run {
                        let me = SleepScreens.shared
                        guard id == me.session else { return }
                        if let why { Log.write("display sleep: could not sleep them again: \(why)"); me.end() }
                        else { me.sleptAt = ProcessInfo.processInfo.systemUptime }
                    }
                }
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

    /// Ends the watch of this sleep; anything still scheduled for it finds a newer session and does nothing.
    private func end() {
        session += 1
        asleep = false; wakingItself = false
        devices.sleepEnded()
        watcher?.stop(); watcher = nil
        if let o = observer { NSWorkspace.shared.notificationCenter.removeObserver(o); observer = nil }
    }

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
