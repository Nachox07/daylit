// Default audio devices from ordered lists (windows/Audio.cs is the twin; tests/parity/audio.json holds the shared cases).
// `audio.inputs` and `audio.outputs` are two independent lists in config.json. Daylit makes the first eligible entry of each the default device whenever something
// relevant changed (a device came or went, a USB device attached or left, the lid moved, the Mac woke, the config changed, or
// Daylit's own USB Power switch finished). An entry names a device (`match` as for a monitor, or an exact `uid`) and may carry
// conditions (`when`), so a virtual input follows its real hardware, and the built-in mic is skipped with the lid closed (it is
// cut in hardware). A missing or empty list means Daylit never touches that default.
//
// This file holds the decisions, with no CoreAudio, IOKit or AppKit: the config shape (kept in this one place so it can change),
// its checks, which device an entry names, whether it is eligible and why not, the pick, when to re-pick and how long to settle.
// Reading the devices, listening for changes and setting the default are in Daylit/AudioPriority.swift.
import Foundation

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(_ s: String) { stringValue = s }
}

private extension Decoder {
    /// The keys of this object that `known` does not list: reported by `--check-config`, never a reason to drop the config.
    func unknownKeys(besides known: Set<String>) -> [String]? {
        guard let c = try? container(keyedBy: AnyKey.self) else { return nil }
        let extra = c.allKeys.map(\.stringValue).filter { !known.contains($0) }.sorted()
        return extra.isEmpty ? nil : extra
    }
}

/// Conditions of an entry; all of those given must hold.
public struct AudioWhen: Decodable, Equatable, Sendable {
    public var usb: [String]?        // any of these vendor:product IDs is attached
    public var usbAll: [String]?     // all of them are attached
    public var usbAbsent: [String]?  // none of them is attached
    public var input: String?        // an input matching this name is present
    public var output: String?       // an output matching this name is present
    public var lid: String?          // "open" or "closed"
    public var host: String?         // this computer's name
    var unknownKeys: [String]?
    static let keys: Set<String> = ["usb", "usbAll", "usbAbsent", "input", "output", "lid", "host"]

    public init(usb: [String]? = nil, usbAll: [String]? = nil, usbAbsent: [String]? = nil, input: String? = nil, output: String? = nil, lid: String? = nil, host: String? = nil) {
        self.usb = usb; self.usbAll = usbAll; self.usbAbsent = usbAbsent; self.input = input; self.output = output; self.lid = lid; self.host = host
    }
    public init(from decoder: Decoder) throws {
        enum K: String, CodingKey { case usb, usbAll, usbAbsent, input, output, lid, host }
        let c = try decoder.container(keyedBy: K.self)
        usb = try c.decodeIfPresent([String].self, forKey: .usb); usbAll = try c.decodeIfPresent([String].self, forKey: .usbAll)
        usbAbsent = try c.decodeIfPresent([String].self, forKey: .usbAbsent)
        input = try c.decodeIfPresent(String.self, forKey: .input); output = try c.decodeIfPresent(String.self, forKey: .output)
        lid = try c.decodeIfPresent(String.self, forKey: .lid); host = try c.decodeIfPresent(String.self, forKey: .host)
        unknownKeys = decoder.unknownKeys(besides: Self.keys)
    }
}

/// One line of a list: the device by `match` (a monitor's rule: part of the name, any case; `=Name` for the whole name) or by its
/// exact `uid`, an optional `name` for the log and `--mic`, and optional conditions.
public struct AudioEntry: Decodable, Equatable, Sendable {
    public var name: String?
    public var match: String?
    public var uid: String?
    public var when: AudioWhen?
    var unknownKeys: [String]?
    static let keys: Set<String> = ["name", "match", "uid", "when"]

