// Reading config.json the way people write it (comments, trailing commas) and saving the settings
// window's changes into it without losing anything the window does not own.
import Foundation

public enum ConfigText {
    /// True when the file has comments, which saving from the settings window does not keep.
    public static func hasComments(_ d: Data) -> Bool { scan(d).comments }

    /// The JSON with `//` and `/* */` comments and trailing commas removed, so a hand-edited file loads
    /// the same on macOS as on Windows. Text inside strings is left alone.
    public static func relaxed(_ d: Data) -> Data { scan(d).json }

    static func scan(_ d: Data) -> (json: Data, comments: Bool) {
        let s = Array(d)
        var comments = false
        var out: [UInt8] = []; out.reserveCapacity(s.count)
        var i = 0, inString = false
        while i < s.count {
            let c = s[i]
            if inString {
                out.append(c)
                if c == UInt8(ascii: "\\"), i + 1 < s.count { out.append(s[i + 1]); i += 2; continue }
                if c == UInt8(ascii: "\"") { inString = false }
                i += 1; continue
            }
            if c == UInt8(ascii: "\"") { inString = true; out.append(c); i += 1; continue }
            // A comment counts as a space, as in a JSON reader that skips comments: `1/* x */0` stays two
            // numbers (an error), never the 10 that joining them would make.
            if c == UInt8(ascii: "/"), i + 1 < s.count, s[i + 1] == UInt8(ascii: "/") {
                comments = true
                while i < s.count, s[i] != UInt8(ascii: "\n") { i += 1 }
                out.append(UInt8(ascii: " "))
                continue
            }
            if c == UInt8(ascii: "/"), i + 1 < s.count, s[i + 1] == UInt8(ascii: "*") {
                comments = true
                var j = i + 2
                while j + 1 < s.count, !(s[j] == UInt8(ascii: "*") && s[j + 1] == UInt8(ascii: "/")) { j += 1 }
                // Never closed: keep it, so the file fails to load instead of losing whatever follows.
                guard j + 1 < s.count else { out.append(contentsOf: s[i...]); break }
                out.append(UInt8(ascii: " "))
                i = j + 2; continue
            }
            if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                // Drop a comma that only has whitespace between it and this closing bracket.
                var j = out.count - 1
                while j >= 0, [0x20, 0x09, 0x0A, 0x0D].contains(out[j]) { j -= 1 }
                if j >= 0, out[j] == UInt8(ascii: ",") { out.remove(at: j) }
            }
            out.append(c); i += 1
        }
        return (Data(out), comments)
    }
}

