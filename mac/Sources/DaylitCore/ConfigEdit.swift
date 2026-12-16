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
    /// A monitor card (re)built from the file: it replaces the card of the same entry, so no older copy is compared first.
    public mutating func replaceMonitor(_ m: Monitor) {
        let k = ConfigPatch.key(ofMatch: m.suggestedMatch)
        monitors.removeAll { ConfigPatch.key(ofMatch: $0.suggestedMatch) == k }
        monitors.append(m)
    }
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
        let out = Data(JSONWrite.text(tree).utf8)   // a number the window did not touch is written with its own digits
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
            tv = d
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
        if let o = plain(old), o.isFinite, round2(o) == new, let old { return old }
        return new
    }

    /// A JSON number as a Double (not a true or false, which Foundation also reads as numbers).
    static func plain(_ v: Any?) -> Double? {
        if let r = v as? RawNumber { return Double(r.text) }
        guard let n = v as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) else { return nil }
        return n.doubleValue
    }
}

/// What the settings window decides, apart from drawing it (the same rules, with the same cases, as windows/Config.cs SettingsRule).
public enum SettingsRule {
    public static let emptyFileProblem = "config.json is empty; nothing was written. Restore it, or delete the file to start again"

    /// A typed number: spaces trimmed, a comma read as the decimal point; nil when it is not a number or not finite (nan and inf parse as
    /// numbers but are never a setting).
    public static func number(_ text: String) -> Double? {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), v.isFinite else { return nil }
        return v
    }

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
        return .proceed   // a Save writes only the values that were edited, so a changed file is no reason to stop (conflicts are asked about)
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
        let out = Data(JSONWrite.text(root).utf8)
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
        let out = Data(JSONWrite.text(root).utf8)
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
        let out = Data(JSONWrite.text(root).utf8)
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
        let out = Data(JSONWrite.text(root).utf8)
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }
}

/// A number read from the file, with its own text: 62.7500 is written back as 62.7500, not through a Double.
struct RawNumber: Equatable { var text: String }

/// A JSON reader that keeps every number as the text it was written with (RawNumber).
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
            // A valid JSON number: its own text is kept, so writing it back changes nothing about it.
            guard Double(tok) != nil, tok.first.map({ $0 == "-" || $0.isNumber }) == true, !tok.hasPrefix("+") else { throw fail("not a number") }
            return RawNumber(text: tok)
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
                        if (0xD800..<0xDC00).contains(unit) {   // a high surrogate: its low half must follow
                            guard i + 2 < s.count, s[i + 1] == UInt8(ascii: "\\"), s[i + 2] == UInt8(ascii: "u") else { throw fail("a lone surrogate in a string") }
                            i += 2
                            let low = try hex4()
                            guard (0xDC00..<0xE000).contains(low) else { throw fail("a bad surrogate pair in a string") }
                            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                        } else if (0xDC00..<0xE000).contains(unit) { throw fail("a lone surrogate in a string") }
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


/// Writes a JSON tree as text: keys sorted, two-space indent, slashes unescaped, and a RawNumber with the digits it was read with.
enum JSONWrite {
    static func text(_ v: Any, pretty: Bool = true) -> String { var out = ""; write(v, 0, pretty, &out); return out }

    static func write(_ v: Any, _ depth: Int, _ pretty: Bool, _ out: inout String) {
        let pad = pretty ? String(repeating: "  ", count: depth + 1) : "", end = pretty ? String(repeating: "  ", count: depth) : ""
        let nl = pretty ? "\n" : "", colon = pretty ? ": " : ":"
        switch v {
        case let d as [String: Any]:
            if d.isEmpty { out += "{}"; return }
            out += "{" + nl
            for (n, k) in d.keys.sorted().enumerated() {
                out += pad + quote(k) + colon
                write(d[k]!, depth + 1, pretty, &out)
                out += (n < d.count - 1 ? "," : "") + nl
            }
            out += end + "}"
        case let a as [Any]:
            if a.isEmpty { out += "[]"; return }
            out += "[" + nl
            for (n, e) in a.enumerated() {
                out += pad
                write(e, depth + 1, pretty, &out)
                out += (n < a.count - 1 ? "," : "") + nl
            }
            out += end + "]"
        case let s as String: out += quote(s)
        case let r as RawNumber: out += r.text
        case is NSNull: out += "null"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { out += n.boolValue ? "true" : "false" }
            else if n is NSDecimalNumber { out += n.description }
            else if "cCsSiIlLqQ".contains(String(cString: n.objCType)) { out += "\(n.int64Value)" }
            else { out += "\(n.doubleValue)" }
        default: out += "null"
        }
    }

