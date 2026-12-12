// USB Power (macOS only; the config key stays `usbSwitch` and the flag `--usb`): one menu item, one shortcut and `Daylit --usb`
// switch the USB power of a few devices (a mic and a webcam on a monitor's hub, say) off and back on together, without touching
// the rest of the hub. A port that also carries something that is not selected is refused; a network adapter that goes down with
// the selection is warned about (never blocked).
// This file holds the decisions, with no process, file or AppKit: the `usbSwitch` config block and its checks, the parser for
// `uhubctl`'s status text, the decoder for IORegistry location IDs, which hub port a device sits behind, and what state the
// ports are in. Running uhubctl and ioreg, and the remembered mapping's file, are in Daylit/UsbSwitchControl.swift.
//
// Why a mapping that is remembered: uhubctl lists no device on a port that is off, and IORegistry can keep listing a device
// whose port is off, so neither says where a device is once it is off. The mapping is found while the devices are on and kept.
import Foundation

/// The `usbSwitch` block of config.json. Either `devices` (vendor:product IDs, found by Daylit) or an explicit `hub` and `ports`
/// for when the devices cannot be seen; with both, the explicit pair wins.
public struct UsbSwitchConfig: Decodable, Equatable, Sendable {
    public var name: String?
    public var devices: [String]?
    public var hub: String?
    public var ports: [WholeNumber]?
    public init(name: String? = nil, devices: [String]? = nil, hub: String? = nil, ports: [Int]? = nil) {
        self.name = name; self.devices = devices; self.hub = hub; self.ports = ports?.map { WholeNumber(value: $0) }
    }
}

extension WholeNumber {
    init(value: Int) { self.value = value }
}

/// One port as `uhubctl` lists it.
public struct UsbPort: Equatable, Sendable {
    public var number: Int
    /// uhubctl's own word: `power` in the flags is on, `off` is off. The port's state, not whether a device is listed.
    public var powered: Bool
    /// The device on the port while it is on, as `0fd9:0070`; nil for an empty or an off port.
    public var device: String?
    /// The device is a hub (its description says `N ports`): a connector, not something to protect.
    public var deviceIsHub: Bool
    public init(number: Int, powered: Bool, device: String?, deviceIsHub: Bool) { self.number = number; self.powered = powered; self.device = device; self.deviceIsHub = deviceIsHub }
}

/// A hub `uhubctl` can switch the ports of (it lists only those).
public struct UsbHub: Equatable, Sendable {
    public var location: String
    public var ports: [UsbPort]
    public init(location: String, ports: [UsbPort]) { self.location = location; self.ports = ports }
}

/// A device in IORegistry: its ID, where it sits (`1-1.3.2.4`), whether it is a hub and its product name (for the setup pane only).
public struct UsbSeen: Equatable, Sendable {
    public var id: String
    public var location: String
    public var isHub: Bool
    public var name: String?
    /// A network adapter (Ethernet, Wi-Fi dongle, tethering): see `isNetworkAdapter`. Set from a second ioreg read.
    public var network: Bool
    public init(id: String, location: String, isHub: Bool, name: String? = nil, network: Bool = false) {
        self.id = id; self.location = location; self.isHub = isHub; self.name = name; self.network = network
    }
}

/// A network adapter that would lose power with a selection.
public struct UsbNetworkAdapter: Equatable, Sendable {
    public var name: String
    public var id: String
    public var hub: String
    public var port: Int
    public init(name: String, id: String, hub: String, port: Int) { self.name = name; self.id = id; self.hub = hub; self.port = port }
}

/// What IORegistry shows about one USB device and what hangs below it, for `isNetworkAdapter`.
public struct UsbNetworkSignals: Equatable, Sendable {
    /// bInterfaceClass and bInterfaceSubClass of each interface.
    public var interfaces: [[Int]]
    /// IOObjectClass of everything below the device (`IOEthernetInterface` is a network port macOS created for it).
    public var classNames: [String]
    /// CFBundleIdentifier of the drivers below the device.
    public var bundles: [String]
    public init(interfaces: [[Int]] = [], classNames: [String] = [], bundles: [String] = []) { self.interfaces = interfaces; self.classNames = classNames; self.bundles = bundles }
}

