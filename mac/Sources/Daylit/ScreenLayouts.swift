// Display layouts and turning a display off (macOS only), from Settings → Layouts.
// The decisions (is a layout applicable, what changes, which display may be turned off, the countdown) are in
// DaylitCore/DisplayLayouts.swift; this file reads the arrangement, applies it and keeps the saved list.
// Everything goes through CoreGraphics' public API in one configuration transaction that is cancelled on any
// error. Like a resolution change, a layout is applied "for this app only" first: macOS undoes it by itself if
// Daylit quits or crashes, and only Keep saves it. Turning a display off is also app-only, so it always comes
// back when Daylit quits. It mirrors the display into the main one: that is public API and fully reversible.
// A real disconnect (CGSConfigureDisplayEnabled) is private API and was left out on purpose.
// Displays are keyed by UUID. Windows has no twin yet.
import AppKit
import CoreGraphics
import SwiftUI
import DaylitCore

@MainActor final class ScreenLayouts: ObservableObject {
    static let shared = ScreenLayouts()

    /// One connected display, as the pane lists it.
    struct Screen: Identifiable, Equatable {
        let id: String   // the display's UUID
        let name: String
        let builtIn: Bool
        let main: Bool
        let mirrors: Bool
        let off: Bool    // turned off by Daylit (mirrored by us)
        let turnOffProblem: TurnOffProblem?
        var pictureOff = false   // turned off by ScreenOff (picture off, USB kept): not an online display
    }

    @Published private(set) var layouts: [DisplayLayout] = []
    @Published private(set) var screens: [Screen] = []
    @Published private(set) var trial = LayoutTrial()
    @Published private(set) var turnedOff = TurnedOff()
    @Published private(set) var now: Double = ProcessInfo.processInfo.systemUptime
    @Published var message: String?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var rollingBack = false
    private var applying = false
    private var names: [String: String] = [:]   // UUID → name, kept because a mirrored display is no NSScreen
    /// Snapshots: made-up displays, and nothing is ever applied.
    let preview: Bool

    init(preview screens: [Screen]? = nil, layouts: [DisplayLayout] = [], waiting: String? = nil) {
        self.preview = screens != nil
        if let screens {
            self.screens = screens; self.layouts = layouts
            if let waiting, let l = layouts.first(where: { $0.name == waiting }) { trial.started(name: l.name, applied: l, previous: l, now: now) }
        } else {
            load()
        }
    }

    /// Nothing else may change the screens while a layout waits for its answer or its rollback.
    var busy: Bool { applying || rollingBack || trial.needsTimer }
    /// A layout trial or rollback is open, or a screen is turned off: resolution changes and TV mode wait.
    var holdsScreens: Bool { busy || !turnedOff.isEmpty || !ScreenOff.shared.list.isEmpty }
    /// Applying, saving and turning off need a quiet desktop: no trial (layout or resolution), no TV mode
    /// (also while it starts).
    var canAct: Bool { !busy && (preview || (!ScreenModes.shared.busy && !TVMode.shared.busy && ScreenOff.shared.list.isEmpty)) }

