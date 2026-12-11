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

    func testATickedDeviceSharingAPortWithAnUntickedOneIsBlockedByName() {
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        let webcam = m.rows.first { $0.deviceID == Self.webcam }!
        XCTAssertEqual(UsbSetup.sharedWith(webcam, ticked: [Self.webcam], inventory: inv), "Desk Lamp")
        XCTAssertNil(UsbSetup.sharedWith(webcam, ticked: [Self.webcam, "1111:2222"], inventory: inv))
        XCTAssertNil(UsbSetup.sharedWith(webcam, ticked: [], inventory: inv), "an unticked row has nothing to say")
        let mic = m.rows.first { $0.deviceID == Self.mic }!
        XCTAssertNil(UsbSetup.sharedWith(mic, ticked: [Self.mic], inventory: inv))
        XCTAssertEqual(Set(UsbSetup.blocked(m, ticked: [Self.webcam, Self.mic], inventory: inv).keys), [webcam.id])
    }

    func testTheCompanionHalfCountsThroughTheDryRun() {
        // uhubctl's dry run for the mic's port also lists the USB3 half's port 3 with the Ethernet adapter on it.
        let companion = UsbHub(location: "1-2.3", ports: [UsbPort(number: 3, powered: true, device: Self.eth, deviceIsHub: false)])
        let own = UsbHub(location: "1-1.3", ports: hubs[0].ports.filter { $0.number == 3 })
        var i = inv; i.dry[UsbInventory.key(hub: "1-1.3", port: 3)] = [own, companion]
        let mic = UsbSetup.model(i, configured: [], monitors: []).rows.first { $0.deviceID == Self.mic }!
        XCTAssertEqual(UsbSetup.sharedWith(mic, ticked: [Self.mic], inventory: i), "AX88179B")
    }

    func testSavingAndTheWriteAgreeOnWhatIsRefused() {
        let m = UsbSetup.model(inv, configured: [], monitors: [])
        for ticked: Set<String> in [[Self.webcam], [Self.webcam, "1111:2222"], [Self.mic]] {
            let paneSaysBlocked = !UsbSetup.blocked(m, ticked: ticked, inventory: inv).isEmpty
            let resolved = UsbSwitch.resolve(devices: Array(ticked), seen: seen, hubs: hubs)
            if case .refused = resolved { XCTAssertTrue(paneSaysBlocked, "\(ticked)") } else { XCTAssertFalse(paneSaysBlocked, "\(ticked)") }
        }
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

    func edit(_ json: String?, devices: [String], name: String?) throws -> [String: Any] {
        let out = try ConfigPatch.setUsbSwitch(devices: devices, name: name, in: json.map { Data($0.utf8) })
        return try JSONSerialization.jsonObject(with: out) as! [String: Any]
    }

    func testSetUsbSwitchWritesDevicesAndNameAndKeepsEverythingElse() throws {
        let r = try edit(#"{"source":"sun","location":{"latitude":1.5,"longitude":2.5},"usbSwitch":{"future":1}}"#, devices: [Self.mic, Self.webcam], name: " Webcam & Mic ")
        XCTAssertEqual(r["source"] as? String, "sun")
        XCTAssertNotNil(r["location"])
        let u = r["usbSwitch"] as! [String: Any]
        XCTAssertEqual(u["devices"] as? [String], [Self.mic, Self.webcam])
        XCTAssertEqual(u["name"] as? String, "Webcam & Mic")
        XCTAssertEqual(u["future"] as? Int, 1)
    }

    func testNothingTickedRemovesTheBlockButHandSetPortsStay() throws {
        XCTAssertNil(try edit(#"{"usbSwitch":{"name":"x","devices":["0fd9:0070"]},"source":"off"}"#, devices: [], name: nil)["usbSwitch"])
        let u = try edit(#"{"usbSwitch":{"name":"x","devices":["0fd9:0070"],"hub":"1-1.3","ports":[2,3]}}"#, devices: [], name: nil)["usbSwitch"] as! [String: Any]
        XCTAssertNil(u["devices"])
        XCTAssertEqual(u["hub"] as? String, "1-1.3")
        XCTAssertEqual(u["name"] as? String, "x")
        XCTAssertEqual((u["ports"] as? [Int]), [2, 3])
    }

    func testSetUsbSwitchRefusesWhatWouldNotLoad() {
        XCTAssertThrowsError(try edit(nil, devices: ["nonsense"], name: nil))
        XCTAssertThrowsError(try edit(nil, devices: [Self.mic], name: String(repeating: "x", count: 41)))
        XCTAssertThrowsError(try edit(#"{"usbSwitch":5}"#, devices: [Self.mic], name: nil))
        XCTAssertThrowsError(try edit("[1]", devices: [Self.mic], name: nil))
    }

    func testIORegistryNameIsRead() throws {
        let plist: [String: Any] = ["IORegistryEntryChildren": [["idVendor": 4057, "idProduct": 112, "locationID": 0x0113_3000, "bDeviceClass": 0, "USB Product Name": "Elgato Wave:3"]]]
        let d = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertEqual(UsbSwitch.parseIORegistry(d)?.first?.name, "Elgato Wave:3")
    }
}
