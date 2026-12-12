// Resolution, sharp text and refresh rate per display (macOS only), from Settings → Resolution.
// The decisions (slider stops, the pick, the "Keep this?" countdown and its bookkeeping per display) are in
// DaylitCore/DisplayModes.swift; this file lists the modes macOS offers and applies one.
// A change is applied "for this app only" first, so macOS undoes it by itself if Daylit quits or crashes
// before the user confirms; only Keep (and Undo of a kept change) writes the saved layout. Going back
// from a trial is app-only too, so rejecting a trial never changes the saved setting. Displays are keyed by
// UUID (a numeric id can be reused by another monitor). Only modes macOS lists are offered: no virtual
// screen is made for a real monitor, and rotation is left out (it has no public API). Windows has no twin yet.
import AppKit
import CoreGraphics
import SwiftUI
import DaylitCore

@MainActor final class ScreenModes: ObservableObject {
    static let shared = ScreenModes()

    struct Entry: Identifiable {
        let id: String   // the display's UUID
        let displayID: CGDirectDisplayID
        let name: String
        var modes: [DisplayMode]
        var current: DisplayMode
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var trials = ModeTrials()
    @Published private(set) var now: Double = ProcessInfo.processInfo.systemUptime
    @Published var message: String?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var rollingBack = false
    private var changing = false
    /// Snapshots and tests: made-up displays, and nothing is ever applied.
    let preview: Bool

    init(preview entries: [Entry]? = nil, waiting: String? = nil) {
        self.preview = entries != nil
        if let entries { self.entries = entries }
        if let waiting, let e = entries?.first(where: { $0.id == waiting }) {
            trials.started(waiting, from: e.current, now: now)   // a fresh countdown: the snapshot reads "15 s"
        }
    }

    func session(_ uuid: String) -> ModeSession { trials.session(uuid) }
    var busy: Bool { changing || rollingBack || trials.needsTimer }
    private var screensAvailable: Bool { preview || (!TVMode.shared.busy && !ScreenLayouts.shared.holdsScreens) }
    func canChange(_ uuid: String) -> Bool { !changing && !rollingBack && trials.canChange(uuid) && screensAvailable }

    /// The displays that exist right now, by UUID, read fresh: never from `entries`, which can be stale.
    private func live() -> [String: CGDirectDisplayID] {
        Dictionary(externalScreens().map { ($0.uuid, $0.id) }, uniquingKeysWith: { a, _ in a })
    }

    /// Reads the displays again (the pane opens, the screens change) and retries any rollback.
    func refresh() {
        guard !preview else { return }
        entries = externalScreens().compactMap { s -> Entry? in
            guard let cur = Self.currentMode(s.id) else { return nil }
            return Entry(id: s.uuid, displayID: s.id, name: s.name, modes: Self.modes(s.id).map(\.info), current: cur)
        }
        now = ProcessInfo.processInfo.systemUptime
        rollBack()
        updateTimer()
    }

    // MARK: user actions

    /// Applies the mode for `size` and density, keeping the refresh rate when the size has it.
    func choose(_ uuid: String, size: DisplaySize, hiDPI: Bool, refresh: Double?) {
        guard canChange(uuid), let e = entries.first(where: { $0.id == uuid }),
              let want = DisplayModes.pick(e.modes, size: size, hiDPI: hiDPI, refresh: refresh),
              !e.current.same(as: want) else { return }
        // A trial can only be rolled back to a mode macOS lists exactly: refuse to start one otherwise.
        guard DisplayModes.exact(e.modes, e.current) != nil else {
            message = "\(e.name) is in a mode macOS does not list, so Daylit could not go back from a change. Pick its size in System Settings → Displays."
            return
        }
        message = nil
        changing = true; defer { changing = false }
        if !preview {
            guard let id = live()[uuid], Self.apply(id, want, permanently: false) else {
                message = "macOS would not switch \(e.name) to \(Self.describe(want))."
                Log.write("screen: \(e.name): macOS refused \(Self.describe(want))")
                return
            }
        }
        now = ProcessInfo.processInfo.systemUptime   // the countdown starts from this moment
        trials.started(uuid, from: e.current, now: now)
        if let i = entries.firstIndex(where: { $0.id == uuid }) { entries[i].current = want }
        Log.write("screen: \(e.name) \(Self.describe(e.current)) -> \(Self.describe(want)), waiting for Keep")
        updateTimer()
    }