/// What the settings window owns. Everything else in the file is kept as it is.
public struct SettingsEdit: Equatable {
    public struct Monitor: Equatable {
        public var name: String              // the connected display's name
        public var suggestedMatch: String    // used only when no config entry matches it yet
        public var label: String
        public var day, blindDown, night: Int
        /// The window shows a contrast box for this monitor (DDC only). When false, `contrast` in the file is kept as it is.
        public var contrastEditable = false
        public var contrast: Int? = nil       // nil = not set: the key is removed
        /// The window shows the "Lights on" box for this monitor (a lights entity is set). When false, `nightLights` in the file is kept.
        public var nightLightsEditable = false
        public var nightLights: Int? = nil    // nil = not set: the key is removed
        /// The window shows the color pickers for this monitor. When false, the `color*` keys in the file are kept as they are.
        public var colorEditable = false
        public var colorProfile: String? = nil, colorProfileDark: String? = nil   // nil = not set: the key is removed
        public var colorPreset: Int? = nil, colorPresetDark: Int? = nil
        public var colorByAppearance = false   // false removes the key (off is the default)
        /// The window shows the "Dim below minimum" box for this monitor. When false, `dimBelow` in the file is kept as it is.
        public var dimBelowEditable = false
        public var dimBelow: Int? = nil       // nil = not set: the key is removed
        /// The window shows the "Software brightness" box (the monitor has no hardware control, HDR off). When false, `softwareDim` in the file is kept.
        public var softwareDimEditable = false
        public var softwareDim = false        // false = the key is removed
        /// The strength box was edited (or is new). When false, `warmth` in the file is kept as it is, a decimal included.
        public var warmthEditable = false
        public var warmth: Int? = nil         // nil = not set: the key is removed, and `warmthNightOnly` with it
        /// The "Only after sunset" switch was changed. When false, `warmthNightOnly` in the file is kept.
        public var warmthNightOnlyEditable = false
        public var warmthNightOnly = false    // false = the key is removed
        public init(name: String, suggestedMatch: String, label: String, day: Int, blindDown: Int, night: Int) {
            self.name = name; self.suggestedMatch = suggestedMatch; self.label = label
            self.day = day; self.blindDown = blindDown; self.night = night
        }
    }
    public var source: String                // "off", "sun" or "homeAssistant"
    public var latitude: Double?, longitude: Double?
    public var monitors: [Monitor]
    public var haURL, autoSwitch, sun, cover, lights: String
    public var light = ""                     // homeAssistant.light: the daylight sensor
    /// The window shows the "Automatically check for updates" switch. When false, `checkUpdates` in the file is kept as it is.
    public var checkUpdatesEditable = false
    /// checkUpdates; nil or true removes the key (on is the default), false is written as false.
    public var checkUpdates: Bool? = nil
    /// Tuning values keyed "group.key"; a known key missing here is removed (back to its default).
    public var tuning: [String: Double] = [:]
    /// tuning.theme.room; nil or true removes the key (true is the default).
    public var themeRoom: Bool? = nil
    /// The window shows the TV mode section (macOS): nil leaves the "tv" block as it is.
    public var tv: TV.Edit? = nil
    public init(source: String, latitude: Double? = nil, longitude: Double? = nil, monitors: [Monitor] = [],
                haURL: String = "", autoSwitch: String = "", sun: String = "", cover: String = "", lights: String = "") {
        self.source = source; self.latitude = latitude; self.longitude = longitude; self.monitors = monitors
        self.haURL = haURL; self.autoSwitch = autoSwitch; self.sun = sun; self.cover = cover; self.lights = lights
    }
}

public enum ConfigEditError: Error, Equatable { case notAnObject, invalid(String) }

public enum ConfigPatch {
    /// The file with the edit applied. Unknown keys, unplugged monitors and per-monitor settings the
    /// window does not show (control, Home Assistant helpers, contrast and nightLights where they have no box) are kept. Comments are not: the file is
    /// written back as plain JSON. Throws when the result would not load.
    public static func apply(_ e: SettingsEdit, to original: Data?) throws -> Data {
        try serialize(try applied(e, to: original))
    }

    /// The edit written as JSON text, checked to load.
    public static func serialize(_ tree: [String: Any]) throws -> Data {
        let root = asTyped(tree) as? [String: Any] ?? tree   // numbers the window did not touch are written as they were typed
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }

