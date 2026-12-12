// TV mode (macOS only): `Daylit --tv on|off|status` for a streaming host's prep commands. The running app
// makes a 16:9 virtual screen, makes it the main screen and mirrors the physical monitors onto it, so
// every window shows on the TV; the monitors are dimmed first and automatic brightness stops. The
// display change is made "for this app only", so macOS undoes it by itself if Daylit quits or crashes,
// and the virtual screen goes away with the process. An unfinished restore retries when the screens change.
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
    /// A turn-on is under way. Anything that ends TV mode meanwhile (off, the host exiting, the screen
    /// going away) only records why; the start checks after each step and undoes itself.
    private var starting = false
    private var cancelStart: String?
    private var startedBy: String?
    private var ending = false
    private var waitingForBrightness = false
    /// Monitors were dimmed and automatic brightness stopped: ending must give them back.
    private var active = false
    /// Each screen's place before TV mode, so ending puts back exactly that layout.
    private var before: DisplayLayout?
    private static let layoutPending = "TV mode is off. Daylit will finish restoring the display layout when the saved modes are available."
    /// The streaming host's log, read only while TV mode is on (TV.client), and the no-client countdown.
    private var hostLog: DispatchSourceFileSystemObject?
    private var hostLogRead: FileHandle?
    private var hostLogRest: [UInt8] = []
    private var grace: DispatchSourceTimer?
    /// How many monitors the last setup mirrored, for the log.
    private var mirrored = 0
    /// TV mode ended for want of a client, but the host still holds the app's session: a resume runs no
    /// prep command, so the log is still followed (while the host runs, until the app is quit) and TV mode
    /// comes back on its own when the session starts again.
    private var resumable = false
    private var watchedPid: Int32?
    /// The config's values for this run, read when TV mode turns on: a reload while it is on applies at the next `on`.
    private var settings = TV.Settings.standard

    var isOn: Bool { screen != nil }
    /// Layouts and turning screens off wait until TV mode has given the screens back.
    var busy: Bool { starting || active || ending || before != nil }
    /// Starting or on: the screen arrangement is TV mode's, so the extra virtual screens are not added or removed meanwhile.
    var isBusy: Bool { starting || active }
    var displayID: CGDirectDisplayID? { screen?.displayID }

    /// Listens for requests from the command line. A distributed-notification observer costs nothing while idle.
    func listen() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name(TV.requestName), object: nil, queue: .main) { n in
            guard let info = n.userInfo else { return }
            if let r = TV.Request(info) {
                Task { @MainActor in await TVMode.shared.handle(r) }
            } else if let c = TV.Cancellation(info) {
                Task { @MainActor in TVMode.shared.cancel(c) }
            }
        }
    }

    func handle(_ r: TV.Request) async {
        if let a = answered[r.id] { send(a); return }
        if ending || waitingForBrightness { return }   // the caller asks again after the screens are back
        if starting { if r.command == .off { stop("asked") }; return }
        let a: TV.Answer
        switch r.command {
        case .status: a = TV.Answer(id: r.id, ok: true, message: isOn ? "on" : "off")
        case .off:
            stop("asked")
            // The brightness tick runs after the screen list settles. Give it time within the CLI deadline.
            if before == nil, model?.hasTVBrightnessToRestore == true {
                waitingForBrightness = true
                _ = await waitFor(seconds: 4) { self.model?.hasTVBrightnessToRestore != true }
                waitingForBrightness = false
            }
            let pending = before != nil ? Self.layoutPending : model?.hasTVBrightnessToRestore == true
                ? "TV mode is off. Daylit will retry the saved brightness when the monitors respond." : nil
            a = TV.Answer(id: r.id, ok: pending == nil, message: pending ?? "off")
        case .on:
            starting = true; cancelStart = nil
            let problem = await on(watch: r.watch, requestID: r.id)
            starting = false
            a = TV.Answer(id: r.id, ok: problem == nil, message: problem ?? "on")
        }
        remember(a)
        send(a)
    }

    private func cancel(_ c: TV.Cancellation) {
        let why = "the start request timed out"
        let ownsSession = c.matches(startedBy: startedBy)
        if ownsSession { stop(why) }
        // A delayed copy of the original request must not start TV mode after cleanup.
        if ownsSession || answered[c.startID] == nil { remember(TV.Answer(id: c.startID, ok: false, message: why)) }
        send(TV.Answer(id: c.id, ok: true, message: "done"))
    }

    private func remember(_ a: TV.Answer) {
        if answered.count > 32 { answered.removeAll() }
        answered[a.id] = a
    }

    private func send(_ a: TV.Answer) {
        AnswerFiles.write(a)
    }

    /// The gear menu's *Turn On TV Mode*: no watched program, so it ends only from the menu, `--tv off` or the
    /// screen going away. A failure is shown, since nobody is reading a command's exit code.
    func turnOnFromMenu() {
        guard !isBusy, !ending, !waitingForBrightness else { return }
        starting = true; cancelStart = nil
        Task { @MainActor in
            let problem = await on(watch: nil)
            starting = false
            guard let problem else { return }
            let a = NSAlert()
            a.messageText = "TV mode did not start"; a.informativeText = problem
            NSApp.activate(ignoringOtherApps: true)   // from the icon menu another app may be in front
            a.runModal()
        }
    }

    /// Ends TV mode: asked, the menu, the watched program exiting, the screen going away.
    func stop(_ why: String) {
        guard !ending else { return }
        if starting { cancelStart = cancelStart ?? why; return }
        guard active else {
            if resumable { stopFollowing(); Log.write("tv: no longer waiting for a resume (\(why))") }
            retryLayout()
            return
        }
        undo()
        Log.write("tv: off (\(why))")
    }

    /// No client for the grace period: put everything back, but keep the exit watch and the log so a
    /// resume of the same session brings TV mode back.
    private func endForNoClient() {
        guard !starting, !ending, active else { return }
        let keep = watchedPid
        undo(keepFollowing: true)
        resumable = keep != nil && hostLog != nil
        if !resumable { stopFollowing() }
        Log.write("tv: off (no client for \(Int(settings.grace)) s)" + (resumable ? "; back on if the session resumes" : ""))
    }

    private func resume() {
        guard resumable, !isBusy, !ending, !waitingForBrightness, let pid = watchedPid else { return }
        resumable = false
        starting = true; cancelStart = nil
        Log.write("tv: the session is resuming; turning TV mode back on")
        Task { @MainActor in
            let problem = await on(watch: pid)
            starting = false
            if let problem { Log.write("tv: could not turn back on: \(problem)") }
        }
    }

    private func stopFollowing() {
        resumable = false
        watch?.cancel(); watch = nil
        watchedPid = nil
        stopHostLog()
    }

    /// Nil when TV mode is on; otherwise why not, with everything undone.
    private func on(watch pid: Int32?, requestID: String? = nil) async -> String? {
        if isOn { if let pid { _ = setWatch(pid) }; return nil }   // already on: also follow the newest caller
        retryLayout()
        if before != nil { return Self.layoutPending }
        guard DLVirtualScreen.available() else { return "this macOS has no virtual screen support" }
        if let why = TV.displayChangeProblem(resolutionBusy: ScreenModes.shared.busy,
                                             layoutHoldsScreens: ScreenLayouts.shared.holdsScreens) { return why }
        guard let model else { return "Daylit is still starting" }
        guard let before = ScreenLayouts.shared.layoutBeforeTV() else { return "could not read the current display modes and layout" }
        if let pid, !setWatch(pid) { return "the program that asked (pid \(pid)) has already exited" }
        resumable = false   // the log is followed for disconnects from here
        startedBy = requestID
        let (chosen, problems) = TV.settings(model.config.tv)
        settings = chosen
        for p in problems { Log.write("tv: \(p); using its default") }
        active = true
        self.before = before
        // Dim first: once mirrored, the monitors are no longer screens of their own.
        if let why = await model.tvStart(level: settings.dim, cancellation: { self.cancelStart }) { return fail(why) }
        if let c = cancelStart { return fail(c) }
        let want = settings.mode
        // A 55" 16:9 panel; only used for the size macOS reports. Serial 1 is TV mode's, the extra screens use 100+.
        screen = makeVirtualScreen(name: TV.screenName, spec: want, serial: 1, millimeters: CGSize(width: 1210, height: 680))
        guard let vid = screen?.displayID else { return fail("macOS did not create the virtual screen") }
        let up = await waitFor(seconds: 3) { activeDisplays().contains(vid) }
        if let c = cancelStart { return fail(c) }
        guard up else {
            let online = onlineDisplays().contains(vid)
            return fail("the virtual screen did not come up (display \(vid) \(online ? "online but not active: macOS may be asking how to use it" : "not online"))")
        }
        guard configure(vid) else { return fail("macOS refused to make the virtual screen main") }
        let right = await waitFor(seconds: 3) { CGDisplayIsMain(vid) != 0 && Self.modeIsRight(vid, want) }
        if let c = cancelStart { return fail(c) }
        guard right else { return fail("the virtual screen is not main at \(want.width)x\(want.height)\(want.hiDPI ? " HiDPI" : ""): \(Self.describe(vid))") }
        Log.write("tv: on — \(TV.screenName) \(Self.describe(vid)), mirrored: \(mirrored) screen(s)" + (pid.map { ", until pid \($0) exits" } ?? ""))
        if let pid { watchHostLog(pid) }
        return nil
    }

    private func fail(_ why: String) -> String {
        Log.write("tv: not on: \(why)")
        undo()
        return why
    }

    private func undo(keepFollowing: Bool = false) {
        ending = true; defer { ending = false }
        startedBy = nil
        if !keepFollowing { stopFollowing() }
        grace?.cancel(); grace = nil
        let layout = screen == nil ? nil : before
        if let layout { ScreenLayouts.shared.restorePlacementBeforeTV(layout) }
        screen = nil   // release it before asking macOS for the physical screens' modes
        if let layout, !layout.displays.isEmpty { retryLayout() }
        else { before = nil }
        active = false
        model?.tvEnd()
    }

    private func retryLayout() {
        guard let layout = before, screen == nil else { return }
        let layouts = ScreenLayouts.shared
        if layouts.restoreLayoutAfterTV(layout) {
            before = nil
            if layouts.message == Self.layoutPending { layouts.message = nil }
        } else if layouts.message != Self.layoutPending {
            layouts.message = Self.layoutPending
            Log.write("tv: \(Self.layoutPending)")
        }
    }

    /// Display changes: a virtual screen that is gone (macOS removed it) means TV mode is over.
    /// Only once TV mode is on: while it starts, the screen list changes because of the start itself (the
    /// new screen appearing, the mirror being set up), and the start checks the screen on its own. A change
    /// can also list the screen as gone for a moment, so it must still be gone a second later.
    func screensChanged() {
        if !isBusy, !ending { retryLayout() }
        guard !starting, let vid = displayID, !activeDisplays().contains(vid) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                let t = TVMode.shared
                guard !t.starting, t.displayID == vid, !activeDisplays().contains(vid) else { return }
                t.stop("the virtual screen went away")
            }
        }
    }

    /// Ends TV mode when that process exits. A kernel event, no polling. False when it is already gone.
    private func setWatch(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        watch?.cancel()
        let w = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        w.setEventHandler { MainActor.assumeIsolated { TVMode.shared.stop("pid \(pid) exited") } }
        w.resume()
        watch = w
        watchedPid = pid
        return true
    }

    /// Reads the log the host has open for writing, from its current end, while TV mode is on. A client
    /// disconnect starts the grace countdown, a connect cancels it. No log: the exit watch alone.
    private func watchHostLog(_ pid: Int32) {
        stopHostLog()
        guard let path = TV.hostLog(openFiles(pid)) else { Log.write("tv: pid \(pid) has no sunshine.log open; ends only when it exits"); return }
        let ev = open(path, O_EVTONLY)
        guard ev >= 0, let read = FileHandle(forReadingAtPath: path) else {
            if ev >= 0 { close(ev) }
            Log.write("tv: cannot read \(path); ends only when pid \(pid) exits"); return
        }
        read.seekToEndOfFile()
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: ev, eventMask: [.extend, .write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak src] in
            MainActor.assumeIsolated {
                guard let src, let t = Optional(TVMode.shared), t.hostLog === src else { return }
                if !src.data.isDisjoint(with: [.rename, .delete]) {
                    if t.resumable { t.stopFollowing(); Log.write("tv: the host's log was moved; no longer waiting for a resume"); return }
                    Log.write("tv: the host's log was moved; ends only when the host exits")
                    t.stopHostLog(); return
                }
                t.readHostLog()
            }
        }
        src.setCancelHandler { close(ev) }
        src.resume()
        hostLog = src; hostLogRead = read; hostLogRest = []
        Log.write("tv: following \((path as NSString).lastPathComponent) for client disconnects (\(Int(settings.grace)) s grace)")
    }

    private func readHostLog() {
        guard let h = hostLogRead else { return }
        // Read what was appended, in pieces, and look only at whole lines.
        while let d = try? h.read(upToCount: 1 << 16), !d.isEmpty {
            for line in TV.lines(&hostLogRest, adding: [UInt8](d)) {
                let event = TV.client(line)
                if resumable {
                    switch event {
                    case .appQuit?: stopFollowing(); Log.write("tv: the app was quit; no longer waiting for a resume"); return
                    case .preparing?, .connected?: resume()
                    default: break
                    }
                    continue
                }
                switch event {
                case .disconnected?: startGrace()
                case .connected?: grace?.cancel(); grace = nil
                case .preparing?, .appQuit?, nil: break
                }
            }
        }
    }

    private func startGrace() {
        guard grace == nil else { return }
        let g = DispatchSource.makeTimerSource(queue: .main)
        g.schedule(deadline: .now() + settings.grace)
        g.setEventHandler { MainActor.assumeIsolated { TVMode.shared.grace = nil; TVMode.shared.endForNoClient() } }
        g.resume()
        grace = g
    }

    private func stopHostLog() {
        grace?.cancel(); grace = nil
        hostLog?.cancel(); hostLog = nil
        try? hostLogRead?.close(); hostLogRead = nil
        hostLogRest = []
    }

    private func configure(_ vid: CGDirectDisplayID) -> Bool {
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        // The screen comes up in a smaller mode (see VirtualDisplay.m); switch it to the wanted mode here.
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(vid, opts) as? [CGDisplayMode]) ?? []
        let want = settings.mode
        guard let mode = modes.first(where: { TV.modeIsRight(width: $0.width, height: $0.height, pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, refresh: $0.refreshRate, want: want) })
        else { CGCancelDisplayConfiguration(cfg); Log.write("tv: no \(want.width)x\(want.height)\(want.hiDPI ? " HiDPI" : "") mode among \(modes.count)"); return false }
        var ok = CGConfigureDisplayWithDisplayMode(cfg, vid, mode, nil) == .success
            && CGConfigureDisplayOrigin(cfg, vid, 0, 0) == .success
        let targets = TV.mirrorTargets(active: activeDisplays(), virtual: vid, excluding: VirtualScreens.shared.entries.map(\.displayID))
        for p in targets where ok {
            ok = CGConfigureDisplayMirrorOfDisplay(cfg, p, vid) == .success
        }
        mirrored = targets.count   // counted now: once mirrored, a monitor is no longer in the active list
        guard ok else { CGCancelDisplayConfiguration(cfg); return false }
        // For this app only: macOS undoes it when Daylit quits or crashes.
        return CGCompleteDisplayConfiguration(cfg, .forAppOnly) == .success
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

