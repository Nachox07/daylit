// Resolution, sharp text and refresh rate per display (macOS only), from Settings → Resolution.
// The decisions (slider stops, the pick, the "Keep this?" countdown) are in DaylitCore/DisplayModes.swift;
// this file lists the modes macOS offers and applies one. A change is applied "for this app only" first,
// so macOS undoes it by itself if Daylit quits or crashes before the user confirms; Keep then applies it
// for good. Only modes macOS lists are offered: no virtual screen is made for a real monitor, and
// rotation is left out (it has no public API). Windows has no twin yet.
import AppKit
import CoreGraphics
import SwiftUI
import DaylitCore

@MainActor final class ScreenModes: ObservableObject {
    static let shared = ScreenModes()

    struct Entry: Identifiable {
        let id: CGDirectDisplayID
        let name: String
        var modes: [DisplayMode]
        var current: DisplayMode
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var sessions: [CGDirectDisplayID: ModeSession] = [:]
    @Published private(set) var now: Double = ProcessInfo.processInfo.systemUptime
    @Published var message: String?
    private var timer: Timer?
    /// Snapshots and tests: made-up displays, and nothing is ever applied.
    private let preview: Bool

    init(preview entries: [Entry]? = nil, waiting: CGDirectDisplayID? = nil) {
        self.preview = entries != nil
        if let entries { self.entries = entries }
        if let waiting, let e = entries?.first(where: { $0.id == waiting }) {
            var s = ModeSession()
            s.applied(from: e.current, now: now)   // a fresh countdown: the snapshot reads "15 s"
            sessions[waiting] = s
        }
    }

    func session(_ id: CGDirectDisplayID) -> ModeSession { sessions[id] ?? ModeSession() }

    /// Reads the displays again. Called when the pane opens and when the screens change.
    func refresh() {
        guard !preview else { return }
        let found = externalScreens().compactMap { s -> Entry? in
            let all = Self.modes(s.id)
            guard let cur = Self.currentMode(s.id) else { return nil }
            return Entry(id: s.id, name: s.name, modes: all.map(\.info), current: cur)
        }
        entries = found
        // A display that went away takes its pending confirmation with it: there is nothing left to revert.
        for id in sessions.keys where !found.contains(where: { $0.id == id }) { sessions[id] = nil }
        if sessions.values.allSatisfy({ !$0.isTrying }) { stopTimer() }
    }

    // MARK: user actions

    /// Applies the mode for `size` and density, keeping the refresh rate when the size has it.
    func choose(_ id: CGDirectDisplayID, size: DisplaySize, hiDPI: Bool, refresh: Double?) {
        guard let e = entries.first(where: { $0.id == id }),
              let want = DisplayModes.pick(e.modes, size: size, hiDPI: hiDPI, refresh: refresh) else { return }
        change(id, to: want)
    }

    /// Keeps the new mode: applied for good, and the old one joins Undo.
    func keep(_ id: CGDirectDisplayID) {
        guard var s = sessions[id], s.isTrying, let e = entries.first(where: { $0.id == id }) else { return }
        if !preview && !Self.apply(id, e.current, permanently: true) {
            message = "macOS would not keep it; going back."
            revert(id); return
        }
        s.keep(); sessions[id] = s
        Log.write("screen: kept \(Self.describe(e.current)) on \(e.name)")
        if sessions.values.allSatisfy({ !$0.isTrying }) { stopTimer() }
    }

    func revert(_ id: CGDirectDisplayID) {
        guard var s = sessions[id], let back = s.revert() else { return }
        sessions[id] = s
        restore(id, back, why: "reverted")
        if sessions.values.allSatisfy({ !$0.isTrying }) { stopTimer() }
    }

    func undo(_ id: CGDirectDisplayID) {
        guard var s = sessions[id], let back = s.undo() else { return }
        sessions[id] = s
        restore(id, back, why: "undone")
    }

    // MARK: internals

    private func change(_ id: CGDirectDisplayID, to want: DisplayMode) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        let before = entries[i].current
        guard !before.same(as: want) else { return }
        message = nil
        if !preview && !Self.apply(id, want, permanently: false) {
            message = "macOS would not switch \(entries[i].name) to \(Self.describe(want))."
            Log.write("screen: \(entries[i].name): macOS refused \(Self.describe(want))")
            return
        }
        entries[i].current = want
        var s = session(id)
        s.applied(from: before, now: ProcessInfo.processInfo.systemUptime)
        sessions[id] = s
        Log.write("screen: \(entries[i].name) \(Self.describe(before)) -> \(Self.describe(want)), waiting for Keep")
        startTimer()
    }

