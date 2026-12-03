// How ColorSync lays out a display's device info (ColorSyncDevice.h, ColorSyncDeviceCopyDeviceInfo):
//   kColorSyncFactoryProfiles: { <profile ID>: { URL, description }, ..., kColorSyncDeviceDefaultProfileID: <profile ID> }
//   kColorSyncCustomProfiles:  { <profile ID>: URL or kCFNull (unset) }
// A custom profile is stored under the ID of the factory profile it replaces, not under the "default" key itself, so reading
// one means finding the default profile's ID first. The constants are passed in, so this has no ColorSync dependency and the
// layout can be tested with a plain dictionary.
import Foundation

public enum ColorSyncLayout {
    /// The ID of the display's default factory profile, or nil when the info has none.
    public static func defaultProfileID(info: [String: Any], factoryKey: String, defaultIDKey: String) -> String? {
        guard let factory = info[factoryKey] as? [String: Any] else { return nil }
        if let s = factory[defaultIDKey] as? String { return s }
        return (factory[defaultIDKey] as? NSNumber)?.stringValue
    }

    /// The custom profile set for profile `id`, or nil when none is (a missing entry, or kCFNull which means unset).
    public static func customURL(info: [String: Any], customKey: String, id: String) -> URL? {
        (info[customKey] as? [String: Any])?[id] as? URL
    }
}
