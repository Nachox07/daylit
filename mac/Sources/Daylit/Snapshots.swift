// UI snapshots for visual regression tests: the panel and the on-screen indicator rendered offscreen
// from fixed, made-up state (no monitors, no Home Assistant), light and dark, at 2x.
//   Daylit --render-snapshots <dir>                 write the PNGs
//   Daylit --compare-snapshots <baseline> <dir>     compare, write diff-*.png, exit 1 on a change
// The baselines live in mac/Tests/Snapshots and are recorded on CI (see CONTRIBUTING.md).
import SwiftUI
import AppKit
import DaylitCore

@MainActor enum Snapshots {
    static let scale: CGFloat = 2

    /// Every scene: a name and the view to render.
    static func scenes(settingsFile: URL, problemFile: URL, noAudioFile: URL) -> [(String, AnyView)] {
        func mon(_ id: CGDirectDisplayID, _ label: String, _ level: Double, manual: Bool = false, control: Control = .native) -> Mon {
            var m = Mon(id: id, uuid: "00000000-0000-0000-0000-00000000000\(id)", name: label, label: label, control: control,
                        day: 70, blindDown: 40, night: 20, ha: nil)
            m.level = level; m.available = true; m.readState = .readable; m.manual = manual
            return m
        }
        func model(_ mons: [Mon], source: Source, detail: String = "", sync: Bool = false) -> Daylit {
            let d = Daylit(preview: ())
            d.mons = mons; d.source = source; d.auto = true; d.detail = detail; d.sync = sync
            d.problem = nil; d.builtIn = nil; d.homebrew = false
            d.login = false; d.iCloudOn = false; d.iCloudNote = nil; d.hasBattery = true; d.onBattery = false; d.lookOn = false; d.pauseOnBattery = true   // not this Mac's own settings
            if sync { d.syncOffsets = SyncOffsets(levels: mons.map { (key: $0.uuid, level: Int($0.level)) }) }
            return d
        }
        // Made-up displays for the Resolution pane: one with sharp modes, one without.
        func dm(_ w: Int, _ h: Int, hi: Bool = false, _ hz: Double = 60) -> DisplayMode {
            DisplayMode(id: Int32(w + h), width: w, height: h, pixelWidth: hi ? w * 2 : w, pixelHeight: hi ? h * 2 : h, refresh: hz)
        }
        let lgModes = [dm(3840, 2160, 60), dm(2560, 1440, 60), dm(1920, 1080, 60), dm(1920, 1080, 30),
                       dm(1920, 1080, hi: true, 60), dm(1600, 900, hi: true, 60), dm(1280, 720, hi: true, 60)]
        let dellModes = [dm(2560, 1440, 75), dm(2560, 1440, 60), dm(1920, 1080, 75), dm(1920, 1080, 60), dm(1600, 900, 60)]
        let screenEntries = [ScreenModes.Entry(id: "uuid-1", displayID: 1, name: "LG 27UP850", modes: lgModes, current: dm(1920, 1080, hi: true, 60)),
                             ScreenModes.Entry(id: "uuid-2", displayID: 2, name: "Dell U2723QE", modes: dellModes, current: dm(2560, 1440, 75))]
        // Made-up layouts: a laptop with two monitors, one of them turned off by Daylit.
        let layoutScreens = [ScreenLayouts.Screen(id: "uuid-0", name: "Built-in Retina Display", builtIn: true, main: true, mirrors: false, off: false, turnOffProblem: .isMain),
                             ScreenLayouts.Screen(id: "uuid-1", name: "LG 27UP850", builtIn: false, main: false, mirrors: false, off: false, turnOffProblem: nil),
                             ScreenLayouts.Screen(id: "uuid-2", name: "Dell U2723QE", builtIn: false, main: false, mirrors: true, off: true, turnOffProblem: .alreadyOff),
                             ScreenLayouts.Screen(id: "uuid-3", name: "Dell S2725QC", builtIn: false, main: false, mirrors: false, off: false, turnOffProblem: nil, pictureOff: true)]
        func layout(_ name: String, _ n: Int) -> DisplayLayout {
            DisplayLayout(name: name, displays: (0..<n).map { LayoutDisplay(uuid: "uuid-\($0)", name: "Screen", x: $0 * 2560, y: 0, main: $0 == 0, mode: dm(2560, 1440, 60)) })
        }
        let savedLayouts = [layout("Desk", 3), layout("Couch", 2)]
        let two = [mon(1, "LG 27UP850", 72), mon(2, "Dell U2723QE", 48)]
        let three = two + [mon(3, "LG 27UK850", 60)]
        let settingsMons = [mon(1, "LG 27UP850", 72), mon(2, "Dell U2723QE", 48, control: .ddc)]   // the Dell over DDC: its contrast box shows
        return [
            ("panel-two", AnyView(Panel(m: model(two, source: .sun, detail: "Sun · 21.7° above the horizon")))),
            ("panel-two-linked", AnyView(Panel(m: model(two, source: .sun, detail: "Sun · 21.7° above the horizon", sync: true)))),
            ("panel-three-linked", AnyView(Panel(m: model(three, source: .sun, detail: "Sun · 21.7° above the horizon", sync: true)))),
            ("panel-three-partial", AnyView(Panel(m: {
                let d = model(three, source: .sun, detail: "Sun · 21.7° above the horizon", sync: true)
                d.syncOffsets.leave(three[2].uuid)
                return d
            }()))),
            ("panel-one-volume", AnyView(Panel(m: {
                var v = mon(1, "Dell S2725QC", 60, control: .ddc); v.volume = 35   // a monitor that answered a volume read
                return model([v], source: .sun, detail: "Sun · 21.7° above the horizon")
            }()))),
            ("panel-one-manual", AnyView(Panel(m: model([mon(1, "LG UltraFine 5K", 60, manual: true)], source: .homeAssistant,
                                                        detail: "Home Assistant · sun 100% · blind 56%")))),
            ("panel-one-suggestion", AnyView(Panel(m: {
                let one = mon(1, "Monitor", 64)
                let d = model([one], source: .homeAssistant, detail: "Home Assistant · sun 100% · blind 35%")
                d.suggestion = Suggestion(monitor: one.uuid, changes: [LevelChange(level: .blindDown, from: 78, to: 61)],
                                          amount: 14, lower: true, samples: 13, days: 5)
                return d
            }()))),
            ("panel-update", AnyView(Panel(m: {
                let d = model(two, source: .sun, detail: "Sun · 21.7° above the horizon")
                d.update = UpdateCheck.Available(version: "1.6.0", url: "https://github.com/Nachox07/daylit/releases/tag/v1.6.0",
                                                 changes: ["Tell the user when a new version is out", "Mac: steadier DDC writes after wake",
                                                           "Windows: Settings remembers its size"])
                d.updateShown = true; d.updateExpanded = true
                return d
            }()))),
            ("panel-token-question", AnyView(Panel(m: {
                let d = model(two, source: .homeAssistant, detail: "Sun · 21.7° above the horizon")
                d.tokenQuestion = "Home Assistant address changed to ha.example.local. Send the token there?"
                return d
            }()))),
            ("panel-empty", AnyView(Panel(m: model([], source: .off)))),
            ("hud", AnyView(HUDView(label: "LG 27UP850", value: 72))),
        ].map { ($0.0, AnyView($0.1.background(PanelBackground(cornerRadius: 16)))) } + [
            ("settings-brightness", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator()))),
            ("settings-brightness-identical", AnyView(SettingsView(m: model([mon(1, "Dell U2723QE", 72), mon(2, "Dell U2723QE", 48)], source: .homeAssistant), close: {}, file: settingsFile, locator: Locator()))),
            ("settings-config-problem", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: problemFile, locator: Locator()))),
            ("settings-automatic", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator(), initialPane: .automatic))),
            ("settings-homeassistant", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator(), initialPane: .homeAssistant))),
            ("settings-appearance", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator(), initialPane: .appearance))),
            ("settings-resolution", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, screens: ScreenModes(preview: screenEntries), locator: Locator(), initialPane: .resolution))),
            ("settings-resolution-keep", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, screens: ScreenModes(preview: screenEntries, waiting: "uuid-1"), locator: Locator(), initialPane: .resolution))),
            ("settings-layouts", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, layoutScreens: ScreenLayouts(preview: layoutScreens, layouts: savedLayouts), locator: Locator(), initialPane: .layouts))),
            ("settings-layouts-keep", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, layoutScreens: ScreenLayouts(preview: layoutScreens, layouts: savedLayouts, waiting: "Desk"), locator: Locator(), initialPane: .layouts))),
            ("settings-screens", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, layoutScreens: ScreenLayouts(preview: layoutScreens, layouts: savedLayouts), windowChoices: [(1, "LG 27UP850"), (2, "Dell U2723QE")], locator: Locator(), initialPane: .screens))),
            ("settings-virtual", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator(), initialPane: .virtual))),
            ("settings-shortcuts", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator(), initialPane: .shortcuts))),
            ("settings-general", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, locator: Locator(), initialPane: .general))),
            ("settings-usb", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, usbFixed: (usbInventory, true, UsbSaveVerdict(reason: "not switching: port 2 of hub 1-1.3 also carries 1111:2222, which is not in usbSwitch.devices", foreign: UsbForeign(hub: "1-1.3", port: 2, id: "1111:2222", name: "Desk Lamp"))), height: 820, locator: Locator(), initialPane: .usb))),
            ("settings-usb-network", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, usbFixed: (usbInventory, true, UsbSaveVerdict(networkAdapters: [UsbNetworkAdapter(name: "Ethernet Adapter", id: "0b95:1790", hub: "1-2.3", port: 4)])), height: 820, locator: Locator(), initialPane: .usb))),
            ("settings-usb-missing", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, usbFixed: (usbInventory, false, .ok), locator: Locator(), initialPane: .usb))),
            ("settings-audio", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: settingsFile, audioFixed: (audioWorld, audioUsb, audioDefaults), height: 900, locator: Locator(), initialPane: .audio))),
            ("settings-audio-empty", AnyView(SettingsView(m: model(settingsMons, source: .homeAssistant), close: {}, file: noAudioFile, audioFixed: (audioWorld, audioUsb, audioDefaults), locator: Locator(), initialPane: .audio))),
        ] + chartScenes()
    }

    /// The brightness chart from fixed state: Greenwich (or 80°N), GMT, levels 90 / 70 / 45, a blind 40% open,
    /// clouds capping daylight at 80% and a hand-set +6, unless a scene says otherwise.
    static func chartScenes() -> [(String, AnyView)] {
        let gmt = TimeZone(identifier: "GMT")!
        let mons = [ChartMonitor(id: "a", label: "LG 27UP850", day: 90, blindDown: 70, night: 45),
                    ChartMonitor(id: "b", label: "Dell U2723QE", day: 80, blindDown: 60, night: 30)]
        let live = LiveInputs(pos: 40, lights: false, light: 0.8, offsets: ["a": (6, 1)])
        func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        // At dusk: the first moment after noon the sun is 1° below the horizon, so the room lights count.
        let june = date("2026-06-19T12:00:00Z")
        let dusk = stride(from: 0.0, to: 12 * 3600, by: 60).map { june.addingTimeInterval($0) }
            .first { solarElevation(latitude: 51.48, longitude: 0, at: $0) < -1 } ?? june
        func chart(_ now: Date, lat: Double = 51.48, blind: Bool = true, live l: LiveInputs = live) -> AnyView {
            AnyView(BrightnessChart(latitude: lat, longitude: 0, now: now, timeZone: gmt, monitors: mons, hasBlind: blind,
                                    tuning: Tuning(), live: l, set: { _, _ in })
                .frame(width: 600).padding(16).background(Color(nsColor: .windowBackgroundColor)))
        }
        return [
            ("curve-today", chart(date("2026-06-19T15:00:00Z"))),
            ("curve-winter", chart(date("2026-12-21T12:00:00Z"))),
            ("curve-parked", chart(date("2026-12-21T12:00:00Z"), lat: 80)),
            ("curve-no-blind", chart(date("2026-06-19T15:00:00Z"), blind: false, live: LiveInputs(pos: nil, light: 0.8, offsets: ["a": (6, 1)]))),
            ("curve-dusk", chart(dusk, live: LiveInputs(pos: 0, lights: true))),
            ("curve-automatic-off", chart(date("2026-06-19T15:00:00Z"), live: LiveInputs(pos: 40, light: 0.8, applying: false, setHelper: true))),
        ]
    }

    /// The docs animation of the brightness chart (docs/setup.md), from the same made-up state as the
    /// chart scenes: the day goes by, the blind closes, clouds come, a hand-set +6, a handle is dragged,
    /// then the seasons turn to midwinter. Writes frame-0000.png…; CONTRIBUTING.md turns them into a GIF.
    static func chartFrames(to dir: URL, dark: Bool) -> Int32 {
        PanelBackground.plain = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let gmt = TimeZone(identifier: "GMT")!
        let mons = [ChartMonitor(id: "a", label: "LG 27UP850", day: 90, blindDown: 70, night: 45)]
        func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        let june = date("2026-06-19T00:00:00Z")
        func ease(_ i: Int, _ n: Int) -> Double { let x = Double(i) / Double(max(n - 1, 1)); return x * x * (3 - 2 * x) }
        struct Frame { var now: Date; var live: LiveInputs; var sunDay = 12.0; var degrees: String? = nil; var hold = 1 }
        var frames: [Frame] = []
        let clear = LiveInputs(pos: 100)
        // 1. The day goes by: 04:30 to 15:00 with the blind open and a clear sky.
        for i in 0..<42 { frames.append(Frame(now: june.addingTimeInterval((4.5 + 10.5 * ease(i, 42)) * 3600), live: clear)) }
        frames[frames.count - 1].hold = 8
        let afternoon = june.addingTimeInterval(15 * 3600)
        // 2. The blind closes to 40%, 3. clouds cap daylight at 60%, 4. a hand-set +6.
        for i in 0..<16 { frames.append(Frame(now: afternoon, live: LiveInputs(pos: 100 - 60 * ease(i, 16)))) }
        frames[frames.count - 1].hold = 8
        for i in 0..<16 { frames.append(Frame(now: afternoon, live: LiveInputs(pos: 40, light: 1 - 0.4 * ease(i, 16)))) }
        frames[frames.count - 1].hold = 8
        frames.append(Frame(now: afternoon, live: LiveInputs(pos: 40, light: 0.6, offsets: ["a": (6, 1)]), hold: 12))
        // 5. Drag the full-brightness handle: a higher sun means a shorter full day; then back.
        let mine = LiveInputs(pos: 40, light: 0.6, offsets: ["a": (6, 1)])
        for i in 0..<18 { frames.append(Frame(now: afternoon, live: mine, sunDay: ((12 + 18 * ease(i, 18)) * 2).rounded() / 2, degrees: "brightness.sunDay")) }
        frames[frames.count - 1].hold = 8
        for i in 0..<18 { frames.append(Frame(now: afternoon, live: mine, sunDay: ((30 - 18 * ease(i, 18)) * 2).rounded() / 2, degrees: "brightness.sunDay")) }
        frames[frames.count - 1].hold = 6
        // 6. The seasons turn: midsummer to midwinter at noon, same settings.
        for i in 0..<30 {
            let d = june.addingTimeInterval(ease(i, 30) * 185 * 86400 + 12 * 3600)
            frames.append(Frame(now: d, live: LiveInputs(pos: 100)))
        }
        frames[frames.count - 1].hold = 24
        var n = 0
        for f in frames {
            var t = Tuning(); var b = Tuning.Brightness(); b.sunDay = f.sunDay; t.brightness = b
            let view = AnyView(BrightnessChart(latitude: 51.48, longitude: 0, now: f.now, timeZone: gmt, monitors: mons, hasBlind: true,
                                               tuning: t, live: f.live, set: { _, _ in }, showDegrees: f.degrees)
                .frame(width: 600).padding(16).background(Color(nsColor: .windowBackgroundColor)))
            guard let png = image(view, dark: dark, name: "chart frame") else { return 1 }
            for _ in 0..<f.hold {
                try? png.write(to: dir.appendingPathComponent(String(format: "frame-%04d.png", n))); n += 1
            }
        }
        print("\(n) frames in \(dir.path)")
        return 0
    }

    /// A made-up config for the settings window scene.
    /// Made-up USB devices for the USB Power pane: a monitor's hub with a webcam and a lamp sharing a port, a microphone, and an
    /// Ethernet adapter on the hub's other half.
    static let usbInventory = UsbInventory(
        hubs: [UsbHub(location: "1-1.3", ports: [UsbPort(number: 2, powered: true, device: "1a40:0101", deviceIsHub: true),
                                                 UsbPort(number: 3, powered: true, device: "0fd9:0070", deviceIsHub: false)]),
               UsbHub(location: "1-2.3", ports: [UsbPort(number: 4, powered: true, device: "0b95:1790", deviceIsHub: false)])],
        seen: [UsbSeen(id: "05e3:0610", location: "1-1.3", isHub: true, name: "Dell U2723QE Hub"),
               UsbSeen(id: "1a40:0101", location: "1-1.3.2", isHub: true, name: "USB 2.0 Hub"),
               UsbSeen(id: "046d:085c", location: "1-1.3.2.4", isHub: false, name: "Webcam"),
               UsbSeen(id: "1111:2222", location: "1-1.3.2.3", isHub: false, name: "Desk Lamp"),
               UsbSeen(id: "0fd9:0070", location: "1-1.3.3", isHub: false, name: "Microphone"),
               UsbSeen(id: "0b95:1790", location: "1-2.3.4", isHub: false, name: "Ethernet Adapter", network: true)])

    /// Made-up audio devices for the Audio pane: the lid is open, a USB mixer's virtual input is listed while its hardware is gone, and
    /// the headphones are not connected.
    static let audioWorld = AudioWorld(
        inputs: [AudioDevice(name: "MacBook Pro Microphone", uid: "builtin-mic", transport: .builtIn),
                 AudioDevice(name: "Studio Mixer Stream", uid: "mixer-stream", transport: .virtual)],
        outputs: [AudioDevice(name: "MacBook Pro Speakers", uid: "builtin-spk", transport: .builtIn),
                  AudioDevice(name: "Studio Display Speakers", uid: "display-spk", transport: .usb)],
        usb: ["05ac:1114", "0fd9:0070"], lidClosed: false, host: "Studio Mac")
    static let audioDefaults: [AudioDirection: String] = [.input: "builtin-mic", .output: "builtin-spk"]
    static let audioUsb = [AudioUsbDevice(id: "0fd9:0070", name: "Microphone"), AudioUsbDevice(id: "05ac:1114", name: "Studio Display"),
                           AudioUsbDevice(id: "046d:085c", name: "Webcam")]

    static func writeSettingsFile(to file: URL, audio: Bool = true) throws {
        let audioBlock = audio ? """
          "audio": { "inputs": [ { "name": "Desk mic", "match": "=Studio Mixer Stream", "when": { "usb": ["1234:5678"] } },
                                 { "match": "=MacBook Pro Microphone" } ],
                     "outputs": [ { "match": "Headphones", "when": { "usbAll": ["0fd9:0070", "05ac:1114"], "lid": "closed" } },
                                  { "match": "=Studio Display Speakers", "when": { "usb": ["05ac:1114"] } },
                                  { "match": "=MacBook Pro Speakers" } ] },

        """ : ""
        try Data("""
        { "source": "homeAssistant", "location": { "latitude": 51.48, "longitude": 0.00 },
          "homeAssistant": { "url": "http://homeassistant.local:8123", "cover": "cover.office_blind", "lights": "light.office" },
          "monitors": [ { "match": "27UP850", "day": 75, "blindDown": 45, "night": 25 },
                        { "match": "U2723QE", "contrast": 60, "colorProfile": "sRGB IEC61966-2.1", "colorProfileDark": "Display P3", "colorByAppearance": true,
                          "homeAssistant": { "day": "input_number.dell_day" } } ],
          "usbSwitch": { "name": "Webcam & Mic", "devices": ["046d:085c", "0fd9:0070"] },
        \(audioBlock)  "tuning": { "brightness": { "sunDay": 15 }, "theme": { "lightSunAbove": 6 } } }
        """.utf8).write(to: file)
    }

    /// A config that parses but fails a check: Settings shows its banner and keeps Save off.
    static func writeProblemFile(to file: URL) throws {
        try Data("""
        { "source": "sun", "location": { "latitude": 51.48, "longitude": 0.00 },
          "monitors": [ { "match": "27UP850", "day": 150, "blindDown": 45, "night": 25 } ] }
        """.utf8).write(to: file)
    }

    static func render(to dir: URL) -> Int32 {
        PanelBackground.plain = true
        SettingsView.fixedTokenStored = true
        SettingsView.fixedAddressApproved = true
        ColorProfiles.fixedNames = ["Adobe RGB (1998)", "Display P3", "sRGB IEC61966-2.1"]   // not what this Mac has installed
        SettingsView.fixedNow = Date(timeIntervalSince1970: 1_781_870_400)   // 2026-06-19 12:00 UTC
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("daylit-snapshots-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        } catch {
            print(error)
            return 1
        }
        defer { try? fm.removeItem(at: scratch) }

        let settingsFile = scratch.appendingPathComponent("settings.json")
        let problemFile = scratch.appendingPathComponent("settings-problem.json")
        let noAudioFile = scratch.appendingPathComponent("settings-no-audio.json")
        do {
            try writeSettingsFile(to: settingsFile)
            try writeSettingsFile(to: noAudioFile, audio: false)
            try writeProblemFile(to: problemFile)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            print(error)
            return 1
        }
        for (name, view) in scenes(settingsFile: settingsFile, problemFile: problemFile, noAudioFile: noAudioFile) {
            for dark in [false, true] {
                let file = dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                guard let png = image(view, dark: dark, name: "\(name)-\(dark ? "dark" : "light")") else { FileHandle.standardError.write(Data("failed: \(file.lastPathComponent)\n".utf8)); return 1 }
                do { try png.write(to: file) } catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); return 1 }
                print(file.lastPathComponent)
            }
        }
        return 0
    }

    static let minSettle = 0.5, maxSettle = 5.0

    static func image(_ view: AnyView, dark: Bool, name: String) -> Data? {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: activeLook(view.environment(\.colorScheme, dark ? .dark : .light)))
        host.appearance = appearance
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = ActiveWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.makeKeyAndOrderFront(nil)
        // The panes fill in from .task / onAppear, which a slow machine may run late: keep drawing until two
        // captures in a row are identical (and the view had at least `minSettle` seconds), up to `maxSettle`.
        func capture(wait: TimeInterval) -> NSBitmapImageRep? {
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
            host.layoutSubtreeIfNeeded()
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            rep.size = size
            appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
            return rep
        }
        let start = Date()
        var previous: Data?
        var settled = false
        var last: NSBitmapImageRep?
        while true {
            guard let r = capture(wait: min(0.2, max(0, maxSettle - Date().timeIntervalSince(start)))), let bytes = r.bitmapData else { return nil }
            last = r
            let pixels = Data(bytes: bytes, count: r.bytesPerRow * r.pixelsHigh)
            let elapsed = Date().timeIntervalSince(start)
            if elapsed >= maxSettle { settled = pixels == previous; break }   // the cap wins over stability seen only after it
            if pixels == previous && elapsed >= minSettle { settled = true; break }
            previous = pixels
        }
        if !settled { FileHandle.standardError.write(Data("warning: \(name) did not settle within \(maxSettle)s; captured anyway\n".utf8)) }
        guard let rep = last else { return nil }
        window.orderOut(nil)
        return rep.representation(using: .png, properties: [:])
    }

    /// SwiftUI controls in their active look (accent colours), as in the open panel.
    static func activeLook(_ v: some View) -> AnyView {
        #if compiler(>=6.0)
        return AnyView(v.environment(\.controlActiveState, .key).environment(\.appearsActive, true))
        #else
        return AnyView(v.environment(\.controlActiveState, .key))
        #endif
    }

    /// Controls draw their accent colours only in the key window; an offscreen one never is.
    final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    // MARK: compare

    /// A pixel counts as changed when any channel moves more than `channel`; the image fails when more
    /// than `ratio` of its pixels changed (anti-aliasing noise stays under both).
    static let channel = 24, ratio = 0.005

    static func compare(baseline: URL, current: URL) -> Int32 {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: current.path)) ?? []).filter { $0.hasSuffix(".png") && !$0.hasPrefix("diff-") }.sorted()
        let base = Set(((try? fm.contentsOfDirectory(atPath: baseline.path)) ?? []).filter { $0.hasSuffix(".png") })
        if base.isEmpty { print("No baselines in \(baseline.path) (record them, see CONTRIBUTING.md)."); return 1 }
        var failed: [String] = []
        for n in names {
            guard base.contains(n) else { failed.append("\(n): new scene, no baseline"); continue }
            guard let a = bitmap(baseline.appendingPathComponent(n)), let b = bitmap(current.appendingPathComponent(n)) else {
                failed.append("\(n): unreadable"); continue
            }
            if a.pixelsWide != b.pixelsWide || a.pixelsHigh != b.pixelsHigh {
                failed.append("\(n): size \(a.pixelsWide)x\(a.pixelsHigh) → \(b.pixelsWide)x\(b.pixelsHigh)"); continue
            }
            let (changed, diff) = difference(a, b)
            let share = Double(changed) / Double(a.pixelsWide * a.pixelsHigh)
            if share > ratio {
                failed.append(String(format: "%@: %.2f%% of pixels changed", n, share * 100))
                try? diff.representation(using: .png, properties: [:])?.write(to: current.appendingPathComponent("diff-" + n))
            }
        }
        for n in base.subtracting(names) { failed.append("\(n): baseline has no current render (scene removed?)") }
        if failed.isEmpty { print("Snapshots match the baselines (\(names.count) images)."); return 0 }
        print("UI snapshots differ from mac/Tests/Snapshots:")
        failed.forEach { print("  " + $0) }
        print("If the change is intended, re-record the baselines: Actions → build → Run workflow → record snapshots, then commit the downloaded images (CONTRIBUTING.md).")
        return 1
    }

    static func bitmap(_ url: URL) -> NSBitmapImageRep? {
        guard let d = try? Data(contentsOf: url), let r = NSBitmapImageRep(data: d) else { return nil }
        // Normalise to 8-bit RGBA so pixels compare byte for byte.
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: r.pixelsWide, pixelsHigh: r.pixelsHigh, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: r.pixelsWide * 4, bitsPerPixel: 32) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        r.draw(in: NSRect(x: 0, y: 0, width: r.pixelsWide, height: r.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    /// Changed pixels in red over a faded copy of the new image.
    static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> (Int, NSBitmapImageRep) {
        let w = a.pixelsWide, h = a.pixelsHigh
        let diff = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32)!
        guard let pa = a.bitmapData, let pb = b.bitmapData, let pd = diff.bitmapData else { return (w * h, diff) }
        var changed = 0
        for i in 0..<(w * h) {
            let o = i * 4
            var moved = false
            for c in 0..<4 where abs(Int(pa[o + c]) - Int(pb[o + c])) > channel { moved = true; break }
            if moved {
                changed += 1
                pd[o] = 255; pd[o + 1] = 0; pd[o + 2] = 0; pd[o + 3] = 255
            } else {
                pd[o] = pb[o] / 4 + 191; pd[o + 1] = pb[o + 1] / 4 + 191; pd[o + 2] = pb[o + 2] / 4 + 191; pd[o + 3] = 255
            }
        }
        return (changed, diff)
    }
}
