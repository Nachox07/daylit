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
    let save: ([String], String) -> Bool
    /// Snapshots pass a made-up inventory and install state; otherwise uhubctl and ioreg are asked.
    var fixedInventory: UsbInventory? = nil
    var fixedInstalled: Bool? = nil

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
        .onChange(of: config) { _, c in adopt(c) }   // the window reads the file after this pane appears; a save writes what the draft already says
        .onAppear { installed = fixedInstalled ?? UsbSwitchController.shared.installed; adopt(config); reload() }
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

    @ViewBuilder func ready(_ inv: UsbInventory) -> some View {
        let model = UsbSetup.model(inv, configured: config?.devices ?? [], monitors: monitors)
        let blocked = UsbSetup.blocked(model, ticked: ticked, inventory: inv)
        let dupes = UsbSetup.duplicates(model)
        if model.rows.isEmpty {
            Section { Label("No USB devices were found behind a hub whose ports can be switched.", systemImage: "cable.connector.slash").foregroundStyle(.secondary) }
        }
        ForEach(model.groups) { g in
            Section {
                ForEach(g.rows) { r in row(r, blocked: blocked[r.id]) }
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
                Label("config.json also has a hand-set hub and ports for the USB switch. Daylit uses those instead of the devices ticked here.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            let shown = nameEdited ? name : defaultName(model)
            LabeledContent { TextField("Name", text: Binding(get: { shown }, set: { setName($0) }), prompt: Text(UsbSwitch.defaultName))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 260) } label: { Row("Name", "textformat") }
            Text(UsbSetup.menuHint(name: effectiveName(model), shortcut: HotKeys.shared.fixed.first { $0.id == 11 }?.combo.text ?? "⌃⌥⌘U"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Refresh") { reload() }
                Spacer()
                if !blocked.isEmpty { Text("Tick every device on a shared port, or untick the one that is shared.").font(.caption).foregroundStyle(.orange) }
                Button(ticked.isEmpty ? "Remove USB Switch" : "Save USB Switch") { commit(model) }
                    .disabled(!blocked.isEmpty || !changed(model))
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
        let existing = config?.devices ?? []
        let devices = UsbSetup.devicesToSave(m, ticked: ticked, existing: existing)
        let n = effectiveName(m)
        if save(devices, n) { loadedTicked = ticked; if !ticked.isEmpty { name = n; nameEdited = true; loadedName = n } else { name = ""; nameEdited = false; loadedName = "" } }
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
