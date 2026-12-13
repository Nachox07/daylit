// Color profiles per display, through ColorSync: which ones can be chosen, which one a display uses now,
// and setting one. A DDC color preset (VCP 0x14) is not here: m1ddc can neither read a monitor's capabilities
// nor write that code, so presets are Windows only.
import AppKit
import ColorSync
import DaylitCore

enum ColorProfiles {
    /// Snapshots show these names instead of whatever this Mac has installed.
    nonisolated(unsafe) static var fixedNames: [String]? = nil

    /// A profile file. Profiles are told apart by their file, never by their description: two files can share one
    /// (the display's own profile and a copy of it), and a name in the config picks between them with `resolve`.
    struct Option: Equatable { let name: String; let url: URL; let factory: Bool }

    private final class Collector { var urls: [URL] = [] }

    /// A profile's description as ColorSync shows it ("sRGB IEC61966-2.1"), and whether it is an RGB display profile.
    private static func read(_ url: URL) -> (name: String, display: Bool)? {
        guard let p = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue(),
              let name = ColorSyncProfileCopyDescriptionString(p)?.takeRetainedValue() as String? else { return nil }
        // The file's own first bytes: ColorSync's copy of the header has its 32-bit words byte-swapped.
        let header = (try? FileHandle(forReadingFrom: url)).flatMap { h in defer { try? h.close() }; return try? h.read(upToCount: 40) }
        return (name, ColorRule.isDisplayProfile(header: Array(header ?? Data())))
    }

