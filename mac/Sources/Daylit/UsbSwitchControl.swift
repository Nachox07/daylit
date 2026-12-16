// USB Power (macOS only, config key `usbSwitch`): runs `uhubctl` and `ioreg`, keeps the remembered device-to-port mapping, and feeds the gear menu, the
// shortcut and `Daylit --usb`. The decisions (parsing, which port, which state) are in DaylitCore/UsbSwitch.swift.
// Daylit leaves the ports as they are when it quits: the user may want the devices off. Only the user's next switch changes them.
import AppKit
import DaylitCore

/// The work, with no main-actor state: callers run it off the main thread (uhubctl takes seconds).
enum UsbSwitchRun {
    struct Outcome {
        let ok: Bool
        let message: String
        let state: UsbState?
        /// Set when a turn-off takes a network adapter down (UsbSwitch.networkWarning). Not a failure.
        var warning: String? = nil
        /// uhubctl found no hub at all: the Mac is not connected to it (as opposed to a failed read).
        var hubMissing = false
    }

    /// Writes a repeating status failure once; a success after it writes one line. The timer reads the status every 30 s.
    private static let statusGate = NSLock()
    nonisolated(unsafe) private static var statusLog = FailureGate()
    private static func noteStatus(_ name: String, failure: String?) {
        statusGate.lock(); defer { statusGate.unlock() }
        if let failure { if statusLog.failed(failure) { Log.write("usb switch: \(name): \(failure)") } }
        else if statusLog.recovered() { Log.write("usb switch: \(name): reachable again") }
    }

