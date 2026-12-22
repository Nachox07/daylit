// The decisions behind automatic brightness and light/dark mode, plus the sun and the Home Assistant
// template. No WPF, WinForms or Win32 here, so windows/tests runs them on any OS.
using System.Globalization;

namespace Daylit;

/// Solar elevation from latitude/longitude and the clock (low-precision almanac; within 0.05° of NOAA's reference values in the tests).
static class Sun {
    static double Rad(double d) => d * Math.PI / 180;
    static double Deg(double r) => r * 180 / Math.PI;
    static double Mod(double a, double m) => ((a % m) + m) % m;

    public static double Elevation(DateTimeOffset t, double lat, double lon) {
        double jd = t.ToUnixTimeMilliseconds() / 86400000.0 + 2440587.5, d = jd - 2451545.0;
        double g = Rad(Mod(357.529 + 0.98560028 * d, 360));
        double q = Mod(280.459 + 0.98564736 * d, 360);
        double L = Rad(q + 1.915 * Math.Sin(g) + 0.020 * Math.Sin(2 * g));
        double e = Rad(23.439 - 0.00000036 * d);
        double ra = Deg(Math.Atan2(Math.Cos(e) * Math.Sin(L), Math.Cos(L)));
        double dec = Math.Asin(Math.Sin(e) * Math.Sin(L));
        double gmst = Mod(18.697374558 + 24.06570982441908 * d, 24);
        double ha = Rad(gmst * 15 + lon - ra);
        return Deg(Math.Asin(Math.Sin(Rad(lat)) * Math.Sin(dec) + Math.Cos(Rad(lat)) * Math.Cos(dec) * Math.Cos(ha)));
    }

    /// How much daylight counts, 0..1: 0 below -3° elevation, 1 from 12°.
    public static double Fraction(double elev) => Math.Clamp((elev + 3) / 15, 0, 1);

    /// When the sun is at or above `line` today (or below it, with `below`), in the order it happens, from
    /// a day of evenly spaced samples (t: 0 = the midnight it starts at, 1 = the next one). Usually one span
    /// from rise to set, but near the poles the sun can dip under a line after midnight and come back,
    /// so "above" is then the day's two ends.
    public static List<(double From, double To)> Spans(IReadOnlyList<(double t, double e)> s, double line, bool below = false) {
        var spans = new List<(double From, double To)>();
        if (s.Count == 0) return spans;
        bool Inside(double x) => below ? x < line : x >= line;
        double? start = Inside(s[0].e) ? s[0].t : null;
        for (int i = 1; i < s.Count; i++) {
            var (a, b) = (s[i - 1], s[i]);
            if (Inside(a.e) == Inside(b.e)) continue;
            double t = a.t + (b.t - a.t) * (line - a.e) / (b.e - a.e);   // a crossing: a.e and b.e differ
            if (start is double st) { spans.Add((st, t)); start = null; } else start = t;
        }
        if (start is double st2) spans.Add((st2, s[^1].t));
        return spans;
    }

    /// "06:52 – 21:14", "until 06:52 · from 21:14", "all day" or "not today" for those spans.
    public static string SpanLabel(IReadOnlyList<(double From, double To)> spans, Func<double, string> clock) =>
        spans.Count == 0 ? "not today" : string.Join(" · ", spans.Select(sp => (sp.From <= 0, sp.To >= 1) switch {
            (true, true) => "all day",
            (true, false) => $"until {clock(sp.To)}",
            (false, true) => $"from {clock(sp.From)}",
            _ => $"{clock(sp.From)} – {clock(sp.To)}",
        }));
}

/// What automatic mode remembers per monitor between ticks.
/// Offset: a hand-set level as its distance from the target; OffsetSun: the daylight fraction when it was set;
/// OffsetAt: when (Unix seconds).
/// RemoteValue: the "set" helper's value when RemoteSeen was taken (a restart of Home Assistant bumps last_changed alone).
record struct Hold(double? RemoteSeen, int? LastSet, int? LastTarget, int? Offset = null, double? OffsetSun = null, double? OffsetAt = null,
                   double? RemoteValue = null);

/// The outcome of one tick for one monitor.
/// Current: the level after this tick; Write: what to send to the monitor; Remote: a "set" from HA that was applied.
record struct Step(Hold State, int Current, int? Write, int? Remote, int Applied, bool Manual);

/// What a finished write leaves on its monitor (Rules.WriteCommit): the hold state and the slider level (null: keep it).
/// CarryRemote: false when the monitor has another "set" helper than the write came from (the Mac rebuilds its list mid-write).
record struct WriteCommit(Hold State, int? Level, bool CarryRemote = true);

/// A choice of Automatic made in Daylit while the autoSwitch is in Home Assistant, until Home Assistant shows it.
/// Delivered: Home Assistant accepted the service call that carried it.
/// ChangedAt: when the user chose it, or when Home Assistant accepted it (Unix seconds).
record struct AutoPending(bool Value, bool Delivered, double ChangedAt = 0);

/// What a tick does with Home Assistant's autoSwitch while a choice of Daylit's is pending. Auto: Home Assistant's value
/// or the pending choice (null: neither); Pending: what stays pending; Push: send this value to the switch now.
record struct AutoVerdict(bool? Auto, AutoPending? Pending, bool? Push);

static class Rules {
    /// v = [day, blindDown, night], or with a fourth, nightLights (the level with the room lights on after sunset). The daytime value slides between "blind down" and "blind up" with the
    /// blind position; the sun then blends it with the night value; room lights at night add a little.
    /// `boost`: room lights may lift the night level now (the sun is below tuning's lightsBoostSunBelow);
    /// without it, the default rule (daylight under 30%).
    /// `light` (0…1, see LightRules.Cap) is the most daylight can count under a cloudy sky; 1 without a sensor.
    /// The blind position to use: a blind that drops off Home Assistant for a moment keeps its last
    /// known position instead of counting as fully open; with none seen yet it counts as open.
    public static double BlindPosition(double reported, double? last) => reported >= 0 ? Math.Min(reported, 100) : last ?? 100;

    /// A brightness level as a finite 0–100: out of range is clamped, infinity counts as the nearest end,
    /// and NaN as 0 (a level that is not a number must never reach the formula).
    public static double ClampLevel(double v) => double.IsNaN(v) ? 0 : Math.Clamp(v, 0, 100);

    public static int Target(double[] v0, double pos, bool lights, double sun, Tuning? t = null, bool? boost = null, double light = 1) {
        var v = v0.Select(ClampLevel).ToArray();
        pos = ClampLevel(pos);
        if (double.IsNaN(light)) light = 1;   // a light scale that is not a number caps nothing
        if (double.IsNaN(sun)) sun = 0;
        double daytime = v[1] + (v[0] - v[1]) * pos / 100;
        double share = Math.Min(sun, light);
        double x;
        if (NightLightsLevel(v) is double nl) {
            // A monitor with its own lit-evening level: weak daylight blends toward night with the lights off.
            // With them on it blends toward a point that slides from night (sun high) to nightLights (sun down),
            // so the lamps change nothing in daylight and there is no step at dusk. No boost.
            double anchor = lights ? v[2] * sun + nl * (1 - sun) : v[2];
            x = anchor + (daytime - anchor) * share;
        } else {
            x = v[2] + (daytime - v[2]) * share;
            if (lights && (boost ?? sun < 0.3)) x = Math.Max(x, v[2] + (t?.LightsBoost ?? 5));
        }
        if (!double.IsFinite(x)) return (int)Math.Round(v[2], MidpointRounding.AwayFromZero);   // last guard: the night level
        return (int)Math.Round(Math.Clamp(x, 0, 100), MidpointRounding.AwayFromZero);
    }

    /// Automatic mode while Home Assistant does not answer (the sun fallback). With an autoSwitch it keeps the
    /// last state Home Assistant gave, so an outage never turns Automatic on or off; without a switch, or before
    /// one was ever seen, the local setting decides.
    /// `pending`: a choice made in Daylit that Home Assistant has not confirmed yet (see AutoPending); it counts
    /// as the last state, so an outage keeps what the user chose and not the older value Home Assistant still holds.
    public static bool AutomaticFallback(bool hasSwitch, bool? lastFromHa, bool local, bool? pending = null) => hasSwitch ? pending ?? lastFromHa ?? local : local;

    /// A first look at the switch is not a command. A user's Automatic choice made while Home Assistant could not be
    /// reached stays in force when it comes back with its older value: Daylit sends its own value instead, and only a
    /// change in Home Assistant after Daylit's value arrived (the switch shows something else although the call
    /// went through) counts as a new choice there. A failed call is retried by the next tick (`Push`).
    /// A read that started before the choice, or before Home Assistant accepted it (`readStarted` < ChangedAt), may show
    /// the value from before: it never confirms or overrides the choice.
    public static AutoVerdict AutoVerdictFor(bool? fromHa, AutoPending? pending, double readStarted = double.PositiveInfinity) {
        if (pending is not { } p) return new AutoVerdict(fromHa, null, null);
        if (readStarted < p.ChangedAt) return new AutoVerdict(p.Value, p, p.Delivered ? null : p.Value);
        if (fromHa is not bool h) return new AutoVerdict(p.Value, p, null);   // no value to compare with
        if (h == p.Value) return new AutoVerdict(h, null, null);               // confirmed
        if (p.Delivered) return new AutoVerdict(h, null, null);                // changed there after ours arrived
        return new AutoVerdict(p.Value, p, p.Value);
    }

    /// Automatic mode on a tick Home Assistant answered. Its switch decides when it gave a value; a switch it gave
    /// none for (a missing entity, `unavailable`) leaves Automatic as it was, the same as during an outage.
    public static bool AutomaticNow(bool hasSwitch, bool? fromHa, bool? lastFromHa, bool local) =>
        fromHa ?? AutomaticFallback(hasSwitch, lastFromHa, local);

    /// The Automatic state saved from Home Assistant counts only for the autoSwitch it was seen on: a different
    /// entity in the config (or an older save with none recorded) starts again from the local setting.
    public static bool? StoredAutomatic(bool? value, string? entity, string? configured) =>
        !string.IsNullOrEmpty(configured) && entity == configured ? value : null;

    /// The nightLights level in a monitor's levels in effect (a fourth number, 0 or more); null when it has none.
    public static double? NightLightsLevel(double[] v) => v.Length > 3 && v[3] >= 0 ? (double?)v[3] : null;

    /// The room lights for one monitor this tick. Home Assistant's answer while it gives one. In the sun fallback
    /// a monitor with a nightLights level keeps the last state seen (`last`; off when none was seen), as the blind
    /// keeps its last position, so a lit evening does not drop to night during an outage. Every other monitor
    /// counts the lights as off there, as before.
    public static bool RoomLights(bool reported, bool fromHa, bool? last, bool hasNightLights) =>
        fromHa ? reported : hasNightLights && (last ?? false);

    /// How much of a hand-set offset applies (0…1) for the sun now, or null once it is over.
    /// One set by day fades out as the sun goes down and has no effect at night; it ends with the day
    /// (OffsetExpired), so tomorrow starts clean. One set at night ends as the sun comes up. Either way
    /// over 0.3 of the daylight fraction (about half an hour). A daytime one never fades faster than that
    /// half hour from when it was set (`age`, seconds): one set in the last light would otherwise be gone in minutes.
    public static double? OffsetWeight(double sun, double setAt, double? age = null) {
        const double edge = NightOffsetEdge, fade = 1800;
        if (setAt > 0) {
            double w = Math.Min(1, Math.Max(0, sun) / Math.Min(edge, setAt));
            return age is double a && a >= 0 && a < fade ? Math.Max(w, 1 - a / fade) : w;
        }
        return sun >= edge ? null : 1 - sun / edge;
    }

    /// The longest a hand-set offset can live, whatever the sky does (a polar night or day never ends it).
    public const double OffsetMaxAge = 36 * 3600;
    /// A daytime offset older than this when the calendar day changes ends even with the sun up
    /// (a PC that slept through the night wakes into a new day).
    const double DayOffsetCarryOver = 12 * 3600;
    /// The daylight fraction where a night offset has faded out completely.
    public const double NightOffsetEdge = 0.3;

    /// A night offset without a location ends after this long (longer than any night but a polar one).
    const double NightOffsetFallback = 18 * 3600;
    /// How often the sun is sampled between setting an offset and now.
    const double OffsetSampleStep = 600;