    static func quote(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\r": o += "\\r"
            case "\t": o += "\\t"
            case "\u{8}": o += "\\b"
            case "\u{c}": o += "\\f"
            default:
                if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
            }
        }
        return o + "\""
    }
}

/// One value the window changes in config.json, found by comparing the form with what it wrote when it loaded.
public struct ConfigChange {
    /// ["location", "latitude"], ["homeAssistant", "url"], or ["monitors", <entry's match, lowercased>, "day"].
    public var path: [String]
    public var value: Any?        // nil removes the key
    public var matchText: String? // monitors: the entry's match as written, to create the entry when it is missing
    public var display: String?   // monitors: the connected display's name, to see which entry it uses
    /// A value written only to keep an object whole (the coordinate the user did not touch): the file's own number stays when it has one.
    public var fill = false
}

/// A change that cannot be written without deciding: the file changed what the user changed.
public struct ConfigConflict: Equatable {
    public var label: String
    public var theirs: String?   // the file now, as JSON text; nil: nothing there
    public var mine: String?     // what the user set; nil: removed
    public var path: [String]
    /// A monitors entry whose display now uses another entry (an entry was removed, or a more specific one added).
    public var group: String?
    public var usb = false
    /// The audio lists (Settings → Audio): the file changed a list the window changed too.
    public var audio = false
    /// What to tell the user: "Dell U2720Q night changed on disk to 35; yours is 20".
    public var text: String { "\(label) changed on disk to \(theirs ?? "nothing"); yours is \(mine ?? "removed")" }
}

