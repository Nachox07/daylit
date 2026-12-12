// Extra virtual screens (macOS only): any size on demand, for screen sharing, recordings or headless setups.
// Made with the same CGVirtualDisplay wrapper as TV mode (`makeVirtualScreen`). A screen lives as long as
// its `DLVirtualScreen` object, so every screen vanishes when Daylit quits; nothing is saved or restored.
// Asked from Settings → Virtual Screens & TV Mode (ScreenWindow.swift) or `Daylit --screen add|list|remove`. Nothing runs while
// there is no screen: the only listener is a distributed-notification observer, and the display-change
// observer exists only while a screen does. Decisions: DaylitCore/VirtualScreen.swift.
import AppKit
import CoreGraphics
import DaylitCore
import VirtualDisplay

@MainActor final class VirtualScreens: ObservableObject {
    static let shared = VirtualScreens()

    struct Entry: Identifiable {
        let id: Int   // the number in its name, and what `--screen remove` takes
        let spec: VirtualScreen.Spec
        let screen: DLVirtualScreen
        var displayID: CGDirectDisplayID { screen.displayID }
        var name: String { VirtualScreen.name(number: id) }
    }

    @Published private(set) var entries: [Entry] = []
    /// One screen is made at a time (the number is picked before the screen is up).
    private var busy = false
    private var inFlight: Set<String> = []
    /// Answers by request id: the command line repeats a request until it hears back, and must get the same answer.
    private var answered: [String: TV.Answer] = [:]
    private var observer: NSObjectProtocol?
    private var signalSources: [DispatchSourceSignal] = []

    /// Is a real monitor (or the built-in panel) online? Decided in DaylitCore from what each online display reports.
    var hasPhysicalDisplay: Bool {
        VirtualScreen.hasPhysicalDisplay(onlineDisplays().map { id in
            VirtualScreen.DisplayInfo(isBuiltIn: CGDisplayIsBuiltin(id) != 0, vendor: CGDisplayVendorNumber(id),
                                      model: CGDisplayModelNumber(id), isDaylitScreen: DLVirtualScreen.isDaylitScreen(id))
        })
    }

    /// Is this display one of ours (so it gets no brightness slider, like TV mode's screen)?
    func owns(_ id: CGDirectDisplayID) -> Bool { entries.contains { $0.displayID == id } }

    // MARK: making and removing

    /// The new screen, or why not (with nothing left behind).
    /// `force`: the caller already warned about a missing monitor (the window asked, or `--force` was given).
    func add(_ spec: VirtualScreen.Spec, request: String? = nil, force: Bool = false) async -> Result<Entry, VirtualScreensError> {
        if TVMode.shared.isBusy { return .failure(.init(VirtualScreen.refusedDuringTV)) }
        if !force && !hasPhysicalDisplay { return .failure(.init(VirtualScreen.noMonitorWarning, noMonitor: true)) }
        if let p = VirtualScreen.problem(spec) { return .failure(.init(p)) }
        guard DLVirtualScreen.available() else { return .failure(.init("This macOS has no virtual screen support.")) }
        guard entries.count < VirtualScreen.maxScreens else { return .failure(.init("There can be at most \(VirtualScreen.maxScreens) virtual screens. Remove one first.")) }
        guard !busy else { return .failure(.init("Another screen is being made. Try again in a moment.")) }
        busy = true
        defer { busy = false }
        let number = VirtualScreen.nextNumber(used: entries.map(\.id))
        let mm = VirtualScreen.millimeters(width: spec.width, height: spec.height)
        guard let s = makeVirtualScreen(name: VirtualScreen.name(number: number), spec: spec, serial: VirtualScreen.serial(number: number),
                                        millimeters: CGSize(width: mm.width, height: mm.height))
        else { return .failure(.init("macOS did not create the virtual screen: \(DLVirtualScreen.lastFailure()). See the log (~/Library/Logs/Daylit/daylit.log).")) }
        let vid = s.displayID
        // Any early return below releases `s`, which removes the screen again.
        guard await waitFor(seconds: 3, { activeDisplays().contains(vid) }) else {
            let online = onlineDisplays().contains(vid)
            Log.write("screen: \(VirtualScreen.name(number: number)) did not come up (display \(vid) \(online ? "online but not active" : "not online"))")
            return .failure(.init("The virtual screen did not come up\(online ? " (macOS may be asking how to use it)" : "")."))
        }
        guard Self.switchMode(vid, to: spec) else { return .failure(.init("macOS has no \(spec.width)x\(spec.height)\(spec.hiDPI ? " HiDPI" : "") mode for the new screen.")) }
        guard await waitFor(seconds: 3, { TVMode.modeIsRight(vid, spec) }) else {
            Log.write("screen: \(VirtualScreen.name(number: number)) is not at the wanted mode: \(TVMode.describe(vid))")
            return .failure(.init("The virtual screen did not switch to \(spec.width)x\(spec.height)."))
        }
        // With nothing but Daylit's own screens online (a Mac with no monitor), macOS may keep this screen after it is released.
        if !hasPhysicalDisplay {
            Log.write("screen: no physical display is online; macOS may keep this screen online after Daylit releases it")
        }
        let entry = Entry(id: number, spec: spec, screen: s)
        entries.append(entry)
        entries.sort { $0.id < $1.id }
        watchDisplays()
        Log.write("screen: added \(entry.name) \(spec.summary), display \(vid)" + (request.map { " (request \($0.prefix(8)); if the command line had given up, the screen exists anyway)" } ?? ""))
        return .success(entry)
    }

