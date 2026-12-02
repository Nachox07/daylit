// TV mode (macOS only): `Daylit --tv on|off|status` for a streaming host's prep commands. The running app
// makes a 16:9 virtual screen, makes it the main screen and mirrors the physical monitors onto it, so
// every window shows on the TV; the monitors are dimmed first and automatic brightness stops. The
// display change is made "for this app only", so macOS undoes it by itself if Daylit quits or crashes,
// and the virtual screen goes away with the process. Nothing here runs while TV mode is off.
// Decisions: DaylitCore/TV.swift. Windows has no twin: streaming hosts there bring their own screen.
import AppKit
import CoreGraphics
import DaylitCore
import VirtualDisplay

// MARK: the app side

@MainActor final class TVMode {
    static let shared = TVMode()
    weak var model: Daylit?

    private var screen: DLVirtualScreen?
    private var watch: DispatchSourceProcess?
    /// Answers by request id: the command line repeats a request until it hears back, and must get the same answer.
    private var answered: [String: TV.Answer] = [:]
    /// A turn-on is under way; an `off` that arrives meanwhile cancels it when it finishes.
    private var starting = false, cancelStart = false
    /// Monitors were dimmed and automatic brightness stopped: `off` must give them back.
    private var active = false

    var isOn: Bool { screen != nil }
    var displayID: CGDirectDisplayID? { screen?.displayID }

    /// Listens for requests from the command line. A distributed-notification observer costs nothing while idle.
    func listen() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name(TV.requestName), object: nil, queue: .main) { n in
            guard let r = n.userInfo.flatMap(TV.Request.init) else { return }
            Task { @MainActor in await TVMode.shared.handle(r) }
        }
    }

    func handle(_ r: TV.Request) async {
        if let a = answered[r.id] { send(a); return }
        if starting { if r.command == .off { cancelStart = true }; return }   // asked again after the answer
        let a: TV.Answer
        switch r.command {
        case .status: a = TV.Answer(id: r.id, ok: true, message: isOn ? "on" : "off")
        case .off: off("asked"); a = TV.Answer(id: r.id, ok: true, message: "off")
        case .on:
            starting = true; cancelStart = false
            let problem = await on(watch: r.watch)
            starting = false
            a = TV.Answer(id: r.id, ok: problem == nil, message: problem ?? "on")
        }
        if answered.count > 32 { answered.removeAll() }
        answered[r.id] = a
        send(a)
    }

    private func send(_ a: TV.Answer) {
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(TV.answerName), object: nil, userInfo: a.userInfo, deliverImmediately: true)
    }

    /// Nil when TV mode is on; otherwise why not, with everything undone.
    private func on(watch pid: Int32?) async -> String? {
        if isOn { if let pid { _ = setWatch(pid) }; return nil }   // already on: also follow the newest caller
        guard DLVirtualScreen.available() else { return "this macOS has no virtual screen support" }
        if let pid, !setWatch(pid) { return "the program that asked (pid \(pid)) has already exited" }
        active = true
        // Dim first: once mirrored, the monitors are no longer screens of their own.
        await model?.tvStart()
        let want = TV.Mode.tv
        guard let s = DLVirtualScreen(name: TV.screenName, width: UInt32(want.width), height: UInt32(want.height),
                                      refreshRate: want.refresh, hiDPI: want.hiDPI) else { return fail("macOS did not create the virtual screen") }
        screen = s
        let vid = s.displayID
        guard await waitFor(seconds: 3, { activeDisplays().contains(vid) }) else { return fail("the virtual screen did not come up") }
        guard configure(vid) else { return fail("macOS refused to make the virtual screen main") }
        let right = await waitFor(seconds: 3) { CGDisplayIsMain(vid) != 0 && Self.modeIsRight(vid, want) }
        guard right else { return fail("the virtual screen is not main at \(want.width)x\(want.height) HiDPI: \(Self.describe(vid))") }
        if cancelStart { return fail("turned off while starting") }
        Log.write("tv: on — \(TV.screenName) \(Self.describe(vid)), mirrored: \(TV.mirrorTargets(active: activeDisplays(), virtual: vid).count) screen(s)" + (pid.map { ", until pid \($0) exits" } ?? ""))
        return nil
    }

    private func fail(_ why: String) -> String {
        Log.write("tv: could not turn on: \(why)")
        off(nil)
        return why
    }

    /// Puts everything back. `why` nil: undoing a failed start (already logged).
    func off(_ why: String?) {
        guard active || screen != nil else { return }
        watch?.cancel(); watch = nil
        if screen != nil { CGRestorePermanentDisplayConfiguration() }   // un-mirror, the old main screen back
        screen = nil
        active = false
        if let why { Log.write("tv: off (\(why))") }
        model?.tvEnd()
    }

    /// Display changes: a virtual screen that is gone (macOS removed it) means TV mode is over.
    func screensChanged() {
        guard let vid = displayID, !starting else { return }
        if !activeDisplays().contains(vid) { off("the virtual screen went away") }
    }

    /// Turns TV mode off when that process exits. A kernel event, no polling. False when it is already gone.
    private func setWatch(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        watch?.cancel()
        let w = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        w.setEventHandler { MainActor.assumeIsolated { TVMode.shared.off("pid \(pid) exited") } }
        w.resume()
        watch = w
        return true
    }

    private func configure(_ vid: CGDirectDisplayID) -> Bool {
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        var ok = CGConfigureDisplayOrigin(cfg, vid, 0, 0) == .success
        for p in TV.mirrorTargets(active: activeDisplays(), virtual: vid) where ok {
            ok = CGConfigureDisplayMirrorOfDisplay(cfg, p, vid) == .success
        }
        guard ok else { CGCancelDisplayConfiguration(cfg); return false }
        // For this app only: macOS undoes it when Daylit quits or crashes.
        return CGCompleteDisplayConfiguration(cfg, .forAppOnly) == .success
    }

    private func waitFor(seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return done()
    }

    static func modeIsRight(_ id: CGDirectDisplayID, _ want: TV.Mode) -> Bool {
        guard let m = CGDisplayCopyDisplayMode(id) else { return false }
        return TV.modeIsRight(width: m.width, height: m.height, pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight, refresh: m.refreshRate, want: want)
    }

    static func describe(_ id: CGDirectDisplayID) -> String {
        guard let m = CGDisplayCopyDisplayMode(id) else { return "no mode" }
        return "\(m.width)x\(m.height) points, \(m.pixelWidth)x\(m.pixelHeight) pixels, \(Int(m.refreshRate.rounded())) Hz, main: \(CGDisplayIsMain(id) != 0)"
    }
}

