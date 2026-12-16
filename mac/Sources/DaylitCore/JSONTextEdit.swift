// Edits one member of a JSON object inside the file's own text, so every other byte of config.json stays as the user wrote it (a
// number like 51.4800000000000001 or the layout of another block is never re-serialized). Used by the USB switch setup; the file has no
// comments (the caller refuses those first), but trailing commas are fine. Not a validator: the caller parses the result.
import Foundation

enum JSONTextEdit {
    struct Member { var key: String; var keyStart: Int; var valueStart: Int; var valueEnd: Int }

    private static let space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]

    private static func skipSpace(_ t: [UInt8], _ i: Int) -> Int { var j = i; while j < t.count, space.contains(t[j]) { j += 1 }; return j }

    /// The end of the string that starts at `i` (a quote): one past its closing quote.
    private static func stringEnd(_ t: [UInt8], _ i: Int) -> Int? {
        var j = i + 1
        while j < t.count {
            if t[j] == UInt8(ascii: "\\") { j += 2; continue }
            if t[j] == UInt8(ascii: "\"") { return j + 1 }
            j += 1
        }
        return nil
    }

    /// One past the value that starts at `i`.
    private static func valueEnd(_ t: [UInt8], _ i: Int) -> Int? {
        guard i < t.count else { return nil }
        if t[i] == UInt8(ascii: "\"") { return stringEnd(t, i) }
        if t[i] == UInt8(ascii: "{") || t[i] == UInt8(ascii: "[") {
            var depth = 0, j = i
            while j < t.count {
                switch t[j] {
                case UInt8(ascii: "\""): guard let e = stringEnd(t, j) else { return nil }; j = e; continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1; if depth == 0 { return j + 1 }
                default: break
                }
                j += 1
            }
            return nil
        }
        var j = i
        while j < t.count, !space.contains(t[j]), t[j] != UInt8(ascii: ","), t[j] != UInt8(ascii: "}"), t[j] != UInt8(ascii: "]") { j += 1 }
        return j > i ? j : nil
    }

    /// The members of the object whose `{` is at `open`, and the index of its `}`.
    static func members(_ t: [UInt8], open: Int) -> (members: [Member], close: Int)? {
        guard open < t.count, t[open] == UInt8(ascii: "{") else { return nil }
        var out: [Member] = []
        var i = open + 1
        while true {
            while i < t.count, space.contains(t[i]) || t[i] == UInt8(ascii: ",") { i += 1 }
            guard i < t.count else { return nil }
            if t[i] == UInt8(ascii: "}") { return (out, i) }
            guard t[i] == UInt8(ascii: "\""), let ke = stringEnd(t, i),
                  let key = try? JSONDecoder().decode(String.self, from: Data(t[i..<ke])) else { return nil }
            var j = skipSpace(t, ke)
            guard j < t.count, t[j] == UInt8(ascii: ":") else { return nil }
            j = skipSpace(t, j + 1)
            guard let ve = valueEnd(t, j) else { return nil }
            out.append(Member(key: key, keyStart: i, valueStart: j, valueEnd: ve))
            i = ve
        }
    }

    /// The `{` of the object at `path` (keys down from the top-level object), or nil when the path is missing or not objects.
    static func object(_ t: [UInt8], path: [String]) -> Int? {
        var open = skipSpace(t, 0)
        for key in path {
            guard let m = members(t, open: open)?.members.first(where: { $0.key == key }), t[m.valueStart] == UInt8(ascii: "{") else { return nil }
            open = m.valueStart
        }
        return t.indices.contains(open) && t[open] == UInt8(ascii: "{") ? open : nil
    }

    static func jsonString(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8)
        return String(decoding: d, as: UTF8.self)
    }

    /// Sets (`json` given) or removes (`json` nil) `key` in the object at `path`, touching nothing else. False when the object is not there.
    @discardableResult
    static func put(_ text: inout [UInt8], path: [String], key: String, json: String?) -> Bool {
        guard let open = object(text, path: path), let (ms, close) = members(text, open: open) else { return false }
        let existing = ms.first { $0.key == key }
        guard let json else {
            guard let m = existing else { return true }
            var start = m.keyStart
            while start > open + 1, space.contains(text[start - 1]) { start -= 1 }
            var end = m.valueEnd
            let after = skipSpace(text, end)
            if after < text.count, text[after] == UInt8(ascii: ",") { end = after + 1 }
            else if start > open + 1, text[start - 1] == UInt8(ascii: ",") { start -= 1 }   // the last member: its comma goes instead
            text.removeSubrange(start..<end)
            return true
        }
        if let m = existing { text.replaceSubrange(m.valueStart..<m.valueEnd, with: Array(json.utf8)); return true }
        let indent = String(repeating: " ", count: 2 * (path.count + 1))
        let member = "\(jsonString(key)): \(json)"
        if let last = ms.last {
            text.insert(contentsOf: Array(",\n\(indent)\(member)".utf8), at: last.valueEnd)
        } else {
            text.replaceSubrange((open + 1)..<close, with: Array("\n\(indent)\(member)\n\(String(repeating: " ", count: 2 * path.count))".utf8))
        }
        return true
    }

    /// The text of each element of the array held by `key` in the object at `path`, exactly as written. Nil when the member is missing, is
    /// not an array, or the text cannot be read.
    static func elements(_ t: [UInt8], path: [String], key: String) -> [String]? {
        guard let open = object(t, path: path), let (ms, _) = members(t, open: open),
              let m = ms.first(where: { $0.key == key }), t[m.valueStart] == UInt8(ascii: "[") else { return nil }
        var out: [String] = []
        var i = m.valueStart + 1
        while true {
            while i < t.count, space.contains(t[i]) || t[i] == UInt8(ascii: ",") { i += 1 }
            guard i < t.count else { return nil }
            if t[i] == UInt8(ascii: "]") { return out }
            guard let e = valueEnd(t, i) else { return nil }
            out.append(String(decoding: t[i..<e], as: UTF8.self))
            i = e
        }
    }

    /// How many members of the object at `path` have this key (escaped spellings count as the same key). `put` and `elements` act on the
    /// first one only, so a caller that edits a key checks for more than one first.
    static func count(_ text: [UInt8], path: [String], key: String) -> Int {
        guard let open = object(text, path: path), let (ms, _) = members(text, open: open) else { return 0 }
        return ms.filter { $0.key == key }.count
    }

    /// Whether the object at `path` has the same key twice (escaped spellings count as the same key). False when it is not there.
    static func hasRepeatedKeys(_ text: [UInt8], path: [String]) -> Bool {
        guard let open = object(text, path: path), let (ms, _) = members(text, open: open) else { return false }
        return Set(ms.map(\.key)).count != ms.count
    }

    static func isEmpty(_ text: [UInt8], path: [String]) -> Bool {
        object(text, path: path).flatMap { members(text, open: $0)?.members.isEmpty } ?? false
    }
}
