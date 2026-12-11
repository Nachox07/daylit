// USB switch (macOS only): runs `uhubctl` and `ioreg`, keeps the remembered device-to-port mapping, and feeds the gear menu, the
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
    static func exec(_ path: String, _ args: [String], deadline: TimeInterval) -> (status: Int32, out: Data, err: String)? {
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
            Log.write("usb switch: \((path as NSString).lastPathComponent) gave no answer in \(Int(deadline)) s, stopped it")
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
        guard r.status == 0 else { return .failure(.init("uhubctl failed (exit \(r.status))" + (r.err.isEmpty ? "" : ": \(r.err)"))) }
        let hubs = UsbSwitch.parseStatus(String(decoding: r.out, as: UTF8.self))
        if hubs.isEmpty { return .failure(.init("uhubctl lists no hub whose ports can be switched")) }
        guard let i = exec("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-a"], deadline: 10), i.status == 0, let seen = UsbSwitch.parseIORegistry(i.out) else {
            return .failure(.init("Daylit could not read the USB devices from ioreg, so it cannot tell what else is on the ports; nothing was switched"))
        }
        return .success(Inventory(hubs: hubs, seen: seen))
    }

    /// Read-only, for Settings → USB Switch's list: the hubs and devices right now. Runs processes: call it off the main thread.
    static func setupInventory() -> Result<UsbInventory, UsbSwitch.UsbProblem> {
        guard let path = uhubctl else { return .failure(.init(missing)) }
        switch inventory(path) {
        case .success(let i): return .success(UsbInventory(hubs: i.hubs, seen: i.seen))
        case .failure(let f): return .failure(f)
        }
    }

    /// Whether this config could be switched: the write's own plan and last check (`plan`, then `checkWrite` over uhubctl's dry run
    /// of every target), without any `-a`. A failed or incomplete dry run is a refusal. Nothing is written. Off the main thread.
    static func canSave(_ c: UsbSwitchConfig) -> UsbSaveVerdict {
        switch plan(c) {
        case .failure(let f): return UsbSaveVerdict(reason: f.text)
        case .success(let p):
            for t in p.targets {
                if let d = checkWriteDetail(p, t, p.inv) { return UsbSaveVerdict(reason: d.message, foreign: d.foreign) }
            }
            return .ok
        }
    }

    private struct Plan {
        let path: String
        let targets: [UsbTarget]
        let devices: [String]      // what may sit on the ports: the configured devices
        let inv: Inventory
        let remember: UsbRemembered?   // a mapping found live that differs from the saved one; only a switch saves it
    }

    private static func readRemembered() -> UsbRemembered? { UsbSwitch.decode(try? Data(contentsOf: rememberedURL)) }

    /// Which ports to switch: the explicit ones, the devices' ports found now, or, when none of the devices is visible, the
    /// ones remembered from when they were on. Writes nothing.
    private static func plan(_ c: UsbSwitchConfig) -> Result<Plan, UsbSwitch.UsbProblem> {
        guard let path = uhubctl else { return .failure(.init(missing)) }
        let inv: Inventory
        switch inventory(path) { case .success(let i): inv = i; case .failure(let f): return .failure(f) }
        let devices = UsbSwitch.deviceIDs(c)
        // The same planning the setup pane's Save asks: one rule for what gets switched.
        switch UsbSwitch.plan(c, hubs: inv.hubs, seen: inv.seen, saved: readRemembered()) {
        case .failure(let f): return .failure(f)
        case .success(let r): return .success(Plan(path: path, targets: r.targets, devices: devices, inv: inv, remember: r.remember))
        }
    }

    /// uhubctl's own answer to the command without `-a`: every hub and port it would act on, both USB halves. Refuses when that
    /// includes anything that is not a configured device. (uhubctl shows a device only on a powered port, so on an off port this
    /// can only check what IORegistry still lists.)
    private static func checkWrite(_ p: Plan, _ t: UsbTarget, _ inv: Inventory) -> String? { checkWriteDetail(p, t, inv)?.message }

    private static func checkWriteDetail(_ p: Plan, _ t: UsbTarget, _ inv: Inventory) -> (message: String, foreign: UsbForeign?)? {
        guard let r = exec(p.path, ["-l", t.hub, "-p", t.ports.map(String.init).joined(separator: ",")], deadline: 10), r.status == 0 else {
            return ("uhubctl could not list what it would switch on hub \(t.hub); nothing was switched", nil)
        }
        return UsbSwitch.checkWriteDetail(t, dryRun: UsbSwitch.parseStatus(String(decoding: r.out, as: UTF8.self)), devices: p.devices, seen: inv.seen, all: inv.hubs)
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
            switch plan(c) {
            case .failure(let f): Log.write("usb switch: \(name): \(f.text)"); return Outcome(ok: false, message: f.text, state: nil)
            case .success(let p):
                guard case .success(let s) = UsbSwitch.state(of: p.targets, in: p.inv.hubs) else { return Outcome(ok: false, message: "could not read the port state", state: nil) }
                return Outcome(ok: true, message: "\(name) is \(word(s)) (\(describe(p.targets)))", state: s)
            }
        } ?? Outcome(ok: false, message: "another USB switch action is running", state: nil)
    }

    /// Switches the devices on or off (nil: the opposite of what they are now; mixed counts as off, so it goes on), then reads
    /// every hub back. `current` gives the config as it is right now: a change since the request cancels it before any write.
    static func set(_ c: UsbSwitchConfig, on want: Bool?, current: () -> UsbSwitchConfig?) -> Outcome {
        let name = UsbSwitch.displayName(c)
        return withLock(wait: 60) { setLocked(c, name: name, on: want, current: current) }
            ?? { Log.write("usb switch: \(name): another USB switch action is still running"); return Outcome(ok: false, message: "another USB switch action is still running", state: nil) }()
    }

    private static func setLocked(_ c: UsbSwitchConfig, name: String, on want: Bool?, current: () -> UsbSwitchConfig?) -> Outcome {
        func fail(_ why: String, _ state: UsbState? = nil) -> Outcome { Log.write("usb switch: \(name): \(why)"); return Outcome(ok: false, message: why, state: state) }
        let p: Plan
        switch plan(c) { case .success(let x): p = x; case .failure(let f): return fail(f.text) }
        guard case .success(let before) = UsbSwitch.state(of: p.targets, in: p.inv.hubs) else { return fail("could not read the port state") }
        let on = want ?? UsbSwitch.turnsOn(from: before)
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
        var failure: String?
        for t in p.targets {
            // Right before each write: the config, the layout and the foreign-device check again.
            if current() != c { failure = "the usbSwitch config changed; cancelled"; break }
            guard case .success(let fresh) = plan(c), fresh.targets == p.targets else { failure = "the USB layout changed while switching; stopped"; break }
            if let why = checkWrite(fresh, t, fresh.inv) { failure = why; break }
            let args = UsbSwitch.arguments(t, on: on)
            Log.write("usb switch: \(name): turning \(on ? "on" : "off") (uhubctl \(args.joined(separator: " ")))")
            guard let r = exec(p.path, args, deadline: 30) else { failure = "uhubctl did not finish turning \(on ? "on" : "off") \(describe([t]))"; break }
            guard r.status == 0 else { failure = "uhubctl failed (exit \(r.status)) for \(describe([t]))" + (r.err.isEmpty ? "" : ": \(r.err)"); break }
        }
        // Every hub is read back, also after a failure, so the menu shows what is true.
        var after: UsbState?
        if case .success(let i) = inventory(p.path), case .success(let s) = UsbSwitch.state(of: p.targets, in: i.hubs) { after = s }
        if let failure { return fail(failure, after) }
        guard let after else { return fail("could not read the port state afterwards") }
        guard after == goal else { return fail("asked for \(word(goal)) but the ports are \(word(after))", after) }
        // Devices take about 8 s to come back after "on"; the ports are powered at once.
        Log.write("usb switch: \(name) is \(word(after)) (\(describe(p.targets)))")
        return Outcome(ok: true, message: "\(name) is \(word(after))", state: after)
    }
}