    func remove(number: Int) -> Result<Void, VirtualScreensError> {
        if TVMode.shared.isBusy { return .failure(.init(VirtualScreen.refusedDuringTV)) }
        guard let i = entries.firstIndex(where: { $0.id == number }) else { return .failure(.init("There is no virtual screen \(number).")) }
        drop(i, why: "removed")
        return .success(())
    }

    /// The app is ending: end TV mode, then release every screen and wait (briefly) until macOS has taken them off, so a
    /// quit or a `kill` leaves none behind.
    private func shutDown() {
        TVMode.shared.stop("Daylit quit")
        guard !entries.isEmpty else { return }
        let gone = entries.map { (name: $0.name, id: $0.displayID) }
        while !entries.isEmpty { drop(entries.count - 1, why: "released on quit", confirm: false) }
        let start = Date(), end = start.addingTimeInterval(1.5)
        while Date() < end, gone.contains(where: { Self.isOnline($0.id) }) { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        for g in gone { Self.logRelease(name: g.name, id: g.id, gone: !Self.isOnline(g.id), after: Date().timeIntervalSince(start)) }
        Log.flush()   // the process ends right after this: the file write is asynchronous
    }

    /// `confirm`: log (after up to 2 s) whether macOS really took the screen off. The quit path does its own wait and passes false.
    private func drop(_ i: Int, why: String, confirm: Bool = true) {
        let e = entries.remove(at: i)
        let id = e.displayID, name = e.name
        PictureWindows.closeAll(showing: id)   // stops their capture before the screen is gone
        Log.write("screen: \(name) \(why)")
        if entries.isEmpty { stopWatchingDisplays() }
        // `e` goes out of scope here: releasing its DLVirtualScreen asks macOS to remove the screen. Releasing is not
        // proof it went: say what happened, so a screen macOS keeps shows up in the log.
        guard confirm else { return }
        Task { @MainActor in
            let start = Date()
            let gone = await waitFor(seconds: 2) { !Self.isOnline(id) }
            Self.logRelease(name: name, id: id, gone: gone, after: Date().timeIntervalSince(start))
        }
    }

    /// Is macOS listing this display? Not `CGDisplayIsOnline(id) == 0`: for a display macOS no longer knows that call
    /// answers -1, not 0 (seen live: the check logged "still online" for a screen that was already gone).
    private static func isOnline(_ id: CGDirectDisplayID) -> Bool { onlineDisplays().contains(id) }

    private static func logRelease(name: String, id: CGDirectDisplayID, gone: Bool, after: TimeInterval) {
        Log.write(gone ? "screen: \(name) (display \(id)) is offline \(Int((after * 1000).rounded())) ms after the release"
            : "screen: \(name) (display \(id)) is STILL ONLINE 2 s after the release; macOS keeps it (seen on a Mac with no physical monitor); it goes at the next restart")
    }

    /// The new screen takes macOS's usual place in the arrangement (to the right); the mode is switched for this app only.
    private static func switchMode(_ vid: CGDirectDisplayID, to want: VirtualScreen.Spec) -> Bool {
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        // The screen comes up in a smaller mode (VirtualScreen.modeList); switch it to the wanted mode here.
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(vid, opts) as? [CGDisplayMode]) ?? []
        guard let mode = modes.first(where: { VirtualScreen.modeIsRight(width: $0.width, height: $0.height, pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, refresh: $0.refreshRate, want: want) }),
              CGConfigureDisplayWithDisplayMode(cfg, vid, mode, nil) == .success else {
            CGCancelDisplayConfiguration(cfg)
            Log.write("screen: no \(want.summary) mode among \(modes.count)")
            return false
        }
        return CGCompleteDisplayConfiguration(cfg, .forAppOnly) == .success
    }

    // MARK: a screen that macOS removed