    /// The file's JSON with the edit applied, before it is checked or written: the tree `apply` saves, and what a three-way merge compares.
    public static func applied(_ e: SettingsEdit, to original: Data?) throws -> [String: Any] {
        var root = try rootObject(of: original)
        root["source"] = e.source
        if let lat = e.latitude, let lon = e.longitude {
            var loc = root["location"] as? [String: Any] ?? [:]   // keeps any other key in it
            loc["latitude"] = keepOrSetCoordinate(loc["latitude"], lat); loc["longitude"] = keepOrSetCoordinate(loc["longitude"], lon)
            root["location"] = loc
        } else {
            root["location"] = nil
        }

        var ha = root["homeAssistant"] as? [String: Any] ?? [:]
        for (k, v) in [("url", e.haURL), ("autoSwitch", e.autoSwitch), ("sun", e.sun), ("cover", e.cover), ("lights", e.lights), ("light", e.light)] {
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            ha[k] = t.isEmpty ? nil : t
        }
        root["homeAssistant"] = ha.isEmpty ? nil : ha
        if e.checkUpdatesEditable { root["checkUpdates"] = e.checkUpdates == false ? false : nil }

        if let raw = root["monitors"], !(raw is NSNull), !(raw is [[String: Any]]) {
            throw ConfigEditError.invalid("monitors must be a list of objects; fix it with Open Config File")
        }
        var list = root["monitors"] as? [[String: Any]] ?? []
        var claimed = Set<Int>()   // an entry matching two connected monitors takes the first one's levels only
        for m in e.monitors {
            let i = MonitorMatch.best(name: m.name, matches: list.map { $0["match"] as? String ?? "" })
            if let i { if claimed.contains(i) { continue }; claimed.insert(i) }
            var entry = i.map { list[$0] } ?? ["match": m.suggestedMatch]
            let label = m.label.trimmingCharacters(in: .whitespacesAndNewlines)
            entry["label"] = label.isEmpty || label == m.name ? nil : label
            keepOrSetLevel(&entry, "day", m.day); keepOrSetLevel(&entry, "blindDown", m.blindDown); keepOrSetLevel(&entry, "night", m.night)
            if m.contrastEditable {
                if let c = m.contrast { entry["contrast"] = clamp(c) } else { entry["contrast"] = nil }
            }
            if m.nightLightsEditable {
                if let v = m.nightLights { entry["nightLights"] = clamp(v) } else { entry["nightLights"] = nil }
            }
            if m.colorEditable {
                entry["colorProfile"] = m.colorProfile
                entry["colorProfileDark"] = m.colorByAppearance ? m.colorProfileDark : nil   // the dark choice only exists with the switch on
                entry["colorPreset"] = m.colorPreset.map { min(255, max(0, $0)) }
                entry["colorPresetDark"] = m.colorByAppearance ? m.colorPresetDark.map { min(255, max(0, $0)) } : nil
                entry["colorByAppearance"] = m.colorByAppearance ? true : nil   // off is the default
            }
            if m.dimBelowEditable {
                if let v = m.dimBelow { entry["dimBelow"] = min(Int(DimBelow.maxDim), max(0, v)) } else { entry["dimBelow"] = nil }
            }
            if m.softwareDimEditable { entry["softwareDim"] = m.softwareDim ? true : nil }
            if m.warmthEditable {
                if let v = m.warmth { entry["warmth"] = min(Int(Warmth.maxStrength), max(0, v)) } else { entry["warmth"] = nil; entry["warmthNightOnly"] = nil }   // the switch means nothing without a strength
            }
            if m.warmthNightOnlyEditable { entry["warmthNightOnly"] = m.warmthNightOnly && entry["warmth"] != nil ? true : nil }   // off is the default
            // A new entry is claimed too: a second monitor of the same model keeps the first one's levels (as on Windows).
            if let i { list[i] = entry } else { list.append(entry); claimed.insert(list.count - 1) }
        }
        root["monitors"] = list.isEmpty ? nil : list

        var tune = root["tuning"] as? [String: Any] ?? [:]   // unknown keys in it are kept
        for f in Tuning.allFields {
            var group = tune[f.group] as? [String: Any] ?? [:]
            if let v = e.tuning[f.id], v != f.defaultValue { if plain(group[f.key]) != v { group[f.key] = number(v) } } else { group[f.key] = nil }   // untouched: the file's own spelling stays
            tune[f.group] = group.isEmpty ? nil : group
        }
        var theme = tune["theme"] as? [String: Any] ?? [:]
        theme["room"] = e.themeRoom == false ? false : nil
        tune["theme"] = theme.isEmpty ? nil : theme
        root["tuning"] = tune.isEmpty ? nil : tune

        if let t = e.tv, t.changesAnything { try applyTV(t, to: &root) }

        return root
    }

