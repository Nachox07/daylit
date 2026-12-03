// The one line on a monitor's card in the panel that says what Daylit is doing with that monitor right now.
// It only describes: nothing here decides a brightness. windows/CardStatus.cs is its twin, with the same cases
// (tests/parity/card-status.json).

public enum CardStatus {
    /// Why the monitor is not following the automatic level, most specific reason first; nil when it simply is
    /// (or when there is no automatic mode to follow).
    /// - tvOn: TV mode is on (macOS only; Windows always passes false).
    /// - mirroredTo: the name of the screen this monitor mirrors, if any (macOS only; Windows passes nil).
    /// - paused: "Pause on battery" is holding automatic work.
    /// - automaticOff: a source is set but the Automatic switch is off.
    public static func line(tvOn: Bool, mirroredTo: String?, paused: Bool, automaticOff: Bool) -> String? {
        if tvOn { return "Dimmed for TV mode" }
        if let name = mirroredTo?.trimmingSpaces(), !name.isEmpty { return "Mirrored to \(name)" }
        if paused { return "Paused on battery" }
        if automaticOff { return "Automatic is off" }
        return nil
    }
}

private extension String {
    func trimmingSpaces() -> String {
        var s = Substring(self)
        while let f = s.first, f == " " || f == "\t" || f == "\n" { s = s.dropFirst() }
        while let l = s.last, l == " " || l == "\t" || l == "\n" { s = s.dropLast() }
        return String(s)
    }
}
