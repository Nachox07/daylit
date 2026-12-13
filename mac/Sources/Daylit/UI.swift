// The panel, the on-screen indicator and the Keyboard Shortcuts pane of Settings.
import SwiftUI
import AppKit
import Carbon.HIToolbox
import DaylitCore

struct Panel: View {
    @ObservedObject var m: Daylit

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Daylit").font(.system(size: 13, weight: .semibold))
                Spacer()
                if m.mons.count > 1 { linkButton }
                gearMenu
            }

            if m.mons.isEmpty {
                Text("No external monitors. Plug one in and Daylit takes over; the built-in screen stays with macOS.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                monitors
            }
            if m.builtIn != nil { builtInRow() }

            if m.source != .off {
                automaticRow
            } else {
                Text("Set a location or Home Assistant in the config file (gear menu) for automatic brightness.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if let s = m.suggestion, let mon = m.mons.first(where: { $0.uuid == s.monitor }) {
                suggestionCard(s, label: mon.label)
            }

            if m.updateShown, let u = m.update {
                updateLine(u)
            } else if let n = m.updateNote {
                Label(n, systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if let q = m.tokenQuestion {   // the address changed underneath: nothing is sent until Use
                Label(q, systemImage: "key")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Use") { m.approveTokenDestination() }.accessibilityLabel("Use this Home Assistant address")
                    Button("Not now") { m.dismissTokenQuestion() }
                }
                .controlSize(.small)
            }

            if let p = [m.problem, m.suggestError].compactMap({ $0 }).joined(separator: "\n") as String?, !p.isEmpty {
                Label(p, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                if m.localNetworkBlocked, m.problem == LocalNetworkBlock.message {
                    Button("Open Settings") {
                        if let u = URL(string: LocalNetworkBlock.settingsURL) { NSWorkspace.shared.open(u) }
                    }
                    .controlSize(.small)
                }
            } else if AccessibilityPrompt.shouldExplain(trusted: !m.accessibilityNeeded, dismissed: m.accessibilityHintDismissed, hasControllableMonitor: m.hasControllableMonitor) {   // lower priority than any real problem
                VStack(alignment: .leading, spacing: 4) {
                    Label(AccessibilityPrompt.message, systemImage: "keyboard").font(.caption.weight(.semibold))
                    Text(m.accessibilityDetail).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(AccessibilityPrompt.buttonTitle) { Keys.shared.requestAccess() }
                        Button("Not now") { m.dismissAccessibilityHint() }
                    }
                    .controlSize(.small)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    /// Everything that is set once and left alone lives here, so the panel stays short. The items are in
    /// GearMenu.swift, shared with the menu-bar icon's right-click menu.
    var gearMenu: some View {
        Menu {
            GearMenuContent(m: m)
        } label: { Image(systemName: "gearshape") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Settings").accessibilityLabel("Settings")
    }

    /// The monitor cards; linked ones get an accent border.
    var monitors: some View {
        VStack(spacing: 10) {
            ForEach(m.mons.indices, id: \.self) { i in row(i, linked: m.isLinked(m.mons[i])) }
        }
    }

    /// In the header next to the gear, so it reads as one switch for every monitor, however many there are.
    var linkButton: some View {
        let on = m.sync, all = m.syncAll   // on but not all: some monitors were taken out of the group
        return Button { m.setSync(!on || !all) } label: {
            Image(systemName: "link")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? (all ? Color.white : Color.accentColor) : Color.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(on && all ? Color.accentColor : Color.clear))
                .overlay(Circle().strokeBorder(on && !all ? Color.accentColor : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(!on ? "Link monitors: brightness changes apply to every monitor, keeping how much brighter each one is."
              : all ? "Monitors linked. Click to unlink." + (m.mons.count > 2 ? " The link on each monitor takes it out of the group." : "")
              : "Some monitors linked. Click to link them all.")
        .accessibilityLabel("Sync monitors")
        .accessibilityValue(!on ? "Off" : all ? "On" : "Some")
        .accessibilityAddTraits(.isToggle)
    }

    var automaticRow: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatic").font(.system(size: 13, weight: .medium))
                if !m.detail.isEmpty {
                    Text(m.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .help(m.detail)
                }
            }
            Spacer(minLength: 8)
            Toggle("Automatic brightness", isOn: Binding(get: { m.auto }, set: { m.setAuto($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel("Automatic brightness").accessibilityHint(m.detail)
        }
        .padding(.horizontal, 2)
    }

    /// New levels Daylit noticed from repeated hand changes (DaylitCore.Suggest). Nothing changes without Apply.
    func suggestionCard(_ s: Suggestion, label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(s.sentence(label: label))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Apply") { Task { await m.applySuggestion() } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .help("Set the new level. A level from Home Assistant changes there; otherwise in config.json.")
                Button("Not now") { m.dismissSuggestion() }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help("No suggestion for this monitor for 7 days")
                Spacer()
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityElement(children: .contain)
    }

    /// A newer Daylit (DaylitCore.UpdateCheck): one line, Download (or the brew command), What's new and Not now.
    /// Release notes are shown as plain text, never as links or Markdown.
    func updateLine(_ u: UpdateCheck.Available) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text(verbatim: "Daylit \(u.version) is available") } icon: { Image(systemName: "arrow.down.circle") }
                .font(.caption).lineLimit(1)
            if m.homebrew {
                Text(verbatim: UpdateCheck.brewCommand).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(spacing: 10) {
                if m.homebrew {
                    Button("Copy Command") { m.copyBrewCommand() }.help("Copy it, then paste it in Terminal")
                } else {
                    Button("Download") { m.downloadUpdate() }.help("Open the release page")
                }
                if !u.changes.isEmpty {
                    Button(m.updateExpanded ? "Hide what's new" : "What's new") { m.updateExpanded.toggle() }
                        .buttonStyle(.borderless)
                }
                Button("Not now") { m.dismissUpdate() }
                    .buttonStyle(.borderless)
                    .help("Not for this version; a newer one shows again")
                Spacer()
            }
            .controlSize(.small)
            if m.updateExpanded {
                let shown = UpdateCheck.shown(u.changes)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(shown.items.enumerated()), id: \.offset) { _, c in
                        Text(verbatim: "• " + c).fixedSize(horizontal: false, vertical: true)
                    }
                    if shown.more > 0 { Text(verbatim: "and \(shown.more) more") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Shown on hover over a slider instead of a paragraph in the panel.
    var keysHint: String {
        let k = HotKeys.shared
        let base = k.ok ? "Brightness keys or \(k.pairText) change the screen with the active window. Add ⇧ (⌥⇧ with brightness keys) for fine steps."
                        : "\(k.pairText) are taken by another app; change them in the gear menu. Brightness keys still work (⌥⇧ for fine steps)."
        return k.themeOk ? base : base + " \(k.theme.text) (light/dark) is taken by another app; change it in the gear menu."
    }

    func note(_ mon: Mon, usable: Bool, unknown: Bool) -> String? {
        if let r = mon.noControl { return r }
        if mon.control == .software { return "No brightness control: the picture is dimmed in software." }
        if unknown { return "This monitor doesn't report its brightness. Move the slider to set it." }
        if mon.control == .ddc && mon.readState == .writeOnly { return "Doesn't report its brightness: the slider shows the last level sent." }
        if mon.control == .ddc && mon.readState == .silent { return "This monitor refused the change. Check that DDC/CI is on in its menu." }
        if !usable { return "This monitor did not answer. It may be showing another computer." }
        return nil
    }

    /// The laptop screen while the lid is open: a plain slider, lighter than the managed monitors.
    func builtInRow() -> some View {
        let b = m.builtIn!
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "laptopcomputer").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(b.name).font(.system(size: 13)).lineLimit(1)
                Text("macOS").font(.caption2).foregroundStyle(.secondary)
                    .help("Manual only: automatic mode leaves the built-in screen to macOS")
                Spacer()
                Text("\(Int(b.level))%").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: b.level)).animation(Glide.motion, value: b.level)
            }
            HStack(spacing: 8) {
                Image(systemName: "sun.min.fill").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                GlideSlider(level: m.builtIn?.level ?? 0, set: { m.setBuiltIn($0.rounded()) },
                            editing: { m.draggingBuiltIn = $0 })
                    .controlSize(.small)
                    .accessibilityLabel("\(b.name) brightness")
                Image(systemName: "sun.max.fill").font(.system(size: 13)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    /// With three or more monitors linked: leave or rejoin the group, one monitor at a time.
    func memberButton(_ i: Int, linked: Bool) -> some View {
        Button { m.toggleMember(i) } label: {
            Image(systemName: "link").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(linked ? Color.accentColor : Color.secondary.opacity(0.5))
        }
        .buttonStyle(.plain)
        .help(linked ? "Linked. Click to move this monitor on its own." : "Not linked. Click to link it with the others.")
        .accessibilityLabel("Link \(m.mons[i].label)")
        .accessibilityValue(linked ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    func row(_ i: Int, linked: Bool) -> some View {
        let mon = m.mons[i]
        // A DDC monitor that has not reported its level yet can still be tried with the slider.
        let unknown = mon.control == .ddc && mon.readState == .unknown && !mon.available
        let usable = mon.control != .none && mon.noControl == nil && (mon.available || unknown)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "display").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(mon.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if mon.manual {
                    Button { m.resume(i) } label: {
                        HStack(spacing: 3) {
                            Text("Manual")
                            Image(systemName: "xmark").font(.system(size: 7, weight: .bold))
                        }
                        .font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Set by hand: follows the automatic level this far from it until the sun sets. Click to go back to automatic.")
                    .accessibilityLabel("Manual, back to automatic")
                }
                Spacer()
                if m.sync && m.mons.count > 2 { memberButton(i, linked: linked) }
                Text(usable && !unknown ? "\(Int(mon.level))%" : "–").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: mon.level)).animation(Glide.motion, value: mon.level)
            }
            HStack(spacing: 8) {
                Image(systemName: "sun.min.fill").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                GlideSlider(level: m.mons.indices.contains(i) ? m.mons[i].level : 0,
                            set: { m.userSet(i, $0.rounded()) }, editing: { m.dragChanged(i, $0) })
                    .controlSize(.small)
                    .help(keysHint)
                    .accessibilityLabel("\(mon.label) brightness")
                Image(systemName: "sun.max.fill").font(.system(size: 13)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .disabled(!usable)
            // Only for a monitor that answered a volume read (MonitorVolume.swift).
            if mon.volume != nil {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Slider(value: Binding(get: { Double(m.mons.indices.contains(i) ? m.mons[i].volume ?? 0 : 0) },
                                          set: { m.setVolume(mon.id, to: Int($0.rounded())) }), in: 0...100)
                        .controlSize(.small)
                        .help("Speaker volume of this monitor. Keys: \(HotKeys.shared.fixed[0].combo.text) / \(HotKeys.shared.fixed[1].combo.char)")
                        .accessibilityLabel("\(mon.label) volume")
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 13)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            if let note = note(mon, usable: usable, unknown: unknown) {
                Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(linked ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1))
    }
}

/// How a level set from outside the slider (keys, hotkeys, automatic) moves on screen: the panel and the indicator
/// glide the same way. Nil with Reduce Motion on: the level jumps.
@MainActor enum Glide {
    /// The curve and times are DaylitCore's Motion, shared with Windows (tests/parity/motion.json).
    static let animation = Animation.timingCurve(Motion.curve.x1, Motion.curve.y1, Motion.curve.x2, Motion.curve.y2, duration: Motion.glideSeconds)
    static var motion: Animation? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation }
    static let timing = CAMediaTimingFunction(controlPoints: Float(Motion.curve.x1), Float(Motion.curve.y1), Float(Motion.curve.x2), Float(Motion.curve.y2))
}

/// A panel slider. A level changed from outside glides there like the indicator's bar (a new change mid-way retargets
/// it); the hand moves it at once. The system slider does not animate its value, so the shown value is stepped here.
struct GlideSlider: View {
    let level: Double
    let set: (Double) -> Void
    let editing: (Bool) -> Void
    @State private var shown: Double?
    @State private var held = false
    @State private var glide: Task<Void, Never>?

    var body: some View {
        Slider(value: Binding(get: { shown ?? level }, set: { glide?.cancel(); shown = $0; set($0) }), in: 0...100,
               onEditingChanged: { down in
                   held = down
                   glide?.cancel()
                   if !down { shown = nil }   // let go: show the level as it stands now
                   editing(down)
               })
            .onChange(of: level) { old, new in move(from: shown ?? old, to: new) }
            .onDisappear { glide?.cancel() }
    }

    private func move(from: Double, to: Double) {
        // In the hand: the thumb stays where the hand put it, whatever arrives from outside.
        if held { return }
        glide?.cancel()
        // After the hand's own change (the level arrives rounded), or with Reduce Motion: no glide.
        guard Glide.motion != nil, Motion.glides(from: from, to: to) else { shown = to; return }
        glide = Task { @MainActor in
            let start = Date()
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                shown = Motion.shown(from: from, to: to, elapsed: elapsed)   // the indicator's curve
                if elapsed >= Motion.glideSeconds { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}

/// The indicator shown by the brightness keys and hotkeys. Like macOS's own: it fades in, the bar glides to each
/// new level (a held key retargets the glide mid-way), and it fades out a moment after the last press.
/// With Reduce Motion on, the bar jumps and nothing fades in.
@MainActor enum HUD {
    static var panel: NSPanel?
    static var hide: DispatchWorkItem?
    static let state = HUDState()
    static var shownOn: CGDirectDisplayID?
    static var messagePanel: NSPanel?
    static var messageHide: DispatchWorkItem?
    static func show(_ label: String, _ v: Double, on id: CGDirectDisplayID) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
        }) else { return }
        let size = NSSize(width: 240, height: 70)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.ignoresMouseEvents = true; p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.alphaValue = 0
            p.contentView = NSHostingView(rootView: HUDLive(state: state).frame(width: size.width, height: size.height))
            if let cv = p.contentView { roundCorners(cv, 18) }
            panel = p; return p
        }()
        // Shown again (hidden or fading out: alphaValue is the animation's target) or for another monitor, even one with
        // the same name: start at the new level, no glide from the old one.
        let appearing = !p.isVisible || p.alphaValue < 0.5 || shownOn != id
        shownOn = id
        state.label = label
        state.animate = !appearing && !reduce
        state.value = v
        let f = screen.frame
        p.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY + f.height * 0.12, width: size.width, height: size.height), display: true)
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = appearing && !reduce ? Motion.fadeInSeconds : 0; $0.timingFunction = Glide.timing; p.animator().alphaValue = 1 }
        DispatchQueue.main.async { p.invalidateShadow() }
        hide?.cancel()
        let w = DispatchWorkItem { NSAnimationContext.runAnimationGroup { $0.duration = Motion.fadeOutSeconds; $0.timingFunction = Glide.timing; p.animator().alphaValue = 0 } }
        hide = w; DispatchQueue.main.asyncAfter(deadline: .now() + Motion.holdSeconds, execute: w)
    }
}

extension HUD {
    /// A sentence where the level bar would be (a hardware action that did not work), on the screen with the pointer, for
    /// as long as it takes to read (ActionFeedback.holdSeconds). Its own panel, so the level indicator keeps its fixed size.
    static func message(_ text: String) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let lines = max(1, Int((Double(text.count) / 34).rounded(.up)))
        let size = NSSize(width: 300, height: CGFloat(28 + lines * 18))
        let p = messagePanel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.ignoresMouseEvents = true; p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.alphaValue = 0
            messagePanel = p; return p
        }()
        p.contentView = NSHostingView(rootView: HUDMessageView(text: text).frame(width: size.width, height: size.height))
        if let cv = p.contentView { roundCorners(cv, 18) }
        let f = screen.frame
        p.setFrame(NSRect(x: f.midX - size.width / 2, y: f.minY + f.height * 0.12 + 84, width: size.width, height: size.height), display: true)   // above the level indicator (70 high), which a held key shows at the same time
        p.orderFrontRegardless()
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { $0.duration = reduce ? 0 : Motion.fadeInSeconds; $0.timingFunction = Glide.timing; p.animator().alphaValue = 1 }
        DispatchQueue.main.async { p.invalidateShadow() }
        messageHide?.cancel()
        let w = DispatchWorkItem { NSAnimationContext.runAnimationGroup { $0.duration = Motion.fadeOutSeconds; $0.timingFunction = Glide.timing; p.animator().alphaValue = 0 } }
        messageHide = w; DispatchQueue.main.asyncAfter(deadline: .now() + ActionFeedback.holdSeconds(text), execute: w)
    }
}

/// The indicator's content for a message.
struct HUDMessageView: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .panelSurface(cornerRadius: 18)
    }
}

/// What the live indicator shows; `animate` is false for the first level after it appears.
@MainActor final class HUDState: ObservableObject {
    @Published var label = ""
    @Published var value: Double = 0
    var animate = false
}

/// The live indicator: HUDView driven by HUDState, gliding between levels.
struct HUDLive: View {
    @ObservedObject var state: HUDState
    var body: some View {
        HUDView(label: state.label, value: state.value)
            .animation(state.animate ? Glide.animation : nil, value: state.value)
    }
}

/// The on-screen indicator's content.
struct HUDView: View {
    let label: String
    let value: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "display").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                Text("\(Int(value))%").font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: value))
            }
            HStack(spacing: 8) {
                Image(systemName: "sun.min.fill").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(.primary).frame(width: max(6, g.size.width * value / 100))
                    }
                }.frame(height: 6)
                Image(systemName: "sun.max.fill").font(.system(size: 13)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(width: 240, height: 70)
        .panelSurface(cornerRadius: 18)
    }
}

