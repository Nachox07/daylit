// Settings → Audio (macOS only; the config key is `audio`): the two ordered lists as the window edits them, with no CoreAudio or SwiftUI.
// The draft keeps every entry as the text the file has, so what the pane does not show (`uid`, `usbAll`, `usbAbsent`, `input`, `output`,
// `lid`, `host`, unknown keys, `name`) is never rebuilt: it stays byte for byte as written. Only what the pane edits changes an entry's text:
// its place in the list, whether it exists, and `when.usb`. Saving writes only the lists that changed, in the file's own text
// (ConfigPatch.setAudio); a list left empty is removed, which switches the feature off for that direction. Which device an entry names
// and whether it can be used now is not decided here: AudioPriority.report is, the same code as `Daylit --mic`.
import Foundation

/// One entry of a list: its text as the file has it (or as written for a new one) and what that decodes to.
public struct AudioRow: Equatable, Sendable {
    public var raw: String
    public var entry: AudioEntry
}

/// What the window shows next to an entry.
public enum AudioRowStatus: Equatable, Sendable {
    case inUse, ready
    case skipped(String)
    public var text: String {
        switch self {
        case .inUse: "In use"
        case .ready: "Ready"
        case .skipped(let why): "Skipped: \(why)"
        }
    }
}

/// A USB device attached now, for the prerequisite picker.
public struct AudioUsbDevice: Equatable, Sendable {
    public var id: String   // vendor:product, lowercase
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct AudioUsbChoice: Equatable, Sendable {
    public var id: String
    public var title: String
}

/// The lists being edited in Settings: part of the window's draft, so they survive showing another page and count as an unsaved edit until
/// they are saved or discarded.
public struct AudioDraft: Equatable, Sendable {
    public private(set) var inputs: [AudioRow] = []
    public private(set) var outputs: [AudioRow] = []
    private var loadedInputs: [String] = []
    private var loadedOutputs: [String] = []
    /// Why the file's `audio` block cannot be edited here (a wrong type): the pane shows it and changes nothing.
    public private(set) var problem: String?

    public init() {}

    /// Starts from the file's text.
    public init(file data: Data?) {
        guard let data, !data.isEmpty else { return }
        let relaxed = ConfigText.relaxed(data)
        guard let root = (try? JSONSerialization.jsonObject(with: relaxed)) as? [String: Any],   // an unreadable file: the window's own banner says so
              let raw = root["audio"], !(raw is NSNull) else { return }
        func fail(_ why: String) { problem = why + "; fix it with Open Config File."; inputs = []; outputs = []; loadedInputs = []; loadedOutputs = [] }
        guard let block = raw as? [String: Any] else { fail("audio in config.json is not an object"); return }
        let text = Array(relaxed)
        for d in [AudioDirection.input, .output] {
            let key = Self.key(d)
            guard let v = block[key], !(v is NSNull) else { continue }
            guard v is [Any], let texts = JSONTextEdit.elements(text, path: ["audio"], key: key) else { fail("audio.\(key) in config.json is not a list"); return }
            var rows: [AudioRow] = []
            for (i, t) in texts.enumerated() {
                guard let e = try? JSONDecoder().decode(AudioEntry.self, from: Data(t.utf8)) else { fail("audio.\(key) entry \(i + 1) in config.json cannot be read"); return }
                rows.append(AudioRow(raw: t, entry: e))
            }
            if d == .input { inputs = rows; loadedInputs = texts } else { outputs = rows; loadedOutputs = texts }
        }
    }

    static func key(_ d: AudioDirection) -> String { d == .input ? "inputs" : "outputs" }
    public func rows(_ d: AudioDirection) -> [AudioRow] { d == .input ? inputs : outputs }
    public func entries(_ d: AudioDirection) -> [AudioEntry] { rows(d).map(\.entry) }
    public func changed(_ d: AudioDirection) -> Bool { rows(d).map(\.raw) != (d == .input ? loadedInputs : loadedOutputs) }
    /// A list differs from what the file says.
    public var changed: Bool { changed(.input) || changed(.output) }
    /// The keys (`inputs`, `outputs`) whose lists differ from the file's.
    public var changedKeys: [String] { [AudioDirection.input, .output].filter(changed).map(Self.key) }

