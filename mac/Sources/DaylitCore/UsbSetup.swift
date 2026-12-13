// USB Power setup (macOS only): the decisions behind Settings → USB Power, with no process, file or AppKit. It turns what uhubctl and
// IORegistry show into groups of device rows (one group per hub whose ports can be switched), says which ticked rows cannot be saved
// because their port also carries something that is not ticked, proposes the menu name, and edits the `usbSwitch` block of config.json.
//
// The "can it be saved" answer is `UsbSwitch.sharer`, the same check the write itself uses (`checkWrite`): the pane never keeps a
// second copy of the rule. Running uhubctl and ioreg is in Daylit/UsbSwitchControl.swift; the view is Daylit/UsbSwitchPane.swift.
import Foundation

/// What uhubctl and ioreg show right now, read once for the pane's list.
public struct UsbInventory: Sendable {
    public var hubs: [UsbHub]
    public var seen: [UsbSeen]
    public init(hubs: [UsbHub], seen: [UsbSeen]) { self.hubs = hubs; self.seen = seen }
}

/// The answer to "could this config be switched?": the write's own plan and check run on it. `reason` is the refusal; `foreign` is the
/// device on a switched port that is not ticked, when that is what stopped it.
public struct UsbSaveVerdict: Equatable, Sendable {
    public var reason: String?
    public var foreign: UsbForeign?
    /// Network adapters that go down with this selection (found by the write's own dry run). A warning, never a refusal.
    public var networkAdapters: [UsbNetworkAdapter]
    public init(reason: String? = nil, foreign: UsbForeign? = nil, networkAdapters: [UsbNetworkAdapter] = []) {
        self.reason = reason; self.foreign = foreign; self.networkAdapters = networkAdapters
    }
    public static let ok = UsbSaveVerdict()
}

/// One device in the list.
public struct UsbRow: Equatable, Identifiable, Sendable {
    public var id: String          // where it sits; `missing:<id>` for a configured device that is not connected
    public var deviceID: String    // vendor:product, lowercase
    public var name: String        // the product name, or the ID when none is known
    public var hub: String         // the switchable hub it is behind; "" when not connected
    public var port: Int
    public var isHub: Bool
    public var connected: Bool
    public var network: Bool = false
}

public struct UsbGroup: Equatable, Identifiable, Sendable {
    public var id: String          // the hub's location; "" for devices not connected
    public var title: String
    public var rows: [UsbRow]
}

public struct UsbSetupModel: Equatable, Sendable {
    public var groups: [UsbGroup]
    public var rows: [UsbRow] { groups.flatMap(\.rows) }
}

public enum UsbSetup {
    // MARK: the list

    /// The groups: every device IORegistry lists behind a hub whose ports uhubctl can switch, by that hub; then the configured devices
    /// that are not connected right now (kept, so saving never drops them silently). `monitors` are the connected monitors' names, to
    /// title a hub with the monitor it belongs to.
    public static func model(_ inv: UsbInventory, configured: [String], monitors: [String]) -> UsbSetupModel {
        var byHub: [String: [UsbRow]] = [:]
        var present = Set<String>()
        for s in inv.seen {
            guard let (hub, port) = UsbSwitch.port(above: s.location, in: inv.hubs), hub.ports.contains(where: { $0.number == port }) else { continue }
            present.insert(s.id)
            byHub[hub.location, default: []].append(UsbRow(id: s.location, deviceID: s.id, name: s.name ?? s.id, hub: hub.location, port: port,
                                                          isHub: s.isHub, connected: true, network: s.network))
        }
        var groups: [UsbGroup] = byHub.keys.sorted { $0.compare($1, options: .numeric) == .orderedAscending }.map { hub in
            let rows = byHub[hub]!.sorted { ($0.port, $0.id) < ($1.port, $1.id) }
            return UsbGroup(id: hub, title: title(forHub: hub, seen: inv.seen, monitors: monitors), rows: rows)
        }
        let missing = UsbSwitch.deviceIDs(UsbSwitchConfig(devices: configured)).filter { !present.contains($0) }
        if !missing.isEmpty {
            groups.append(UsbGroup(id: "", title: "Not connected now", rows: missing.map {
                UsbRow(id: "missing:\($0)", deviceID: $0, name: $0, hub: "", port: 0, isHub: false, connected: false)
            }))
        }
        return UsbSetupModel(groups: groups)
    }

