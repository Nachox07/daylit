// Settings → USB Switch (macOS only): tick the devices the gear menu item and ⌃⌥⌘U switch off and on together, instead of editing
// config.json by hand. The list comes from the read-only inventory (`uhubctl` without -a, plus ioreg), read off the main thread; which
// ticked rows cannot be saved is decided in DaylitCore/UsbSetup.swift by the same check the write makes. Saving writes only the
// `usbSwitch` block's devices and name (SettingsView.saveUsb) and never switches a port.
import SwiftUI
import AppKit
import DaylitCore

struct UsbSwitchPane: View {
    /// The block as the file has it now.
    let config: UsbSwitchConfig?
    /// The connected monitors' names, to title a hub with its monitor.
    let monitors: [String]
    /// Writes the devices and the name; true when the file was written.
    let save: ([String], String) async -> Bool
    /// Snapshots pass a made-up inventory and install state; otherwise uhubctl and ioreg are asked.
    var fixedInventory: UsbInventory? = nil
    var fixedInstalled: Bool? = nil
    var fixedVerdict: UsbSaveVerdict? = nil

    private enum Phase { case loading, ready(UsbInventory), failed(String) }
    @State private var phase: Phase = .loading
    @State private var installed = true
    @State private var ticked: Set<String> = []
    @State private var name = ""
    @State private var nameEdited = false
    @State private var loadedTicked: Set<String> = []
    @State private var loadedName = ""
    @State private var generation = 0
    @State private var copied = false
    @State private var verdict: UsbSaveVerdict? = nil   // nil while it is being worked out
    @State private var saving = false

    static let intro = "Turn USB devices on a monitor's hub off and back on together, for example a webcam and a microphone. Ethernet and anything else on the hub stay on. Devices stay off when Daylit quits."
    static let brew = "brew install uhubctl"