/// Active displays, mirrored ones included.
func activeDisplays() -> [CGDirectDisplayID] {
    var n: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &n) == .success, n > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    guard CGGetActiveDisplayList(n, &ids, &n) == .success else { return [] }
    return Array(ids.prefix(Int(n)))
}

// MARK: the command-line side

enum TVClient {
    /// `Daylit --tv on|off|status`: asks the running app, starting it for `on`. Exit 0 done, 1 failed, 2 usage.
    static func run(_ args: [String]) -> Int32 {
        guard let cmd = TV.Command(args) else { fail("usage: Daylit --tv on|off|status"); return 2 }
        if !appRunning() {
            guard cmd == .on else { print("off"); return 0 }   // nothing running, nothing to undo
            guard launchApp() else { fail("could not start Daylit"); return 1 }
        }
        let req = TV.Request(id: UUID().uuidString, command: cmd, watch: cmd == .on ? TV.watched(ancestors()) : nil)
        guard let a = ask(req, deadline: Date().addingTimeInterval(TV.deadline)) else {
            fail("Daylit did not answer within \(Int(TV.deadline)) s")
            // Don't leave a half-made TV mode behind a failed prep command.
            if cmd == .on { _ = ask(TV.Request(id: UUID().uuidString, command: .off, watch: nil), deadline: Date().addingTimeInterval(3)) }
            return 1
        }
        if a.ok { print(a.message); return 0 }
        fail(a.message); return 1
    }

    private final class Box: @unchecked Sendable { var answer: TV.Answer?; var started: Bool? }

    /// Posts the request every half second (the app may still be starting) until its answer arrives.
    private static func ask(_ req: TV.Request, deadline: Date) -> TV.Answer? {
        let box = Box(), center = DistributedNotificationCenter.default()
        let obs = center.addObserver(forName: Notification.Name(TV.answerName), object: nil, queue: .main) { n in
            if let a = n.userInfo.flatMap(TV.Answer.init), a.id == req.id { box.answer = a }
        }
        defer { center.removeObserver(obs) }
        var nextPost = Date.distantPast
        while box.answer == nil && Date() < deadline {
            if Date() >= nextPost {
                center.postNotificationName(Notification.Name(TV.requestName), object: nil, userInfo: req.userInfo, deliverImmediately: true)
                nextPost = Date().addingTimeInterval(0.5)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return box.answer
    }

    private static func appRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != me }
    }

    /// Starts the app bundle this binary belongs to, in the background.
    private static func launchApp() -> Bool {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else { return false }
        let box = Box(), cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, _ in
            let ok = app != nil
            DispatchQueue.main.async { box.started = ok }
        }
        let end = Date().addingTimeInterval(5)
        while box.started == nil && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        return box.started == true
    }

    /// This process's ancestors, parent first, to find the program that asked (TV.watched).
    static func ancestors() -> [TV.Process] {
        var out: [TV.Process] = []
        var pid = getppid()
        while pid > 0 && out.count < 16 {
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { break }
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            out.append(TV.Process(pid: pid, name: name))
            if pid == 1 { break }
            pid = info.kp_eproc.e_ppid
        }
        return out
    }

    private static func fail(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}
