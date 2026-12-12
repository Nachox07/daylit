import XCTest
@testable import DaylitCore

final class UsbSwitchTests: XCTestCase {
    /// uhubctl's output on a Mac with a monitor's hub (serials replaced).
    static let status = """
        Current status for hub 1-1.3 [05e3:0610 GenesysLogic USB2.1 Hub, USB 2.10, 4 ports, ppps]
          Port 1: 0503 power highspeed enable connect [1a40:0101 USB2.0 HUB, USB 2.00, 4 ports, ganged]
          Port 2: 0503 power highspeed enable connect [1a40:0101 USB2.0 HUB, USB 2.00, 4 ports, ganged]
          Port 3: 0103 power enable connect [0fd9:0070 Elgato Systems Elgato Wave:3 SERIAL1]
          Port 4: 0100 power
        Current status for hub 1-2.3 [05e3:0625 GenesysLogic USB3.2 Hub, USB 3.20, 4 ports, ppps]
          Port 1: 02a0 power 5gbps Rx.Detect
          Port 2: 02a0 power 5gbps Rx.Detect
          Port 3: 02a0 power 5gbps Rx.Detect
          Port 4: 0203 power 5gbps U0 enable connect [0b95:1790 ASIX AX88179B SERIAL2]
        Current status for hub 1-1 [0bda:5409 Generic USB2.1 Hub, USB 2.10, 5 ports, ppps]
          Port 1: 0100 power
          Port 2: 0100 power
          Port 3: 0503 power highspeed enable connect [05e3:0610 GenesysLogic USB2.1 Hub, USB 2.10, 4 ports, ppps]
          Port 4: 0100 power
          Port 5: 0503 power highspeed enable connect [0bda:1100 Realtek HID Device]
        Current status for hub 1-2 [0bda:0409 Generic USB3.2 Hub, USB 3.20, 3 ports, ppps]
          Port 1: 02a0 power 5gbps Rx.Detect
          Port 2: 02a0 power 5gbps Rx.Detect
          Port 3: 0203 power 5gbps U0 enable connect [05e3:0625 GenesysLogic USB3.2 Hub, USB 3.20, 4 ports, ppps]
        """

    static let webcam = "046d:085c", mic = "0fd9:0070"
    /// What IORegistry shows: the webcam behind the 1a40 hub (1-1.3.2), the mic straight on port 3.
    static let seen = [
        UsbSeen(id: "1a40:0101", location: "1-1.3.2", isHub: true),
        UsbSeen(id: webcam, location: "1-1.3.2.4", isHub: false),
        UsbSeen(id: mic, location: "1-1.3.3", isHub: false),
        UsbSeen(id: "0b95:1790", location: "1-2.3.4", isHub: false),
    ]
    var hubs: [UsbHub] { UsbSwitch.parseStatus(Self.status) }