    /// The monitor's name when exactly one connected monitor matches a device on the way down to the hub (the hub itself or a hub
    /// above it name their monitor: "DELL U2723QE Hub"); otherwise "Hub 1-1.3".
    public static func title(forHub hub: String, seen: [UsbSeen], monitors: [String]) -> String {
        let chain = seen.filter { hub == $0.location || hub.hasPrefix($0.location + ".") }.compactMap(\.name).map(squash)
        let hits = monitors.filter { m in
            let whole = squash(m)
            let models = m.split(whereSeparator: { $0 == " " }).map(String.init).filter { $0.count >= 4 && $0.contains(where: \.isNumber) }.map(squash)
            return chain.contains { n in (!whole.isEmpty && n.contains(whole)) || models.contains { n.contains($0) } }
        }
        return hits.count == 1 ? hits[0] : "Hub \(hub)"
    }

    private static func squash(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace } }

    // MARK: what the verdict says about a row

    /// The name of the device a refusal blames, for the row caption, when that device sits on this row's own port.
    public static func sharedWith(_ row: UsbRow, ticked: Set<String>, verdict: UsbSaveVerdict, seen: [UsbSeen]) -> String? {
        guard row.connected, ticked.contains(row.deviceID), let f = verdict.foreign, f.hub == row.hub, f.port == row.port else { return nil }
        return seen.first { $0.id == f.id }?.name ?? f.id
    }

    /// The refusal in words a person can act on, and the technical text for a disclosure. A shared port names both devices; any other
    /// reason is already plain and has no detail.
    public static func explain(_ verdict: UsbSaveVerdict, rows: [UsbRow], ticked: Set<String>, seen: [UsbSeen]) -> (summary: String, detail: String?)? {
        guard let why = verdict.reason else { return nil }
        guard let f = verdict.foreign else { return (why, nil) }
        let other = f.name ?? seen.first { $0.id == f.id }?.name ?? f.id
        let mine = rows.filter { $0.connected && $0.hub == f.hub && $0.port == f.port && ticked.contains($0.deviceID) }.map(\.name)
        let who = mine.isEmpty ? "A selected device" : mine.count == 1 ? mine[0] : mine.dropLast().joined(separator: ", ") + " and " + mine[mine.count - 1]
        let mover = mine.count == 1 ? mine[0] : "the selected devices"
        return ("\(who) and \(other) share a power port. Move \(mover) to another port, or select \(other) too to switch them together.", why)
    }

    /// The warning to show before Save: the adapters the dry run found plus any selected row that is itself a network adapter.
    public static func networkWarning(rows: [UsbRow], ticked: Set<String>, verdict: UsbSaveVerdict?) -> String? {
        var all = verdict?.networkAdapters ?? []
        for r in rows where r.connected && r.network && !r.isHub && ticked.contains(r.deviceID) && !all.contains(where: { $0.id == r.deviceID }) {
            all.append(UsbNetworkAdapter(name: r.name, id: r.deviceID, hub: r.hub, port: r.port))
        }
        return UsbSwitch.networkWarning(all)
    }

    /// What to ask before the saved selection is replaced or removed while its ports may be off: the devices that were switched off
    /// would stay without power, and the new config no longer knows their ports. nil when they are on.
    public struct RemovalPrompt: Equatable, Sendable { public var title: String; public var message: String; public var removing: Bool }
    public static func removalPrompt(name: String, state: UsbState?, removing: Bool = true) -> RemovalPrompt? {
        let what = removing ? "removing this switch" : "changing the selection"
        let tail = removing ? "Without the switch, Daylit can no longer turn these devices on." : "Afterwards Daylit can no longer turn the old devices on."
        switch state {
        case .on: return nil
        case .off: return RemovalPrompt(title: "\(name) is off", message: "Turn it back on before \(what)? \(tail)", removing: removing)
        case .mixed: return RemovalPrompt(title: "\(name) is partly off", message: "Turn it back on before \(what)? \(tail)", removing: removing)
        case nil: return RemovalPrompt(title: "Daylit could not check \(name)", message: "Its ports may be off. Turn it on before \(what), or continue anyway.", removing: removing)
        }
    }

    /// The pane's words when the devices could not be listed: a hub that cannot switch ports is a different problem from a read that failed.
    public static func failureSummary(noHub: Bool) -> String {
        noHub ? "No compatible USB hub found. Connect your monitor's USB cable and try again. Some hubs can only switch all their ports together."
              : "Daylit could not read the USB devices (uhubctl or ioreg failed or took too long). Try Again; nothing was switched."
    }

    /// The config as it would be saved: what the file has now (hand-set `hub` and `ports` stay) with these devices. The verdict is asked of this.
    public static func candidate(_ existing: UsbSwitchConfig?, devices: [String], name: String?) -> UsbSwitchConfig {
        var c = existing ?? UsbSwitchConfig()
        c.devices = devices.isEmpty ? nil : devices
        if !devices.isEmpty { let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines); c.name = n.isEmpty ? nil : n }
        return c
    }

    /// Two connected devices with the same vendor:product (hubs excluded: identical hubs are normal). Devices are matched by this ID
    /// alone, so ticking one ticks both; the pane says so.
    public static func duplicates(_ m: UsbSetupModel) -> [String] {
        var count: [String: Int] = [:]
        for r in m.rows where r.connected && !r.isHub { count[r.deviceID, default: 0] += 1 }
        return count.filter { $0.value > 1 }.keys.sorted()
    }

    // MARK: name and saving

    /// The ticked product names, each once, joined with " & ", cut to the longest name the config accepts.
    public static func defaultName(_ names: [String]) -> String {
        var seen = Set<String>()
        let joined = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: " & ")
        return joined.count <= UsbSwitch.maxName ? joined : String(joined.prefix(UsbSwitch.maxName - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The ticked IDs to write: the ones already in the file keep their text and order, new ones follow in the list's order.
    public static func devicesToSave(_ m: UsbSetupModel, ticked: Set<String>, existing: [String]) -> [String] {
        var out = existing.filter { ticked.contains($0.lowercased()) }
        var have = Set(out.map { $0.lowercased() })
        for r in m.rows where ticked.contains(r.deviceID) && have.insert(r.deviceID).inserted { out.append(r.deviceID) }
        return out
    }

    /// The menu line under the name field.
    public static func menuHint(name: String, shortcut: String) -> String {
        "Menu: \(UsbSwitch.menuTitle(name: name.isEmpty ? UsbSwitch.defaultName : name, state: .on)) · Shortcut \(shortcut)"
    }
}

extension ConfigPatch {
    /// The file with only the `usbSwitch` block's `devices` and `name` changed, done in the file's own text: every other byte, including
    /// numbers this code does not own, stays exactly as written. `devices` empty removes `devices` (and `name`, unless the user set
    /// `hub` and `ports` by hand) and then the block itself when nothing is left in it; unknown keys keep the block. Saving never touches
    /// a port. Refuses a file with comments, one that is not a JSON object, a block that is not an object, and a result that would not be a
    /// valid `usbSwitch`.
    public static func setUsbSwitch(devices: [String], name: String?, in original: Data?) throws -> Data {
        let source = (original?.isEmpty ?? true) ? Data("{}".utf8) : original!
        if ConfigText.hasComments(source) { throw ConfigEditError.invalid("config.json has comments, which this change would remove; edit usbSwitch with Open Config File") }
        guard let root = try JSONSerialization.jsonObject(with: ConfigText.relaxed(source)) as? [String: Any] else { throw ConfigEditError.notAnObject }
        var existing: [String: Any] = [:]
        var blockIsNull = false
        if let raw = root["usbSwitch"] {
            if raw is NSNull { blockIsNull = true }
            else if let d = raw as? [String: Any] { existing = d }
            else { throw ConfigEditError.invalid("usbSwitch must be an object; fix it with Open Config File") }
        }
        let hasBlock = root["usbSwitch"] != nil && !blockIsNull
        var t = Array(source)
        let top = ["usbSwitch"]
        func fail() -> ConfigEditError { .invalid("config.json could not be edited in place; fix it with Open Config File") }
        if devices.isEmpty {
            if !hasBlock { if blockIsNull { _ = JSONTextEdit.put(&t, path: [], key: "usbSwitch", json: nil) } }
            else {
                guard JSONTextEdit.put(&t, path: top, key: "devices", json: nil) else { throw fail() }
                if existing["hub"] == nil && existing["ports"] == nil { _ = JSONTextEdit.put(&t, path: top, key: "name", json: nil) }
                if JSONTextEdit.isEmpty(t, path: top) { _ = JSONTextEdit.put(&t, path: [], key: "usbSwitch", json: nil) }
            }
        } else {
            if blockIsNull { _ = JSONTextEdit.put(&t, path: [], key: "usbSwitch", json: nil) }
            if !hasBlock { guard JSONTextEdit.put(&t, path: [], key: "usbSwitch", json: "{}") else { throw fail() } }
            // A device list that already says the same stays as it is, spelling and layout included.
            if (existing["devices"] as? [String]) != devices {
                guard JSONTextEdit.put(&t, path: top, key: "devices", json: "[" + devices.map(JSONTextEdit.jsonString).joined(separator: ", ") + "]") else { throw fail() }
            }
            let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if (existing["name"] as? String) != (n.isEmpty ? nil : n) {
                guard JSONTextEdit.put(&t, path: top, key: "name", json: n.isEmpty ? nil : JSONTextEdit.jsonString(n)) else { throw fail() }
            }
        }
        let out = Data(t)
        guard (try? JSONSerialization.jsonObject(with: ConfigText.relaxed(out))) != nil else { throw fail() }
        let c = try JSONDecoder().decode(Config.self, from: ConfigText.relaxed(out))
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        if !devices.isEmpty, let u = c.usbSwitch, let err = UsbSwitch.validate(u) { throw ConfigEditError.invalid(err) }   // a block left with only the user's own keys is theirs
        return out
    }
}

/// The USB Power selection being edited in Settings: part of the window's draft, so it survives switching pages and counts as an
/// unsaved edit until it is saved or discarded.
public struct UsbDraft: Equatable {
    public var ticked: Set<String> = []
    public var name = ""
    public var nameEdited = false
    public var loadedTicked: Set<String> = []
    public var loadedName = ""
    public init() {}

    /// Starts from what the file says.
    public init(config c: UsbSwitchConfig?) {
        ticked = Set(UsbSwitch.deviceIDs(c ?? UsbSwitchConfig()))
        name = c?.name ?? ""; nameEdited = !name.isEmpty
        loadedTicked = ticked
        loadedName = c?.name ?? ""
    }

    /// The selection, or the name of a non-empty selection, differs from what the file says.
    public var changed: Bool { ticked != loadedTicked || (!ticked.isEmpty && nameEdited && name != loadedName) }

    /// The file now says what the draft says (after a save).
    public mutating func saved(name n: String) {
        loadedTicked = ticked
        if ticked.isEmpty { name = ""; nameEdited = false; loadedName = "" } else { name = n; nameEdited = true; loadedName = n }
    }
}
