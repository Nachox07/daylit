// A monitor's speaker volume over DDC/CI (VCP code 0x62): when the slider and keys may be offered, and how a percent
// maps to the monitor's own scale. mac/Sources/DaylitCore/Volume.swift is the twin; tests/parity/volume.json holds the shared cases.
//
// Nothing is offered for a monitor that does not report the feature: Windows needs the monitor to list 0x62 in its
// capabilities string AND to answer a read; macOS (m1ddc cannot read the string) needs the read to work.
// Mute (0x8D) is left out on purpose: the slider at 0 does the job and a second control would need its own state.
namespace Daylit;

static class VolumeRule {
    /// VCP code of the speaker volume.
    public const int Code = 0x62;
    /// What one volume key press moves, in percent.
    public const int Step = 5;

    /// Offer volume for this monitor? `listed` is the feature list from its capabilities string (null: cannot be read),
    /// `readable` whether a read of the volume answered with a usable value.
    public static bool Offered(HashSet<int>? listed, bool readable) => readable && (listed?.Contains(Code) ?? true);

    /// The monitor's raw value for `percent` (0-100, clamped) on a scale that ends at `max` (a monitor that reports
    /// none, or nonsense, counts as 100).
    public static int Raw(int percent, int max) {
        int m = max is > 0 and <= 65535 ? max : 100;
        int p = Math.Clamp(percent, 0, 100);
        return (int)Math.Round(p * m / 100.0, MidpointRounding.ToEven);
    }

    /// The percent for a raw reading; null when the reading is outside the monitor's own scale (a garbled answer).
    public static int? Percent(int raw, int max) {
        int m = max is > 0 and <= 65535 ? max : 100;
        if (raw < 0 || raw > m) return null;
        return (int)Math.Round(raw * 100.0 / m, MidpointRounding.ToEven);
    }

    /// Where a volume key press goes from `current`.
    public static int Pressed(int current, bool up) => Math.Clamp(current + (up ? Step : -Step), 0, 100);
}
