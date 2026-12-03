// Extra virtual screens (macOS only): any size on demand, for screen sharing, recordings or headless setups.
// Made with the same CGVirtualDisplay wrapper as TV mode (`makeVirtualScreen`). A screen lives as long as
// its `DLVirtualScreen` object, so every screen vanishes when Daylit quits; nothing is saved or restored.
// Asked from the Screens window (ScreenWindow.swift) or `Daylit --screen add|list|remove`. Nothing runs while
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

    /// Is this display one of ours (so it gets no brightness slider, like TV mode's screen)?
    func owns(_ id: CGDirectDisplayID) -> Bool { entries.contains { $0.displayID == id } }

    // MARK: making and removing

    /// The new screen, or why not (with nothing left behind).
    func add(_ spec: VirtualScreen.Spec, request: String? = nil) async -> Result<Entry, VirtualScreensError> {
        if TVMode.shared.isBusy { return .failure(.init(VirtualScreen.refusedDuringTV)) }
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
        else { return .failure(.init("macOS did not create the virtual screen.")) }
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

    private func drop(_ i: Int, why: String) {
        let e = entries.remove(at: i)
        PictureWindows.closeAll(showing: e.displayID)   // stops their capture before the screen is gone
        Log.write("screen: \(e.name) \(why)")
        if entries.isEmpty { stopWatchingDisplays() }
        // `e` goes out of scope here: releasing its DLVirtualScreen removes the screen.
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

    /// Listens for `Daylit --screen …`. A distributed-notification observer costs nothing while idle.
    func listen() {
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
        case .list: a = TV.Answer(id: r.id, ok: true, message: entries.map { "\($0.id)\t\($0.name)\t\($0.spec.summary)\tdisplay \($0.displayID)" }.joined(separator: "\n"))
        case .remove(let n):
            switch remove(number: n) {
            case .success: a = TV.Answer(id: r.id, ok: true, message: "removed \(n)")
            case .failure(let err): a = TV.Answer(id: r.id, ok: false, message: err.message)
            }
        case .add(let spec):
            switch await add(spec, request: r.id) {
            case .success(let e): a = TV.Answer(id: r.id, ok: true, message: "\(e.id)\t\(e.name)\t\(e.spec.summary)\tdisplay \(e.displayID)")
            case .failure(let err): a = TV.Answer(id: r.id, ok: false, message: err.message)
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

struct VirtualScreensError: Error { let message: String; init(_ m: String) { message = m } }

// MARK: the command-line side

enum ScreenClient {
    /// `Daylit --screen add|list|remove`: asks the running app, starting it for `add`. Exit 0 done, 1 failed, 2 usage.
    static func run(_ args: [String]) -> Int32 {
        let action: VirtualScreen.Action
        switch VirtualScreen.parse(args) {
        case .success(let a): action = a
        case .failure(let why): TVClient.fail(why.message); return 2
        }
        if !TVClient.appRunning() {
            // Screens vanish with the app, so with it not running there is nothing to list or remove.
            guard case .add = action else { if case .remove(let n) = action { TVClient.fail("no virtual screen \(n)"); return 1 }; return 0 }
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
