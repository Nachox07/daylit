// Settings file: ~/.config/daylit/config.json, or iCloud Drive (ConfigLocation.swift); DAYLIT_CONFIG overrides the path. Every key is
// optional; no file = zero config (detected monitors, sliders and keys, no automatic mode).
import Foundation

public struct HAConfig: Decodable {
    public var url: String?
    public var tokenName: String?       // keychain service holding the long-lived token
    public var autoSwitch: String?      // input_boolean for automatic mode; without it the switch is local
    public var sun: String?             // default sun.sun
    public var cover: String?           // optional blind; its position scales the daytime level
    public var lights: String?          // optional light; on at night = a little brighter
    public var light: String?           // optional outdoor light sensor (solar power W, or lux): a cloudy day dims the monitors
    public var push: Bool?              // Home Assistant says when something changed (Push.swift); on unless false
    /// The token name every reader uses (trimmed, default when blank): the same one TokenDestination approves.
    public var resolvedTokenName: String { TokenDestination.resolveName(tokenName) }
    public static func resolvedTokenName(_ ha: HAConfig?) -> String { TokenDestination.resolveName(ha?.tokenName) }

    public init(url: String? = nil, tokenName: String? = nil, autoSwitch: String? = nil, sun: String? = nil,
                cover: String? = nil, lights: String? = nil, light: String? = nil, push: Bool? = nil) {
        self.url = url; self.tokenName = tokenName; self.autoSwitch = autoSwitch; self.sun = sun; self.cover = cover; self.lights = lights
        self.light = light; self.push = push
    }
}

public struct MonitorHA: Decodable {
    public var sensor: String?          // sensor this app publishes, e.g. sensor.daylit_left_monitor
    public var day: String?             // input_numbers that override the local levels
    public var blindDown: String?
    public var night: String?
    public var set: String?             // input_number: changing it in HA sets this monitor now, even when the Mac is idle
    public var nightLights: String?     // optional input_number: the level after sunset with the room lights on
    public init(sensor: String? = nil, day: String? = nil, blindDown: String? = nil, night: String? = nil, set: String? = nil,
                nightLights: String? = nil) {
        self.sensor = sensor; self.day = day; self.blindDown = blindDown; self.night = night; self.set = set
        self.nightLights = nightLights
    }
}

public struct MonitorConfig: Decodable {
    public var match: String            // part of the display name (case-insensitive)
    public var label: String?
    public var control: String?         // "native", "ddc" or "auto" (default)
    public var day: Double?             // daytime level, blind open (default 70)
    public var blindDown: Double?       // daytime level, blind closed (default 40)
    public var night: Double?           // night level (default 20)
    public var nightLights: Double?     // optional: after sunset with the room lights on (none: night + the lights boost)
    public var contrast: Double?        // fixed contrast 0–100 over DDC (VCP 0x12), set at start and after a display change
    public var colorProfile: String?    // color profile to use (macOS: its name in ColorSync; Windows: its file name); missing = leave it alone
    public var colorProfileDark: String?   // the same in dark mode, with colorByAppearance
    public var colorPreset: Int?        // DDC color preset (VCP 0x14) value; Windows only, ignored on macOS (m1ddc cannot write it)
    public var colorPresetDark: Int?    // the same in dark mode, with colorByAppearance
    public var colorByAppearance: Bool? // true: colorProfile / colorPreset are for light mode and the *Dark ones for dark mode
    public var inputs: [InputConfig?]?  // VCP 0x60 values and names (InputRule): on macOS the only inputs offered
    public var switchTo: WholeNumber?  // the input the input hotkey sends this monitor to
    public var dimBelow: Double?        // 0–90: how far software dimming may go below hardware 0 (DimBelow); missing or 0 = off
    public var softwareDim: Bool?       // true: a monitor with no hardware control is dimmed in software (SoftDim); default off
    public var warmth: Double?          // 0–100: how warm the picture gets in the evening (Warmth); missing or 0 = off
    public var warmthNightOnly: Bool?   // true: warm only once the sun has set (Warmth.window); default off
    public var homeAssistant: MonitorHA?
}

public struct Location: Decodable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }
}

/// `sleepScreens` in config.json: how Sleep Screens behaves (SleepScreensRule).
public struct SleepScreensConfig: Decodable {
    public var delay: Double?           // seconds to wait before the screens sleep, 0–60 (default 5)
    public var wakeOnDevices: Bool?     // wake the screens when a keyboard or mouse that went away during the sleep comes back (default true)
}

