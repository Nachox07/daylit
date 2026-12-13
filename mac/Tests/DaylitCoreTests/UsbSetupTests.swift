import XCTest
@testable import DaylitCore

final class UsbSetupTests: XCTestCase {
    static let webcam = "046d:085c", mic = "0fd9:0070", eth = "0b95:1790"
    var hubs: [UsbHub] { UsbSwitch.parseStatus(UsbSwitchTests.status) }
    /// The webcam and the mic sit behind monitor hub 1-1.3; the Ethernet adapter is on its USB3 half; a second device shares the webcam's port.
    var seen: [UsbSeen] { [
        UsbSeen(id: "1a40:0101", location: "1-1.3.2", isHub: true, name: "USB2.0 HUB"),
        UsbSeen(id: Self.webcam, location: "1-1.3.2.4", isHub: false, name: "C922 Pro Stream Webcam"),
        UsbSeen(id: "1111:2222", location: "1-1.3.2.3", isHub: false, name: "Desk Lamp"),
        UsbSeen(id: Self.mic, location: "1-1.3.3", isHub: false, name: "Elgato Wave:3"),
        UsbSeen(id: Self.eth, location: "1-2.3.4", isHub: false, name: "AX88179B"),
        UsbSeen(id: "9999:0001", location: "5-1", isHub: false, name: "Behind no switchable hub"),
    ] }
    var inv: UsbInventory { UsbInventory(hubs: hubs, seen: seen) }

    func testGroupsDevicesByTheHubThatSwitchesThem() {
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        XCTAssertEqual(m.groups.map(\.title), ["Hub 1-1.3", "Hub 1-2.3"])
        XCTAssertEqual(m.groups[0].rows.map(\.name), ["USB2.0 HUB", "Desk Lamp", "C922 Pro Stream Webcam", "Elgato Wave:3"])
        XCTAssertEqual(m.groups[0].rows.map(\.port), [2, 2, 2, 3])
        XCTAssertFalse(m.rows.contains { $0.deviceID == "9999:0001" })
    }

    func testAConfiguredDeviceThatIsNotConnectedIsKept() {
        let m = UsbSetup.model(inv, configured: [Self.mic, "AAAA:BBBB"], monitors: [])
        XCTAssertEqual(m.groups.last?.title, "Not connected now")
        XCTAssertEqual(m.groups.last?.rows.map(\.deviceID), ["aaaa:bbbb"])
        XCTAssertEqual(m.groups.last?.rows.first?.connected, false)
    }

    func testHubTitleUsesTheMonitorOnlyWhenExactlyOneMatches() {
        var s = seen; s.append(UsbSeen(id: "05e3:0610", location: "1-1.3", isHub: true, name: "DELL U2723QE Hub"))
        XCTAssertEqual(UsbSetup.title(forHub: "1-1.3", seen: s, monitors: ["Dell U2723QE", "LG 27UP850"]), "Dell U2723QE")
        XCTAssertEqual(UsbSetup.title(forHub: "1-1.3", seen: s, monitors: ["LG 27UP850"]), "Hub 1-1.3")
        XCTAssertEqual(UsbSetup.title(forHub: "1-1.3", seen: s, monitors: ["Dell U2723QE", "DELL U2723QE"]), "Hub 1-1.3")
        XCTAssertEqual(UsbSetup.title(forHub: "1-2.3", seen: s, monitors: ["Dell U2723QE"]), "Hub 1-2.3")
    }

    func testRowCaptionNamesTheDeviceTheRefusalBlames() {
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        let webcam = m.rows.first { $0.deviceID == Self.webcam }!, mic = m.rows.first { $0.deviceID == Self.mic }!
        let v = UsbSaveVerdict(reason: "x", foreign: UsbForeign(hub: "1-1.3", port: 2, id: "1111:2222"))
        XCTAssertEqual(UsbSetup.sharedWith(webcam, ticked: [Self.webcam], verdict: v, seen: seen), "Desk Lamp")
        XCTAssertNil(UsbSetup.sharedWith(webcam, ticked: [], verdict: v, seen: seen), "an unticked row has nothing to say")
        XCTAssertNil(UsbSetup.sharedWith(mic, ticked: [Self.mic], verdict: v, seen: seen), "another port")
        XCTAssertNil(UsbSetup.sharedWith(webcam, ticked: [Self.webcam], verdict: .ok, seen: seen))
    }