    /// Keeps the new mode: saved for good, and the old one joins Undo. Too late (time up): it goes back.
    func keep(_ uuid: String) {
        now = ProcessInfo.processInfo.systemUptime
        guard let e = entries.first(where: { $0.id == uuid }) else { return }
        guard !changing, screensAvailable else { return }
        guard trials.canKeep(uuid, now: now) else { tick(); return }
        changing = true; defer { changing = false }
        if !preview {
            guard let id = live()[uuid], Self.apply(id, e.current, permanently: true) else {
                message = "macOS would not save it; going back."
                revert(uuid); return
            }
        }
        trials.keep(uuid, now: now)
        Log.write("screen: kept \(Self.describe(e.current)) on \(e.name)")
        updateTimer()
    }

    func revert(_ uuid: String) {
        guard preview || !TVMode.shared.busy else { return }
        trials.revert(uuid)
        rollBack()
        updateTimer()
    }

    /// Goes back to the previous kept mode, saved for good (it is what was saved before). Only that exact
    /// mode: if macOS does not list it now, nothing changes and the history entry stays.
    func undo(_ uuid: String) {
        guard canChange(uuid), let e = entries.first(where: { $0.id == uuid }), let back = trials.undoTarget(uuid) else { return }
        changing = true; defer { changing = false }
        if !preview {
            guard let id = live()[uuid], Self.apply(id, back, permanently: true) else {
                message = "\(e.name) could not go back to \(Self.describe(back)) right now. Use System Settings → Displays."
                Log.write("screen: \(e.name): could not undo to \(Self.describe(back))")
                return
            }
        }
        trials.undone(uuid)
        if let i = entries.firstIndex(where: { $0.id == uuid }) { entries[i].current = back }
        Log.write("screen: \(e.name) undone: \(Self.describe(back))")
    }

    // MARK: internals

    /// Applies every queued rollback whose display is there right now (by UUID, fresh read), for this app
    /// only: a rejected trial must not change what is saved. A rollback that macOS does not take stays
    /// queued and is tried again every second and at every screen change.
    private func rollBack() {
        // Applying a mode can run the run loop, so the screen-change observer may call this again before the
        // first pass has marked its rollback done: one pass at a time, or the revert runs and logs twice.
        guard !rollingBack, preview || !TVMode.shared.busy else { return }
        rollingBack = true; defer { rollingBack = false }
        let present = preview ? Set(entries.map(\.id)) : Set(live().keys)
        for u in trials.dropAbsent(present: present) { Log.write("screen: \(u) is gone; its pending rollback is dropped (the change was for Daylit only)") }
        for r in trials.due(present: present) {
            let name = entries.first(where: { $0.id == r.uuid })?.name ?? "A screen"
            if !preview {
                guard let id = live()[r.uuid], Self.apply(id, r.mode, permanently: false) else { continue }
                if let i = entries.firstIndex(where: { $0.id == r.uuid }), let cur = Self.currentMode(id) { entries[i].current = cur }
            } else if let i = entries.firstIndex(where: { $0.id == r.uuid }) { entries[i].current = r.mode }
            trials.restored(r.uuid)
            Log.write("screen: \(name) went back to \(Self.describe(r.mode))")
        }
        if trials.pending.keys.contains(where: { present.contains($0) }) {
            message = "A screen could not go back by itself yet; Daylit keeps trying. Or use System Settings → Displays."
        }
    }

    /// The timer, and the screen-change observer, exist only while a trial or a rollback is open.
    private func updateTimer() {
        if trials.needsTimer {
            if timer == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
                t.tolerance = 0.1
                RunLoop.main.add(t, forMode: .common)   // also while a menu is open or the slider is held
                timer = t
            }
            if observer == nil && !preview {
                observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        } else {
            timer?.invalidate(); timer = nil
            if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        }
    }

    private func tick() {
        now = ProcessInfo.processInfo.systemUptime
        if !trials.tick(now: now).isEmpty { message = "No answer in \(Int(ModeSession.window)) seconds, so the screen went back." }
        rollBack()
        updateTimer()
    }

    // MARK: CoreGraphics

    static func modes(_ id: CGDirectDisplayID) -> [(cg: CGDisplayMode, info: DisplayMode)] {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let all = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
        return all.map { ($0, info($0)) }
    }

    private static func info(_ m: CGDisplayMode) -> DisplayMode {
        DisplayMode(id: m.ioDisplayModeID, width: m.width, height: m.height, pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight,
                    refresh: m.refreshRate, usable: m.isUsableForDesktopGUI())
    }

    static func currentMode(_ id: CGDirectDisplayID) -> DisplayMode? { CGDisplayCopyDisplayMode(id).map(info) }