public struct Config: Decodable {
    public var source: String?
    public var location: Location?
    public var pauseOnBattery: Bool?    // default for the panel switch (true when missing)
    public var ddcTool: String?
    public var builtIn: Bool?           // macOS: show the built-in screen's slider while the lid is open (default true)
    public var checkUpdates: Bool?      // ask GitHub once a day whether a newer release exists (default true; UpdateCheck)
    public var homeAssistant: HAConfig?
    public var monitors: [MonitorConfig]?
    public var tuning: Tuning?          // the numbers behind the rules (Tuning.swift); missing = the defaults
    public var tuned: Tuning { tuning ?? Tuning() }
    public var tv: TV.Config?           // macOS only: the TV mode screen, dimming and grace (TV.swift); Windows ignores it
    public var usbSwitch: UsbSwitchConfig?   // macOS only: USB devices switched off and on together (UsbSwitch.swift); Windows ignores it
    public var micPriority: [MicPriorityEntry]?   // macOS only: the default input is picked from this list (Mic.swift); missing = Daylit never touches it; Windows ignores it
    public var sleepScreens: SleepScreensConfig?   // the wait before Sleep Screens, and waking on a keyboard or mouse coming back
    public var turnOffTarget: String?   // the screen the Turn Off shortcut acts on, as a monitor's `match`; missing = the screen with the active window (TurnOffTarget)
    public var sleepDelay: Int { SleepScreensRule.delay(sleepScreens?.delay) }
    public var wakeOnDevices: Bool { sleepScreens?.wakeOnDevices ?? true }

    public init(source: String? = nil, location: Location? = nil, pauseOnBattery: Bool? = nil,
                ddcTool: String? = nil, homeAssistant: HAConfig? = nil, monitors: [MonitorConfig]? = nil) {
        self.source = source; self.location = location; self.pauseOnBattery = pauseOnBattery
        self.ddcTool = ddcTool; self.homeAssistant = homeAssistant; self.monitors = monitors
    }

    /// DAYLIT_CONFIG, else iCloud Drive when "Keep settings in iCloud Drive" is on, else ~/.config/daylit (ConfigLocation).
    public static var path: URL {
        ConfigLocation.system.path(useICloud: UserDefaults.standard.bool(forKey: ConfigLocation.defaultsKey))
    }