    public init(name: String? = nil, match: String? = nil, uid: String? = nil, when: AudioWhen? = nil) {
        self.name = name; self.match = match; self.uid = uid; self.when = when
    }
    public init(from decoder: Decoder) throws {
        enum K: String, CodingKey { case name, match, uid, when }
        let c = try decoder.container(keyedBy: K.self)
        name = try c.decodeIfPresent(String.self, forKey: .name); match = try c.decodeIfPresent(String.self, forKey: .match)
        uid = try c.decodeIfPresent(String.self, forKey: .uid); when = try c.decodeIfPresent(AudioWhen.self, forKey: .when)
        unknownKeys = decoder.unknownKeys(besides: Self.keys)
    }
}

/// The `audio` block. `communications` is the Windows-only third list: macOS leaves it alone.
public struct AudioConfig: Decodable, Equatable, Sendable {
    public var inputs: [AudioEntry]?
    public var outputs: [AudioEntry]?
    var unknownKeys: [String]?
    var decodeProblem: String?
    static let keys: Set<String> = ["inputs", "outputs", "communications"]

    public init(inputs: [AudioEntry]? = nil, outputs: [AudioEntry]? = nil) { self.inputs = inputs; self.outputs = outputs }
    /// Never throws: a wrong type anywhere in the block disables it (`validate` reports why) instead of making the whole config unreadable.
    public init(from decoder: Decoder) {
        enum K: String, CodingKey { case inputs, outputs }
        guard let c = try? decoder.container(keyedBy: K.self) else { decodeProblem = "audio must be an object with inputs and outputs lists"; return }
        func list(_ k: K) -> [AudioEntry]? {
            do { return try c.decodeIfPresent([AudioEntry].self, forKey: k) }
            catch { decodeProblem = decodeProblem ?? "audio.\(k.rawValue) is not a list of entries with text for match, uid, name, lists of USB IDs in usb, usbAll and usbAbsent, and text elsewhere in when"; return nil }
        }
        inputs = list(.inputs); outputs = list(.outputs)
        unknownKeys = decoder.unknownKeys(besides: Self.keys)
    }
    public func list(_ d: AudioDirection) -> [AudioEntry] { (d == .input ? inputs : outputs) ?? [] }
}

public enum AudioDirection: String, Equatable, Sendable { case input, output }
public enum AudioTransport: String, Equatable, Sendable { case builtIn, usb, bluetooth, virtual, other }

/// An audio device as CoreAudio lists it, live and with channels in the direction it is listed for.
public struct AudioDevice: Equatable, Sendable {
    public var name: String
    public var uid: String
    public var transport: AudioTransport
    public init(name: String, uid: String, transport: AudioTransport) { self.name = name; self.uid = uid; self.transport = transport }
}

/// Everything a decision reads.
public struct AudioWorld: Equatable, Sendable {
    public var inputs: [AudioDevice]
    public var outputs: [AudioDevice]
    public var usb: Set<String>?     // attached vendor:product IDs, any case; nil when they could not be read
    public var lidClosed: Bool
    public var host: String          // this computer's name
    public init(inputs: [AudioDevice] = [], outputs: [AudioDevice] = [], usb: Set<String>? = [], lidClosed: Bool = false, host: String = "") {
        self.inputs = inputs; self.outputs = outputs; self.usb = usb; self.lidClosed = lidClosed; self.host = host
    }
    func devices(_ d: AudioDirection) -> [AudioDevice] { d == .input ? inputs : outputs }
}

/// What became of one entry: the device it names (when one is found) and whether it can be used now, with the reason if not.
public struct AudioEntryReport: Equatable, Sendable {
    public var index: Int
    public var label: String
    public var device: AudioDevice?
    public var eligible: Bool
    public var why: String
}

public enum AudioDecision: Equatable, Sendable {
    /// Make this device the default; `entry` is its index in the list, `reason` is for the log.
    case use(AudioDevice, entry: Int, reason: String)
    /// Leave the default alone.
    case noChange(reason: String)
}

/// What can make Daylit look again. A change of the default device by itself is not one (AudioScheduler.defaultChanged).
public enum AudioEvent: Equatable, Sendable {
    case start, config, deviceList, usb, lid, host, wake
    /// These look again whatever changed; the others only when a fact a list depends on differs from the last decision.
    var forces: Bool { self == .start || self == .config || self == .wake }
}

