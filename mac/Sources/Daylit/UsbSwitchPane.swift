// Settings → USB Power (macOS only; the config key stays `usbSwitch`): tick the devices the gear menu item and ⌃⌥⌘U switch off and on
// together, instead of editing config.json by hand. The list comes from the read-only inventory (`uhubctl` without -a, plus ioreg),
// read off the main thread; which ticked rows cannot be saved is decided in DaylitCore/UsbSetup.swift by the same check the write makes,
// and a selection that would take a network adapter down gets a warning and a confirm before it is saved. The Save button is in the
// window's fixed footer (SettingsView): this pane tells it what to show (`UsbFooter`) and is told when it is pressed.
// Saving writes only the `usbSwitch` block's devices and name (SettingsView.saveUsb) and never switches a port.
import SwiftUI
import AppKit
import DaylitCore

/// What the window's footer shows for this pane: the button's words and whether it can be pressed.
struct UsbFooter: Equatable {
    var title: String
    var enabled: Bool
    /// There is a selection or name not saved yet (the window must not close over it silently).
    var pending: Bool
}

struct UsbSwitchPane: View {
    /// The block as the file has it now.
    let config: UsbSwitchConfig?
    /// The selection being edited. It lives in the Settings window, so it survives showing another page and counts as an unsaved edit.
    @Binding var draft: UsbDraft
    /// The connected monitors' names, to title a hub with its monitor.
    let monitors: [String]
    /// Approves the devices and the name for the window's one write (nothing is written here); true when the window took them.
    let save: ([String], String) async -> Bool
    /// The footer's button: this pane sets what it says, the window bumps the counter when it is pressed.
    @Binding var footer: UsbFooter?
    let saveTick: Int
    /// Set when Save was pressed on another page: this page starts the save as soon as it has read the devices and checked the selection.
    @Binding var autoSave: Bool
    /// Told when a save attempt ends: true when the file was written, false when it was cancelled, refused or failed.
    var done: (Bool) -> Void = { _ in }
    /// Snapshots pass a made-up inventory and install state; otherwise uhubctl and ioreg are asked.
    var fixedInventory: UsbInventory? = nil
    var fixedInstalled: Bool? = nil
    var fixedVerdict: UsbSaveVerdict? = nil

    /// Written out so a snapshot's first render already has its fixtures (no waiting for `.task`); live panes start as before.
    init(config: UsbSwitchConfig?, draft: Binding<UsbDraft>, monitors: [String], save: @escaping ([String], String) async -> Bool,
         footer: Binding<UsbFooter?>, saveTick: Int, autoSave: Binding<Bool>, done: @escaping (Bool) -> Void = { _ in },
         fixedInventory: UsbInventory? = nil, fixedInstalled: Bool? = nil, fixedVerdict: UsbSaveVerdict? = nil) {
        self.config = config; self._draft = draft; self.monitors = monitors; self.save = save; self._footer = footer
        self.saveTick = saveTick; self._autoSave = autoSave; self.done = done
        self.fixedInventory = fixedInventory; self.fixedInstalled = fixedInstalled; self.fixedVerdict = fixedVerdict
        self._phase = State(initialValue: fixedInventory.map { Phase.ready($0) } ?? .loading)
        self._installed = State(initialValue: fixedInstalled ?? true)
        self._verdict = State(initialValue: fixedVerdict)
    }

    private enum Phase { case loading, ready(UsbInventory), failed(String, noHub: Bool) }
    private enum Confirm: Equatable {
        case network(String)
        /// The saved devices may be off; `UsbSwitchConfig` is the config the user saw, the one Turn On acts on.
        case change(UsbSetup.RemovalPrompt, UsbSwitchConfig)
        var title: String {
            switch self {
            case .network: "Turn off a network adapter?"
            case .change(let p, _): p.title
            }
        }
    }
    @State private var phase: Phase = .loading
    @State private var installed = true
    private var ticked: Set<String> { get { draft.ticked } nonmutating set { draft.ticked = newValue } }
    private var name: String { get { draft.name } nonmutating set { draft.name = newValue } }
    private var nameEdited: Bool { get { draft.nameEdited } nonmutating set { draft.nameEdited = newValue } }
    private var loadedTicked: Set<String> { draft.loadedTicked }
    @State private var generation = 0
    @State private var copied = false
    @State private var verdict: UsbSaveVerdict? = nil   // nil while it is being worked out
    @State private var saving = false
    @State private var confirm: Confirm? = nil
    @State private var handledTick = 0