extension ConfigPatch {
    /// The values the user changed, as explicit operations: set a value, or remove a key. Each control is compared with what it showed when
    /// it loaded (`loaded`); only a control that differs makes an operation, so an untouched card, a monitor connected later, and keys the
    /// window does not show (tokenName, push, unknown tuning keys) never make one. A value that already equals what the file held when the
    /// window loaded it is no operation. `baseline` is the file as the window loaded it (nil: none, or not readable).
    /// The operations are written onto whatever the file holds when Save runs (applyChanges).
    public static func changes(loaded l: SettingsEdit, edit e: SettingsEdit, baseline: Data?) throws -> [ConfigChange] {
        var out: [ConfigChange] = []
        func op(_ path: [String], _ v: Any?, _ m: SettingsEdit.Monitor? = nil) {
            out.append(ConfigChange(path: path, value: v, matchText: m?.suggestedMatch, display: m?.name))
        }
        let rawBase = (try? rootObject(of: baseline)) ?? [:]
        var locationOps: [ConfigChange] = []   // not filtered against the file: both coordinates are always written together
        if e.source != l.source { op(["source"], e.source) }
        if e.latitude == nil, e.longitude == nil, l.latitude != nil || l.longitude != nil {
            op(["location"], nil)   // both cleared: the whole object goes (a location without its coordinates would not load)
        } else if e.latitude.map(round2) != l.latitude.map(round2) || e.longitude.map(round2) != l.longitude.map(round2) {
            // Either coordinate edited: both are written, so the object is always complete (even when it has to be created again).
            for (k, new, old) in [("latitude", e.latitude, l.latitude), ("longitude", e.longitude, l.longitude)] {
                if new.map(round2) != old.map(round2) { locationOps.append(ConfigChange(path: ["location", k], value: new.map(round2))) }
                else if let raw = rawValue(rawBase, ["location", k]) { locationOps.append(ConfigChange(path: ["location", k], value: raw, fill: true)) }
            }
        }
        let ha: [(String, String, String)] = [("url", e.haURL, l.haURL), ("autoSwitch", e.autoSwitch, l.autoSwitch), ("sun", e.sun, l.sun),
                                               ("cover", e.cover, l.cover), ("lights", e.lights, l.lights), ("light", e.light, l.light)]
        for (k, new, old) in ha {
            let n = new.trimmingCharacters(in: .whitespacesAndNewlines), o = old.trimmingCharacters(in: .whitespacesAndNewlines)
            if n != o { op(["homeAssistant", k], n.isEmpty ? nil : n) }
        }
        for f in Tuning.allFields where e.tuning[f.id] != l.tuning[f.id] {
            if let v = e.tuning[f.id], v != f.defaultValue { op(["tuning", f.group, f.key], number(v)) } else { op(["tuning", f.group, f.key], nil) }
        }
        if (e.themeRoom ?? true) != (l.themeRoom ?? true) { op(["tuning", "theme", "room"], e.themeRoom == false ? false : nil) }
        if let t = e.tv {
            for (key, change) in t.numbers {
                switch change {
                case .keep: break
                case .remove: op(["tv", key], nil)
                case .set(let v):
                    if let p = TV.problem(key, v) { throw ConfigEditError.invalid(p) }
                    op(["tv", key], number(v))
                }
            }
            switch t.hiDPI { case .keep: break; case .remove: op(["tv", "hiDPI"], nil); case .set(let v): op(["tv", "hiDPI"], v) }
        }
        for m in e.monitors {
            let key = entryKey(m.suggestedMatch) ?? ""
            let lm = l.monitors.first { entryKey($0.suggestedMatch) == key }
            func mon(_ field: String, _ v: Any?) { op(["monitors", key, field], v, m) }
            func shownLabel(_ x: SettingsEdit.Monitor) -> String? {
                let t = x.label.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty || t == x.name ? nil : t
            }
            if shownLabel(m) != lm.flatMap(shownLabel) { mon("label", shownLabel(m)) }
            if m.day != lm?.day { mon("day", clamp(m.day)) }
            if m.blindDown != lm?.blindDown { mon("blindDown", clamp(m.blindDown)) }
            if m.night != lm?.night { mon("night", clamp(m.night)) }
            if m.contrastEditable { mon("contrast", m.contrast.map(clamp)) }
            if m.nightLightsEditable { mon("nightLights", m.nightLights.map(clamp)) }
            if m.dimBelowEditable { mon("dimBelow", m.dimBelow.map { min(Int(DimBelow.maxDim), max(0, $0)) }) }
            if m.softwareDimEditable { mon("softwareDim", m.softwareDim ? true : nil) }
            // The switch means nothing without a strength: turning the strength off takes both (so it comes after, and wins).
            if m.warmthNightOnlyEditable { mon("warmthNightOnly", m.warmthNightOnly && (m.warmth != nil || !m.warmthEditable) ? true : nil) }
            if m.warmthEditable {
                if let v = m.warmth { mon("warmth", min(Int(Warmth.maxStrength), max(0, v))) } else { mon("warmth", nil); mon("warmthNightOnly", nil) }
            }
            if m.colorEditable, let lm {
                if m.colorProfile != lm.colorProfile { mon("colorProfile", m.colorProfile) }
                if m.colorByAppearance != lm.colorByAppearance {
                    mon("colorByAppearance", m.colorByAppearance ? true : nil)
                    if !m.colorByAppearance { mon("colorProfileDark", nil); mon("colorPresetDark", nil) }   // the dark choice only exists with the switch on
                }
                if m.colorPreset != lm.colorPreset { mon("colorPreset", m.colorPreset.map { min(255, max(0, $0)) }) }
                if m.colorByAppearance {
                    if m.colorProfileDark != lm.colorProfileDark { mon("colorProfileDark", m.colorProfileDark) }
                    if m.colorPresetDark != lm.colorPresetDark { mon("colorPresetDark", m.colorPresetDark.map { min(255, max(0, $0)) }) }
                }
            }
        }
        let base = (try? rootObject(of: baseline)) ?? [:]
        var result = out.filter { !same(rawValue(base, $0.path), $0.value) } + locationOps
        // A file with no source of its own has the one the loader infers from what else it holds (a location means the sun). Whatever is
        // written, the source the user chose is written with it, so an explicit Nothing is never turned into Sun by the coordinates.
        if !result.contains(where: { $0.path == ["source"] }),
           ((rawValue(base, ["source"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
            var hasLocation = rawValue(base, ["location"]) != nil, hasHA = !(((rawValue(base, ["homeAssistant", "url"]) as? String) ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
            for c in result {
                if c.path.first == "location" { hasLocation = c.path.count == 1 ? c.value != nil : (hasLocation || c.value != nil) }
                if c.path == ["homeAssistant", "url"] { hasHA = !(((c.value as? String) ?? "").trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            let inferred = hasHA ? "homeassistant" : hasLocation ? "sun" : "off"
            if inferred != e.source.lowercased() { result.insert(ConfigChange(path: ["source"], value: e.source), at: 0) }
        }
        return result
    }

    /// The key a monitors entry is found by: its match, trimmed and lowercased; nil when empty.
    public static func key(ofMatch match: String) -> String? { entryKey(match) }

    /// The baseline with one monitors entry taken from the file as it is now (or removed, when the file has none): for a monitor connected
    /// after the window opened, whose card starts as the file has it at that moment, so its edits are compared with that and not with
    /// an older copy.
    public static func adoptEntry(_ key: String, into baseline: Data?, from current: Data?) -> Data? {
        var root = (try? rootObject(of: baseline)) ?? [:]
        let cur = (try? rootObject(of: current)) ?? [:]
        var list = ((root["monitors"] as? [Any]) ?? []).filter { entryKey(($0 as? [String: Any])?["match"]) != key }
        if let e = entries(cur["monitors"])[key] { list.append(e) }
        root["monitors"] = list.isEmpty ? nil : list
        return Data(JSONWrite.text(root).utf8)
    }

    /// An entry of "monitors" is named by its match, trimmed and lowercased.
    static func entryKey(_ match: Any?) -> String? {
        guard let t = (match as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !t.isEmpty else { return nil }
        return t
    }

    static func entries(_ v: Any?) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for e in (v as? [Any]) ?? [] { if let d = e as? [String: Any], let k = entryKey(d["match"]), out[k] == nil { out[k] = d } }
        return out
    }

    static func matches(_ root: [String: Any]) -> [String] {
        ((root["monitors"] as? [Any]) ?? []).map { ($0 as? [String: Any])?["match"] as? String ?? "" }
    }

    /// What the file holds at a path; nil when nothing is there.
    static func rawValue(_ root: [String: Any], _ path: [String]) -> Any? {
        if path.count == 3, path[0] == "monitors" { return entries(root["monitors"])[path[1]]?[path[2]] }
        var cur: Any? = root
        for k in path { guard let d = cur as? [String: Any] else { return nil }; cur = d[k] }
        return cur
    }

    /// What the file now holds against what it held when the window loaded it, for every change: a difference is a conflict, unless the
    /// file already has the user's value. A monitor whose entry changed (removed, or a more specific one added) is one conflict for
    /// the monitor, not one per value. `usbDirty`: the USB Power selection has unsaved edits; `usbSwitch` changing in the file is a conflict too.
    /// `audioKeys`: the `audio` lists (`inputs`, `outputs`) with unsaved edits; the file having changed one of those is a conflict too.
    public static func conflicts(_ changes: [ConfigChange], baseline: Data?, current: Data?, usbDirty: Bool, audioKeys: [String] = []) -> [ConfigConflict] {
        let base = (try? rootObject(of: baseline)) ?? [:], cur = (try? rootObject(of: current)) ?? [:]
        var out: [ConfigConflict] = []
        var seen = Set<String>()
        for c in changes where c.path.count == 3 && c.path[0] == "monitors" {
            let key = c.path[1]
            guard let display = c.display, seen.insert(key).inserted else { continue }
            let bk = MonitorMatch.entryKey(name: display, matches: matches(base)), ck = MonitorMatch.entryKey(name: display, matches: matches(cur))
            if bk == ck { continue }
            // The entry the values were made for is gone, or the monitor now uses another one: asked about, never redirected.
            let now = MonitorMatch.best(name: display, matches: matches(cur)).map { matches(cur)[$0] }
            out.append(ConfigConflict(label: "\(display) config entry", theirs: now ?? "removed", mine: c.matchText, path: ["monitors", key], group: key))
        }
        for c in changes {   // every edited value is compared too, whether or not the entry moved
            let r = rawValue(base, c.path), t = rawValue(cur, c.path)
            if same(r, t) || same(t, c.value) { continue }
            let label = c.path.count == 3 && c.path[0] == "monitors" ? "\(c.display ?? c.path[1]) \(c.path[2])" : c.path.joined(separator: " ")
            out.append(ConfigConflict(label: label, theirs: text(t), mine: text(c.value), path: c.path))
        }
        if usbDirty, !same(base["usbSwitch"], cur["usbSwitch"]) {
            out.append(ConfigConflict(label: "USB Power", theirs: text(cur["usbSwitch"]), mine: "your selection", path: ["usbSwitch"], usb: true))
        }
        let baseAudio = base["audio"] as? [String: Any], curAudio = cur["audio"] as? [String: Any]
        for k in audioKeys where !same(baseAudio?[k], curAudio?[k]) {
            var c = ConfigConflict(label: "Audio \(k)", theirs: text(curAudio?[k]), mine: "your list", path: ["audio", k])
            c.audio = true
            out.append(c)
        }
        return out
    }

    /// The changes after the user's answer: `keepMine` writes them all (into the entry they were made for, creating it if it is gone);
    /// otherwise the changes the conflicts cover are left out and the file's values stay. A USB conflict is the caller's.
    public static func resolve(_ changes: [ConfigChange], _ conflicts: [ConfigConflict], keepMine: Bool) -> [ConfigChange] {
        var out: [ConfigChange] = []
        for c in changes {
            let hit = conflicts.first { k in !k.usb && !k.audio && (k.group != nil ? (c.path.count == 3 && c.path[1] == k.group) : k.path == c.path) }
            if hit != nil, !keepMine { continue }
            out.append(c)
        }
        // A coordinate kept whole for an edit that was not written has nothing to be whole for.
        if !out.contains(where: { $0.path.first == "location" && !$0.fill }) { out.removeAll { $0.fill } }
        return out
    }

    /// The file with the changes written onto it, and nothing else touched. Throws when the file is empty or not an object, or the
    /// result would not load.
    public static func applyChanges(_ changes: [ConfigChange], to original: Data?) throws -> Data {
        var root = try rootObject(of: original)
        if let raw = root["monitors"], !(raw is NSNull), !(raw is [[String: Any]]) {
            throw ConfigEditError.invalid("monitors must be a list of objects; fix it with Open Config File")
        }
        for c in changes {
            if c.path.count == 3, c.path[0] == "monitors" {
                var list = (root["monitors"] as? [[String: Any]]) ?? []
                var i = list.firstIndex { entryKey($0["match"]) == c.path[1] }
                if i == nil {
                    if c.value == nil { continue }
                    list.append(["match": c.matchText ?? c.path[1]]); i = list.count - 1
                }
                list[i!][c.path[2]] = c.value
                root["monitors"] = list
            } else if c.fill, rawValue(root, c.path) != nil {
                continue   // the file still has its own number
            } else {
                set(&root, c.path[...], c.value)
            }
        }
        if let l = root["monitors"] as? [Any], l.isEmpty { root["monitors"] = nil }
        return try serialize(root)
    }

    /// Sets (or, for nil, removes) a value in nested objects; an object left empty by a removal goes too.
    static func set(_ d: inout [String: Any], _ path: ArraySlice<String>, _ value: Any?) {
        guard let k = path.first else { return }
        if path.count == 1 { d[k] = value; return }
        var child = d[k] as? [String: Any] ?? [:]
        if d[k] != nil, !(d[k] is [String: Any]) { if value == nil { return } }   // a non-object where an object should be: only a value replaces it
        set(&child, path.dropFirst(), value)
        d[k] = child.isEmpty ? nil : child
    }

    /// Whether two JSON values are the same (numbers by value, not by spelling).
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
        default:
            if let x = decimal(a), let y = decimal(b) { return x == y }
            if let x = a as? Bool, let y = b as? Bool { return x == y }
            if let x = a as? NSNumber, let y = b as? NSNumber, (x === kCFBooleanTrue || x === kCFBooleanFalse), (y === kCFBooleanTrue || y === kCFBooleanFalse) { return x.boolValue == y.boolValue }
            return false
        }
    }

    static func decimal(_ v: Any?) -> Decimal? {
        if let r = v as? RawNumber { return Decimal(string: r.text, locale: Locale(identifier: "en_US_POSIX")) }
        if v is Bool { return nil }
        if let n = v as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) { return n.decimalValue }
        return nil
    }

    /// A value as compact JSON text, for telling the user; nil when there is nothing.
    static func text(_ v: Any?) -> String? { v.map { JSONWrite.text($0, pretty: false) } }
}