    /// Switches one display. For this app only unless `permanently`: macOS then undoes it if Daylit dies.
    /// A refusal at any step cancels the whole transaction, so nothing is half-applied.
    private static func apply(_ id: CGDirectDisplayID, _ want: DisplayMode, permanently: Bool) -> Bool {
        let all = modes(id)
        guard let pick = DisplayModes.exact(all.map(\.info), want), let target = all.first(where: { $0.info.id == pick.id })?.cg else { return false }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        guard CGConfigureDisplayWithDisplayMode(cfg, id, target, nil) == .success else { CGCancelDisplayConfiguration(cfg); return false }
        // Complete consumes the handle, so a failure here is not cancelled.
        return CGCompleteDisplayConfiguration(cfg, permanently ? .permanently : .forAppOnly) == .success
    }

    static func describe(_ m: DisplayMode) -> String {
        "\(m.width)x\(m.height)\(m.hiDPI ? " sharp" : "")" + (m.knownRefresh ? " \(DisplayModes.rateText(m.refresh))" : "")
    }
}

// MARK: the pane

struct ResolutionPane: View {
    @ObservedObject var c: ScreenModes

    var body: some View {
        let names = InputRule.menuLabels(c.entries.map(\.name))
        let trying = c.entries.first { c.session($0.id).isTrying }?.id
        ScrollViewReader { scroll in
            Form {
                if c.entries.isEmpty {
                    Section {
                        Label("No external monitor connected. Plug one in to change its resolution.", systemImage: "display.trianglebadge.exclamationmark")
                            .foregroundStyle(.secondary)
                    }
                }
                if let m = c.message {
                    Section { Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
                }
                ForEach(Array(c.entries.enumerated()), id: \.element.id) { index, e in
                    ScreenSection(c: c, e: e, displayName: names[index])
                }
            }
            .onChange(of: trying, initial: true) { _, id in
                if let id, !c.preview { scroll.scrollTo(id) }
            }
        }
        .onAppear { c.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in c.refresh() }
    }
}

/// One confirmation for both resolution and layout trials.
struct DisplayTrialConfirmation: View {
    let question: String
    let subject: String
    var notice: String? = nil
    let seconds: Int
    let preview: Bool
    let keep: () -> Void
    let goBack: () -> Void
    @FocusState private var backHasFocus: Bool
    @AccessibilityFocusState private var backHasAccessibilityFocus: Bool

    private var countdown: String { "Going back in \(seconds) \(seconds == 1 ? "second" : "seconds")." }

    var body: some View {
        let detail = notice.map { " \($0)" } ?? ""
        VStack(alignment: .leading, spacing: 8) {
            Label("\(question)\(detail) Going back in \(seconds) s.", systemImage: "timer")
                .font(.callout.weight(.semibold))
                .accessibilityLabel("\(question)\(detail)")
                .accessibilityValue(countdown)
            HStack {
                Button("Go Back", action: goBack)
                    .accessibilityLabel("Go Back from \(subject).\(detail)")
                    .keyboardShortcut(.defaultAction)
                    .focused($backHasFocus)
                    .accessibilityFocused($backHasAccessibilityFocus)
                Button("Keep", action: keep)   // not the default button: Return must not confirm by accident
                    .accessibilityLabel("Keep \(subject).\(detail)")
            }
        }
        .task {
            guard !preview else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            backHasFocus = true
            backHasAccessibilityFocus = true
            AccessibilityNotification.Announcement("Keep \(subject)?\(detail) \(countdown) Return goes back; to keep, Tab to Keep and press Space.").post()
        }
        // Give one warning even if a delayed tick skips five seconds.
        .onChange(of: seconds) { previous, left in
            guard !preview, previous > 5, (1...5).contains(left) else { return }
            AccessibilityNotification.Announcement(countdown).post()
        }
    }
}

private struct ScreenSection: View {
    @ObservedObject var c: ScreenModes
    let e: ScreenModes.Entry
    let displayName: String
    /// The slider's position while it moves: the mode changes when the drag ends (or, for the keyboard, a
    /// moment after the last key), not at every stop.
    @State private var dragging: Double?
    @State private var editing = false
    @State private var settle: Task<Void, Never>?