/// Settings → Keyboard Shortcuts: click a box, press the combination. A new combination is tried and saved at once (nothing waits
/// for Save); one another app owns, or that clashes with another shortcut, is refused and the old one stays.
struct ShortcutsPane: View {
    // Passed in by the caller (main actor): older compilers treat @State defaults as nonisolated.
    @State var up: HotKeys.Combo
    @State var down: HotKeys.Combo
    @State var theme: HotKeys.Combo
    @State var recording: Int? = nil     // 0 up, 1 down, 2 light/dark
    @State var error: String? = nil
    @State var monitor: Any? = nil
    /// Which box has the keyboard focus: recording ends when it moves away (Tab, a click elsewhere, the window closing).
    @FocusState var focused: Int?
    /// The list of fixed shortcuts (ShortcutList.rows), made by the caller from the model's current state.
    let fixedRows: [ShortcutRow]
    /// True while the Accessibility permission for the keyboard's brightness keys is missing.
    var accessibilityNeeded = false
    /// The explanation for it, made by the caller from the registered shortcuts.
    var accessibilityDetail = ""
    /// The Turn Off shortcut's choices (ConfigPatch key `turnOffTarget`): value kept in config.json and the name shown. The target
    /// is nil for the screen with the active window; a target not among the choices is shown as not connected.
    var turnOffChoices: [(value: String, label: String)] = []
    @Binding var turnOffTarget: String?