    /// The RGB display profiles installed on this Mac, one per file. Reads every file, so call it once per use and off
    /// the main thread when a window waits for it. Right after login ColorSync may still be filling its list: a
    /// profile missing from this first pass is looked for again later (see `set`).
    static func installed() -> [Option] {
        let box = Collector()
        let callback: ColorSyncProfileIterateCallback = { dict, info in
            guard let info, let dict = dict as? [String: Any],
                  let url = dict[kColorSyncProfileURL.takeUnretainedValue() as String] as? URL else { return true }
            Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue().urls.append(url)
            return true
        }
        ColorSyncIterateInstalledProfiles(callback, nil, Unmanaged.passUnretained(box).toOpaque(), nil)
        return options(from: box.urls, factory: false)
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [Option]? = nil
    nonisolated(unsafe) private static var refreshing = false

    /// The installed profiles as last scanned, or nil before the first scan. The scan opens every profile file, so the app
    /// reads this cache on the main thread and refreshes it in the background (`refresh`).
    static func cached() -> [Option]? { cacheLock.lock(); defer { cacheLock.unlock() }; return cache }

    /// Scans in the background and keeps the result; `done` runs on the main queue with it. Started at launch and after every
    /// display change, so a profile installed meanwhile is found; a scan already running is not started twice.
    static func refresh(done: (@Sendable () -> Void)? = nil) {
        cacheLock.lock()
        if refreshing { cacheLock.unlock(); return }
        refreshing = true
        cacheLock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let list = installed()
            cacheLock.lock(); cache = list; refreshing = false; cacheLock.unlock()
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// The display's own factory profiles.
    static func factory(for uuid: String) -> [Option] {
        guard let id = CFUUIDCreateFromString(nil, uuid as CFString),
              let info = ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id)?.takeRetainedValue() as? [String: Any],
              let factory = info[kColorSyncFactoryProfiles.takeUnretainedValue() as String] as? [String: Any] else { return [] }
        let urls = factory.values.compactMap { ($0 as? [String: Any])?[kColorSyncDeviceProfileURL.takeUnretainedValue() as String] as? URL }
        return options(from: urls, factory: true)
    }

    private static func options(from urls: [URL], factory: Bool) -> [Option] {
        var seen = Set<String>(), out: [Option] = []
        for u in urls {
            guard seen.insert(u.standardizedFileURL.path).inserted, let r = read(u), r.display else { continue }
            out.append(Option(name: r.name, url: u, factory: factory))
        }
        return out
    }

    /// What can be chosen for a display: its own profiles first, then the installed ones, each file once.
    static func options(for uuid: String, installed: [Option]) -> [Option] {
        let own = factory(for: uuid)
        let ownPaths = Set(own.map { $0.url.standardizedFileURL.path })
        return own + installed.filter { !ownPaths.contains($0.url.standardizedFileURL.path) }
    }

    /// The file a profile name means for this display: its own factory profile when it has that name, else the
    /// first installed one. Names are compared like ColorRule does (case and spaces do not matter).
    static func resolve(_ name: String, in options: [Option]) -> Option? {
        let same = options.filter { ColorRule.same($0.name, name) }
        return same.first(where: \.factory) ?? same.first
    }

    /// The names to show in Settings, sorted, each once (files that share a name are one choice: `resolve` picks).
    static func names(for uuid: String, installed: [Option]) -> [String] {
        if let fixedNames { return fixedNames }
        var seen = Set<String>()
        return options(for: uuid, installed: installed).map(\.name).filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The profile the display uses now, by its description; nil when it cannot be read.
    static func current(_ id: CGDirectDisplayID) -> String? {
        guard let data = CGDisplayCopyColorSpace(id).copyICCData(),
              let p = ColorSyncProfileCreate(data, nil)?.takeRetainedValue() else { return nil }
        return ColorSyncProfileCopyDescriptionString(p)?.takeRetainedValue() as String?
    }

    enum Outcome: Equatable {
        case done
        case missing           // no such profile (yet): the list may still be filling, so the caller tries again for a while
        case refused(String)
    }

    private static func deviceInfo(_ uuid: String) -> [String: Any]? {
        guard let id = CFUUIDCreateFromString(nil, uuid as CFString) else { return nil }
        return ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id)?.takeRetainedValue() as? [String: Any]
    }

    /// The ID ColorSync gives the display's default profile (custom profiles are filed under it, ColorSyncLayout).
    private static func defaultID(_ info: [String: Any]) -> String {
        ColorSyncLayout.defaultProfileID(info: info, factoryKey: kColorSyncFactoryProfiles.takeUnretainedValue() as String,
                                         defaultIDKey: kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String)
            ?? kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String
    }

    /// The custom profile this user has set as the display's default, if any (a factory profile alone is no custom one).
    /// `readable` is false when ColorSync did not answer: that is not "no custom profile".
    static func customDefault(uuid: String) -> (readable: Bool, url: URL?) {
        guard let info = deviceInfo(uuid) else { return (false, nil) }
        return (true, ColorSyncLayout.customURL(info: info, customKey: kColorSyncCustomProfiles.takeUnretainedValue() as String, id: defaultID(info)))
    }

    fileprivate static func setCustom(_ url: URL?, uuid: String) -> Bool {
        guard let id = CFUUIDCreateFromString(nil, uuid as CFString), let info = deviceInfo(uuid) else { return false }
        // No URL: the custom profile is removed (kCFNull), which brings the display's own factory profile back.
        let value: Any = url.map { $0 as CFURL } ?? NSNull()
        let profiles = [defaultID(info): value] as CFDictionary
        return ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id, profiles)
    }

    // What Daylit changed, by display UUID, kept in the app's preferences so a quit, a crash or a restart does not lose it:
    // clearing the choice later puts back the custom profile there was before Daylit's first write (none: the display's
    // own), as long as the display still has the profile Daylit set.
    private static let undoKey = "colorUndo"
    private static func undo() -> [String: [String: String]] { UserDefaults.standard.dictionary(forKey: undoKey) as? [String: [String: String]] ?? [:] }
    private static func saveUndo(_ d: [String: [String: String]]) { UserDefaults.standard.set(d, forKey: undoKey) }
    static func hasUndo(uuid: String) -> Bool { undo()[uuid] != nil }