    /// Puts a known-good mode back for good. If macOS refuses, the saved layout is the last resort.
    private func restore(_ id: CGDirectDisplayID, _ mode: DisplayMode, why: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        if !preview && !Self.apply(id, mode, permanently: true) {
            Log.write("screen: could not put \(entries[i].name) back to \(Self.describe(mode)); restoring the saved layout")
            CGRestorePermanentDisplayConfiguration()
        }
        if !preview { refresh() } else { entries[i].current = mode }
        Log.write("screen: \(entries[i].name) \(why): \(Self.describe(mode))")
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.1
    }

    private func stopTimer() { timer?.invalidate(); timer = nil }

    private func tick() {
        now = ProcessInfo.processInfo.systemUptime
        for id in Array(sessions.keys) {
            guard var s = sessions[id], let back = s.tick(now: now) else { continue }
            sessions[id] = s
            restore(id, back, why: "no answer in \(Int(ModeSession.window)) s, went back")
            message = "No answer in \(Int(ModeSession.window)) seconds, so the screen went back."
        }
        if sessions.values.allSatisfy({ !$0.isTrying }) { stopTimer() }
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

    /// Switches one display. For this app only until `permanently`: macOS then undoes it if Daylit dies.
    /// A refusal at any step cancels the whole transaction, so nothing is half-applied.
    private static func apply(_ id: CGDirectDisplayID, _ want: DisplayMode, permanently: Bool) -> Bool {
        let all = modes(id)
        guard let target = all.first(where: { $0.info.id == want.id && $0.info.same(as: want) })?.cg
                ?? all.first(where: { $0.info.same(as: want) })?.cg else { return false }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return false }
        guard CGConfigureDisplayWithDisplayMode(cfg, id, target, nil) == .success else { CGCancelDisplayConfiguration(cfg); return false }
        guard CGCompleteDisplayConfiguration(cfg, permanently ? .permanently : .forAppOnly) == .success else { return false }
        return true
    }

    static func describe(_ m: DisplayMode) -> String {
        "\(m.width)x\(m.height)\(m.hiDPI ? " sharp" : "") \(DisplayModes.rateText(m.refresh))"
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
    /// The slider's position while dragging: the mode changes when the drag ends, not at every stop.
    @State private var dragging: Double?

    var session: ModeSession { c.session(e.id) }
    var hasSharp: Bool { DisplayModes.hasHiDPI(e.modes) }
    var sharp: Bool { e.current.hiDPI }
    var stops: [DisplaySize] { DisplayModes.stops(e.modes, hiDPI: sharp) }
    var here: Int { DisplayModes.nearestStop(stops, to: e.current.size) ?? 0 }
    var shown: Int { min(max(Int((dragging ?? Double(here)).rounded()), 0), max(stops.count - 1, 0)) }
    var rates: [Double] { DisplayModes.rates(e.modes, size: e.current.size, hiDPI: sharp) }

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
                       in: 0...Double(stops.count - 1), step: 1, onEditingChanged: { editing in
                    guard !editing, let d = dragging else { return }
                    dragging = nil
                    let i = min(max(Int(d.rounded()), 0), stops.count - 1)
                    c.choose(e.id, size: stops[i], hiDPI: sharp, refresh: e.current.refresh)
                })
                .labelsHidden()
                .disabled(session.isTrying)
            }
            Toggle(isOn: Binding(get: { sharp }, set: { on in
                // Same look, doubled pixels: the nearest size the other density offers.
                let other = DisplayModes.stops(e.modes, hiDPI: on)
                guard let i = DisplayModes.nearestStop(other, to: e.current.size) else { return }
                c.choose(e.id, size: other[i], hiDPI: on, refresh: e.current.refresh)
            })) { Row("Sharp text", "textformat.size") }
            .disabled(!hasSharp || session.isTrying)
            if rates.count > 1 {
                Picker(selection: Binding(get: { Int(e.current.refresh.rounded()) }, set: { hz in
                    c.choose(e.id, size: e.current.size, hiDPI: sharp, refresh: Double(hz))
                })) {
                    ForEach(rates, id: \.self) { Text(DisplayModes.rateText($0)).tag(Int($0.rounded())) }
                } label: { Row("Refresh rate", "gauge.with.dots.needle.33percent") }
                .disabled(session.isTrying)
            }
            HStack {
                Spacer()
                Button("Undo Last Change") { c.undo(e.id) }.disabled(!session.canUndo)
            }
        } header: {
            Label(e.name, systemImage: "display")
        } footer: {
            Text(footer).font(.caption).foregroundStyle(.secondary)
        }
    }

    var footer: String {
        let now = "Now \(e.current.width) × \(e.current.height) points, \(e.current.pixelWidth) × \(e.current.pixelHeight) pixels, \(DisplayModes.rateText(e.current.refresh))."
        let note = hasSharp ? "" : " This monitor offers no sharp (double density) modes in macOS."
        return now + note + " A change goes back by itself in \(Int(ModeSession.window)) seconds unless you keep it."
    }
}