    /// An offset that no longer applies, even when no tick ran in between (the PC slept).
    /// With a location it is decided from what the sun did between `OffsetAt` and `now`, sampled every
    /// 10 minutes, not from the current tick: one set at night ends once daylight reached the fade edge
    /// (OffsetWeight) at any point since, so sleeping through a sunrise cannot keep it, while a polar night
    /// does; one set by day ends with the calendar day if the sun set in between, and only a polar day
    /// (the sun never went down) carries it over midnight, for at most 12 hours. Without a location
    /// (possible with Home Assistant as the source) a night offset ends after 18 hours and a day one with
    /// the calendar day. Every offset ends after 36 hours. `dayOf` gives the local calendar day of a Unix
    /// time; `sun` is the daylight fraction now.
    public static bool OffsetExpired(Hold s, double now, double sun, Func<double, int> dayOf, (double Lat, double Lon)? place = null, Tuning? tuning = null) {
        if (s.Offset == null || s.OffsetAt is not double at || now <= 0) return false;
        double age = now - at;
        if (age > OffsetMaxAge) return true;
        bool byDay = (s.OffsetSun ?? 0) > 0, newDay = dayOf(now) != dayOf(at);
        if (place is not { } p) return byDay ? newDay : age > NightOffsetFallback;
        var t = tuning ?? new Tuning();
        double lowest = sun, highest = sun;
        for (double x = at; x < now; x += OffsetSampleStep) {
            double f = t.Fraction(Sun.Elevation(DateTimeOffset.FromUnixTimeMilliseconds((long)(x * 1000)), p.Lat, p.Lon));
            lowest = Math.Min(lowest, f); highest = Math.Max(highest, f);
        }
        if (byDay) return newDay && (lowest <= 0 || age > DayOffsetCarryOver);
        return highest >= NightOffsetEdge;
    }

    /// Seconds since the hand-set offset was set; null when unknown.
    static double? OffsetAge(Hold s, double now) => now > 0 && s.OffsetAt is double at ? now - at : null;

    /// The local calendar day of a Unix time.
    public static int LocalDay(double t) => DateOnly.FromDateTime(DateTimeOffset.FromUnixTimeMilliseconds((long)(t * 1000)).LocalDateTime).DayNumber;

    /// Which brightness a tick should trust after it waited (the monitor read, a write to another monitor).
    /// `atRead` is the level the model held before the wait, `now` what it holds after it. A level that
    /// moved in between came from the user's hand (slider, keys); it is newer than the reading, so it
    /// wins. `held`: the slider is in the user's hand, or was just now (the panel's 1.5 s grace).
    public static bool UserLevelWins(int? atRead, int? now, bool held) => now != null && (held || atRead != now);

    /// The level a tick decides on for one monitor: the model's level when the user set one after the
    /// reading (see UserLevelWins), else the reading.
    public static int? LevelToDecideOn(int? read, int? atRead, int? model, bool held) => UserLevelWins(atRead, model, held) ? model : read;

    /// The level to store after a write of `newLevel`; null keeps the current one. A refused write changes
    /// nothing, and a level the user set while Daylit was writing (or a held slider) is newer than the write.
    public static int? LevelAfterWrite(int? newLevel, bool ok, int? atStart, int? now, bool held) =>
        ok && newLevel != null && !UserLevelWins(atStart, now, held) ? newLevel : null;

    /// One automatic decision for one monitor (Windows rules).
    /// - A change of the HA "set" helper applies once, even when this PC is idle, then is followed like a
    ///   hand-set level. The value seen on the first look is not a command, nor is the same value again
    ///   (a restart of Home Assistant gives the helper a new last_changed).
    /// - A level set by hand keeps its distance from the target: set 52 when the target is 76 and the
    ///   screen follows the target 24 points lower as the blind opens and the sun rises. The distance
    ///   fades at dusk and ends at night (OffsetWeight); a new hand-set level replaces it.
    /// - An idle PC (someone may be using the other machine on these monitors) writes nothing automatic.
    public static Step Decide(int c, int target, (double Value, double Changed)? remote, Hold s, bool auto, bool here, double sun, bool touched = true,
                              bool dragging = false, double now = 0, Func<double, int>? dayOf = null,
                              (double Lat, double Lon)? place = null, Tuning? tuning = null) {
        int? write = null, remoteValue = null;
        bool fromRemote = false;
        if (remote is { } r) {
            if (s.RemoteSeen == null) s = s with { RemoteSeen = r.Changed, RemoteValue = r.Value };
            else if (r.Changed > s.RemoteSeen && s.RemoteValue == r.Value) s = s with { RemoteSeen = r.Changed };
            else if (r.Changed > s.RemoteSeen) {
                int v = (int)Math.Round(Math.Clamp(r.Value, 0, 100), MidpointRounding.AwayFromZero);
                if (c != v) write = v;
                c = v; fromRemote = true; remoteValue = v;
                s = s with { RemoteSeen = r.Changed, RemoteValue = r.Value, LastTarget = target, LastSet = v, Offset = v == target ? null : v - target, OffsetSun = sun, OffsetAt = now };
            }
        }
        int applied = c;
        if (here && OffsetExpired(s, now, sun, dayOf ?? LocalDay, place, tuning)) s = s with { Offset = null, OffsetSun = null, OffsetAt = null };
        if (auto && !fromRemote && here && !dragging) {
            if (s.LastSet is int last && c != last) {
                if (touched || Math.Abs(c - last) > 1)   // moved by hand since the last tick
                    s = s with { Offset = c == target ? null : c - target, OffsetSun = sun, OffsetAt = now };
                else c = last;   // a reading 1 off what Daylit wrote, with no hand on it: the monitor rounding
            }
            int level = target;
            if (s.Offset is int o) {
                if (OffsetWeight(sun, s.OffsetSun ?? sun, OffsetAge(s, now)) is double w)
                    level = Math.Clamp(target + (int)Math.Round(o * w, MidpointRounding.AwayFromZero), 0, 100);
                else s = s with { Offset = null, OffsetSun = null, OffsetAt = null };
            }
            // A target 1 point away from what the monitor shows waits until it is 2 away, so a target hovering on
            // a rounding edge (99, 100, 99…) does not rewrite the monitor every few minutes. A hand-set level or a
            // "set" from Home Assistant is never held back: they are already on the monitor.
            if (Math.Abs(level - c) == 1 && s.LastSet == c) level = c;
            if (c != level) write = level;
            applied = level; c = level;
            s = s with { LastSet = level, LastTarget = target };
        }
        // The badge shows only while the offset changes something (a daytime one rests at night).
        double weight = s.Offset == null ? 0 : OffsetWeight(sun, s.OffsetSun ?? sun, OffsetAge(s, now)) ?? 0;
        return new Step(s, c, write, remoteValue, applied, s.Offset != null && (fromRemote || (auto && weight > 0)));
    }

    /// After a tick sent a level to the monitor (`before`: the state that tick started from). A refused
    /// write applied nothing, so forget it: otherwise the next tick reads the old level, takes the gap
    /// for a hand-set change and stops retrying. A Home Assistant "set" it carried stays pending, so
    /// the next tick applies it again too.
    /// `fromRemote`: the write carried a "set" value. A "set" that did not reach the monitor changed nothing saved
    /// either, so the hold goes back to what it was before the tick, offset included.
    public static Hold AfterWrite(Hold s, bool ok, Hold before, bool fromRemote = false) {
        if (ok) return s;
        s = s with { LastSet = null, RemoteSeen = before.RemoteSeen, RemoteValue = before.RemoteValue };
        // The level before a refused "set" is still the good one: keep it, with its offset.
        return fromRemote ? s with { LastSet = before.LastSet, LastTarget = before.LastTarget, Offset = before.Offset, OffsetSun = before.OffsetSun, OffsetAt = before.OffsetAt } : s;
    }

    /// The result of one write for the monitor: the tick's state after the write (AfterWrite), with Apply's clear
    /// merged in when Apply cleared the offset meanwhile (`clearedMeanwhile`), and the slider level (LevelAfterWrite).
    /// Null when the monitor's control changed under the write (the old level is on another scale). `state` and
    /// `level`: what the tick decided (Step.State, the new level); `before`: the state the tick started from.
    /// On Windows the monitor list is only rebuilt inside the tick, so the control never changes mid-write there;
    /// the Mac rebuilds it on a display change and uses that case.
    public static global::Daylit.WriteCommit? WriteCommit(Hold state, int? level, Hold before, bool ok, bool clearedMeanwhile, bool controlChanged,
                                                          int? levelAtStart, int? levelNow, bool held, bool fromRemote = false, bool sameHelper = true) {
        if (controlChanged) return null;
        var st = AfterWrite(state, ok, before, fromRemote);
        if (!sameHelper && fromRemote) st = st with { Offset = before.Offset, OffsetSun = before.OffsetSun, OffsetAt = before.OffsetAt };
        if (clearedMeanwhile) st = Suggest.AfterApply(st);
        return new global::Daylit.WriteCommit(st, LevelAfterWrite(level, ok, levelAtStart, levelNow, held), sameHelper);
    }

    /// "lights 80% white" / "lights 40% warm": the colour matters for light/dark mode, so show it.
    public static string LightsNote(bool lights, double bri, double sat, Tuning? t = null) {
        t ??= new Tuning();
        if (!lights) return "";
        if (!(bri > 0)) return " · lights on";   // also a brightness that is not a number
        string tone = sat <= t.WhiteSaturationMax ? " white" : sat > t.WarmSaturationMin ? " warm" : "";
        return $" · lights {(int)Math.Round(HaBounds.Brightness(bri) / 2.55, MidpointRounding.AwayFromZero)}%{tone}";
    }
}

/// Light mode when daylight comes in (sun up, blind open) or the room lights are bright and white;
/// dark otherwise. Each condition has a gap between its on and off thresholds so it doesn't flip
/// back and forth; in the gap the previous answer stays.
sealed class LookRule {
    bool? daylight, whiteLights;
    public void Reset() { daylight = whiteLights = null; }

    /// lightsOn: the room lights are on and come from Home Assistant (bri 0-255, hs saturation 0 white … ~60+ warm).
    /// previous: what the OS shows now (dark = true), passed while there is no earlier answer (start,
    /// config reload, feature switched on). Inside a gap it fills the missing answer so the result
    /// keeps the OS as it is; outside a gap it is ignored. null: a point inside each gap decides.
    public bool WantDark(double elev, double pos, bool hasBlind, bool lightsOn, double bri, double sat, Tuning? t = null, bool? previous = null) {
        t ??= new Tuning();
        hasBlind &= t.Room; lightsOn &= t.Room;
        // Each condition's answer when the sample is outside its gap; null inside it.
        bool? dayNow = hasBlind
            ? elev > t.LightSunAbove && pos >= t.LightBlindAbove ? true : elev < t.DarkSunBelow || pos <= t.DarkBlindBelow ? false : null
            : elev > t.LightSunAbove ? true : elev < t.DarkSunBelow ? false : null;
        bool lit = lightsOn && bri > 0; double pct = bri / 2.55;
        bool? whiteNow = lit && pct >= t.WhiteLightsAbove && sat <= t.WhiteSaturationMax ? true
                       : !lit || pct < t.WhiteLightsBelow || sat > t.WarmSaturationMin ? false : null;
        // In a gap with no earlier answer, take the one that keeps the OS as it is (light: true, dark: false).
        // A condition is left to the default below when the other one already decides the result.
        if (previous is bool dark) {
            bool fillDay = dayNow == null && daylight == null, fillWhite = whiteNow == null && whiteLights == null;
            if (fillDay && (!dark || fillWhite || (whiteNow ?? whiteLights) == false)) daylight = !dark;
            if (fillWhite && (!dark || fillDay || (dayNow ?? daylight) == false)) whiteLights = !dark;
        }
        // Before any answer, a point inside each gap decides (3° and 50% with the defaults).
        double midSun = (t.LightSunAbove + t.DarkSunBelow) / 2 + Math.Min(0.5, (t.LightSunAbove - t.DarkSunBelow) / 4);
        double midBlind = (t.LightBlindAbove + t.DarkBlindBelow) / 2 + Math.Min(5, (t.LightBlindAbove - t.DarkBlindBelow) / 4);
        bool day = dayNow ?? daylight ?? (elev > midSun && (!hasBlind || pos >= midBlind));
        bool white = whiteNow ?? whiteLights ?? false;
        daylight = day; whiteLights = white;
        return !(day || white);
    }
}

/// The one Home Assistant template each tick sends to POST /api/template.
static class HaTemplate {
    /// The configured entities Home Assistant does not have, as far as an answer shows: the autoSwitch (its
    /// `auto` came back null) and the sun entity (its `elev` came back null).
    public static List<string> Missing(HaConfig h, bool elevMissing, bool autoMissing) {
        var r = new List<string>();
        if (!string.IsNullOrEmpty(h.AutoSwitch) && autoMissing) r.Add(h.AutoSwitch);
        if (elevMissing) r.Add(string.IsNullOrWhiteSpace(h.Sun) ? "sun.sun" : h.Sun!);
        return r;
    }

    /// The problem line for those entities, or null when none is missing.
    public static string? NoValueNote(IReadOnlyList<string> ids) => ids.Count == 0 ? null : "Home Assistant gives no value for " + string.Join(", ", ids) + " (missing or unavailable)";

