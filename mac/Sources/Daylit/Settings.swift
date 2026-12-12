// The settings window: source, location, levels per monitor and Home Assistant, saved into
// config.json without touching anything else in it (ConfigPatch).
import SwiftUI
import AppKit
import CoreLocation
import DaylitCore

enum LocateResult { case success(CLLocationCoordinate2D), failure(String) }

/// A label whose icon has a fixed width, so the texts of a list line up whatever the symbol.
struct Row: View {
    let title: String, icon: String
    init(_ title: String, _ icon: String) { self.title = title; self.icon = icon }
    var body: some View {
        HStack(spacing: 8) {
            Glyph(name: icon).foregroundStyle(.secondary).frame(width: icon == "ha" ? 15 : 20, height: icon == "ha" ? 15 : nil).frame(width: 20)
            Text(title)
        }
    }
}

/// The Home Assistant logo, from Material Design Icons (`mdi:home-assistant`, Apache-2.0). The name
/// and logo are trademarks of the Open Home Foundation; Daylit uses them only to name what it connects to.
enum HALogo {
    static let path = "M21.8,13H20V21H13V17.67L15.79,14.88L16.5,15C17.66,15 18.6,14.06 18.6,12.9C18.6,11.74 17.66,10.8 16.5,10.8A2.1,2.1 0 0,0 14.4,12.9L14.5,13.61L13,15.13V9.65C13.66,9.29 14.1,8.6 14.1,7.8A2.1,2.1 0 0,0 12,5.7A2.1,2.1 0 0,0 9.9,7.8C9.9,8.6 10.34,9.29 11,9.65V15.13L9.5,13.61L9.6,12.9A2.1,2.1 0 0,0 7.5,10.8A2.1,2.1 0 0,0 5.4,12.9A2.1,2.1 0 0,0 7.5,15L8.21,14.88L11,17.67V21H4V13H2.25C1.83,13 1.42,13 1.42,12.79C1.43,12.57 1.85,12.15 2.28,11.72L11,3C11.33,2.67 11.67,2.33 12,2.33C12.33,2.33 12.67,2.67 13,3L17,7V6H19V9L21.78,11.78C22.18,12.18 22.59,12.59 22.6,12.8C22.6,13 22.2,13 21.8,13M7.5,12A0.9,0.9 0 0,1 8.4,12.9A0.9,0.9 0 0,1 7.5,13.8A0.9,0.9 0 0,1 6.6,12.9A0.9,0.9 0 0,1 7.5,12M16.5,12C17,12 17.4,12.4 17.4,12.9C17.4,13.4 17,13.8 16.5,13.8A0.9,0.9 0 0,1 15.6,12.9A0.9,0.9 0 0,1 16.5,12M12,6.9C12.5,6.9 12.9,7.3 12.9,7.8C12.9,8.3 12.5,8.7 12,8.7C11.5,8.7 11.1,8.3 11.1,7.8C11.1,7.3 11.5,6.9 12,6.9Z"
    static let image: NSImage = {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="\#(path)"/></svg>"#
        let i = NSImage(data: Data(svg.utf8)) ?? NSImage(systemSymbolName: "house", accessibilityDescription: nil)!
        i.isTemplate = true
        return i
    }()
    static let blue = Color(red: 0x18 / 255, green: 0xBC / 255, blue: 0xF2 / 255)
}

/// A symbol name, or "ha" for the Home Assistant logo.
struct Glyph: View {
    let name: String
    var body: some View {
        if name == "ha" { Image(nsImage: HALogo.image).resizable().scaledToFit() }
        else { Image(systemName: name) }
    }
}

/// A System Settings style icon: a white symbol on a small coloured rounded square.
struct Tile: View {
    let icon: String, color: Color
    var body: some View {
        Glyph(name: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
            .frame(width: icon == "ha" ? 15 : nil, height: icon == "ha" ? 15 : nil)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.gradient))
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case brightness, automatic, homeAssistant, appearance, screens, resolution, layouts, virtual, usb, shortcuts, general
    var id: String { rawValue }
    var title: String {
        switch self {
        case .brightness: "Brightness"; case .automatic: "Automatic"; case .homeAssistant: "Home Assistant"; case .appearance: "Appearance"
        case .screens: "Screens"; case .resolution: "Resolution"; case .layouts: "Layouts"; case .virtual: "Virtual Screens & TV Mode"; case .usb: "USB Power"
        case .shortcuts: "Keyboard Shortcuts"; case .general: "General"
        }
    }
    var color: Color {
        switch self {
        case .brightness: .blue; case .automatic: .orange; case .homeAssistant: HALogo.blue; case .appearance: .indigo
        case .screens: .green; case .resolution: .teal; case .layouts: .purple; case .virtual: .pink; case .usb: .mint
        case .shortcuts: .indigo; case .general: .gray
        }
    }
    var icon: String {
        switch self {
        case .brightness: "display"; case .automatic: "sun.max"; case .homeAssistant: "ha"; case .appearance: "circle.lefthalf.filled"
        case .screens: "rectangle.on.rectangle"; case .resolution: "rectangle.expand.vertical"; case .layouts: "rectangle.3.group"; case .virtual: "tv"; case .usb: "cable.connector"
        case .shortcuts: "keyboard"; case .general: "gearshape"
        }
    }
    /// The sidebar's groups, in order; Keyboard Shortcuts and General stand alone at the end.
    static let groups: [(title: String?, panes: [SettingsPane])] = [
        ("Brightness", [.brightness, .automatic, .homeAssistant, .appearance]),
        ("Screens", [.screens, .resolution, .layouts, .virtual, .usb]),
        (nil, [.shortcuts, .general]),
    ]
    /// Panes whose changes apply the moment they are made (no typed fields waiting for Save).
    var appliesAtOnce: Bool {
        switch self {
        case .screens, .resolution, .layouts, .usb, .shortcuts, .general: true
        default: false
        }
    }
}

/// Lets the gear menu's Screens… open the window that is already there on another pane.
@MainActor final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()
    @Published var request: SettingsPane?
}

/// One "where am I" request. Asks for permission only when the button is clicked; nothing is tracked.
@MainActor final class Locator: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var done: ((LocateResult) -> Void)?
    private var request = 0

    func locate(_ done: @escaping (LocateResult) -> Void) {
        self.done = done
        request += 1
        let mine = request
        // Never leave the button waiting: no answer in 20 s (a prompt left open, no Wi-Fi) is a failure.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.request == mine else { return }
            self.finish(.failure("No location after 20 seconds. Check the permission prompt, or type the coordinates."))
        }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: finish(.failure(Locator.denied))
        default: manager.requestLocation()
        }
    }

    nonisolated static let denied = "Location is off for Daylit. Allow it in System Settings → Privacy & Security → Location Services, or type the coordinates."

    private func finish(_ r: LocateResult) { done?(r); done = nil }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let st = m.authorizationStatus
        Task { @MainActor in
            guard self.done != nil else { return }
            switch st {
            case .notDetermined: break
            case .denied, .restricted: self.finish(.failure(Locator.denied))
            default: self.manager.requestLocation()
            }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let c = locs.last?.coordinate else { return }
        Task { @MainActor in self.finish(.success(c)) }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        let msg = (error as NSError).code == CLError.denied.rawValue ? Locator.denied : "Could not find your location. Type the coordinates instead."
        Task { @MainActor in self.finish(.failure(msg)) }
    }
}