    func testParsesHubsAndPorts() {
        let h = hubs
        XCTAssertEqual(h.map(\.location), ["1-1.3", "1-2.3", "1-1", "1-2"])
        XCTAssertEqual(h[0].ports.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(h[0].ports[2].device, "0fd9:0070")
        XCTAssertFalse(h[0].ports[2].deviceIsHub)
        XCTAssertTrue(h[0].ports[1].deviceIsHub)
        XCTAssertNil(h[0].ports[3].device)
        XCTAssertTrue(h[1].ports[3].powered)
        XCTAssertEqual(h[1].ports[3].device, "0b95:1790")
    }

    func testAnOffPortIsOffWhateverElseIsListed() {
        let off = Self.status.replacingOccurrences(of: "Port 2: 0503 power highspeed enable connect [1a40:0101 USB2.0 HUB, USB 2.00, 4 ports, ganged]", with: "Port 2: 0000 off")
            .replacingOccurrences(of: "Port 3: 0103 power enable connect [0fd9:0070 Elgato Systems Elgato Wave:3 SERIAL1]", with: "Port 3: 0000 off")
        let h = UsbSwitch.parseStatus(off)
        XCTAssertFalse(h[0].ports[1].powered)
        XCTAssertFalse(h[0].ports[2].powered)
        XCTAssertTrue(h[0].ports[0].powered)
        XCTAssertEqual(try? UsbSwitch.state(of: [UsbTarget(hub: "1-1.3", ports: [2, 3])], in: h).get(), .off)
        XCTAssertEqual(try? UsbSwitch.state(of: [UsbTarget(hub: "1-1.3", ports: [1, 2])], in: h).get(), .mixed)
        XCTAssertEqual(try? UsbSwitch.state(of: [UsbTarget(hub: "1-1.3", ports: [2, 3])], in: hubs).get(), .on)
    }

    func testStateNeedsTheHubAndThePorts() {
        XCTAssertThrowsError(try UsbSwitch.state(of: [UsbTarget(hub: "1-9", ports: [1])], in: hubs).get())
        XCTAssertThrowsError(try UsbSwitch.state(of: [UsbTarget(hub: "1-1.3", ports: [9])], in: hubs).get())
    }

    func testGarbageGivesNoHubs() {
        XCTAssertTrue(UsbSwitch.parseStatus("No compatible devices detected!").isEmpty)
        XCTAssertTrue(UsbSwitch.parseStatus("  Port 1: 0100 power\nPort x: zz").isEmpty)
    }

    func testDecodesLocationIDs() {
        XCTAssertEqual(UsbSwitch.location(ofLocationID: 0x01132400), "1-1.3.2.4")
        XCTAssertEqual(UsbSwitch.location(ofLocationID: 0x01133000), "1-1.3.3")
        XCTAssertEqual(UsbSwitch.location(ofLocationID: 0x01100000), "1-1")
        XCTAssertEqual(UsbSwitch.location(ofLocationID: 0x02A00000), "2-10")
        XCTAssertEqual(UsbSwitch.location(ofLocationID: 0x01123456), "1-1.2.3.4.5.6")
        XCTAssertNil(UsbSwitch.location(ofLocationID: 0x02000000))
        XCTAssertNil(UsbSwitch.location(ofLocationID: 0))
    }

    func testReadsIORegistry() throws {
        func dev(_ v: Int, _ p: Int, _ loc: Int, cls: Int = 0, kids: [[String: Any]] = []) -> [String: Any] {
            ["idVendor": v, "idProduct": p, "locationID": loc, "bDeviceClass": cls, "IORegistryEntryChildren": kids]
        }
        let tree: [[String: Any]] = [["IORegistryEntryChildren": [
            dev(0x05e3, 0x0610, 0x01130000, cls: 9, kids: [dev(0x1a40, 0x0101, 0x01132000, cls: 9, kids: [dev(0x046d, 0x085c, 0x01132400, cls: 239)])]),
            ["name": "no ids here", "locationID": 5],
            dev(0x0fd9, 0x0070, 0x01133000),
        ]]]
        let seen = UsbSwitch.parseIORegistry(try PropertyListSerialization.data(fromPropertyList: tree, format: .xml, options: 0))
        XCTAssertEqual(seen?.map(\.location), ["1-1.3", "1-1.3.2", "1-1.3.2.4", "1-1.3.3"])
        XCTAssertEqual(seen?[2], UsbSeen(id: "046d:085c", location: "1-1.3.2.4", isHub: false))
        XCTAssertEqual(seen?[1].isHub, true)
        XCTAssertNil(UsbSwitch.parseIORegistry(Data("nope".utf8)))
    }

    func testFindsThePortsBehindADownstreamHub() {
        let r = UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: Self.seen, hubs: hubs)
        XCTAssertEqual(r, .targets([UsbTarget(hub: "1-1.3", ports: [2, 3])]))
    }