    // MARK: the saved list

    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Daylit/layouts.json")
    }

    /// This Mac's layouts, not in iCloud (UUIDs belong to these monitors). An unreadable file is moved aside, once.
    private func load() {
        guard let data = try? Data(contentsOf: Self.url), !data.isEmpty else { return }
        if let list = DisplayLayouts.decode(data) { layouts = list; return }
        let aside = Self.url.deletingLastPathComponent().appendingPathComponent("layouts.json.unreadable")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: Self.url, to: aside)
        Log.write("layouts: layouts.json unreadable, moved to layouts.json.unreadable; starting empty")
    }

    private func persist() -> Bool {
        guard !preview else { return true }
        do {
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = DisplayLayouts.encode(layouts) else { return false }
            try data.write(to: Self.url, options: .atomic)
            return true
        } catch {
            Log.write("layouts: could not save layouts.json: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: reading the screens

    private struct Snapshot {
        let layout: DisplayLayout
        let live: [LiveDisplay]
        let ids: [String: CGDirectDisplayID]
    }

    /// Every online display (mirrored ones too), read fresh. Nil when one cannot be keyed (no UUID or no mode):
    /// then nothing is saved or applied, because the layout could not be undone exactly.
    private func read(name: String = "", allowEmpty: Bool = false) -> Snapshot? {
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID, let u = Self.uuid(n) { names[u] = s.localizedName }
        }
        var out: [LayoutDisplay] = [], live: [LiveDisplay] = [], ids: [String: CGDirectDisplayID] = [:]
        let tv = TVMode.shared.displayID
        var byID: [CGDirectDisplayID: String] = [:]
        let online = onlineDisplays().filter { $0 != tv }
        for id in online { guard let u = Self.uuid(id) else { return nil }; byID[id] = u }
        for id in online {
            guard let u = byID[id], let cur = ScreenModes.currentMode(id) else { return nil }
            let mirrored = CGDisplayMirrorsDisplay(id)
            let target = mirrored == kCGNullDirectDisplay ? nil : byID[mirrored]
            if mirrored != kCGNullDirectDisplay && target == nil { return nil }
            let b = CGDisplayBounds(id)
            let rotation = CGDisplayRotation(id)
            out.append(LayoutDisplay(uuid: u, name: names[u] ?? "Screen", x: target == nil ? Int(b.origin.x) : 0, y: target == nil ? Int(b.origin.y) : 0,
                                     main: target == nil && CGDisplayIsMain(id) != 0, mirrorOf: target, mode: cur, rotation: rotation))
            live.append(LiveDisplay(uuid: u, modes: ScreenModes.modes(id).map(\.info), rotation: rotation))
            ids[u] = id
        }
        guard allowEmpty || !out.isEmpty else { return nil }
        return Snapshot(layout: DisplayLayout(name: name, displays: out), live: live, ids: ids)
    }

    private static func uuid(_ id: CGDirectDisplayID) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        let s = CFUUIDCreateString(nil, u) as String
        return s.isEmpty ? nil : s
    }

    func layoutBeforeTV() -> DisplayLayout? { read(allowEmpty: true)?.layout }

    /// Break the TV mirror first. Some modes are only listed once the screens are separate again.
    func restorePlacementBeforeTV(_ back: DisplayLayout) {
        let ids = Dictionary(onlineDisplays().compactMap { id in Self.uuid(id).map { ($0, id) } }, uniquingKeysWith: { first, _ in first })
        let steps = back.displays.compactMap { d -> LayoutStep? in
            guard ids[d.uuid] != nil else { return nil }
            let mirror = d.mirrorOf.flatMap { ids[$0] == nil ? nil : $0 }
            return LayoutStep(uuid: d.uuid, setMode: nil, place: true, mirrorOf: mirror, x: d.x, y: d.y)
        }
        guard steps.isEmpty || Self.commit(steps, ids: ids, permanently: false) else {
            Log.write("tv: macOS refused to put the screens back; restoring its saved layout")
            CGRestorePermanentDisplayConfiguration()
            return
        }
    }

    func restoreLayoutAfterTV(_ back: DisplayLayout) -> Bool {
        guard let current = read() else { return false }
        switch TV.restoreLayout(back, present: current.live, current: current.layout) {
        case .restored: return true
        case .pending(let steps):
            guard !steps.isEmpty else { return false }
            if Self.commit(steps, ids: current.ids, permanently: false) {
                return read().map { DisplayLayouts.isSame(back, as: $0.layout) } == true
            }
            Log.write("tv: macOS refused to restore the previous display modes and layout")
            return false
        }
    }

    /// Reads the displays again (the pane opens, the screens change) and retries any rollback. Also forgets
    /// turned-off screens that are gone or back on (see `TurnedOff.reconcile`).
    func refresh() {
        guard !preview else { return }
        now = ProcessInfo.processInfo.systemUptime
        if let snap = read() {
            for u in turnedOff.reconcile(with: snap.layout, now: now) { Log.write("layouts: \(u) is no longer turned off by Daylit") }
            screens = snap.layout.displays.compactMap { d in
                guard let id = snap.ids[d.uuid] else { return nil }
                let problem: TurnOffProblem? = { if case .failure(let p) = TurnOff.target(of: d.uuid, in: snap.layout) { return p }; return nil }()
                return Screen(id: d.uuid, name: turnedOff.places[d.uuid]?.name ?? d.name, builtIn: CGDisplayIsBuiltin(id) != 0, main: d.main,
                              mirrors: d.mirrorOf != nil, off: turnedOff.contains(d.uuid), turnOffProblem: problem)
            }
        } else {
            screens = []
        }
        // Screens whose picture Daylit turned off are no longer online, so they are listed from ScreenOff's own record.
        screens += ScreenOff.shared.list.entries.map { Screen(id: $0.key, name: $0.name, builtIn: false, main: false, mirrors: false, off: false, turnOffProblem: nil, pictureOff: true) }
        rollBack()
        updateTimer()
    }

    // MARK: user actions

    func saveCurrent(as raw: String) {
        guard let name = DisplayLayouts.cleanName(raw) else { message = "Give the layout a name first."; return }
        guard canAct else { message = LayoutProblem.busy.text; return }
        guard turnedOff.isEmpty else { message = "Turn the screens back on first: a layout never saves a screen Daylit turned off."; return }
        guard let snap = read(name: name) else { message = "Daylit could not read every screen (one has no ID), so nothing was saved."; return }
        // Saved only if it could be applied again: the same check as Apply (duplicate IDs, unusable modes, overlap, gaps).
        if case .failure(let p) = DisplayLayouts.plan(snap.layout, present: snap.live, current: nil) {
            message = "The screens are in an arrangement a layout cannot restore, so nothing was saved: \(p.text.replacingOccurrences(of: ", so the layout was not applied.", with: "."))"
            Log.write("layouts: not saved: \(p.text)")
            return
        }
        guard let list = DisplayLayouts.saving(snap.layout, into: layouts) else { message = "You can keep \(DisplayLayouts.maxLayouts) layouts. Delete one first."; return }
        let old = layouts
        layouts = list
        guard persist() else { layouts = old; message = "Daylit could not save the layout."; return }
        message = nil
        Log.write("layouts: saved \"\(name)\" (\(snap.layout.displays.count) screen(s))")
    }

    func delete(_ name: String) {
        let old = layouts
        layouts = DisplayLayouts.removing(name, from: layouts)
        if !persist() { layouts = old; message = "Daylit could not save the change." }
        else { Log.write("layouts: deleted \"\(name)\"") }
    }

    /// Tries the layout for this app only, with the 15 s Keep / Go Back. Nothing changes unless the whole
    /// layout is valid, and the arrangement from before can be put back exactly. What macOS then really did
    /// is read back: if it moved screens, that is what Keep saves.
    func apply(_ name: String) {
        guard let layout = layouts.first(where: { $0.name == name }) else { return }
        guard canAct, turnedOff.isEmpty else { message = LayoutProblem.busy.text; return }
        applying = true; defer { applying = false }
        guard let snap = read() else { message = "Daylit could not read every screen (one has no ID), so nothing changed."; return }
        if DisplayLayouts.isSame(layout, as: snap.layout) { message = "\"\(name)\" is already how the screens are."; return }
        let steps: [LayoutStep]
        switch DisplayLayouts.plan(layout, present: snap.live, current: snap.layout) {
        case .failure(let p): message = p.text; Log.write("layouts: \"\(name)\" not applied: \(p.text)"); return
        case .success(let s): steps = s
        }
        // A trial can only be undone to an arrangement Daylit can set exactly: refuse to start one otherwise.
        guard case .success = DisplayLayouts.plan(snap.layout, present: snap.live, current: nil) else {
            message = "The screens are now in an arrangement Daylit could not go back to. Change them in System Settings → Displays."
            return
        }
        guard Self.commit(steps, ids: snap.ids, permanently: false) else {
            message = "macOS would not apply \"\(name)\"; nothing changed."
            Log.write("layouts: macOS refused \"\(name)\"")
            return
        }
        message = nil
        var applied = layout
        if let after = read(name: name), !DisplayLayouts.isSame(layout, as: after.layout) {
            applied = after.layout
            Log.write("layouts: \"\(name)\" came out different from the layout; Keep will save what macOS did")
        }
        now = ProcessInfo.processInfo.systemUptime
        trial.started(name: name, applied: applied, previous: snap.layout, now: now)
        Log.write("layouts: applied \"\(name)\", waiting for Keep")
        refresh()
    }

    /// Keeps the layout: saved for good. The trial is closed first, so a Keep after the deadline is refused
    /// (the rollback runs) and the time cannot run out during the save. Only the arrangement that was tried
    /// is saved: if the screens changed during the countdown (a move in System Settings, a plug), Keep is
    /// refused and everything goes back. If the save fails it goes back too.
    func keep() {
        guard !applying, preview || !TVMode.shared.busy else { return }
        applying = true; defer { applying = false }
        now = ProcessInfo.processInfo.systemUptime
        guard let t = trial.keep(now: now) else { tick(); return }
        if !preview {
            guard let snap = read(), DisplayLayouts.isSame(t.applied, as: snap.layout) else {
                message = "The screens changed during the countdown, so the layout was not kept; going back."
                Log.write("layouts: \"\(t.name)\" not kept: the screens changed during the countdown")
                trial.queueRollback(t.previous)
                rollBack(); updateTimer(); return
            }
            guard case .success(let steps) = DisplayLayouts.plan(t.applied, present: snap.live, current: nil),
                  Self.commit(steps, ids: snap.ids, permanently: true) else {
                message = "macOS would not save it; going back."
                trial.queueRollback(t.previous)
                rollBack(); updateTimer(); return
            }
        }
        Log.write("layouts: kept \"\(t.name)\"")
        refresh()
    }

    func goBack() {
        guard !applying, preview || !TVMode.shared.busy else { return }
        trial.revert()
        rollBack()
        updateTimer()
    }

    /// Mirrors the display into the main one, for this app only. Refused for the main display and whenever it
    /// would leave no active screen (the rule is `TurnOff.target`).
    func turnOff(_ uuid: String) {
        guard canAct else { message = LayoutProblem.busy.text; return }
        guard let snap = read() else { message = "Daylit could not read every screen (one has no ID), so nothing changed."; return }
        now = ProcessInfo.processInfo.systemUptime
        turnedOff.reconcile(with: snap.layout, now: now)
        let target: String
        switch TurnOff.target(of: uuid, in: snap.layout) {
        case .failure(let p): message = p.text; return
        case .success(let t): target = t
        }
        guard let d = snap.layout.display(uuid), let main = snap.layout.display(target),
              Self.commit([LayoutStep(uuid: uuid, setMode: nil, place: true, mirrorOf: target, x: 0, y: 0)], ids: snap.ids, permanently: false) else {
            message = "macOS would not turn that screen off; nothing changed."
            Log.write("layouts: macOS refused to turn \(uuid) off")
            return
        }
        turnedOff.turnedOff(d, main: main, now: now)
        message = nil
        Log.write("layouts: \(d.name) turned off (mirrors \(main.name))")
        refresh()
        // macOS may report the mirror late: look again once the grace is over, so a failed one does not linger.
        DispatchQueue.main.asyncAfter(deadline: .now() + TurnedOff.grace + 0.2) { MainActor.assumeIsolated { [weak self] in self?.refresh() } }
    }

    /// Turns the picture off with the USB kept on (ScreenOff.swift). The pane shows why it was refused.
    func turnOffPicture(_ uuid: String) {
        let r = ScreenOff.shared.turnOffOrSleep(uuid)
        message = r.error ?? r.note
        refresh()
    }

    func turnOnPicture(_ uuid: String) {
        message = ScreenOff.shared.turnOn(uuid)
        refresh()
    }

    /// Back on, with its own mode and place (and the main screen's mode) as before.
    func turnOn(_ uuid: String) {
        guard let p = turnedOff.places[uuid] else { return }
        guard let snap = read() else { message = "Daylit could not read every screen, so nothing changed."; return }
        let steps: [LayoutStep]
        switch turnedOff.turnOnSteps(uuid, current: snap.layout, present: snap.live) {
        case .success(let s): steps = s
        case .failure(let problem):
            message = problem.text   // the record stays when an original mode is missing: Turn On can be tried again
            if problem == .notOff { refresh() }
            return
        }
        guard Self.commit(steps, ids: snap.ids, permanently: false) else {
            message = "macOS would not turn \(p.name) back on. Unplugging it or quitting Daylit brings it back."
            Log.write("layouts: macOS refused to turn \(p.name) back on")
            return
        }
        turnedOff.turnedOn(uuid)
        message = nil
        Log.write("layouts: \(p.name) turned back on")
        refresh()
    }

    // MARK: internals

    /// Applies the queued rollback (fresh read), for this app only: a rejected trial must not change what is
    /// saved. A rollback macOS does not take stays queued, retried every second and at every screen change.
    /// If a monitor was plugged or unplugged meanwhile, what can still be put back is put back (the screens
    /// still there, exact modes and places); the rest stays as it is until Daylit quits.
    private func rollBack() {
        guard !rollingBack, preview || !TVMode.shared.busy, let back = trial.pending else { return }
        rollingBack = true; defer { rollingBack = false }
        if preview { trial.restored(); return }
        guard let snap = read() else { return }
        switch DisplayLayouts.plan(back, present: snap.live, current: snap.layout) {
        case .success(let steps):
            guard steps.isEmpty || Self.commit(steps, ids: snap.ids, permanently: false) else {
                message = "The screens could not go back by themselves yet; Daylit keeps trying. Or use System Settings → Displays."
                return
            }
            trial.restored()
            Log.write("layouts: went back to the arrangement from before")
        case .failure(let p):
            let partial = DisplayLayouts.partialRollback(back, present: snap.live, current: snap.layout)
            let steps = partial.steps
            guard steps.isEmpty || Self.commit(steps, ids: snap.ids, permanently: false) else {
                message = "The screens could not go back by themselves yet; Daylit keeps trying. Or use System Settings → Displays."
                return
            }
            // Never settle while a screen is left at a mode that is not its original: keep trying until it is listed.
            guard partial.complete else {
                message = "A screen's original resolution is not available right now, so it could not go back yet; Daylit keeps trying. Or use System Settings → Displays."
                return
            }
            trial.restored()
            message = steps.isEmpty
                ? "A screen was plugged or unplugged during the trial, so Daylit could not go back by itself. The layout stays until Daylit quits; or use System Settings → Displays."
                : "A screen was plugged or unplugged during the trial. Daylit put back the screens that are still connected; the rest stays as it is until Daylit quits, or use System Settings → Displays."
            Log.write("layouts: rollback was partial (\(steps.count) step(s)): \(p.text)")
        }
        refresh()
    }

    /// The timer runs while a trial or rollback is open. The screen-change observer also runs while a screen
    /// is turned off, whether or not the pane is open, so a screen unplugged or switched back on elsewhere is noticed.
    private func updateTimer() {
        if trial.needsTimer {
            if timer == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
                t.tolerance = 0.1
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        } else {
            timer?.invalidate(); timer = nil
        }
        if (trial.needsTimer || !turnedOff.isEmpty) && !preview {
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        } else if let o = observer {
            NotificationCenter.default.removeObserver(o); observer = nil
        }
    }

    private func tick() {
        now = ProcessInfo.processInfo.systemUptime
        if trial.tick(now: now) { message = "No answer in \(Int(ModeSession.window)) seconds, so the screens went back." }
        rollBack()
        updateTimer()
    }

    // MARK: CoreGraphics

    /// One configuration transaction for every step: any refusal cancels all of it. Modes are the ones macOS
    /// listed for the display (the step carries that listing's id). For this app only unless `permanently`.
    private static func commit(_ steps: [LayoutStep], ids: [String: CGDirectDisplayID], permanently: Bool) -> Bool {
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        func fail() -> Bool { CGCancelDisplayConfiguration(cfg); return false }
        for s in steps {
            guard let id = ids[s.uuid] else { return fail() }
            if let m = s.setMode {
                guard let cg = ScreenModes.modes(id).first(where: { $0.info.id == m.id })?.cg,
                      CGConfigureDisplayWithDisplayMode(cfg, id, cg, nil) == .success else { return fail() }
            }
            if s.place {
                var target = kCGNullDirectDisplay
                if let t = s.mirrorOf { guard let tid = ids[t] else { return fail() }; target = tid }
                guard CGConfigureDisplayMirrorOfDisplay(cfg, id, target) == .success else { return fail() }
                if s.mirrorOf == nil, CGConfigureDisplayOrigin(cfg, id, Int32(clamping: s.x), Int32(clamping: s.y)) != .success { return fail() }
            }
        }
        // Complete consumes the handle, so a failure here is not cancelled.
        return CGCompleteDisplayConfiguration(cfg, permanently ? .permanently : .forAppOnly) == .success
    }
}