    /// The problem line: a config problem first (the user fixes the file), else the missing entities.
    public static string? ProblemLine(string? config, IReadOnlyList<string> missing) => config ?? NoValueNote(missing);

    static string Num(string? entity, double fallback) =>
        string.IsNullOrWhiteSpace(entity) ? fallback.ToString(CultureInfo.InvariantCulture)
                                          : $"{{{{ states('{entity}') | float({fallback.ToString(CultureInfo.InvariantCulture)}) }}}}";

    /// One row per monitor, in order: [day, blindDown, night, nightLights, set, setChanged]; -1 marks "use the local number" (no entity, or the entity is unknown).
    public static string Build(HaConfig h0, IEnumerable<MonitorHa?> monitors0) {
        // Config.Validate already rejects bad ids; this second filter keeps any that slip through out of the Jinja.
        static string? Ok(string? e) => e != null && Config.IsEntityId(e) ? e : null;
        var h = new HaConfig { Url = h0.Url, TokenName = h0.TokenName, AutoSwitch = Ok(h0.AutoSwitch), Sun = Ok(h0.Sun), Cover = Ok(h0.Cover), Lights = Ok(h0.Lights), Light = Ok(h0.Light) };
        var monitors = monitors0.Select(m => m == null ? null : new MonitorHa {
            Sensor = Ok(m.Sensor), Day = Ok(m.Day), BlindDown = Ok(m.BlindDown), Night = Ok(m.Night), Set = Ok(m.Set), NightLights = Ok(m.NightLights) });
        string pos = h.Cover is { Length: > 0 } cv ? $"state_attr('{cv}','current_position') | float(-1)" : "100";
        string lights = h.Lights is { Length: > 0 } l ? $"is_state('{l}','on') | tojson" : "false | tojson";   // bare false renders as Python False
        string lightsGone = h.Lights is { Length: > 0 } lg ? $"(not states['{lg}'] or states['{lg}'].state in ['unavailable', 'unknown']) | tojson" : "false | tojson";
        string bri = h.Lights is { Length: > 0 } l2 ? $"state_attr('{l2}','brightness') | float(0)" : "0";
        string sat = h.Lights is { Length: > 0 } l3 ? $"(state_attr('{l3}','hs_color') or [0, 100])[1] | float(100)" : "100";
        // A missing or unavailable entity renders null, not false: a typo or an outage must not look like "Automatic is off". states['…'] is None when missing.
        string auto = h.AutoSwitch is { Length: > 0 } a ? $"{{{{ is_state('{a}','on') | tojson if states['{a}'] and states['{a}'].state not in ['unavailable', 'unknown'] else 'null' }}}}" : "null";
        string mons_ = string.Join(", ", monitors.Select(e => {
            string set = e?.Set is { Length: > 0 } st
                ? $"{Num(st, -1)}, {{{{ as_timestamp(states['{st}'].last_changed) if states['{st}'] else 0 }}}}" : "-1, 0";   // states['…']: None when missing; an object id may start with a digit
            return $"[{Num(e?.Day, -1)}, {Num(e?.BlindDown, -1)}, {Num(e?.Night, -1)}, {Num(e?.NightLights, -1)}, {set}]";
        }));
        string lightAge = h.Light is { Length: > 0 } lt
            ? $"{{{{ (now() - states['{lt}'].last_updated).total_seconds() | round(0) if states['{lt}'] else -1 }}}}" : "-1";   // seconds since it last reported; states['…']: an object id may start with a digit
        string lightUnit = h.Light is { Length: > 0 } lu ? $"{{{{ state_attr('{lu}','unit_of_measurement') | tojson }}}}" : "null";   // W, kW, lx…; null when unknown
        string sun = string.IsNullOrWhiteSpace(h.Sun) ? "sun.sun" : h.Sun!;
        return $$$"""
            {"elev": {{ state_attr('{{{sun}}}','elevation') | float if state_attr('{{{sun}}}','elevation') is number else 'null' }},
             "pos": {{ {{{pos}}} }},
             "lights": {{ {{{lights}}} }},
             "lightsGone": {{ {{{lightsGone}}} }},
             "auto": {{{auto}}},
             "m": [{{{mons_}}}],
             "bri": {{ {{{bri}}} }},
             "sat": {{ {{{sat}}} }},
             "light": {{{Num(h.Light, -1)}}},
             "lightAge": {{{lightAge}}},
             "lightUnit": {{{lightUnit}}} }
            """;
    }
}

/// Whether a DDC monitor reports its brightness. Some monitors accept DDC writes but never answer
/// reads; they stay usable as "write-only", with the slider as the only record of their level.
enum ReadState {
    Unknown,    // no successful read yet since it was detected
    Readable,   // has answered a read (a later failure means it is showing another computer)
    WriteOnly,  // never answered a read, but accepted a write the user made here
    Silent,     // never answered a read and refused a write: not controllable from here
}

static class ReadRules {
    public static ReadState AfterRead(this ReadState s, bool ok) => ok ? ReadState.Readable : s;
    /// Only a user action (slider or hotkey) can turn an unreadable monitor into a write-only one: it
    /// proves the monitor is showing this PC, so the automatic writes that follow can't fight the Mac.
    public static ReadState AfterUserWrite(this ReadState s, bool ok) =>
        s is ReadState.Unknown or ReadState.Silent ? (ok ? ReadState.WriteOnly : ReadState.Silent) : s;
    /// The level automatic mode treats as current: the reading, or for a write-only monitor the slider.
    public static int? Current(this ReadState s, int? reading, int slider) =>
        reading ?? (s == ReadState.WriteOnly ? slider : null);
    public static bool Usable(this ReadState s) => s != ReadState.Silent;

    /// The level the monitor last took, after a write of `sent` (from the slider, keys or automatic mode).
    public static int? AppliedAfter(bool ok, int sent, int? applied) => ok ? sent : applied;
    /// Where the slider goes after a write the user made was refused. A write-only monitor has no reading to
    /// correct the slider, which is its only record of the level: it goes back to the level the monitor last took
    /// (`applied`). null: leave the slider (a readable monitor's next reading corrects it; one that never took a
    /// write becomes silent and its row says so).
    public static int? RevertAfterUserWrite(this ReadState s, bool ok, int? applied) =>
        !ok && s.AfterUserWrite(ok) == ReadState.WriteOnly ? applied : null;
}

/// "Sync monitors": every external monitor keeps the offset it had when sync was switched on, so
/// moving one moves the others by the same amount. Offsets are relative to a shared base level; any
/// monitor in the group can set the base, so the group survives one monitor being unplugged.
sealed class SyncOffsets {
    public Dictionary<string, int> Offsets { get; set; } = new();
    /// Monitors taken out of the group by hand; they are not adopted again until they rejoin.
    public HashSet<string> Excluded { get; set; } = new();
    public SyncOffsets() { }

    public bool IsMember(string key) => Offsets.ContainsKey(key);
    /// Takes a monitor out of the group. Offsets are measured from a virtual base, not from one monitor,
    /// so the others keep theirs and nothing moves.
    public void Leave(string key) { Offsets.Remove(key); Excluded.Add(key); }
    /// Puts a monitor back at its current offset from the group (`levels` are the connected monitors').
    public void Join(string key, IReadOnlyList<(string Key, int Level)> levels) { Excluded.Remove(key); Adopt(levels); }
    public int Members(IEnumerable<string> keys) => keys.Count(IsMember);
    /// A member moved on its own (its monitor's buttons, or Home Assistant): it keeps the new level as its
    /// distance from the group, instead of being pulled back.
    public void Move(string key, int level, int b) { if (Offsets.ContainsKey(key)) Offsets[key] = level - b; }

    /// Captures the current levels; the first monitor's level is the base (its offset is 0).
    public static SyncOffsets Capture(IEnumerable<(string Key, int Level)> levels) {
        var s = new SyncOffsets(); int? first = null;
        foreach (var (k, l) in levels) { first ??= l; s.Offsets[k] = l - first.Value; }
        return s;
    }

    public int? Base(string key, int level) => Offsets.TryGetValue(key, out var o) ? level - o : null;
    /// Clamped to 0..100; the stored offset is kept, so the monitors line up again when the base moves back.
    public int? Level(string key, int b) => Offsets.TryGetValue(key, out var o) ? Math.Clamp(b + o, 0, 100) : null;

    /// Adds monitors that joined after sync was switched on, at their current offset from the group.
    /// If none of the connected monitors is in the group, the group starts again from these levels.
    /// Returns whether anything changed.
    public bool Adopt(IReadOnlyList<(string Key, int Level)> levels) {
        levels = levels.Where(l => !Excluded.Contains(l.Key)).ToList();
        var known = levels.FirstOrDefault(l => Offsets.ContainsKey(l.Key));
        if (known.Key == null) {
            var fresh = Capture(levels);
            bool changed = !fresh.Offsets.OrderBy(p => p.Key).SequenceEqual(Offsets.OrderBy(p => p.Key));
            Offsets = fresh.Offsets;
            return changed;
        }
        int b = Base(known.Key, known.Level)!.Value; bool any = false;
        foreach (var (k, l) in levels) if (!Offsets.ContainsKey(k)) { Offsets[k] = l - b; any = true; }
        return any;
    }

    /// One monitor was moved by hand to `level`: the levels for the other monitors in `keys`.
    public Dictionary<string, int> Follow(string key, int level, IEnumerable<string> keys) {
        var r = new Dictionary<string, int>();
        if (Base(key, level) is not int b) return r;
        foreach (var k in keys) if (k != key && Level(k, b) is int v) r[k] = v;
        return r;
    }

    /// Automatic mode: the first connected monitor's target drives the group (the leader keeps its own).
    public Dictionary<string, int> Targets(string leader, int leaderTarget, IEnumerable<string> keys) {
        var r = new Dictionary<string, int>();
        if (Base(leader, leaderTarget) is not int b) return r;
        r[leader] = leaderTarget;
        foreach (var k in keys) if (k != leader && Level(k, b) is int v) r[k] = v;
        return r;
    }
}

/// Hand-set state kept across restarts, so quitting or rebooting does not jump every monitor back to
/// the automatic target. Saved per monitor (its stable key) with the time it was saved; an entry older
/// than MaxAge is forgotten, since the target has moved on by then anyway.
sealed class SavedHolds {
    public sealed record Entry(int? LastSet, int? LastTarget, double Saved, int? Offset = null, double? OffsetSun = null, double? OffsetAt = null);
    public static readonly double MaxAge = 12 * 3600;
    public Dictionary<string, Entry> Entries { get; set; } = new();

    /// Records a monitor's state; one with nothing to remember is removed. Returns whether it changed.
    public bool Record(string key, Hold h, double now) {
        if (h.LastSet == null && h.LastTarget == null) return Entries.Remove(key);
        if (Entries.TryGetValue(key, out var e) && e.LastSet == h.LastSet && e.LastTarget == h.LastTarget && e.Offset == h.Offset
            && e.OffsetSun == h.OffsetSun && e.OffsetAt == h.OffsetAt) return false;   // keep "last decided" time
        Entries[key] = new Entry(h.LastSet, h.LastTarget, now, h.Offset, h.OffsetSun, h.OffsetAt);
        return true;
    }
    /// The state to start a monitor with after a restart, or null when there is none or it is too old.
    public Hold? Restore(string key, double now, double? maxAge = null) =>
        Entries.TryGetValue(key, out var e) && now >= e.Saved && now - e.Saved <= (maxAge ?? MaxAge) ? new Hold(null, e.LastSet, e.LastTarget, e.Offset, e.OffsetSun, e.OffsetAt ?? (e.Offset != null ? e.Saved : null)) : null;   // saved before offsets had a time

    public string ToJson() => System.Text.Json.JsonSerializer.Serialize(Entries);
    public static SavedHolds FromJson(string? json) {
        try { return new SavedHolds { Entries = json == null ? new() : System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, Entry>>(json) ?? new() }; }
        catch { return new SavedHolds(); }
    }
}

/// Home Assistant errors. A connection that fails right after start, wake or a network switch usually
/// works a few seconds later, so it is retried quickly and only shown once Home Assistant has been
/// unreachable for a while. A rejected or missing token will not fix itself and shows at once.
public static class HaErrorRule {
    /// Whether an HTTP status is a brief outage (502, 503, 504: Home Assistant restarting behind a proxy)
    /// rather than an answer that will not fix itself (403, 404, 500...).
    public static bool Transient(int status) => status is 502 or 503 or 504;
    /// A redirect is never followed: the token must not leave for an address nobody approved, so a 3xx fails the call.
    public static bool IsRedirect(int status) => status is >= 300 and < 400;
    /// The cause for the log: a redirect says so, since "HTTP 302" alone reads like a Home Assistant fault.
    public static string StatusCause(int status) => IsRedirect(status) ? $"HTTP {status} (redirect refused)" : $"HTTP {status}";
    /// The client Home Assistant calls go through: it never follows a redirect.
    public static System.Net.Http.HttpClient NoRedirectClient(TimeSpan timeout) => new(new System.Net.Http.SocketsHttpHandler { AllowAutoRedirect = false }, disposeHandler: true) { Timeout = timeout };
    public static readonly double[] RetryDelays = { 2, 5 };
    public const double ShowAfter = 60;
    public static bool ShouldShow(bool transient, double? downSince, double now) =>
        !transient || (downSince is double since && now - since >= ShowAfter);

