import AppKit
import DaylitCore
import VirtualDisplay

// MARK: command line (see AGENTS.md)

/// `Daylit --list-monitors` / `--check-config`: JSON on stdout, exit 0 when fine, 1 when something needs fixing.
@MainActor enum CLI {
    static let help = """
        Daylit — monitor brightness from the sun or Home Assistant.
          Daylit                  start the menu-bar app
          Daylit --list-monitors  connected monitors as JSON (use "match" in config.json)
          Daylit --check-config   validate \(Config.path.path)
          Daylit --version        the installed version
          Daylit --tv on|off|status   TV mode for streaming: a 16:9 main screen, monitors mirrored and dimmed
          Daylit --screen add <width>x<height> [--hidpi] [--refresh <Hz>] [--force] | list | remove <number>   extra virtual screens (--force: even with no monitor plugged in)
          Daylit --display list | off <screen> | on <screen> | sleep   manage screen pictures or put all screens to sleep
          Daylit --usb status | off | on   USB Power: switch the USB devices named in config.json → usbSwitch off and on together (needs uhubctl; changes the real devices; warns when a network adapter would go off)
          Daylit --render-snapshots <dir>               UI snapshots for the visual tests
          Daylit --compare-snapshots <baseline> <dir>   compare them; exit 1 on a change
          Daylit --render-chart-frames <dir> [dark]     frames of the brightness chart animation (docs)
          Daylit --help | -h      show this help
        Run it from the app bundle: ~/Applications/Daylit.app/Contents/MacOS/Daylit --list-monitors
        """

    static func run(_ args: [String]) -> Int32? {
        // Launch Services may pass -psn_… or -NSDocumentRevisionsDebugMode; only our flags count.
        guard let cmd = args.first?.lowercased(), ["--list-monitors", "--check-config", "--render-snapshots", "--compare-snapshots", "--render-chart-frames", "--version", "--tv", "--screen", "--display", "--usb", "--help", "-h"].contains(cmd) else { return nil }
        if cmd == "--tv" { return TVClient.run(Array(args.dropFirst())) }   // talks to the running app; needs no app object
        if cmd == "--screen" { return ScreenClient.run(Array(args.dropFirst())) }   // like --tv: talks to the running app
        if cmd == "--display" { return DisplayOffClient.run(Array(args.dropFirst())) }   // like --tv: talks to the running app
        if cmd == "--usb" { return UsbSwitchClient.run(Array(args.dropFirst())) }   // runs uhubctl itself; needs no running app
        if cmd == "--version" { print(UpdateCheck.versionLine(Daylit.appVersion)); return 0 }   // no app object needed
        _ = NSApplication.shared   // NSScreen needs the app object
        switch cmd {
        case "--list-monitors": return emit(listMonitors(), 0)
        case "--check-config": let (j, ok) = checkConfig(); return emit(j, ok ? 0 : 1)
        case "--render-snapshots":
            guard args.count >= 2 else { print(help); return 2 }
            return Snapshots.render(to: URL(fileURLWithPath: args[1]))
        case "--render-chart-frames":
            guard args.count >= 2 else { print(help); return 2 }
            return Snapshots.chartFrames(to: URL(fileURLWithPath: args[1]), dark: args.count > 2 && args[2] == "dark")
        case "--compare-snapshots":
            guard args.count >= 3 else { print(help); return 2 }
            return Snapshots.compare(baseline: URL(fileURLWithPath: args[1]), current: URL(fileURLWithPath: args[2]))
        default: print(help); return 0
        }
    }

    static func emit(_ obj: Any, _ code: Int32) -> Int32 {
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let s = String(data: d, encoding: .utf8) { print(s) }
        return code
    }

    /// A short, stable part of the name: the model ("AW3821DW") rather than the brand.
    static func suggestMatch(_ name: String) -> String {
        name.split(separator: " ").last { t in t.contains(where: \.isNumber) && t.contains(where: \.isLetter) }.map(String.init) ?? name
    }

    static func listMonitors() -> [String: Any] {
        let (cfg, _) = Config.load()
        DDC.configure(cfg.ddcTool)
        var out: [[String: Any]] = []
        for s in NSScreen.screens {
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
            if uuid.isEmpty && !builtIn { continue }   // like the app: everything is keyed by the UUID
            if DLVirtualScreen.isDaylitScreen(id) { continue }   // Daylit's own virtual screens have no brightness
            let entry = cfg.monitor(for: s.localizedName)
            var control = "none", level: Int? = nil
            if builtIn { control = "native (manual slider only; automatic mode leaves it to macOS)"; level = Native.get(id) }
            else {
                let forced = entry?.control
                if forced != "ddc", let v = Native.get(id) { control = "native"; level = v }
                else if forced != "native", DDC.available { control = "ddc"; level = DDC.get(uuid) }
                else if forced == "native" { control = "native" }
                else { control = "none (\(DDC.hint))" }
            }
            var o: [String: Any] = ["name": s.localizedName, "match": suggestMatch(s.localizedName), "uuid": uuid,
                                    "builtIn": builtIn, "control": control, "controllable": !builtIn && level != nil]
            o["brightness"] = level ?? NSNull()
            o["configuredAs"] = entry.map { ($0.label ?? $0.match) as Any } ?? NSNull()
            out.append(o)
        }
        return ["monitors": out]
    }

