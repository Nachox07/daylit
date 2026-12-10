import XCTest
@testable import DaylitCore

final class DisplayOffCommandTests: XCTestCase {
    func testParsesTheThreeActions() {
        XCTAssertEqual(try? DisplayOffCommand.parse(["list"]).get(), .list)
        XCTAssertEqual(try? DisplayOffCommand.parse(["off", "Dell"]).get(), .off("Dell"))
        XCTAssertEqual(try? DisplayOffCommand.parse(["ON", "Dell", "S2725QC"]).get(), .on("Dell S2725QC"))
        XCTAssertEqual(try? DisplayOffCommand.parse(["Sleep"]).get(), .sleep)
    }

    func testRefusesWhatIsIncomplete() {
        for args in [[], ["off"], ["on", "  "], ["list", "x"], ["sleep", "Dell"], ["explode", "Dell"]] {
            XCTAssertThrowsError(try DisplayOffCommand.parse(args).get(), "\(args)")
        }
    }

    func testRequestSurvivesTheNotification() {
        for a in [DisplayOffCommand.Action.list, .off("Dell S2725QC"), .on("LG"), .sleep] {
            let r = DisplayOffCommand.Request(id: "abc-123", action: a)
            XCTAssertEqual(DisplayOffCommand.Request(r.userInfo), r)
        }
    }

    func testARequestFromOutsideIsChecked() {
        XCTAssertNil(DisplayOffCommand.Request(["id": "../../etc", "action": "list"]))
        XCTAssertNil(DisplayOffCommand.Request(["id": "abc", "action": "off"]))
        XCTAssertNil(DisplayOffCommand.Request(["id": "abc", "action": "off", "match": ""]))
        XCTAssertNil(DisplayOffCommand.Request(["id": "abc", "action": "reboot"]))
    }
}