    /// The USB devices ioreg lists right now, as a short fingerprint. A cheap look; nil when it cannot be read.
    nonisolated(unsafe) private static var fingerprintLog = FailureGate()
    static func usbFingerprint() -> String? {
        guard let i = exec("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-a"], deadline: 10, quiet: true), i.status == 0, let seen = UsbSwitch.parseIORegistry(i.out) else {
            statusGate.lock(); defer { statusGate.unlock() }
            if fingerprintLog.failed("unreadable") { Log.write("usb switch: could not read the USB devices from ioreg for the quick check; asking uhubctl each time") }
            return nil
        }
        statusGate.lock(); _ = fingerprintLog.recovered(); statusGate.unlock()
        return UsbSwitch.fingerprint(seen)
    }

    static let paths = ["/opt/homebrew/bin/uhubctl", "/usr/local/bin/uhubctl"]
    static var uhubctl: String? { paths.first { FileManager.default.isExecutableFile(atPath: $0) } }
    static let missing = "uhubctl is not installed (looked in \(paths.joined(separator: " and "))). Install it with: brew install uhubctl"

    static var rememberedURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Daylit/usb-switch.json")
    }

    /// Collects a pipe's bytes on a background thread (a full pipe would block the program).
    private final class Drain: @unchecked Sendable {
        private(set) var data = Data()
        let done = DispatchSemaphore(value: 0)
        init(_ pipe: Pipe) {
            DispatchQueue.global(qos: .utility).async { [self] in data = pipe.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        }
    }

    /// Runs a program with a deadline. Output and exit status, or nil when it did not start or did not finish in time (stopped).
    static func exec(_ path: String, _ args: [String], deadline: TimeInterval, quiet: Bool = false) -> (status: Int32, out: Data, err: String)? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return nil }
        let o = Drain(out), e = Drain(err)
        if exited.wait(timeout: .now() + deadline) == .timedOut {
            p.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL); exited.wait() }
            if !quiet { Log.write("usb switch: \((path as NSString).lastPathComponent) gave no answer in \(Int(deadline)) s, stopped it") }
            return nil
        }
        _ = e.done.wait(timeout: .now() + 1)
        guard o.done.wait(timeout: .now() + 1) == .success else { return nil }
        return (p.terminationStatus, o.data, String(decoding: e.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// What uhubctl and ioreg show right now. Both must answer: a partial inventory could hide a device that would go down too.
    private struct Inventory {
        let hubs: [UsbHub]
        let seen: [UsbSeen]
    }

    private static func inventory(_ path: String) -> Result<Inventory, UsbSwitch.UsbProblem> {
        guard let r = exec(path, [], deadline: 10) else { return .failure(.init("uhubctl did not answer")) }
        guard r.status == 0 else { return .failure(UsbSwitch.listFailure(status: r.status, stderr: r.err)) }
        let hubs = UsbSwitch.parseStatus(String(decoding: r.out, as: UTF8.self))
        if hubs.isEmpty { return .failure(.init("uhubctl lists no hub whose ports can be switched", noHub: true)) }
        guard let i = exec("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-a"], deadline: 10), i.status == 0, let seen = UsbSwitch.parseIORegistry(i.out) else {
            return .failure(.init("Daylit could not read the USB devices from ioreg, so it cannot tell what else is on the ports; nothing was switched"))
        }
        // The IOService view has the interfaces and drivers that tell a network adapter. Best effort: without it the product name still counts.
        var places = Set<String>()
        if let n = exec("/usr/sbin/ioreg", ["-r", "-c", "IOUSBHostDevice", "-l", "-a"], deadline: 10), n.status == 0, let l = UsbSwitch.parseNetworkLocations(n.out) { places = l }
        else { Log.write("usb switch: could not read the network adapters from ioreg; going by product names") }
        return .success(Inventory(hubs: hubs, seen: UsbSwitch.markNetwork(seen, locations: places)))
    }

    /// Read-only, for Settings → USB Power's list: the hubs and devices right now. Runs processes: call it off the main thread.
    static func setupInventory() -> Result<UsbInventory, UsbSwitch.UsbProblem> {
        guard let path = uhubctl else { return .failure(.init(missing)) }
        switch inventory(path) {
        case .success(let i): return .success(UsbInventory(hubs: i.hubs, seen: i.seen))
        case .failure(let f): return .failure(f)
        }
    }

    /// The configured devices that IORegistry still lists although uhubctl says their ports are off (the leftover `discountStale` drops),
    /// so they must not count as attached. Read-only (uhubctl's plain listing and ioreg). nil when nothing could be read. Off the main thread.
    static func staleDevices(_ c: UsbSwitchConfig) -> Set<String>? {
        guard let path = uhubctl, case .success(let inv) = inventory(path) else { return nil }
        let devices = UsbSwitch.deviceIDs(c)
        let kept = Set(UsbSwitch.discountStale(seen: inv.seen, devices: devices, saved: readRemembered(), hubs: inv.hubs).map(\.id))
        return Set(inv.seen.map(\.id)).intersection(devices).subtracting(kept)
    }

    /// Whether this config could be switched: the write's own plan and last check (`plan`, then `checkWrite` over uhubctl's dry run
    /// of every target), without any `-a`. A failed or incomplete dry run is a refusal. Nothing is written. Off the main thread.
    static func canSave(_ c: UsbSwitchConfig) -> UsbSaveVerdict {
        switch plan(c) {
        case .failure(let f): return UsbSaveVerdict(reason: f.text, foreign: f.foreign)
        case .success(let p):
            var adapters: [UsbNetworkAdapter] = []
            for t in p.targets {
                switch dryRun(p, t) {
                case .failure(let f): return UsbSaveVerdict(reason: f.text)
                case .success(let dry):
                    if let d = UsbSwitch.checkWriteDetail(t, dryRun: dry, devices: p.devices, seen: p.inv.seen, all: p.inv.hubs) { return UsbSaveVerdict(reason: d.message, foreign: d.foreign, networkAdapters: UsbSwitch.networkAdapters(in: dry, seen: p.inv.seen)) }
                    for a in UsbSwitch.networkAdapters(in: dry, seen: p.inv.seen) where !adapters.contains(a) { adapters.append(a) }
                }
            }
            return UsbSaveVerdict(networkAdapters: adapters)
        }
    }

    /// The network adapters a turn-off of this config would take down, from the same dry runs the write uses. Read-only.
    static func networkAdapters(_ c: UsbSwitchConfig) -> [UsbNetworkAdapter] { canSave(c).networkAdapters }

    private struct Plan {
        let path: String
        let targets: [UsbTarget]
        let devices: [String]      // what may sit on the ports: the configured devices
        let inv: Inventory
        let remember: UsbRemembered?   // a mapping found live that differs from the saved one; only a switch saves it
        var restored = false           // the ports are the remembered ones, used because normal planning refused: only for turning ON
    }

    private static func readRemembered() -> UsbRemembered? { UsbSwitch.decode(try? Data(contentsOf: rememberedURL)) }

    /// Which ports to switch: the explicit ones, the devices' ports found now, or, when none of the devices is visible, the
    /// ones remembered from when they were on. Writes nothing.
    private static func plan(_ c: UsbSwitchConfig, restore: Bool = false) -> Result<Plan, UsbSwitch.UsbProblem> {
        guard let path = uhubctl else { return .failure(.init(missing)) }
        let inv: Inventory
        switch inventory(path) { case .success(let i): inv = i; case .failure(let f): return .failure(f) }
        let devices = UsbSwitch.deviceIDs(c)
        // The same planning the setup pane's Save asks: one rule for what gets switched.
        switch UsbSwitch.plan(c, hubs: inv.hubs, seen: inv.seen, saved: readRemembered()) {
        case .failure(let f):
            // Part of the selection can vanish once its port is off (two hubs): turning back on goes by the remembered ports.
            if restore, case .success(let t) = UsbSwitch.planForRestore(c, hubs: inv.hubs, saved: readRemembered()) {
                return .success(Plan(path: path, targets: t, devices: devices, inv: inv, remember: nil, restored: true))
            }
            return .failure(f)
        case .success(let r): return .success(Plan(path: path, targets: r.targets, devices: devices, inv: inv, remember: r.remember))
        }
    }

    /// uhubctl's own answer to the command without `-a`: every hub and port it would act on, both USB halves. Refuses when that
    /// includes anything that is not a configured device. (uhubctl shows a device only on a powered port, so on an off port this
    /// can only check what IORegistry still lists.)
    private static func checkWrite(_ p: Plan, _ t: UsbTarget, _ inv: Inventory) -> String? {
        switch dryRun(p, t) {
        case .failure(let f): return f.text
        case .success(let dry): return UsbSwitch.checkWriteDetail(t, dryRun: dry, devices: p.devices, seen: inv.seen, all: inv.hubs)?.message
        }
    }

    private static func dryRun(_ p: Plan, _ t: UsbTarget) -> Result<[UsbHub], UsbSwitch.UsbProblem> {
        guard let r = exec(p.path, ["-l", t.hub, "-p", t.ports.map(String.init).joined(separator: ",")], deadline: 10), r.status == 0 else {
            return .failure(.init("uhubctl could not list what it would switch on hub \(t.hub); nothing was switched"))
        }
        return .success(UsbSwitch.parseStatus(String(decoding: r.out, as: UTF8.self)))
    }

    static func describe(_ t: [UsbTarget]) -> String {
        t.map { "hub \($0.hub) port\($0.ports.count == 1 ? "" : "s") \($0.ports.map(String.init).joined(separator: ","))" }.joined(separator: ", ")
    }

    private static func word(_ s: UsbState) -> String { s == .on ? "on" : s == .off ? "off" : "partly on" }

    /// One switch at a time across the app and the command line: a lock file in Daylit's state folder.
    private static func withLock<T>(wait: TimeInterval, _ body: () -> T) -> T? {
        let dir = rememberedURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.appendingPathComponent("usb-switch.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let end = Date().addingTimeInterval(wait)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Date() > end { return nil }
            Thread.sleep(forTimeInterval: 0.1)
        }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    /// The real state, from uhubctl's own port status. Writes nothing.
    static func status(_ c: UsbSwitchConfig) -> Outcome {
        let name = UsbSwitch.displayName(c)
        return withLock(wait: 3) {
            switch plan(c, restore: true) {
            case .failure(let f): noteStatus(name, failure: f.text); return Outcome(ok: false, message: f.text, state: nil, hubMissing: f.noHub)
            case .success(let p):
                guard case .success(let s) = UsbSwitch.state(of: p.targets, in: p.inv.hubs) else { noteStatus(name, failure: "could not read the port state"); return Outcome(ok: false, message: "could not read the port state", state: nil) }
                noteStatus(name, failure: nil)
                return Outcome(ok: true, message: "\(name) is \(word(s)) (\(describe(p.targets)))", state: s)
            }
        } ?? Outcome(ok: false, message: "another USB switch action is running", state: nil)
    }

    /// Switches the devices on or off (nil: the opposite of what they are now; mixed counts as off, so it goes on), then reads
    /// every hub back. `current` gives the config as it is right now: a change since the request cancels it before any write.
    /// `warn` is told, before any port is touched, when a turn-off takes a network adapter down (the command line prints it).
    static func set(_ c: UsbSwitchConfig, on want: Bool?, current: () -> UsbSwitchConfig?, warn: (String) -> Void = { _ in }) -> Outcome {
        let name = UsbSwitch.displayName(c)
        return withLock(wait: 60) { setLocked(c, name: name, on: want, current: current, warn: warn) }
            ?? { Log.write("usb switch: \(name): another USB switch action is still running"); return Outcome(ok: false, message: "another USB switch action is still running", state: nil) }()
    }

    private static func setLocked(_ c: UsbSwitchConfig, name: String, on want: Bool?, current: () -> UsbSwitchConfig?, warn: (String) -> Void) -> Outcome {
        func fail(_ why: String, _ state: UsbState? = nil) -> Outcome { Log.write("usb switch: \(name): \(why)"); return Outcome(ok: false, message: why, state: state) }
        let p: Plan
        switch plan(c, restore: want != false) { case .success(let x): p = x; case .failure(let f): return fail(f.text) }
        guard case .success(let before) = UsbSwitch.state(of: p.targets, in: p.inv.hubs) else { return fail("could not read the port state") }
        let on = want ?? UsbSwitch.turnsOn(from: before)
        if p.restored && !on { return fail("Daylit can only see part of these devices now, so it will not guess which ports to turn off; turn them on first") }
        let goal: UsbState = on ? .on : .off
        if before == goal { Log.write("usb switch: \(name) is already \(word(goal))"); return Outcome(ok: true, message: "\(name) is already \(word(goal))", state: goal) }
        // The mapping is saved before power goes off: with the devices off nothing can find the ports again. No save, no off.
        if let r = p.remember {
            do {
                try FileManager.default.createDirectory(at: rememberedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try UsbSwitch.encode(r).write(to: rememberedURL, options: .atomic)
                Log.write("usb switch: \(name): remembered \(describe(r.targets))")
            } catch {
                if !on { return fail("could not save usb-switch.json (\(error.localizedDescription)), so turning off would lose the ports; nothing was switched") }
                Log.write("usb switch: \(name): could not save usb-switch.json: \(error.localizedDescription)")
            }
        }
        // A turn-off that takes a network adapter down goes ahead (the user confirmed it when saving), but says so first.
        var warning: String?
        if !on {
            var found: [UsbNetworkAdapter] = []
            var unknown = false
            for t in p.targets {
                if case .success(let dry) = dryRun(p, t) { for a in UsbSwitch.networkAdapters(in: dry, seen: p.inv.seen) where !found.contains(a) { found.append(a) } }
                else { unknown = true }
            }
            if let w = UsbSwitch.networkWarning(found) ?? (unknown ? UsbSwitch.networkUnknownWarning : nil) { warning = w; Log.write("usb switch: \(name): \(w)"); warn(w) }
        }
        var failure: String?
        var done: [UsbTarget] = []
        for t in p.targets {
            // Right before each write: the config, the layout and the foreign-device check again.
            if current() != c { failure = "the usbSwitch config changed; cancelled"; break }
            guard case .success(let fresh) = plan(c, restore: p.restored), fresh.targets == p.targets else { failure = "the USB layout changed while switching; stopped"; break }
            if let why = checkWrite(fresh, t, fresh.inv) { failure = why; break }
            let args = UsbSwitch.arguments(t, on: on)
            Log.write("usb switch: \(name): turning \(on ? "on" : "off") (uhubctl \(args.joined(separator: " ")))")
            guard let r = exec(p.path, args, deadline: 30) else { failure = "uhubctl did not finish turning \(on ? "on" : "off") \(describe([t]))"; break }
            guard r.status == 0 else { failure = "uhubctl failed (exit \(r.status)) for \(describe([t]))" + (r.err.isEmpty ? "" : ": \(r.err)"); break }
            done.append(t)
        }
        // Part-way: say which ports did switch, so the way back is clear (Turn On restores them all).
        if let f = failure, !done.isEmpty, done.count < p.targets.count {
            failure = f + ". Already switched \(on ? "on" : "off"): \(describe(done))" + (on ? "" : ". Turn On restores everything")
        }
        // Every hub is read back, also after a failure, so the menu shows what is true.
        var after: UsbState?
        if case .success(let i) = inventory(p.path), case .success(let s) = UsbSwitch.state(of: p.targets, in: i.hubs) { after = s }
        if let failure { return fail(failure, after) }
        guard let after else { return fail("could not read the port state afterwards") }
        guard after == goal else { return fail("asked for \(word(goal)) but the ports are \(word(after))", after) }
        // Devices take about 8 s to come back after "on"; the ports are powered at once.
        Log.write("usb switch: \(name) is \(word(after)) (\(describe(p.targets)))")
        return Outcome(ok: true, message: "\(name) is \(word(after))", state: after, warning: warning)
    }
}

/// The app side: the cached state for the menu, one action at a time off the main thread.
@MainActor final class UsbSwitchController: ObservableObject {
    static let shared = UsbSwitchController()
    @Published private(set) var state: UsbState?
    @Published private(set) var busy = false
    /// The last read of the state failed (nothing is known), as opposed to not having read yet.
    @Published private(set) var readFailed = false
    private(set) var config: UsbSwitchConfig?
    private var lastRefresh = Date.distantPast
    private var stateAt = Date.distantPast
    private let q = DispatchQueue(label: "usb-switch")
    private var watch: Timer?
    /// While uhubctl finds no hub: what ioreg listed then. The 30 s timer asks uhubctl again only when it changes.
    private let probe = MissingHubProbe()

    /// uhubctl can be installed or removed any time, with no menu open: look again when the app comes to the front and every 30 s, so
    /// ⌃⌥⌘U is registered or released without waiting for a menu or the pane's Check Again.
    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UsbSwitchController.shared.recheckInstalled() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UsbSwitchController.shared.invalidateProbe() }
        }
        watch = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { UsbSwitchController.shared.recheckInstalled() }
        }
    }

    /// uhubctl is installed. Without it the item and the shortcut are not offered, even when configured.
    @Published private(set) var installed = UsbSwitchRun.uhubctl != nil
    var enabled: Bool { config != nil && installed }
    var name: String { config.map(UsbSwitch.displayName) ?? UsbSwitch.defaultName }
    /// The state shown was read a moment ago and nothing has changed it since: only then may a menu item say what the shortcut will do.
    var stateIsFresh: Bool { state != nil && !busy && Date().timeIntervalSince(stateAt) < 15 }
    var menuTitle: String { UsbSwitch.menuTitle(name: name, state: state, readFailed: readFailed) }
    var menuAction: UsbSwitch.MenuAction { UsbSwitch.menuAction(state: state, readFailed: readFailed) }

    /// Look at the state again now, whatever the 10 s limit says (the neutral menu item asks for this).
    func lookAgain() { lastRefresh = .distantPast; probe.invalidate(); refresh() }

    /// A new config: an invalid block is logged and the item is not offered.
    func configure(_ c: UsbSwitchConfig?) {
        var next = c
        if let c, let why = UsbSwitch.validate(c) { Log.write("usb switch: ignored: \(why)"); next = nil }
        guard next != config else { return }
        config = next; state = nil; readFailed = false; lastRefresh = .distantPast; probe.invalidate()
        recheckInstalled()
        refresh()
    }

    /// Looks for uhubctl again (the menu is built, or the user installed it and clicked Check Again) and registers or drops ⌃⌥⌘U.
    func recheckInstalled() {
        let now = UsbSwitchRun.uhubctl != nil
        if now != installed { installed = now; state = nil; readFailed = false; lastRefresh = .distantPast; probe.invalidate() }
        HotKeys.shared.want(11, enabled)
        if enabled { refresh() }
    }

    /// Reads the real state in the background, at most every 10 s (the menu asks each time it is built).
    func refresh() {
        guard enabled, let c = config, !busy, Date().timeIntervalSince(lastRefresh) > 10 else { return }
        lastRefresh = Date()
        let probe = probe
        q.async {
            var o: UsbSwitchRun.Outcome?
            probe.refresh(now: ProcessInfo.processInfo.systemUptime, readFingerprint: { UsbSwitchRun.usbFingerprint() }, runStatus: {
                o = UsbSwitchRun.status(c); return o?.hubMissing ?? false
            })
            guard let o else { return }   // the hub is still missing and nothing changed: nothing to update
            Task { @MainActor in if self.config == c, !self.busy { self.state = o.state; self.readFailed = o.state == nil; self.stateAt = Date() } }
        }
    }

    /// The menu opened, the Mac woke, power came back or a switch finished: the hub may have changed, so uhubctl is asked again.
    func invalidateProbe(askNow: Bool = true) { probe.invalidate(); if askNow { lastRefresh = .distantPast } }

    /// A turn-off that takes a network adapter down says so once per adapter set (the user already confirmed it when saving).
    private static func firstTimeFor(_ warning: String) -> Bool {
        let key = "usbNetworkNoticed:" + warning
        if UserDefaults.standard.bool(forKey: key) { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

    /// `on` nil: the opposite of the real state (the shortcut). `done` is told whether the switch went through (Remove asks).
    /// `expecting`: the config the caller showed the user; when the controller's has changed since (the file was edited elsewhere),
    /// nothing is switched.
    func request(on: Bool?, expecting: UsbSwitchConfig? = nil, done: ((Bool) -> Void)? = nil) {
        if let expecting, expecting != config {
            ScreenOff.report("The USB Power settings changed since this window was opened. Close and reopen Settings, then try again.")
            done?(false); return
        }
        guard enabled, let c = config, !busy else { NSSound.beep(); done?(false); return }
        busy = true
        q.async {
            let o = UsbSwitchRun.set(c, on: on, current: { DispatchQueue.main.sync { MainActor.assumeIsolated { UsbSwitchController.shared.config } } })
            Task { @MainActor in
                self.busy = false
                if self.config == c, let s = o.state { self.state = s; self.stateAt = Date() }
                self.lastRefresh = Date(); self.probe.invalidate()
                if !o.ok { ScreenOff.report(o.message) }
                else if let w = o.warning, Self.firstTimeFor(w) {
                    let a = NSAlert(); a.messageText = "\(o.message)"; a.informativeText = w; a.runModal()
                }
                done?(o.ok)
            }
        }
    }
}

/// `Daylit --usb status | off | on`: runs in the command line process; the ports keep their state when it ends.
enum UsbSwitchClient {
    static func run(_ args: [String]) -> Int32 {
        let action: UsbSwitch.Action
        switch UsbSwitch.parse(args) {
        case .success(let a): action = a
        case .failure(let e): FileHandle.standardError.write(Data((e.text + "\n").utf8)); return 2
        }
        let (cfg, problem) = Config.load()
        guard let c = cfg.usbSwitch else {
            FileHandle.standardError.write(Data("no usbSwitch block in \(Config.displayPath)\(problem.map { " (\($0))" } ?? "")\n".utf8)); return 1
        }
        if let why = UsbSwitch.validate(c) { FileHandle.standardError.write(Data((why + "\n").utf8)); return 1 }
        let o: UsbSwitchRun.Outcome
        switch action {
        case .status: o = UsbSwitchRun.status(c)
        case .off: o = UsbSwitchRun.set(c, on: false, current: { Config.load().0.usbSwitch }, warn: { FileHandle.standardError.write(Data(("warning: " + $0 + "\n").utf8)) })
        case .on: o = UsbSwitchRun.set(c, on: true, current: { Config.load().0.usbSwitch })
        }
        if o.ok { print(o.message); return 0 }
        FileHandle.standardError.write(Data((o.message + "\n").utf8)); return 1
    }
}