    /// The path with the home folder shown as ~, for output a user may paste somewhere.
    public static var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = path.path
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }

    /// True when the problem text says the file could not be read as a config at all (not JSON for a config): everything in it is
    /// then missing, which is not the user clearing their choices.
    public static func isUnreadable(_ problem: String?) -> Bool { problem?.hasPrefix("config.json is not valid") == true }

    /// A missing file is fine (all defaults). A broken one is reported, and the app still runs with defaults.
    /// A file that parses but fails validation keeps only the safe parts (monitors and local settings) and
    /// drops the source settings, so a bad entity id or URL is never sent to Home Assistant.
    public static func load(from url: URL = path) -> (Config, String?) {
        guard let d = try? Data(contentsOf: url) else { return (Config(), nil) }
        let (c, err) = parse(d)
        return (c ?? Config(), err)
    }

    /// The config in the file's text, or nil when it is not valid JSON for a config, plus the problem to show.
    public static func parse(_ d: Data) -> (Config?, String?) {
        let c: Config
        do { c = try JSONDecoder().decode(Config.self, from: ConfigText.relaxed(d)) }
        catch { return (nil, "config.json is not valid: \(Self.describe(error))") }
        if let err = c.validate() {
            var safe = Config(pauseOnBattery: c.pauseOnBattery, monitors: c.monitors)   // no ddcTool: it names a program to run
            safe.builtIn = c.builtIn; safe.checkUpdates = c.checkUpdates; safe.tv = c.tv; safe.usbSwitch = c.usbSwitch; safe.micPriority = c.micPriority; safe.sleepScreens = c.sleepScreens; safe.turnOffTarget = c.turnOffTarget
            return (safe, err)
        }
        return (c, nil)
    }

    /// Home Assistant entity ids are pasted into a Jinja template and URL paths, so only the plain
    /// `domain.object_id` form is accepted.
    public static func isEntityId(_ s: String) -> Bool {
        // Checked by hand rather than with a regex: ICU's `$` also matches before a trailing newline.
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(allowed.contains) }
    }

    /// First problem found, or nil.
    public func validate() -> String? {
        if let u = homeAssistant?.url?.trimmingCharacters(in: .whitespaces), !u.isEmpty {   // spaces only: no address, as on Windows
            guard let url = URL(string: u), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
                return "config.json: homeAssistant.url is not an http(s) URL"
            }
        }
        if let l = location, !(-90...90).contains(l.latitude) || !(-180...180).contains(l.longitude) {
            return "config.json: location latitude/longitude out of range"
        }
        if let e = tuning?.validate() { return e }
        var ids: [(String, String?)] = []
        if let h = homeAssistant {
            ids += [("homeAssistant.autoSwitch", h.autoSwitch), ("homeAssistant.sun", h.sun),
                    ("homeAssistant.cover", h.cover), ("homeAssistant.lights", h.lights), ("homeAssistant.light", h.light)]
            // Its clear-sky reference comes from history, which needs the sun's position at each reading.
            if let l = h.light, !l.isEmpty, location == nil { return "config.json: homeAssistant.light needs a location" }
        }
        for m in monitors ?? [] {
            guard let h = m.homeAssistant else { continue }
            let at = "monitor \"\(m.match)\" homeAssistant."
            ids += [(at + "sensor", h.sensor), (at + "day", h.day), (at + "blindDown", h.blindDown),
                    (at + "night", h.night), (at + "set", h.set), (at + "nightLights", h.nightLights)]
        }
        for m in monitors ?? [] {
            for (key, v) in [("day", m.day), ("blindDown", m.blindDown), ("night", m.night)] {
                if let v, !(v.isFinite && (0...100).contains(v)) {
                    return "config.json: monitor \"\(m.match)\" \(key) is 0 to 100"
                }
            }
            if let v = m.nightLights, !(v.isFinite && (0...100).contains(v)) {
                return "config.json: monitor \"\(m.match)\" nightLights is 0 to 100"
            }
            for (key, v) in [("colorPreset", m.colorPreset), ("colorPresetDark", m.colorPresetDark)] {
                if let v, !ColorRule.validPreset(v) { return "config.json: monitor \"\(m.match)\" \(key) is a whole number 0 to 255" }
            }
            if let v = m.dimBelow, !(v.isFinite && (0...DimBelow.maxDim).contains(v)) {
                return "config.json: monitor \"\(m.match)\" dimBelow is 0 to \(Int(DimBelow.maxDim))"
            }
            if let v = m.warmth, !(v.isFinite && (0...Warmth.maxStrength).contains(v)) {
                return "config.json: monitor \"\(m.match)\" warmth is 0 to \(Int(Warmth.maxStrength))"
            }
        }
        for m in monitors ?? [] {
            if let e = InputRule.validate(inputs: m.inputs, switchTo: m.switchTo.map { $0.value ?? 0 }, match: m.match) { return e }
        }
        for (key, v) in ids { if let v, !Self.isEntityId(v) { return "config.json: \(key) is not an entity id like light.office" } }
        return nil
    }

    /// True when the token would travel unencrypted beyond the local network: http:// to a host that
    /// is not a private IP, a *.local name or a single-label name.
    public static func isCleartextToNonLocal(_ s: String) -> Bool {
        guard let u = URL(string: s), u.scheme?.lowercased() == "http", let host = u.host?.lowercased() else { return false }
        if host == "localhost" || host.hasSuffix(".local") || !host.contains(".") && !host.contains(":") { return false }
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // Only real IP literals count as addresses: "10.1.2.3.example.com" is a name, not 10.1.2.3.
        var v4 = in_addr()
        if inet_pton(AF_INET, h, &v4) == 1 {
            let b = withUnsafeBytes(of: v4.s_addr) { Array($0) }   // network byte order
            let local = b[0] == 10 || b[0] == 127 || (b[0] == 192 && b[1] == 168)
                || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 169 && b[1] == 254)
            return !local
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, h, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            let loopback = b[0..<15].allSatisfy { $0 == 0 } && b[15] == 1
            let uniqueLocal = b[0] & 0xFE == 0xFC                  // fc00::/7
            let linkLocal = b[0] == 0xFE && b[1] & 0xC0 == 0x80   // fe80::/10
            return !(loopback || uniqueLocal || linkLocal)
        }
        return true
    }
    static func describe(_ e: Error) -> String {
        switch e as? DecodingError {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c), .dataCorrupted(let c):
            let at = c.codingPath.map(\.stringValue).joined(separator: ".")
            return (at.isEmpty ? "" : at + ": ") + c.debugDescription
        default: return e.localizedDescription
        }
    }
}

