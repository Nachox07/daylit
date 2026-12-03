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
    /// Snapshots and tests: made-up displays, and nothing is ever applied.
    private let preview: Bool

    init(preview entries: [Entry]? = nil, waiting: String? = nil) {
        self.preview = entries != nil
        if let entries { self.entries = entries }
        if let waiting, let e = entries?.first(where: { $0.id == waiting }) {
            trials.started(waiting, from: e.current, now: now)   // a fresh countdown: the snapshot reads "15 s"
        }
    }

    func session(_ uuid: String) -> ModeSession { trials.session(uuid) }
    /// Nothing can be changed while any display waits for its answer: keeping one saves the whole layout.
    func canChange(_ uuid: String) -> Bool { !trials.anyTrying && trials.canChange(uuid) }

    /// Reads the displays again: when the pane opens, when the screens change, and while a revert waits for
    /// its display. A trial outlives its display going away for a moment.
    func refresh() {
        guard !preview else { return }
        entries = externalScreens().compactMap { s -> Entry? in
            guard let cur = Self.currentMode(s.id) else { return nil }
            return Entry(id: s.uuid, displayID: s.id, name: s.name, modes: Self.modes(s.id).map(\.info), current: cur)
        }
        now = ProcessInfo.processInfo.systemUptime
        for r in trials.arrived(present: Set(entries.map(\.id)), now: now) { restore(r, why: "went back after the screen returned") }
        updateTimer()
    }

    // MARK: user actions

    /// Applies the mode for `size` and density, keeping the refresh rate when the size has it.
    func choose(_ uuid: String, size: DisplaySize, hiDPI: Bool, refresh: Double?) {
        guard trials.canChange(uuid),
              let e = entries.first(where: { $0.id == uuid }),
              let want = DisplayModes.pick(e.modes, size: size, hiDPI: hiDPI, refresh: refresh) else { return }
        guard !e.current.same(as: want) else { return }
        message = nil
        if !preview && !Self.apply(e.displayID, want, permanently: false) {
            message = "macOS would not switch \(e.name) to \(Self.describe(want))."
            Log.write("screen: \(e.name): macOS refused \(Self.describe(want))")
            return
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
        guard trials.canKeep(uuid, now: now) else { tick(); return }
        if !preview && !Self.apply(e.displayID, e.current, permanently: true) {
            message = "macOS would not save it; going back."
            revert(uuid); return
        }
        trials.keep(uuid, now: now)
        Log.write("screen: kept \(Self.describe(e.current)) on \(e.name)")
        updateTimer()
    }

    func revert(_ uuid: String) {
        guard let back = trials.revert(uuid) else { return }
        restore(.init(uuid: uuid, mode: back), why: "reverted")
        updateTimer()
    }

    /// Goes back to the previous kept mode, saved for good (it is what was saved before).
    func undo(_ uuid: String) {
        guard let e = entries.first(where: { $0.id == uuid }), let back = trials.undo(uuid) else { return }
        if !preview && !Self.apply(e.displayID, back, permanently: true) {
            message = "macOS would not switch \(e.name) back. Use System Settings → Displays."
            Log.write("screen: \(e.name): could not undo to \(Self.describe(back))")
            return
        }
        if let i = entries.firstIndex(where: { $0.id == uuid }) { entries[i].current = back }
        Log.write("screen: \(e.name) undone: \(Self.describe(back))")
    }

    // MARK: internals

    /// Puts a mode back for this app only: a trial that is rejected must not change what is saved. If macOS
    /// refuses, the user is told; the whole saved layout is not restored behind their back.
    private func restore(_ r: ModeTrials.Restore, why: String) {
        guard let e = entries.first(where: { $0.id == r.uuid }) else { return }
        let name = e.name, id = e.displayID
        if preview {
            if let i = entries.firstIndex(where: { $0.id == r.uuid }) { entries[i].current = r.mode }
            return
        }
        if Self.apply(id, r.mode, permanently: false) {
            Log.write("screen: \(name) \(why): \(Self.describe(r.mode))")
        } else {
            message = "\(name) could not go back by itself. Pick its size again, or use System Settings → Displays."
            Log.write("screen: \(name) could not go back to \(Self.describe(r.mode))")
        }
        refreshEntryOnly(r.uuid)
    }

    /// Re-reads one display's current mode (after an apply), without touching timers or pending reverts.
    private func refreshEntryOnly(_ uuid: String) {
        guard let i = entries.firstIndex(where: { $0.id == uuid }), let cur = Self.currentMode(entries[i].displayID) else { return }
        entries[i].current = cur
    }

    private func updateTimer() {
        if trials.needsTimer {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)   // also while a menu is open or the slider is held
            timer = t
        } else {
            timer?.invalidate(); timer = nil
        }
    }

    private func tick() {
        now = ProcessInfo.processInfo.systemUptime
        let present = Set(entries.map(\.id))
        let backs = trials.tick(now: now, present: present)
        if !backs.isEmpty { message = "No answer in \(Int(ModeSession.window)) seconds, so the screen went back." }
        for r in backs { restore(r, why: "no answer in \(Int(ModeSession.window)) s, went back") }
        if !preview && !trials.pending.isEmpty { refresh() } else { updateTimer() }
    }

    // MARK: CoreGraphics

    private static func modes(_ id: CGDirectDisplayID) -> [(cg: CGDisplayMode, info: DisplayMode)] {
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
        guard let pick = DisplayModes.match(all.map(\.info), to: want), let target = all.first(where: { $0.info.id == pick.id })?.cg else { return false }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        guard CGConfigureDisplayWithDisplayMode(cfg, id, target, nil) == .success else { CGCancelDisplayConfiguration(cfg); return false }
        guard CGCompleteDisplayConfiguration(cfg, permanently ? .permanently : .forAppOnly) == .success else {
            CGCancelDisplayConfiguration(cfg); return false
        }
        return true
    }

    static func describe(_ m: DisplayMode) -> String {
        "\(m.width)x\(m.height)\(m.hiDPI ? " sharp" : "")" + (m.knownRefresh ? " \(DisplayModes.rateText(m.refresh))" : "")
    }
}