/// How the app answers the command line (`--tv`, `--screen`). A distributed notification can be posted by any
/// program, so the answer is not trusted from one: the app writes it to a file in Daylit's own folder
/// (~/Library/Application Support/Daylit/answers, mode 0700; the file 0600), named by the request id, and the
/// command line reads it there, refusing a file that is not its own user's or is readable by others. The threat
/// model is other users and careless programs; a process running as the same user can do what the user can.
enum AnswerFiles {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Daylit/answers", isDirectory: true)
    }

    static func write(_ a: TV.Answer) {
        guard TV.isSafeRequestID(a.id) else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Answers nobody collected (the command line gave up) are cleared after an hour.
            for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let m, Date().timeIntervalSince(m) > 3600 { try? fm.removeItem(at: f) }
            }
            let url = folder.appendingPathComponent(a.id + ".json")
            let data = try JSONSerialization.data(withJSONObject: a.userInfo)
            try? fm.removeItem(at: url)
            guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            Log.write("answer: could not write the answer for request \(a.id.prefix(8)): \(error.localizedDescription)")
        }
    }

    static func read(_ id: String) -> TV.Answer? {
        guard TV.isSafeRequestID(id) else { return nil }
        let url = folder.appendingPathComponent(id + ".json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
              let data = try? Data(contentsOf: url),
              let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
              let a = TV.Answer(info), a.id == id else { return nil }
        return a
    }

    static func remove(_ id: String) {
        guard TV.isSafeRequestID(id) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id + ".json"))
    }
}

