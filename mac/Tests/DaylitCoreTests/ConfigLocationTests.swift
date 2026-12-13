import XCTest
@testable import DaylitCore

/// A made-up home folder per test: no real iCloud, no real config.
final class ConfigLocationTests: XCTestCase {
    var home: URL!
    let fm = FileManager.default
    let sun = Data(#"{ "source": "sun", "location": { "latitude": 51.48, "longitude": 0.0 } }"#.utf8)
    let off = Data(#"{ "source": "off" }"#.utf8)

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("daylit-home-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: home) }

    func loc(_ env: [String: String] = [:]) -> ConfigLocation { ConfigLocation(home: home, environment: env) }
    func turnOnICloudDrive() throws { try fm.createDirectory(at: loc().iCloudDrive, withIntermediateDirectories: true) }
    func put(_ d: Data, _ u: URL) throws {
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: u)
    }
    func read(_ u: URL) -> Data? { try? Data(contentsOf: u) }
    /// The files turning iCloud off made from a different local file.
    func backups(_ prefix: String = "config.before-icloud-off") -> [URL] {
        let names = (try? fm.contentsOfDirectory(atPath: loc().local.deletingLastPathComponent().path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.sorted()
            .map { loc().local.deletingLastPathComponent().appendingPathComponent($0) }
    }

    func testThePathsAreUnderTheHomeFolder() {
        XCTAssertEqual(loc().local.path, home.path + "/.config/daylit/config.json")
        XCTAssertEqual(loc().iCloud.path, home.path + "/Library/Mobile Documents/com~apple~CloudDocs/Daylit/config.json")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(loc().newBackup(prefix: "config.local-backup", now: t).lastPathComponent.hasPrefix("config.local-backup-"))
    }

    func testWithoutICloudDriveTheSwitchIsBlockedAndTheLocalFileIsUsed() {
        XCTAssertFalse(loc().iCloudAvailable)
        XCTAssertNotNil(loc().iCloudBlocked)
        XCTAssertEqual(loc().path(useICloud: true), loc().local)
        XCTAssertThrowsError(try loc().moveToICloud()) { XCTAssertEqual($0 as? ConfigLocation.MoveError, .noICloudDrive) }
    }

    func testWithICloudDriveTheSwitchPicksTheFile() throws {
        try turnOnICloudDrive()
        XCTAssertNil(loc().iCloudBlocked)
        XCTAssertEqual(loc().path(useICloud: true), loc().iCloud)
        XCTAssertEqual(loc().path(useICloud: false), loc().local)
    }

    func testDaylitConfigWinsAndBlocksTheSwitch() throws {
        try turnOnICloudDrive()
        let l = loc(["DAYLIT_CONFIG": "/somewhere/else.json"])
        XCTAssertEqual(l.path(useICloud: true).path, "/somewhere/else.json")
        XCTAssertNotNil(l.iCloudBlocked)
        XCTAssertThrowsError(try l.moveToICloud())
        XCTAssertThrowsError(try l.moveToLocal())
    }

    func testAnEmptyDaylitConfigIsIgnored() {
        XCTAssertEqual(loc(["DAYLIT_CONFIG": ""]).path(useICloud: false), loc().local)
    }

    func testTheFirstMacCopiesItsFileToICloud() throws {
        try turnOnICloudDrive()
        try put(sun, loc().local)
        XCTAssertEqual(try loc().moveToICloud(), .copiedLocal)
        XCTAssertEqual(read(loc().iCloud), sun)
        XCTAssertEqual(read(loc().local), sun, "the local file stays")
        XCTAssertTrue(backups("config.local-backup").isEmpty)
    }

    func testWithNoFileAnywhereNothingIsCreated() throws {
        try turnOnICloudDrive()
        XCTAssertEqual(try loc().moveToICloud(), .empty)
        XCTAssertEqual(ConfigLocation.state(of: loc().iCloud), .missing)
    }

    func testTheSecondMacAdoptsTheICloudCopyAndBacksUpItsOwn() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(off, loc().local)
        XCTAssertEqual(try loc().moveToICloud(), .adopted(backedUp: true, downloading: false))
        XCTAssertEqual(read(loc().iCloud), sun, "the iCloud copy is not overwritten")
        XCTAssertEqual(backups("config.local-backup").compactMap { read($0) }, [off])
    }

    func testTheSameFileNeedsNoBackup() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(sun, loc().local)
        XCTAssertEqual(try loc().moveToICloud(), .adopted(backedUp: false, downloading: false))
        XCTAssertTrue(backups("config.local-backup").isEmpty)
    }

    func testAnEvictedICloudCopyIsAdoptedAndTheLocalFileKept() throws {
        try turnOnICloudDrive()
        try put(Data(), ConfigLocation.placeholder(for: loc().iCloud))
        try put(off, loc().local)
        XCTAssertEqual(ConfigLocation.state(of: loc().iCloud), .evicted)
        XCTAssertEqual(try loc().moveToICloud(), .adopted(backedUp: true, downloading: true))
        XCTAssertEqual(backups("config.local-backup").compactMap { read($0) }, [off])
        XCTAssertEqual(ConfigLocation.state(of: loc().iCloud), .evicted, "the placeholder is not replaced")
    }

    func testAdoptingTwiceNeverOverwritesTheFirstLocalBackup() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(off, loc().local)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try loc().moveToICloud(now: t), .adopted(backedUp: true, downloading: false))
        let mine = Data(#"{ "source": "off", "pauseOnBattery": false }"#.utf8)
        try put(mine, loc().local)
        XCTAssertEqual(try loc().moveToICloud(now: t), .adopted(backedUp: true, downloading: false))
        XCTAssertEqual(Set(backups("config.local-backup").compactMap { read($0) }), [off, mine])
    }

    func testTurningOnRefusesWhenTheLocalFileCannotBeRead() throws {
        try turnOnICloudDrive()
        try put(off, loc().local)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: loc().local.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loc().local.path) }
        for there in [false, true] {   // first Mac (no iCloud copy) and next Mac (a copy to adopt)
            if there { try put(sun, loc().iCloud) }
            XCTAssertThrowsError(try loc().moveToICloud()) {
                guard case ConfigLocation.MoveError.localUnreadable = $0 else { return XCTFail("\($0)") }
            }
        }
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loc().local.path)
        XCTAssertEqual(read(loc().local), off)
        XCTAssertEqual(read(loc().iCloud), sun, "the iCloud copy is not replaced")
        XCTAssertTrue(backups("config.local-backup").isEmpty)
    }

    func testThePlaceholderNameIsICloudDrives() {
        XCTAssertEqual(ConfigLocation.placeholder(for: URL(fileURLWithPath: "/a/Daylit/config.json")).path, "/a/Daylit/.config.json.icloud")
    }

    func testTurningOffCopiesTheICloudFileBackAndLeavesIt() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(off, loc().local)
        XCTAssertEqual(try loc().moveToLocal(), .copiedBack(backedUp: true))
        XCTAssertEqual(read(loc().local), sun)
        XCTAssertEqual(read(loc().iCloud), sun, "the other Macs keep theirs")
    }

    func testTurningOffRefusesACloudCopyThatIsNotValidAndKeepsTheLocalFile() throws {
        try turnOnICloudDrive()
        try put(Data("{ half written".utf8), loc().iCloud)
        try put(off, loc().local)
        XCTAssertThrowsError(try loc().moveToLocal()) {
            guard case ConfigLocation.MoveError.cloudCopyInvalid = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(read(loc().local), off)
        XCTAssertTrue(backups().isEmpty)
    }

    func testTurningOffRefusesACloudCopyThatFailsValidation() throws {
        try turnOnICloudDrive()
        try put(Data(#"{ "source": "sun", "location": { "latitude": 100, "longitude": 0 } }"#.utf8), loc().iCloud)
        try put(off, loc().local)
        XCTAssertThrowsError(try loc().moveToLocal())
        XCTAssertEqual(read(loc().local), off)
    }

    func testTurningOffBacksUpADifferentLocalFileBeforeReplacingIt() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(off, loc().local)
        XCTAssertEqual(try loc().moveToLocal(), .copiedBack(backedUp: true))
        XCTAssertEqual(backups().count, 1)
        XCTAssertEqual(read(backups()[0]), off)
        XCTAssertEqual(read(loc().local), sun)
    }

    func testTurningOffWithTheSameLocalFileMakesNoBackup() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(sun, loc().local)
        XCTAssertEqual(try loc().moveToLocal(), .copiedBack(backedUp: false))
        XCTAssertTrue(backups().isEmpty)
    }

    func testTheStarterIsWrittenOnlyWhenThereIsNoFileAndNoPendingDownload() throws {
        let u = loc().local
        XCTAssertEqual(ConfigLocation.openAction(for: u), .writeStarter)
        try put(Data(), ConfigLocation.placeholder(for: u))
        XCTAssertEqual(ConfigLocation.openAction(for: u), .waitForDownload)
        try put(sun, u)
        XCTAssertEqual(ConfigLocation.openAction(for: u), .openExisting)
    }

    func testASecondTurnOffNeverOverwritesTheFirstBackup() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(off, loc().local)
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try loc().moveToLocal(now: t), .copiedBack(backedUp: true))
        // The local file is now `sun`; the user edits it, turns iCloud on and off again, in the same second even.
        let mine = Data(#"{ "source": "off", "pauseOnBattery": false }"#.utf8)
        try put(mine, loc().local)
        XCTAssertEqual(try loc().moveToLocal(now: t), .copiedBack(backedUp: true))
        let b = backups()
        XCTAssertEqual(b.count, 2)
        XCTAssertEqual(Set(b.compactMap { read($0) }), [off, mine])
    }

    func testTurningOffRefusesWhenTheLocalFileCannotBeRead() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        try put(off, loc().local)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: loc().local.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loc().local.path) }
        XCTAssertThrowsError(try loc().moveToLocal()) {
            guard case ConfigLocation.MoveError.localUnreadable = $0 else { return XCTFail("\($0)") }
        }
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: loc().local.path)
        XCTAssertEqual(read(loc().local), off)
        XCTAssertTrue(backups().isEmpty)
    }

    func testTurningOffRefusesACloudCopyWhoseSourceCannotResolve() throws {
        try turnOnICloudDrive()
        try put(Data(#"{ "source": "sun" }"#.utf8), loc().iCloud)   // sun mode, no location
        try put(off, loc().local)
        XCTAssertThrowsError(try loc().moveToLocal()) {
            guard case ConfigLocation.MoveError.cloudCopyInvalid = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(read(loc().local), off)
    }

    func testTurningOffAcceptsAWorkingConfigThatKeepsPerMonitorHomeAssistantEntities() throws {
        // Source switched to the sun, with a valid location; Settings keeps the monitor's HA entities in the file.
        let working = Data(#"""
        { "source": "sun", "location": { "latitude": 51.48, "longitude": 0.0 },
          "monitors": [ { "match": "X", "homeAssistant": { "day": "input_number.a", "blindDown": "input_number.b", "night": "input_number.c" } } ] }
        """#.utf8)
        try turnOnICloudDrive()
        try put(working, loc().iCloud)
        try put(off, loc().local)
        XCTAssertEqual(try loc().moveToLocal(), .copiedBack(backedUp: true))
        XCTAssertEqual(read(loc().local), working)
    }

    func testTheStarterNeverReplacesAFileThatAppearedMeanwhile() throws {
        let u = loc().local
        try put(sun, u)   // the download finished between the check and the write
        XCTAssertEqual(try ConfigLocation.createStarter(off, at: u), .existed)
        XCTAssertEqual(read(u), sun)
    }

    func testTheStarterIsWrittenWhenNothingIsThere() throws {
        let u = loc().local
        XCTAssertEqual(try ConfigLocation.createStarter(off, at: u), .written)
        XCTAssertEqual(read(u), off)
    }

    func testTheStarterWaitsWhenADownloadIsPending() throws {
        let u = loc().local
        try put(Data(), ConfigLocation.placeholder(for: u))
        XCTAssertEqual(try ConfigLocation.createStarter(off, at: u), .downloading)
        XCTAssertNil(read(u))
    }

    func testTurningOffCreatesTheLocalFolder() throws {
        try turnOnICloudDrive()
        try put(sun, loc().iCloud)
        XCTAssertEqual(try loc().moveToLocal(), .copiedBack(backedUp: false))
        XCTAssertEqual(read(loc().local), sun)
    }

    func testTurningOffWithNoICloudFileKeepsTheLocalOne() throws {
        try turnOnICloudDrive()
        try put(off, loc().local)
        XCTAssertEqual(try loc().moveToLocal(), .nothingThere)
        XCTAssertEqual(read(loc().local), off)
    }

    func testTurningOffWaitsForAnEvictedCopy() throws {
        try turnOnICloudDrive()
        try put(Data(), ConfigLocation.placeholder(for: loc().iCloud))
        try put(off, loc().local)
        XCTAssertThrowsError(try loc().moveToLocal()) { XCTAssertEqual($0 as? ConfigLocation.MoveError, .notDownloaded) }
        XCTAssertEqual(read(loc().local), off)
    }

    func testTheStampChangesWhenTheFileIsReplacedAtomically() throws {
        let u = loc().local
        XCTAssertEqual(ConfigLocation.stamp(of: u).state, .missing)
        try put(sun, u)
        let before = ConfigLocation.stamp(of: u)
        XCTAssertEqual(before.state, .present)
        // Same size and modification time: only the inode tells them apart, as when iCloud renames a new copy in.
        let tmp = u.deletingLastPathComponent().appendingPathComponent("new.json")
        try sun.write(to: tmp)
        try fm.setAttributes([.modificationDate: before.modified!], ofItemAtPath: tmp.path)
        _ = try fm.replaceItemAt(u, withItemAt: tmp)
        XCTAssertNotEqual(ConfigLocation.stamp(of: u), before)
        XCTAssertEqual(ConfigLocation.stamp(of: u), ConfigLocation.stamp(of: u))
    }

    func testTheStampSeesEviction() throws {
        let u = loc().iCloud
        try put(Data(), ConfigLocation.placeholder(for: u))
        XCTAssertEqual(ConfigLocation.stamp(of: u).state, .evicted)
    }

    // MARK: reloading

    func testABrokenFileKeepsTheLastGoodConfig() throws {
        let u = loc().iCloud
        try put(sun, u)
        let first = Config.reload(from: u, lastGood: nil)
        XCTAssertEqual(first.config.source, "sun"); XCTAssertNil(first.problem); XCTAssertFalse(first.kept)
        try put(Data(#"{ "source": "#.utf8), u)
        let r = Config.reload(from: u, lastGood: first.config)
        XCTAssertTrue(r.kept)
        XCTAssertEqual(r.config.source, "sun")
        XCTAssertTrue(r.problem?.hasPrefix("config.json is not valid") == true, r.problem ?? "")
    }

    func testABrokenFileWithNothingBeforeGivesTheDefaults() throws {
        try put(Data("[".utf8), loc().local)
        let r = Config.reload(from: loc().local, lastGood: nil)
        XCTAssertFalse(r.kept); XCTAssertNil(r.config.source); XCTAssertNotNil(r.problem)
    }

    func testAnEvictedFileKeepsTheLastGoodConfig() throws {
        let u = loc().iCloud
        try put(Data(), ConfigLocation.placeholder(for: u))
        var last = Config(); last.source = "sun"
        let r = Config.reload(from: u, lastGood: last)
        XCTAssertTrue(r.kept); XCTAssertEqual(r.config.source, "sun"); XCTAssertNotNil(r.problem)
    }

    func testAFileWithABadValueKeepsTheLastGoodConfig() throws {
        // Valid JSON, but latitude 100: a slip in a synced edit must not switch this Mac's automation off.
        try put(Data(#"{ "source": "sun", "location": { "latitude": 100, "longitude": 0 } }"#.utf8), loc().local)
        var last = Config(); last.source = "sun"; last.location = Location(latitude: 10, longitude: 20)
        let r = Config.reload(from: loc().local, lastGood: last)
        XCTAssertTrue(r.kept)
        XCTAssertEqual(r.config.location?.latitude, 10)
        XCTAssertTrue(r.problem?.contains("keeps the last settings") == true)
    }

    func testAFileWithABadValueAndNothingBeforeIsUsedSafely() throws {
        try put(Data(#"{ "source": "sun", "homeAssistant": { "url": "file:///x" } }"#.utf8), loc().local)
        let r = Config.reload(from: loc().local, lastGood: nil)
        XCTAssertFalse(r.kept, "with nothing to keep, validation problems follow load: safe parts only")
        XCTAssertNil(r.config.homeAssistant)
        XCTAssertNotNil(r.problem)
    }

    func testADeletedFileMeansNoConfig() {
        var last = Config(); last.source = "sun"
        let r = Config.reload(from: loc().local, lastGood: last)
        XCTAssertFalse(r.kept); XCTAssertNil(r.config.source); XCTAssertNil(r.problem)
    }
}

final class DataForPatchTests: XCTestCase {
    func testMissingEvictedAndPresent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daylit-patch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("config.json")
        XCTAssertNil(try ConfigLocation.dataForPatch(at: f))
        try Data().write(to: ConfigLocation.placeholder(for: f))
        XCTAssertThrowsError(try ConfigLocation.dataForPatch(at: f)) { XCTAssertEqual($0 as? ConfigLocation.ReadError, .downloading) }
        try Data("{}".utf8).write(to: f)
        XCTAssertEqual(try ConfigLocation.dataForPatch(at: f), Data("{}".utf8))
        try FileManager.default.removeItem(at: f)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: false)   // exists but cannot be read as a file
        XCTAssertThrowsError(try ConfigLocation.dataForPatch(at: f)) {
            if case ConfigLocation.ReadError.unreadable = $0 {} else { XCTFail("expected unreadable, got \($0)") }
        }
    }
}

final class OpenedTests: XCTestCase {
    func testWhatTheWindowSawAndWhenItChanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daylit-opened-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("config.json")
        XCTAssertEqual(ConfigLocation.open(at: f), .file(nil))
        try Data().write(to: ConfigLocation.placeholder(for: f))
        let evicted = ConfigLocation.open(at: f)
        XCTAssertEqual(evicted, .blocked("config.json is still downloading from iCloud Drive"))
        XCTAssertEqual(evicted.blockedReason, "config.json is still downloading from iCloud Drive")
        XCTAssertNil(evicted.data)
        try Data("{}".utf8).write(to: f)   // the download finished
        XCTAssertNotEqual(ConfigLocation.open(at: f), evicted)
        XCTAssertEqual(ConfigLocation.open(at: f).data, Data("{}".utf8))
        try FileManager.default.removeItem(at: f)
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: false)
        let bad = ConfigLocation.open(at: f)
        XCTAssertTrue(bad.blockedReason?.hasPrefix("config.json could not be read (") == true)
    }
}

/// Sleep Screens runs on the config in use, never on a fresh read of the file.
final class SleepScreensSettingsTests: XCTestCase {
    func testSettingsComeFromTheConfigInUse() {
        let (c, _) = Config.parse(Data(#"{ "sleepScreens": { "delay": 12, "wakeOnDevices": false } }"#.utf8))
        let s = SleepScreensRule.settings(inUse: c)
        XCTAssertEqual(s.delay, 12)
        XCTAssertFalse(s.wakeOnDevices)
    }

    func testWithNothingLoadedYetTheDefaultsApply() {
        let s = SleepScreensRule.settings(inUse: nil)
        XCTAssertEqual(s.delay, SleepScreensRule.defaultDelay)
        XCTAssertTrue(s.wakeOnDevices)
    }

    func testABrokenFileLeavesTheLastGoodSettingsInUse() throws {
        let (good, _) = Config.parse(Data(#"{ "sleepScreens": { "delay": 12 } }"#.utf8))
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("daylit-sleep-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: f) }
        try Data("{ half written".utf8).write(to: f)
        let r = Config.reload(from: f, lastGood: good)
        XCTAssertTrue(r.kept)
        XCTAssertEqual(SleepScreensRule.settings(inUse: r.config).delay, 12)
    }
}

final class ConfigProblemsTests: XCTestCase {
    func problems(_ json: String) -> [String] {
        let (c, err) = Config.parse(Data(json.utf8))
        return (c ?? Config()).problems(parseError: err)
    }
    func testAGoodConfigHasNoProblems() { XCTAssertEqual(problems(#"{ "source": "off" }"#), []) }
    func testSunWithoutALocationIsAProblem() { XCTAssertFalse(problems(#"{ "source": "sun" }"#).isEmpty) }
    func testAParseErrorIsAProblem() { XCTAssertFalse(problems(#"{ "source": "off", "location": { "latitude": 100, "longitude": 0 } }"#).isEmpty) }
    func testAMonitorWithHomeAssistantEntitiesNeedsThatSource() {
        let j = #"{ "source": "off", "monitors": [ { "match": "X", "homeAssistant": { "day": "input_number.a", "blindDown": "input_number.b", "night": "input_number.c" } } ] }"#
        XCTAssertFalse(problems(j).isEmpty)
    }
    func testAnUnknownControlIsAProblem() {
        XCTAssertFalse(problems(#"{ "source": "off", "monitors": [ { "match": "X", "control": "magic" } ] }"#).isEmpty)
    }
}