    private func watchDisplays() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in VirtualScreens.shared.screensChanged() }
        }
    }

    private func stopWatchingDisplays() {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
    }

    /// A screen macOS no longer lists at all (not online) must still be gone a second later: a change can list it as missing
    /// for a moment. Leaving the active list is not enough: a mirrored or sleeping screen is inactive but still there.
    private func screensChanged() {
        let gone = entries.filter { !onlineDisplays().contains($0.displayID) }.map(\.id)
        guard !gone.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                let me = VirtualScreens.shared
                for n in gone {
                    guard let i = me.entries.firstIndex(where: { $0.id == n }), !onlineDisplays().contains(me.entries[i].displayID) else { continue }
                    me.drop(i, why: "went away")
                }
            }
        }
    }

    // MARK: requests from the command line

    /// Listens for `Daylit --screen …`, and for the app ending. A distributed-notification observer and signal sources cost nothing while idle.
    func listen() {
        // A screen left over from an earlier Daylit that did not release it (seen once on a Mac with no monitor): it cannot be
        // removed from here, so say so in the log.
        let stale = onlineDisplays().filter { DLVirtualScreen.isDaylitScreen($0) }
        if !stale.isEmpty { Log.write("screen: display(s) \(stale.map(String.init).joined(separator: ", ")) from an earlier Daylit are still online; log out or restart the Mac to remove them") }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { VirtualScreens.shared.shutDown() }
        }
        // A plain `kill` ends the process without any cleanup unless it is caught: turn it into a normal quit so the
        // screens are released and TV mode puts the layout back.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { MainActor.assumeIsolated { Log.write("quit: signal \(sig)"); ScreenOff.endedByTheSystem = true; NSApp.terminate(nil) } }
            src.resume()
            signalSources.append(src)
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name(VirtualScreen.requestName), object: nil, queue: .main) { n in
            guard let r = n.userInfo.flatMap(VirtualScreen.Request.init) else { return }
            Task { @MainActor in await VirtualScreens.shared.handle(r) }
        }
    }

    private func handle(_ r: VirtualScreen.Request) async {
        if let a = answered[r.id] { send(a); return }
        guard inFlight.insert(r.id).inserted else { return }   // the caller asks again and gets the answer
        defer { inFlight.remove(r.id) }
        let a: TV.Answer
        switch r.action {
        case .list: a = TV.Answer(id: r.id, ok: true, message: entries.isEmpty ? "No virtual screens." : entries.map { "\($0.id)\t\($0.name)\t\($0.spec.summary)\tdisplay \($0.displayID)" }.joined(separator: "\n"))
        case .remove(let n):
            switch remove(number: n) {
            case .success: a = TV.Answer(id: r.id, ok: true, message: "removed \(n)")
            case .failure(let err): a = TV.Answer(id: r.id, ok: false, message: err.message)
            }
        case .add(let spec, let force):
            switch await add(spec, request: r.id, force: force) {
            case .success(let e): a = TV.Answer(id: r.id, ok: true, message: "\(e.id)\t\(e.name)\t\(e.spec.summary)\tdisplay \(e.displayID)")
            case .failure(let err): a = TV.Answer(id: r.id, ok: false, message: err.noMonitor ? err.message + " Use --force to add it anyway." : err.message)
            }
        }
        if answered.count > 32 { answered.removeAll() }
        answered[r.id] = a
        send(a)
    }

    private func send(_ a: TV.Answer) {
        AnswerFiles.write(a)
    }
}

struct VirtualScreensError: Error {
    let message: String
    /// The refusal is the no-monitor warning: the window asks "Add Anyway?", the command line says `--force`.
    let noMonitor: Bool
    init(_ m: String, noMonitor: Bool = false) { message = m; self.noMonitor = noMonitor }
}

// MARK: the command-line side

enum ScreenClient {
    /// `Daylit --screen add|list|remove`: asks the running app, starting it for `add`. Exit 0 done, 1 failed, 2 usage.
    static func run(_ args: [String]) -> Int32 {
        let action: VirtualScreen.Action
        switch VirtualScreen.parse(args) {
        case .success(let a): action = a
        case .failure(let why): TVClient.fail(why.message); return 2
        }
        if !TVClient.isUp() {
            // Screens vanish with the app, so with it not running there is nothing to list or remove.
            guard case .add = action else { if case .remove(let n) = action { TVClient.fail("There is no virtual screen \(n)."); return 1 }; print("No virtual screens."); return 0 }
            guard TVClient.launchApp(until: Date().addingTimeInterval(5)) else { TVClient.fail("could not start Daylit"); return 1 }
        }
        // The wait starts now, after the app is up: starting it has its own limit above. One request id for the whole
        // wait, and the app ignores an id it has seen, so the repeated posts cannot make a second screen.
        let req = VirtualScreen.Request(id: UUID().uuidString, action: action)
        let wait = Int(VirtualScreen.answerWait)
        guard let a = TVClient.ask(post: VirtualScreen.requestName, info: req.userInfo, id: req.id, deadline: Date().addingTimeInterval(VirtualScreen.answerWait))
        else {
            TVClient.fail("Daylit did not answer within \(wait) s" + (action.isAdd ? "; the screen may still have been created: run --screen list" : ""))
            return 1
        }
        if a.ok { if !a.message.isEmpty { print(a.message) }; return 0 }
        TVClient.fail(a.message); return 1
    }
}