public enum Source { case off, sun, homeAssistant }

/// Which config entry a connected display belongs to: the longest `match` (trimmed, case-insensitive,
/// contained in the display's name) wins, so a "Dell" entry does not take the "Dell AW3821DW" that has its
/// own entry. An empty match never matches; on equal length the first entry wins.
/// An exact entry, `"=LG HDR"`, matches only the display whose whole name is that text (trimmed, case-insensitive), and beats
/// every substring entry for it: use it when one display's name is part of another's. The rule never looks at which displays
/// are connected. Same rule as windows/Config.cs.
public enum MonitorMatch {
    public static func best(name: String, matches: [String]) -> Int? {
        let n = fold(name)
        var best: (index: Int, length: Int)?
        for (i, m) in matches.enumerated() {
            let t = m.trimmingCharacters(in: .whitespacesAndNewlines)
            if let x = exactText(t) {
                if !x.isEmpty, n == fold(x) { return i }   // an exact entry wins; the first of them
                continue
            }
            guard !t.isEmpty, n.contains(fold(t)), t.utf16.count > (best?.length ?? 0) else { continue }
            best = (i, t.utf16.count)
        }
        return best?.index
    }

    /// A name as compared: trimmed, in canonical composed form (NFC), each character in lower case by its one-to-one mapping.
    /// Windows does the same (`MonitorMatch.Fold`), so "Büro TV" and "BÜRO TV" are one name on both, however they were typed.
    public static func fold(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping.unicodeScalars {
            let m = u.properties.lowercaseMapping.unicodeScalars
            if m.count == 1 { out.append(m.first!) } else { out.append(u) }
        }
        return String(out).precomposedStringWithCanonicalMapping
    }