    var body: some View {
        Form {
            if accessibilityNeeded {
                Section {
                    Text(accessibilityDetail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(AccessibilityPrompt.buttonTitle) { Keys.shared.requestAccess() }
                } header: { Text(AccessibilityPrompt.message) }
            }
            Section {
                LabeledContent("Brighter") { box(0, up) }
                LabeledContent("Dimmer") { box(1, down) }
                LabeledContent("Light / dark mode") { box(2, theme) }
                HStack {
                    Button("Reset to Defaults") { apply(HotKeys.defaultUp, HotKeys.defaultDown, HotKeys.defaultTheme) }
                    Spacer()
                }
            } header: { Text("Shortcuts you can change") } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Click a box and press the new combination; it takes effect at once. Brighter and Dimmer change the screen with the active window; hold ⇧ as well for fine steps of 1 instead of 6. The brightness keys keep working. The third one switches light and dark mode.")
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                ForEach(fixedRows, id: \.shortcut) { r in
                    LabeledContent {
                        Text(HotKeys.shared.combo(r.shortcut).text).monospaced()
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title)
                            Text(r.note ?? r.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .opacity(r.available ? 1 : 0.5)
                    .accessibilityElement(children: .combine)
                    if r.shortcut == .turnOff { turnOffPicker }
                }
            } header: { Text("Fixed shortcuts") } footer: {
                Text("These cannot be changed.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop() }
        .onChange(of: focused) { _, now in if let r = recording, now != r { stop() } }
    }

    /// "Turn Off shortcut acts on": the screen with the active window, or one chosen monitor (it is then toggled on its own).
    @ViewBuilder var turnOffPicker: some View {
        let current = turnOffTarget.flatMap { t in turnOffChoices.first { $0.value.caseInsensitiveCompare(t) == .orderedSame }?.value ?? t }
        Picker(selection: Binding(get: { current ?? "" }, set: { turnOffTarget = $0.isEmpty ? nil : $0 })) {
            Text("Screen with the active window").tag("")
            ForEach(turnOffChoices, id: \.value) { Text($0.label).tag($0.value) }
            if let c = current, !turnOffChoices.contains(where: { $0.value == c }) { Text("\(c) (not connected)").tag(c) }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text("Turn Off shortcut acts on")
                Text("A chosen monitor is turned off, or back on, whichever screen has the active window. If it is not connected, the screen with the active window is used.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func box(_ i: Int, _ c: HotKeys.Combo) -> some View {
        Button { focused = i; start(i) } label: {
            Text(recording == i ? "Press keys…" : c.text).frame(minWidth: 140).monospaced()
        }
        .focused($focused, equals: i)
        .accessibilityLabel(["Brighter shortcut", "Dimmer shortcut", "Light or dark mode shortcut"][i])
        .accessibilityValue(c.text)   // the saved combination, also while recording
        .accessibilityHint(recording == i ? "Recording: press the new combination, or Escape to cancel" : "Activate to record a new combination")
    }

    /// Tries the three combinations together: a clash with a fixed shortcut or one another app owns is reported and the saved ones stay.
    func apply(_ u: HotKeys.Combo, _ d: HotKeys.Combo, _ t: HotKeys.Combo) {
        stop()
        let hot = HotKeys.shared
        let fixed = hot.fixed.map { f in (f.combo, f.id == 10 ? "Sleep screens" : f.id == 11 ? "USB Power" : "Monitor \(f.what)") }
        let all: [(HotKeys.Combo, String)] = [(u, "Brighter"), (d, "Dimmer"), (t, "Light / dark mode"), (HotKeys.inputCombo, "Switch input")] + fixed
        if let c = ShortcutRule.clash(all.map { ($0.0.key, $0.0.mods) }) {
            let fixedName = { (n: String) in c.second >= 3 ? n + " (\(all[c.second].0.text), fixed)" : n }
            error = "\(all[c.first].1) and \(fixedName(all[c.second].1)) need different combinations."
            return
        }
        let taken = hot.apply(u, d, t)
        if taken.isEmpty { up = u; down = d; theme = t; error = nil }
        else {
            hot.registerAll(log: false)   // apply left nothing registered: put the saved ones back
            error = "The \(taken.joined(separator: " and ")) shortcut is taken by another app (or not allowed by macOS). Try another."
        }
    }

    func start(_ i: Int) {
        stop(); recording = i; error = nil
        HotKeys.shared.editing = true; HotKeys.shared.unregister()   // so pressing the current keys records them instead of firing
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let f = e.modifierFlags
            let kind: ShortcutKeyKind = Int(e.keyCode) == kVK_Escape ? .escape : Int(e.keyCode) == kVK_Tab ? .tab : .other
            switch ShortcutRecording.classify(kind, ctrl: f.contains(.control), alt: f.contains(.option), shift: f.contains(.shift),
                                              meta: f.contains(.command), altCounts: false) {
            case .cancel: stop(); error = nil; return nil   // the saved shortcut stays
            case .moveFocus: stop(); return e               // the system moves the focus (Shift+Tab goes back)
            case .ignore: return nil
            case .rejectShift:
                error = recording == 2 ? "Leave ⇧ out: Brighter and Dimmer use it for steps of 1." : "Leave ⇧ out: it is added automatically for steps of 1."
                return nil
            case .rejectNoModifier: error = "Use ⌃ or ⌘ with the key, so it does not clash with typing."; return nil
            case .record: break
            }
            var mods: UInt32 = 0
            if f.contains(.control) { mods |= UInt32(controlKey) }
            if f.contains(.option) { mods |= UInt32(optionKey) }
            if f.contains(.command) { mods |= UInt32(cmdKey) }
            let names: [Int: String] = [kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                                        kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Home: "↖", kVK_End: "↘"]
            let ch = names[Int(e.keyCode)] ?? (e.charactersIgnoringModifiers ?? "?").uppercased()
            let c = HotKeys.Combo(key: UInt32(e.keyCode), mods: mods, char: ch)
            let which = recording
            switch which { case 0: apply(c, down, theme); case 1: apply(up, c, theme); default: apply(up, down, c) }
            return nil
        }
    }
    /// Leaves recording: the local key monitor goes and every saved hot key is registered again.
    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        HotKeys.shared.editing = false; HotKeys.shared.registerAll(log: false)
    }
}