    func testEthernetOnTheSameMonitorIsNeverPartOfIt() {
        guard case .targets(let t) = UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: Self.seen, hubs: hubs) else { return XCTFail() }
        XCTAssertFalse(t.contains { $0.hub == "1-2.3" })
        XCTAssertFalse(t.flatMap(\.ports).contains(4))
    }

    func testRefusesAPortThatAlsoCarriesAnotherDevice() {
        var seen = Self.seen
        seen.append(UsbSeen(id: "1234:5678", location: "1-1.3.2.1", isHub: false))   // a keyboard on the same downstream hub
        guard case .refusedShared(let why, _) = UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: seen, hubs: hubs) else { return XCTFail() }
        XCTAssertTrue(why.contains("1234:5678"), why)
    }

    func testRefusesWhenUhubctlShowsAnotherDeviceOnThePort() {
        // The mic's port shows a device that is not in the list (the list names only the webcam and a mic with another ID).
        let r = UsbSwitch.resolve(devices: [Self.webcam, "0fd9:0071"], seen: Self.seen + [UsbSeen(id: "0fd9:0071", location: "1-1.3.3", isHub: false)], hubs: hubs)
        guard case .refusedShared(let why, _) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(why.contains("0fd9:0070"), why)
    }

    func testAMissingDeviceIsNotGuessed() {
        guard case .refused = UsbSwitch.resolve(devices: [Self.webcam, "dead:beef"], seen: Self.seen, hubs: hubs) else { return XCTFail() }
        XCTAssertEqual(UsbSwitch.resolve(devices: ["dead:beef"], seen: Self.seen, hubs: hubs), .notSeen(["dead:beef"]))
    }

    func testADeviceBehindNoSwitchableHubIsRefused() {
        let r = UsbSwitch.resolve(devices: ["aaaa:bbbb"], seen: [UsbSeen(id: "aaaa:bbbb", location: "3-1.2", isHub: false)], hubs: hubs)
        guard case .refused = r else { return XCTFail("\(r)") }
    }

    func testHubLocationsMatchByWholeHops() {
        // 1-1 must not claim 1-10.2.
        let r = UsbSwitch.resolve(devices: ["aaaa:bbbb"], seen: [UsbSeen(id: "aaaa:bbbb", location: "1-10.2", isHub: false)], hubs: hubs)
        guard case .refused = r else { return XCTFail("\(r)") }
    }

    func testRememberedMappingIsValidated() {
        let r = UsbRemembered(devices: UsbSwitch.key([Self.mic, Self.webcam]), targets: [UsbTarget(hub: "1-1.3", ports: [2, 3])])
        XCTAssertEqual(UsbSwitch.decode(UsbSwitch.encode(r)), r)
        XCTAssertNil(UsbSwitch.decode(Data("{\"devices\":[\"0fd9:0070\"],\"targets\":[{\"hub\":\"1-1;rm\",\"ports\":[2]}]}".utf8)))
        XCTAssertNil(UsbSwitch.decode(Data("{\"devices\":[\"0fd9:0070\"],\"targets\":[{\"hub\":\"1-1.3\",\"ports\":[0]}]}".utf8)))
        XCTAssertNil(UsbSwitch.decode(nil))
    }

    /// uhubctl's answer to `-l 1-1.3 -p 4` without `-a`: it lists the companion USB3 hub's port 4 too.
    static let dryRunPort4 = """
        Current status for hub 1-1.3 [05e3:0610 GenesysLogic USB2.1 Hub, USB 2.10, 4 ports, ppps]
          Port 4: 0103 power enable connect [0fd9:0070 Elgato Systems Elgato Wave:3 SERIAL1]
        Current status for hub 1-2.3 [05e3:0625 GenesysLogic USB3.2 Hub, USB 3.20, 4 ports, ppps]
          Port 4: 0203 power 5gbps U0 enable connect [0b95:1790 ASIX AX88179B SERIAL2]
        """

    func testRefusesWhenTheCompanionHubsPortCarriesEthernet() {
        // The mic moved to USB2 port 4; Ethernet sits on USB3 port 4 of the companion hub.
        let seen = [UsbSeen(id: Self.mic, location: "1-1.3.4", isHub: false), UsbSeen(id: "0b95:1790", location: "1-2.3.4", isHub: false)]
        let target = UsbTarget(hub: "1-1.3", ports: [4])
        let why = UsbSwitch.checkWrite(target, dryRun: UsbSwitch.parseStatus(Self.dryRunPort4), devices: [Self.mic], seen: seen)
        XCTAssertTrue(why?.contains("0b95:1790") == true, "\(why ?? "nil")")
        // Even with IORegistry showing nothing, uhubctl's own listing of the port is enough.
        XCTAssertNotNil(UsbSwitch.checkWrite(target, dryRun: UsbSwitch.parseStatus(Self.dryRunPort4), devices: [Self.mic], seen: []))
    }

    func testTheCompanionCheckPassesWhenItsPortsAreEmpty() {
        let dry = """
            Current status for hub 1-1.3 [05e3:0610 GenesysLogic USB2.1 Hub, USB 2.10, 4 ports, ppps]
              Port 3: 0103 power enable connect [0fd9:0070 Elgato Systems Elgato Wave:3 SERIAL1]
            Current status for hub 1-2.3 [05e3:0625 GenesysLogic USB3.2 Hub, USB 3.20, 4 ports, ppps]
              Port 3: 02a0 power 5gbps Rx.Detect
            """
        XCTAssertNil(UsbSwitch.checkWrite(UsbTarget(hub: "1-1.3", ports: [3]), dryRun: UsbSwitch.parseStatus(dry), devices: [Self.mic], seen: Self.seen))
    }

    func testExplicitPortsGoThroughTheSameCheck() {
        // hub 1-2.3 port 4 is Ethernet: an explicit pair naming it is refused, while the devices list does not name it.
        let dry = UsbSwitch.parseStatus("""
            Current status for hub 1-2.3 [05e3:0625 GenesysLogic USB3.2 Hub, USB 3.20, 4 ports, ppps]
              Port 4: 0203 power 5gbps U0 enable connect [0b95:1790 ASIX AX88179B SERIAL2]
            """)
        let why = UsbSwitch.checkWrite(UsbTarget(hub: "1-2.3", ports: [4]), dryRun: dry, devices: [Self.mic, Self.webcam], seen: Self.seen)
        XCTAssertTrue(why?.contains("0b95:1790") == true, "\(why ?? "nil")")
    }

    func testTheCheckNeedsUhubctlToListTheTarget() {
        XCTAssertNotNil(UsbSwitch.checkWrite(UsbTarget(hub: "1-1.3", ports: [2, 3]), dryRun: [], devices: [Self.mic], seen: []))
        let one = UsbSwitch.parseStatus(Self.dryRunPort4)
        XCTAssertNotNil(UsbSwitch.checkWrite(UsbTarget(hub: "1-1.3", ports: [3, 4]), dryRun: one, devices: [Self.mic, "0b95:1790"], seen: []))
    }

    func testSomeDevicesVisibleAndSomeNotIsRefusedNotGuessed() {
        // The webcam is unplugged and the mic moved to port 1: the saved ports 2 and 3 must not be reused.
        let seen = [UsbSeen(id: Self.mic, location: "1-1.3.1", isHub: false)]
        guard case .refused = UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: seen, hubs: hubs) else { return XCTFail() }
        // None visible: that is the case for the saved mapping.
        XCTAssertEqual(UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: [], hubs: hubs), .notSeen([Self.webcam, Self.mic]))
    }

    func testTurningOnWorksWhenIORegistryStillListsAnOffDevice() {
        // Saved 1-1.3 ports 2,3; uhubctl shows both off; ioreg still lists the Wave:3 at 1.3.3 and the C922 is gone.
        let off = UsbSwitch.parseStatus(Self.status
            .replacingOccurrences(of: "Port 2: 0503 power highspeed enable connect [1a40:0101 USB2.0 HUB, USB 2.00, 4 ports, ganged]", with: "Port 2: 0000 off")
            .replacingOccurrences(of: "Port 3: 0103 power enable connect [0fd9:0070 Elgato Systems Elgato Wave:3 SERIAL1]", with: "Port 3: 0000 off"))
        let saved = UsbRemembered(devices: UsbSwitch.key([Self.webcam, Self.mic]), targets: [UsbTarget(hub: "1-1.3", ports: [2, 3])])
        let stale = [UsbSeen(id: Self.mic, location: "1-1.3.3", isHub: false), UsbSeen(id: "0b95:1790", location: "1-2.3.4", isHub: false)]
        let seen = UsbSwitch.discountStale(seen: stale, devices: [Self.webcam, Self.mic], saved: saved, hubs: off)
        XCTAssertEqual(seen.map(\.id), ["0b95:1790"])
        XCTAssertEqual(UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: seen, hubs: off), .notSeen([Self.webcam, Self.mic]))
        // And the write check still passes for the saved ports (both halves empty of anything else).
        let dry = UsbSwitch.parseStatus("""
            Current status for hub 1-1.3 [05e3:0610 GenesysLogic USB2.1 Hub, USB 2.10, 4 ports, ppps]
              Port 2: 0000 off
              Port 3: 0000 off
            Current status for hub 1-2.3 [05e3:0625 GenesysLogic USB3.2 Hub, USB 3.20, 4 ports, ppps]
              Port 2: 02a0 power 5gbps Rx.Detect
              Port 3: 02a0 power 5gbps Rx.Detect
            """)
        XCTAssertNil(UsbSwitch.checkWrite(saved.targets[0], dryRun: dry, devices: [Self.webcam, Self.mic], seen: seen))
    }

    func testAStaleListingIsOnlyDiscountedWhileEverySavedPortIsOff() {
        let saved = UsbRemembered(devices: UsbSwitch.key([Self.webcam, Self.mic]), targets: [UsbTarget(hub: "1-1.3", ports: [2, 3])])
        let stale = [UsbSeen(id: Self.mic, location: "1-1.3.3", isHub: false)]
        // Ports on (the sample status): the listing is real and stays.
        XCTAssertEqual(UsbSwitch.discountStale(seen: stale, devices: [Self.webcam, Self.mic], saved: saved, hubs: hubs), stale)
        // Off, but the mic is visible outside the saved ports: still seen, so a partial view is still refused.
        let off = UsbSwitch.parseStatus("""
            Current status for hub 1-1.3 [05e3:0610 GenesysLogic USB2.1 Hub, USB 2.10, 4 ports, ppps]
              Port 2: 0000 off
              Port 3: 0000 off
            """)
        let moved = [UsbSeen(id: Self.mic, location: "1-1.3.1", isHub: false)]
        let kept = UsbSwitch.discountStale(seen: moved, devices: [Self.webcam, Self.mic], saved: saved, hubs: off)
        XCTAssertEqual(kept, moved)
        guard case .refused = UsbSwitch.resolve(devices: [Self.webcam, Self.mic], seen: kept, hubs: hubs) else { return XCTFail() }
    }

    func testTheCommandNamesOnlyTheTargetPorts() {
        let a = UsbSwitch.arguments(UsbTarget(hub: "1-1.3", ports: [2, 3]), on: false)
        XCTAssertEqual(a, ["-l", "1-1.3", "-p", "2,3", "-a", "off"])
        XCTAssertEqual(UsbSwitch.arguments(UsbTarget(hub: "1-1.3", ports: [2]), on: true), ["-l", "1-1.3", "-p", "2", "-a", "on"])
        XCTAssertFalse(a.contains("-R"))
    }

    func testConfigValidation() {
        func c(_ json: String) -> UsbSwitchConfig { try! JSONDecoder().decode(UsbSwitchConfig.self, from: Data(json.utf8)) }
        XCTAssertNil(UsbSwitch.validate(c(#"{"name": "Webcam & Mic", "devices": ["0fd9:0070", "046D:085c"]}"#)))
        XCTAssertNil(UsbSwitch.validate(c(#"{"hub": "1-1.3", "ports": [2, 3]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"devices": []}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"devices": ["0fd9"]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"devices": ["0fd9:007g"]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"hub": "1-1.3"}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"hub": "1-1.3", "ports": []}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"hub": "1-1.3", "ports": [0]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"hub": "1-1.3", "ports": [2.5]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"hub": "1-1.3; ls", "ports": [2]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"hub": "1-", "ports": [2]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"name": "\u0007", "devices": ["0fd9:0070"]}"#)))
        XCTAssertNotNil(UsbSwitch.validate(c(#"{"name": "\#(String(repeating: "x", count: 41))", "devices": ["0fd9:0070"]}"#)))
    }

    func testExplicitHubAndPortsWinAndAreSorted() {
        let c = UsbSwitchConfig(devices: ["0fd9:0070"], hub: "1-1.3", ports: [3, 2, 3])
        XCTAssertEqual(UsbSwitch.explicitTarget(c), UsbTarget(hub: "1-1.3", ports: [2, 3]))
        XCTAssertNil(UsbSwitch.explicitTarget(UsbSwitchConfig(devices: ["0fd9:0070"])))
        XCTAssertEqual(UsbSwitch.deviceIDs(UsbSwitchConfig(devices: ["0FD9:0070", "0fd9:0070"])), ["0fd9:0070"])
    }

    func testMenuTitleFollowsTheRealState() {
        XCTAssertEqual(UsbSwitch.menuTitle(name: "Webcam & Mic", state: .on), "Turn Off Webcam & Mic")
        XCTAssertEqual(UsbSwitch.menuTitle(name: "Webcam & Mic", state: .off), "Turn On Webcam & Mic")
        XCTAssertEqual(UsbSwitch.menuTitle(name: "Webcam & Mic", state: .mixed), "Turn On Webcam & Mic")
        XCTAssertEqual(UsbSwitch.menuTitle(name: "Webcam & Mic", state: nil), "Checking Webcam & Mic…", "unknown is not labelled Turn Off")
        XCTAssertEqual(UsbSwitch.menuTitle(name: "Webcam & Mic", state: nil, readFailed: true), "Webcam & Mic: USB power unavailable")
        XCTAssertEqual(UsbSwitch.menuAction(state: nil, readFailed: false), .lookAgain)
        XCTAssertEqual(UsbSwitch.menuAction(state: nil, readFailed: true), .openSettings)
        XCTAssertEqual(UsbSwitch.menuAction(state: .mixed, readFailed: false), .turnOn)
        XCTAssertEqual(UsbSwitch.menuAction(state: .on, readFailed: false), .turnOff)
        XCTAssertEqual(UsbSwitch.displayName(UsbSwitchConfig(name: "  ")), "USB devices")
    }

    func testCommandLine() {
        XCTAssertEqual(try? UsbSwitch.parse(["STATUS"]).get(), .status)
        XCTAssertEqual(try? UsbSwitch.parse(["off"]).get(), .off)
        XCTAssertEqual(try? UsbSwitch.parse(["on"]).get(), .on)
        for bad in [[], ["off", "x"], ["reset"]] { XCTAssertThrowsError(try UsbSwitch.parse(bad).get()) }
    }
}