    /// What the pane asks and the write does, step by step: the same plan, then the same check over the dry run.
    func verdict(_ c: UsbSwitchConfig, dry: (UsbTarget) -> [UsbHub]?, saved: UsbRemembered? = nil) -> String? {
        switch UsbSwitch.plan(c, hubs: hubs, seen: seen, saved: saved) {
        case .failure(let f): return f.text
        case .success(let p):
            for t in p.targets {
                guard let d = dry(t) else { return "dry run failed" }
                if let m = UsbSwitch.checkWrite(t, dryRun: d, devices: UsbSwitch.deviceIDs(c), seen: seen, all: hubs) { return m }
            }
            return nil
        }
    }

    func testPlanRefusesWhatTheWriteRefuses() {
        let ok: (UsbTarget) -> [UsbHub]? = { t in self.hubs.filter { $0.location == t.hub }.map { UsbHub(location: $0.location, ports: $0.ports.filter { t.ports.contains($0.number) }) } }
        XCTAssertNil(verdict(UsbSwitchConfig(devices: [Self.mic]), dry: ok))
        XCTAssertNotNil(verdict(UsbSwitchConfig(devices: [Self.webcam]), dry: ok), "the lamp shares the webcam's port")
        XCTAssertNil(verdict(UsbSwitchConfig(devices: [Self.webcam, "1111:2222"]), dry: ok))
        XCTAssertNotNil(verdict(UsbSwitchConfig(devices: [Self.mic]), dry: { _ in nil }), "a failed dry run is a refusal")
        XCTAssertNotNil(verdict(UsbSwitchConfig(devices: [Self.mic]), dry: { _ in [] }), "an incomplete dry run is a refusal")
    }

    func testAConfiguredDeviceThatIsNotConnectedAlongsideAVisibleOneIsRefused() {
        XCTAssertNotNil(verdict(UsbSwitchConfig(devices: [Self.mic, "aaaa:bbbb"]), dry: { _ in [] }))
    }

    func testAnIdenticalSecondDeviceBehindAnUnswitchableHubIsSeenByThePlan() {
        var s = seen; s.append(UsbSeen(id: Self.mic, location: "1-1.3.2.1", isHub: false, name: "Elgato Wave:3"))
        // Both mics are switched: the second one is behind port 2, which also carries the webcam and the lamp.
        guard case .refusedShared = UsbSwitch.resolve(devices: [Self.mic], seen: s, hubs: hubs) else { return XCTFail("expected a refusal") }
        guard case .failure = UsbSwitch.plan(UsbSwitchConfig(devices: [Self.mic]), hubs: hubs, seen: s, saved: nil) else { return XCTFail("expected a refusal") }
    }

    func testHandSetPortsAreTheTargetsChecked() {
        // The ticked mic is fine on its own, but the hand-set pair is port 2, which carries the webcam and the lamp.
        let c = UsbSwitchConfig(devices: [Self.mic], hub: "1-1.3", ports: [2])
        let ok: (UsbTarget) -> [UsbHub]? = { t in self.hubs.filter { $0.location == t.hub }.map { UsbHub(location: $0.location, ports: $0.ports.filter { t.ports.contains($0.number) }) } }
        XCTAssertNotNil(verdict(c, dry: ok))
    }

    func testAHubsOwnDownstreamPortsCountEvenWhenIORegistryOmitsThem() {
        // Ticking the downstream hub's parent port while uhubctl lists Ethernet on that hub, which IORegistry does not show.
        let down = UsbHub(location: "1-1.3.2", ports: [UsbPort(number: 1, powered: true, device: "0b95:1790", deviceIsHub: false)])
        let own = UsbHub(location: "1-1.3", ports: [UsbPort(number: 2, powered: true, device: "1a40:0101", deviceIsHub: true)])
        let t = UsbTarget(hub: "1-1.3", ports: [2])
        let s = [UsbSeen(id: "1a40:0101", location: "1-1.3.2", isHub: true)]
        XCTAssertNil(UsbSwitch.checkWrite(t, dryRun: [own], devices: ["1a40:0101"], seen: s), "without the full status it passes")
        XCTAssertNotNil(UsbSwitch.checkWrite(t, dryRun: [own], devices: ["1a40:0101"], seen: s, all: [own, down]))
        XCTAssertEqual(UsbSwitch.checkWriteDetail(t, dryRun: [own], devices: ["1a40:0101"], seen: s, all: [own, down])?.foreign, UsbForeign(hub: "1-1.3", port: 2, id: "0b95:1790"))
        XCTAssertNil(UsbSwitch.checkWrite(t, dryRun: [own], devices: ["1a40:0101", "0b95:1790"], seen: s, all: [own, down]))
    }