// MARK: the pane

/// The Keep / Go Back question of a layout being tried, and the last refusal. Shown on both screen panes, because a
/// trial changes the screens whichever pane it was started from, and its countdown must stay in view.
struct LayoutTrialBanner: View {
    static let scrollID = "layout-confirmation"
    @ObservedObject var c: ScreenLayouts
    var body: some View {
        if let t = c.trial.trying, let left = c.trial.secondsLeft(now: c.now) {
            let saved = c.layouts.first { $0.name == t.name }
            let adjusted = saved.map { !DisplayLayouts.isSame($0, as: t.applied) } ?? false
            Section {
                DisplayTrialConfirmation(question: "Keep \"\(t.name)\"?", subject: "layout \(t.name)",
                                         notice: adjusted ? "macOS adjusted this layout. Keep saves the adjusted arrangement." : nil,
                                         seconds: left, preview: c.preview, keep: { c.keep() }, goBack: { c.goBack() })
                    .id(Self.scrollID)
            }
        }
        if let m = c.message {
            Section { Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
        }
    }
}

/// Settings → Screens: each connected screen (mirror it, turn it off keeping its USB, bring it back) and a screen shown in a window.
struct ScreensPane: View {
    @ObservedObject var c: ScreenLayouts
    /// Snapshots pass made-up screens; otherwise the screens macOS has now, refreshed when the arrangement changes.
    var windowChoices: [(id: CGDirectDisplayID, name: String)]? = nil
    var showVirtual: () -> Void = {}
    @State private var displays: [(id: CGDirectDisplayID, name: String)] = ScreensPane.currentDisplays()

