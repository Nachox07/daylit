// Switching a monitor's input over DDC (VCP code 0x60): which inputs may be offered, and what is never sent.
// windows/Input.cs is the twin; tests/parity/inputs.json holds the shared cases.
//
// An input value is only ever sent when it is on the list `InputRule.choices` builds:
//  - a monitor is opt-in: only the inputs written in its `inputs` in config.json are ever offered;
//  - on Windows each must also be in the list the monitor reports in its capabilities string (and nothing is
//    offered until that was read); macOS cannot read it (m1ddc has no command for it), so the config is trusted.
import Foundation

/// A JSON number that is a whole number (17 and 17.0 both are), else nil: a fraction is a config problem the
/// validation reports, not a file that cannot be read. Windows reads the same numbers the same way.
public struct WholeNumber: Decodable, Equatable, Sendable {
    public let value: Int?
    public init(from decoder: Decoder) throws {
        let x = try decoder.singleValueContainer().decode(Double.self)
        value = x.isFinite && x == x.rounded() && abs(x) < 1e9 ? Int(x) : nil
    }
}

/// One entry of a monitor's `inputs` in config.json: the VCP 0x60 value and the name to show.
public struct InputConfig: Decodable, Equatable {
    public var value: Int?
    public var name: String?
    public init(value: Int? = nil, name: String? = nil) { self.value = value; self.name = name }
    enum CodingKeys: String, CodingKey { case value, name }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        value = try c.decodeIfPresent(WholeNumber.self, forKey: .value)?.value
        name = try c.decodeIfPresent(String.self, forKey: .name)
    }
}

public struct InputChoice: Equatable {
    public let value: Int
    public let name: String
    public init(value: Int, name: String) { self.value = value; self.name = name }
}

public enum InputRule {
    /// VCP 0x60 values are one byte; 0 is not an input.
    public static let valid = 1...255

    /// The inputs a monitor lists for VCP 0x60 in its capabilities string, in its order. nil when the string
    /// cannot be read: empty, brackets that do not match (a cut-off answer), a code that is not hex, or a list
    /// with brackets inside it. An empty list when it reads fine but the monitor has no input control, so
    /// nothing may be sent. Inside `vcp(...)` codes are two hex digits each, with or without spaces between
    /// them (some monitors run them together: `16181A5260(...)`), and a group may follow after a space.
    public static func capabilities(_ text: String, feature: Int = 0x60) -> [Int]? { parse(text, feature: feature)?.inputs }

    /// The feature codes a monitor lists in its capabilities string (`vcp(10 12 62 ...)`), whatever they are; nil when
    /// the string cannot be read (the same cases as `capabilities`). Volume (0x62) is looked up here.
    public static func features(_ text: String) -> Set<Int>? { parse(text, feature: 0x60)?.codes }