    var session: ModeSession { c.session(e.id) }
    var locked: Bool { !c.canChange(e.id) }
    var canSwitchDensity: Bool { DisplayModes.canSwitchDensity(e.modes, fromHiDPI: sharp) }
    var sharp: Bool { e.current.hiDPI }
    var stops: [DisplaySize] { DisplayModes.stops(e.modes, hiDPI: sharp) }
    var here: Int { DisplayModes.nearestStop(stops, to: e.current.size) ?? 0 }
    var shown: Int { min(max(Int((dragging ?? Double(here)).rounded()), 0), max(stops.count - 1, 0)) }
    var rates: [Double] { DisplayModes.rates(e.modes, size: e.current.size, hiDPI: sharp) }

    /// Any other action on this display drops a queued slider apply.
    func dropSlider() { settle?.cancel(); settle = nil; dragging = nil }

    func applySlider() {
        guard let d = dragging, !stops.isEmpty else { return }
        dragging = nil
        let i = min(max(Int(d.rounded()), 0), stops.count - 1)
        c.choose(e.id, size: stops[i], hiDPI: sharp, refresh: e.current.refresh)
    }

    var body: some View {
        Section {
            if let left = session.secondsLeft(now: c.now) {
                DisplayTrialConfirmation(question: "Keep this screen setting?", subject: "settings for \(displayName)",
                                         seconds: left, preview: c.preview,
                                         keep: { dropSlider(); c.keep(e.id) }, goBack: { dropSlider(); c.revert(e.id) })
                    .id(e.id)
            }
            if stops.count > 1 {
                let size = stops[shown]
                LabeledContent {
                    Text(size.text).monospacedDigit().foregroundStyle(.secondary)
                } label: { Row("Looks like", "arrow.up.left.and.arrow.down.right") }
                Slider(value: Binding(get: { dragging ?? Double(here) }, set: { dragging = $0 }),
                       in: 0...Double(stops.count - 1), step: 1, onEditingChanged: { isEditing in
                    editing = isEditing
                    settle?.cancel()
                    if !isEditing { applySlider() }
                })
                .labelsHidden()
                .accessibilityLabel("Resolution for \(displayName)")
                .accessibilityValue("\(size.width) by \(size.height) points")
                .disabled(locked)
                // Arrow keys may move the slider without an "editing" phase: apply once they stop.
                .onChange(of: dragging) { _, v in
                    settle?.cancel()
                    guard v != nil, !editing else { return }
                    settle = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        if !Task.isCancelled { applySlider() }
                    }
                }
            }
            Toggle(isOn: Binding(get: { sharp }, set: { on in
                dropSlider()
                // Pick the closest size at the other density.
                let other = DisplayModes.stops(e.modes, hiDPI: on)
                guard let i = DisplayModes.nearestStop(other, to: e.current.size) else { return }
                c.choose(e.id, size: other[i], hiDPI: on, refresh: e.current.refresh)
            })) { Row("Sharp text", "textformat.size") }
            .accessibilityLabel("Sharp text for \(displayName)")
            .disabled(!canSwitchDensity || locked)
            if rates.count > 1, e.current.knownRefresh {
                Picker(selection: Binding(get: { rates.first { abs($0 - e.current.refresh) < 0.01 } ?? e.current.refresh }, set: { hz in
                    dropSlider()
                    c.choose(e.id, size: e.current.size, hiDPI: sharp, refresh: hz)
                })) {
                    ForEach(rates, id: \.self) { Text(DisplayModes.rateText($0)).tag($0) }
                } label: { Row("Refresh rate", "gauge.with.dots.needle.33percent") }
                .accessibilityLabel("Refresh rate for \(displayName)")
                .disabled(locked)
            }
            HStack {
                Spacer()
                Button("Undo Last Change") { dropSlider(); c.undo(e.id) }
                    .accessibilityLabel("Undo last resolution change for \(displayName)")
                    .disabled(!c.trials.canUndo(e.id) || locked)
            }
        } header: {
            Label(e.name, systemImage: "display")
        } footer: {
            Text(footer).font(.caption).foregroundStyle(.secondary)
        }
    }

    var footer: String {
        let rate = e.current.knownRefresh ? ", \(DisplayModes.rateText(e.current.refresh))" : ""
        let now = "Now \(e.current.width) × \(e.current.height) points, \(e.current.pixelWidth) × \(e.current.pixelHeight) pixels\(rate)."
        let densityNote = sharp
            ? " This monitor offers only sharp (double density) modes in macOS."
            : " This monitor offers no sharp (double density) modes in macOS."
        let other = locked && !session.isTrying ? " Another screen is waiting for Keep or to go back." : ""
        return now + (canSwitchDensity ? "" : densityNote) + other + " A change goes back by itself in \(Int(ModeSession.window)) seconds unless you keep it."
    }
}