public enum AudioPriority {
    /// Why an entry with a USB condition is skipped while the USB devices are unknown: an empty list would satisfy `usbAbsent`.
    public static let usbUnknown = "the USB devices could not be read"

    /// The USB IDs that count as attached: those IOKit lists, without the devices of Daylit's USB Power switch while it knows they are off
    /// (macOS keeps listing a device whose port was powered off). A device switched off by something else may still count as attached.
    /// An unreadable list (nil) stays unknown.
    public static func attached(listed: Set<String>?, switchDevices: [String], switchState: UsbState?) -> Set<String>? {
        guard let listed, switchState == .off else { return listed }
        return listed.subtracting(ids(switchDevices))
    }

    // MARK: config checks

    /// Every problem in the block (empty when fine); unknown keys are problems so a misspelling is not silently ignored.
    public static func validate(_ c: AudioConfig) -> [String] {
        var out: [String] = []
        if let p = c.decodeProblem { return ["config.json: " + p] }
        if let u = c.unknownKeys { out.append("config.json: audio has unknown key\(u.count > 1 ? "s" : "") \(u.joined(separator: ", "))") }
        for d in [AudioDirection.input, .output] {
            for (i, e) in c.list(d).enumerated() { out += validate(e, at: "config.json: audio.\(d.rawValue)s entry \(i + 1)") }
        }
        return out
    }

    static func validate(_ e: AudioEntry, at: String) -> [String] {
        var out: [String] = []
        if let u = e.unknownKeys { out.append("\(at) has unknown key\(u.count > 1 ? "s" : "") \(u.joined(separator: ", "))") }
        let m = e.match?.trimmingCharacters(in: .whitespacesAndNewlines), u = e.uid?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (m == nil) == (u == nil) { out.append("\(at) needs either match or uid") }
        else if let m, m.isEmpty || MonitorMatch.exactText(m)?.isEmpty == true { out.append("\(at): match is empty") }
        else if let u, u.isEmpty { out.append("\(at): uid is empty") }
        guard let w = e.when else { return out }
        if let u = w.unknownKeys { out.append("\(at): when has unknown key\(u.count > 1 ? "s" : "") \(u.joined(separator: ", "))") }
        for (key, ids) in [("usb", w.usb), ("usbAll", w.usbAll), ("usbAbsent", w.usbAbsent)] {
            guard let ids else { continue }
            if ids.isEmpty { out.append("\(at): when.\(key) is empty: leave it out, or list vendor:product IDs like 0fd9:0070") }
            else if let bad = ids.first(where: { !UsbSwitch.isDeviceID($0.trimmingCharacters(in: .whitespaces)) }) {
                out.append("\(at): when.\(key) \"\(bad)\" is not a vendor:product ID like 0fd9:0070")
            }
        }
        for (key, v) in [("input", w.input), ("output", w.output), ("host", w.host)] {
            if let v, v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (key != "host" && MonitorMatch.exactText(v.trimmingCharacters(in: .whitespacesAndNewlines))?.isEmpty == true) {
                out.append("\(at): when.\(key) is empty")
            }
        }
        if let l = w.lid, l != "open", l != "closed" { out.append("\(at): when.lid must be \"open\" or \"closed\"") }
        return out
    }

    // MARK: decisions

