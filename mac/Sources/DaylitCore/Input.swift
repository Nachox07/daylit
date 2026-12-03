// Switching a monitor's input over DDC (VCP code 0x60): which inputs may be offered, and what is never sent.
// windows/Input.cs is the twin; tests/parity/inputs.json holds the shared cases.
//
// An input value is only ever sent when it is on the list `InputRule.choices` builds:
//  - the inputs the monitor itself lists in its capabilities string, when Daylit can read that string
//    (Windows), in the monitor's order; config.json only gives them names; or
//  - when it cannot be read (macOS: m1ddc has no command for it), only the inputs written in config.json.
import Foundation

/// One entry of a monitor's `inputs` in config.json: the VCP 0x60 value and the name to show.
public struct InputConfig: Decodable, Equatable {
    public var value: Int?
    public var name: String?
    public init(value: Int? = nil, name: String? = nil) { self.value = value; self.name = name }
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
    /// cannot be read (empty, or its brackets do not match: a cut-off answer). An empty list when it reads
    /// fine but the monitor has no input control, so nothing may be sent.
    public static func capabilities(_ text: String) -> [Int]? {
        let t = text.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let top = groups(Array(t.utf8)), top.count == 1, top[0].name.isEmpty, let body = top[0].body,
              let parts = groups(body) else { return nil }
        guard let vcp = parts.first(where: { $0.name.lowercased() == "vcp" })?.body else { return [] }
        guard let features = groups(vcp) else { return nil }
        guard let input = features.first(where: { hex($0.name) == 0x60 })?.body else { return [] }
        var out: [Int] = []
        for token in String(decoding: input, as: UTF8.self).split(whereSeparator: { $0.isWhitespace }) {
            if let v = hex(String(token)), valid.contains(v), !out.contains(v) { out.append(v) }
        }
        return out
    }

    private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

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
            if j < b.count, b[j] == 0x28 {
                var depth = 0, k = j
                while k < b.count {
                    if b[k] == 0x28 { depth += 1 } else if b[k] == 0x29 { depth -= 1; if depth == 0 { break } }
                    k += 1
                }
                guard depth == 0, k < b.count else { return nil }
                out.append((name, Array(b[(j + 1)..<k])))
                i = k + 1
            } else {
                out.append((name, nil))
                i = j
            }
        }
        return out
    }

    /// One or two hex digits, as a capabilities string writes a byte.
    private static func hex(_ s: String) -> Int? {
        guard (1...2).contains(s.count), s.allSatisfy({ $0.isHexDigit }) else { return nil }
        return Int(s, radix: 16)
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

    /// The inputs Daylit may offer and send. `listed`: what the monitor reports (nil: unknown). A name from the
    /// config wins over the standard one; a configured input the monitor does not list is dropped.
    public static func choices(listed: [Int]?, configured: [InputConfig]) -> [InputChoice] {
        var names: [Int: String] = [:]
        for c in configured {
            guard let v = c.value, valid.contains(v), names[v] == nil else { continue }
            if let n = c.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { names[v] = n }
        }
        let values: [Int] = listed ?? configured.compactMap(\.value)
        var out: [InputChoice] = []
        for v in values where valid.contains(v) && !out.contains(where: { $0.value == v }) {
            out.append(InputChoice(value: v, name: names[v] ?? standardName(v)))
        }
        return out
    }

    /// What the hotkey sends: `switchTo`, only when it is one of the choices.
    public static func target(switchTo: Int?, in choices: [InputChoice]) -> Int? {
        guard let v = switchTo, choices.contains(where: { $0.value == v }) else { return nil }
        return v
    }

    /// The first problem in a monitor's input settings, or nil.
    public static func validate(inputs: [InputConfig]?, switchTo: Int?, match: String) -> String? {
        for (i, c) in (inputs ?? []).enumerated() {
            guard let v = c.value, valid.contains(v) else { return "config.json: monitor \"\(match)\" inputs[\(i)] needs a value from 1 to 255" }
        }
        if let s = switchTo, !valid.contains(s) { return "config.json: monitor \"\(match)\" switchTo is 1 to 255" }
        return nil
    }
}
