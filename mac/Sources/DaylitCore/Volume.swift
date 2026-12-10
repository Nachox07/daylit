// A monitor's speaker volume over DDC (VCP code 0x62): when the slider and keys may be offered, and how a percent
// maps to the monitor's own scale. windows/Volume.cs is the twin; tests/parity/volume.json holds the shared cases.
//
// Nothing is offered for a monitor that does not report the feature: Windows needs the monitor to list 0x62 in its
// capabilities string AND to answer a read; macOS (m1ddc cannot read the string) needs the read to work.
// Mute (0x8D) is left out on purpose: the slider at 0 does the job and a second control would need its own state.
import Foundation

public enum VolumeRule {
    /// VCP code of the speaker volume.
    public static let code = 0x62
    /// What one volume key press moves, in percent.
    public static let step = 5

    /// Offer volume for this monitor? `listed` is the feature list from its capabilities string (nil: cannot be read,
    /// macOS), `readable` whether a read of the volume answered with a usable value.
    public static func offered(listed: Set<Int>?, readable: Bool) -> Bool {
        readable && (listed?.contains(code) ?? true)
    }

    /// The monitor's raw value for `percent` (0-100, clamped) on a scale that ends at `max` (a monitor that reports
    /// none, or nonsense, counts as 100).
    public static func raw(percent: Int, max: Int) -> Int {
        let m = max > 0 && max <= 65535 ? max : 100
        let p = Swift.min(100, Swift.max(0, percent))
        return Int((Double(p * m) / 100).rounded(.toNearestOrEven))
    }

    /// The percent for a raw reading; nil when the reading is outside the monitor's own scale (a garbled answer).
    public static func percent(raw: Int, max: Int) -> Int? {
        let m = max > 0 && max <= 65535 ? max : 100
        guard raw >= 0, raw <= m else { return nil }
        return Int((Double(raw) * 100 / Double(m)).rounded(.toNearestOrEven))
    }

    /// Where a volume key press goes from `current`.
    public static func pressed(current: Int, up: Bool) -> Int {
        Swift.min(100, Swift.max(0, current + (up ? step : -step)))
    }
}