/// The app side: the cached state for the menu, one action at a time off the main thread.
@MainActor final class UsbSwitchController: ObservableObject {
    static let shared = UsbSwitchController()
    @Published private(set) var state: UsbState?
    @Published private(set) var busy = false
    private(set) var config: UsbSwitchConfig?
    private var lastRefresh = Date.distantPast
    private var stateAt = Date.distantPast
    private let q = DispatchQueue(label: "usb-switch")
    private var watch: Timer?

    /// uhubctl can be installed or removed any time, with no menu open: look again when the app comes to the front and every 30 s, so
    /// ⌃⌥⌘U is registered or released without waiting for a menu or the pane's Check Again.
    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { UsbSwitchController.shared.recheckInstalled() }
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
    var menuTitle: String { UsbSwitch.menuTitle(name: name, state: state) }

    /// A new config: an invalid block is logged and the item is not offered.
    func configure(_ c: UsbSwitchConfig?) {
        var next = c
        if let c, let why = UsbSwitch.validate(c) { Log.write("usb switch: ignored: \(why)"); next = nil }
        guard next != config else { return }
        config = next; state = nil; lastRefresh = .distantPast
        recheckInstalled()
        refresh()
    }

    /// Looks for uhubctl again (the menu is built, or the user installed it and clicked Check Again) and registers or drops ⌃⌥⌘U.
    func recheckInstalled() {
        let now = UsbSwitchRun.uhubctl != nil
        if now != installed { installed = now; state = nil; lastRefresh = .distantPast }
        HotKeys.shared.want(11, enabled)
        if enabled { refresh() }
    }

    /// Reads the real state in the background, at most every 10 s (the menu asks each time it is built).
    func refresh() {
        guard enabled, let c = config, !busy, Date().timeIntervalSince(lastRefresh) > 10 else { return }
        lastRefresh = Date()
        q.async { let o = UsbSwitchRun.status(c); Task { @MainActor in if self.config == c, !self.busy { self.state = o.state; self.stateAt = Date() } } }
    }

    /// `on` nil: the opposite of the real state (the shortcut).
    func request(on: Bool?) {
        guard enabled, let c = config, !busy else { NSSound.beep(); return }
        busy = true
        q.async {
            let o = UsbSwitchRun.set(c, on: on, current: { DispatchQueue.main.sync { MainActor.assumeIsolated { UsbSwitchController.shared.config } } })
            Task { @MainActor in
                self.busy = false
                if self.config == c, let s = o.state { self.state = s; self.stateAt = Date() }
                self.lastRefresh = Date()
                if !o.ok { ScreenOff.report(o.message) }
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
        case .off: o = UsbSwitchRun.set(c, on: false, current: { Config.load().0.usbSwitch })
        case .on: o = UsbSwitchRun.set(c, on: true, current: { Config.load().0.usbSwitch })
        }
        if o.ok { print(o.message); return 0 }
        FileHandle.standardError.write(Data((o.message + "\n").utf8)); return 1
    }
}