    /// While Home Assistant stays down, a reminder in the log this often (seconds).
    public const double LogEvery = 600;
    /// Whether a failing tick writes to the log: the first failure of an outage, a different error,
    /// then one reminder every LogEvery. Not three lines every tick for as long as it lasts.
    public static bool ShouldLog(string message, string? lastMessage, double? lastLogged, double now) =>
        lastLogged is not double at || message != lastMessage || now - at >= LogEvery;
}

/// The name shown for a monitor: Windows and macOS sometimes report an empty one (a display that is
/// still waking up, or one behind an adapter). Never an empty label in the panel or the log.
public static class DisplayName {
    public static string Label(string? name, int index) =>
        string.IsNullOrWhiteSpace(name) ? $"Display {index + 1}" : name.Trim();
}

/// A fixed contrast per monitor (config `contrast`, DDC/CI VCP 0x12). It is written once at start and
/// again after a display change, wake or config reload; never on the regular tick and never automated.
/// Only over DDC: with HDR on (the SDR white level) monitors usually ignore it.
static class ContrastRule {
    /// The value to write now, or null: not configured, not a DDC monitor, or already written since the
    /// last display change. Out-of-range values are clamped to 0…100, like the brightness levels.
    public static int? ToWrite(double? configured, bool ddc, int? written) {
        if (configured is not double c || !double.IsFinite(c) || !ddc) return null;
        int v = (int)Math.Round(Math.Clamp(c, 0, 100), MidpointRounding.AwayFromZero);
        return v == written ? null : v;
    }
    /// The Settings window's contrast box: empty = not set (null), else a whole number 0–100 (a decimal comma
    /// is fine, halves round up). `ok` is false for anything else, so the window can say what is wrong.
    /// The same box when the file may hold a decimal: text equal to what the window loaded (`original`) means
    /// "not edited", so the file keeps its value (`keep`); only an edited box is parsed and rounded.
    public static (bool ok, int? value, bool keep) ParseField(string text, string original) {
        if (text == original) return (true, null, true);
        var (ok, value) = ParseField(text);
        return (ok, value, false);
    }
    public static (bool ok, int? value) ParseField(string text) {
        var t = text.Trim().Replace(',', '.');
        if (t == "") return (true, null);
        if (!double.TryParse(t, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v)
            || !double.IsFinite(v) || v < 0 || v > 100) return (false, null);
        return (true, (int)Math.Round(v, MidpointRounding.AwayFromZero));
    }
}

/// Color profile and DDC color preset per display, optionally one choice for light mode and another for dark.
/// Same rule as mac/ (DaylitCore/Rules.swift, ColorRule). Changing either is the user's choice, so Daylit writes
/// only when `Decide` says so and never fights a change made by hand:
///  - A choice is written once per "period": the whole run for a fixed choice, or one stretch of light (or dark)
///    mode when the choice follows the appearance. Inside a period a display that differs from the choice was
///    changed by hand (or by the monitor's own menu) and stays as it is: a wake, a display change or a config
///    reload never writes it again. The next switch of the appearance writes the new period's choice, as asked.
///  - Changing the choice itself (Settings, or the file) is a new target, so it is written once.
///  - A write the display refused is not recorded, so it is tried again at the next display change, wake or reload.
static class ColorRule {
    public sealed record Choice(string? Profile, int? Preset);
    /// What Daylit last settled for one property of one display: the period and the target.
    public sealed record Seen(bool? Period = null, string? Target = null);
    public enum Action { Skip, Record, Write }

    /// The choice that applies now. Without `byAppearance` the light values are the one choice. A missing
    /// value means "leave it as it is", also for dark mode: it does not fall back to the light one.
    public static Choice ChoiceFor(string? profile, int? preset, string? darkProfile, int? darkPreset, bool byAppearance, bool dark) {
        bool useDark = byAppearance && dark;
        return new Choice(Clean(useDark ? darkProfile : profile), useDark ? darkPreset : preset);
    }
    /// Which stretch of time a choice belongs to: always the same for a fixed choice, else light or dark.
    public static bool Period(bool byAppearance, bool dark) => byAppearance && dark;

    /// A profile name with spaces trimmed; null means none.
    static string? Clean(string? s) { var t = s?.Trim(); return string.IsNullOrEmpty(t) ? null : t; }
    /// Names (profile) or numbers (preset, as text) are the same when they only differ in case or spaces.
    public static bool Same(string? a, string? b) {
        var x = Clean(a); var y = Clean(b);
        return x == null || y == null ? x == null && y == null : string.Equals(x, y, StringComparison.OrdinalIgnoreCase);
    }
    /// True when the target has not been settled yet for this period: nothing to look at otherwise, so the
    /// display need not even be read.
    public static bool IsFresh(string? target, Seen seen, bool period) =>
        Clean(target) != null && (seen.Period != period || !Same(seen.Target, target));
    /// What to do about one property: `Write` it, `Record` that it is already right (so a later change by hand is
    /// held), or `Skip`. A `current` of null (unreadable) counts as different.
    public static Action Decide(string? target, string? current, Seen seen, bool period) {
        if (!IsFresh(target, seen, period)) return Action.Skip;
        return Clean(current) != null && Same(current, target) ? Action.Record : Action.Write;
    }

    /// Clearing a profile choice puts back what was there before Daylit's first write, but only while the display still has
    /// the profile Daylit set: a different one was picked by hand since, and stays.
    public static bool ShouldRestore(string? lastWritten, string? current) => Clean(lastWritten) != null && Clean(current) != null && Same(lastWritten, current);
    /// What to do with a recovery record when it is time to put the original back (Quit, a cleared choice, the next launch):
    /// `Restore` while the monitor still has the profile Daylit set; `Drop` when it has another one (the user's own change
    /// wins: Daylit does not fight it and forgets the record); `Keep` when the monitor cannot be read right now (absent,
    /// HDR without a picker, Windows did not answer): the record stays and it is tried again later.
    public enum RestoreStepKind { Restore, Drop, Keep }
    public static RestoreStepKind RestoreStep(string? lastWritten, string? current, bool readable) =>
        !readable ? RestoreStepKind.Keep : ShouldRestore(lastWritten, current) ? RestoreStepKind.Restore : RestoreStepKind.Drop;
    /// A put-back counts only when reading the monitor again shows the original (none = none). A write Windows acknowledged
    /// is not enough: the record is deleted only after this holds.
    public static bool RestoredAs(string? wanted, string? readBack) => Same(wanted, readBack);
    /// The whole profile choice is "Don't change": no profile, and, when it follows the appearance, no dark profile either.
    /// A dark profile in the file is ignored while the switch is off.
    public static bool ProfileCleared(string? profile, string? darkProfile, bool byAppearance) =>
        Clean(profile) == null && (!byAppearance || Clean(darkProfile) == null);

    /// Entering a new stretch of light or dark mode starts it afresh even when nothing can be written yet (an idle PC leaves a
    /// DDC preset for later): what was settled in the stretch before no longer counts as settled in this one.
    public static Seen EnteredStretch(Seen seen, bool period) => seen.Period == period ? seen : new Seen(period, null);

    /// A DDC color preset (VCP 0x14) value is one byte.
    public static bool ValidPreset(int v) => v is >= 0 and <= 255;

    /// The values a monitor lists for color preset (VCP 0x14) in its capabilities string, in its order, like
    /// `(prot(monitor)vcp(02 10 14(01 05 0B) 16)mccs_ver(2.2))` gives [1, 5, 11]. null when the string cannot be read; an empty
    /// list when it reads fine but lists no preset values (so nothing may be sent). It is the parser of the input feature
    /// (`InputRule.Capabilities`, VCP 0x60) asked for feature 0x14: one parser for every feature.
    public static List<int>? PresetsFromCapabilities(string text) => InputRule.Capabilities(text, 0x14);

    /// The preset to send: `value` only when the monitor was seen to list it. No list (not read, or it failed), an
    /// empty one, or a value outside it (256, 0, a typo in the config) sends nothing.
    public static int? PresetToSend(int? value, IReadOnlyCollection<int>? listed) =>
        value is int v && ValidPreset(v) && listed != null && listed.Contains(v) ? v : null;

    /// After a pass with no target for this property, the record of the previous stretch is forgotten, so coming back to a
    /// stretch with a target settles it again (a dark mode with "Don't change" must not leave light mode's record behind).
    public static Seen SettledAfterEmpty(string? target, Seen seen, bool period) =>
        Clean(target) != null ? seen : seen.Period == period && seen.Target == null ? seen : new Seen(period, null);

    /// The MCCS names for color preset values; anything else is shown by its number.
    public static string PresetName(int v) => v switch {
        1 => "sRGB", 2 => "Native", 3 => "4000 K", 4 => "5000 K", 5 => "6500 K", 6 => "7500 K", 7 => "8200 K",
        8 => "9300 K", 9 => "10000 K", 10 => "11500 K", 11 => "User 1", 12 => "User 2", 13 => "User 3", _ => $"Preset {v}",
    };
    /// An ICC profile header (the first 40 bytes are enough) of an RGB display profile: class `mntr`, color space `RGB `,
    /// signature `acsp`. Printer, scanner, gray and other profiles are not offered for a display.
    public static bool IsDisplayProfile(byte[] header) =>
        header.Length >= 40 && header.AsSpan(36, 4).SequenceEqual("acsp"u8) && header.AsSpan(12, 4).SequenceEqual("mntr"u8)
        && header.AsSpan(16, 4).SequenceEqual("RGB "u8);
}

/// Dimming below the monitor's own lowest level (config `dimBelow`, 0–90, default 0 = off). One scale per
/// monitor, 0–100 as the slider and the automatic levels already use it, that continues below hardware 0:
/// the scale covers `dimBelow` extra points of software dimming, then the 100 points of hardware level.
///   extended level L = -dimBelow + scale * (100 + dimBelow) / 100       (L runs from -dimBelow to 100)
///   hardware level   = max(0, L), rounded;   picture factor = 1 + min(0, L) / 100  (1 = untouched)
/// So dimBelow 60 lets the picture fall to 40 % of the light the monitor has at hardware 0. The factor is only
/// below 1 while the hardware sits at 0. With dimBelow 0 the scale is the hardware level, as before.
/// Whole levels survive the round trip scale → hardware/factor → scale: a scale step is at least one hardware step.
public static class DimBelow {
    /// The largest `dimBelow`: the picture is never dimmed to black.
    public const double MaxDim = 90;
    /// The configured value as used: unset, not a number or below 0 is off; above the maximum is the maximum.
    public static double Effective(double? configured) =>
        configured is double c && double.IsFinite(c) && c > 0 ? Math.Min(c, MaxDim) : 0;
    internal static double Round4(double x) => Math.Round(x * 10000, MidpointRounding.AwayFromZero) / 10000;
    /// The Settings window's box: empty = not set (null), else a whole number 0–90 (a decimal comma is fine, halves
    /// round up). `ok` is false for anything else. Text equal to what the window loaded (`original`) means "not
    /// edited": the file keeps its value (`keep`).
    public static (bool ok, int? value, bool keep) ParseField(string text, string original) {
        if (text == original) return (true, null, true);
        var (ok, value) = ParseField(text);
        return (ok, value, false);
    }
    public static (bool ok, int? value) ParseField(string text) {
        var t = text.Trim().Replace(',', '.');
        if (t == "") return (true, null);
        if (!double.TryParse(t, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v)
            || !double.IsFinite(v) || v < 0 || v > MaxDim) return (false, null);
        return (true, (int)Math.Round(v, MidpointRounding.AwayFromZero));
    }
    /// What to set for a scale position: the hardware level and the factor to multiply the picture by.
    public static (int hardware, double factor) Split(double scale, double dimBelow) {
        double d = Effective(dimBelow);
        double s = double.IsFinite(scale) ? Math.Clamp(scale, 0, 100) : 0;
        if (d == 0) return ((int)Math.Round(s, MidpointRounding.AwayFromZero), 1);
        double l = -d + s * (100 + d) / 100;
        if (l >= 0) return ((int)Math.Round(l, MidpointRounding.AwayFromZero), 1);
        return (0, Round4(1 + l / 100));
    }
    /// The scale position for what the monitor shows: its hardware level and the factor in force (1 = none).
    /// A hardware level above 0 ignores the factor.
    public static int Scale(int hardware, double factor, double dimBelow) {
        double d = Effective(dimBelow);
        if (d == 0) return Math.Clamp(hardware, 0, 100);
        double l = hardware > 0 ? hardware : double.IsFinite(factor) ? Math.Min(0, 100 * Math.Min(1, factor) - 100) : 0;
        double s = (l + d) * 100 / (100 + d);
        return (int)Math.Round(Math.Clamp(s, 0, 100), MidpointRounding.AwayFromZero);
    }
    /// Windows refuses a ramp that darkens the picture by much more than half (unless the GdiIcmGammaRange policy
    /// is set): the next `dimBelow` to try after a refused write. Above 50 → 50, then 5 less each time, down to 0 (off).
    public static double NextAfterRefusal(double dimBelow) {
        double d = Effective(dimBelow);
        return d > 50 ? 50 : Math.Max(0, d - 5);
    }
}