    /// The "tv" block with the window's changes: only the keys it changed, written as typed; unknown keys and
    /// untouched values (a refresh of 59.94 stays 59.94) are kept. A value out of range is refused.
    static func applyTV(_ t: TV.Edit, to root: inout [String: Any]) throws {
        var tv: [String: Any] = [:]
        if let raw = root["tv"], !(raw is NSNull) {
            guard let d = raw as? [String: Any] else { throw ConfigEditError.invalid("tv must be an object; fix it with Open Config File") }
            tv = asTyped(d) as? [String: Any] ?? d
        }
        for (key, change) in t.numbers {
            switch change {
            case .keep: break
            case .remove: tv[key] = nil
            case .set(let v):
                if let p = TV.problem(key, v) { throw ConfigEditError.invalid(p) }
                tv[key] = number(v)
            }
        }
        switch t.hiDPI {
        case .keep: break
        case .remove: tv["hiDPI"] = nil
        case .set(let v): tv["hiDPI"] = v
        }
        root["tv"] = tv.isEmpty ? nil : tv
    }

    /// Two decimals, written as typed: a Double would serialize 51.48 as 51.479999999999997. A half rounds away
    /// from zero from the number as shown (10.125 → 10.13), as on Windows, not from its binary value.
    static func round2(_ v: Double) -> NSDecimalNumber {
        guard v.isFinite, v != 0 else { return 0 }
        let r = NSDecimalNumber(string: "\(v)", locale: Locale(identifier: "en_US_POSIX"))
            .rounding(accordingToBehavior: NSDecimalNumberHandler(roundingMode: .plain, scale: 2, raiseOnExactness: false,
                                                                  raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false))
        return r == NSDecimalNumber.zero ? 0 : r
    }
    /// A whole number as an integer, otherwise as typed (no binary-float tails like 1.5000000001).
    static func number(_ v: Double) -> Any { v == v.rounded() && abs(v) < 1e9 ? Int(v) : NSDecimalNumber(string: String(v)) }
    static func clamp(_ v: Int) -> Int { min(100, max(0, v)) }
}

extension ConfigPatch {
    /// The file's top-level object for a read-modify-write. No file (nil) starts a new one. A file that exists but holds nothing
    /// (empty, or only spaces) is refused: it is more likely a sync or a crash than a config to start over, and writing a fallback
    /// config over it would hide that.
    public static func rootObject(of original: Data?) throws -> [String: Any] {
        guard let d = original else { return [:] }
        if SettingsRule.isBlank(d) { throw ConfigEditError.invalid(SettingsRule.emptyFileProblem) }
        guard let o = try JSONRead.parse(ConfigText.relaxed(d)) as? [String: Any] else { throw ConfigEditError.notAnObject }
        return o
    }

    /// A level the window shows as a whole number: written only when the number differs from the file's, so an untouched 62.75 stays 62.75.
    static func keepOrSetLevel(_ entry: inout [String: Any], _ key: String, _ v: Int) {
        let c = clamp(v)
        if let old = plain(entry[key]), (0...100).contains(old), SettingsRule.percent(old) == c { return }
        entry[key] = c
    }

    /// A latitude or longitude the window shows to two decimals: the file's number is kept when it shows as the same two decimals.
    static func keepOrSetCoordinate(_ old: Any?, _ v: Double) -> Any {
        let new = round2(v)
        if let o = plain(old), o.isFinite, round2(o) == new { return asTyped(old as Any) }
        return new
    }

    /// A JSON number as a Double (not a true or false, which Foundation also reads as numbers).
    static func plain(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) else { return nil }
        return n.doubleValue
    }
}

/// What the settings window decides, apart from drawing it (the same rules, with the same cases, as windows/Config.cs SettingsRule).
public enum SettingsRule {
    public static let emptyFileProblem = "config.json is empty; nothing was written. Restore it, or delete the file to start again"

    /// A file with no content: empty or only spaces and line breaks.
    public static func isBlank(_ d: Data) -> Bool { d.allSatisfy { [0x20, 0x09, 0x0A, 0x0D].contains($0) } }

