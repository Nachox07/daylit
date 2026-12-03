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

    /// Makes the profile called `name` the display's profile (a custom profile for this user; the display's own factory
    /// profile stays where it is).
    static func set(_ name: String, uuid: String, installed: [Option]) -> Outcome {
        guard let option = resolve(name, in: options(for: uuid, installed: installed)) else { return .missing }
        guard let id = CFUUIDCreateFromString(nil, uuid as CFString) else { return .refused("no display id") }
        let profiles = [kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String: option.url as CFURL] as CFDictionary
        return ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id, profiles) ? .done : .refused("ColorSync refused it")
    }
}