/// Something on a switchable port that is not one of the configured devices.
public struct UsbForeign: Equatable, Sendable {
    public var hub: String
    public var port: Int
    public var id: String
    /// The device's product name when it is known, for messages a person reads.
    public var name: String?
    public init(hub: String, port: Int, id: String, name: String? = nil) { self.hub = hub; self.port = port; self.id = id; self.name = name }
    var text: String { "port \(port) of hub \(hub) also carries \(id), which is not in usbSwitch.devices" }
}

/// Ports to switch on one hub.
public struct UsbTarget: Codable, Equatable, Sendable {
    public var hub: String
    public var ports: [Int]
    public init(hub: String, ports: [Int]) { self.hub = hub; self.ports = ports }
}

public enum UsbState: Equatable, Sendable { case on, off, mixed }

public enum UsbResolve: Equatable {
    case targets([UsbTarget])
    /// These configured devices are not listed right now (unplugged, or unreadable): use what was remembered.
    case notSeen([String])
    /// Switching would take something else down, or the device is behind no hub that can switch it.
    case refused(String)
    /// The same, because the port also carries a device that is not selected: the device is kept so the pane can name it.
    case refusedShared(String, UsbForeign)
}

/// What was learned while the devices were on: for these devices, these ports.
public struct UsbRemembered: Codable, Equatable {
    public var devices: [String]
    public var targets: [UsbTarget]
    public init(devices: [String], targets: [UsbTarget]) { self.devices = devices; self.targets = targets }
}

public enum UsbSwitch {
    public static let defaultName = "USB devices"
    public static let maxName = 40
    public static let usage = "usage: Daylit --usb status | off | on   (USB Power: switches the USB devices named in config.json → usbSwitch)"

    // MARK: config

