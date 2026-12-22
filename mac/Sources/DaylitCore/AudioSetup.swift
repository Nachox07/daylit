// Settings → Audio (the config key is `audio`; windows/AudioSetup.cs is the twin): the two ordered lists as the window edits them, with no CoreAudio or SwiftUI.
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
    /// The entry or its `when` has a key twice: an edit would change only the first, so the pane leaves such an entry alone (read-only,
    /// kept as written) and reports it.
    public var hasRepeatedKeys: Bool {
        let t = Array(raw.utf8)
        return JSONTextEdit.hasRepeatedKeys(t, path: []) || JSONTextEdit.hasRepeatedKeys(t, path: ["when"])
    }
}

/// What the window shows next to an entry.
public enum AudioRowStatus: Equatable, Sendable {
    /// The device is the actual default now.
    case inUse
    /// Daylit's choice from this list, not the default yet (or the default was set by hand to another device).
    case pick
    case ready
    case skipped(String)
    public var text: String {
        switch self {
        case .inUse: "In use"
        case .pick: "Daylit's pick"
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
    /// The file's audio block, as it is now, cannot be edited here (set by `useFile`): the drafts are kept, and saving them is refused.
    public private(set) var fileProblem: String?
    /// Any edit was made since the file was read, even one undone since: the window refuses a commented file for the rest of the session.
    public private(set) var touched = false
    private var blockUnknown: [String]?   // keys of the file's audio block that nothing knows: they make Daylit ignore the whole block

    /// What makes Daylit ignore the whole `audio` block as it would be saved now (an invalid condition, an unknown key): the same checks as
    /// `--check-config`. While there is one, the lists' status is not shown, as nothing is applied.
    public func problems() -> [String] {
        var c = AudioConfig(inputs: inputs.isEmpty ? nil : entries(.input), outputs: outputs.isEmpty ? nil : entries(.output))
        c.unknownKeys = blockUnknown
        var out = AudioPriority.validate(c)
        for d in [AudioDirection.input, .output] {
            for (i, r) in rows(d).enumerated() where r.hasRepeatedKeys { out.append("config.json: audio.\(Self.key(d)) entry \(i + 1) has a key more than once") }
        }
        return out
    }

    /// "Use the File's" for some lists: those lists become what `data` has now, the other list keeps its edits.
    public mutating func useFile(_ keys: [String], from data: Data?) {
        let fresh = AudioDraft(file: data)
        fileProblem = fresh.problem
        if fresh.problem != nil { return }   // neither list is replaced: the edits stay, and cannot be saved until the file is fixed
        if keys.contains(Self.key(.input)) { inputs = fresh.inputs; loadedInputs = fresh.loadedInputs }
        if keys.contains(Self.key(.output)) { outputs = fresh.outputs; loadedOutputs = fresh.loadedOutputs }
        blockUnknown = fresh.blockUnknown
    }

    public init() {}

    /// Starts from the file's text.
    public init(file data: Data?) {
        guard let data, !data.isEmpty else { return }
        let relaxed = ConfigText.relaxed(data)
        // The entries' text comes from the file's own bytes (a trailing comma inside an entry stays); only decoding uses the relaxed copy.
        // A file with comments cannot be saved by this pane anyway, so its text is read relaxed.
        let text = ConfigText.hasComments(data) ? Array(relaxed) : Array(data)
        guard let root = (try? JSONSerialization.jsonObject(with: relaxed)) as? [String: Any],   // an unreadable file: the window's own banner says so
              let raw = root["audio"], !(raw is NSNull) else { return }
        func fail(_ why: String) { problem = why + "; fix it with Open Config File."; inputs = []; outputs = []; loadedInputs = []; loadedOutputs = [] }
        guard let block = raw as? [String: Any] else { fail("audio in config.json is not an object"); return }
        if let dup = ConfigPatch.duplicateKey(text, keys: [Self.key(.input), Self.key(.output)]) { fail("\(dup) appears more than once in config.json"); return }
        if let c = try? JSONDecoder().decode(AudioConfig.self, from: Data(JSONSerialization.data(withJSONObject: block))) { blockUnknown = c.unknownKeys }
        for d in [AudioDirection.input, .output] {
            let key = Self.key(d)
            guard let v = block[key], !(v is NSNull) else { continue }
            guard v is [Any], let texts = JSONTextEdit.elements(text, path: ["audio"], key: key) else { fail("audio.\(key) in config.json is not a list"); return }
            var rows: [AudioRow] = []
            for (i, t) in texts.enumerated() {
                guard let e = Self.decode(t) else { fail("audio.\(key) entry \(i + 1) in config.json cannot be read"); return }
                rows.append(AudioRow(raw: t, entry: e))
            }
            if d == .input { inputs = rows; loadedInputs = texts } else { outputs = rows; loadedOutputs = texts }
        }
    }

    /// An entry's text as an entry (trailing commas, which the file may have, are fine).
    static func decode(_ raw: String) -> AudioEntry? { try? JSONDecoder().decode(AudioEntry.self, from: ConfigText.relaxed(Data(raw.utf8))) }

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
        touched = true
        if d == .input { f(&inputs) } else { f(&outputs) }
    }

    /// Adds the device that is present now, by its exact name, at the end of the list.
    public mutating func add(_ d: AudioDirection, deviceName: String) {
        let raw = "{ \"match\": \(JSONTextEdit.jsonString("=" + deviceName)) }"
        guard let e = Self.decode(raw) else { return }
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
        guard rows(d).indices.contains(i), !rows(d)[i].hasRepeatedKeys else { return }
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
        guard let e = Self.decode(raw) else { return }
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

    /// In use (usable, and its device is the actual default), Daylit's pick (the first usable entry, when it is not the default), Ready
    /// (usable, further down), or Skipped with the reason `Daylit --mic` gives.
    public static func statuses(_ reports: [AudioEntryReport], currentUID: String?) -> [AudioRowStatus] {
        var picked = false
        return reports.map { r in
            guard r.eligible else { return .skipped(r.why) }
            let first = !picked
            picked = true
            if let d = r.device, d.uid == currentUID { return .inUse }
            return first ? .pick : .ready
        }
    }

    /// The settings of an entry the pane does not edit, by the name they have in the file. They are kept as they are on save.
    public static func extras(_ r: AudioRow) -> [String] { extras(r.entry) + (r.hasRepeatedKeys ? ["repeated keys"] : []) }

    static func extras(_ e: AudioEntry) -> [String] {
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
    public static func usbEditable(_ r: AudioRow) -> Bool { usbEditable(r.entry) && !r.hasRepeatedKeys }
    /// Trimmed and lowercase, as the runtime compares IDs; the file keeps its own spelling until the picker changes it.
    public static func usbID(_ e: AudioEntry) -> String? { e.when?.usb?.first.map(normalized) }
    static func normalized(_ id: String) -> String { id.trimmingCharacters(in: .whitespaces).lowercased() }

    /// The picker's choices: the USB devices attached now by name, and the entry's current device even when it is not attached.
    public static func usbChoices(attached: [AudioUsbDevice], current: String?) -> [AudioUsbChoice] {
        var seen = Set<String>()
        var out = attached.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
            .filter { seen.insert(normalized($0.id)).inserted }
            .map { AudioUsbChoice(id: normalized($0.id), title: "\($0.name) (\(normalized($0.id)))") }
        if let c = current.map(normalized), !seen.contains(c) { out.append(AudioUsbChoice(id: c, title: "Not connected (\(c))")) }
        return out
    }

    /// The devices the Add menu offers: those present now that the list does not name exactly yet.
    public static func addable(_ devices: [AudioDevice], list: [AudioEntry]) -> [AudioDevice] {
        let taken = Set(list.compactMap { $0.match?.trimmingCharacters(in: .whitespacesAndNewlines) }.compactMap(MonitorMatch.exactText).map(MonitorMatch.fold))
        return devices.filter { !taken.contains(MonitorMatch.fold($0.name)) }
    }
}

extension ConfigPatch {
    /// The first of `keys` (or `audio`) that appears twice in its object: an edit would change only the first, and Daylit reads the last.
    static func duplicateKey(_ text: [UInt8], keys: [String]) -> String? {
        if JSONTextEdit.count(text, path: [], key: "audio") > 1 { return "audio" }
        return keys.first { JSONTextEdit.count(text, path: ["audio"], key: $0) > 1 }.map { "audio.\($0)" }
    }

    /// Refuses, before anything is written, a file the audio lists cannot be edited in: one with comments (an edit elsewhere in the same
    /// save would already have removed them) or with a repeated `audio`, `inputs` or `outputs` key. The window asks this first when the
    /// Audio lists have edits, whatever else is saved with them.
    public static func checkAudioEditable(in data: Data?) throws {
        guard let data, !data.isEmpty else { return }
        if ConfigText.hasComments(data) { throw ConfigEditError.invalid("config.json has comments, which this change would remove; edit audio with Open Config File") }
        if let dup = duplicateKey(Array(data), keys: ["inputs", "outputs"]) { throw ConfigEditError.invalid("\(dup) appears more than once in config.json; fix it with Open Config File") }
    }

    /// The file with only the `audio` lists the draft changed rewritten, in the file's own text: every other byte stays as written, the
    /// entries too (a changed entry differs only in what the pane edits). A list left empty is removed, and the `audio` block with it when
    /// nothing else is in it (an unknown key keeps it). Refuses a file with comments, one that is not a JSON object, an `audio` that is not
    /// an object, and a result that would not be a valid config.
    public static func setAudio(_ draft: AudioDraft, in original: Data?) throws -> Data {
        if let p = draft.fileProblem { throw ConfigEditError.invalid("the audio block in config.json changed and cannot be edited here: \(p)") }
        let source = (original?.isEmpty ?? true) ? Data("{}".utf8) : original!
        try checkAudioEditable(in: source)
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
