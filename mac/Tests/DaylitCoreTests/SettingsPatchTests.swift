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

    func testAMoreSpecificEntryAddedMeanwhileIsAskedAboutAndTheValuesStayWhereTheyWereMade() throws {
        let baseline = #"{"source":"off","monitors":[{"match":"Dell","day":70}]}"#
        let changed = #"{"source":"off","monitors":[{"match":"Dell","day":70},{"match":"U2720Q","day":50}]}"#
        let loaded = edit([monitor("Dell U2720Q", "Dell")]), now = edit([monitor("Dell U2720Q", "Dell", day: 80)])
        let kept = try tempFile(changed)
        let theirs = try save(kept, loaded: loaded, edit: now, baseline: Data(baseline.utf8), keepMine: false)
        XCTAssertEqual(theirs.conflicts.count, 1)
        XCTAssertEqual((theirs.saved["monitors"] as? [[String: Any]])?.map { $0["day"] as? Int }, [70, 50])   // the file's own stays
        let mine = try tempFile(changed)
        let r = try save(mine, loaded: loaded, edit: now, baseline: Data(baseline.utf8), keepMine: true)
        XCTAssertEqual((r.saved["monitors"] as? [[String: Any]])?.map { $0["day"] as? Int }, [80, 50])   // the entry they were made for, never redirected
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

    // MARK: the review's scenarios: explicit operations, nothing synthesized

    func run(_ baseline: String, loaded: SettingsEdit, edit e: SettingsEdit, keepMine: Bool = false, usbDirty: Bool = false, current: String? = nil) throws -> (conflicts: [String], saved: [String: Any]) {
        let file = try tempFile(current ?? baseline)
        let now = try Data(contentsOf: file)
        let base = Data(baseline.utf8)
        let changes = try ConfigPatch.changes(loaded: loaded, edit: e, baseline: base)
        let conflicts = ConfigPatch.conflicts(changes, baseline: base, current: now, usbDirty: usbDirty)
        try ConfigPatch.applyChanges(ConfigPatch.resolve(changes, conflicts, keepMine: keepMine), to: now).write(to: file, options: .atomic)
        return (conflicts.map(\.text), try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]))
    }
    func entry(_ r: [String: Any], _ i: Int = 0) -> [String: Any] { (r["monitors"] as? [[String: Any]])?[i] ?? [:] }

    func testClearingOptionalMonitorValuesRemovesThem() throws {
        let file = #"{"monitors":[{"match":"Dell","day":70,"contrast":60,"warmth":40,"warmthNightOnly":true,"softwareDim":true}]}"#
        var m = monitor("Dell U2720Q", "Dell")
        m.contrastEditable = true; m.contrast = nil
        m.warmthEditable = true; m.warmth = nil
        m.softwareDimEditable = true; m.softwareDim = false
        let e = entry(try run(file, loaded: edit([monitor("Dell U2720Q", "Dell")]), edit: edit([m])).saved)
        XCTAssertNil(e["contrast"]); XCTAssertNil(e["warmth"]); XCTAssertNil(e["warmthNightOnly"]); XCTAssertNil(e["softwareDim"])
        XCTAssertEqual(e["day"] as? Int, 70)
    }

    func testTVResetsAndColorProfileRemovalReachTheFile() throws {
        let file = #"{"tv":{"refresh":50,"hiDPI":false,"width":1920},"monitors":[{"match":"Dell","colorProfile":"sRGB"}]}"#
        var loadedMon = monitor("Dell U2720Q", "Dell"); loadedMon.colorProfile = "sRGB"
        var m = loadedMon; m.colorEditable = true; m.colorProfile = nil
        var e = edit([m])
        var tv = TV.Edit(); tv.refresh = .remove; tv.hiDPI = .remove
        e.tv = tv
        let r = try run(file, loaded: edit([loadedMon]), edit: e).saved
        XCTAssertNil((r["tv"] as? [String: Any])?["refresh"]); XCTAssertNil((r["tv"] as? [String: Any])?["hiDPI"])
        XCTAssertEqual((r["tv"] as? [String: Any])?["width"] as? Int, 1920)
        XCTAssertNil(entry(r)["colorProfile"])
    }

    func testAUsbSelectionChangedInTheFileUnderUsbEditsIsAConflictAndKeepsTheFilesWhenDropped() throws {
        let file = #"{"usbSwitch":{"devices":["046d:085c"]}}"#
        let r = try run(file, loaded: edit([]), edit: edit([]), usbDirty: true, current: #"{"usbSwitch":{"devices":["0fd9:0070"]}}"#)
        XCTAssertEqual(r.conflicts.count, 1)
        XCTAssertEqual((r.saved["usbSwitch"] as? [String: Any])?["devices"] as? [String], ["0fd9:0070"])
    }

    func testClearingEverythingTheWindowShowsKeepsTheHiddenHomeAssistantKeys() throws {
        let file = #"{"source":"homeAssistant","homeAssistant":{"url":"http://ha.local:8123","tokenName":"mine","push":false},"tuning":{"brightness":{"sunDay":20},"future":1}}"#
        var l = edit([], ); l.source = "homeAssistant"; l.haURL = "http://ha.local:8123"; l.tuning = ["brightness.sunDay": 20]
        let r = try run(file, loaded: l, edit: edit([])).saved
        XCTAssertEqual(r["homeAssistant"] as? [String: Bool], nil)
        let ha = try XCTUnwrap(r["homeAssistant"] as? [String: Any])
        XCTAssertEqual(ha["tokenName"] as? String, "mine"); XCTAssertEqual(ha["push"] as? Bool, false); XCTAssertNil(ha["url"])
        XCTAssertEqual((r["tuning"] as? [String: Any])?["future"] as? Int, 1)
    }

    func testAMonitorConnectedLaterAndNotTouchedIsNotRewritten() throws {
        let file = #"{"monitors":[{"match":"Dell","day":62.75}]}"#
        let r = try run(file, loaded: edit([monitor("Dell U2720Q", "Dell", day: 63)]), edit: edit([monitor("Dell U2720Q", "Dell", day: 63)]), current: #"{"monitors":[{"match":"Dell","day":62.75}],"custom":1}"#).saved
        XCTAssertEqual(entry(r)["day"] as? Double, 62.75); XCTAssertNil(entry(r)["night"])
    }

    func testAFileThatLoadedIncompleteIsSavedOnceTheEditsCompleteIt() throws {
        var now = edit([]); now.source = "sun"; now.latitude = 40.42; now.longitude = -3.7
        var l = edit([]); l.source = "sun"
        let loc = try XCTUnwrap(try run(#"{"source":"sun"}"#, loaded: l, edit: now).saved["location"] as? [String: Any])
        XCTAssertEqual(loc["latitude"] as? Double, 40.42)
    }

    func testTwoEditedMonitorsWhoseEntriesWereReplacedByOneAreBothAskedAboutAndNeitherIsLost() throws {
        let l = edit([monitor("Dell U2720Q", "U2720Q"), monitor("Dell U2720QX", "U2720QX")])
        let now = edit([monitor("Dell U2720Q", "U2720Q", day: 81), monitor("Dell U2720QX", "U2720QX", day: 82)])
        let r = try run(#"{"monitors":[{"match":"U2720Q"},{"match":"U2720QX"}]}"#, loaded: l, edit: now, keepMine: true, current: #"{"monitors":[{"match":"Dell","day":60}]}"#)
        XCTAssertEqual(r.conflicts.count, 2)
        XCTAssertEqual((r.saved["monitors"] as? [[String: Any]])?.compactMap { $0["day"] as? Int }.sorted(), [60, 81, 82])
    }

    func testAMonitorConnectedAfterAnExternalChangeIsComparedWithTheFileAtThatMoment() throws {
        // The window opened when the Dell had no contrast; the file got contrast 60; then the Dell was connected and its contrast cleared.
        let opened = #"{"monitors":[{"match":"Dell","day":70}]}"#
        let onDisk = #"{"monitors":[{"match":"Dell","day":70,"contrast":60}]}"#
        var loaded = monitor("Dell U2720Q", "Dell"); loaded.contrastEditable = false
        var cleared = loaded; cleared.contrastEditable = true; cleared.contrast = nil
        let stale = try ConfigPatch.changes(loaded: edit([loaded]), edit: edit([cleared]), baseline: Data(opened.utf8))
        XCTAssertTrue(stale.isEmpty, "against the old copy the removal looks like nothing")
        let baseline = ConfigPatch.adoptEntry("dell", into: Data(opened.utf8), from: Data(onDisk.utf8))
        let fresh = try ConfigPatch.changes(loaded: edit([loaded]), edit: edit([cleared]), baseline: baseline)
        XCTAssertEqual(fresh.map(\.path), [["monitors", "dell", "contrast"]])
        XCTAssertTrue(ConfigPatch.conflicts(fresh, baseline: baseline, current: Data(onDisk.utf8), usbDirty: false).isEmpty)
    }

    func testNothingChosenAfterTryingSunStaysNothingWhenCoordinatesAreSaved() throws {
        let file = try tempFile("{}")
        var e = edit([]); e.latitude = 40.4; e.longitude = -3.7
        let r = try save(file, loaded: edit([]), edit: e, baseline: Data("{}".utf8))
        XCTAssertEqual(r.saved["source"] as? String, "off")   // without it the loader would infer the sun from the location
    }

    func testAFileWhoseEffectiveSourceIsSunNeedsNoExplicitSourceForALocationEdit() throws {
        let text = #"{"location":{"latitude":40.4,"longitude":-3.7}}"#
        let file = try tempFile(text)
        var loaded = edit([]); loaded.source = "sun"; loaded.latitude = 40.4; loaded.longitude = -3.7
        var e = loaded; e.latitude = 41
        let r = try save(file, loaded: loaded, edit: e, baseline: Data(text.utf8))
        XCTAssertNil(r.saved["source"])
        var back = loaded; back.source = "off"
        let off = try save(try tempFile(text), loaded: loaded, edit: back, baseline: Data(text.utf8))
        XCTAssertEqual(off.saved["source"] as? String, "off")   // choosing the other source is compared with what the loader infers
    }

    func testEditingOneCoordinateWritesBothSoSaveMineRecreatesTheWholeLocation() throws {
        let baseline = #"{"source":"off","location":{"latitude":40.4,"longitude":-3.7}}"#
        let file = try tempFile(#"{"source":"off"}"#)
        var loaded = edit([]); loaded.latitude = 40.4; loaded.longitude = -3.7
        var e = loaded; e.latitude = 41
        let r = try save(file, loaded: loaded, edit: e, baseline: Data(baseline.utf8), keepMine: true)
        let loc = try XCTUnwrap(r.saved["location"] as? [String: Any])
        XCTAssertEqual(loc["latitude"] as? Double, 41)
        XCTAssertEqual(loc["longitude"] as? Double, -3.7)
        XCTAssertNotNil(try Config.parse(Data(contentsOf: file)).0?.location)
    }

    func testAReconnectedMonitorReplacesItsOlderLoadedCard() {
        var loaded = edit([monitor("Dell U2720Q", "Dell", day: 70)])
        loaded.replaceMonitor(monitor("Dell U2720Q", "Dell", day: 55))
        XCTAssertEqual(loaded.monitors.map(\.day), [55])
    }

    func testEditingLatitudeKeepsTheFilesOwnLongitudeNumber() throws {
        let baseline = #"{"source":"off","location":{"latitude":40.416775,"longitude":-3.703790}}"#
        var loaded = edit([]); loaded.latitude = 40.42; loaded.longitude = -3.7
        var e = loaded; e.latitude = 51.48
        let same = try save(try tempFile(baseline), loaded: loaded, edit: e, baseline: Data(baseline.utf8))
        XCTAssertEqual((same.saved["location"] as? [String: Any])?["longitude"] as? Double, -3.70379)
        let moved = #"{"source":"off","location":{"latitude":40.416775,"longitude":-3.70001}}"#
        let disk = try save(try tempFile(moved), loaded: loaded, edit: e, baseline: Data(baseline.utf8))
        XCTAssertEqual((disk.saved["location"] as? [String: Any])?["longitude"] as? Double, -3.70001)   // the disk's value, not an older one
    }
}