    static func checkConfig() -> ([String: Any], Bool) {
        let exists = FileManager.default.fileExists(atPath: Config.path.path)
        let (cfg, err) = Config.load()
        let (src, srcErr) = cfg.resolvedSource()
        var problems: [String] = [], notes: [String] = []
        if let err { problems.append(err) }
        if let srcErr { problems.append(srcErr) }
        let (tv, tvProblems) = TV.settings(cfg.tv)
        problems += tvProblems   // each bad key falls back to its default, so this does not drop the source settings
        if let note = DDC.configure(cfg.ddcTool) { notes.append(note) }
        let names = externalScreens().map(\.name)
        var monitors: [[String: Any]] = []
        for (mi, m) in (cfg.monitors ?? []).enumerated() {
            let hit = names.first { MonitorMatch.best(name: $0, matches: (cfg.monitors ?? []).map(\.match)) == mi }
            if m.homeAssistant != nil && src != .homeAssistant {
                problems.append("monitor \"\(m.match)\" has homeAssistant entities but the source is \(src)")
            }
            if let c = m.control, !["native", "ddc", "auto"].contains(c) {
                problems.append("monitor \"\(m.match)\": control must be native, ddc or auto")
            }
            if (m.nightLights != nil || m.homeAssistant?.nightLights != nil) && (src != .homeAssistant || (cfg.homeAssistant?.lights ?? "").isEmpty) {
                notes.append("monitor \"\(m.match)\": nightLights needs homeAssistant.lights; without it the lights count as off")
            }
            if hit == nil { notes.append("monitor \"\(m.match)\" is not connected right now (fine if it is used elsewhere)") }
            monitors.append(["match": m.match, "label": (m.label ?? NSNull()) as Any, "connected": (hit ?? NSNull()) as Any])
        }
        var usb: Any = NSNull()
        if let u = cfg.usbSwitch {
            if let why = UsbSwitch.validate(u) { problems.append(why) }
            else {
                let path = UsbSwitchRun.uhubctl
                if path == nil { notes.append("usbSwitch: " + UsbSwitchRun.missing) }
                usb = ["name": UsbSwitch.displayName(u), "devices": UsbSwitch.deviceIDs(u), "hub": (u.hub ?? NSNull()) as Any,
                       "ports": (UsbSwitch.explicitTarget(u)?.ports ?? []) as Any, "uhubctl": (path ?? NSNull()) as Any] as [String: Any]
            }
        }
        if !exists { notes.append("no config.json: Daylit runs with sliders and brightness keys only") }
        if (cfg.monitors ?? []).contains(where: { $0.control != "native" }) || cfg.monitors == nil, !DDC.available {
            notes.append(DDC.missingNote)
        }
        var result: [String: Any] = ["ok": problems.isEmpty, "path": Config.displayPath, "exists": exists,
                                     "source": "\(src)", "problems": problems, "notes": notes, "monitors": monitors, "usbSwitch": usb,
                                     // TV mode (macOS): the values in use, defaults included
                                     "tv": ["width": tv.mode.width, "height": tv.mode.height, "refresh": tv.mode.refresh, "hiDPI": tv.mode.hiDPI,
                                            "dim": tv.dim, "grace": tv.grace] as [String: Any],
                                     // the numbers in use, defaults included
                                     "tuning": Dictionary(uniqueKeysWithValues: Tuning.allFields.map { f in
                                         (f.id, cfg.tuned.setValues[f.id] ?? f.defaultValue) }).merging(["theme.room": cfg.tuned.room ? 1 : 0]) { a, _ in a }]
        if src == .homeAssistant, let ha = cfg.homeAssistant {
            let name = ha.tokenName ?? "daylit-home-assistant"
            let stored = HAClient.tokenStored(name)   // presence only, never read or printed
            if !stored { notes.append("no Home Assistant token in the keychain as \"\(name)\" (see README; the user adds it)") }
            // Read only: the check never approves or remembers an address.
            let remembered = TokenGate.remembered
            if TokenDestinationRule.decide(current: TokenGate.destination(ha), remembered: remembered, tokenStored: { stored }) == .ask {
                notes.append(remembered == nil
                    ? "no Home Assistant address is approved for this Mac's token yet: nothing is sent until the user chooses Use in the panel"
                    : "homeAssistant.url or tokenName changed since this Mac last used its token: nothing is sent until the user chooses Use in the panel")
            }
            if let u = ha.url, Config.isCleartextToNonLocal(u) {
                notes.append("homeAssistant.url is http:// to a host outside the local network: the token travels unencrypted; use https://")
            }
            result["notes"] = notes
            result["homeAssistant"] = ["url": "[redacted]", "tokenName": name, "tokenStored": stored, "push": PushRule.isOn(ha.push)]
        } else {
            if cfg.homeAssistant?.push == true {
                notes.append("homeAssistant.push is on but the source is \(src): push updates only run with Home Assistant")
                result["notes"] = notes
            }
            result["homeAssistant"] = NSNull()
        }
        return (result, problems.isEmpty)
    }
}