    private mutating func edit(_ d: AudioDirection, _ f: (inout [AudioRow]) -> Void) {
        guard problem == nil else { return }
        if d == .input { f(&inputs) } else { f(&outputs) }
    }

    /// Adds the device that is present now, by its exact name, at the end of the list.
    public mutating func add(_ d: AudioDirection, deviceName: String) {
        let raw = "{ \"match\": \(JSONTextEdit.jsonString("=" + deviceName)) }"
        guard let e = try? JSONDecoder().decode(AudioEntry.self, from: Data(raw.utf8)) else { return }
        edit(d) { $0.append(AudioRow(raw: raw, entry: e)) }
    }

    public mutating func remove(_ d: AudioDirection, at i: Int) {
        edit(d) { if $0.indices.contains(i) { $0.remove(at: i) } }
    }

    /// Moves an entry up (`by` -1) or down (+1); at an end nothing happens.
    public mutating func move(_ d: AudioDirection, at i: Int, by delta: Int) {
        edit(d) { rows in
            let j = i + delta
            guard rows.indices.contains(i), rows.indices.contains(j) else { return }
            rows.swapAt(i, j)
        }
    }

    /// Sets, or with nil removes, the one USB device an entry needs (`when.usb`), touching nothing else in the entry's text.
    public mutating func setUsb(_ d: AudioDirection, at i: Int, to id: String?) {
        guard rows(d).indices.contains(i) else { return }
        var t = Array(rows(d)[i].raw.utf8)
        if let id {
            let list = "[\(JSONTextEdit.jsonString(id))]"
            if !JSONTextEdit.put(&t, path: ["when"], key: "usb", json: list) {
                guard JSONTextEdit.put(&t, path: [], key: "when", json: "{ \"usb\": \(list) }") else { return }   // also replaces a `when` that was null
            }
        } else {
            JSONTextEdit.put(&t, path: ["when"], key: "usb", json: nil)
            if JSONTextEdit.isEmpty(t, path: ["when"]) { JSONTextEdit.put(&t, path: [], key: "when", json: nil) }
        }
        let raw = String(decoding: t, as: UTF8.self)
        guard let e = try? JSONDecoder().decode(AudioEntry.self, from: Data(raw.utf8)) else { return }
        edit(d) { $0[i] = AudioRow(raw: raw, entry: e) }
    }
}

public enum AudioSetup {
    /// What an entry is called in the list: its name, else the device it names (an exact `=Name` without the `=`), else its uid.
    public static func title(_ e: AudioEntry, index: Int) -> String {
        if let n = e.name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { return n }
        if let m = e.match?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty { return MonitorMatch.exactText(m) ?? m }
        if let u = e.uid?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { return u }
        return "Entry \(index + 1)"
    }

    /// In use (the first usable entry: the one Daylit makes the default), Ready (usable, further down), or Skipped with the reason
    /// `Daylit --mic` gives.
    public static func statuses(_ reports: [AudioEntryReport]) -> [AudioRowStatus] {
        var taken = false
        return reports.map { r in
            guard r.eligible else { return .skipped(r.why) }
            if taken { return .ready }
            taken = true
            return .inUse
        }
    }

    /// The settings of an entry the pane does not edit, by the name they have in the file. They are kept as they are on save.
    public static func extras(_ e: AudioEntry) -> [String] {
        var out: [String] = []
        if e.uid != nil { out.append("uid") }
        if let w = e.when {
            if (w.usb?.count ?? 0) > 1 { out.append("usb (several)") }
            if w.usbAll != nil { out.append("usbAll") }
            if w.usbAbsent != nil { out.append("usbAbsent") }
            if w.input != nil { out.append("input") }
            if w.output != nil { out.append("output") }
            if w.lid != nil { out.append("lid") }
            if w.host != nil { out.append("host") }
            out += w.unknownKeys ?? []
        }
        return out + (e.unknownKeys ?? [])
    }