    static func ids(_ l: [String]) -> Set<String> { Set(l.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }) }
    static func named(_ devices: [AudioDevice], _ match: String) -> Bool { devices.contains { MonitorMatch.best(name: $0.name, matches: [match]) != nil } }

    /// The first condition of `when` that does not hold, or nil. `own` is the candidate's UID: a device never satisfies its own
    /// "another device is present" condition.
    static func failedCondition(_ w: AudioWhen, _ world: AudioWorld, excluding own: String?) -> String? {
        if world.usb == nil && (w.usb != nil || w.usbAll != nil || w.usbAbsent != nil) { return usbUnknown }
        let attached = ids(Array(world.usb ?? []))
        if let u = w.usb, attached.isDisjoint(with: ids(u)) { return "none of \(u.joined(separator: ", ")) is attached" }
        if let u = w.usbAll, !ids(u).isSubset(of: attached) { return "not all of \(u.joined(separator: ", ")) are attached" }
        if let u = w.usbAbsent, !attached.isDisjoint(with: ids(u)) { return "one of \(u.joined(separator: ", ")) is attached" }
        if let i = w.input, !named(world.inputs.filter { $0.uid != own }, i) { return "no other input matching \"\(i)\" is present" }
        if let o = w.output, !named(world.outputs.filter { $0.uid != own }, o) { return "no other output matching \"\(o)\" is present" }
        if let l = w.lid, (l == "closed") != world.lidClosed { return "the lid is \(world.lidClosed ? "closed" : "open")" }
        if let h = w.host, MonitorMatch.fold(h) != MonitorMatch.fold(world.host) { return "this computer is not \"\(h)\"" }
        return nil
    }

    /// One report per entry, in list order.
    public static func report(_ d: AudioDirection, list: [AudioEntry], world: AudioWorld) -> [AudioEntryReport] {
        let devices = world.devices(d)
        return list.enumerated().map { (i, e) in
            let label = e.name ?? e.match ?? e.uid ?? "entry \(i + 1)"
            func r(_ dev: AudioDevice?, _ ok: Bool, _ why: String) -> AudioEntryReport { AudioEntryReport(index: i, label: label, device: dev, eligible: ok, why: why) }
            let found: [AudioDevice]
            if let u = e.uid { found = devices.filter { $0.uid == u.trimmingCharacters(in: .whitespacesAndNewlines) } }
            else if let m = e.match { found = devices.filter { MonitorMatch.best(name: $0.name, matches: [m]) != nil } }
            else { found = [] }
            if found.isEmpty { return r(nil, false, "no live \(d.rawValue) device matches") }
            if found.count > 1 { return r(nil, false, "ambiguous: matches \(found.map(\.name).joined(separator: ", ")); use =Name or uid") }
            let dev = found[0]
            if let w = e.when, let why = failedCondition(w, world, excluding: dev.uid) { return r(dev, false, why) }
            if d == .input && dev.transport == .builtIn && world.lidClosed { return r(dev, false, "built-in microphone is off while the lid is closed") }
            return r(dev, true, "eligible")
        }
    }

    /// The pick: the first eligible entry. Already the default, or no eligible entry, changes nothing.
    public static func decide(_ d: AudioDirection, list: [AudioEntry], world: AudioWorld, currentUID: String?) -> AudioDecision {
        guard let first = report(d, list: list, world: world).first(where: \.eligible), let dev = first.device else {
            return .noChange(reason: "no entry has an eligible device")
        }
        if dev.uid == currentUID { return .noChange(reason: "\(dev.name) is already the default") }
        return .use(dev, entry: first.index, reason: "entry \(first.index + 1) \"\(first.label)\"")
    }

    /// The one log line for a change; `from` is nil when nothing was the default.
    public static func logLine(_ d: AudioDirection, from: String?, to: AudioDevice, reason: String) -> String {
        "audio: \(d.rawValue) \(from ?? "none") → \(to.name) (\(reason))"
    }

    /// The one log line for a direction that stays put because no entry is eligible, with each entry's reason (the ones `--mic` prints).
    /// Nil when an entry is eligible (staying then is normal) or the list is empty (Daylit does not manage that direction).
    public static func stayLine(_ d: AudioDirection, current: String?, reports: [AudioEntryReport]) -> String? {
        guard !reports.isEmpty, !reports.contains(where: \.eligible) else { return nil }
        let why = reports.map { "\($0.label): \($0.why)" }.joined(separator: "; ")
        guard let current else { return "audio: no default \(d.rawValue) and nothing is ready (\(why))" }
        return "audio: \(d.rawValue) stays on \(current) — nothing else is ready (\(why))"
    }
}
