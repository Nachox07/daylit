import XCTest
@testable import DaylitCore

final class ColorSyncLayoutTests: XCTestCase {
    let factory = "FactoryProfiles", custom = "CustomProfiles", defaultKey = "DeviceDefaultProfileID"

    func info(custom value: Any?, defaultID: Any = "1") -> [String: Any] {
        var i: [String: Any] = ["FactoryProfiles": ["1": ["DeviceProfileURL": URL(fileURLWithPath: "/own.icc")], defaultKey: defaultID] as [String: Any]]
        if let value { i["CustomProfiles"] = value }
        return i
    }

    func testTheDefaultProfileIdComesFromTheFactoryDictionary() {
        XCTAssertEqual(ColorSyncLayout.defaultProfileID(info: info(custom: nil), factoryKey: factory, defaultIDKey: defaultKey), "1")
        XCTAssertEqual(ColorSyncLayout.defaultProfileID(info: info(custom: nil, defaultID: NSNumber(value: 2)), factoryKey: factory, defaultIDKey: defaultKey), "2")
        XCTAssertNil(ColorSyncLayout.defaultProfileID(info: [:], factoryKey: factory, defaultIDKey: defaultKey))
    }
    func testACustomProfileIsFoundUnderTheDefaultProfilesId() {
        let url = URL(fileURLWithPath: "/mine.icc")
        let i = info(custom: ["1": url])
        let id = ColorSyncLayout.defaultProfileID(info: i, factoryKey: factory, defaultIDKey: defaultKey)!
        XCTAssertEqual(ColorSyncLayout.customURL(info: i, customKey: custom, id: id), url)
    }
    func testTheLiteralDefaultKeyIsNotWhereTheCustomProfileLives() {
        let i = info(custom: [defaultKey: URL(fileURLWithPath: "/wrong.icc")])
        XCTAssertNil(ColorSyncLayout.customURL(info: i, customKey: custom, id: "1"))
    }
    func testAnUnsetCustomProfileIsNone() {
        XCTAssertNil(ColorSyncLayout.customURL(info: info(custom: ["1": NSNull()]), customKey: custom, id: "1"))
        XCTAssertNil(ColorSyncLayout.customURL(info: info(custom: nil), customKey: custom, id: "1"))
    }
}