/// Software brightness for a monitor with no hardware control (config `softwareDim`, on a monitor Daylit cannot
/// change any other way, with HDR off). The whole 0–100 scale is the light of the picture:
///   light  = 1 - (100 - scale) * depth / 10000        (100 = the full picture, 0 = `depth` percent less light)
///   factor = light ^ (1 / 2.2)                         (what the gamma ramp is multiplied by)
/// The ramp holds encoded values and a display's light is about the signal to the power 2.2, so the ramp is scaled by
/// the 2.2th root of the light: half the light is a ramp at 0.73, not 0.5. `depth` is MaxDepth (90): the picture
/// never goes below 10 % of its light, so it is never black. Windows may refuse a ramp that dark; it then uses less
/// depth (SoftDim.NextAfterRefusal). Whole positions survive the round trip scale → factor → scale.
public static class SoftDim {
    /// The deepest dimming: 10 % of the light is left at scale 0.
    public const double MaxDepth = DimBelow.MaxDim;
    /// How a display turns a signal into light.
    public const double Gamma = 2.2;
    static double DepthOf(double depth) => double.IsFinite(depth) ? Math.Clamp(depth, 0, MaxDepth) : 0;
    static double Round6(double x) => Math.Round(x * 1_000_000, MidpointRounding.AwayFromZero) / 1_000_000;
    /// The ramp factor for a scale position (1 = untouched).
    public static double Factor(double scale, double depth) {
        double d = DepthOf(depth), s = double.IsFinite(scale) ? Math.Clamp(scale, 0, 100) : 0;
        double light = 1 - (100 - s) * d / 10000;
        return Round6(Math.Pow(light, 1 / Gamma));
    }
    /// The scale position for the ramp factor in force (1 = none).
    public static int Scale(double factor, double depth) {
        double d = DepthOf(depth);
        if (d == 0 || !double.IsFinite(factor)) return 100;
        double light = Math.Pow(Math.Clamp(factor, 0, 1), Gamma);
        double s = 100 - (1 - light) * 10000 / d;
        return (int)Math.Round(Math.Clamp(s, 0, 100), MidpointRounding.AwayFromZero);
    }
    /// Windows refuses a ramp whose values fall below about half (unless GdiIcmGammaRange is set), which here is about 22 %
    /// of the light, a depth of 78: the next depth to try after a refused ramp. Above 78 → 78, then 5 less each time, down to 0.
    public static double NextAfterRefusal(double depth) {
        double d = DepthOf(depth);
        return d > 78 ? 78 : Math.Max(0, d - 5);
    }
    /// Reads in a row that must fail before a monitor counts as having no hardware control: one missed read is a blip.
    public const int ReadsToGiveUp = 3;
    /// Whether a DDC monitor has no hardware control to speak of, so software brightness may take over: its reads have
    /// failed `ReadsToGiveUp` times in a row, it never answered one (a monitor that did and now stays quiet is showing
    /// another computer), and, if it is write-only, its writes have started failing too.
    /// Once decided it stays decided (`latched`) until a config reload or a DDC read that works: a software write that
    /// succeeds must not undo it, or a write-only monitor would flap between the two controls.
    public static bool NoHardware(int failedReads, bool readable, bool writeOnly, bool writeFailing, bool latched) =>
        latched || (failedReads >= ReadsToGiveUp && !readable && (!writeOnly || writeFailing));
    /// After a restart the picture is at full light but the saved hand-set state remembers the level Daylit last set:
    /// the level to put back at start (null: nothing to put back), so the first reading is not taken as a change by hand.
    public static int? StartLevel(int? lastSet) => lastSet is int l && l < 100 ? Math.Max(0, l) : null;
}

static class Layout {
    /// Label centres for lines drawn at `ys` (top = 0), moved apart so labels `gap` tall never overlap
    /// and stay inside 0…height. The upper label stays on its line when it can; the lower one moves down.
    public static double[] SpreadLabels(double[] ys, double gap, double height) {
        var order = Enumerable.Range(0, ys.Length).OrderBy(i => ys[i]).ToArray();
        double lo = gap / 2, hi = height - gap / 2;
        var o = order.Select(i => Math.Clamp(ys[i], lo, hi)).ToArray();
        for (int i = 1; i < o.Length; i++) o[i] = Math.Max(o[i], o[i - 1] + gap);
        if (o.Length > 0) o[^1] = Math.Min(o[^1], hi);
        for (int i = o.Length - 2; i >= 0; i--) o[i] = Math.Min(o[i], o[i + 1] - gap);
        var r = new double[ys.Length];
        for (int k = 0; k < order.Length; k++) r[order[k]] = o[k];
        return r;
    }
}

/// Keyboard shortcuts that would fight over the same keys.
static class ShortcutRule {
    /// Indices of the first two combinations with the same modifiers and key, or null.
    public static (int, int)? Clash(IReadOnlyList<(int Mods, int Vk)> combos) {
        for (int i = 0; i < combos.Count; i++)
            for (int j = i + 1; j < combos.Count; j++)
                if (combos[i] == combos[j]) return (i, j);
        return null;
    }
}

/// Which key was pressed while a shortcut box records: the ones with a job of their own, a modifier alone, or anything else.
enum ShortcutKeyKind { Escape, Tab, Modifier, Other }

/// What a key press does while a shortcut box records.
enum ShortcutKeyAction { Record, Cancel, MoveFocus, Ignore, RejectShift, RejectNoModifier }

/// The recording rule (mac/Sources/DaylitCore/Rules.swift is the twin; tests/parity/shortcuts.json holds the shared cases).
static class ShortcutRecording {
    /// Escape alone cancels (the old shortcut stays, no error); Tab and Shift+Tab leave the field; a modifier alone waits for the key;
    /// Shift is refused (it is added by the app for fine steps); a combination needs Ctrl or the platform key (Command / Windows), and Alt
    /// too where it does not type characters (`altCounts`: Windows yes, macOS Option no). Escape or Tab with Ctrl, Alt or the platform key
    /// is a combination like any other.
    public static ShortcutKeyAction Classify(ShortcutKeyKind key, bool ctrl, bool alt, bool shift, bool meta, bool altCounts) {
        if (key == ShortcutKeyKind.Modifier) return ShortcutKeyAction.Ignore;
        bool held = ctrl || alt || meta;
        if (key == ShortcutKeyKind.Tab && !held) return ShortcutKeyAction.MoveFocus;
        if (key == ShortcutKeyKind.Escape && !held && !shift) return ShortcutKeyAction.Cancel;
        if (shift) return ShortcutKeyAction.RejectShift;
        if (!(ctrl || meta || (altCounts && alt))) return ShortcutKeyAction.RejectNoModifier;
        return ShortcutKeyAction.Record;
    }

    /// Which box gets the focus after an action in box `box` of `count`: null is a place outside every box. A box starts recording
    /// when it takes the focus, so Escape must never land on another box (it would record the next key into it); Tab (WPF's own move)
    /// may, because the user chose to enter that box.
    public static int? FocusAfter(ShortcutKeyAction action, int box, int count) => action switch {
        ShortcutKeyAction.Cancel => null,
        ShortcutKeyAction.MoveFocus => box + 1 < count ? box + 1 : null,
        _ => box,
    };
}

/// The shortcuts that cannot be changed, listed once for the Keyboard shortcuts page of Settings and the menus (mac/Sources/DaylitCore/Rules.swift
/// is the twin; tests/parity/shortcuts.json holds the shared cases). Both apps take the key's letter from here, so a window row and the
/// key that really fires cannot drift. The modifiers are the platform's own (⌃⌥⌘ on macOS, Ctrl+Alt on Windows).
enum FixedShortcut { Sleep, TurnOff, SwitchInput, VolumeUp, VolumeDown, Usb }

/// One line of the window's "Fixed shortcuts" list. `Available` false: shown greyed, with `Note` saying what to set up.
sealed record ShortcutRow(FixedShortcut Shortcut, string Title, string Detail, bool Available, string? Note);

static class ShortcutList {
    public const string InputNote = "Set up input switching to use this";
    public const string VolumeNote = "No monitor reports a volume to use this on";
    const string VolumeDetail = "The screen with the active window if it has a volume, else the first that does";

    /// The key shown after the modifiers.
    public static string Key(FixedShortcut s) => s switch {
        FixedShortcut.Sleep => "S", FixedShortcut.TurnOff => "O", FixedShortcut.SwitchInput => "I",
        FixedShortcut.VolumeUp => "→", FixedShortcut.VolumeDown => "←", _ => "U",
    };

    /// The fixed rows in the window's order. `inputSwitching`: some monitor has an input it may be sent to (`inputs` and
    /// `switchTo` in its config). `volume`: some monitor reports a volume. `usbName`: the configured name of the USB switch, null when there is none; only macOS has one,
    /// so Windows always passes null and the row is left out.
    /// `turnOffName`: the screen the Turn off key is set to act on (config `turnOffTarget`), null for the screen with the active window.
    public static List<ShortcutRow> Rows(bool inputSwitching, bool volume, string? usbName, string? turnOffName = null) {
        var r = new List<ShortcutRow> {
            new(FixedShortcut.Sleep, "Sleep screens", "Every screen; move the mouse or press a key to wake them", true, null),
            new(FixedShortcut.TurnOff, "Turn off (keep USB)", TurnOffDetail(turnOffName), true, null),
            new(FixedShortcut.SwitchInput, "Switch input", "Sends a screen to its switchTo input: the one with the active window if it has one, else the first that does", inputSwitching, inputSwitching ? null : InputNote),
            new(FixedShortcut.VolumeUp, "Volume up", VolumeDetail, volume, volume ? null : VolumeNote),
            new(FixedShortcut.VolumeDown, "Volume down", VolumeDetail, volume, volume ? null : VolumeNote),
        };
        if (usbName != null) r.Add(new(FixedShortcut.Usb, $"Turn {usbName} off or on", "USB Power", true, null));
        return r;
    }

    /// What the Turn off row says the key acts on.
    public static string TurnOffDetail(string? name) =>
        string.IsNullOrEmpty(name) ? "The screen with the active window; again to bring screens back" : $"{name}; again to bring it back";

    /// What the Turn off key does, given where `turnOffTarget` points (see TurnOffTarget). `targetShown`: index (into the caller's
    /// monitor list) of the connected screen the target names; `targetHeld`: index into the screens Daylit holds off of the one
    /// it names. A screen chosen as the target is toggled on its own, whatever else is held off. Without a target, or when the
    /// target is neither connected nor held off, the key does what it always did: with a screen held off it brings every one back,
    /// otherwise it turns off the screen with the active window.
    public enum KeyKind { RestoreAll, Restore, TurnOff, ByFocus }
    public readonly record struct KeyAction(KeyKind Kind, int Index = 0);
    public static KeyAction KeyActionFor(int heldOff, int? targetShown, int? targetHeld) {
        if (targetHeld is int h) return new(KeyKind.Restore, h);
        if (targetShown is int t) return new(KeyKind.TurnOff, t);
        return new(heldOff > 0 ? KeyKind.RestoreAll : KeyKind.ByFocus);
    }

    /// What the turn-off key does now, so a menu item says it only where the key really acts on that item: with a screen
    /// held off it brings every one back (a "Turn on" item is the match only when exactly one is off); otherwise it turns off
    /// the screen with the active window. Where the window cannot be told (macOS also falls back to the only screen that shows
    /// a picture, Windows does not) no item is said to match: a missing label is better than a wrong one. With a chosen target
    /// (`KeyActionFor`) the key acts on that screen only. Null: no item matches; a negative number: the "Turn on" item at index
    /// `-n - 1` (`Restore` is the first, the single one); else the index (into the caller's list) of the monitor.
    public const int Restore = -1;
    /// `candidates`: indices that may be turned off; `focused`: the index of the one with the active window, if any;
    /// `heldOff`: how many screens Daylit holds off. `targetShown` / `targetHeld`: see KeyActionFor.
    public static int? PowerTarget(int heldOff, IReadOnlyList<int> candidates, int? focused, int? targetShown = null, int? targetHeld = null) {
        var a = KeyActionFor(heldOff, targetShown, targetHeld);
        switch (a.Kind) {
            case KeyKind.Restore: return -a.Index - 1;
            case KeyKind.TurnOff: return candidates.Contains(a.Index) ? a.Index : null;
            case KeyKind.RestoreAll: return heldOff == 1 ? Restore : null;
            default: return focused is int f && candidates.Contains(f) ? f : null;
        }
    }
}

