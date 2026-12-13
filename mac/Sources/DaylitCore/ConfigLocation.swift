// Where config.json lives: ~/.config/daylit, or iCloud Drive when "Keep settings in iCloud Drive" is on,
// so every Mac signed in to the same iCloud reads the same file. DAYLIT_CONFIG wins over both.
// Moving the file in and out of iCloud Drive and noticing a change from another Mac are here, so the
// tests can run them on plain folders. No iCloud API is used: iCloud Drive is a folder in the home
// folder, and the app needs no iCloud entitlement for it.
import Foundation

public struct ConfigLocation {
    /// UserDefaults key for the switch. It cannot live in the file it moves.
    public static let defaultsKey = "configInICloud"

    public let home: URL
    /// DAYLIT_CONFIG, when set.
    public let override: URL?

    public init(home: URL, environment: [String: String] = [:]) {
        self.home = home
        if let p = environment["DAYLIT_CONFIG"], !p.isEmpty { override = URL(fileURLWithPath: p) } else { override = nil }
    }

    /// This user's home folder and environment.
    public static var system: ConfigLocation {
        ConfigLocation(home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment)
    }

    public var local: URL { home.appendingPathComponent(".config/daylit/config.json") }
    /// Where a copy of the local file goes before iCloud replaces or shadows it: `<prefix>-YYYYMMDD-HHMMSS.json`, and a
    /// number when that name is taken, so an earlier backup is never overwritten.
    public func newBackup(prefix: String, now: Date = Date()) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = local.deletingLastPathComponent(), stamp = f.string(from: now)
        var url = dir.appendingPathComponent("\(prefix)-\(stamp).json"), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(prefix)-\(stamp)-\(n).json"); n += 1
        }
        return url
    }
    /// The local file as it was when this Mac adopted the iCloud copy.
    public func newAdoptBackup(now: Date = Date()) -> URL { newBackup(prefix: "config.local-backup", now: now) }
    /// The local file as it was when iCloud was turned off over it.
    public func newTurnOffBackup(now: Date = Date()) -> URL { newBackup(prefix: "config.before-icloud-off", now: now) }

    /// The local file's bytes: nil only when there is no file; any other read error throws, so a caller never
    /// replaces or skips backing up a file it could not read.
    func localBytes() throws -> Data? {
        do { return try Data(contentsOf: local) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return nil }
        catch { throw MoveError.localUnreadable(error.localizedDescription) }
    }
    public var iCloudDrive: URL { home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true) }
    public var iCloud: URL { iCloudDrive.appendingPathComponent("Daylit/config.json") }

    /// iCloud Drive is on for this user when its folder exists.
    public var iCloudAvailable: Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: iCloudDrive.path, isDirectory: &dir) && dir.boolValue
    }

    /// Why the switch cannot be used here, or nil.
    public var iCloudBlocked: String? {
        if override != nil { return "DAYLIT_CONFIG is set, so Daylit uses that file." }
        if !iCloudAvailable { return "iCloud Drive is not turned on for this Mac (System Settings → Apple Account → iCloud)." }
        return nil
    }

    /// The file to read and write. With the switch on but iCloud Drive gone (signed out), the local file.
    public func path(useICloud: Bool) -> URL {
        if let override { return override }
        return useICloud && iCloudAvailable ? iCloud : local
    }

    // MARK: the file's state

    public enum FileState: Equatable { case missing, present, evicted }

    /// The name iCloud Drive gives a file it has removed from this Mac to save space: `.config.json.icloud`.
    public static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
    }

    public static func state(of url: URL) -> FileState {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return .present }
        return fm.fileExists(atPath: placeholder(for: url).path) ? .evicted : .missing
    }

    public enum ReadError: Error, Equatable {
        /// iCloud Drive has the file but not on this Mac yet.
        case downloading
        case unreadable(String)

        /// What to show the user.
        public var message: String {
            switch self {
            case .downloading: return "config.json is still downloading from iCloud Drive"
            case .unreadable(let why): return "config.json could not be read (\(why))"
            }
        }
    }

    /// What a window that edits the file saw when it looked: the bytes (nil: no file), or why it could not
    /// look. Two looks compare equal only when nothing changed, and a blocked look never equals a file,
    /// so the window notices when an evicted file has arrived.
    public enum Opened: Equatable {
        case file(Data?)
        case blocked(String)

        public var data: Data? { if case .file(let d) = self { return d }; return nil }
        public var blockedReason: String? { if case .blocked(let r) = self { return r }; return nil }
    }

    public static func open(at url: URL) -> Opened {
        do { return .file(try dataForPatch(at: url)) }
        catch let e as ReadError { return .blocked(e.message) }
        catch { return .blocked(ReadError.unreadable(error.localizedDescription).message) }
    }

    /// The config's bytes for a read-modify-write: nil only when there is no file at all. An evicted
    /// file or a read error throws, so a caller never rebuilds (and overwrites) a config it could not read.
    public static func dataForPatch(at url: URL) throws -> Data? {
        switch state(of: url) {
        case .missing: return nil
        case .evicted: throw ReadError.downloading
        case .present:
            do { return try Data(contentsOf: url) } catch { throw ReadError.unreadable(error.localizedDescription) }
        }
    }

    /// What changes when the file does: iCloud replaces it by renaming a new one over it, so the inode
    /// changes even when the time and size happen to stay the same.
    public struct Stamp: Equatable {
        public var state: FileState
        public var modified: Date?
        public var size: Int?
        public var inode: Int?
    }

    /// A stat only: it never reads the file, so it never makes iCloud download it.
    public static func stamp(of url: URL) -> Stamp {
        let s = state(of: url)
        guard s == .present, let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return Stamp(state: s) }
        return Stamp(state: s, modified: a[.modificationDate] as? Date, size: (a[.size] as? NSNumber)?.intValue,
                     inode: (a[.systemFileNumber] as? NSNumber)?.intValue)
    }

    // MARK: turning the switch on and off

    public enum MoveError: Error, Equatable {
        case noICloudDrive
        case overridden
        /// The iCloud copy is not on this Mac yet; iCloud is downloading it.
        case notDownloaded
        /// The iCloud copy is not a config Daylit can use (half written, bad JSON, a value that fails the checks).
        /// The local file is left as it is.
        case cloudCopyInvalid(String)
        /// The local file exists but cannot be read, so it cannot be backed up before it is replaced.
        case localUnreadable(String)
    }

    public enum StarterResult: Equatable { case written, existed, downloading }

    /// Writes a starter config only when nothing is there, with exclusive creation: a file that arrived since the
    /// caller looked (an iCloud download finishing) is never replaced.
    public static func createStarter(_ data: Data, at url: URL) throws -> StarterResult {
        switch state(of: url) {
        case .present: return .existed
        case .evicted: return .downloading
        case .missing: break
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if fd < 0 {
            if errno == EEXIST { return state(of: url) == .evicted ? .downloading : .existed }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try h.write(contentsOf: data)
        return .written
    }

    public enum OpenAction: Equatable {
        /// No file and none on its way: a starter may be written.
        case writeStarter
        case openExisting
        /// iCloud has the file but not on this Mac yet: writing a starter would replace it.
        case waitForDownload
    }

    /// What Open Config File may do with the file at `url`.
    public static func openAction(for url: URL) -> OpenAction {
        switch state(of: url) {
        case .missing: return .writeStarter
        case .present: return .openExisting
        case .evicted: return .waitForDownload
        }
    }

    public enum Enabled: Equatable {
        /// First Mac: the local file is now the iCloud copy.
        case copiedLocal
        /// Nothing to copy: the file is created in iCloud Drive on the first save.
        case empty
        /// Another Mac put its settings there first. `backedUp`: the local file was different and is
        /// kept as config.local-backup-<time>.json. `downloading`: the copy is still on its way to this Mac.
        case adopted(backedUp: Bool, downloading: Bool)
    }

    /// Turns the switch on. The caller saves the switch only when this does not throw.
    public func moveToICloud(now: Date = Date()) throws -> Enabled {
        if override != nil { throw MoveError.overridden }
        guard iCloudAvailable else { throw MoveError.noICloudDrive }
        let fm = FileManager.default
        let there = Self.state(of: iCloud)
        let mine = try localBytes()
        if there == .missing {
            guard let mine else { return .empty }
            try fm.createDirectory(at: iCloud.deletingLastPathComponent(), withIntermediateDirectories: true)
            try mine.write(to: iCloud, options: .atomic)
            return .copiedLocal
        }
        // An evicted copy cannot be compared without waiting for it: keep the local file to be safe.
        var backedUp = false
        if let mine, there == .evicted || (try? Data(contentsOf: iCloud)) != mine {
            try mine.write(to: newAdoptBackup(now: now), options: .atomic)
            backedUp = true
        }
        return .adopted(backedUp: backedUp, downloading: there == .evicted)
    }

    public enum Disabled: Equatable {
        /// The iCloud copy is now the local file too. `backedUp`: the local file was different and is kept
        /// as config.before-icloud-off-<time>.json.
        case copiedBack(backedUp: Bool)
        /// No iCloud copy: the local file is used as it is.
        case nothingThere
    }

    /// Turns the switch off: this Mac keeps the settings it has now. The iCloud copy is left alone for the other Macs.
    /// Known limits, left alone on purpose (millisecond windows): a config from another Mac that arrives between the
    /// existence check and the write, and an editor that saves between the read and the replace below.
    public func moveToLocal(now: Date = Date()) throws -> Disabled {
        if override != nil { throw MoveError.overridden }
        switch Self.state(of: iCloud) {
        case .missing: return .nothingThere
        case .evicted: throw MoveError.notDownloaded
        case .present:
            let d = try Data(contentsOf: iCloud)
            // Check before touching the working file, and refuse only what would stop the app working: a parse or
            // validation error, or a source that does not resolve (sun with no location). Not the whole --check-config
            // list: a working config can keep per-monitor Home Assistant entities after the source moved to the sun.
            let (c, err) = Config.parse(d)
            guard let c, err == nil else { throw MoveError.cloudCopyInvalid(err ?? "config.json is not valid") }
            if let why = c.resolvedSource().1 { throw MoveError.cloudCopyInvalid(why) }
            let fm = FileManager.default
            try fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Only a file that is really not there may skip the backup; any other read error stops the switch.
            let mine = try localBytes()
            var backedUp = false
            if let mine, mine != d {
                try mine.write(to: newTurnOffBackup(now: now), options: .atomic)
                backedUp = true
            }
            try d.write(to: local, options: .atomic)
            return .copiedBack(backedUp: backedUp)
        }
    }
}

extension Config {
    /// Loading again after the file changed, possibly on another Mac. Unlike `load`, a file that cannot
    /// be used right now (not valid JSON, a value that fails validation, half written, or evicted by iCloud
    /// and still downloading)
    /// keeps the last config that loaded, with the problem to show. `kept` says the old one is still in use.
    public static func reload(from url: URL, lastGood: Config?) -> (config: Config, problem: String?, kept: Bool) {
        switch ConfigLocation.state(of: url) {
        case .missing:
            return (Config(), nil, false)
        case .evicted:
            return (lastGood ?? Config(), "config.json is still downloading from iCloud Drive", lastGood != nil)
        case .present:
            guard let d = try? Data(contentsOf: url) else {
                return (lastGood ?? Config(), "config.json could not be read", lastGood != nil)
            }
            let (c, err) = parse(d)
            if let c, err == nil { return (c, nil, false) }
            // Not valid JSON, or a value that fails the checks (latitude 100, a bad entity id): keep the last
            // settings that loaded rather than run on the safe parts. With nothing loaded before, load's safe parts.
            guard let lastGood else { return (c ?? Config(), err, false) }
            return (lastGood, (err ?? "config.json is not valid") + ". Daylit keeps the last settings that loaded", true)
        }
    }
}