    /// A level as a whole number from 0 to 100, rounded half away from zero. Never traps: a number that is not finite is 0, and a
    /// huge one is 100 (Int(1e30) would crash).
    public static func percent(_ v: Double) -> Int {
        guard v.isFinite else { return 0 }
        return Int(min(100, max(0, v.rounded())))
    }

    /// The Brightness-follows choice for what the file says: its source, ignoring case and spaces, or what the file resolves to
    /// when it has none or one Daylit does not know.
    public static func sourceTag(_ raw: String?, resolved: String) -> String {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off": return "off"
        case "sun": return "sun"
        case "homeassistant": return "homeAssistant"
        default: return resolved
        }
    }

    public enum CloseAction: String { case close, ask }
    /// Closing the window (Close, the red button, Cmd-W, Alt+F4): with unsaved edits it asks Save, Discard or Keep Editing.
    public static func closeAction(dirty: Bool) -> CloseAction { dirty ? .ask : .close }

    public enum DiskAction: String { case proceed, reload, ask }
    /// What Save, the iCloud switch and Reload Config do about the draft. `replacesDraft`: the action would put the file's values
    /// in the window (Reload Config, the iCloud switch). Edits are never replaced without asking; a window with no edits just
    /// shows the new file.
    public static func diskAction(fileChanged: Bool, dirty: Bool, replacesDraft: Bool) -> DiskAction {
        if replacesDraft { return dirty ? .ask : .reload }
        if !fileChanged { return .proceed }
        return dirty ? .ask : .reload
    }

    /// The banner for a config that did not load cleanly, or nil. `problem` is what Config.load or the file read reported.
    public static func problemBanner(_ problem: String?) -> String? {
        guard var p = problem?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return nil }
        if p.hasPrefix("config.json: ") { p.removeFirst("config.json: ".count) }
        else if p.hasPrefix("config.json ") { p = "the file " + p.dropFirst("config.json ".count) }
        return "config.json has a problem: " + p
    }

    /// Save needs a config that loaded cleanly and a draft that is not waiting on an answer about a changed file.
    public static func canSave(problem: String?, fileConflict: Bool) -> Bool { problem == nil && !fileConflict }
}