/// `turnOffTarget` in config.json: the screen the Turn off shortcut (Ctrl+Alt+O) acts on, written as a monitor's `match`
/// (its config entry's, or its name when it has none), so it survives a rename of the label. Missing or empty: the screen with
/// the active window.
static class TurnOffTarget {
    /// Which of `names` (the screens' names, in the caller's order) the target names: the first screen whose config entry the
    /// target is, by the same longest-match rule as MonitorMatch (`others`: the other entries' matches, so "Dell" does not take
    /// the screen that has its own "AW3821DW" entry). `label`: the target entry's label, which a screen turned off under that
    /// label (Windows records it) also answers to, unless another entry wins that screen. Null when there is no target or no screen it names.
    public static int? Index(string? target, string? label, IEnumerable<string?> others, IReadOnlyList<string> names) {
        var t = target?.Trim();
        if (string.IsNullOrEmpty(t)) return null;
        var l = label?.Trim() ?? "";
        var matches = new List<string?> { t };
        matches.AddRange(others.Where(o => MonitorMatch.Fold(o ?? "") != MonitorMatch.Fold(t)));
        // The label answers only for a screen no other entry wins: the entry that wins a screen in the matcher owns its label.
        for (int i = 0; i < names.Count; i++) {
            var b = MonitorMatch.Best(names[i], matches);
            if (b == 0 || (b == null && l != "" && MonitorMatch.Fold(names[i]) == MonitorMatch.Fold(l))) return i;
        }
        return null;
    }

    /// What the picker stores for a screen: its config entry's `match`, else its own name.
    public static string Value(string? match, string name) => string.IsNullOrWhiteSpace(match) ? name : match.Trim();
}

/// The keyboard's own brightness keys: HID consumer usages 0x6F (Display Brightness Increment) and 0x70
/// (Decrement), read through Raw Input. A key acts once, when its usage appears in a report; the reports
/// that repeat it while held and the empty one on release do nothing.
static class BrightnessKeys {
    public const ushort Up = 0x6F, Down = 0x70;

    /// true: brighter, false: dimmer, null: nothing new pressed. `before`, `now`: the usages in the device's
    /// previous report and in this one.
    public static bool? Pressed(IReadOnlyCollection<ushort> before, IReadOnlyCollection<ushort> now) =>
        now.Contains(Up) && !before.Contains(Up) ? true : now.Contains(Down) && !before.Contains(Down) ? false : null;

    /// The direction still held in this report (true: brighter), null when neither usage is in it. An empty
    /// report is the release.
    public static bool? Held(IReadOnlyCollection<ushort> now) => now.Contains(Up) ? true : now.Contains(Down) ? false : null;
}

/// How a held brightness key repeats. Consumer-control keys send one report on press and one on release and never
/// auto-repeat, so Daylit repeats them itself the way the system repeats a typed key. Each repeat is one press (6, or 1
/// with Shift): the Mac gets its repeats from macOS, which repeats the media key at the keyboard's own rate, so only
/// Windows needs this rule.
static class KeyRepeat {
    /// Even a key stuck down (a lost release report) stops after this long.
    public const int MaxHoldMs = 10000;

    /// The wait before the first repeat. `setting` is Windows' keyboard delay, 0-3: 250, 500, 750 or 1000 ms.
    public static int DelayMs(int setting) => (Math.Clamp(setting, 0, 3) + 1) * 250;

    /// The wait between repeats. `speed` is Windows' keyboard speed, 0-31: about 2.5 to 30 repeats a second.
    public static int IntervalMs(int speed) => (int)Math.Round(1000 / (2.5 + Math.Clamp(speed, 0, 31) * 27.5 / 31));

    /// Whether the repeat has run its course after `heldMs` since the press.
    public static bool Expired(int heldMs) => heldMs >= MaxHoldMs;
}

/// The ranges Home Assistant's numbers can really have. Anything outside is clamped to the nearest end, or
/// treated as "no value" (-1) where a huge number cannot be a real reading. The same rules as HABounds on macOS.
public static class HaBounds {
    /// The latest Unix time a set helper's last_changed is taken as (about the year 5100).
    public const double MaxTimestamp = 1e11;
    /// A light sensor reading above this is no real sensor (lux in full sun is ~120 000).
    const double MaxReading = 1e9;

    static double Clamp(double v, double lo, double hi) => double.IsNaN(v) ? lo : Math.Clamp(v, lo, hi);

    /// The sun's elevation in degrees.
    public static double Elevation(double v) => double.IsNaN(v) ? -10 : Clamp(v, -90, 90);
    /// The blind's position 0–100; below 0 means it has none (-1).
    public static double Position(double v) => double.IsNaN(v) || v < 0 ? -1 : Math.Min(v, 100);
    /// Light brightness 0–255.
    public static double Brightness(double v) => Clamp(v, 0, 255);
    /// hs_color saturation 0–100.
    public static double Saturation(double v) => Clamp(v, 0, 100);
    /// A light sensor reading; -1 = none.
    public static double Reading(double v) => double.IsNaN(v) || v < 0 || v > MaxReading ? -1 : v;
    /// Seconds since the sensor reported; -1 = unknown.
    public static double Age(double v) => double.IsNaN(v) || v < 0 ? -1 : Math.Min(v, MaxTimestamp);
    /// A monitor row [day, blindDown, night, nightLights, set, setChanged]: levels 0–100 or -1 (none),
    /// setChanged a Unix time or -1.
    public static double[] Row(double[] r) =>
        r.Select((v, i) => double.IsNaN(v) || v < 0 ? -1 : i == 5 ? Math.Min(v, MaxTimestamp) : Math.Min(v, 100)).ToArray();
}

/// What a config reload keeps of what Home Assistant last gave: the "set" helper already acted on, the last
/// blind position, room lights and level row (used while Home Assistant is down). Each belongs to one Home
/// Assistant (its address) and one entity; after either changes it is another helper's past. A kept "set"
/// value would make the new helper's current value look like a command and move the monitor.
/// Twin of mac/Sources/DaylitCore/HACache.swift; tests/parity/ha-cache.json holds the shared cases.
static class HaCacheRule {
    /// The address as compared here: trimmed, lower case, without trailing slashes; null when empty.
    public static string? Address(string? url) {
        var s = url?.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(s)) return null;
        return s.TrimEnd('/');
    }

    static string? Entity(string? e) { var s = e?.Trim(); return string.IsNullOrEmpty(s) ? null : s; }

    /// Whether a value cached for `oldEntity` at `oldUrl` must go now that the config says `newEntity` at `newUrl`.
    public static bool Stale(string? oldUrl, string? newUrl, string? oldEntity, string? newEntity) =>
        Address(oldUrl) != Address(newUrl) || Entity(oldEntity) != Entity(newEntity);

    /// The server and entity an Automatic choice was made for, as one key; null without an entity. A choice made for
    /// one Home Assistant is never sent to another, even with the same entity id.
    public static string? PendingKey(string? url, string? entity) => Entity(entity) is { } e ? (Address(url) ?? "") + "|" + e : null;

    /// The saved last Automatic state, keyed like a pending choice. `savedKey` from before the key had the
    /// address in it is the entity alone (an entity id never holds "|"): it is taken once for the server the
    /// config names now, and `Migrate` says to save it again under the new key.
    public static (bool? Value, bool Migrate) LastAuto(bool? value, string? savedKey, string? url, string? entity) {
        if (value == null || savedKey == null || PendingKey(url, entity) is not { } key) return (null, false);
        if (savedKey == key) return (value, false);
        return savedKey == Entity(entity) ? (value, true) : (null, false);
    }

    /// How long lights that became unavailable keep their last state: Home Assistant starting up looks the same
    /// as a bulb switched off at the wall, and only the second one lasts.
    public const double LightsHoldSeconds = 300;

    /// Whether an outage being timed belongs to another server now, or to none: after a reload that names another
    /// address, or leaves Home Assistant as the source (`fromHa` false), the new server gets its own minute.
    public static bool OutageStale(string? oldUrl, string? newUrl, bool fromHa) => !fromHa || Address(oldUrl) != Address(newUrl);

    /// When the sun takes over in this outage (Unix seconds); null with no outage or no location to compute it from.
    public static double? FallbackDeadline(double? downSince, double after, bool hasLocation) =>
        hasLocation && downSince is double since ? since + after : null;

    /// Seconds until the one check to schedule, or null for none. A deadline at or before `decidedAt` (when a tick
    /// or the check itself last looked) is done with; one that passed since, as in a sleep, is due at once.
    public static double? CheckDelay(IReadOnlyList<double?> deadlines, double decidedAt, double now) {
        var next = deadlines.Where(d => d > decidedAt).Min();
        return next is double due ? Math.Max(0, due - now) : null;
    }

    /// A monitor's level helpers as one key for Stale: [day, blindDown, night, nightLights]; null when it has none.
    public static string? LevelsKey(string? day, string? blindDown, string? night, string? nightLights) {
        var parts = new[] { day, blindDown, night, nightLights }.Select(e => Entity(e) ?? "").ToArray();
        return parts.All(p => p == "") ? null : string.Join("|", parts);
    }
}

/// The last good value of each monitor level helper in this run, by server address and entity. While Home
/// Assistant starts it answers with helpers missing or `unavailable` (-1 in a row): the value seen before stands
/// in, so the monitors do not jump to the local numbers.
sealed class HaLevelMemory {
    readonly Dictionary<string, double> seen = new();

    /// `row` with those gaps filled; `entities` are the helpers behind [day, blindDown, night, nightLights].
    public double[] Apply(double[] row, string? url, IReadOnlyList<string?> entities) {
        var o = (double[])row.Clone();
        for (int i = 0; i < Math.Min(o.Length, entities.Count); i++) {
            if (HaCacheRule.PendingKey(url, entities[i]) is not { } key) continue;
            if (o[i] >= 0) seen[key] = o[i]; else if (seen.TryGetValue(key, out var v)) o[i] = v;
        }
        return o;
    }
}

/// The room lights as Home Assistant reports them.
record struct HaRoom(bool Lights, double Bri, double Sat);

/// The last room lights seen in this run, by server address and entity. Unavailable lights keep them for
/// HaCacheRule.LightsHoldSeconds, then count as off.
sealed class HaLightsMemory {
    readonly Dictionary<string, HaRoom> seen = new();
    readonly Dictionary<string, double> goneSince = new();

    /// What this answer's lights count as; `gone` when Home Assistant has no value for the entity.
    public HaRoom Apply(string? url, string? entity, HaRoom reported, bool gone, double now) {
        if (HaCacheRule.PendingKey(url, entity) is not { } key) return reported;
        if (!gone) { seen[key] = reported; goneSince.Remove(key); return reported; }
        if (!goneSince.TryGetValue(key, out var since)) goneSince[key] = since = now;
        if (!seen.TryGetValue(key, out var last)) return reported;
        if (now - since < HaCacheRule.LightsHoldSeconds) return last;
        seen[key] = reported;   // time is up: off from here on, with nothing more to wait for
        return reported;
    }

    /// The last state while Home Assistant does not answer; null when none was seen.
    public bool? Held(string? url, string? entity, double now) {
        if (HaCacheRule.PendingKey(url, entity) is not { } key || !seen.TryGetValue(key, out var last)) return null;
        if (goneSince.TryGetValue(key, out var since) && now - since >= HaCacheRule.LightsHoldSeconds) return false;
        return last.Lights;
    }

    /// When unavailable lights that were on turn off; null when nothing is waiting to.
    public double? Expiry(string? url, string? entity) =>
        HaCacheRule.PendingKey(url, entity) is { } key && seen.TryGetValue(key, out var last) && last.Lights
            && goneSince.TryGetValue(key, out var since) ? since + HaCacheRule.LightsHoldSeconds : null;
}

/// How often the SDR white level is written while a slider or key keeps asking: each change makes Windows
/// re-compose the screens, so a drag is thinned to this rate.
static class SdrWrites {
    /// The shortest time between two writes (30 a second). The newest wanted level always goes next.
    public const int MinGapMs = 33;
    /// How long to wait before the next write, given how long ago the last one was.
    public static int WaitMs(long sinceLastMs) => (int)Math.Clamp(MinGapMs - sinceLastMs, 0, MinGapMs);
}

/// How a display's HDR state and its SDR white level are read and written (Windows only: the macOS twin is the system
/// brightness API, which needs none of this). The SDR white level is what the Settings "SDR content brightness" slider
/// sets: raw 1000 is 80 nits and 6000 is 480 nits, so the slider's 0-100 is 1000 + 50 per step.
static class SdrWhite {
    public const uint RawMin = 1000, RawMax = 6000, RawPerStep = 50;
    /// Windows 11 24H2 and later can have wide color (Auto Color Management) on with HDR off, and then the older
    /// "advanced color enabled" bit is set while there is no HDR at all.
    public const int ModeSdr = 0, ModeWideColor = 1, ModeHdr = 2;