    static func currentDisplays() -> [(id: CGDirectDisplayID, name: String)] {
        NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { ($0, s.localizedName) }
        }
    }

    var body: some View {
        let names = InputRule.menuLabels(c.screens.map(\.name))
        let choices = windowChoices ?? displays
        let choiceNames = InputRule.menuLabels(choices.map(\.name))
        Form {
            LayoutTrialBanner(c: c)
            Section {
                if c.screens.isEmpty {
                    Label("No screens could be read.", systemImage: "display.trianglebadge.exclamationmark").foregroundStyle(.secondary)
                }
                ForEach(Array(c.screens.enumerated()), id: \.element.id) { index, s in
                    let displayName = names[index]
                    HStack {
                        Label(s.name, systemImage: s.builtIn ? "laptopcomputer" : "display")
                        Text(status(s)).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        if s.pictureOff {
                            Button("Turn On") { c.turnOnPicture(s.id) }
                                .accessibilityLabel("Turn On \(displayName)")
                        } else if s.off {
                            Button("Turn On") { c.turnOn(s.id) }
                                .accessibilityLabel("Turn On \(displayName)")
                                .disabled(c.busy)
                        } else if !s.builtIn {
                            Button("Mirror") { c.turnOff(s.id) }
                                .accessibilityLabel("Mirror \(displayName)")
                                .disabled(s.turnOffProblem != nil || !c.canAct)
                                .help(s.turnOffProblem?.text ?? "Mirror this screen into the main one. The monitor stays on and keeps its picture.")
                            // The last screen that shows a picture is slept instead of turned off (not read in previews: no real screens).
                            let sleeps = !c.preview && ScreenOff.shared.sleepsInstead(s.id)
                            Button(sleeps ? "Sleep Screens" : "Turn Off (Keep USB)") { c.turnOffPicture(s.id) }
                                .accessibilityLabel(sleeps ? "Sleep Screens" : "Turn Off \(displayName) (Keep USB)")
                                .disabled((s.turnOffProblem == .onlyScreen && !sleeps) || s.mirrors || !c.canAct)
                                .help(sleeps ? DisplayOff.sleepHelp : "Take this screen out of the desktop so the monitor goes to standby with its USB hub still on")
                        }
                    }
                }
            } header: { Text("Screens") } footer: {
                Text("Mirror stops using a screen as a desktop by mirroring the main screen into it; the monitor stays on and shows that picture. Turn Off (Keep USB) removes the screen from the desktop altogether: the monitor gets no signal and goes to standby, and its USB hub, webcam and Ethernet keep working (the monitor's own power button would switch them off). Either one comes back with Turn On or when Daylit quits; Turn Off (Keep USB) uses a private macOS call. Turn Off (Keep USB) also works on the main screen: Daylit first makes the largest other screen the main one, and gives the main role back when the screen returns, as long as that screen is still the main one. Mirror cannot be used on the main screen, and the last active screen cannot be turned off either way.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, d in
                    let open = PictureWindows.open.contains { $0.displayID == d.id }
                    LabeledContent(d.name) {
                        Button(open ? "Show Window" : "Open in Window") {
                            PictureWindows.show(displayID: d.id, name: d.name)
                        }
                        .accessibilityLabel(open ? "Show window for \(choiceNames[index])" : "Open \(choiceNames[index]) in a window")
                    }
                }
            } header: { Text("Show a screen in a window") } footer: {
                Text("A resizable window that stays on top and shows the screen live. macOS asks for the Screen Recording permission the first time; Daylit captures only while a window is open.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Add a Virtual Screen…", action: showVirtual)
            } footer: {
                Text("Virtual screens and TV mode are on the Virtual Screens & TV Mode page.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { c.refresh(); displays = Self.currentDisplays() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            c.refresh(); displays = Self.currentDisplays()
        }
        .onReceive(VirtualScreens.shared.$entries) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { displays = Self.currentDisplays() }
        }
    }

    private func status(_ s: ScreenLayouts.Screen) -> String {
        s.pictureOff ? "Picture off, USB on" : s.off ? "Mirrored by Daylit" : s.mirrors ? "Mirroring" : s.main ? "Main" : ""
    }
}

/// Settings → Layouts: the saved layouts.
struct LayoutsPane: View {
    @ObservedObject var c: ScreenLayouts
    @State private var name = ""

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                LayoutTrialBanner(c: c)
                Section {
                    if c.layouts.isEmpty {
                        Text("No layouts yet. Arrange your screens, then save them here.").foregroundStyle(.secondary)
                    }
                    ForEach(c.layouts, id: \.name) { l in
                        HStack {
                            Label(l.name, systemImage: "rectangle.3.group")
                            Text("\(l.displays.count) screen\(l.displays.count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Apply") { c.apply(l.name) }
                                .accessibilityLabel("Apply layout \(l.name)")
                                .disabled(!c.canAct || !c.turnedOff.isEmpty)
                            Button { c.delete(l.name) } label: { Image(systemName: "trash") }
                                .accessibilityLabel("Delete layout \(l.name)")
                                .help("Delete \"\(l.name)\"")
                                .disabled(c.busy)
                        }
                    }
                    HStack {
                        TextField("Name", text: $name).onSubmit(save)
                        Button("Save Current Layout", action: save).disabled(DisplayLayouts.cleanName(name) == nil)
                    }
                } header: { Text("Saved layouts") } footer: {
                    Text("A layout holds which screen is main, where each sits, what mirrors what and each screen's resolution and refresh rate, by screen. It applies only when every screen in it is connected, and then changes everything or nothing. It goes back by itself in \(Int(ModeSession.window)) seconds unless you keep it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: c.trial.isTrying, initial: true) { _, isTrying in
                if isTrying, !c.preview { scroll.scrollTo(LayoutTrialBanner.scrollID) }
            }
        }
        .onAppear { c.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in c.refresh() }
    }

    private func save() {
        guard DisplayLayouts.cleanName(name) != nil else { return }
        c.saveCurrent(as: name)
        if c.message == nil { name = "" }
    }
}