extension ConfigPatch {
    /// Every non-integer number as a decimal with the shortest text that reads back the same, so values this
    /// function does not own are written as they were typed.
    static func asTyped(_ v: Any) -> Any {
        if let d = v as? [String: Any] { return d.mapValues(asTyped) }
        if let a = v as? [Any] { return a.map(asTyped) }
        if v is NSDecimalNumber { return v }   // already exact: not through a Double
        if let n = v as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse), "dfDF".contains(String(cString: n.objCType)) {
            let x = n.doubleValue
            if x.isFinite, x != x.rounded() { return NSDecimalNumber(string: "\(x)") }
        }
        return v
    }

    /// The file with some of one monitor's local levels changed (keys "day", "blindDown", "night"; whole
    /// numbers, clamped to 0–100) and everything else kept, as a suggestion's Apply needs. The entry is
    /// found as `apply` finds it (its match is part of `display`, the connected display's name); without one,
    /// an entry with `suggestedMatch` is added. Comments are not kept (check ConfigText.hasComments first).
    /// Throws when the file is not a JSON object or the result would not load.
    public static func setLevels(_ levels: [String: Int], display: String, suggestedMatch: String, in original: Data?) throws -> Data {
        var root = try rootObject(of: original)
        if let raw = root["monitors"], !(raw is NSNull), !(raw is [[String: Any]]) {
            throw ConfigEditError.invalid("monitors must be a list of objects; fix it with Open Config File")
        }
        var list = root["monitors"] as? [[String: Any]] ?? []
        let i = MonitorMatch.best(name: display, matches: list.map { $0["match"] as? String ?? "" })
        var entry = i.map { list[$0] } ?? ["match": suggestedMatch]
        for (k, v) in levels where Level.allCases.contains(where: { $0.key == k }) { entry[k] = clamp(v) }
        if let i { list[i] = entry } else { list.append(entry) }
        root["monitors"] = list
        // Written as typed: a number read back as a Double would come out as 51.479999999999997.
        root = asTyped(root) as? [String: Any] ?? root
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }

    /// The file with only `checkUpdates` changed: on removes the key (on is the default), off writes false. Everything else is
    /// kept; comments are not (the file is written back as plain JSON, as every Settings write does). Throws when the file is
    /// not a JSON object or the result would not load.
    public static func setCheckUpdates(_ on: Bool, in original: Data?) throws -> Data {
        var root = try rootObject(of: original)
        root["checkUpdates"] = on ? nil : false
        root = asTyped(root) as? [String: Any] ?? root
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }

    /// The file with only `turnOffTarget` changed: a name or match is written, nil or blank removes the key (the screen with the
    /// active window is the default). Everything else is kept; comments are not. Throws when the file is not a JSON object or the
    /// result would not load.
    public static func setTurnOffTarget(_ target: String?, in original: Data?) throws -> Data {
        var root = try rootObject(of: original)
        let t = target?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        root["turnOffTarget"] = t.isEmpty ? nil : t
        root = asTyped(root) as? [String: Any] ?? root
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }

    /// The file with only `sleepScreens` changed: the wait is written when it is not 5 s and `wakeOnDevices` when it is off (the
    /// defaults leave no key behind, and an empty block goes). Other keys in the block and everything else are kept; comments
    /// are not. Throws when the file is not a JSON object or the result would not load.
    public static func setSleepScreens(delay: Int, wakeOnDevices: Bool, in original: Data?) throws -> Data {
        var root = try rootObject(of: original)
        var block = root["sleepScreens"] as? [String: Any] ?? [:]
        let wait = SleepScreensRule.delay(Double(delay))
        block["delay"] = wait == SleepScreensRule.defaultDelay ? nil : wait
        block["wakeOnDevices"] = wakeOnDevices ? nil : false
        root["sleepScreens"] = block.isEmpty ? nil : block
        root = asTyped(root) as? [String: Any] ?? root
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }
}

/// A JSON reader that keeps decimals exact: a number with a fraction or exponent becomes an NSDecimalNumber from its own digits, never a
/// Double, so a number the window did not touch is written back as it was (62.7500 reads and writes as 62.75, 12.3456789012345678 as is).
enum JSONRead {
    static func parse(_ d: Data) throws -> Any {
        var p = Parser(s: Array(d))
        p.skip()
        let v = try p.value(0)
        p.skip()
        if p.i != p.s.count { throw p.fail("unexpected text after the value") }
        return v
    }

    struct Parser {
        let s: [UInt8]
        var i = 0
        func fail(_ why: String) -> ConfigEditError { .invalid("config.json is not valid: \(why) at byte \(i)") }
        mutating func skip() { while i < s.count, [0x20, 0x09, 0x0A, 0x0D].contains(s[i]) { i += 1 } }

