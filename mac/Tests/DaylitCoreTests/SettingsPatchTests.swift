import XCTest
@testable import DaylitCore

/// What Settings' Save does with a file that changed under it, on a real file: the form's changes are found, compared with what the file
/// holds now, and written onto it in one go.
final class SettingsPatchTests: XCTestCase {
    func monitor(_ name: String, _ match: String, day: Int = 70) -> SettingsEdit.Monitor {
        SettingsEdit.Monitor(name: name, suggestedMatch: match, label: name, day: day, blindDown: 40, night: 20)
    }
    func edit(_ mons: [SettingsEdit.Monitor]) -> SettingsEdit { SettingsEdit(source: "off", monitors: mons) }

    func tempFile(_ text: String) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("daylit-patch-\(UUID().uuidString).json")
        try Data(text.utf8).write(to: u)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    /// The window's Save against a file: plan, answer, one write. Returns the conflicts and the file afterwards.
    func save(_ file: URL, loaded: SettingsEdit, edit e: SettingsEdit, baseline: Data?, keepMine: Bool = false) throws -> (conflicts: [String], saved: [String: Any]) {
        let now = try Data(contentsOf: file)
        let changes = try ConfigPatch.changes(loaded: loaded, edit: e, baseline: baseline)
        let conflicts = ConfigPatch.conflicts(changes, baseline: baseline, current: now, usbDirty: false)
        let out = try ConfigPatch.applyChanges(ConfigPatch.resolve(changes, conflicts, keepMine: keepMine), to: now)
        try out.write(to: file, options: .atomic)
        return (conflicts.map(\.text), try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]))
    }

    func testAnEditOfAMonitorThatWasUnpluggedIsWrittenAndTheFilesOtherChangeStays() throws {
        let baseline = #"{"source":"off","monitors":[{"match":"Dell","day":70,"night":20}]}"#
        let file = try tempFile(#"{"source":"off","custom":1,"monitors":[{"match":"Dell","day":70,"night":35}]}"#)   // changed meanwhile
        let loaded = edit([monitor("Dell U2720Q", "Dell")]), now = edit([monitor("Dell U2720Q", "Dell", day: 80)])
        let r = try save(file, loaded: loaded, edit: now, baseline: Data(baseline.utf8))
        XCTAssertEqual(r.conflicts, [])
        XCTAssertEqual(r.saved["custom"] as? Int, 1)
        let m = try XCTUnwrap((r.saved["monitors"] as? [[String: Any]])?.first)
        XCTAssertEqual(m["day"] as? Int, 80)
        XCTAssertEqual(m["night"] as? Int, 35)   // the file's change, not the form's stale 20
    }

    func testAMoreSpecificEntryAddedMeanwhileIsAskedAboutAndTheValuesGoToIt() throws {
        let baseline = #"{"source":"off","monitors":[{"match":"Dell","day":70}]}"#
        let changed = #"{"source":"off","monitors":[{"match":"Dell","day":70},{"match":"U2720Q","day":50}]}"#
        let loaded = edit([monitor("Dell U2720Q", "Dell")]), now = edit([monitor("Dell U2720Q", "Dell", day: 80)])
        let kept = try tempFile(changed)
        let theirs = try save(kept, loaded: loaded, edit: now, baseline: Data(baseline.utf8), keepMine: false)
        XCTAssertEqual(theirs.conflicts.count, 1)
        XCTAssertEqual((theirs.saved["monitors"] as? [[String: Any]])?.map { $0["day"] as? Int }, [70, 50])   // the file's own stays
        let mine = try tempFile(changed)
        let r = try save(mine, loaded: loaded, edit: now, baseline: Data(baseline.utf8), keepMine: true)
        XCTAssertEqual((r.saved["monitors"] as? [[String: Any]])?.map { $0["day"] as? Int }, [70, 80])   // the entry the monitor now uses
    }

    func testANumberTheUserDidNotTouchKeepsItsExactText() throws {
        let text = #"{"monitors":[{"match":"A","day":62.7500}],"tuning":{"brightness":{"sunDay":12.3400}}}"#
        let out = try ConfigPatch.applyChanges([ConfigChange(path: ["turnOffTarget"], value: "Dell")], to: Data(text.utf8))
        let s = String(decoding: out, as: UTF8.self)
        XCTAssertTrue(s.contains("62.7500"), s)
        XCTAssertTrue(s.contains("12.3400"), s)
    }

    func testABrokenUnicodeEscapeIsRefusedNotACrash() {
        for bad in [#"{"a":"\uD800A"}"#, #"{"a":"\uD800"}"#, #"{"a":"\uDC00"}"#] {
            XCTAssertThrowsError(try JSONRead.parse(Data(bad.utf8)), bad)
        }
        XCTAssertEqual((try? JSONRead.parse(Data(#"{"a":"😀"}"#.utf8)) as? [String: Any])?["a"] as? String, "😀")
    }

    func testNoNewEntryTakesAnotherDisplayOver() {
        for names in [["Dell U2720Q", "Dell U2720QX"], ["Dell X1", "Foo Y1 X1"], ["LG 27UP850", "Dell U2720Q"], ["Dell U2720Q", "Dell U2720Q Pro Max2"]] {
            let m = MonitorMatch.newEntryMatches(names: names, existing: [])
            for (j, n) in names.enumerated() {
                XCTAssertEqual(MonitorMatch.best(name: n, matches: m), j, "\(names) → \(m): \(n) must keep its own entry")
            }
        }
    }
}
