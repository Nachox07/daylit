// Color profiles per display, through ColorSync: which ones can be chosen, which one a display uses now,
// and setting one. A DDC color preset (VCP 0x14) is not here: m1ddc can neither read a monitor's capabilities
// nor write that code, so presets are Windows only.
import AppKit
import ColorSync
import DaylitCore

enum ColorProfiles {
    /// Snapshots show these names instead of whatever this Mac has installed.
    nonisolated(unsafe) static var fixedNames: [String]? = nil

    struct Option: Equatable { let name: String; let url: URL }

    private final class Collector { var urls: [URL] = [] }

    /// A profile's description as ColorSync shows it ("sRGB IEC61966-2.1"), and whether it is a display profile.
    private static func read(_ url: URL) -> (name: String, display: Bool)? {
        guard let p = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue(),
              let name = ColorSyncProfileCopyDescriptionString(p)?.takeRetainedValue() as String? else { return nil }
        // The file's own first bytes: ColorSync's copy of the header has its 32-bit words byte-swapped.
        let header = (try? FileHandle(forReadingFrom: url)).flatMap { h in defer { try? h.close() }; return try? h.read(upToCount: 40) }
        return (name, ColorRule.isDisplayProfile(header: Array(header ?? Data())))
    }

    /// The display profiles installed on this Mac, plus the display's own factory profile, by name. Profiles for
    /// printers, scanners and other devices are left out.
    static func options(for uuid: String) -> [Option] {
        var urls: [URL] = []
        let box = Collector()
        let callback: ColorSyncProfileIterateCallback = { dict, info in
            guard let info, let dict = dict as? [String: Any],
                  let url = dict[kColorSyncProfileURL.takeUnretainedValue() as String] as? URL else { return true }
            Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue().urls.append(url)
            return true
        }
        ColorSyncIterateInstalledProfiles(callback, nil, Unmanaged.passUnretained(box).toOpaque(), nil)
        urls += box.urls
        if let id = CFUUIDCreateFromString(nil, uuid as CFString),
           let info = ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id)?.takeRetainedValue() as? [String: Any],
           let factory = info[kColorSyncFactoryProfiles.takeUnretainedValue() as String] as? [String: Any] {
            for (_, v) in factory {
                if let d = v as? [String: Any], let u = d[kColorSyncDeviceProfileURL.takeUnretainedValue() as String] as? URL { urls.append(u) }
            }
        }
        var seen = Set<String>(), out: [Option] = []
        for u in urls {
            guard let r = read(u), r.display, seen.insert(r.name.lowercased()).inserted else { continue }
            out.append(Option(name: r.name, url: u))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The names to offer in Settings for a display.
    static func names(for uuid: String) -> [String] { fixedNames ?? options(for: uuid).map(\.name) }

    /// The profile the display uses now, by its description; nil when it cannot be read.
    static func current(_ id: CGDirectDisplayID) -> String? {
        guard let data = CGDisplayCopyColorSpace(id).copyICCData(),
              let p = ColorSyncProfileCreate(data, nil)?.takeRetainedValue() else { return nil }
        return ColorSyncProfileCopyDescriptionString(p)?.takeRetainedValue() as String?
    }

    /// Makes `name` the display's profile (a custom profile for this user, which the display's own factory profile
    /// stays under). nil on success, else why not.
    static func set(_ name: String, uuid: String) -> String? {
        guard let option = options(for: uuid).first(where: { ColorRule.same($0.name, name) }) else { return "profile \"\(name)\" is not installed" }
        guard let id = CFUUIDCreateFromString(nil, uuid as CFString) else { return "no display id" }
        let profiles = [kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String: option.url as CFURL] as CFDictionary
        return ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass.takeUnretainedValue(), id, profiles) ? nil : "ColorSync refused it"
    }
}