    /// The name an exact entry stands for (`=LG HDR` gives `LG HDR`, may be empty), or nil for an ordinary substring entry.
    static func exactText(_ trimmedMatch: String) -> String? {
        trimmedMatch.hasPrefix("=") ? String(trimmedMatch.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// For `--check-config`: an entry whose match is part of several connected displays' different names takes all of them, which is
    /// rarely meant. Names the displays and the exact form that pins an entry to one of them. Read-only; nothing else uses the names.
    public static func notes(names: [String], matches: [String]) -> [String] {
        var users: [Int: [String]] = [:], seen = Set<String>()
        for n in names where seen.insert(n.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).inserted {
            if let b = best(name: n, matches: matches), exactText(matches[b].trimmingCharacters(in: .whitespacesAndNewlines)) == nil { users[b, default: []].append(n) }
        }
        return users.keys.sorted().compactMap { i in
            guard let u = users[i], u.count > 1 else { return nil }
            let t = matches[i].trimmingCharacters(in: .whitespacesAndNewlines)
            let list = u.map { "\"\($0)\"" }.joined(separator: ", ")
            if let own = u.first(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(t) == .orderedSame }) {
                return "config entry \"\(t)\" fits several connected monitors (\(list)); use \"match\": \"=\(own)\" for the \(own) monitor"
            }
            return "config entry \"\(t)\" fits several connected monitors (\(list)); use \"match\": \"=<full name>\" to pin it to one"
        }
    }

    /// A short, stable part of a monitor's name: the model ("AW3821DW") rather than the brand.
    public static func suggest(_ name: String) -> String {
        name.split(separator: " ").last { t in t.contains(where: \.isNumber) && t.contains(where: \.isLetter) }.map(String.init) ?? name
    }

    /// Connected monitors that save into the same config entry (the one that matches them, or the one Save would create for
    /// the same suggested match), as lists of positions in `names`, in the order each entry is first seen. Settings shows one
    /// card for each, so no card is a copy whose edits are dropped.
    public static func groups(names: [String], matches: [String]) -> [[Int]] {
        var keys: [String] = [], members: [String: [Int]] = [:]
        for (i, n) in names.enumerated() {
            let key = entryKey(name: n, matches: matches)
            if members[key] == nil { keys.append(key) }
            members[key, default: []].append(i)
        }
        return keys.compactMap { members[$0] }
    }

    /// What a connected monitor saves into: its config entry (named by its match, not its position, so it does not move when the file
    /// is edited), or the entry Save would create for it. Stable while a monitor is plugged in and out.
    public static func entryKey(name: String, matches: [String]) -> String {
        if let i = best(name: name, matches: matches) { return "entry " + matches[i].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return "new " + suggest(name).lowercased()
    }

    /// The match each card's entry would be created with (one name per card; `existing` the file's matches). It is the model, unless that
    /// would let one new entry take over another display: the entry that matches a display with the longest match wins, so an entry whose
    /// match is also in another display's name, and not shorter than that display's own entry, gets the full name (and the other display's
    /// new entry too, so its own stays the longest).
    public static func newEntryMatches(names: [String], existing: [String]) -> [String] {
        var m = names.map(suggest)
        var full = [Bool](repeating: false, count: names.count)
        let hasEntry = names.map { best(name: $0, matches: existing) != nil }
        func ownLength(_ j: Int) -> Int {   // an exact entry beats any new substring entry, however short its text
            best(name: names[j], matches: existing).map { let t = existing[$0].trimmingCharacters(in: .whitespacesAndNewlines); return exactText(t) != nil ? Int.max : t.utf16.count } ?? m[j].utf16.count
        }
        var changed = true, rounds = 0
        while changed, rounds < names.count + 2 {
            changed = false; rounds += 1
            for i in names.indices where !hasEntry[i] {
                for j in names.indices where j != i && names[j].lowercased() != names[i].lowercased() {
                    guard names[j].range(of: m[i], options: .caseInsensitive) != nil, ownLength(j) <= m[i].utf16.count else { continue }
                    if !hasEntry[j], !full[j] { m[j] = names[j]; full[j] = true; changed = true }
                    else if !full[i] { m[i] = names[i]; full[i] = true; changed = true }
                }
            }
        }
        return m
    }

    /// The title of the card for monitors sharing an entry: "Model ×2" for the same model, the names joined otherwise.
    public static func cardTitle(_ names: [String]) -> String {
        var seen = Set<String>(), unique: [String] = []
        for n in names where seen.insert(n.lowercased()).inserted { unique.append(n) }
        if unique.count == 1 { return names.count > 1 ? "\(unique[0]) ×\(names.count)" : unique[0] }
        return unique.joined(separator: " + ")
    }
}

extension Config {
    /// The entry for a connected display (see MonitorMatch).
    public func monitor(for name: String) -> MonitorConfig? {
        guard let list = monitors, let i = MonitorMatch.best(name: name, matches: list.map(\.match)) else { return nil }
        return list[i]
    }

    /// The source to use, plus a problem to show when the config asks for something it cannot do.
    /// Everything `--check-config` reports as a problem (not a note), for a config parsed with `parseError`.
    /// The app's own `--check-config` and the iCloud switch share this, so they cannot disagree.
    public func problems(parseError: String?) -> [String] {
        var out: [String] = []
        if let parseError { out.append(parseError) }
        let (src, srcErr) = resolvedSource()
        if let srcErr { out.append(srcErr) }
        out += TV.settings(tv).1   // each bad key falls back to its default, so this does not drop the source settings
        for m in monitors ?? [] {
            if m.homeAssistant != nil && src != .homeAssistant {
                out.append("monitor \"\(m.match)\" has homeAssistant entities but the source is \(src)")
            }
            if let c = m.control, !["native", "ddc", "auto"].contains(c) {
                out.append("monitor \"\(m.match)\": control must be native, ddc or auto")
            }
        }
        if let u = usbSwitch, let why = UsbSwitch.validate(u) { out.append(why) }
        if let m = micPriority, let why = MicPriority.validate(m) { out.append(why) }
        return out
    }

    public func resolvedSource() -> (Source, String?) {
        let hasHA = !(homeAssistant?.url ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        let fallback: Source = location != nil ? .sun : .off
        // Case and spaces do not matter, and an empty source picks one as a missing one does (as on Windows).
        switch source?.trimmingCharacters(in: .whitespaces).lowercased() {
        case nil, "": return (hasHA ? .homeAssistant : fallback, nil)
        case "off": return (.off, nil)
        case "sun": return location != nil ? (.sun, nil) : (.off, "Sun mode needs a location (latitude, longitude)")
        case "homeassistant": return hasHA ? (.homeAssistant, nil) : (fallback, "Home Assistant mode needs homeAssistant.url")
        // A source Daylit does not know does nothing rather than guess what was meant.
        default: return (.off, "Unknown source \"\(source ?? "")\" (use off, sun or homeAssistant)")
        }
    }
}
