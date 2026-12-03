// The one line on a monitor's card in the panel that says what Daylit is doing with that monitor right now.
// It only describes: nothing here decides a brightness. Twin of mac/Sources/DaylitCore/CardStatus.swift, with the
// same cases (tests/parity/card-status.json). No WPF or Win32 here: the test project compiles this file.
namespace Daylit;

static class CardStatus {
    /// Why the monitor is not following the automatic level, most specific reason first; null when it simply is
    /// (or when there is no automatic mode to follow).
    /// tvOn: TV mode is on (macOS only; Windows always passes false). mirroredTo: the name of the screen this
    /// monitor mirrors, if any (macOS only; Windows passes null). paused: "Pause on battery" is holding automatic
    /// work. automaticOff: a source is set but the Automatic switch is off.
    public static string? Line(bool tvOn, string? mirroredTo, bool paused, bool automaticOff) {
        if (tvOn) return "Dimmed for TV mode";
        if (mirroredTo?.Trim() is { Length: > 0 } name) return "Mirrored to " + name;
        if (paused) return "Paused on battery";
        if (automaticOff) return "Automatic is off";
        return null;
    }
}