struct MonitorDraft: Identifiable {
    let id: String                 // display uuid
    let name: String
    var label: String
    var day, blindDown, night: Double
    let haLevels: Bool             // Home Assistant helpers set these levels
    let contrastApplies: Bool      // DDC monitor: the contrast box is shown
    var contrast = ""              // empty = not set
    var contrastLoaded = ""        // what the box showed on load: unchanged text keeps the file's value, decimals included
    var nightLights = ""           // "Lights on": empty = not set (night + the room-lights boost)
    var nightLightsLoaded = ""
    let dimApplies: Bool           // the monitor has a brightness control: "Dim below minimum" is shown
    var dimBelow = ""              // empty = not set (off)
    var dimBelowLoaded = ""
    let softwareApplies: Bool      // no hardware control and no HDR: "Software brightness" is shown
    var softwareDim = false
    var softwareDimLoaded = false
    var warmth = ""                // evening warmth, 0 to 100: empty = not set (off)
    var warmthLoaded = ""
    var warmthNightOnly = false    // warm only once the sun has set
    var warmthNightOnlyLoaded = false
    var colorNames: [String] = []  // display profiles to pick from; empty: no pickers, and the file's color keys are kept
    var colorProfile: String? = nil, colorProfileDark: String? = nil   // nil = leave the profile alone
    var colorByAppearance = false  // one profile for light mode and one for dark
    var colorShared = false        // another monitor shown here uses the same config entry: its color choices are saved for the first only
    var warmthOff = false          // a shared entry, or a name that overlaps another monitor's: no warmth box (set it in config.json)
    var colorPreset: Int? = nil, colorPresetDark: Int? = nil   // kept as loaded: color presets are set on Windows only

    /// The Evening warmth slider's position: the text as a number (empty or not a number is 0 = Off), kept to 0–100.
    var warmthPercent: Double {
        guard let v = Double(warmth.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), v.isFinite else { return 0 }
        return min(100, max(0, v))
    }
    /// What the user can type here, as text (not the installed profile names, which arrive after the window opens).
    var signature: String {
        [id, label, "\(day)", "\(blindDown)", "\(night)", contrast, nightLights, dimBelow, "\(softwareDim)", warmth, "\(warmthNightOnly)",
         colorProfile ?? "-", colorProfileDark ?? "-", "\(colorByAppearance)"].joined(separator: "/")
    }
    /// A value the "More" group holds is set: the group starts open, so a set value is never hidden.
    var moreHasValue: Bool {
        !contrast.isEmpty || !dimBelow.isEmpty || !warmth.isEmpty || colorProfile != nil || colorProfileDark != nil || colorPreset != nil || colorPresetDark != nil || colorByAppearance
    }
}

struct SettingsView: View {
    @ObservedObject var m: Daylit

    @State private var source = "off"
    @State private var lat = ""
    @State private var lon = ""
    @State private var monitors: [MonitorDraft] = []
    @State private var haURL = ""
    @State private var haURLLoaded = ""   // the file's URL when the window loaded: an edit here is approved for the token
    @State private var tokenNameLoaded: String? = nil   // the file's tokenName then (the window has no field for it)
    @State private var autoSwitch = ""
    @State private var sun = ""
    @State private var cover = ""
    @State private var lights = ""
    @State private var daylightSensor = ""
    @State private var tune: [String: String] = [:]   // "group.key" → typed text; empty = the default
    @State private var themeRoom = true
    @State private var tvText: [String: String] = [:]   // TV mode: typed text by key; empty = the default
    @State private var tvLoaded: [String: String] = [:]   // the file's text, so an untouched box keeps the file's value
    @State private var tvHiDPI = true
    @State private var tvHiDPILoaded: Bool? = nil
    @State private var usbConfig: UsbSwitchConfig? = nil   // the file's usbSwitch block; Settings → USB Power saves it by itself
    @State private var usbFooter: UsbFooter? = nil   // what the USB Power pane wants its footer button to say
    @State private var usbSaveTick = 0   // bumped when that button is pressed
    @State private var usbThenSave = false   // the one Save was pressed with other pages edited too: USB first, then the rest
    @State private var checkUpdatesOn = true   // what the file said; General applies a change at once (Daylit.setCheckUpdates)
    @State private var sleepDelay = SleepScreensRule.defaultDelay   // Sleep Screens, what the file said; General applies a change at once
    @State private var sleepWake = true
    @State private var turnOffTarget: String? = nil   // what the file said; Keyboard Shortcuts applies a change at once (setTurnOffTarget)
    @State private var moreOpen: Set<String> = []   // monitors whose "More" is open (open from the start when one of its values is set)
    @State private var loadedSignature = ""         // the draft as load left it: a different one is an unsaved edit
    @StateObject private var virtualDraft = VirtualScreenDraft()
    @State private var opened: ConfigLocation.Opened = .file(nil)
    @State private var error: String? = nil
    @State private var note: String? = nil
    @State private var testing = false
    @State private var tokenStored = false
    @State private var locating = false
    let close: () -> Void
    var file: URL? = nil                     // snapshots pass a made-up file
    var screens: ScreenModes? = nil          // snapshots pass made-up displays
    var layoutScreens: ScreenLayouts? = nil  // and made-up layouts
    var windowChoices: [(id: CGDirectDisplayID, name: String)]? = nil   // and made-up screens to show in a window
    var usbFixed: (inventory: UsbInventory, installed: Bool, verdict: UsbSaveVerdict)? = nil     // and a made-up USB inventory
    /// Read each time: turning iCloud Drive on or off moves the file while the window is open.
    var path: URL { file ?? Config.path }
    var height: CGFloat = 600
    /// Snapshots: a fixed time, so "Sun now" and the previews do not change between runs.
    nonisolated(unsafe) static var fixedNow: Date?
    /// Snapshots: a made-up token state, so the keychain of the machine that renders them does not matter.
    nonisolated(unsafe) static var fixedTokenStored: Bool?
    nonisolated(unsafe) static var fixedAddressApproved: Bool?   // snapshots: not this Mac's approvals
    static var now: Date { fixedNow ?? Date() }
    @ObservedObject var locator: Locator   // made by the caller: CI's older Swift rejects a main-actor @State default

    @State private var pane: SettingsPane? = nil
    var initialPane: SettingsPane = .brightness   // the gear menu's Screens… and snapshots pick one