    func testCandidateKeepsHandSetPortsAndTheDevicesOnlyChange() {
        let c = UsbSetup.candidate(UsbSwitchConfig(name: "old", devices: ["aaaa:bbbb"], hub: "1-1.3", ports: [2]), devices: [Self.mic], name: " New ")
        XCTAssertEqual(c.devices, [Self.mic]); XCTAssertEqual(c.name, "New"); XCTAssertEqual(c.hub, "1-1.3"); XCTAssertEqual(c.ports?.compactMap(\.value), [2])
    }

    func testAVanishedTickedDeviceStaysAsANotConnectedRow() {
        let m = UsbSetup.model(inv, configured: ["aaaa:bbbb"], monitors: [])
        XCTAssertEqual(UsbSetup.devicesToSave(m, ticked: ["aaaa:bbbb"], existing: []), ["aaaa:bbbb"])
    }

    func testDuplicateIDsAreReportedButHubsAreNot() {
        var s = seen
        s.append(UsbSeen(id: Self.mic, location: "1-1.3.4", isHub: false, name: "Elgato Wave:3"))
        s.append(UsbSeen(id: "1a40:0101", location: "1-1.3.1", isHub: true, name: "USB2.0 HUB"))
        XCTAssertEqual(UsbSetup.duplicates(UsbSetup.model(UsbInventory(hubs: hubs, seen: s), configured: [], monitors: [])), [Self.mic])
        XCTAssertEqual(UsbSetup.duplicates(UsbSetup.model(inv, configured: [], monitors: [])), [])
    }

    func testDefaultNameJoinsOnceAndStaysWithinTheLimit() {
        XCTAssertEqual(UsbSetup.defaultName(["Webcam", "Mic", "Webcam"]), "Webcam & Mic")
        XCTAssertEqual(UsbSetup.defaultName([]), "")
        let long = UsbSetup.defaultName(["C922 Pro Stream Webcam", "Elgato Wave:3 Microphone Deluxe"])
        XCTAssertLessThanOrEqual(long.count, UsbSwitch.maxName)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testMenuHint() {
        XCTAssertEqual(UsbSetup.menuHint(name: "Webcam & Mic", shortcut: "⌃⌥⌘U"), "Menu: Turn Off Webcam & Mic · Shortcut ⌃⌥⌘U")
        XCTAssertEqual(UsbSetup.menuHint(name: "", shortcut: "⌃⌥⌘U"), "Menu: Turn Off USB devices · Shortcut ⌃⌥⌘U")
    }

    func testDevicesToSaveKeepsTheFilesTextAndOrder() {
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        XCTAssertEqual(UsbSetup.devicesToSave(m, ticked: [Self.mic, Self.webcam], existing: ["0FD9:0070"]), ["0FD9:0070", Self.webcam])
        XCTAssertEqual(UsbSetup.devicesToSave(m, ticked: [Self.mic], existing: [Self.webcam, Self.mic]), [Self.mic])
    }

    // MARK: config edit

    func edit(_ json: String?, devices: [String], name: String?) throws -> String {
        String(decoding: try ConfigPatch.setUsbSwitch(devices: devices, name: name, in: json.map { Data($0.utf8) }), as: UTF8.self)
    }
    func obj(_ s: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any] }