// MARK: the pane

struct ResolutionPane: View {
    @ObservedObject var c: ScreenModes

    var body: some View {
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
            ForEach(c.entries) { e in ScreenSection(c: c, e: e) }
        }
        .onAppear { c.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in c.refresh() }
    }
}

private struct ScreenSection: View {
    @ObservedObject var c: ScreenModes
    let e: ScreenModes.Entry
    /// The slider's position while it moves: the mode changes when the drag ends (or, for the keyboard, a
    /// moment after the last key), not at every stop.
    @State private var dragging: Double?
    @State private var editing = false
    @State private var settle: Task<Void, Never>?

    var session: ModeSession { c.session(e.id) }
    var locked: Bool { !c.canChange(e.id) }
    var hasSharp: Bool { DisplayModes.hasHiDPI(e.modes) }
    var sharp: Bool { e.current.hiDPI }
    var stops: [DisplaySize] { DisplayModes.stops(e.modes, hiDPI: sharp) }
    var here: Int { DisplayModes.nearestStop(stops, to: e.current.size) ?? 0 }
    var shown: Int { min(max(Int((dragging ?? Double(here)).rounded()), 0), max(stops.count - 1, 0)) }
    var rates: [Double] { DisplayModes.rates(e.modes, size: e.current.size, hiDPI: sharp) }

    func applySlider() {
        guard let d = dragging, !stops.isEmpty else { return }
        dragging = nil
        let i = min(max(Int(d.rounded()), 0), stops.count - 1)
        c.choose(e.id, size: stops[i], hiDPI: sharp, refresh: e.current.refresh)
    }

    var body: some View {
        Section {
            if let left = session.secondsLeft(now: c.now) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Keep this screen setting? Going back in \(left) s.", systemImage: "timer").font(.callout.weight(.semibold))
                    HStack {
                        Button("Keep") { c.keep(e.id) }.keyboardShortcut(.defaultAction)
                        Button("Go Back") { c.revert(e.id) }
                    }
                }
            }
            if stops.count > 1 {
                LabeledContent {
                    Text(stops[shown].text).monospacedDigit().foregroundStyle(.secondary)
                } label: { Row("Looks like", "arrow.up.left.and.arrow.down.right") }
                Slider(value: Binding(get: { dragging ?? Double(here) }, set: { dragging = $0 }),
                       in: 0...Double(stops.count - 1), step: 1, onEditingChanged: { isEditing in
                    editing = isEditing
                    settle?.cancel()
                    if !isEditing { applySlider() }
                })
                .labelsHidden()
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
                // Same look, doubled pixels: the nearest size the other density offers.
                let other = DisplayModes.stops(e.modes, hiDPI: on)
                guard let i = DisplayModes.nearestStop(other, to: e.current.size) else { return }
                c.choose(e.id, size: other[i], hiDPI: on, refresh: e.current.refresh)
            })) { Row("Sharp text", "textformat.size") }
            .disabled(!hasSharp || locked)
            if rates.count > 1, e.current.knownRefresh {
                Picker(selection: Binding(get: { Int(e.current.refresh.rounded()) }, set: { hz in
                    c.choose(e.id, size: e.current.size, hiDPI: sharp, refresh: Double(hz))
                })) {
                    ForEach(rates, id: \.self) { Text(DisplayModes.rateText($0)).tag(Int($0.rounded())) }
                } label: { Row("Refresh rate", "gauge.with.dots.needle.33percent") }
                .disabled(locked)
            }
            HStack {
                Spacer()
                Button("Undo Last Change") { c.undo(e.id) }.disabled(!c.trials.canUndo(e.id) || locked)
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
        let note = hasSharp ? "" : " This monitor offers no sharp (double density) modes in macOS."
        let other = locked && !session.isTrying ? " Another screen is waiting for Keep." : ""
        return now + note + other + " A change goes back by itself in \(Int(ModeSession.window)) seconds unless you keep it."
    }
}