    /// 0-100 to the raw level Windows takes.
    public static uint ToRaw(int pct) => RawMin + (uint)Math.Clamp(pct, 0, 100) * RawPerStep;
    /// The raw level to 0-100; null for a value Windows would not report for a working display. A level above the slider's
    /// top (another program's boost) reads as 100.
    public static int? ToPercent(uint raw) => raw < RawMin ? null : (int)Math.Min(100, Math.Round((raw - RawMin) / (double)RawPerStep, MidpointRounding.AwayFromZero));
    /// Whether the level read back after a write is the one asked for. Windows may round to its own steps, so one step either way counts.
    public static bool Took(int sent, int? readBack) => readBack is int r && Math.Abs(r - Math.Clamp(sent, 0, 100)) <= 1;

    /// Writes in a row Windows did not keep before DDC/CI is tried instead: one miss can be a display change in progress.
    public static bool GiveUp(int fails) => fails >= 2;

    /// Whether a display is in HDR. `mode` is the active color mode from the newer query (Windows 11 24H2+), null when the
    /// system does not answer it; then the older bit says (advanced color enabled, bit 1).
    public static bool IsHdr(int? mode, uint legacyValue) => mode is int m ? m == ModeHdr : (legacyValue & 2) != 0;
}

/// How the panel's sliders and the on-screen indicator move when a level changes from outside the slider (keys,
/// hotkeys, automatic): the same times and the same curve on both apps (tests/parity/motion.json), so the Windows
/// glide cannot drift from the Mac one. The platforms only draw it; hardware writes are never animated.
static class Motion {
    /// The bar and the panel slider glide to a new level in this long; a new level mid-way retargets from where it is.
    public const double GlideSeconds = 0.18;
    /// The indicator fades in this long (not when it is already showing), stays this long after the last press, then fades out.
    public const double FadeInSeconds = 0.15, HoldSeconds = 1.2, FadeOutSeconds = 0.3;
    /// The one curve for every glide and fade: a cubic Bézier from (0,0) to (1,1) with these control points
    /// (CSS ease-out), as a decelerating movement.
    public const double X1 = 0, Y1 = 0, X2 = 0.58, Y2 = 1;

    /// The share of the way travelled after `t` (0…1) of the time: 0 at the start, 1 at the end, fast at first.
    public static double Ease(double t) {
        if (!double.IsFinite(t)) return 1;
        t = Math.Min(1, Math.Max(0, t));
        static double Bezier(double s, double a, double b) {
            double u = 1 - s;
            return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s;
        }
        double lo = 0, hi = 1;
        for (int n = 0; n < 40; n++) {   // x grows with s, so halve until x(s) = t
            double mid = (lo + hi) / 2;
            if (Bezier(mid, X1, X2) < t) lo = mid; else hi = mid;
        }
        return Bezier((lo + hi) / 2, Y1, Y2);
    }

    /// Whether a change from `from` to `to` is worth a glide: under one point (the hand's own change arriving rounded)
    /// the level just takes its value.
    public static bool Glides(double from, double to) => Math.Abs(to - from) >= 1;

    /// The level shown `elapsed` seconds into a glide from `from` to `to`.
    public static double Shown(double from, double to, double elapsed) => from + (to - from) * Ease(elapsed / GlideSeconds);
}

/// Sleep Screens (tray menu, Ctrl+Alt+S): the wait before the screens sleep, the guard against a wake the user did not ask for,
/// and waking the screens when a keyboard or mouse that went away comes back. `mac/Sources/DaylitCore/Rules.swift`
/// (`SleepScreensRule`) is the twin; tests/parity/sleep-screens.json runs the same cases on both.
static class SleepScreensRule {
    public const int DefaultDelay = 5, MaxDelay = 60;
    /// Screens that wake this soon after being put to sleep were woken by accident (a touch or nudge right after the click).
    public const double GuardWindow = 2.0;
    /// A key press this long before the wake still counts as what woke the screens (the wake notice can trail the key).
    public const double KeyLookback = 1.0;

    /// The wait in whole seconds from `sleepScreens.delay`: 5 when missing or not a number, else clamped to 0…60.
    public static int Delay(double? configured) =>
        configured is not { } d || !double.IsFinite(d) ? DefaultDelay : (int)Math.Round(Math.Min(MaxDelay, Math.Max(0, d)), MidpointRounding.AwayFromZero);

    /// The line shown when turning off the last screen starts a wait for Sleep Screens (without a wait: DisplayOff.SleptInsteadText).
    public static string SleepsInsteadText(int seconds) =>
        $"That's the only screen left, so Daylit will put the screens to sleep in {seconds} s instead; choose Sleep Screens again to cancel.";

    /// Whether a key press belongs to this wake: any key event since the wake, or within `KeyLookback` before it. `keyAgo` is how
    /// long ago the newest key event was (null: none on record), `sinceWake` how long ago the screens woke. A mouse move after the
    /// key does not hide it, and a key pressed after the guard decided to retry still counts when this is asked again.
    public static bool KeyDuringWake(double? keyAgo, double sinceWake) =>
        keyAgo is { } k && double.IsFinite(k) && k >= 0 && double.IsFinite(sinceWake) && k <= Math.Max(0, sinceWake) + KeyLookback;

    /// Put the screens back to sleep: they woke within `GuardWindow` of going to sleep (`wokeAfter`, measured at the wake itself),
    /// no key press belongs to the wake (a mouse move or touch, or nothing that can be told), and this has not been done once
    /// already for this sleep. A key press is a real wake.
    public static bool ShouldSleepAgain(double wokeAfter, bool keyPressed, bool alreadyRetried) =>
        !alreadyRetried && !keyPressed && double.IsFinite(wokeAfter) && wokeAfter >= 0 && wokeAfter <= GuardWindow;
}

/// Which keyboard or mouse coming back wakes the screens: only one that went away while the screens were asleep from
/// Sleep Screens, so a device that reconnects on its own at night does not. Identities are whatever the OS calls the device.
sealed class DeviceWake {
    public bool Enabled;
    public bool Sleeping { get; private set; }
    /// Only a device that goes away this soon after the screens went to sleep is armed: that is someone switching their devices
    /// off as they leave. One that drops later (a Bluetooth blip at 02:00) is never armed.
    public const double ArmWindow = 60.0;
    readonly HashSet<string> armed = [];
    public IReadOnlyCollection<string> Armed => armed;
    public DeviceWake(bool enabled) { Enabled = enabled; }

    /// The screens were put to sleep: nothing is armed yet.
    public void SleepBegan() { Sleeping = true; armed.Clear(); }
    /// The screens woke (by anything): nothing stays armed.
    public void SleepEnded() { Sleeping = false; armed.Clear(); }
    /// A keyboard or mouse went away `afterSleep` seconds after the screens went to sleep. Armed only while the screens sleep, the
    /// setting is on and that was within `ArmWindow`.
    public void Removed(string id, double afterSleep) { if (Enabled && Sleeping && double.IsFinite(afterSleep) && afterSleep >= 0 && afterSleep <= ArmWindow) armed.Add(id); }
    /// A keyboard or mouse appeared. True when the screens should wake: it is one that went away during this sleep.
    public bool Added(string id) => Enabled && Sleeping && armed.Remove(id);
}

/// What the on-screen indicator says when a hardware action from the menu or a shortcut does not work (the same words on
/// both apps: tests/parity/action-feedback.json). One short plain sentence, then the next step. "DDC/CI" is the name monitors
/// give this switch in their own menu.
static class ActionFeedback {
    /// The monitor did not take an input switch. `input` is the name the menu showed.
    public static string InputFailed(string monitor, string input) =>
        $"{monitor} didn't switch to {input}. Check that DDC/CI is on in the monitor's menu.";

    /// The monitor did not take a volume change.
    public static string VolumeFailed(string monitor) =>
        $"{monitor} didn't change its volume. Check that DDC/CI is on in the monitor's menu.";

    /// Turning a screen off (or back on) failed. `reason` is the specific sentence the check gave, when there is one: it wins.
    public static string PictureFailed(bool turningOn, string monitor, string? reason) {
        if (reason?.Trim() is { Length: > 0 } r) return r;
        return turningOn ? $"{monitor} didn't turn back on. Try again, or unplug and replug its cable."
                         : $"{monitor} didn't turn off. Try again in a moment.";
    }

    /// Windows only in practice (macOS has no Duplicate mode that hides the monitor): two displays share one screen, so the
    /// monitor cannot be told apart and Daylit sends it nothing. DDC/CI is not the cause, so it is not named.
    public static string DuplicateScreen(string monitor) =>
        $"{monitor} is in Duplicate mode, so Daylit can't control it. Switch to Extend mode and try again.";

    /// The shortcut cannot tell which screen to turn off (the active window's screen is a mirrored pair, or unknown).
    public const string ScreenUnclear = "Daylit can't tell which screen to turn off. Click a window on a single screen and try again.";

    /// A failure message may show again once the last one had time to be read: `secondsSinceLast` null is never shown.
    public static bool CanTellAgain(double? secondsSinceLast, string text) =>
        secondsSinceLast is not double s || s >= HoldSeconds(text);

    /// How long the message stays: time to read it, 3 to 8 seconds.
    public static double HoldSeconds(string text) => Math.Min(8, Math.Max(3, text.Length * 0.06));
}

/// Warmer colours in the evening (config `warmth` 0–100 and `warmthNightOnly`, per monitor, default off). The colour
/// tables are multiplied per channel, so the picture loses blue first, then a little green, and red stays.
/// It follows the sun only (not the blind or the room lights): the amount is 0 in daylight, rises through dusk to the
/// full strength and falls back through dawn.
///   amount  = smoothstep of the sun's elevation from `start` (0) down to `end` (1); the window is 4° to −8° by default
///             and 0° to −12° with `warmthNightOnly` (nothing until the sun has set)
///   degree  = strength / 100 * amount                               (0 = untouched, 1 = the full warm white point)
///   factor  = 1 + (full − 1) * degree, per channel                  full = red 1.00, green 0.75, blue 0.54 (≈ 3400 K against 6500 K)
/// The table of a display is its own saved table times the dim factor (DimBelow, SoftDim) times that channel's factor:
/// one owner of the table, one write.
public static class Warmth {
    /// The strongest `warmth`: 100 is the full warm white point.
    public const double MaxStrength = 100;
    /// The channel factors at full strength (about 3400 K against 6500 K): red is never reduced.
    public const double FullR = 1.0, FullG = 0.75, FullB = 0.54;
    /// Sun elevation, in degrees, where the warming starts and where it is complete.
    public static (double start, double end) Window(bool nightOnly) => nightOnly ? (0, -12) : (4, -8);
    /// Seconds a change from nothing to full strength takes when it is not the sun's doing (a start, a wake, a reload).
    public const double GlideSeconds = 120;
    /// A change in degree smaller than this is not written to the table.
    public const double MinChange = 0.004;
    static double Round4(double x) => Math.Round(x * 10000, MidpointRounding.AwayFromZero) / 10000;

