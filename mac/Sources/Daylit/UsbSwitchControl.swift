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

    private struct Plan {
        let path: String
        let targets: [UsbTarget]
        let hubs: [UsbHub]
    }

    private static func hubs(_ path: String) -> Result<[UsbHub], UsbSwitch.UsbProblem> {
        guard let r = exec(path, [], deadline: 10) else { return .failure(.init("uhubctl did not answer")) }
        let hubs = UsbSwitch.parseStatus(String(decoding: r.out, as: UTF8.self))
        if hubs.isEmpty { return .failure(.init("uhubctl lists no hub whose ports can be switched" + (r.err.isEmpty ? "" : " (\(r.err))"))) }
        return .success(hubs)
    }

    /// Which ports to switch: the explicit ones, or the devices' ports found now, or the ones remembered from when they were on.
    private static func plan(_ c: UsbSwitchConfig, name: String) -> Result<Plan, UsbSwitch.UsbProblem> {
        guard let path = uhubctl else { return .failure(.init(missing)) }
        let hubs: [UsbHub]
        switch Self.hubs(path) { case .success(let h): hubs = h; case .failure(let f): return .failure(f) }
        if let t = UsbSwitch.explicitTarget(c) {
            if case .failure(let f) = UsbSwitch.state(of: [t], in: hubs) { return .failure(f) }
            return .success(Plan(path: path, targets: [t], hubs: hubs))
        }
        let devices = UsbSwitch.deviceIDs(c)
        var seen: [UsbSeen] = []
        if let r = exec("/usr/sbin/ioreg", ["-p", "IOUSB", "-l", "-a"], deadline: 10), r.status == 0, let s = UsbSwitch.parseIORegistry(r.out) { seen = s }
        else { Log.write("usb switch: \(name): could not read the USB devices from ioreg") }
        switch UsbSwitch.resolve(devices: devices, seen: seen, hubs: hubs) {
        case .refused(let why):
            return .failure(.init(why))
        case .targets(let t):
            let r = UsbRemembered(devices: UsbSwitch.key(devices), targets: t)
            if UsbSwitch.decode(try? Data(contentsOf: rememberedURL)) != r {
                do {
                    try FileManager.default.createDirectory(at: rememberedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try UsbSwitch.encode(r).write(to: rememberedURL, options: .atomic)
                    Log.write("usb switch: \(name): remembered \(describe(t))")
                } catch { Log.write("usb switch: \(name): could not save usb-switch.json: \(error.localizedDescription)") }
            }
            return .success(Plan(path: path, targets: t, hubs: hubs))
        case .notSeen(let ids):
            guard let r = UsbSwitch.decode(try? Data(contentsOf: rememberedURL)), r.devices == UsbSwitch.key(devices) else {
                return .failure(.init("Daylit cannot see \(ids.joined(separator: ", ")) on USB and has not seen it on yet. Plug it in once, or set hub and ports under usbSwitch in config.json."))
            }
            if let why = UsbSwitch.recheck(r, seen: seen, hubs: hubs) { return .failure(.init(why)) }
            return .success(Plan(path: path, targets: r.targets, hubs: hubs))
        }
    }

    static func describe(_ t: [UsbTarget]) -> String {
        t.map { "hub \($0.hub) port\($0.ports.count == 1 ? "" : "s") \($0.ports.map(String.init).joined(separator: ","))" }.joined(separator: ", ")
    }

    private static func word(_ s: UsbState) -> String { s == .on ? "on" : s == .off ? "off" : "partly on" }

    /// The real state, from uhubctl's own port status.
    static func status(_ c: UsbSwitchConfig) -> Outcome {
        let name = UsbSwitch.displayName(c)
        switch plan(c, name: name) {
        case .failure(let f): Log.write("usb switch: \(name): \(f.text)"); return Outcome(ok: false, message: f.text, state: nil)
        case .success(let p):
            guard case .success(let s) = UsbSwitch.state(of: p.targets, in: p.hubs) else { return Outcome(ok: false, message: "could not read the port state", state: nil) }
            return Outcome(ok: true, message: "\(name) is \(word(s)) (\(describe(p.targets)))", state: s)
        }
    }

    /// Switches the devices on or off (nil: the opposite of what they are now), then reads the state back.
    static func set(_ c: UsbSwitchConfig, on want: Bool?) -> Outcome {
        let name = UsbSwitch.displayName(c)
        func fail(_ why: String, _ state: UsbState? = nil) -> Outcome { Log.write("usb switch: \(name): \(why)"); return Outcome(ok: false, message: why, state: state) }
        switch plan(c, name: name) {
        case .failure(let f): return fail(f.text)
        case .success(let p):
            guard case .success(let before) = UsbSwitch.state(of: p.targets, in: p.hubs) else { return fail("could not read the port state") }
            let on = want ?? (before != .on)
            let goal: UsbState = on ? .on : .off
            if before == goal { Log.write("usb switch: \(name) is already \(word(goal))"); return Outcome(ok: true, message: "\(name) is already \(word(goal))", state: goal) }
            for t in p.targets {
                let args = UsbSwitch.arguments(t, on: on)
                Log.write("usb switch: \(name): turning \(on ? "on" : "off") (uhubctl \(args.joined(separator: " ")))")
                guard let r = exec(p.path, args, deadline: 30) else { return fail("uhubctl did not finish turning \(on ? "on" : "off") \(describe([t]))") }
                guard r.status == 0 else { return fail("uhubctl failed (exit \(r.status)) for \(describe([t]))" + (r.err.isEmpty ? "" : ": \(r.err)")) }
            }
            guard case .success(let h) = hubs(p.path), case .success(let after) = UsbSwitch.state(of: p.targets, in: h) else { return fail("could not read the port state afterwards") }
            guard after == goal else { return fail("asked for \(word(goal)) but the ports are \(word(after))", after) }
            // Devices take about 8 s to come back after "on"; the ports are powered at once.
            Log.write("usb switch: \(name) is \(word(after)) (\(describe(p.targets)))")
            return Outcome(ok: true, message: "\(name) is \(word(after))", state: after)
        }
    }
}