/// Waits up to `seconds` for `done`, checking every 0.1 s. Shared by TV mode and the extra virtual screens.
func waitFor(seconds: Double, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if done() { return true }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return done()
}

/// The one place a virtual screen is made, for TV mode and the extra screens: the mode list (with the
/// start-smaller rule) comes from DaylitCore, the CoreGraphics calls from VirtualDisplay.m.
func makeVirtualScreen(name: String, spec: VirtualScreen.Spec, serial: UInt32, millimeters: CGSize) -> DLVirtualScreen? {
    let modes = VirtualScreen.modeList(width: spec.width, height: spec.height).map { NSValue(size: NSSize(width: $0.width, height: $0.height)) }
    // A Daylit screen still online (left by an earlier process) holds its serial: take one that is free.
    let used = onlineDisplays().filter { DLVirtualScreen.isDaylitScreen($0) }.map { CGDisplaySerialNumber($0) }
    // If macOS still refuses (it may not report a leftover's serial the way it was set), try the next serial, a few times.
    var tried = used
    for _ in 0..<4 {
        let free = VirtualScreen.freeSerial(preferred: serial, used: tried)
        if let made = DLVirtualScreen(name: name, width: UInt32(spec.width), height: UInt32(spec.height), refreshRate: spec.refresh,
                                      hiDPI: spec.hiDPI, serial: free, sizeInMillimeters: millimeters, modeSizes: modes) { return made }
        Log.write("screen: could not create \"\(name)\" \(spec.summary) (max \(spec.pixelWidth)x\(spec.pixelHeight) px, serial \(free), online Daylit serials \(used)): \(DLVirtualScreen.lastFailure())")
        tried.append(free)
    }
    return nil
}