    private static func parse(_ text: String, feature: Int) -> (inputs: [Int], codes: Set<Int>)? {
        // The string ends at the first NUL (the real terminator); whatever the buffer holds after it is not part of it.
        let t = (text.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let top = groups(Array(t.utf8)), top.count == 1, top[0].name.isEmpty, let body = top[0].body,
              let parts = groups(body) else { return nil }
        var out: [Int] = [], codes = Set<Int>()
        for p in parts where p.name.lowercased() == "vcp" {
            guard let b = p.body, let v = inputs(inVCP: b, feature: feature, codes: &codes) else { return nil }
            for x in v where !out.contains(x) { out.append(x) }
        }
        return (out, codes)
    }

    private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

    private static func nibble(_ c: UInt8) -> Int? {
        switch c {
        case 0x30...0x39: return Int(c) - 0x30
        case 0x41...0x46: return Int(c) - 0x41 + 10
        case 0x61...0x66: return Int(c) - 0x61 + 10
        default: return nil
        }
    }

    /// The byte written as two hex digits at `i`, or nil.
    private static func byte(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 1 < b.count, let h = nibble(b[i]), let l = nibble(b[i + 1]) else { return nil }
        return h * 16 + l
    }

    /// The index of the bracket that closes the one at `open`, or nil.
    private static func close(_ b: [UInt8], _ open: Int) -> Int? {
        var depth = 0, k = open
        while k < b.count {
            if b[k] == 0x28 { depth += 1 } else if b[k] == 0x29 { depth -= 1; if depth == 0 { return k } }
            k += 1
        }
        return nil
    }

    /// The values of every feature 0x60 in a `vcp(...)` body; nil when the body cannot be read.
    private static func inputs(inVCP b: [UInt8], feature: Int, codes: inout Set<Int>) -> [Int]? {
        var out: [Int] = []
        var i = 0
        while i < b.count {
            if isSpace(b[i]) { i += 1; continue }
            guard let code = byte(b, i) else { return nil }
            codes.insert(code)
            i += 2
            var j = i
            while j < b.count, isSpace(b[j]) { j += 1 }
            guard j < b.count, b[j] == 0x28 else { continue }
            guard let k = close(b, j) else { return nil }
            if code == feature {
                guard let v = values(Array(b[(j + 1)..<k])) else { return nil }
                for x in v where !out.contains(x) { out.append(x) }
            }
            i = k + 1
        }
        return out
    }

    /// The input values in the brackets of feature 0x60: bytes, 0 skipped; nil for anything else (a nested group too).
    private static func values(_ b: [UInt8]) -> [Int]? {
        var out: [Int] = []
        var i = 0
        while i < b.count {
            if isSpace(b[i]) { i += 1; continue }
            guard let v = byte(b, i) else { return nil }
            i += 2
            if valid.contains(v), !out.contains(v) { out.append(v) }
        }
        return out
    }

    /// Words and bracketed bodies in a row: `name(body) other name2(body)`. nil when brackets do not match.
    private static func groups(_ b: [UInt8]) -> [(name: String, body: [UInt8]?)]? {
        var out: [(name: String, body: [UInt8]?)] = []
        var i = 0
        while i < b.count {
            if isSpace(b[i]) { i += 1; continue }
            var j = i
            while j < b.count, b[j] != 0x28, b[j] != 0x29, !isSpace(b[j]) { j += 1 }
            let name = String(decoding: b[i..<j], as: UTF8.self)
            if j < b.count, b[j] == 0x29 { return nil }
            var open = j
            while open < b.count, isSpace(b[open]) { open += 1 }   // `vcp (` is `vcp(`
            if open < b.count, b[open] == 0x28 {
                guard let k = close(b, open) else { return nil }
                out.append((name, Array(b[(open + 1)..<k])))
                i = k + 1
            } else {
                out.append((name, nil))
                i = j
            }
        }
        return out
    }

    /// The usual name of a VCP 0x60 value (MCCS 2.2; 27 is what USB-C monitors commonly use).
    public static func standardName(_ value: Int) -> String {
        switch value {
        case 1: return "VGA 1"
        case 2: return "VGA 2"
        case 3: return "DVI 1"
        case 4: return "DVI 2"
        case 5: return "Composite 1"
        case 6: return "Composite 2"
        case 7: return "S-Video 1"
        case 8: return "S-Video 2"
        case 9: return "Tuner 1"
        case 10: return "Tuner 2"
        case 11: return "Tuner 3"
        case 12: return "Component 1"
        case 13: return "Component 2"
        case 14: return "Component 3"
        case 15: return "DisplayPort 1"
        case 16: return "DisplayPort 2"
        case 17: return "HDMI 1"
        case 18: return "HDMI 2"
        case 27: return "USB-C"
        default: return "Input \(value)"
        }
    }

    /// The inputs Daylit may offer and send, in the config's order: only what the config lists (a monitor with no
    /// `inputs` gets none), and, when `listed` is known, only what the monitor also lists. `listed` nil means it
    /// cannot be checked (macOS). A config name wins over the standard one.
    public static func choices(listed: [Int]?, configured: [InputConfig?]) -> [InputChoice] {
        var names: [Int: String] = [:]
        var values: [Int] = []
        for case let c? in configured {
            guard let v = c.value, valid.contains(v) else { continue }
            if !values.contains(v) { values.append(v) }
            if names[v] == nil, let n = c.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { names[v] = n }
        }
        return values.filter { listed?.contains($0) ?? true }.map { InputChoice(value: $0, name: names[$0] ?? standardName($0)) }
    }

    /// What the hotkey sends: `switchTo`, only when it is one of the choices.
    public static func target(switchTo: Int?, in choices: [InputChoice]) -> Int? {
        guard let v = switchTo, choices.contains(where: { $0.value == v }) else { return nil }
        return v
    }

    /// Menu labels for monitors: the same name twice gets its place in the list, `Dell U2723QE (2)`.
    public static func menuLabels(_ labels: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return labels.map { l in
            guard labels.filter({ $0 == l }).count > 1 else { return l }
            seen[l, default: 0] += 1
            return "\(l) (\(seen[l]!))"
        }
    }

    /// The gear menu lists a monitor's own actions (turn off, inputs) flat only when exactly one screen is in play (connected,
    /// or held off by Daylit): with more, every monitor with an action gets a submenu named after it, so no item ever loses its monitor's name.
    public static func menuIsFlat(monitorCount: Int) -> Bool { monitorCount == 1 }

    /// The first problem in a monitor's input settings, or nil.
    public static func validate(inputs: [InputConfig?]?, switchTo: Int?, match: String) -> String? {
        var values: [Int] = []
        for (i, c) in (inputs ?? []).enumerated() {
            guard let v = c?.value, valid.contains(v) else { return "config.json: monitor \"\(match)\" inputs[\(i)] needs a value from 1 to 255" }
            values.append(v)
        }
        if let s = switchTo {
            if !valid.contains(s) { return "config.json: monitor \"\(match)\" switchTo is 1 to 255" }
            if !values.contains(s) { return "config.json: monitor \"\(match)\" switchTo must be one of its inputs" }
        }
        return nil
    }
}