/// The app side: the cached state for the menu, one action at a time off the main thread.
@MainActor final class UsbSwitchController: ObservableObject {
    static let shared = UsbSwitchController()
    @Published private(set) var state: UsbState?
    @Published private(set) var busy = false
    private(set) var config: UsbSwitchConfig?
    private var lastRefresh = Date.distantPast
    private let q = DispatchQueue(label: "usb-switch")

    var enabled: Bool { config != nil }
    var name: String { config.map(UsbSwitch.displayName) ?? UsbSwitch.defaultName }
    var menuTitle: String { UsbSwitch.menuTitle(name: name, state: state) }

    /// A new config: an invalid block is logged and the item is not offered.
    func configure(_ c: UsbSwitchConfig?) {
        var next = c
        if let c, let why = UsbSwitch.validate(c) { Log.write("usb switch: ignored: \(why)"); next = nil }
        guard next != config else { return }
        config = next; state = nil; lastRefresh = .distantPast
        HotKeys.shared.want(11, enabled)
        refresh()
    }

    /// Reads the real state in the background, at most every 10 s (the menu asks each time it is built).
    func refresh() {
        guard let c = config, !busy, Date().timeIntervalSince(lastRefresh) > 10 else { return }
        lastRefresh = Date()
        q.async { let o = UsbSwitchRun.status(c); Task { @MainActor in if self.config == c, !self.busy { self.state = o.state } } }
    }

    /// `on` nil: the opposite of the real state (the shortcut).
    func request(on: Bool?) {
        guard let c = config, !busy else { NSSound.beep(); return }
        busy = true
        q.async {
            let o = UsbSwitchRun.set(c, on: on)
            Task { @MainActor in
                self.busy = false
                if self.config == c { self.state = o.state ?? self.state }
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
        case .off: o = UsbSwitchRun.set(c, on: false)
        case .on: o = UsbSwitchRun.set(c, on: true)
        }
        if o.ok { print(o.message); return 0 }
        FileHandle.standardError.write(Data((o.message + "\n").utf8)); return 1
    }
}