/// Paths of the files a process has open (same user only; empty if it is gone or not ours).
func openFiles(_ pid: Int32) -> [String] {
    let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard size > 0 else { return [] }
    let stride = MemoryLayout<proc_fdinfo>.stride
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 8)
    let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
    guard got > 0 else { return [] }
    return fds.prefix(Int(got) / stride).compactMap { fd in
        guard fd.proc_fdtype == PROX_FDTYPE_VNODE else { return nil }
        var info = vnode_fdinfowithpath()
        let n = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout<vnode_fdinfowithpath>.size))
        guard n == Int32(MemoryLayout<vnode_fdinfowithpath>.size) else { return nil }
        return withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// Displays macOS knows about, active or not.
func onlineDisplays() -> [CGDirectDisplayID] {
    var n: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &n) == .success, n > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
    guard CGGetOnlineDisplayList(n, &ids, &n) == .success else { return [] }
    return Array(ids.prefix(Int(n)))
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
        // One budget for everything, cleanup included: a prep command that hangs delays the stream.
        let end = Date().addingTimeInterval(TV.deadline)
        if !isUp() {
            guard cmd == .on else { print("off"); return 0 }   // nothing running, nothing to undo
            guard launchApp(until: Date().addingTimeInterval(5)) else { fail("could not start Daylit"); return 1 }
        }
        let req = TV.Request(id: UUID().uuidString, command: cmd, watch: cmd == .on ? TV.watched(ancestors()) : nil)
        guard let a = ask(req, deadline: cmd == .on ? end.addingTimeInterval(-2) : end) else {
            fail("Daylit did not answer within \(Int(TV.deadline)) s")
            // Don't leave a half-made TV mode behind a failed prep command.
            if cmd == .on {
                let cancel = TV.Cancellation(id: UUID().uuidString, startID: req.id)
                _ = ask(post: TV.requestName, info: cancel.userInfo, id: cancel.id, deadline: end)
            }
            return 1
        }
        if a.ok { print(a.message); return 0 }
        fail(a.message); return 1
    }

    final class Box<T>: @unchecked Sendable { var started: T? }

    /// Posts the request every half second (the app may still be starting) until its answer file appears.
    /// The answer is read from the file the app wrote (AnswerFiles), not from a notification. Shared with `--screen`.
    static func ask(post requestName: String, info: [String: String], id: String, deadline: Date) -> TV.Answer? {
        let center = DistributedNotificationCenter.default()
        defer { AnswerFiles.remove(id) }
        var nextPost = Date.distantPast
        while Date() < deadline {
            if let a = AnswerFiles.read(id) { return a }
            if Date() >= nextPost {
                center.postNotificationName(Notification.Name(requestName), object: nil, userInfo: info, deliverImmediately: true)
                nextPost = Date().addingTimeInterval(0.5)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return AnswerFiles.read(id)
    }

    private static func ask(_ req: TV.Request, deadline: Date) -> TV.Answer? {
        ask(post: TV.requestName, info: req.userInfo, id: req.id, deadline: deadline)
    }

    /// Is Daylit running and listening? NSRunningApplication can say no for an app that is up (seen live: `--screen list`
    /// printed nothing and `remove` said "no virtual screen" while the app held the screens), so when it says no the app
    /// is asked directly: a running one answers a `list` within a moment. Then the command can still start it.
    static func isUp() -> Bool {
        if appRunning() { return true }
        let probe = VirtualScreen.Request(id: UUID().uuidString, action: .list)
        return ask(post: VirtualScreen.requestName, info: probe.userInfo, id: probe.id, deadline: Date().addingTimeInterval(1)) != nil
    }

    static func appRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != me }
    }

    /// Starts the app bundle this binary belongs to, in the background.
    static func launchApp(until end: Date) -> Bool {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else { return false }
        let box = Box<Bool>(), cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.createsNewApplicationInstance = true   // never "reuse" this command-line process: no app is running
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, _ in
            let ok = app != nil
            DispatchQueue.main.async { box.started = ok }
        }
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

    static func fail(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}
