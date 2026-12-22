// Settings → Audio (the config key is `audio`; windows/AudioPane.cs is the twin): the two ordered lists Daylit picks the default microphone and speakers from.
// Each row shows the device the entry names now and whether Daylit would use it, from the same check as `Daylit --mic`
// (AudioPriority.report). The lists are a draft that lives in the Settings window (SettingsView.audio): an edit waits for the window's
// Save, counts as an unsaved change when the window closes, and is written in the file's own text by ConfigPatch.setAudio, so what this
// page does not show stays as it is. The list logic is in DaylitCore/AudioSetup.swift.
import SwiftUI
import AppKit
import DaylitCore

struct AudioPane: View {
    @Binding var draft: AudioDraft
    /// Snapshots pass a made-up world and USB devices; otherwise CoreAudio and IOKit are read, again every two seconds.
    var fixed: (world: AudioWorld, usb: [AudioUsbDevice], defaults: [AudioDirection: String])? = nil
    @State private var liveWorld = AudioWorld()
    @State private var liveUsb: [AudioUsbDevice] = []
    @State private var liveDefaults: [AudioDirection: String] = [:]   // the actual default device of each direction now
    // A snapshot's fixtures count from the first render, not after `.task` has run.
    private var world: AudioWorld { fixed?.world ?? liveWorld }
    private var usb: [AudioUsbDevice] { fixed?.usb ?? liveUsb }
    private var defaults: [AudioDirection: String] { fixed?.defaults ?? liveDefaults }

    static let intro = "Daylit can keep the default microphone and speakers on your first choice that is connected. Put the devices you prefer first. Without a list for a direction, Daylit never changes that default device."
    static let bluetooth = "Keep Bluetooth headphones under Speakers & headphones, not Microphones. Using their microphone switches them to the low-quality call mode, which makes playback worse too."

    var body: some View {
        Form {
            Section {
                Text(Self.intro).foregroundStyle(.secondary)
                Label(Self.bluetooth, systemImage: "headphones").font(.callout).foregroundStyle(.secondary)
            }
            if let p = draft.fileProblem {
                Section {
                    Label("config.json changed its audio block and it cannot be edited here: \(p) Your edits below are kept, but Save is refused until the file is fixed (Open Config File) and reloaded.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            if let p = draft.problem {
                Section { Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            } else {
                let problems = draft.problems()
                if !problems.isEmpty {
                    Section {
                        Label("Daylit ignores the whole audio block until this is fixed in config.json:", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        ForEach(problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                list(.input, title: "Microphones", empty: "No list: Daylit never changes the default microphone.")
                list(.output, title: "Speakers & headphones", empty: "No list: Daylit never changes the default speakers.")
            }
            if draft.changed {
                Section {
                    HStack {
                        Text("The audio lists here are not saved yet.").foregroundStyle(.secondary)
                        Spacer()
                        Text("Save keeps every other setting in config.json as it is.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { await refreshLoop() }
    }

    // MARK: lists

    @ViewBuilder func list(_ d: AudioDirection, title: String, empty: String) -> some View {
        let rows = draft.rows(d)
        let reports = AudioPriority.report(d, list: rows.map(\.entry), world: world)
        // Nothing is applied while the block has a problem: no status is better than a false "Ready".
        let statuses: [AudioRowStatus]? = draft.problems().isEmpty ? AudioSetup.statuses(reports, currentUID: defaults[d]) : nil
        Section {
            if rows.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(rows.indices, id: \.self) { i in
                row(d, i, rows: rows, report: reports[i], status: statuses?[i])
            }
            addMenu(d, title: title)
        } header: { Text(title) }
    }

    func row(_ d: AudioDirection, _ i: Int, rows: [AudioRow], report: AudioEntryReport, status: AudioRowStatus?) -> some View {
        let entry = rows[i].entry
        let title = AudioSetup.title(entry, index: i)
        let extras = AudioSetup.extras(rows[i])
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(report.device.map { "Now: \($0.name)" } ?? "Now: no matching device").font(.caption).foregroundStyle(.secondary)
                    if let status { statusText(status) }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                HStack(spacing: 2) {
                    Button { draft.move(d, at: i, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(i == 0).accessibilityLabel("Move \(title) up").help("Move up")
                    Button { draft.move(d, at: i, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(i == rows.count - 1).accessibilityLabel("Move \(title) down").help("Move down")
                    Button { draft.remove(d, at: i) } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("Remove \(title)").help("Remove from the list")
                }
                .buttonStyle(.borderless)
            }
            usbPicker(d, i, entry: entry, editable: AudioSetup.usbEditable(rows[i]), title: title)
            if !extras.isEmpty {
                Text("More conditions set in the config file: \(extras.joined(separator: ", ")). Saving keeps them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder func statusText(_ s: AudioRowStatus) -> some View {
        switch s {
        case .inUse: Text(s.text).font(.caption).foregroundStyle(.green)
        case .pick: Text(s.text).font(.caption).foregroundStyle(.blue)
        case .ready: Text(s.text).font(.caption).foregroundStyle(.secondary)
        case .skipped: Text(s.text).font(.caption).foregroundStyle(.orange)
        }
    }

    func usbPicker(_ d: AudioDirection, _ i: Int, entry: AudioEntry, editable: Bool, title: String) -> some View {
        let current = AudioSetup.usbID(entry)
        let choices = AudioSetup.usbChoices(attached: usb, current: current)
        return Picker(selection: Binding<String?>(get: { current }, set: { draft.setUsb(d, at: i, to: $0) })) {
            Text("Any time").tag(String?.none)
            ForEach(choices, id: \.id) { c in Text(c.title).tag(String?.some(c.id)) }
        } label: { Text("Only while this USB device is connected") }
        .disabled(!editable)
        .accessibilityLabel("Only while this USB device is connected, for \(title)")
    }

    func addMenu(_ d: AudioDirection, title: String) -> some View {
        let devices = AudioSetup.addable(d == .input ? world.inputs : world.outputs, list: draft.entries(d))
        return Menu {
            if devices.isEmpty { Text("No other device is connected") }
            ForEach(devices, id: \.uid) { dev in Button(dev.name) { draft.add(d, deviceName: dev.name) } }
        } label: { Label("Add a device…", systemImage: "plus") }
        .accessibilityLabel("Add a device to \(title)")
    }

    // MARK: reading the system

    @MainActor func refreshLoop() async {
        if fixed != nil { return }
        while !Task.isCancelled {
            liveWorld = AudioController.shared.world()
            liveUsb = AudioSystem.usbDevices()
            for d in [AudioDirection.input, .output] { liveDefaults[d] = AudioController.shared.defaultUID(d) }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
}