    func testSetUsbSwitchKeepsEveryOtherByteOfTheFile() throws {
        let before = """
        {
          "source": "sun",   "location": { "latitude": 51.4800000000000001, "longitude": 0.0 },
          "monitors": [ { "match": "X", "day": 70.123456789012345678, "label": "X\\u0020Y" } ],
          "usbSwitch": { "future": 1.10, "devices": ["0fd9:0070"], "name": "Old" },
          "checkUpdates": false
        }
        """
        let out = try edit(before, devices: [Self.mic, Self.webcam], name: " Webcam & Mic ")
        let expected = before.replacingOccurrences(of: #"["0fd9:0070"], "name": "Old""#,
                                                   with: #"["0fd9:0070", "046d:085c"], "name": "Webcam & Mic""#)
        XCTAssertEqual(Array(out.utf8), Array(expected.utf8))
        let (original, originalError) = Config.parse(Data(before.utf8))
        let (loaded, savedError) = Config.parse(Data(out.utf8))
        XCTAssertNil(originalError)
        XCTAssertNil(savedError)
        XCTAssertEqual(loaded?.location?.latitude, original?.location?.latitude)
        XCTAssertEqual(loaded?.monitors?.first?.day, original?.monitors?.first?.day)
        XCTAssertEqual(try edit(out, devices: [Self.mic, Self.webcam], name: "Webcam & Mic"), out)
        let u = obj(out)["usbSwitch"] as! [String: Any]
        XCTAssertEqual(u["devices"] as? [String], [Self.mic, Self.webcam])
        XCTAssertEqual(u["name"] as? String, "Webcam & Mic")
        XCTAssertEqual(obj(out)["checkUpdates"] as? Bool, false)
    }

    func testAnUnchangedSelectionLeavesTheFileIdentical() throws {
        let before = #"{ "usbSwitch": { "name": "Webcam & Mic", "devices": ["0FD9:0070"] }, "source": "off" }"#
        XCTAssertEqual(try edit(before, devices: ["0FD9:0070"], name: "Webcam & Mic"), before)
    }

    func testAddsTheBlockToAFileWithoutOneAndToAnEmptyFile() throws {
        let a = try edit(#"{"source":"sun"}"#, devices: [Self.mic], name: "Mic")
        XCTAssertEqual((obj(a)["usbSwitch"] as! [String: Any])["devices"] as? [String], [Self.mic])
        XCTAssertEqual(obj(a)["source"] as? String, "sun")
        let b = try edit(nil, devices: [Self.mic], name: nil)
        XCTAssertEqual((obj(b)["usbSwitch"] as! [String: Any])["devices"] as? [String], [Self.mic])
        XCTAssertNil((obj(b)["usbSwitch"] as! [String: Any])["name"])
        let c = try edit("{\n  \"source\": \"sun\",\n}\n", devices: [Self.mic], name: "Mic")   // a trailing comma stays readable
        XCTAssertEqual(obj(String(decoding: ConfigText.relaxed(Data(c.utf8)), as: UTF8.self))["source"] as? String, "sun")
    }

    func testNothingTickedRemovesTheBlockButKeepsUnknownKeysAndHandSetPorts() throws {
        let gone = try edit(#"{"usbSwitch":{"name":"x","devices":["0fd9:0070"]},"source":"off"}"#, devices: [], name: nil)
        XCTAssertNil(obj(gone)["usbSwitch"]); XCTAssertEqual(obj(gone)["source"] as? String, "off")
        let unknown = obj(try edit(#"{"usbSwitch":{"name":"x","devices":["0fd9:0070"],"future":1}}"#, devices: [], name: nil))["usbSwitch"] as! [String: Any]
        XCTAssertEqual(unknown["future"] as? Int, 1); XCTAssertNil(unknown["devices"]); XCTAssertNil(unknown["name"])
        let u = obj(try edit(#"{"usbSwitch":{"name":"x","devices":["0fd9:0070"],"hub":"1-1.3","ports":[2,3]}}"#, devices: [], name: nil))["usbSwitch"] as! [String: Any]
        XCTAssertNil(u["devices"]); XCTAssertEqual(u["hub"] as? String, "1-1.3"); XCTAssertEqual(u["name"] as? String, "x"); XCTAssertEqual(u["ports"] as? [Int], [2, 3])
        XCTAssertEqual(try edit(#"{"source":"off"}"#, devices: [], name: nil), #"{"source":"off"}"#)
    }

    func testSetUsbSwitchRefusesWhatWouldNotLoad() {
        XCTAssertThrowsError(try edit(nil, devices: ["nonsense"], name: nil))
        XCTAssertThrowsError(try edit(nil, devices: [Self.mic], name: String(repeating: "x", count: 41)))
        XCTAssertThrowsError(try edit(#"{"usbSwitch":5}"#, devices: [Self.mic], name: nil))
        XCTAssertThrowsError(try edit("[1]", devices: [Self.mic], name: nil))
        XCTAssertThrowsError(try edit("{ // c\n \"source\": \"sun\" }", devices: [Self.mic], name: nil))
    }

    func testIORegistryNameIsRead() throws {
        let plist: [String: Any] = ["IORegistryEntryChildren": [["idVendor": 4057, "idProduct": 112, "locationID": 0x0113_3000, "bDeviceClass": 0, "USB Product Name": "Elgato Wave:3"]]]
        let d = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertEqual(UsbSwitch.parseIORegistry(d)?.first?.name, "Elgato Wave:3")
    }

    // MARK: network adapters

    /// IOService view of two devices: an ethernet adapter (interface class 2/13 and a network interface below it) and a microphone.
    func ioService(ethernet: [String: Any]) throws -> Data {
        let mic: [String: Any] = ["idVendor": 0x0fd9, "idProduct": 0x70, "locationID": 0x0113_3000,
                                  "IORegistryEntryChildren": [["IOObjectClass": "IOUSBHostInterface", "bInterfaceClass": 1, "bInterfaceSubClass": 1]]]
        let hub: [String: Any] = ["idVendor": 0x05e3, "idProduct": 0x625, "locationID": 0x0123_0000, "IORegistryEntryChildren": [ethernet]]
        return try PropertyListSerialization.data(fromPropertyList: [["IORegistryEntryChildren": [hub, mic]]], format: .xml, options: 0)
    }

    func testANetworkInterfaceBelowADeviceMakesItANetworkAdapter() throws {
        let eth: [String: Any] = ["idVendor": 0x0b95, "idProduct": 0x1790, "locationID": 0x0123_4000,
            "IORegistryEntryChildren": [["IOObjectClass": "IOUSBHostInterface", "bInterfaceClass": 2, "bInterfaceSubClass": 13,
                "IORegistryEntryChildren": [["IOObjectClass": "IOEthernetInterface"]]]]]
        XCTAssertEqual(UsbSwitch.parseNetworkLocations(try ioService(ethernet: eth)), ["1-2.3.4"], "the microphone and the hub are not network adapters")
    }

    func testAKnownNicDriverOrCdcEthernetInterfaceCounts() {
        XCTAssertTrue(UsbSwitch.isNetworkAdapter(UsbNetworkSignals(interfaces: [[2, 6]])))
        XCTAssertTrue(UsbSwitch.isNetworkAdapter(UsbNetworkSignals(bundles: ["com.apple.driver.usb.cdc.ncm"])))
        XCTAssertTrue(UsbSwitch.isNetworkAdapter(UsbNetworkSignals(bundles: ["com.asix.driver.AX88179"])))
        XCTAssertTrue(UsbSwitch.isNetworkAdapter(UsbNetworkSignals(classNames: ["IO80211Interface"])))
        XCTAssertFalse(UsbSwitch.isNetworkAdapter(UsbNetworkSignals(interfaces: [[1, 1], [2, 2], [255, 240]], bundles: ["com.apple.driver.AppleUSBAudio"])), "audio and a modem are not networks")
    }

    func testAnAdapterWithNoInterfacesReadIsStillCaughtByItsName() {
        let s = UsbSwitch.markNetwork([UsbSeen(id: "0b95:1790", location: "1-2.3.4", isHub: false, name: "USB Gigabit Ethernet"),
                                       UsbSeen(id: "0fd9:0070", location: "1-1.3.3", isHub: false, name: "Elgato Wave:3")], locations: [])
        XCTAssertEqual(s.map(\.network), [true, false])
    }

    /// The Ethernet adapter on the USB3 half is on the same-numbered port the mic's selection also switches.
    func testTheDryRunsCompanionHubBringsItsNetworkAdapterIntoTheWarning() {
        let s = UsbSwitch.markNetwork(seen, locations: ["1-2.3.4"])
        let dry = UsbSwitch.parseStatus(UsbSwitchTests.status).filter { $0.location == "1-2.3" }.map { UsbHub(location: $0.location, ports: $0.ports.filter { $0.number == 4 }) }
        let found = UsbSwitch.networkAdapters(in: dry, seen: s)
        XCTAssertEqual(found.map(\.name), ["AX88179B"])
        XCTAssertEqual(UsbSwitch.networkWarning(found), "This also turns off AX88179B: your network connection will drop while the devices are off.")
        XCTAssertNil(UsbSwitch.networkWarning([]))
    }

    func testTwoAdaptersAreNamedTogetherAndOnceEach() {
        let a = UsbNetworkAdapter(name: "Dock Ethernet", id: "1:1", hub: "1-1", port: 1), b = UsbNetworkAdapter(name: "Phone Tethering", id: "2:2", hub: "1-1", port: 2)
        XCTAssertEqual(UsbSwitch.networkWarning([a, a, b]), "This also turns off Dock Ethernet and Phone Tethering: your network connection will drop while the devices are off.")
    }

    func testASelectedAdapterRowWarnsBeforeTheDryRunAnswers() {
        let s = UsbSwitch.markNetwork(seen, locations: ["1-2.3.4"])
        let m = UsbSetup.model(UsbInventory(hubs: hubs, seen: s), configured: [], monitors: [])
        XCTAssertNotNil(UsbSetup.networkWarning(rows: m.rows, ticked: [Self.eth], verdict: nil))
        XCTAssertNil(UsbSetup.networkWarning(rows: m.rows, ticked: [Self.mic], verdict: .ok))
        let v = UsbSaveVerdict(networkAdapters: [UsbNetworkAdapter(name: "AX88179B", id: Self.eth, hub: "1-2.3", port: 4)])
        XCTAssertEqual(UsbSetup.networkWarning(rows: m.rows, ticked: [Self.eth], verdict: v)?.components(separatedBy: "AX88179B").count, 2, "named once, not twice")
    }

    // MARK: plain refusal and removal

    func testASharedPortRefusalNamesBothDevicesAndKeepsTheRawTextForDetails() {
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        let v = UsbSaveVerdict(reason: "not switching: port 2 of hub 1-1.3 also carries 1111:2222, which is not in usbSwitch.devices",
                               foreign: UsbForeign(hub: "1-1.3", port: 2, id: "1111:2222", name: "Desk Lamp"))
        let say = UsbSetup.explain(v, rows: m.rows, ticked: [Self.webcam], seen: seen)
        XCTAssertEqual(say?.summary, "C922 Pro Stream Webcam and Desk Lamp share a power port. Move C922 Pro Stream Webcam to another port, or select Desk Lamp too to switch them together.")
        XCTAssertEqual(say?.detail, v.reason)
        XCTAssertFalse(say!.summary.contains("1111") || say!.summary.contains("usbSwitch"))
        XCTAssertNil(UsbSetup.explain(.ok, rows: m.rows, ticked: [], seen: seen))
        XCTAssertEqual(UsbSetup.explain(UsbSaveVerdict(reason: "Plug it in once"), rows: m.rows, ticked: [], seen: seen)?.summary, "Plug it in once")
    }

    func testRemovingASwitchWhosePortsAreOffAsksFirst() {
        XCTAssertNil(UsbSetup.removalPrompt(name: "Webcam & Mic", state: .on))
        XCTAssertEqual(UsbSetup.removalPrompt(name: "Webcam & Mic", state: .off)?.title, "Webcam & Mic is off")
        XCTAssertEqual(UsbSetup.removalPrompt(name: "Webcam & Mic", state: .mixed)?.title, "Webcam & Mic is partly off")
        XCTAssertEqual(UsbSetup.removalPrompt(name: "Webcam & Mic", state: nil)?.title, "Daylit could not check Webcam & Mic")
    }

    // MARK: review fixes

    func testChangingTheSelectionAsksLikeRemovingDoes() {
        let p = UsbSetup.removalPrompt(name: "Webcam & Mic", state: .off, removing: false)
        XCTAssertEqual(p?.removing, false)
        XCTAssertTrue(p!.message.contains("changing the selection"))
        XCTAssertNil(UsbSetup.removalPrompt(name: "Webcam & Mic", state: .on, removing: false))
        XCTAssertNotNil(UsbSetup.removalPrompt(name: "Webcam & Mic", state: nil, removing: false), "unknown is asked about too")
    }

    func testAPlanningRefusalKeepsTheDeviceItBlames() {
        // The webcam shares its port with the lamp, which is not selected: the failure carries the lamp, so the pane can name it.
        let r = UsbSwitch.plan(UsbSwitchConfig(devices: [Self.webcam]), hubs: hubs, seen: seen, saved: nil)
        guard case .failure(let f) = r else { return XCTFail("expected a refusal") }
        XCTAssertEqual(f.foreign?.id, "1111:2222")
        XCTAssertEqual(f.foreign?.name, "Desk Lamp")
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        let say = UsbSetup.explain(UsbSaveVerdict(reason: f.text, foreign: f.foreign), rows: m.rows, ticked: [Self.webcam], seen: seen)
        XCTAssertTrue(say!.summary.contains("Desk Lamp"))
    }

    /// Two hubs: the webcam's port went off and the device vanished, the mic is still listed. Normal planning refuses; restoring uses the memory.
    func testTurningBackOnUsesTheRememberedPortsWhenPlanningRefuses() {
        let saved = UsbRemembered(devices: UsbSwitch.key([Self.webcam, Self.mic]), targets: [UsbTarget(hub: "1-1.3", ports: [2, 3])])
        let c = UsbSwitchConfig(devices: [Self.webcam, Self.mic])
        let visible = seen.filter { $0.id != Self.webcam }
        if case .success = UsbSwitch.plan(c, hubs: hubs, seen: visible, saved: saved) { XCTFail("normal planning should refuse a partly visible selection") }
        XCTAssertEqual(try? UsbSwitch.planForRestore(c, hubs: hubs, saved: saved).get(), saved.targets)
        XCTAssertNotNil({ if case .failure = UsbSwitch.planForRestore(c, hubs: hubs, saved: nil) { return 1 } else { return nil } }() as Int?, "nothing remembered: nothing to restore")
        XCTAssertNotNil({ if case .failure = UsbSwitch.planForRestore(UsbSwitchConfig(devices: [Self.mic]), hubs: hubs, saved: saved) { return 1 } else { return nil } }() as Int?, "the memory is for other devices")
    }

    func testReadFailureAndNoHubAreToldApart() {
        XCTAssertTrue(UsbSetup.failureSummary(noHub: true).hasPrefix("No compatible USB hub"))
        XCTAssertTrue(UsbSetup.failureSummary(noHub: false).contains("could not read"))
        XCTAssertFalse(UsbSetup.failureSummary(noHub: false).contains("No compatible"))
    }

    func testAnUnreadableDryRunStillWarnsAboutTheNetwork() {
        XCTAssertTrue(UsbSwitch.networkUnknownWarning.contains("network connection will drop"))
    }
}

final class UsbDraftTests: XCTestCase {
    func testADraftFromTheFileIsNotChanged() {
        let c = UsbSwitchConfig(name: "Webcam", devices: ["046d:085c"])
        XCTAssertFalse(UsbDraft(config: c).changed)
        XCTAssertFalse(UsbDraft(config: nil).changed)
    }

    func testTickingOrUntickingADeviceIsAnEdit() {
        let c = UsbSwitchConfig(devices: ["046d:085c"])
        var d = UsbDraft(config: c)
        d.ticked.insert("0fd9:0070")
        XCTAssertTrue(d.changed)
        d.ticked.remove("0fd9:0070")
        XCTAssertFalse(d.changed)
        d.ticked.removeAll()
        XCTAssertTrue(d.changed)
    }

    func testANameOnlyCountsWhileSomethingIsTicked() {
        var d = UsbDraft(config: nil)
        d.name = "Desk"; d.nameEdited = true
        XCTAssertFalse(d.changed)
        d.ticked.insert("046d:085c")
        XCTAssertTrue(d.changed)
    }

    func testSavingMakesTheDraftTheNewBaseline() {
        var d = UsbDraft(config: nil)
        d.ticked.insert("046d:085c")
        d.saved(name: "Webcam")
        XCTAssertFalse(d.changed)
        XCTAssertEqual(d.name, "Webcam")
        d.ticked.removeAll()
        XCTAssertTrue(d.changed)
        d.saved(name: "")
        XCTAssertFalse(d.changed)
        XCTAssertEqual(d.name, "")
    }
}