    /// Makes the profile called `name` the display's profile (a custom profile for this user; the display's own factory
    /// profile stays where it is). The first time, the custom profile that was there before is remembered, and so is the
    /// file Daylit set, which is how a later restore knows the display still has Daylit's profile.
    static func set(_ name: String, uuid: String, installed: [Option]) -> Outcome {
        guard let option = resolve(name, in: options(for: uuid, installed: installed)) else { return .missing }
        let (readable, before) = customDefault(uuid: uuid)
        guard readable else { return .refused("ColorSync did not say which profile the display has") }
        let previous = undo()
        var all = previous
        let prev = previous[uuid]
        // lastURL / confirmed: what Daylit has confirmed on this display (light and dark alternate); pendingURL: the write under way.
        all[uuid] = ["before": prev?["before"] ?? before?.absoluteString ?? "", "lastURL": prev?["lastURL"] ?? "", "confirmed": prev?["confirmed"] ?? "",
                     "pendingURL": option.url.standardizedFileURL.path, "pendingAt": String(Date().timeIntervalSince1970)]   // remembered before the write
        saveUndo(all)
        guard setCustom(option.url, uuid: uuid) else { saveUndo(previous); return .refused("ColorSync refused it") }
        // Daylit owns the profile only when ColorSync shows exactly the file it asked for (one short retry while it still shows the old
        // one). The old value, or no answer, is unknown (a slow display): the write stays pending and a later read decides. Anything else is
        // the user's or another program's: it is never put back over.
        var shown = customDefault(uuid: uuid)
        let asked = option.url.standardizedFileURL.path
        let old = before?.standardizedFileURL.path
        if shown.readable, shown.url?.standardizedFileURL.path != asked, shown.url?.standardizedFileURL.path == old {
            Thread.sleep(forTimeInterval: 0.25)
            shown = customDefault(uuid: uuid)
        }
        if shown.readable {
            let path = shown.url?.standardizedFileURL.path
            if path != asked && path == old { return .done }   // unknown: stays pending
            var after = undo()
            after[uuid]?["pendingURL"] = nil
            after[uuid]?["pendingAt"] = nil
            if path == asked {
                after[uuid]?["lastURL"] = asked
                let known = (after[uuid]?["confirmed"] ?? "").split(separator: "\n").map(String.init)
                if !known.contains(asked) { after[uuid]?["confirmed"] = (known + [asked]).joined(separator: "\n") }
            }
            saveUndo(after)
        }
        return .done
    }

    enum RestoreResult: Equatable { case done, retryLater, failed(String) }

    /// ColorSync as `ColorRestore` sees it: profiles are compared by file path.
    private struct Access: ColorProfileAccess {
        let uuid: String
        func current() -> (readable: Bool, name: String?) {
            let (readable, url) = ColorProfiles.customDefault(uuid: uuid)
            return (readable, url?.standardizedFileURL.path)
        }
        func put(_ name: String?) -> Bool { ColorProfiles.setCustom(name.map { URL(fileURLWithPath: $0) }, uuid: uuid) }
    }

    /// Puts back what Daylit changed for this display: the custom profile there was before its first write (none: the
    /// display's own profile), but only while the display's custom profile is still the file Daylit set; another one,
    /// picked by hand since, stays (whatever its description) and the record is dropped. The record is deleted only after
    /// the original was read back from ColorSync. When ColorSync does not answer (or the display is gone), the record stays
    /// and it is tried again later.
    static func restore(uuid: String) -> RestoreResult {
        var all = undo()
        guard let rec = all[uuid] else { return .done }
        let before = (rec["before"] ?? "").isEmpty ? nil : URL(string: rec["before"] ?? "")?.standardizedFileURL.path
        // A write not seen yet counts for 7 days; after that the display's own state decides.
        let age = Date().timeIntervalSince1970 - (Double(rec["pendingAt"] ?? "") ?? 0)
        let pending = (rec["pendingURL"] ?? "").isEmpty || age >= 7 * 24 * 3600 ? nil : rec["pendingURL"]
        let last = (rec["lastURL"] ?? "").isEmpty ? nil : rec["lastURL"]
        let confirmed = (rec["confirmed"] ?? "").split(separator: "\n").map(String.init)
        switch ColorRestore.profile(last: last, confirmed: confirmed, pending: pending, before: before, access: Access(uuid: uuid)) {
        case .retryLater: return .retryLater
        case .failed(let why): return .failed(why)
        case .done:
            all[uuid] = nil
            saveUndo(all)
            return .done
        }
    }

    /// Every display Daylit changed and has not put back (the records, so a display that is unplugged now is tried too and
    /// simply keeps its record).
    static func pendingUUIDs() -> [String] { Array(undo().keys) }
}