    var body: some View {
        Form {
            Section { Text(Self.intro).foregroundStyle(.secondary) }
            if !installed { missingSection } else {
                switch phase {
                case .loading:
                    Section { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the USB devices…").foregroundStyle(.secondary) } }
                case .failed(let why):
                    Section {
                        Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Button("Try Again") { reload() }
                    }
                case .ready(let inv): ready(inv)
                }
            }
        }
        .onChange(of: ticked) { _, _ in verdict = nil }   // never save on the answer to a different selection
        .task(id: checkKey) { await recheck() }
        .onChange(of: config) { _, c in adopt(c) }   // the window reads the file after this pane appears; a save writes what the draft already says
        .onAppear { installed = fixedInstalled ?? UsbSwitchController.shared.installed; adopt(config); reload() }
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
            Text("Daylit uses the uhubctl command to switch USB ports. Install it with Homebrew:")
            HStack {
                Text(verbatim: Self.brew).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.brew, forType: .string); copied = true
                }
            }
            HStack { Button("Check Again") { UsbSwitchController.shared.recheckInstalled(); installed = fixedInstalled ?? UsbSwitchController.shared.installed; reload() }; Spacer() }
        }
    }

    // MARK: the list

    /// The devices the list shows: the file's and the ticked ones, so a device that vanished while ticked stays visible, ticked, until the
    /// user unticks it (it is never dropped from the selection silently).
    func model(_ inv: UsbInventory) -> UsbSetupModel {
        UsbSetup.model(inv, configured: (config?.devices ?? []) + ticked.sorted(), monitors: monitors)
    }

    /// What Save would write, as the config the verdict is asked of.
    func candidate(_ m: UsbSetupModel) -> UsbSwitchConfig {
        UsbSetup.candidate(config, devices: UsbSetup.devicesToSave(m, ticked: ticked, existing: config?.devices ?? []), name: effectiveName(m))
    }

    @ViewBuilder func ready(_ inv: UsbInventory) -> some View {
        let model = model(inv)
        let dupes = UsbSetup.duplicates(model)
        if model.rows.isEmpty {
            Section { Label("No USB devices were found behind a hub whose ports can be switched.", systemImage: "cable.connector.slash").foregroundStyle(.secondary) }
        }
        ForEach(model.groups) { g in
            Section {
                ForEach(g.rows) { r in row(r, blocked: verdict.flatMap { UsbSetup.sharedWith(r, ticked: ticked, verdict: $0, seen: inv.seen) }) }
            } header: { Label(g.title, systemImage: g.id.isEmpty ? "questionmark.circle" : "cable.connector") }
        }
        if !dupes.isEmpty {
            Section {
                Label("Two connected devices have the same ID (\(dupes.joined(separator: ", "))). Daylit tells devices apart by vendor:product only, so ticking one ticks both.",
                      systemImage: "info.circle").foregroundStyle(.secondary)
            }
        }
        if config?.hub != nil || config?.ports != nil {
            Section {
                Label("config.json also has a hand-set hub and ports for the USB switch. Daylit uses those instead of the devices ticked here, and Save checks those ports.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            let shown = nameEdited ? name : defaultName(model)
            LabeledContent { TextField("Name", text: Binding(get: { shown }, set: { setName($0) }), prompt: Text(UsbSwitch.defaultName))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 260) } label: { Row("Name", "textformat") }
            Text(UsbSetup.menuHint(name: effectiveName(model), shortcut: HotKeys.shared.fixed.first { $0.id == 11 }?.combo.text ?? "⌃⌥⌘U"))
                .font(.caption).foregroundStyle(.secondary)
            if ticked.isEmpty, config?.devices?.isEmpty == false {
                Text("Nothing is ticked: Remove USB Switch takes the devices out of config.json.").font(.caption).foregroundStyle(.secondary)
            } else if let why = verdict?.reason, !ticked.isEmpty {
                Label(why, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            } else if verdict == nil, !ticked.isEmpty {
                Text("Checking what would be switched…").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Refresh") { reload() }
                Spacer()
                Button(ticked.isEmpty ? "Remove USB Switch" : "Save USB Switch") { commit(model) }
                    .disabled(saving || !changed(model) || (!ticked.isEmpty && verdict?.reason != nil) || (!ticked.isEmpty && verdict == nil))
            }
        }
    }

    func row(_ r: UsbRow, blocked: String?) -> some View {
        Toggle(isOn: Binding(get: { ticked.contains(r.deviceID) }, set: { on in if on { ticked.insert(r.deviceID) } else { ticked.remove(r.deviceID) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(r.connected ? r.name : "Not connected")
                Text(verbatim: r.deviceID).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let blocked { Text("Shares a port with \(blocked)").font(.caption).foregroundStyle(.orange) }
            }
        }
    }

    // MARK: state

    func defaultName(_ m: UsbSetupModel) -> String { UsbSetup.defaultName(m.rows.filter { ticked.contains($0.deviceID) && $0.connected }.map(\.name)) }
    func effectiveName(_ m: UsbSetupModel) -> String { nameEdited && !name.isEmpty ? name : defaultName(m) }
    func setName(_ v: String) { name = String(v.prefix(UsbSwitch.maxName)); nameEdited = !name.isEmpty }

    func changed(_ m: UsbSetupModel) -> Bool { ticked != loadedTicked || (!ticked.isEmpty && nameEdited && name != loadedName) }

    /// Starts from what the file says.
    func adopt(_ c: UsbSwitchConfig?) {
        ticked = Set(UsbSwitch.deviceIDs(c ?? UsbSwitchConfig()))
        name = c?.name ?? ""; nameEdited = !name.isEmpty
        loadedTicked = ticked
        loadedName = c?.name ?? ""
    }

    func commit(_ m: UsbSetupModel) {
        let devices = UsbSetup.devicesToSave(m, ticked: ticked, existing: config?.devices ?? [])
        let n = effectiveName(m)
        let sent = ticked
        saving = true
        Task { @MainActor in
            let ok = await save(devices, n)
            saving = false
            if ok, ticked == sent { loadedTicked = ticked; if !ticked.isEmpty { name = n; nameEdited = true; loadedName = n } else { name = ""; nameEdited = false; loadedName = "" } }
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
            case .failure(let f): phase = .failed(f.text)
            }
        }
    }
}