    /// The prerequisite the picker edits: the entry's one `when.usb` ID. False when the file lists several (they stay, read-only).
    public static func usbEditable(_ e: AudioEntry) -> Bool { (e.when?.usb?.count ?? 0) <= 1 }
    public static func usbID(_ e: AudioEntry) -> String? { e.when?.usb?.first }

    /// The picker's choices: the USB devices attached now by name, and the entry's current device even when it is not attached.
    public static func usbChoices(attached: [AudioUsbDevice], current: String?) -> [AudioUsbChoice] {
        var seen = Set<String>()
        var out = attached.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
            .filter { seen.insert($0.id.lowercased()).inserted }
            .map { AudioUsbChoice(id: $0.id.lowercased(), title: "\($0.name) (\($0.id.lowercased()))") }
        if let c = current, !seen.contains(c.lowercased()) { out.append(AudioUsbChoice(id: c, title: "Not connected (\(c))")) }
        return out
    }

    /// The devices the Add menu offers: those present now that the list does not name exactly yet.
    public static func addable(_ devices: [AudioDevice], list: [AudioEntry]) -> [AudioDevice] {
        let taken = Set(list.compactMap { $0.match?.trimmingCharacters(in: .whitespacesAndNewlines) }.compactMap(MonitorMatch.exactText).map(MonitorMatch.fold))
        return devices.filter { !taken.contains(MonitorMatch.fold($0.name)) }
    }
}

extension ConfigPatch {
    /// The file with only the `audio` lists the draft changed rewritten, in the file's own text: every other byte stays as written, the
    /// entries too (a changed entry differs only in what the pane edits). A list left empty is removed, and the `audio` block with it when
    /// nothing else is in it (an unknown key keeps it). Refuses a file with comments, one that is not a JSON object, an `audio` that is not
    /// an object, and a result that would not be a valid config.
    public static func setAudio(_ draft: AudioDraft, in original: Data?) throws -> Data {
        let source = (original?.isEmpty ?? true) ? Data("{}".utf8) : original!
        if ConfigText.hasComments(source) { throw ConfigEditError.invalid("config.json has comments, which this change would remove; edit audio with Open Config File") }
        guard let root = try JSONSerialization.jsonObject(with: ConfigText.relaxed(source)) as? [String: Any] else { throw ConfigEditError.notAnObject }
        var hasBlock = false
        if let raw = root["audio"], !(raw is NSNull) {
            guard raw is [String: Any] else { throw ConfigEditError.invalid("audio must be an object; fix it with Open Config File") }
            hasBlock = true
        }
        var t = Array(source)
        func fail() -> ConfigEditError { .invalid("config.json could not be edited in place; fix it with Open Config File") }
        for d in [AudioDirection.input, .output] where draft.changed(d) {
            let key = AudioDraft.key(d), rows = draft.rows(d)
            if rows.isEmpty {
                if hasBlock { guard JSONTextEdit.put(&t, path: ["audio"], key: key, json: nil) else { throw fail() } }
            } else {
                if !hasBlock { guard JSONTextEdit.put(&t, path: [], key: "audio", json: "{}") else { throw fail() }; hasBlock = true }   // also replaces a null
                let list = "[\n" + rows.map { "      " + $0.raw }.joined(separator: ",\n") + "\n    ]"
                guard JSONTextEdit.put(&t, path: ["audio"], key: key, json: list) else { throw fail() }
            }
        }
        if hasBlock, JSONTextEdit.isEmpty(t, path: ["audio"]) { _ = JSONTextEdit.put(&t, path: [], key: "audio", json: nil) }
        let out = Data(t)
        guard (try? JSONSerialization.jsonObject(with: ConfigText.relaxed(out))) != nil else { throw fail() }
        let c = try JSONDecoder().decode(Config.self, from: ConfigText.relaxed(out))
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        return out
    }
}