        mutating func value(_ depth: Int) throws -> Any {
            if depth > 256 { throw fail("nested too deeply") }
            guard i < s.count else { throw fail("unexpected end") }
            switch s[i] {
            case UInt8(ascii: "{"):
                i += 1; skip()
                var o: [String: Any] = [:]
                if i < s.count, s[i] == UInt8(ascii: "}") { i += 1; return o }
                while true {
                    skip()
                    guard i < s.count, s[i] == UInt8(ascii: "\"") else { throw fail("expected a key") }
                    let k = try string()
                    skip()
                    guard i < s.count, s[i] == UInt8(ascii: ":") else { throw fail("expected :") }
                    i += 1; skip()
                    o[k] = try value(depth + 1)
                    skip()
                    guard i < s.count else { throw fail("unexpected end") }
                    if s[i] == UInt8(ascii: ",") { i += 1; continue }
                    if s[i] == UInt8(ascii: "}") { i += 1; return o }
                    throw fail("expected , or }")
                }
            case UInt8(ascii: "["):
                i += 1; skip()
                var a: [Any] = []
                if i < s.count, s[i] == UInt8(ascii: "]") { i += 1; return a }
                while true {
                    skip()
                    a.append(try value(depth + 1))
                    skip()
                    guard i < s.count else { throw fail("unexpected end") }
                    if s[i] == UInt8(ascii: ",") { i += 1; continue }
                    if s[i] == UInt8(ascii: "]") { i += 1; return a }
                    throw fail("expected , or ]")
                }
            case UInt8(ascii: "\""): return try string()
            case UInt8(ascii: "t"): try word("true"); return NSNumber(value: true)
            case UInt8(ascii: "f"): try word("false"); return NSNumber(value: false)
            case UInt8(ascii: "n"): try word("null"); return NSNull()
            default: return try number()
            }
        }

        mutating func word(_ w: String) throws {
            let b = Array(w.utf8)
            guard i + b.count <= s.count, Array(s[i..<i + b.count]) == b else { throw fail("unexpected text") }
            i += b.count
        }

        mutating func number() throws -> Any {
            let start = i
            while i < s.count, "+-0123456789.eE".utf8.contains(s[i]) { i += 1 }
            let tok = String(decoding: s[start..<i], as: UTF8.self)
            guard !tok.isEmpty else { throw fail("unexpected character") }
            if !tok.contains(where: { ".eE".contains($0) }), let n = Int64(tok) { return NSNumber(value: n) }
            let d = NSDecimalNumber(string: tok, locale: Locale(identifier: "en_US_POSIX"))
            guard d != NSDecimalNumber.notANumber else { throw fail("not a number") }
            return d
        }

        mutating func string() throws -> String {
            i += 1   // the opening quote
            var out: [UInt8] = []
            while i < s.count {
                let c = s[i]
                if c == UInt8(ascii: "\"") { i += 1; return String(decoding: out, as: UTF8.self) }
                if c == UInt8(ascii: "\\") {
                    i += 1
                    guard i < s.count else { break }
                    switch s[i] {
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "u"):
                        var unit = try hex4()
                        if (0xD800..<0xDC00).contains(unit), i + 2 < s.count, s[i + 1] == UInt8(ascii: "\\"), s[i + 2] == UInt8(ascii: "u") {
                            i += 2
                            let low = try hex4()
                            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                        }
                        out.append(contentsOf: Array(String(UnicodeScalar(unit) ?? "\u{FFFD}").utf8))
                    default: out.append(s[i])   // " \ / and anything else stand for themselves
                    }
                    i += 1
                } else { out.append(c); i += 1 }
            }
            throw fail("a string is not closed")
        }

        /// Reads the four hex digits after \u; leaves `i` on the last one.
        mutating func hex4() throws -> UInt32 {
            guard i + 4 < s.count else { throw fail("bad \\u escape") }
            var v: UInt32 = 0
            for k in 1...4 {
                guard let h = Character(UnicodeScalar(s[i + k])).hexDigitValue else { throw fail("bad \\u escape") }
                v = v * 16 + UInt32(h)
            }
            i += 4
            return v
        }
    }
}

/// A three-way merge of the settings window's edits into a config file that changed while the window was open. `base` is the file as the
/// window loaded it (as the form wrote it), `mine` the form as it is now, `theirs` the file now. A value only the user changed is
/// theirs to keep; a value only the file changed is the file's; a value both changed to different things is a conflict, resolved by
/// `preferMine`. Entries of "monitors" are matched by their "match", not by position. Same rule as windows/Config.cs ConfigMerge.
public enum ConfigMerge {
    public struct Conflict: Equatable {
        public var path: [String]
        public var theirs: String?   // the file's value as JSON text; nil: removed
        public var mine: String?
        public var label: String { path.joined(separator: " ") }
        /// What to tell the user: "monitors U2720Q night changed on disk to 35; yours is 20".
        public var text: String { "\(label) changed on disk to \(theirs ?? "removed"); yours is \(mine ?? "removed")" }
    }