    var current: SettingsPane { pane ?? initialPane }
    func visible(_ p: SettingsPane) -> Bool { p != .homeAssistant || source == "homeAssistant" }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { current }, set: { pane = $0 })) {
                ForEach(SettingsPane.groups.indices, id: \.self) { i in
                    let group = SettingsPane.groups[i]
                    if let title = group.title {
                        Section(title) { sidebarRows(group.panes) }
                    } else {
                        Section { sidebarRows(group.panes) }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(.regularMaterial)
            .padding(.top, 28)      // below the window buttons
            .frame(width: 235)
            .background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                Text(current.title).font(.headline).frame(maxWidth: .infinity).frame(height: 28)
                detail.formStyle(.grouped)
                    .scrollIndicators(Self.fixedNow != nil ? .never : .automatic)   // snapshots: no overlay scrollbar that comes and goes
                footer
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(edges: .top)
        .frame(width: 760, height: height)
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .daylitTokenSaved)) { _ in
            tokenStored = Self.fixedTokenStored ?? HAClient.tokenStored(m.config.homeAssistant?.tokenName ?? "daylit-home-assistant")
        }
        .onChange(of: source) { _, s in if s != "homeAssistant" && current == .homeAssistant { pane = .automatic } }
        .onReceive(SettingsNav.shared.$request) { r in
            guard let r else { return }
            pane = r; SettingsNav.shared.request = nil
        }
    }

    @ViewBuilder func sidebarRows(_ panes: [SettingsPane]) -> some View {
        ForEach(panes.filter(visible)) { p in
            Label { Text(p.title) } icon: { Tile(icon: p.icon, color: p.color) }.tag(p)
        }
    }

    /// Everything typed in the window, as one text: it differs from what load left when there is something to save.
    var draftSignature: String {
        let numbers = { (d: [String: String]) in d.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",") }
        return [source, lat, lon, haURL, autoSwitch, sun, cover, lights, daylightSensor, String(themeRoom),
                numbers(tune), numbers(tvText), String(tvHiDPI), monitors.map(\.signature).joined(separator: ";")].joined(separator: "|")
    }
    /// The live-updates line for what is running now (PushRule.statusLine).
    var pushStatus: String {
        PushRule.statusLine(push: m.config.homeAssistant?.push, source: m.source, auto: m.auto, paused: m.paused, hasMonitors: !m.mons.isEmpty,
                            tokenStored: tokenStored, addressApproved: Self.fixedAddressApproved ?? TokenGate.allows(m.config.homeAssistant), rejected: m.push.problem != nil, connected: m.push.healthy, onBattery: m.onBattery,
                            pollSeconds: m.config.tuned.pollSeconds, batteryPollSeconds: m.config.tuned.batteryPollSeconds)
    }
    var dirty: Bool { !loadedSignature.isEmpty && draftSignature != loadedSignature }

    @ViewBuilder var detail: some View {
        switch current {
        case .brightness: brightnessPane
        case .automatic: automaticPane
        case .homeAssistant: homeAssistantPane
        case .appearance: appearancePane
        case .screens: ScreensPane(c: layoutScreens ?? .shared, windowChoices: windowChoices, showVirtual: { pane = .virtual })
        case .resolution: ResolutionPane(c: screens ?? .shared)
        case .layouts: LayoutsPane(c: layoutScreens ?? .shared)
        case .virtual: virtualPane
        case .usb: UsbSwitchPane(config: usbConfig, monitors: m.mons.map(\.name), save: saveUsb, footer: $usbFooter, saveTick: usbSaveTick, done: usbSaveDone, fixedInventory: usbFixed?.inventory, fixedInstalled: usbFixed?.installed, fixedVerdict: usbFixed?.verdict)
        case .shortcuts:
            ShortcutsPane(up: HotKeys.shared.up, down: HotKeys.shared.down, theme: HotKeys.shared.theme,
                          fixedRows: ShortcutList.rows(inputSwitching: m.inputSwitchingSetUp, volume: m.mons.contains { $0.volume != nil },
                                                       usbName: UsbSwitchController.shared.enabled ? UsbSwitchController.shared.name : nil,
                                                       turnOffName: m.turnOffTargetNow().name),
                          accessibilityNeeded: AccessibilityPrompt.shouldOffer(trusted: !m.accessibilityNeeded, hasControllableMonitor: m.hasControllableMonitor),
                          accessibilityDetail: m.accessibilityDetail,
                          turnOffChoices: turnOffChoices, turnOffTarget: Binding(get: { turnOffTarget }, set: { setTurnOffTarget($0) }))
        case .general: generalPane
        }
    }

    var footer: some View {
        HStack(alignment: .firstTextBaseline) {
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).lineLimit(2) }
            else if let note { Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            Spacer()
            if current.appliesAtOnce {
                // Nothing on this page waits for Save. Edits typed on another page still do, so Close never drops them silently.
                Text(current == .usb ? (dirty ? "Changes here wait for Save. Other pages have unsaved changes." : "Changes here wait for Save.") : dirty ? "This page applies right away. Other pages have unsaved changes." : "Changes apply right away.").font(.callout).foregroundStyle(.secondary)
                Button("Close", action: close).keyboardShortcut(.cancelAction)
                if current == .usb, let u = usbFooter, dirty, u.pending {
                    // One Save only: it writes the USB selection first, then the other pages' edits, so neither is dropped.
                    Button("Save") { usbThenSave = true; usbSaveTick += 1 }.disabled(!u.enabled)
                } else {
                    if current == .usb, let u = usbFooter { Button(u.title) { usbSaveTick += 1 }.disabled(!u.enabled) }
                    if dirty { Button("Save", action: save) }
                }   // no default action: Return answers a Keep / Go Back question on the screen pages
            } else {
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// The profile pickers of a display: one, or a light and a dark one when it follows the appearance.
    @ViewBuilder func colorRows(_ d: Binding<MonitorDraft>) -> some View {
        colorPicker(d.colorByAppearance.wrappedValue ? "Light mode profile" : "Color profile", d.colorProfile, d.wrappedValue.colorNames).help(Self.colorHelp)
        Toggle(isOn: d.colorByAppearance) { Row("Switch with light and dark mode", "circle.lefthalf.filled") }
        if d.colorByAppearance.wrappedValue { colorPicker("Dark mode profile", d.colorProfileDark, d.wrappedValue.colorNames) }
    }

    func colorPicker(_ title: String, _ choice: Binding<String?>, _ names: [String]) -> some View {
        // A profile named in the file that is not installed here stays pickable, so opening Settings never drops it.
        let all = names + (choice.wrappedValue.map { c in names.contains { ColorRule.same($0, c) } ? [] : [c] } ?? [])
        // The file's name may differ from the listed one in case: the matching listed name is the one shown as picked.
        let shown = Binding<String?>(
            get: { choice.wrappedValue.map { c in names.first { ColorRule.same($0, c) } ?? c } },
            set: { choice.wrappedValue = $0 })
        return Picker(selection: shown) {
            Text("Don't change").tag(String?.none)
            ForEach(all, id: \.self) { n in Text(names.contains(n) ? n : n + " (not installed)").tag(String?.some(n)) }
        } label: { Row(title, "paintpalette") }
    }

    var brightnessPane: some View {
        Form {
            if monitors.isEmpty {
                Section {
                    Label("No external monitor connected. Plug one in to set its levels.", systemImage: "display.trianglebadge.exclamationmark")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach($monitors) { $d in
                Section {
                    TextField("Name", text: $d.label)
                    level("Day", "sun.max", $d.day)
                    level("Blind closed", "blinds.horizontal.closed", $d.blindDown)
                    level("Night", "moon", $d.night)
                    if showsNightLights {
                        LabeledContent {
                            HStack(spacing: 6) {
                                TextField("Lights on", text: $d.nightLights, prompt: Text("Not set"))
                                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                                    .help(Self.nightLightsHelp)
                                Text("%").foregroundStyle(.secondary).frame(width: 16, alignment: .leading)
                            }
                        } label: { Row("Lights on", "lightbulb") }
                        Text(Self.nightLightsHelp).font(.caption).foregroundStyle(.secondary)
                    }
                    if d.softwareApplies {
                        Toggle(isOn: $d.softwareDim) { Row("Software brightness", "sun.min") }
                            .help(Self.softwareDimHelp)
                    }
                    do {
                        DisclosureGroup("More", isExpanded: moreBinding(d.id)) {
                            if d.contrastApplies {
                                LabeledContent {
                                    HStack(spacing: 6) {
                                        TextField("Contrast", text: $d.contrast, prompt: Text("Not set"))
                                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                                            .help(Self.contrastHelp)
                                        Text("%").foregroundStyle(.secondary).frame(width: 16, alignment: .leading)
                                    }
                                } label: { Row("Contrast", "circle.lefthalf.filled") }
                                Text("0 to 100; empty leaves it to the monitor").font(.caption).foregroundStyle(.secondary)
                            }
                            if !d.colorNames.isEmpty { colorRows($d) }
                            if d.dimApplies {
                                LabeledContent {
                                    HStack(spacing: 6) {
                                        TextField("Dim below minimum", text: $d.dimBelow, prompt: Text("Off"))
                                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                                            .help(Self.dimBelowHelp)
                                        Text("%").foregroundStyle(.secondary).frame(width: 16, alignment: .leading)
                                    }
                                } label: { Row("Dim below minimum", "light.min") }
                                Text("0 to 90: how far the picture may go darker than the monitor's own lowest level; empty is off").font(.caption).foregroundStyle(.secondary)
                            }
                            if d.warmthOff {
                                Text("Evening warmth is set in config.json for this monitor: it shares an entry with, or has a name that overlaps, another monitor's.").font(.caption).foregroundStyle(.secondary)
                            } else {
                            HStack {
                                Row("Evening warmth", "moon.stars").frame(width: 140, alignment: .leading)
                                Slider(value: Binding(get: { d.warmthPercent },
                                                      set: { let n = Int($0.rounded()); $d.warmth.wrappedValue = n == 0 ? "" : String(n) }), in: 0...100, step: 1)
                                    .accessibilityLabel("Evening warmth").help(Self.warmthHelp)
                                Text(d.warmthPercent == 0 ? "Off" : "\(Int(d.warmthPercent.rounded()))%")
                                    .monospacedDigit().frame(width: 40, alignment: .trailing).foregroundStyle(.secondary)
                            }
                            Text(Self.warmthHelp).font(.caption).foregroundStyle(.secondary)
                            if d.warmthPercent > 0 {
                                Toggle(isOn: $d.warmthNightOnly) { Row("Only after sunset", "sunset") }
                            }
                            }
                        }
                    }
                    if let now = rightNow(d) {
                        LabeledContent("Right now") {
                            Text("\(now)%").font(.title3.weight(.semibold)).monospacedDigit()
                        }
                    }
                } header: {
                    Label(d.name, systemImage: "display")
                } footer: {
                    Text(caption(d)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    var automaticPane: some View {
        Form {
            Section {
                Picker("Brightness follows", selection: $source) {
                    Row("Nothing, sliders only", "slider.horizontal.3").tag("off")
                    Row("The sun", "sun.max").tag("sun")
                    Row("Home Assistant", "ha").tag("homeAssistant")
                }
                .pickerStyle(.inline)
            } footer: {
                Text(sourceHint).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                TextField("Latitude", text: $lat, prompt: Text("51.48"))
                TextField("Longitude", text: $lon, prompt: Text("0.00"))
                HStack {
                    Button(action: locate) { Label(locating ? "Locating…" : "Locate Me", systemImage: "location") }.disabled(locating)
                    Spacer()
                    if let l = coords {
                        Label(String(format: "Sun now %.1f°", solarElevation(latitude: l.0, longitude: l.1, at: Self.now)), systemImage: "sun.horizon")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Location") } footer: {
                Text("City level is enough; Daylit saves two decimals (about 1 km) and computes the sun on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if source != "off", let chart = brightnessChart {
                Section { chart } header: { Text("When the screens brighten") } footer: {
                    Text("Brightness through today. Drag a handle sideways to choose how high the sun must be for full brightness, and how low for the night level.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    DisclosureGroup("Exact values") {
                        ForEach(Tuning.tuningFields.filter { $0.group == "brightness" }) { number($0) }
                    }
                } footer: { tuningFooter(Tuning.tuningFields.filter { $0.group == "brightness" }) }
            }
        }
    }

    var homeAssistantPane: some View {
        Form {
            Section {
                TextField("URL", text: $haURL, prompt: Text("http://homeassistant.local:8123"))
                HStack {
                    Button(action: test) { Label(testing ? "Testing…" : "Test Connection", systemImage: "antenna.radiowaves.left.and.right") }
                        .disabled(testing || haURL.isEmpty)
                    Button { TokenWindow.show(m) } label: { Label("Token…", systemImage: "key") }
                    Spacer()
                }
                Text(tokenStored ? "Token: stored" : "Token: not stored. Use Token… to paste one.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Connection") }
            Section {
                entity("Blind", "blinds.vertical.open", $cover, "cover.office_blind")
                entity("Lights", "lightbulb", $lights, "light.office")
                entity("Automatic switch", "switch.2", $autoSwitch, "input_boolean.daylit_auto")
                entity("Sun", "sun.max", $sun, "sun.sun")
            } header: { Text("Room") } footer: {
                Text("All optional. Entity ids as shown in Home Assistant → Settings → Entities. Per-monitor helpers stay in the config file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                // Read-only: homeAssistant.push is a config-file option and Settings never rewrites it. Refreshed while the window is open.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    Text(pushStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Updates") }
            Section {
                entity("Daylight sensor", "cloud.sun", $daylightSensor, "sensor.solar_power")
                if let s = m.lightStatus { Text(s).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("Clouds") } footer: {
                Text("Optional. Solar panel power, or an outdoor light sensor: on a cloudy day the monitors stay dimmer. Daylit learns what a clear sky reads from the sensor's last 10 days in Home Assistant. Needs a location.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Everything here applies the moment it is changed; nothing waits for Save.
    var generalPane: some View {
        Form {
            Section {
                LabeledContent("Version") {
                    HStack(spacing: 10) {
                        Text(verbatim: UpdateCheck.versionLine(Daylit.appVersion)).textSelection(.enabled)
                        if let page = UpdateCheck.releasePage(Daylit.appVersion), let url = URL(string: page) {
                            Link("Release notes", destination: url)
                        }
                    }
                }
            } header: { Text("About") }
            Section {
                Toggle(isOn: Binding(get: { m.login }, set: { m.setLogin($0) })) {
                    Row("Open at login", "power")
                }
                if m.hasBattery {
                    Toggle(isOn: Binding(get: { m.pauseOnBattery }, set: { m.setPause($0) })) {
                        Row("Pause on battery", "battery.50")
                    }
                }
            } header: { Text("Startup") }
            Section {
                Toggle(isOn: Binding(get: { checkUpdatesOn }, set: { setCheckUpdates($0) })) { Row("Automatically check for updates", "arrow.down.circle") }
                HStack {
                    Button("Check Now") { Task { await m.checkForUpdates(manual: true) }; StatusController.shared?.show() }
                    Spacer()
                }
            } header: { Text("Updates") } footer: {
                Text("Once a day Daylit asks GitHub whether a newer version is out and shows it in the panel. Nothing about you or your setup is sent. Check Now works either way.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Stepper(value: Binding(get: { sleepDelay }, set: { setSleepScreens(delay: $0, wake: sleepWake) }), in: 0...SleepScreensRule.maxDelay) {
                    Row("Wait before sleeping: \(sleepDelay) s", "moon.zzz")
                }
                Toggle(isOn: Binding(get: { sleepWake }, set: { setSleepScreens(delay: sleepDelay, wake: $0) })) {
                    Row("Wake when a keyboard or mouse comes back", "keyboard")
                }
            } header: { Text("Sleep Screens") } footer: {
                Text("Sleep Screens waits this long, so you can switch off a Bluetooth keyboard or mouse first; choose it again, or press its shortcut again, to cancel. If the screens wake within 2 seconds from a mouse move or touch, Daylit puts them back to sleep once. A keyboard or mouse that disconnected while they slept wakes them when it connects again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: Binding(get: { m.iCloudOn }, set: { m.setICloud($0); load() })) {
                    Row("Keep settings in iCloud Drive", "icloud")
                }.disabled(iCloudBlocked != nil && !(m.iCloudOn && ConfigLocation.system.override == nil))   // on but signed out: it can still be turned off
                LabeledContent("config.json") {
                    HStack {
                        Button("Open Config File") { m.openConfig() }
                        Button("Reload Config") { m.reload(); load(); note = "Reloaded config.json." }
                    }
                }
            } header: { Text("Config") } footer: {
                Text(iCloudFooter + " " + Config.displayPath + ". Everything in Settings is saved there; other keys are kept. How often Daylit checks, when it counts as idle and how long hand-set levels survive a restart are under \"tuning\" → \"timing\" in the file. Reload Config reads the file again and replaces what is typed in this window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Settings → Virtual Screens & TV Mode: extra screens (added and removed at once) and the TV mode fields (saved with Save).
    var virtualPane: some View {
        Form {
            VirtualScreensForm(draft: virtualDraft)
            tvSection
        }
    }

    /// Applies "Automatically check for updates" now, writing only that key. The window's own copy of the file is refreshed, so the next Save does not mistake this write for someone else's.
    func setCheckUpdates(_ on: Bool) {
        let p = path
        let now = ConfigLocation.open(at: p)
        if let why = now.blockedReason { error = why + "; nothing was changed"; return }
        if now != opened { error = "config.json changed while this window was open. Reload Config shows the new file."; return }
        // Comments cannot be kept by a rewrite: refuse (the switch stays as it was) and say how to do it by hand.
        if now.data.map(ConfigText.hasComments) == true {
            error = "config.json has comments, which this change would remove. Set \"checkUpdates\" with Open Config File instead, or remove the comments."
            return
        }
        do {
            let out = try ConfigPatch.setCheckUpdates(on, in: now.data)
            try FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
            try out.write(to: p, options: .atomic)
            Log.write("settings: checkUpdates \(on ? "on" : "off")")
            checkUpdatesOn = on
            opened = ConfigLocation.open(at: p)
            error = nil
            m.reload()
        } catch ConfigEditError.invalid(let why) {
            error = why.replacingOccurrences(of: "config.json: ", with: "")
        } catch ConfigEditError.notAnObject {
            error = "config.json is not a JSON object; fix it with Open Config File."
        } catch {
            self.error = "config.json could not be read or saved: \(error.localizedDescription)"
        }
    }

    /// Settings → USB Power's Save: writes only `usbSwitch.devices` and `name` (the block is removed when nothing is ticked), as
    /// setCheckUpdates does for its key, but off the main thread (the file may be in iCloud Drive). Never switches a port. The file is read
    /// again right before the write and the save is refused when it changed since the window read it, so an edit from another Mac is not
    /// overwritten. True when the file was written.
    /// The USB pane's save attempt ended: when the one Save started it, the other pages' edits follow once the USB selection is written.
    func usbSaveDone(_ ok: Bool) {
        guard usbThenSave else { return }
        usbThenSave = false
        if ok { save() }
    }

    func saveUsb(_ devices: [String], _ name: String) async -> Bool {
        let p = path, loaded = opened
        enum Result { case saved(ConfigLocation.Opened, UsbSwitchConfig?), failed(String) }
        let r: Result = await Task.detached(priority: .userInitiated) { () -> Result in
            let now = ConfigLocation.open(at: p)
            if let why = now.blockedReason { return .failed(why + "; nothing was changed") }
            if now != loaded { return .failed("config.json changed while this window was open. Reload Config shows the new file.") }
            if now.data.map(ConfigText.hasComments) == true {
                return .failed("config.json has comments, which this change would remove. Edit \"usbSwitch\" with Open Config File instead, or remove the comments.")
            }
            do {
                let out = try ConfigPatch.setUsbSwitch(devices: devices, name: name, in: now.data)
                try FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Compare again right before the replace: whatever arrived while the edit was made wins and is refused.
                if ConfigLocation.open(at: p) != now { return .failed("config.json changed while it was being saved. Nothing was written; Reload Config shows the new file.") }
                try out.write(to: p, options: .atomic)
                return .saved(ConfigLocation.open(at: p), Config.load(from: p).0.usbSwitch)
            } catch ConfigEditError.invalid(let why) {
                return .failed(why.replacingOccurrences(of: "config.json: ", with: ""))
            } catch ConfigEditError.notAnObject {
                return .failed("config.json is not a JSON object; fix it with Open Config File.")
            } catch {
                return .failed("config.json could not be read or saved: \(error.localizedDescription)")
            }
        }.value
        switch r {
        case .failed(let why): error = why; return false
        case .saved(let o, let c):
            Log.write("settings: usbSwitch \(devices.isEmpty ? "removed" : "saved \(devices.count) device\(devices.count == 1 ? "" : "s")")")
            opened = o; usbConfig = c; error = nil
            m.reload()
            return true
        }
    }

    /// The screens the Turn Off shortcut can be pointed at: the connected monitors that may be turned off, and the ones Daylit holds
    /// off now (they are still connected). `value` is what config.json keeps (TurnOffTarget.value).
    var turnOffChoices: [(value: String, label: String)] {
        let power = ScreenOff.shared
        let live = m.mons.filter { power.problem($0.uuid) == nil || power.sleepsInstead($0.uuid) }.map { (value: TurnOffTarget.value(match: m.config.monitor(for: $0.name)?.match, name: $0.name), label: $0.label) }
        let held = power.list.entries.map { (value: TurnOffTarget.value(match: m.config.monitor(for: $0.name)?.match, name: $0.name), label: $0.name) }
        var seen = Set<String>()
        return (live + held).filter { seen.insert($0.value.lowercased()).inserted }
    }

    /// Applies the Turn Off shortcut's target now, writing only `turnOffTarget` (the same care as setCheckUpdates). Nil: the screen
    /// with the active window.
    func setTurnOffTarget(_ target: String?) {
        let p = path
        let now = ConfigLocation.open(at: p)
        if let why = now.blockedReason { error = why + "; nothing was changed"; return }
        if now != opened { error = "config.json changed while this window was open. Reload Config shows the new file."; return }
        if now.data.map(ConfigText.hasComments) == true {
            error = "config.json has comments, which this change would remove. Set \"turnOffTarget\" with Open Config File instead, or remove the comments."
            return
        }
        do {
            let out = try ConfigPatch.setTurnOffTarget(target, in: now.data)
            try FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
            try out.write(to: p, options: .atomic)
            Log.write("settings: turnOffTarget \(target == nil ? "cleared" : "set")")
            turnOffTarget = target
            opened = ConfigLocation.open(at: p)
            error = nil
            m.reload()
        } catch ConfigEditError.invalid(let why) {
            error = why.replacingOccurrences(of: "config.json: ", with: "")
        } catch ConfigEditError.notAnObject {
            error = "config.json is not a JSON object; fix it with Open Config File."
        } catch {
            self.error = "config.json could not be read or saved: \(error.localizedDescription)"
        }
    }

    /// Applies the Sleep Screens settings now, writing only the `sleepScreens` block (the same care as setCheckUpdates).
    func setSleepScreens(delay: Int, wake: Bool) {
        let p = path
        let now = ConfigLocation.open(at: p)
        if let why = now.blockedReason { error = why + "; nothing was changed"; return }
        if now != opened { error = "config.json changed while this window was open. Reload Config shows the new file."; return }
        if now.data.map(ConfigText.hasComments) == true {
            error = "config.json has comments, which this change would remove. Set \"sleepScreens\" with Open Config File instead, or remove the comments."
            return
        }
        do {
            let out = try ConfigPatch.setSleepScreens(delay: delay, wakeOnDevices: wake, in: now.data)
            try FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
            try out.write(to: p, options: .atomic)
            Log.write("settings: sleepScreens delay \(SleepScreensRule.delay(Double(delay))) s, wake on devices \(wake ? "on" : "off")")
            sleepDelay = SleepScreensRule.delay(Double(delay)); sleepWake = wake
            opened = ConfigLocation.open(at: p)
            error = nil
            m.reload()
        } catch ConfigEditError.invalid(let why) {
            error = why.replacingOccurrences(of: "config.json: ", with: "")
        } catch ConfigEditError.notAnObject {
            error = "config.json is not a JSON object; fix it with Open Config File."
        } catch {
            self.error = "config.json could not be read or saved: \(error.localizedDescription)"
        }
    }

    static let tvFields: [(key: String, label: String, unit: String, def: String)] = [
        ("width", "Width", "points", "1920"), ("height", "Height", "points", "1080"), ("refresh", "Refresh rate", "Hz", "60"),
        ("dim", "Monitors dim to", "%", "0"), ("grace", "Ends with no viewer after", "s", "90"),
    ]

    /// macOS only: the screen `Daylit --tv on` makes and what it does to the monitors. Saved under "tv".
    var tvSection: some View {
        Section {
            ForEach(Self.tvFields, id: \.key) { f in
                LabeledContent(f.label) {
                    HStack(spacing: 6) {
                        TextField(f.label, text: Binding(get: { tvText[f.key] ?? "" }, set: { tvText[f.key] = $0 }), prompt: Text(f.def))
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                        Text(f.unit).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
                    }
                }
            }
            Toggle(isOn: $tvHiDPI) { Row("HiDPI (twice the pixels)", "rectangle.expand.vertical") }
        } header: { Text("TV mode") } footer: {
            Text("For streaming to a TV (Turn On TV Mode in the gear menu, or Daylit --tv on). Empty fields use the default, shown in grey. Saved with Save; applies the next time TV mode turns on.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The window's changes to the "tv" block: empty removes the key, an untouched box keeps the file's value, anything else is written.
    /// Nil (with `error` set) when a typed value is not allowed.
    func tvEdit() -> TV.Edit? {
        var out = TV.Edit()
        var changes: [String: TV.Change<Double>] = [:]
        for f in Self.tvFields {
            let text = (tvText[f.key] ?? "").trimmingCharacters(in: .whitespaces)
            if text == (tvLoaded[f.key] ?? "") { continue }   // untouched: .keep
            if text.isEmpty { changes[f.key] = .remove; continue }
            guard let v = Double(text.replacingOccurrences(of: ",", with: ".")) else { error = "TV mode \(f.label.lowercased()): \"\(text)\" is not a number."; return nil }
            if let p = TV.problem(f.key, v) { error = p.replacingOccurrences(of: "config.json: ", with: ""); return nil }
            changes[f.key] = .set(v)
        }
        out.width = changes["width"] ?? .keep; out.height = changes["height"] ?? .keep; out.refresh = changes["refresh"] ?? .keep
        out.dim = changes["dim"] ?? .keep; out.grace = changes["grace"] ?? .keep
        if tvHiDPI != (tvHiDPILoaded ?? true) { out.hiDPI = tvHiDPI ? .remove : .set(false) }
        return out
    }

    /// Why the iCloud switch cannot be turned on here. Snapshots: never, so they look the same on every machine.
    var iCloudBlocked: String? { file != nil ? nil : ConfigLocation.system.iCloudBlocked }

    var iCloudFooter: String {
        let about = "The same settings on every Mac signed in to your iCloud. The Home Assistant token stays on each Mac."
        if let why = iCloudBlocked { return m.iCloudOn ? why + " Daylit uses the settings on this Mac until it is back." : why }
        return m.iCloudNote.map { about + " " + $0 } ?? about
    }

    var appearancePane: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { m.lookOn }, set: { m.setLook($0) })) {
                    Row("Light or dark mode from daylight", "circle.lefthalf.filled")
                }.disabled(source == "off")
                if source == "homeAssistant" {
                    Toggle(isOn: $themeRoom) { Row("Count the blind and the room lights", "lightbulb") }
                }
            } footer: {
                Text(source == "off" ? "Needs the sun or Home Assistant (Automatic)." :
                     "Switches as soon as you turn it on. macOS's own Auto appearance follows only sunset; this also knows your blind and lights.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let curve = sunCurve(["theme.lightSunAbove": ("Light", Color.orange, false), "theme.darkSunBelow": ("Dark", Color.indigo, true)]) {
                Section { curve } header: { Text("Today's sun") } footer: {
                    Text("Drag a line: light mode once the sun is above the orange one, dark below the purple one. Times are for today.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                DisclosureGroup("Exact values") {
                    ForEach(Tuning.appearanceFields.filter { themeRoom && source == "homeAssistant" || $0.group != "theme" || ["lightSunAbove", "darkSunBelow"].contains($0.key) }) { number($0) }
                }
            } footer: {
                tuningFooter(Tuning.appearanceFields)
            }
        }
    }

    func tuningFooter(_ fields: [TuningField]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Empty fields use the default, shown in grey. Saved in config.json under \"tuning\".")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Reset to Defaults") {
                for f in fields { tune[f.id] = "" }
                if fields.contains(where: { $0.group == "theme" }) { themeRoom = true }
            }
            .controlSize(.small)
            .disabled(fields.allSatisfy { (tune[$0.id] ?? "").isEmpty } && (themeRoom || !fields.contains { $0.group == "theme" }))
        }
    }

    func number(_ f: TuningField) -> some View {
        LabeledContent(f.label) {
            HStack(spacing: 6) {
                TextField(f.label, text: Binding(get: { tune[f.id] ?? "" }, set: { tune[f.id] = $0 }), prompt: Text(Self.fmt(f.defaultValue)))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                Text(f.unit).foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
            }
        }
    }

    /// The value a tuning field has in the window: what is typed, or its default.
    func value(_ id: String) -> Double {
        Double((tune[id] ?? "").replacingOccurrences(of: ",", with: ".")) ?? Tuning.allFields.first { $0.id == id }?.defaultValue ?? 0
    }

    /// The brightness through today for the monitors being edited, with the elevations being edited; nil without a location.
    var brightnessChart: BrightnessChart? {
        guard let l = coords, !monitors.isEmpty else { return nil }
        var t = m.config.tuned
        var b = t.brightness ?? .init()
        b.sunNight = value("brightness.sunNight"); b.sunDay = value("brightness.sunDay")
        b.lightsBoost = value("brightness.lightsBoost"); b.lightsBoostSunBelow = value("brightness.lightsBoostSunBelow")
        t.brightness = b
        let snapshot = Self.fixedNow != nil
        return BrightnessChart(latitude: l.0, longitude: l.1, now: Self.now,
                               timeZone: snapshot ? TimeZone(identifier: "UTC")! : .current,   // snapshots: the same on every machine
                               monitors: monitors.map { ChartMonitor(id: $0.id, label: $0.label.isEmpty ? $0.name : $0.label, day: $0.day, blindDown: $0.blindDown, night: $0.night,
                                                                    nightLights: nightLightsValue($0)) },
                               hasBlind: source == "homeAssistant" && !cover.trimmingCharacters(in: .whitespaces).isEmpty,
                               tuning: t, live: snapshot ? nil : m.live,
                               set: { id, v in tune[id] = Self.fmt(Self.keepOrder(id, v, value)) })
    }

    /// Today's sun with draggable lines for the given fields; nil without a location.
    func sunCurve(_ lines: KeyValuePairs<String, (String, Color, Bool)>) -> SunCurve? {
        guard let l = coords else { return nil }
        var tz = TimeZone.current
        if Self.fixedNow != nil { tz = TimeZone(identifier: "UTC")! }   // snapshots: the same on every machine
        return SunCurve(latitude: l.0, longitude: l.1, now: Self.now, timeZone: tz,
                        markers: lines.map { SunMarker(id: $0.key, title: $0.value.0, color: $0.value.1, value: value($0.key), below: $0.value.2) },
                        set: { id, v in tune[id] = Self.fmt(Self.keepOrder(id, v, value)) })
    }

    /// A dragged line stops half a degree short of its partner: full day stays above night, light above dark.
    static func keepOrder(_ id: String, _ v0: Double, _ value: (String) -> Double) -> Double {
        let v = min(max(v0, -18), id == "brightness.sunNight" ? 30 : 60)   // the ranges tuning accepts
        switch id {
        case "brightness.sunDay": return max(v, value("brightness.sunNight") + 0.5)
        case "brightness.sunNight": return min(v, value("brightness.sunDay") - 0.5)
        case "theme.lightSunAbove": return max(v, value("theme.darkSunBelow"))
        case "theme.darkSunBelow": return min(v, value("theme.lightSunAbove"))
        default: return v
        }
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(v) }   // a huge or non-finite value is shown as it is, never converted (Int(1e30) traps)

    func entity(_ title: String, _ icon: String, _ v: Binding<String>, _ example: String) -> some View {
        TextField(text: v, prompt: Text("e.g. " + example)) { Row(title, icon) }
    }

    var sourceHint: String {
        switch source {
        case "sun": return "Brighter by day, dimmer at night, from your location."
        case "homeAssistant": return "The sun, a blind and the room lights from Home Assistant. With a location, the sun takes over when Home Assistant is down."
        default: return "Sliders and keyboard shortcuts only."
        }
    }

    func level(_ title: String, _ icon: String, _ v: Binding<Double>) -> some View {
        HStack {
            Row(title, icon).frame(width: 140, alignment: .leading)
            Slider(value: v, in: 0...100).accessibilityLabel(title)
            Text("\(Int(v.wrappedValue.rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing).foregroundStyle(.secondary)
        }
    }

    var coords: (Double, Double)? {
        guard let a = Double(lat.replacingOccurrences(of: ",", with: ".")), let b = Double(lon.replacingOccurrences(of: ",", with: ".")),
              (-90...90).contains(a), (-180...180).contains(b) else { return nil }
        return (a, b)
    }

    /// The live reading the preview uses: none in snapshots, and none before the first tick.
    var previewLive: LiveInputs? { Self.fixedNow == nil ? m.live : nil }

    /// What the levels give right now, as the app would set them: with the typed Lights on level, and the blind and
    /// room lights as the last tick saw them (blind open and lights off before a first tick). Nothing is set.
    func rightNow(_ d: MonitorDraft) -> Int? {
        guard let l = coords else { return nil }
        let live = previewLive
        let lit = live?.lightsUsed[d.id] ?? live?.lights ?? false
        return target(day: d.day, blindDown: d.blindDown, night: d.night,
                      elev: solarElevation(latitude: l.0, longitude: l.1, at: Self.now), pos: live?.pos ?? 100, lights: lit, tuning: m.config.tuned,
                      light: Self.fixedNow == nil ? m.lightNow ?? 1 : 1, nightLights: nightLightsValue(d))   // with today's clouds; snapshots stay clear
    }

    /// The "Lights on" row shows only with a lights entity: without one the lights count as off.
    var showsNightLights: Bool { source == "homeAssistant" && !lights.trimmingCharacters(in: .whitespaces).isEmpty }
    /// The typed "Lights on" level, while its row shows; nil when empty or not a level.
    func nightLightsValue(_ d: MonitorDraft) -> Double? {
        guard showsNightLights else { return nil }
        // An untouched box keeps the file's value (a decimal stays a decimal), as save does.
        if d.nightLights == d.nightLightsLoaded { return Double(d.nightLights.replacingOccurrences(of: ",", with: ".")) }
        return ContrastRule.parseField(d.nightLights).value.map(Double.init)
    }
    static let nightLightsHelp = "After sunset with the room lights on. Empty keeps Night plus the room-lights boost."

    static let warmthHelp = "How much warmer (less blue) the picture gets in the evening, following the sun. Far left is off. Off in HDR. Use this or the system's Night Shift for this monitor, not both."
    static let dimBelowHelp = "How far the picture may go darker than the monitor's own lowest level, 0 to 90. 60 lets it fall to 40% of that light. Empty is off."

    static let softwareDimHelp = "This monitor has no brightness control Daylit can use. Dim the picture itself instead: 100 is the full picture, 0 keeps 10% of its light. Off while the display is in HDR."

    static let contrastHelp = "Set when the monitor is detected. Empty leaves it to the monitor."
    static let colorHelp = "A color profile is set when you save and at each switch between light and dark mode; one you pick yourself stays until the next switch."

    func moreBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { moreOpen.contains(id) }, set: { if $0 { moreOpen.insert(id) } else { moreOpen.remove(id) } })
    }

    func caption(_ d: MonitorDraft) -> String {
        var s = coords == nil ? "Set a location to see the level right now."
            : previewLive == nil ? "Right now is a preview with the blind open; nothing changes until you save."
            : "Right now is a preview with the blind and lights as they are now; nothing changes until you save."
        if d.haLevels { s += " Home Assistant helpers set these levels; these apply only when it cannot be reached." }
        if d.colorShared { s += " Another monitor with the same name uses the same entry in config.json, so color choices are saved for the first one only." }
        return s
    }

    func load() {
        opened = ConfigLocation.open(at: path)
        let (c, _) = Config.load(from: path)
        tokenStored = Self.fixedTokenStored ?? HAClient.tokenStored(c.homeAssistant?.tokenName ?? "daylit-home-assistant")
        let (src, _) = c.resolvedSource()
        source = c.source ?? (src == .homeAssistant ? "homeAssistant" : src == .sun ? "sun" : "off")
        if let l = c.location { lat = String(format: "%.2f", l.latitude); lon = String(format: "%.2f", l.longitude) } else { lat = ""; lon = "" }
        let h = c.homeAssistant
        haURL = h?.url ?? ""; haURLLoaded = haURL; tokenNameLoaded = h?.tokenName; autoSwitch = h?.autoSwitch ?? ""; sun = h?.sun ?? ""; cover = h?.cover ?? ""; lights = h?.lights ?? ""; daylightSensor = h?.light ?? ""
        checkUpdatesOn = c.checkUpdates ?? true
        usbConfig = c.usbSwitch
        sleepDelay = c.sleepDelay; sleepWake = c.wakeOnDevices
        turnOffTarget = c.turnOffTarget.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        tune = (c.tuning?.setValues ?? [:]).mapValues(Self.fmt)
        themeRoom = c.tuning?.theme?.room ?? true
        let tvNumbers: [String: Double?] = ["width": c.tv?.width, "height": c.tv?.height, "refresh": c.tv?.refresh, "dim": c.tv?.dim, "grace": c.tv?.grace]
        tvLoaded = tvNumbers.compactMapValues { $0 }.mapValues { abs($0) < 1e9 ? Self.fmt($0) : String($0) }   // fmt traps on a huge value
        tvText = tvLoaded
        tvHiDPILoaded = c.tv?.hiDPI; tvHiDPI = c.tv?.hiDPI ?? true
        var entryKeys = Set<String>()   // the config entry each monitor saves into (ConfigPatch gives it to the first one only)
        let matches = c.monitors?.map(\.match) ?? []
        monitors = m.mons.map { mon in
            let cfg = c.monitor(for: mon.name)
            let entry = MonitorMatch.best(name: mon.name, matches: matches).map { "entry \($0)" } ?? "new " + CLI.suggestMatch(mon.name).lowercased()
            let shared = !entryKeys.insert(entry).inserted
            // Another connected monitor with no entry yet whose name contains this one's match (or the other way round) could take
            // the same entry when Save creates them: the warmth box would then change the wrong monitor or nothing, so it is not
            // offered (set `warmth` in config.json for such monitors).
            let overlaps = MonitorMatch.best(name: mon.name, matches: matches) == nil && m.mons.contains { o in
                o.uuid != mon.uuid && o.name.lowercased() != mon.name.lowercased() && MonitorMatch.best(name: o.name, matches: matches) == nil
                    && (mon.name.range(of: CLI.suggestMatch(o.name), options: .caseInsensitive) != nil || o.name.range(of: CLI.suggestMatch(mon.name), options: .caseInsensitive) != nil)
            }
            let ha = cfg?.homeAssistant
            return MonitorDraft(id: mon.uuid, name: mon.name, label: cfg?.label ?? mon.name,
                                day: cfg?.day ?? 70, blindDown: cfg?.blindDown ?? 40, night: cfg?.night ?? 20,
                                haLevels: ha?.day != nil || ha?.blindDown != nil || ha?.night != nil || ha?.nightLights != nil,
                                contrastApplies: mon.control == .ddc, contrast: cfg?.contrast.map { Self.fmt($0) } ?? "",
                                contrastLoaded: cfg?.contrast.map { Self.fmt($0) } ?? "",
                                nightLights: cfg?.nightLights.map { Self.fmt($0) } ?? "",
                                nightLightsLoaded: cfg?.nightLights.map { Self.fmt($0) } ?? "",
                                dimApplies: mon.control == .native || mon.control == .ddc, dimBelow: cfg?.dimBelow.map { Self.fmt($0) } ?? "",
                                dimBelowLoaded: cfg?.dimBelow.map { Self.fmt($0) } ?? "",
                                softwareApplies: mon.softwareCapable || mon.control == .software,
                                softwareDim: cfg?.softwareDim == true, softwareDimLoaded: cfg?.softwareDim == true,
                                warmth: cfg?.warmth.map { Self.fmt($0) } ?? "", warmthLoaded: cfg?.warmth.map { Self.fmt($0) } ?? "",
                                warmthNightOnly: cfg?.warmthNightOnly == true, warmthNightOnlyLoaded: cfg?.warmthNightOnly == true,
                                colorNames: shared ? [] : ColorProfiles.fixedNames ?? [], colorProfile: cfg?.colorProfile, colorProfileDark: cfg?.colorProfileDark,
                                colorByAppearance: cfg?.colorByAppearance ?? false, colorShared: shared, warmthOff: shared || overlaps, colorPreset: cfg?.colorPreset, colorPresetDark: cfg?.colorPresetDark)
        }
        moreOpen = Set(monitors.filter(\.moreHasValue).map(\.id))
        if ColorProfiles.fixedNames == nil { loadColorNames() }
        error = opened.blockedReason   // an evicted or unreadable file shows defaults here; save() refuses until it reads
        note = opened.data.map(ConfigText.hasComments) == true ? "Saving removes the comments in config.json." : nil
        loadedSignature = draftSignature
    }

    /// Fills the profile pickers once the installed profiles are read: one scan for every monitor, off the main thread
    /// (it opens each profile file). Until then the pickers are not shown and the file's color keys are kept.
    func loadColorNames() {
        let ids = monitors.map(\.id)
        Task { @MainActor in
            let installed: [ColorProfiles.Option]
            if let known = ColorProfiles.cached() { installed = known } else {
                installed = await Task.detached(priority: .userInitiated) { ColorProfiles.installed() }.value
            }
            guard monitors.map(\.id) == ids else { return }   // the window was reloaded meanwhile
            for i in monitors.indices where !monitors[i].colorShared {
                monitors[i].colorNames = ColorProfiles.names(for: monitors[i].id, installed: installed)
            }
        }
    }

    func edit() -> SettingsEdit? {
        let blank = lat.trimmingCharacters(in: .whitespaces).isEmpty && lon.trimmingCharacters(in: .whitespaces).isEmpty
        if !blank && coords == nil { error = "Latitude is −90 to 90 and longitude −180 to 180, like 51.48 and 0.00."; return nil }
        if source == "sun" && coords == nil { error = "The sun needs a location: type it or use Locate Me."; return nil }
        if source == "homeAssistant" && haURL.trimmingCharacters(in: .whitespaces).isEmpty { error = "Home Assistant needs its URL."; return nil }
        var values: [String: Double] = [:]
        for f in Tuning.allFields {
            let text = (tune[f.id] ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            if text.isEmpty { continue }
            guard let v = Double(text) else { error = "\(f.label) \(f.unit): \"\(text)\" is not a number."; return nil }
            values[f.id] = v
        }
        guard let tv = tvEdit() else { return nil }
        var mons: [SettingsEdit.Monitor] = []
        for d in monitors {
            var me = SettingsEdit.Monitor(name: d.name, suggestedMatch: CLI.suggestMatch(d.name), label: d.label,
                                         day: Int(d.day.rounded()), blindDown: Int(d.blindDown.rounded()), night: Int(d.night.rounded()))
            if d.contrastApplies {
                let (ok, v, keep) = ContrastRule.parseField(d.contrast, unchangedFrom: d.contrastLoaded)
                if !ok { error = "Contrast for \(d.label) is 0 to 100, or empty to leave it unset."; return nil }
                me.contrastEditable = !keep; me.contrast = v
            }
            if d.dimApplies {
                let (ok, v, keep) = DimBelow.parseField(d.dimBelow, unchangedFrom: d.dimBelowLoaded)
                if !ok { error = "Dim below minimum for \(d.label) is 0 to \(Int(DimBelow.maxDim)), or empty for off."; return nil }
                me.dimBelowEditable = !keep; me.dimBelow = v
            }
            if !d.warmthOff {   // no warmth controls shown, so no edit to save
                let (ok, v, keep) = ContrastRule.parseField(d.warmth, unchangedFrom: d.warmthLoaded)
                if !ok { error = "Evening warmth for \(d.label) is 0 to 100, or empty for off."; return nil }
                me.warmthEditable = !keep; me.warmth = v   // an untouched box keeps the file's number, a decimal included
                me.warmthNightOnlyEditable = d.warmthNightOnly != d.warmthNightOnlyLoaded; me.warmthNightOnly = d.warmthNightOnly
            }
            if d.softwareApplies { me.softwareDimEditable = d.softwareDim != d.softwareDimLoaded; me.softwareDim = d.softwareDim }
            if showsNightLights {
                // The same rule as contrast: 0 to 100, or empty for none.
                let (ok, v, keep) = ContrastRule.parseField(d.nightLights, unchangedFrom: d.nightLightsLoaded)
                if !ok { error = "Lights on for \(d.label) is 0 to 100, or empty to keep Night plus the room-lights boost."; return nil }
                me.nightLightsEditable = !keep; me.nightLights = v
            }
            me.colorEditable = !d.colorNames.isEmpty
            me.colorProfile = d.colorProfile; me.colorProfileDark = d.colorProfileDark; me.colorByAppearance = d.colorByAppearance
            me.colorPreset = d.colorPreset; me.colorPresetDark = d.colorPresetDark
            mons.append(me)
        }
        var e = SettingsEdit(source: source, latitude: coords?.0, longitude: coords?.1,
                            monitors: mons,
                            haURL: haURL, autoSwitch: autoSwitch, sun: sun, cover: cover, lights: lights)
        e.light = daylightSensor
        e.tuning = values
        e.themeRoom = themeRoom
        e.tv = tv
        return e
    }

    func save() {
        guard let e = edit() else { return }
        let p = path
        let now = ConfigLocation.open(at: p)
        if let why = now.blockedReason {
            opened = now   // when the file arrives, the next Save reloads the window first
            error = why + "; nothing was saved"
            return
        }
        if now != opened {
            load()
            error = "config.json changed while this window was open. It now shows the new file; check it and save again."
            return
        }
        do {
            let out = try ConfigPatch.apply(e, to: now.data)
            try FileManager.default.createDirectory(at: p.deletingLastPathComponent(), withIntermediateDirectories: true)
            try out.write(to: p, options: .atomic)
            Log.write("settings: saved config.json (source=\(e.source))")
            if urlEdited {
                // The URL typed here, not what the file holds by the time it reloads (the token name stays as approved before).
                TokenGate.trustURLEdit(TokenDestination(url: haURL, tokenName: tokenNameLoaded))
            }
            m.reload()
            close()
        } catch ConfigEditError.invalid(let why) {
            error = why.replacingOccurrences(of: "config.json: ", with: "")
        } catch ConfigEditError.notAnObject {
            error = "config.json is not a JSON object; fix it with Open Config File."
        } catch {
            self.error = "config.json could not be read or saved: \(error.localizedDescription)"
        }
    }

    func locate() {
        locating = true; error = nil
        locator.locate { r in
            locating = false
            switch r {
            case .success(let c): lat = String(format: "%.2f", c.latitude); lon = String(format: "%.2f", c.longitude); note = "Location found."
            case .failure(let msg): error = msg
            }
        }
    }

    /// The URL field differs from the file's: typed here, so approved for the token (TokenGate).
    var urlEdited: Bool {
        TokenDestination.normalise(haURL) != TokenDestination.normalise(haURLLoaded) && TokenDestination.normalise(haURL) != nil
    }

    /// Checks the URL and the stored token, then that each entity typed here exists. A URL typed here may get the
    /// token; one that changed underneath waits for Use in the panel, as everywhere else.
    func test() {
        let ids = [cover, lights, autoSwitch, sun, daylightSensor].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let bad = ids.first(where: { !Config.isEntityId($0) }) { error = "\"\(bad)\" is not an entity id like light.office."; return }
        var ha = m.config.homeAssistant ?? HAConfig()
        ha.url = haURL.trimmingCharacters(in: .whitespaces)
        let approved = urlEdited
        if approved, let typed = TokenDestination(url: ha.url, tokenName: tokenNameLoaded) {
            // A URL typed here may get the token, but only the token name already approved on this Mac (as Save
            // remembers it), not one the file changed to underneath.
            ha.tokenName = TokenDestinationRule.afterURLEdit(current: typed, remembered: TokenGate.remembered).tokenName
        }
        let template = ids.isEmpty ? "ok" : ids.map { "{{ '\($0)' if states('\($0)') in ['unknown', 'unavailable'] else '' }}" }.joined(separator: " ")
        testing = true; error = nil; note = nil
        Task { @MainActor in
            let r = await HAClient.call(ha, "/api/template", ["template": template], approved: approved)
            testing = false
            switch r {
            case .success(let d):
                let missing = (String(data: d, encoding: .utf8) ?? "").split(separator: " ").map(String.init).filter { $0 != "ok" }
                if missing.isEmpty { note = "Connected to Home Assistant." }
                else { error = "Connected, but not found or unavailable: " + missing.joined(separator: ", ") }
            case .failure(let f):
                error = HAClient.describe(f, ha) + (HAClient.lastCause.map { " (\($0))" } ?? "")
            }
        }
    }
}

@MainActor enum SettingsWindow {
    static var window: NSWindow?
    /// `pane`: the page to show (the gear menu's Screens… asks for Screens); it also switches a window that is already open.
    static func show(_ model: Daylit, pane: SettingsPane? = nil) {
        StatusController.shared?.close()
        if let w = window {
            if let pane { SettingsNav.shared.request = pane }
            AppMenu.opened(w); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
        }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Daylit Settings"; w.isReleasedWhenClosed = false
        w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden   // the pane's own title sits there
        w.contentViewController = NSHostingController(rootView: SettingsView(m: model, close: { window?.close() }, locator: Locator(), initialPane: pane ?? .brightness))
        w.center(); window = w; AppMenu.opened(w)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            Task { @MainActor in
                window = nil
                PictureWindows.refreshFilters()
            }
        }
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        PictureWindows.refreshFilters()   // the open previews leave this window out too
    }
}