    /// The configured strength as used: unset, not a number or 0 or less is off; above 100 is 100.
    public static double Effective(double? configured) =>
        configured is double c && double.IsFinite(c) && c > 0 ? Math.Min(c, MaxStrength) : 0;
    /// How far the evening has come, 0 (daylight) to 1 (fully dark), by the sun's elevation.
    public static double Amount(double elevation, bool nightOnly) {
        if (!double.IsFinite(elevation)) return 0;
        var (start, end) = Window(nightOnly);
        double t = Math.Min(1, Math.Max(0, (start - elevation) / (start - end)));
        return Round4(t * t * (3 - 2 * t));
    }
    /// The warming now, 0 to 1: the configured strength times how far the evening has come.
    public static double Degree(double? strength, double amount) =>
        Round4(Effective(strength) / MaxStrength * Math.Min(1, Math.Max(0, double.IsFinite(amount) ? amount : 0)));
    /// What each channel of the table is multiplied by at a degree (1 = untouched).
    public static (double r, double g, double b) Factors(double degree) {
        double d = double.IsFinite(degree) ? Math.Min(1, Math.Max(0, degree)) : 0;
        return (Round4(1 + (FullR - 1) * d), Round4(1 + (FullG - 1) * d), Round4(1 + (FullB - 1) * d));
    }
    /// One glide step from `current` toward `target` over `seconds`: never faster than `GlideSeconds` for the whole range.
    public static double Step(double current, double target, double seconds) {
        if (!double.IsFinite(current) || !double.IsFinite(target)) return 0;
        double most = Math.Max(0, double.IsFinite(seconds) ? seconds : 0) / GlideSeconds;
        if (Math.Abs(target - current) <= most) return target;
        return Round4(target > current ? current + most : current - most);
    }
    /// Whether the table needs writing: the degree moved by `MinChange`, or it reached or left zero.
    public static bool Changed(double applied, double next) =>
        Math.Abs(next - applied) >= MinChange || ((next == 0) != (applied == 0));
    /// Seconds to wait after a table write was refused before trying the same write again.
    public const double RetrySeconds = 60;
    /// Whether a refused write may be tried again: never failed, or `RetrySeconds` ago.
    public static bool RetryDue(double? failedAt, double now) {
        if (failedAt is not double t || !double.IsFinite(t) || !double.IsFinite(now)) return true;
        return now - t >= RetrySeconds || now < t;
    }
    /// Whether the table needs a write: the degree moved enough, or Daylit no longer holds the display's table
    /// (a wake, a display change or a refused re-apply put it back) while some warmth is wanted.
    /// `tintHeld`: a warmth is still on the display though none is wanted (a refused restore): it is written away again.
    /// `eased`: Windows took less warmth than asked (a ramp that is too dark): asked again, a minute apart.
    public static bool ShouldWrite(double next, double written, bool held, bool tintHeld = false, bool eased = false) =>
        (next > 0 && !held) || (next == 0 && tintHeld) || (next > 0 && eased) || Changed(written, next);
    /// The sun's elevation for warmth: the configured location's, else Home Assistant's last real reading if it is less than
    /// an hour old. null = no signal: the warmth stays where it is. (A substitute Home Assistant's brightness uses for a missing
    /// sun entity is not a reading: it must not be passed here.)
    public static double? Elevation(double? location, double? home, double? homeAge) {
        if (location is double l && double.IsFinite(l)) return l;
        if (home is double h && double.IsFinite(h) && homeAge is double a && double.IsFinite(a) && a >= 0 && a < 3600) return h;
        return null;
    }
    /// What each channel of the display's own table is multiplied by: the dim factor and the warmth together.
    public static (double r, double g, double b) TableFactors(double dim, double degree) => TableFactors(dim, Factors(degree));
    /// The same for channel factors already worked out (what the colour table code holds).
    public static (double r, double g, double b) TableFactors(double dim, (double r, double g, double b) f) {
        double d = double.IsFinite(dim) ? Math.Min(1, Math.Max(0, dim)) : 1;
        return (Round4(d * f.r), Round4(d * f.g), Round4(d * f.b));
    }
}

/// A Home Assistant address (normalised: scheme, host, port and path) and the token name used with it. This computer
/// remembers the pair it last approved for its token; anything else waits for the user (TokenDestinationRule).
sealed record TokenDestination(string Url, string TokenName) {
    public const string DefaultTokenName = "daylit-home-assistant";

    /// null when `url` is not an http(s) URL with a host: there is nowhere to send a token.
    public static TokenDestination? Create(string? url, string? tokenName) {
        if (Normalise(url ?? "") is not { } n) return null;
        return new TokenDestination(n, ResolveName(tokenName));
    }

    /// The token name as the gate and the credential reader both use it: trimmed, and the default when blank.
    public static string ResolveName(string? tokenName) {
        var t = (tokenName ?? "").Trim();
        return t.Length == 0 ? DefaultTokenName : t;
    }

    /// `https://HA.example.local:8123/ha/` → `https://ha.example.local:8123/ha`. The port is always written, so
    /// `http://ha.example.local` and `http://ha.example.local:80` are the same address; query, fragment and user info are dropped.
    public static string? Normalise(string url) {
        if (!Uri.TryCreate(url.Trim(), UriKind.Absolute, out var u)) return null;
        var scheme = u.Scheme.ToLowerInvariant();
        if (scheme != "http" && scheme != "https") return null;
        var host = u.Host.ToLowerInvariant();
        if (host.Length == 0) return null;
        if (host.Contains(':') && !host.StartsWith('[')) host = $"[{host}]";   // IPv6
        var path = u.AbsolutePath.TrimEnd('/');   // as written (%2F stays %2F), so /office%2Fha is not /office/ha
        return $"{scheme}://{host}:{u.Port}{path}";
    }

    /// The address as a person reads it: `https://ha.example.local:443/ha` → `https://ha.example.local/ha` (the default port left out).
    public string Shown {
        get {
            int at = Url.IndexOf("://", StringComparison.Ordinal);
            if (at < 0) return Url;
            var rest = Url[(at + 3)..];
            int slash = rest.IndexOf('/');
            var authority = slash < 0 ? rest : rest[..slash];
            var tail = slash < 0 ? "" : rest[slash..];
            var defaultPort = Url.StartsWith("https://", StringComparison.Ordinal) ? ":443" : ":80";
            if (authority.EndsWith(defaultPort, StringComparison.Ordinal)) authority = authority[..^defaultPort.Length];
            return Url[..(at + 3)] + authority + tail;
        }
    }

    /// The host for the log and the panel line ("ha.example.local").
    public string Host {
        get {
            var h = Uri.TryCreate(Url, UriKind.Absolute, out var u) ? u.Host : Url;
            return h.StartsWith('[') && h.EndsWith(']') ? h[1..^1] : h;
        }
    }
}

/// Where the approved address is kept: in this computer's local data, never in the roaming profile (HKCU\Software and
/// %APPDATA% roam), so an approval made on one computer is not trusted on another.
static class TokenApprovalStore {
    public static string PathIn(string localAppData) => System.IO.Path.Combine(localAppData, "Daylit", "token-approval.json");

    public static string Serialize(TokenDestination d) => System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, string> { ["url"] = d.Url, ["tokenName"] = d.TokenName });

    /// null for anything that is not a valid pair: nothing is approved then.
    public static TokenDestination? Parse(string? text) {
        if (string.IsNullOrWhiteSpace(text)) return null;
        try {
            var o = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, string>>(text);
            return o != null && o.TryGetValue("url", out var u) ? TokenDestination.Create(u, o.GetValueOrDefault("tokenName")) : null;
        } catch (System.Text.Json.JsonException) { return null; }
    }
}

/// What to do about a token Credential Manager may have lost (the Windows-only backup in Sources.cs feeds this).
/// `cred` is Cred's raw read: null = no entry, "" = stored but unreadable, else the token. `backup` is the decrypted backup, or null.
static class TokenBackupRule {
    public readonly record struct Outcome(string? Token, bool Restore);
    /// Only a missing entry is restored from the backup; an unreadable one ("") is never written over.
    public static Outcome Decide(string? cred, string? backup) =>
        cred != null ? new Outcome(cred, false)
        : string.IsNullOrWhiteSpace(backup) ? new Outcome(null, false)
        : new Outcome(backup.Trim(), true);
    /// A usable token in Credential Manager with no backup file yet (saved by an older build) gets one; nothing else does.
    public static bool ShouldBackUp(string? cred, bool backupExists) => !string.IsNullOrWhiteSpace(cred) && !backupExists;
    /// The backup file name for a token name: letters, digits, '-' and '_' stay, anything else becomes '_' (so the name can never leave the folder).
    public static string FileName(string tokenName) {
        var sb = new System.Text.StringBuilder("token-");
        foreach (var ch in tokenName) sb.Append(char.IsAsciiLetterOrDigit(ch) || ch == '-' || ch == '_' ? ch : '_');
        return sb.Append(".bin").ToString();
    }
}

/// The pure decisions about where the token may go (the twin of DaylitCore's TokenDestinationRule).
static class TokenDestinationRule {
    public enum Decision {
        /// The remembered destination: send the token.
        Send,
        /// Nothing remembered and no token stored: nothing to send, so nothing to ask (the caller says "no token").
        NoToken,
        /// Changed since the token was last used, or a token is stored but no address was ever approved for it on this
        /// computer (an upgrade from a version without this check): send nothing until the user chooses Use.
        Ask,
        /// No valid address: send nothing (the config check already says why).
        Hold,
    }

    /// `tokenStored` is only consulted when nothing is remembered (a closure, so Credential Manager is not queried on every call).
    public static Decision Decide(TokenDestination? current, TokenDestination? remembered, Func<bool> tokenStored) {
        if (current == null) return Decision.Hold;
        if (remembered == null) return tokenStored() ? Decision.Ask : Decision.NoToken;
        return current == remembered ? Decision.Send : Decision.Ask;
    }

    /// Whether the token may be read and sent. Not with NoToken: a token stored a moment later must still be asked about.
    public static bool Allows(Decision d) => d == Decision.Send;

    /// The token a request carries: nothing unless the gate allows it. `ownToken` (Settings → Test) uses only the credential it read for the
    /// approved pair: when that one is missing no token goes, never the running one, which belongs to the running config.
    public static string? TokenToSend(Decision d, bool ownToken, string? own, string? running) => !Allows(d) ? null : ownToken ? own : running;

    /// What to remember after the URL is edited in this computer's Settings window. The window has no token-name field,
    /// so a token name changed in the file is not approved by saving it: the remembered one stays.
    public static TokenDestination AfterUrlEdit(TokenDestination current, TokenDestination? remembered) =>
        remembered == null ? current : current with { TokenName = remembered.TokenName };

    /// After Settings saved: the address to approve, or null. Only a URL typed in the window (it differs from what the file held when
    /// the window loaded) and actually written to the file; one the user discarded ("use the file's") approves nothing.
    public static string? UrlToApprove(string typed, string loaded, string? written) {
        if (TokenDestination.Normalise(typed) is not { } t || t == TokenDestination.Normalise(loaded)) return null;
        return written != null && TokenDestination.Normalise(written) == t ? written : null;
    }

    /// Settings → Test connection: the token goes only to the address already approved on this computer. An address typed
    /// in the window and not saved yet is tried without it; saving approves it, and then Test sends the token.
    public static bool TestMayUseToken(TokenDestination? typed, TokenDestination? remembered) => typed != null && typed == remembered;

    /// The question in the panel: the whole address (scheme, port and path), since Use approves all of it.
    public static string Question(TokenDestination current, TokenDestination? remembered) {
        if (remembered == null) return $"Send this computer’s Home Assistant token “{current.TokenName}” to {current.Shown}?";
        bool url = remembered.Url != current.Url, name = remembered.TokenName != current.TokenName;
        if (url && name) return $"Home Assistant address changed to {current.Shown} and token name to “{current.TokenName}”. Send that token there?";
        if (name) return $"The Home Assistant token name changed to “{current.TokenName}”. Send that token to {current.Shown}?";
        return $"Home Assistant address changed to {current.Shown}. Send the token there?";
    }

    /// The log line when a change is first held back (never the token).
    public static string HeldLine(TokenDestination current, TokenDestination? remembered) =>
        remembered == null
            ? $"home assistant: no address approved for the token on this computer yet (now {current.Host}, token \"{current.TokenName}\"); not sending the token until Use is chosen in the panel"
            : $"home assistant: address or token name changed (now {current.Host}, token \"{current.TokenName}\"); not sending the token until Use is chosen in the panel";

    /// "Not now" hides the question for this long; then it shows again. Nothing is sent meanwhile.
    public const double SnoozeSeconds = 3600;

    /// Whether the panel shows the question: always, unless "Not now" was chosen for this same destination less than an hour ago.
    public static bool ShowQuestion(TokenDestination current, TokenDestination? dismissed, double? dismissedAt, double now) {
        if (dismissed == null || dismissed != current || dismissedAt is not double at) return true;
        return now - at >= SnoozeSeconds || now < at;
    }
}

/// Which exe "Start with Windows" launches. The toggle used to pin whichever exe was running when it was turned on,
/// so a test build's path outlived the install; the installed copy now claims the entry back.
static class StartupEntry {
    /// Where build.ps1 and the release zip install Daylit.
    public static string InstalledPath(string localAppData) => System.IO.Path.Combine(localAppData, "Programs", "Daylit", "Daylit.exe");

    /// The exe path inside a Run value: the quoted part, or the whole text when it has no quotes.
    public static string PathOf(string value) {
        var v = value.Trim();
        if (v.StartsWith('"')) { var end = v.IndexOf('"', 1); return end < 0 ? v[1..] : v[1..end]; }
        return v;
    }

    static string Norm(string p) => System.IO.Path.GetFullPath(p.Trim().Trim('"')).TrimEnd('\\', '/');

    /// The Run value to write, or null to leave it alone. Only the installed copy repoints an existing entry
    /// that names another exe (a dev build run from elsewhere never does); no entry means the user has it off.
    public static string? Repoint(string? current, string thisExe, string installed) {
        if (string.IsNullOrWhiteSpace(current) || string.IsNullOrWhiteSpace(thisExe)) return null;
        var me = Norm(thisExe);
        if (!string.Equals(me, Norm(installed), StringComparison.OrdinalIgnoreCase)) return null;
        if (string.Equals(Norm(PathOf(current)), me, StringComparison.OrdinalIgnoreCase)) return null;
        return $"\"{thisExe}\"";
    }
}