    public static func merge(base: [String: Any], mine: [String: Any], theirs: [String: Any], preferMine: Bool) -> (merged: [String: Any], conflicts: [Conflict]) {
        var conflicts: [Conflict] = []
        let r = node(base, mine, theirs, [], preferMine, &conflicts) as? [String: Any] ?? theirs
        return (r, conflicts)
    }

    /// The same on JSON texts (comments allowed): for the shared test cases.
    public static func merge(baseText: String, mineText: String, theirsText: String, preferMine: Bool) throws -> (merged: [String: Any], conflicts: [Conflict]) {
        func tree(_ t: String) throws -> [String: Any] { try ConfigPatch.rootObject(of: Data(t.utf8)) }
        return merge(base: try tree(baseText), mine: try tree(mineText), theirs: try tree(theirsText), preferMine: preferMine)
    }

    static func node(_ b: Any?, _ m: Any?, _ t: Any?, _ path: [String], _ preferMine: Bool, _ conflicts: inout [Conflict]) -> Any? {
        if same(m, b) { return t }
        if same(t, b) { return m }
        if same(m, t) { return m }
        if let md = m as? [String: Any], let td = t as? [String: Any] {
            let bd = b as? [String: Any] ?? [:]
            var out: [String: Any] = [:]
            for k in Set(md.keys).union(td.keys).sorted() {
                if let r = node(bd[k], md[k], td[k], path + [k], preferMine, &conflicts) {
                    if path.isEmpty, k == "monitors", let a = r as? [Any], a.isEmpty { continue }
                    out[k] = r
                }
            }
            return out
        }
        if let mk = keyed(m), let tk = keyed(t) {
            let bk = keyed(b) ?? []
            var out: [Any] = []
            for key in tk.map(\.key) + mk.map(\.key).filter({ k in !tk.contains { $0.key == k } }) {
                let r = node(bk.first { $0.key == key }?.value, mk.first { $0.key == key }?.value, tk.first { $0.key == key }?.value, path + [key], preferMine, &conflicts)
                if let r { out.append(r) }
            }
            return out
        }
        conflicts.append(Conflict(path: path, theirs: text(t), mine: text(m)))
        return preferMine ? m : t
    }

    /// The entries of a "monitors"-like list, by their lowercased "match"; nil when it is not such a list.
    static func keyed(_ v: Any?) -> [(key: String, value: [String: Any])]? {
        guard let a = v as? [Any] else { return nil }
        var out: [(key: String, value: [String: Any])] = []
        for e in a {
            guard let d = e as? [String: Any], let k = (d["match"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !k.isEmpty,
                  !out.contains(where: { $0.key == k }) else { return nil }
            out.append((k, d))
        }
        return out
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return false
        case (let x as [String: Any], let y as [String: Any]):
            return x.count == y.count && x.allSatisfy { k, v in y[k].map { same(v, $0) } ?? false }
        case (let x as [Any], let y as [Any]):
            return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case (let x as String, let y as String): return x == y
        case (is NSNull, is NSNull): return true
        case (let x as NSNumber, let y as NSNumber):
            let xb = x === kCFBooleanTrue || x === kCFBooleanFalse, yb = y === kCFBooleanTrue || y === kCFBooleanFalse
            return xb == yb && (xb ? x.boolValue == y.boolValue : x.decimalValue == y.decimalValue)
        default: return false
        }
    }

    static func text(_ v: Any?) -> String? {
        guard let v, let d = try? JSONSerialization.data(withJSONObject: [v], options: [.withoutEscapingSlashes]),
              let s = String(data: d, encoding: .utf8) else { return nil }
        return String(s.dropFirst().dropLast())
    }
}
