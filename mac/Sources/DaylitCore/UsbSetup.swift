// USB switch setup (macOS only): the decisions behind Settings → USB Switch, with no process, file or AppKit. It turns what uhubctl and
// IORegistry show into groups of device rows (one group per hub whose ports can be switched), says which ticked rows cannot be saved
// because their port also carries something that is not ticked, proposes the menu name, and edits the `usbSwitch` block of config.json.
//
// The "can it be saved" answer is `UsbSwitch.sharer`, the same check the write itself uses (`checkWrite`): the pane never keeps a
// second copy of the rule. Running uhubctl and ioreg is in Daylit/UsbSwitchControl.swift; the view is Daylit/UsbSwitchPane.swift.
import Foundation

/// What uhubctl and ioreg show right now, read once for the pane. `dry` holds uhubctl's own answer to each port's command without
/// `-a` (every hub and port it would act on, the companion USB3 half too), keyed by `key(hub:port:)`.
public struct UsbInventory: Sendable {
    public var hubs: [UsbHub]
    public var seen: [UsbSeen]
    public var dry: [String: [UsbHub]]
    public init(hubs: [UsbHub], seen: [UsbSeen], dry: [String: [UsbHub]] = [:]) { self.hubs = hubs; self.seen = seen; self.dry = dry }
    public static func key(hub: String, port: Int) -> String { "\(hub)#\(port)" }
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
                                                          isHub: s.isHub, connected: true))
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

    // MARK: row states

    /// What stops a ticked row from being saved: the other device on its switchable port that is not ticked, by its name. Asked of
    /// `UsbSwitch.sharer`, the check the write itself makes. A row that is not ticked, or not connected, has nothing to say.
    public static func sharedWith(_ row: UsbRow, ticked: Set<String>, inventory inv: UsbInventory) -> String? {
        guard row.connected, ticked.contains(row.deviceID) else { return nil }
        let t = UsbTarget(hub: row.hub, ports: [row.port])
        let dry = inv.dry[UsbInventory.key(hub: row.hub, port: row.port)]
            ?? inv.hubs.filter { $0.location == row.hub }.map { UsbHub(location: $0.location, ports: $0.ports.filter { $0.number == row.port }) }
        guard let f = UsbSwitch.sharer(t, dryRun: dry, devices: Array(ticked), seen: inv.seen) else { return nil }
        return inv.seen.first { $0.id == f.id }?.name ?? f.id
    }

    /// Every ticked row that cannot be saved, by row id, with the name it shares its port with.
    public static func blocked(_ m: UsbSetupModel, ticked: Set<String>, inventory: UsbInventory) -> [String: String] {
        var out: [String: String] = [:]
        for r in m.rows { if let n = sharedWith(r, ticked: ticked, inventory: inventory) { out[r.id] = n } }
        return out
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
    /// The file with only the `usbSwitch` block's `devices` and `name` changed. `devices` empty removes the whole block, unless the
    /// user set `hub` and `ports` by hand: then only `devices` goes, and `hub`, `ports`, `name` and any other key stay. Nothing else in
    /// the file changes; comments are not kept (check ConfigText.hasComments first). Saving never touches a port. Throws when the file is
    /// not a JSON object, the block is not an object, or the result would not be a valid `usbSwitch`.
    public static func setUsbSwitch(devices: [String], name: String?, in original: Data?) throws -> Data {
        var root: [String: Any] = [:]
        if let d = original, !d.isEmpty {
            guard let o = try JSONSerialization.jsonObject(with: ConfigText.relaxed(d)) as? [String: Any] else { throw ConfigEditError.notAnObject }
            root = o
        }
        var usb: [String: Any] = [:]
        if let raw = root["usbSwitch"], !(raw is NSNull) {
            guard let d = raw as? [String: Any] else { throw ConfigEditError.invalid("usbSwitch must be an object; fix it with Open Config File") }
            usb = d
        }
        if devices.isEmpty {
            usb["devices"] = nil
            if usb["hub"] == nil && usb["ports"] == nil { usb = [:] }
        } else {
            usb["devices"] = devices
            let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            usb["name"] = n.isEmpty ? nil : n
        }
        root["usbSwitch"] = usb.isEmpty ? nil : usb
        root = asTyped(root) as? [String: Any] ?? root
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let c = try JSONDecoder().decode(Config.self, from: out)
        if let err = c.validate() { throw ConfigEditError.invalid(err) }
        if let u = c.usbSwitch, let err = UsbSwitch.validate(u) { throw ConfigEditError.invalid(err) }
        return out
    }
}