    static let intro = "Turn USB devices on a monitor's hub off and back on together, for example a webcam and a microphone. Turning off a USB port disconnects everything it powers: Daylit checks for other devices before it switches, and refuses a port that also carries a device you did not select. Devices stay off when Daylit quits."
    static let brew = "brew install uhubctl"

    var body: some View {
        Form {
            Section { Text(Self.intro).foregroundStyle(.secondary) }
            if draft.changed {
                // Always possible, even when the devices cannot be read: a selection that cannot be saved must not hold up the other pages' Save.
                Section {
                    HStack {
                        Text("The USB Power selection here is not saved.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Discard USB Changes") { draft = UsbDraft(config: config) }.disabled(saving || confirm != nil)
                    }
                }
            }
            if !installed { missingSection } else {
                switch phase {
                case .loading:
                    Section { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the USB devices…").foregroundStyle(.secondary) } }
                case .failed(let why, let noHub):
                    Section {
                        Label(UsbSetup.failureSummary(noHub: noHub), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        DisclosureGroup("Technical details") { Text(why).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        Button("Try Again") { reload() }
                    }
                case .ready(let inv): ready(inv)
                }
            }
        }
        .onChange(of: ticked) { _, _ in verdict = fixedVerdict }   // never save on the answer to a different selection
        .task(id: checkKey) { await recheck() }
        .onChange(of: footerState) { _, f in footer = f }
        .onChange(of: autoState) { _, _ in startPendingSave() }
        .onChange(of: saveTick) { _, t in if t != handledTick { handledTick = t; startSave() } }
        .onAppear { handledTick = saveTick; installed = fixedInstalled ?? UsbSwitchController.shared.installed; reload(); footer = footerState; startPendingSave() }
        .onDisappear { footer = nil }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { c in
            switch c {
            case .network:
                Button("Save Anyway") { confirm = nil; if let m = currentModel() { commit(m) } else { done(false) } }
                Button("Cancel", role: .cancel) { confirm = nil; done(false) }
            case .change(let p, let seen):
                Button(p.removing ? "Turn On and Remove" : "Turn On and Save") { confirm = nil; turnOnThenContinue(seen) }
                Button(p.removing ? "Remove Anyway" : "Save Anyway", role: .destructive) { confirm = nil; proceed() }
                Button("Cancel", role: .cancel) { confirm = nil; done(false) }
            }
        } message: { c in
            switch c {
            case .network(let w): Text(w + " Saving does not turn anything off; it only makes this selection the one the menu and shortcut switch.")
            case .change(let p, _): Text(p.message)
            }
        }
    }

    /// Changes whenever the answer to "can this be saved" may: the selection, the hand-set ports, a fresh inventory.
    var checkKey: String {
        let inv: String
        if case .ready(let i) = phase { inv = "\(i.seen.count)/\(i.hubs.count)/\(i.seen.map(\.location).joined())" } else { inv = "-" }
        return [ticked.sorted().joined(separator: ","), config?.hub ?? "", "\(config?.ports?.compactMap(\.value) ?? [])", inv, "\(generation)", "\(installed)"].joined(separator: "|")
    }

    // MARK: uhubctl missing

    var missingSection: some View {
        Section {
            Text("USB Power needs a free tool called uhubctl and a hub that can switch each port's power on its own.")
            Text("Open Terminal, paste this command and press Return. Then click Check Again.").foregroundStyle(.secondary)
            HStack {
                Text(verbatim: Self.brew).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.brew, forType: .string); copied = true
                }
            }
            Text("Homebrew is the installer that command uses. If Terminal says \"command not found: brew\", install Homebrew first.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Open Terminal") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")) }
                Button("Get Homebrew") { if let u = URL(string: "https://brew.sh") { NSWorkspace.shared.open(u) } }
                Spacer()
                Button("Check Again") { UsbSwitchController.shared.recheckInstalled(); installed = fixedInstalled ?? UsbSwitchController.shared.installed; reload() }
            }
        }
    }

    // MARK: the list

    /// The devices the list shows: the file's and the ticked ones, so a device that vanished while ticked stays visible, ticked, until the
    /// user unticks it (it is never dropped from the selection silently).
    func model(_ inv: UsbInventory) -> UsbSetupModel {
        UsbSetup.model(inv, configured: (config?.devices ?? []) + ticked.sorted(), monitors: monitors)
    }

    func currentModel() -> UsbSetupModel? { if case .ready(let inv) = phase { return model(inv) } else { return nil } }

    /// What Save would write, as the config the verdict is asked of.
    func candidate(_ m: UsbSetupModel) -> UsbSwitchConfig {
        UsbSetup.candidate(config, devices: UsbSetup.devicesToSave(m, ticked: ticked, existing: config?.devices ?? []), name: effectiveName(m))
    }