    /// The name for the menu and the log.
    public static func displayName(_ c: UsbSwitchConfig) -> String {
        let t = (c.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? defaultName : t
    }

    /// `0fd9:0070`: four hex digits, a colon, four hex digits. Checked by hand (see Config.isEntityId for why).
    public static func isDeviceID(_ s: String) -> Bool {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        let hex = Set("0123456789abcdefABCDEF")
        return parts.count == 2 && parts.allSatisfy { $0.count == 4 && $0.allSatisfy(hex.contains) }
    }

    /// `1-1.3`: the bus, a dash, then the port numbers down the tree.
    public static func isHubLocation(_ s: String) -> Bool {
        let bus = s.split(separator: "-", omittingEmptySubsequences: false)
        guard bus.count == 2, let tree = bus.last else { return false }
        let parts = [bus[0]] + tree.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    public static let portRange = 1...32

    /// First problem in the block, or nil. The ports are the user's to name: there is no way to know what else is on a port.
    public static func validate(_ c: UsbSwitchConfig) -> String? {
        let at = "config.json: usbSwitch "
        if let n = c.name, n.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return at + "name has a control character" }
        if displayName(c).count > maxName { return at + "name is at most \(maxName) characters" }
        let explicit = c.hub != nil || c.ports != nil
        if explicit {
            guard let h = c.hub, isHubLocation(h) else { return at + "hub is a location like 1-1.3 (uhubctl's)" }
            guard let p = c.ports, !p.isEmpty, p.allSatisfy({ $0.value.map(portRange.contains) == true }) else {
                return at + "ports is a list of port numbers, \(portRange.lowerBound) to \(portRange.upperBound)"
            }
            return nil
        }
        guard let d = c.devices, !d.isEmpty else { return at + "needs devices (vendor:product IDs like 0fd9:0070) or a hub and ports" }
        if let bad = d.first(where: { !isDeviceID($0) }) { return at + "device \"\(bad)\" is not a vendor:product ID like 0fd9:0070" }
        return nil
    }

    /// The configured IDs, lowercase, once each, in order.
    public static func deviceIDs(_ c: UsbSwitchConfig) -> [String] {
        var seen = Set<String>()
        return (c.devices ?? []).map { $0.lowercased() }.filter { seen.insert($0).inserted }
    }

    /// The explicit hub and ports, when the block has them (and so ignores `devices`).
    public static func explicitTarget(_ c: UsbSwitchConfig) -> UsbTarget? {
        guard let h = c.hub, let p = c.ports, isHubLocation(h) else { return nil }
        return UsbTarget(hub: h, ports: Array(Set(p.compactMap(\.value))).sorted())
    }

    // MARK: uhubctl

    /// The hubs and ports in `uhubctl`'s status text (`Current status for hub 1-1.3 [vid:pid …, 4 ports, ppps]`, then one
    /// `  Port N: 0503 power … [vid:pid …]` line per port). Lines it does not know are skipped; a port line before any hub too.
    public static func parseStatus(_ text: String) -> [UsbHub] {
        var hubs: [UsbHub] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Current status for hub ") {
                let loc = line.dropFirst("Current status for hub ".count).prefix { $0 != " " }
                if isHubLocation(String(loc)) { hubs.append(UsbHub(location: String(loc), ports: [])) } else { hubs.append(UsbHub(location: "", ports: [])) }
            } else if line.hasPrefix("Port "), !hubs.isEmpty, hubs[hubs.count - 1].location != "", let p = parsePort(line) {
                hubs[hubs.count - 1].ports.append(p)
            }
        }
        return hubs.filter { $0.location != "" }
    }

    private static func parsePort(_ line: String) -> UsbPort? {
        // "Port 3: 0103 power enable connect [0fd9:0070 Elgato Systems Elgato Wave:3 SERIAL]"
        let afterPort = line.dropFirst("Port ".count)
        guard let colon = afterPort.firstIndex(of: ":"), let n = Int(afterPort[..<colon]), n > 0 else { return nil }
        let rest = afterPort[afterPort.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        let bracket = rest.firstIndex(of: "[")
        let flags = (bracket.map { String(rest[..<$0]) } ?? rest).split(separator: " ").map(String.init)
        guard flags.count >= 1, flags[0].count == 4, flags[0].allSatisfy(\.isHexDigit) else { return nil }
        var device: String?, isHub = false
        if let b = bracket, let close = rest.lastIndex(of: "]"), b < close {
            let inside = rest[rest.index(after: b)..<close]
            let id = String(inside.prefix { $0 != " " }).lowercased()
            if isDeviceID(id) { device = id }
            isHub = inside.range(of: #", \d+ ports"#, options: .regularExpression) != nil
        }
        return UsbPort(number: n, powered: flags.contains("power") && !flags.contains("off"), device: device, deviceIsHub: isHub)
    }

    /// The arguments for one hub: exactly this hub and these ports. Never `-R` (it resets the hub's other ports) and never a
    /// port that was not asked for.
    public static func arguments(_ t: UsbTarget, on: Bool) -> [String] {
        ["-l", t.hub, "-p", t.ports.map(String.init).joined(separator: ","), "-a", on ? "on" : "off"]
    }

    /// The state of the target ports from the current status, or why it cannot be told.
    public static func state(of targets: [UsbTarget], in hubs: [UsbHub]) -> Result<UsbState, UsbProblem> {
        var on = 0, off = 0
        for t in targets {
            guard let h = hubs.first(where: { $0.location == t.hub }) else {
                return .failure(UsbProblem("uhubctl does not list hub \(t.hub): it is unplugged, or it cannot switch its ports"))
            }
            for p in t.ports {
                guard let port = h.ports.first(where: { $0.number == p }) else { return .failure(UsbProblem("hub \(t.hub) has no port \(p)")) }
                if port.powered { on += 1 } else { off += 1 }
            }
        }
        return .success(off == 0 ? .on : on == 0 ? .off : .mixed)
    }

    public struct UsbProblem: Error, Equatable {
        public let text: String
        /// The unselected device on a selected port, when that is the problem.
        public let foreign: UsbForeign?
        /// uhubctl answered but lists no hub whose ports can be switched (as opposed to a read that failed).
        public let noHub: Bool
        public init(_ t: String, foreign: UsbForeign? = nil, noHub: Bool = false) { text = t; self.foreign = foreign; self.noHub = noHub }
    }

    // MARK: IORegistry

    /// `1-1.3.2.4` for the location ID `0x01132400`: the top byte is the bus, then one nibble per hop down the tree, up to the
    /// first zero. nil for a root (no hop).
    public static func location(ofLocationID id: UInt32) -> String? {
        var hops: [String] = []
        for shift in stride(from: 20, through: 0, by: -4) {
            let n = (id >> UInt32(shift)) & 0xF
            if n == 0 { break }
            hops.append(String(n))
        }
        return hops.isEmpty ? nil : "\(id >> 24)-" + hops.joined(separator: ".")
    }

    /// The devices in `ioreg -p IOUSB -l -a` (its property list): every entry with a vendor, a product and a location.
    public static func parseIORegistry(_ data: Data) -> [UsbSeen]? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil), root is [Any] || root is [String: Any] else { return nil }
        var out: [UsbSeen] = []
        func walk(_ x: Any) {
            if let list = x as? [Any] { list.forEach(walk); return }
            guard let d = x as? [String: Any] else { return }
            if let v = d["idVendor"] as? Int, let p = d["idProduct"] as? Int, let l = d["locationID"] as? Int,
               (0...0xFFFF).contains(v), (0...0xFFFF).contains(p), (0...Int(UInt32.max)).contains(l),
               let loc = location(ofLocationID: UInt32(l)) {
                let name = ((d["USB Product Name"] as? String) ?? (d["kUSBProductString"] as? String) ?? (d["IORegistryEntryName"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(UsbSeen(id: String(format: "%04x:%04x", v, p), location: loc, isHub: (d["bDeviceClass"] as? Int) == 9,
                                   name: name?.isEmpty == false ? name : nil))
            }
            if let kids = d["IORegistryEntryChildren"] { walk(kids) }
        }
        walk(root)
        return out
    }

    // MARK: which port

    /// The nearest hub that can switch ports above this location, and the port of it the location is behind: for
    /// `1-1.3.2.4` with hubs `1-1.3` and `1-1`, port 2 of `1-1.3`. Matching is by whole hops (`1-1` is not above `1-10.2`).
    public static func port(above location: String, in hubs: [UsbHub]) -> (hub: UsbHub, port: Int)? {
        guard let hub = hubs.filter({ location.hasPrefix($0.location + ".") }).max(by: { $0.location.count < $1.location.count }) else { return nil }
        let hop = location.dropFirst(hub.location.count + 1).prefix { $0 != "." }
        guard let n = Int(hop) else { return nil }
        return (hub, n)
    }

    /// Something other than the configured devices on any of these hubs' listed ports: a device that would go down with them.
    /// Hubs are only connectors. Both the device uhubctl shows on a port and everything IORegistry lists below it count.
    static func foreignDevice(in affected: [UsbHub], devices: [String], seen: [UsbSeen], all: [UsbHub] = []) -> String? {
        foreignMatch(in: affected, devices: devices, seen: seen, all: all)?.text
    }

    /// The same check, as the port and the device found (the setup pane names the device it shares a port with).
    /// `all` is uhubctl's full status: a hub on an affected port that uhubctl lists on its own has its ports listed there, and a device
    /// on one of them goes down with the port even when IORegistry does not show it.
    static func foreignMatch(in affected: [UsbHub], devices: [String], seen: [UsbSeen], all: [UsbHub] = []) -> UsbForeign? {
        for hub in affected {
            for port in hub.ports {
                let below = "\(hub.location).\(port.number)"
                if let s = seen.first(where: { ($0.location == below || $0.location.hasPrefix(below + ".")) && !$0.isHub && !devices.contains($0.id) }) {
                    return UsbForeign(hub: hub.location, port: port.number, id: s.id, name: s.name)
                }
                if let d = port.device, !port.deviceIsHub, !devices.contains(d) {
                    return UsbForeign(hub: hub.location, port: port.number, id: d, name: seen.first { $0.id == d }?.name)
                }
                for h in all where h.location == below || h.location.hasPrefix(below + ".") {
                    if let d = h.ports.first(where: { $0.device != nil && !$0.deviceIsHub && !devices.contains($0.device!) })?.device {
                        return UsbForeign(hub: hub.location, port: port.number, id: d, name: seen.first { $0.id == d }?.name)
                    }
                }
            }
        }
        return nil
    }

    // MARK: network adapters

    /// Whether a device is a network adapter: macOS gave it an Ethernet or Wi-Fi interface, one of its interfaces is a CDC
    /// ethernet-style class (ECM 6, EEM 12, NCM 13, MBIM 14 of class 2), or a driver below it is a known NIC driver.
    public static func isNetworkAdapter(_ s: UsbNetworkSignals) -> Bool {
        if s.classNames.contains(where: { ["IOEthernetInterface", "IO80211Interface", "IONetworkInterface"].contains($0) }) { return true }
        if s.interfaces.contains(where: { $0.count == 2 && $0[0] == 2 && [6, 12, 13, 14].contains($0[1]) }) { return true }
        let drivers = ["ethernet", ".cdc.ecm", ".cdc.ncm", ".cdc.eem", "ax88", "rtl81", "smsc95", "lan78", "mcs78", "dm96"]
        return s.bundles.contains { b in let l = b.lowercased(); return drivers.contains { l.contains($0) } }
    }

    /// A product name that says it is a network adapter, for when IORegistry's second read gave nothing.
    public static func nameLooksLikeNetwork(_ name: String?) -> Bool {
        let l = (name ?? "").lowercased()
        return ["ethernet", "gigabit", "network adapter", "lan adapter", "wi-fi", "wifi", "wireless lan"].contains { l.contains($0) }
    }

    /// The locations (`1-2.3.4`) of the network adapters in `ioreg -r -c IOUSBHostDevice -l -a` (the IOService view: it has the
    /// interfaces and the drivers below each device, which the IOUSB view lacks). nil when the text is not a property list.
    public static func parseNetworkLocations(_ data: Data) -> Set<String>? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil), root is [Any] || root is [String: Any] else { return nil }
        var out = Set<String>()
        func collect(_ x: Any, into s: inout UsbNetworkSignals) {
            if let list = x as? [Any] { for i in list { collect(i, into: &s) }; return }
            guard let d = x as? [String: Any] else { return }
            if d["idVendor"] != nil, d["locationID"] != nil { return }   // another device (behind a hub): its own turn
            if let c = d["bInterfaceClass"] as? Int { s.interfaces.append([c, (d["bInterfaceSubClass"] as? Int) ?? -1]) }
            if let n = d["IOObjectClass"] as? String { s.classNames.append(n) }
            if let b = d["CFBundleIdentifier"] as? String { s.bundles.append(b) }
            if let kids = d["IORegistryEntryChildren"] { collect(kids, into: &s) }
        }
        func walk(_ x: Any) {
            if let list = x as? [Any] { list.forEach(walk); return }
            guard let d = x as? [String: Any] else { return }
            if d["idVendor"] != nil, let l = d["locationID"] as? Int, (0...Int(UInt32.max)).contains(l), let loc = location(ofLocationID: UInt32(l)) {
                var s = UsbNetworkSignals()
                if let kids = d["IORegistryEntryChildren"] { collect(kids, into: &s) }
                if isNetworkAdapter(s) { out.insert(loc) }
            }
            if let kids = d["IORegistryEntryChildren"] { walk(kids) }
        }
        walk(root)
        return out
    }

    /// The devices with `network` set: at one of these locations, or named like a network adapter.
    public static func markNetwork(_ seen: [UsbSeen], locations: Set<String>) -> [UsbSeen] {
        seen.map { var s = $0; s.network = !s.isHub && (locations.contains(s.location) || nameLooksLikeNetwork(s.name)); return s }
    }

    /// The network adapters on these hubs' ports or below them, each once: what would lose power (give it uhubctl's dry run, which
    /// lists the companion USB3 hub's same-numbered ports as well).
    public static func networkAdapters(in affected: [UsbHub], seen: [UsbSeen]) -> [UsbNetworkAdapter] {
        var out: [UsbNetworkAdapter] = []
        for hub in affected {
            for port in hub.ports {
                let below = "\(hub.location).\(port.number)"
                for s in seen where s.network && !s.isHub && (s.location == below || s.location.hasPrefix(below + ".")) && !out.contains(where: { $0.id == s.id && $0.hub == hub.location && $0.port == port.number }) {
                    out.append(UsbNetworkAdapter(name: s.name ?? s.id, id: s.id, hub: hub.location, port: port.number))
                }
            }
        }
        return out
    }

    /// The warning for a selection that takes a network adapter down; nil when none would go.
    public static func networkWarning(_ adapters: [UsbNetworkAdapter]) -> String? {
        var names: [String] = []
        for a in adapters where !names.contains(a.name) { names.append(a.name) }
        guard !names.isEmpty else { return nil }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "This also turns off \(list): your network connection will drop while the devices are off."
    }

    /// The same check on the target's own hub only (the full status lists no other half), for planning.
    static func foreignDevice(on t: UsbTarget, devices: [String], seen: [UsbSeen], hubs: [UsbHub]) -> String? {
        guard let h = hubs.first(where: { $0.location == t.hub }) else { return nil }
        return foreignDevice(in: [UsbHub(location: h.location, ports: h.ports.filter { t.ports.contains($0.number) })], devices: devices, seen: seen, all: hubs)
    }

    /// The last check before a write. `dryRun` is uhubctl's own answer to the very command without `-a`: it lists every hub and
    /// port the command would act on, including the companion USB3 hub's same-numbered ports, which a one-half check misses
    /// (a mic on USB2 port 4 and Ethernet on USB3 port 4 are switched together). nil when the write may go ahead.
    public static func checkWrite(_ t: UsbTarget, dryRun: [UsbHub], devices: [String], seen: [UsbSeen], all: [UsbHub] = []) -> String? {
        checkWriteDetail(t, dryRun: dryRun, devices: devices, seen: seen, all: all)?.message
    }

    /// `checkWrite`, with the device that stopped it when there is one (the setup pane names it).
    public static func checkWriteDetail(_ t: UsbTarget, dryRun: [UsbHub], devices: [String], seen: [UsbSeen], all: [UsbHub] = []) -> (message: String, foreign: UsbForeign?)? {
        guard let own = dryRun.first(where: { $0.location == t.hub }), t.ports.allSatisfy({ p in own.ports.contains { $0.number == p } }) else {
            return ("uhubctl does not list hub \(t.hub) with ports \(t.ports.map(String.init).joined(separator: ","))", nil)
        }
        if let f = foreignMatch(in: dryRun, devices: devices, seen: seen, all: all) { return ("not switching: " + f.text, f) }
        return nil
    }

    /// Which hub ports the devices are behind. Refuses rather than switch a port that also carries something else, which is
    /// what keeps Ethernet on the same hub up.
    public static func resolve(devices: [String], seen: [UsbSeen], hubs: [UsbHub]) -> UsbResolve {
        var once = Set<String>()
        let wanted = devices.map { $0.lowercased() }.filter { once.insert($0).inserted }
        var missing: [String] = [], ports: [String: Set<Int>] = [:]
        for id in wanted {
            let hits = seen.filter { $0.id == id }
            if hits.isEmpty { missing.append(id); continue }
            for s in hits {
                guard let (hub, port) = port(above: s.location, in: hubs) else {
                    return .refused("\(id) (at \(s.location)) is behind no hub whose ports uhubctl can switch")
                }
                guard hub.ports.contains(where: { $0.number == port }) else { return .refused("hub \(hub.location) has no port \(port), where \(id) sits") }
                ports[hub.location, default: []].insert(port)
            }
        }
        // Some visible and some not: the saved mapping may be stale for the visible ones, so nothing is guessed.
        if !missing.isEmpty && missing.count < wanted.count {
            return .refused("can see some of the devices but not \(missing.joined(separator: ", ")); plug them all in, or set hub and ports")
        }
        if !missing.isEmpty { return .notSeen(missing) }
        let targets = ports.keys.sorted().map { UsbTarget(hub: $0, ports: ports[$0]!.sorted()) }
        for t in targets {
            guard let h = hubs.first(where: { $0.location == t.hub }) else { continue }
            let own = [UsbHub(location: h.location, ports: h.ports.filter { t.ports.contains($0.number) })]
            if let f = foreignMatch(in: own, devices: wanted, seen: seen, all: hubs) { return .refusedShared("not switching: " + f.text, f) }
        }
        return .targets(targets)
    }

    /// Which ports a config would switch, from what is connected now and what was remembered: the explicit hub and ports, or the
    /// devices' ports found now, or (none of them visible) the remembered ones. The write and the setup pane both plan with this.
    /// `remember` is a mapping found live that differs from the saved one (only a switch saves it).
    public static func plan(_ c: UsbSwitchConfig, hubs: [UsbHub], seen: [UsbSeen], saved: UsbRemembered?) -> Result<(targets: [UsbTarget], remember: UsbRemembered?), UsbProblem> {
        let devices = deviceIDs(c)
        if let t = explicitTarget(c) {
            if case .failure(let f) = state(of: [t], in: hubs) { return .failure(f) }
            return .success(([t], nil))
        }
        let visible = discountStale(seen: seen, devices: devices, saved: saved, hubs: hubs)
        switch resolve(devices: devices, seen: visible, hubs: hubs) {
        case .refused(let why):
            return .failure(UsbProblem(why))
        case .refusedShared(let why, let f):
            return .failure(UsbProblem(why, foreign: f))
        case .targets(let t):
            let r = UsbRemembered(devices: key(devices), targets: t)
            return .success((t, saved == r ? nil : r))
        case .notSeen(let ids):
            guard let r = saved, r.devices == key(devices) else {
                return .failure(UsbProblem("Daylit cannot see \(ids.joined(separator: ", ")) on USB and has not seen it on yet. Plug it in once, or set hub and ports under usbSwitch in config.json."))
            }
            if case .failure(let f) = state(of: r.targets, in: hubs) { return .failure(f) }
            return .success((r.targets, nil))
        }
    }

    /// The ports to turn back ON when normal planning refuses (a device on one hub vanished after its port went off, so only part of the
    /// selection is visible): the explicit hub and ports, or the remembered ones for exactly these devices, when uhubctl can still read them.
    /// Never used to turn anything off: a stale mapping must not choose ports to power down.
    public static func planForRestore(_ c: UsbSwitchConfig, hubs: [UsbHub], saved: UsbRemembered?) -> Result<[UsbTarget], UsbProblem> {
        let devices = deviceIDs(c)
        let targets: [UsbTarget]
        if let t = explicitTarget(c) { targets = [t] }
        else if let r = saved, r.devices == key(devices) { targets = r.targets }
        else { return .failure(UsbProblem("Daylit has no remembered ports for these devices")) }
        if case .failure(let f) = state(of: targets, in: hubs) { return .failure(f) }
        return .success(targets)
    }

    /// When uhubctl's dry run could not be read, nothing is known about what else is on the ports: say so rather than say nothing.
    public static let networkUnknownWarning = "Daylit could not check whether a network adapter is on these ports. If one is, your network connection will drop while the devices are off."

    /// IORegistry keeps listing a device for a while after its port went off (and not one behind a downstream hub), at its old
    /// location. When uhubctl reports every saved port off, a configured device listed under one of them is that leftover, not a
    /// device that moved: it is dropped, so turning back on falls to the saved mapping. Anything else stays, and a configured
    /// device seen outside the saved ports still counts as seen.
    public static func discountStale(seen: [UsbSeen], devices: [String], saved: UsbRemembered?, hubs: [UsbHub]) -> [UsbSeen] {
        guard let saved, saved.devices == key(devices),
              case .success(.off) = state(of: saved.targets, in: hubs) else { return seen }
        let ids = Set(devices.map { $0.lowercased() })
        return seen.filter { s in
            guard ids.contains(s.id) else { return true }
            return !saved.targets.contains { t in t.ports.contains { s.location == "\(t.hub).\($0)" || s.location.hasPrefix("\(t.hub).\($0).") } }
        }
    }

    // MARK: the remembered mapping's file

    public static func encode(_ r: UsbRemembered) -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(r)) ?? Data()
    }

    /// The file's content, or nil when it is missing, not ours or names a hub or port that is not valid: it decides which
    /// ports get switched, so it is checked like the config is.
    public static func decode(_ d: Data?) -> UsbRemembered? {
        guard let d, let r = try? JSONDecoder().decode(UsbRemembered.self, from: d),
              !r.devices.isEmpty, r.devices.allSatisfy(isDeviceID), !r.targets.isEmpty,
              r.targets.allSatisfy({ isHubLocation($0.hub) && !$0.ports.isEmpty && $0.ports.allSatisfy(portRange.contains) }) else { return nil }
        return r
    }

    /// The remembered mapping only counts for the same devices.
    public static func key(_ devices: [String]) -> [String] { Array(Set(devices.map { $0.lowercased() })).sorted() }

    // MARK: menu and command line

    /// The menu item's text. While the state is not known it says so instead of offering an action it cannot vouch for: "checking"
    /// until the first read answers, "unavailable" when the read failed.
    public static func menuTitle(name: String, state: UsbState?, readFailed: Bool = false) -> String {
        guard state != nil else { return readFailed ? "\(name): USB power unavailable" : "Checking \(name)…" }
        return (turnsOn(from: state) ? "Turn On " : "Turn Off ") + name
    }
    /// The one decision behind the menu item's label and the shortcut: off or mixed turns on (mixed: the label says so),
    /// on turns off. Unknown (not read yet) turns nothing on: the menu shows no action then, and the shortcut reads the real state first.
    public static func turnsOn(from state: UsbState?) -> Bool { state == .off || state == .mixed }

    /// What clicking the menu item does for this state: nothing to switch yet (look again), or switch to on or off.
    public enum MenuAction: Equatable { case lookAgain, openSettings, turnOn, turnOff }
    public static func menuAction(state: UsbState?, readFailed: Bool) -> MenuAction {
        guard state != nil else { return readFailed ? .openSettings : .lookAgain }
        return turnsOn(from: state) ? .turnOn : .turnOff
    }

    public enum Action: Equatable { case status, off, on }

    public static func parse(_ args: [String]) -> Result<Action, UsbProblem> {
        guard args.count == 1 else { return .failure(UsbProblem(usage)) }
        switch args[0].lowercased() {
        case "status": return .success(.status)
        case "off": return .success(.off)
        case "on": return .success(.on)
        default: return .failure(UsbProblem(usage))
        }
    }
}