    @ViewBuilder func ready(_ inv: UsbInventory) -> some View {
        let model = model(inv)
        let dupes = UsbSetup.duplicates(model)
        if model.rows.isEmpty {
            Section { Label("No USB devices were found behind a hub whose ports can be switched.", systemImage: "cable.connector.slash").foregroundStyle(.secondary) }
        } else {
            Section {
                Text("Select the devices to turn off and on together. Saving does not turn anything off.").font(.callout).foregroundStyle(.secondary)
            } header: { Text("Devices to turn off and on together") }
        }
        ForEach(model.groups) { g in
            Section {
                ForEach(g.rows) { r in row(r, blocked: verdict.flatMap { UsbSetup.sharedWith(r, ticked: ticked, verdict: $0, seen: inv.seen) }) }
            } header: { Label(g.title, systemImage: g.id.isEmpty ? "questionmark.circle" : "cable.connector") }
        }
        if !dupes.isEmpty {
            Section {
                Label("Two connected devices look the same to Daylit (\(dupes.joined(separator: ", "))). It tells devices apart by vendor and product only, so selecting one selects both.",
                      systemImage: "info.circle").foregroundStyle(.secondary)
            }
        }
        if config?.hub != nil || config?.ports != nil {
            Section {
                Label("config.json also has a hand-set hub and ports for USB Power. Daylit uses those instead of the devices selected here, and Save checks those ports.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            let shown = nameEdited ? name : defaultName(model)
            LabeledContent { TextField("Menu name", text: Binding(get: { shown }, set: { setName($0) }), prompt: Text(UsbSwitch.defaultName))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 260) } label: { Row("Menu name", "textformat") }
            Text(UsbSetup.menuHint(name: effectiveName(model), shortcut: HotKeys.shared.fixed.first { $0.id == 11 }?.combo.text ?? "⌃⌥⌘U"))
                .font(.caption).foregroundStyle(.secondary)
            status(model, inv)
            HStack {
                Button("Refresh") { reload() }
                Spacer()
            }
        }
        technical(model)
    }

    /// Under the name: what Save will do, or why it cannot, in plain words.
    @ViewBuilder func status(_ model: UsbSetupModel, _ inv: UsbInventory) -> some View {
        if ticked.isEmpty, config?.devices?.isEmpty == false {
            Text("Nothing is selected: Remove USB Power takes the devices out of config.json.").font(.caption).foregroundStyle(.secondary)
        } else if !ticked.isEmpty {
            if let v = verdict, let say = UsbSetup.explain(v, rows: model.rows, ticked: ticked, seen: inv.seen) {
                Label(say.summary, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            } else if verdict == nil {
                Text("Checking what would be switched…").font(.caption).foregroundStyle(.secondary)
            }
            if let w = UsbSetup.networkWarning(rows: model.rows, ticked: ticked, verdict: verdict) {
                Label(w, systemImage: "network.slash").font(.callout).foregroundStyle(.orange)
            }
        }
    }

    /// The vendor:product IDs, the hub and the raw refusal, for whoever needs them; the config key behind the list.
    @ViewBuilder func technical(_ model: UsbSetupModel) -> some View {
        Section {
            DisclosureGroup("Technical details") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.rows.filter { !$0.isHub }) { r in
                        Text(verbatim: "\(r.connected ? r.name : "Not connected")  \(r.deviceID)" + (r.connected ? "  hub \(r.hub) port \(r.port)" : ""))
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                    if let why = verdict?.reason, verdict?.foreign != nil {
                        Text(verbatim: why).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("Saved in config.json as usbSwitch.devices (the key keeps its old name so existing files keep working).").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func row(_ r: UsbRow, blocked: String?) -> some View {
        Toggle(isOn: Binding(get: { ticked.contains(r.deviceID) }, set: { on in if on { ticked.insert(r.deviceID) } else { ticked.remove(r.deviceID) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(r.connected ? r.name : "Not connected")
                if !r.connected { Text(verbatim: r.deviceID).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                if r.network { Text("Network adapter").font(.caption).foregroundStyle(.secondary) }
                if let blocked { Text("Shares a power port with \(blocked)").font(.caption).foregroundStyle(.orange) }
            }
        }
        .toggleStyle(.checkbox)
        .disabled(saving || confirm != nil)   // the selection a save works on does not change under it
    }

    // MARK: state

    func defaultName(_ m: UsbSetupModel) -> String { UsbSetup.defaultName(m.rows.filter { ticked.contains($0.deviceID) && $0.connected }.map(\.name)) }
    func effectiveName(_ m: UsbSetupModel) -> String { nameEdited && !name.isEmpty ? name : defaultName(m) }
    func setName(_ v: String) { name = String(v.prefix(UsbSwitch.maxName)); nameEdited = !name.isEmpty }

    func changed(_ m: UsbSetupModel) -> Bool { draft.changed }

    /// What the footer's button says and whether it can be pressed now.
    var footerState: UsbFooter? {
        guard installed, case .ready(let inv) = phase else { return nil }
        let m = model(inv)
        return UsbFooter(title: ticked.isEmpty ? "Remove USB Power" : "Save",
                         enabled: !saving && confirm == nil && changed(m) && (ticked.isEmpty || (verdict != nil && verdict?.reason == nil)),
                         pending: changed(m))
    }

    /// Changes when a save asked for from another page may be able to start, or has to give up.
    var autoState: String {
        let p: String
        switch phase { case .loading: p = "loading"; case .ready: p = "ready"; case .failed: p = "failed" }
        return [String(autoSave), p, footerState.map { "\($0.enabled)" } ?? "-", "\(saving)", "\(confirm != nil)", verdict == nil ? "-" : "v"].joined(separator: "|")
    }

    /// A Save pressed on another page shows this page and lands here: start it once the selection can be checked, or give up and leave the
    /// reason on screen (the devices could not be read, or the selection cannot be saved).
    func startPendingSave() {
        guard autoSave else { return }
        if case .loading = phase, installed { return }
        guard let f = footerState else { autoSave = false; done(false); return }
        if f.enabled { autoSave = false; startSave() }
        else if !saving, confirm == nil, ticked.isEmpty || verdict != nil { autoSave = false; done(false) }
    }

    /// The footer's button. A save that changes or removes the selection first checks the ports the user saw (the loaded config): when
    /// they may be off it asks, so devices are not left without power and without a way back. Then a selection that takes a network
    /// adapter down asks. The selection cannot change meanwhile (the rows are disabled), and a config that changed underneath stops it.
    func startSave() {
        guard currentModel() != nil, footerState?.enabled == true else { done(false); return }
        let sent = ticked
        guard ticked != loadedTicked, let c = config, fixedInventory == nil else { proceed(); return }
        saving = true
        Task { @MainActor in
            let state = await Task.detached(priority: .userInitiated) { UsbSwitchRun.status(c).state }.value
            saving = false
            guard ticked == sent, config == c else { done(false); return }
            if let p = UsbSetup.removalPrompt(name: UsbSwitch.displayName(c), state: state, removing: sent.isEmpty) { confirm = .change(p, c) } else { proceed() }
        }
    }

    /// After the ports are known to be fine (or the user chose to go on): the network confirmation for what is actually saved, then the write.
    func proceed() {
        guard let m = currentModel() else { done(false); return }
        if !ticked.isEmpty, let w = UsbSetup.networkWarning(rows: m.rows, ticked: ticked, verdict: verdict) { confirm = .network(w) } else { commit(m) }
    }

    /// Turns the devices the user saw back on, then goes on with the save. Acts only on `seen`: a config that changed since refuses.
    func turnOnThenContinue(_ seen: UsbSwitchConfig) {
        saving = true
        UsbSwitchController.shared.request(on: true, expecting: seen) { ok in
            saving = false
            if ok { proceed() } else { done(false) }
        }
    }

    func commit(_ m: UsbSetupModel) {
        let devices = UsbSetup.devicesToSave(m, ticked: ticked, existing: config?.devices ?? [])
        let n = effectiveName(m)
        saving = true
        Task { @MainActor in
            let ok = await save(devices, n)
            saving = false
            done(ok)
        }
    }

    /// Asks the write's own plan and check whether the config this selection would save could be switched; off the main thread.
    func recheck() async {
        if let f = fixedVerdict { verdict = f; return }
        guard installed, case .ready(let inv) = phase else { return }
        let m = model(inv)
        let c = candidate(m)
        if ticked.isEmpty { verdict = .ok; return }
        verdict = nil
        let v = await Task.detached(priority: .userInitiated) { UsbSwitchRun.canSave(c) }.value
        if !Task.isCancelled { verdict = v }
    }

    func reload() {
        guard installed else { return }
        generation += 1
        let mine = generation
        if let f = fixedInventory { phase = .ready(f); return }
        phase = .loading
        Task { @MainActor in
            let r = await Task.detached(priority: .userInitiated) { UsbSwitchRun.setupInventory() }.value
            guard mine == generation else { return }
            switch r {
            case .success(let inv): phase = .ready(inv)
            case .failure(let f): phase = .failed(f.text, noHub: f.noHub)
            }
        }
    }
}
