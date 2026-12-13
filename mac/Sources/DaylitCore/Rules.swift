// The decisions behind automatic brightness and light/dark mode. No AppKit, so they are unit-tested.
import Foundation

/// Target level: the daytime value slides between "blind closed" and "blind open" with the blind
/// position; the sun then blends it with the night value (0 below -3°, full daytime from 12°).
/// Room lights on at night add a little.
/// With nightLights (optional), the room lights move the night end of the blend instead of adding the boost.
/// `light` (0…1, see lightCap) is the most daylight can count under a cloudy sky; 1 without a sensor.
/// The blind position to use: a blind that drops off Home Assistant for a moment keeps its last
/// known position instead of counting as fully open; with none seen yet it counts as open.
public func blindPosition(reported: Double, last: Double?) -> Double {
    reported >= 0 ? min(reported, 100) : last ?? 100
}

/// A brightness level as a finite 0–100: out of range is clamped, infinity counts as the nearest end,
/// and NaN as 0 (a level that is not a number must never reach the formula).
public func clampLevel(_ v: Double) -> Double {
    v.isNaN ? 0 : min(max(v, 0), 100)
}

public func target(day day0: Double, blindDown blindDown0: Double, night night0: Double, elev: Double, pos pos0: Double, lights: Bool,
                   tuning t: Tuning = Tuning(), light: Double = 1, nightLights nightLights0: Double? = nil) -> Int {
    let day = clampLevel(day0), blindDown = clampLevel(blindDown0), night = clampLevel(night0)
    let nightLights = nightLights0.map(clampLevel)
    let pos = clampLevel(pos0)
    let sunUp = daylightFraction(elevation: elev, tuning: t)
    let sun = min(sunUp, light)
    let daytime = blindDown + (day - blindDown) * pos / 100
    var v: Double
    if let nl = nightLights {
        // A monitor with its own lit-evening level: weak daylight blends toward night with the lights off.
        // With them on it blends toward a point that slides from night (sun high) to nightLights (sun down),
        // so the lamps change nothing in daylight and there is no step at dusk. No boost.
        let anchor = lights ? night * sunUp + nl * (1 - sunUp) : night
        v = anchor + (daytime - anchor) * sun
    } else {
        v = night + (daytime - night) * sun
        if lights && elev < t.lightsBoostSunBelow { v = max(v, night + t.lightsBoost) }
    }
    // Last guard: a NaN from elev or light would stop the app at Int(); fall back to the night level.
    guard v.isFinite else { return Int(night.rounded()) }
    return Int(min(max(v, 0), 100).rounded())
}

/// The levels in effect: [day, blindDown, night], plus a fourth, nightLights, when the monitor has one.
/// `local`: [day, blindDown, night], with nightLights as a fourth when the config sets it (below 0: none).
/// `fromHA`: a template row [day, blindDown, night, nightLights, set, setChanged] or what fallbackLevels kept.
/// Home Assistant's value wins where it has one (>= 0), else the local number.
public func effectiveLevels(local: [Double], fromHA: [Double]?) -> [Double] {
    var lv = local.prefix(3).map(clampLevel)
    if let ov = fromHA { for k in 0..<min(3, ov.count, lv.count) where ov[k] >= 0 { lv[k] = clampLevel(ov[k]) } }
    let fromRow = fromHA.flatMap { $0.count > 3 && $0[3] >= 0 ? $0[3] : nil }
    let own = local.count > 3 && local[3] >= 0 ? local[3] : nil
    if let nl = fromRow ?? own { lv.append(clampLevel(nl)) }
    return lv
}

/// The nightLights level in a monitor's levels in effect; nil when it has none.
public func nightLightsLevel(_ levels: [Double]) -> Double? { levels.count > 3 && levels[3] >= 0 ? levels[3] : nil }

/// The room lights for one monitor this tick. Home Assistant's answer while it gives one. In the sun fallback
/// a monitor with a nightLights level keeps the last state seen (`last`; off when none was seen), as the blind
/// keeps its last position, so a lit evening does not drop to night during an outage. Every other monitor
/// counts the lights as off there, as before.
public func roomLights(reported: Bool, fromHA: Bool, last: Bool?, hasNightLights: Bool) -> Bool {
    if fromHA { return reported }
    return hasNightLights ? last ?? false : false
}

/// Automatic mode while Home Assistant does not answer (the sun fallback). With an autoSwitch it keeps the
/// last state Home Assistant gave, so an outage never turns Automatic on or off; without a switch, or before
/// one was ever seen, the local setting decides.
/// `pending`: a choice made in Daylit that Home Assistant has not confirmed yet (see AutoPending); it counts
/// as the last state, so an outage keeps what the user chose and not the older value Home Assistant still holds.
public func automaticFallback(hasSwitch: Bool, lastFromHA: Bool?, local: Bool, pending: Bool? = nil) -> Bool {
    hasSwitch ? pending ?? lastFromHA ?? local : local
}

/// A choice of Automatic made in Daylit while the autoSwitch is in Home Assistant, until Home Assistant shows it.
/// `delivered`: Home Assistant accepted the service call that carried it.
public struct AutoPending: Equatable {
    public var value: Bool
    public var delivered: Bool
    public var changedAt: Double     // when the user chose it, or when Home Assistant accepted it (Unix seconds)
    public init(value: Bool, delivered: Bool, changedAt: Double = 0) { self.value = value; self.delivered = delivered; self.changedAt = changedAt }
}

/// What a tick does with Home Assistant's autoSwitch while a choice of Daylit's is pending.
public struct AutoVerdict: Equatable {
    public var auto: Bool?           // Home Assistant's value or the pending choice; nil: neither (leave Automatic as it was)
    public var pending: AutoPending? // what stays pending after this tick
    public var push: Bool?           // send this value to Home Assistant's autoSwitch now (nil: nothing to send)
}

/// A first look at the switch is not a command. A user's Automatic choice made while Home Assistant could not be
/// reached stays in force when it comes back with its older value: Daylit sends its own value instead, and only a
/// change in Home Assistant after Daylit's value arrived (the switch shows something else although the call
/// went through) counts as a new choice there. A failed call is retried by the next tick (`push`).
///
/// A read that started before the choice, or before Home Assistant accepted it (`readStarted` < `changedAt`), may
/// show the value from before: it never confirms or overrides the choice.
public func autoVerdict(fromHA: Bool?, pending: AutoPending?, readStarted: Double = .infinity) -> AutoVerdict {
    guard let p = pending else { return AutoVerdict(auto: fromHA, pending: nil, push: nil) }
    if readStarted < p.changedAt { return AutoVerdict(auto: p.value, pending: p, push: p.delivered ? nil : p.value) }
    guard let h = fromHA else { return AutoVerdict(auto: p.value, pending: p, push: nil) }   // no value to compare with
    if h == p.value { return AutoVerdict(auto: h, pending: nil, push: nil) }                  // confirmed
    if p.delivered { return AutoVerdict(auto: h, pending: nil, push: nil) }                   // changed there after ours arrived
    return AutoVerdict(auto: p.value, pending: p, push: p.value)
}

/// Automatic mode on a tick Home Assistant answered. Its switch decides when it gave a value; a switch it did not
/// give one for (a missing entity, `unavailable`) leaves Automatic as it was, the same as during an outage.
public func automaticNow(hasSwitch: Bool, fromHA: Bool?, lastFromHA: Bool?, local: Bool) -> Bool {
    fromHA ?? automaticFallback(hasSwitch: hasSwitch, lastFromHA: lastFromHA, local: local)
}

/// The Automatic state saved from Home Assistant counts only for the autoSwitch it was seen on: a different
/// entity in the config (or an older save with none recorded) starts again from the local setting.
public func storedAutomatic(value: Bool?, entity: String?, configured: String?) -> Bool? {
    guard let configured, !configured.isEmpty, entity == configured else { return nil }
    return value
}

/// The part of a Home Assistant row the sun fallback keeps: [day, blindDown, night, nightLights]. The "set"
/// helper is dropped, so an old remote value is never replayed while Home Assistant is down.
public func fallbackLevels(_ row: [Double]) -> [Double] { Array(row.prefix(4)) }

/// A value of a monitor's Home Assistant "set" helper and when it last changed (Unix seconds).
public struct RemoteSet: Equatable {
    public var value: Double
    public var changed: Double
    public init(value: Double, changed: Double) { self.value = value; self.changed = changed }
    /// From the template's per-monitor row [day, blindDown, night, nightLights, set, setChanged]; nil without a helper.
    public init?(row: [Double]?) {
        guard let r = row, r.count == 6, r[4] >= 0, r[5] > 0 else { return nil }
        value = r[4]; changed = r[5]
    }
}

/// What automatic mode remembers per monitor between ticks.
public struct HoldState: Equatable {
    public var lastSet: Int?         // level automatic mode last applied (nil: none yet / forget)
    public var lastTarget: Int?      // target at that time
    public var remoteSeen: Double?   // last_changed of the "set" helper already acted on
    public var remoteValue: Double?  // its value then: a restart of Home Assistant bumps last_changed alone
    public var offset: Int?          // a hand-set level, as its distance from the target (nil: none)
    public var offsetSun: Double?    // daylight fraction (0…1) when it was set
    public var offsetAt: Double?     // when it was set (Unix seconds)
    public init(lastSet: Int? = nil, lastTarget: Int? = nil, remoteSeen: Double? = nil, offset: Int? = nil, offsetSun: Double? = nil,
                offsetAt: Double? = nil, remoteValue: Double? = nil) {
        self.lastSet = lastSet; self.lastTarget = lastTarget; self.remoteSeen = remoteSeen; self.remoteValue = remoteValue
        self.offset = offset; self.offsetSun = offsetSun; self.offsetAt = offsetAt
    }
}

extension HoldState {
    /// After a tick sent a level to the monitor (`before`: the state that tick started from). A refused
    /// write applied nothing, so forget it: otherwise the next tick reads the old level, takes the gap
    /// for a hand-set change and stops retrying. A Home Assistant "set" it carried stays pending, so
    /// the next tick applies it again too.
    /// `fromRemote`: the write carried a "set" value. A "set" that did not reach the monitor changed nothing
    /// saved either, so the hold goes back to what it was before the tick, offset included.
    public func afterWrite(ok: Bool, before: HoldState, fromRemote: Bool = false) -> HoldState {
        var s = self
        if !ok {
            s.lastSet = nil; s.remoteSeen = before.remoteSeen; s.remoteValue = before.remoteValue
            if fromRemote {   // the level before it is still the good one: keep it, with its offset
                s.lastSet = before.lastSet; s.lastTarget = before.lastTarget
                s.offset = before.offset; s.offsetSun = before.offsetSun; s.offsetAt = before.offsetAt
            }
        }
        return s
    }
}

/// The outcome of one tick for one monitor.
public struct Step: Equatable {
    public var state: HoldState
    public var write: Int?           // level to send to the monitor, if any
    public var remote: Int?          // a "set" from Home Assistant was applied (this value)
    public var skip = false          // idle and nothing from HA: leave this monitor alone (no badge or publish change)
    public var applied: Int          // level the monitor is at after this tick (what gets published)
    public var manual = false        // a hand-set (or HA-set) level is being followed
    public var level: Int?           // new value for the slider
}

/// The daylight fraction where a night offset has faded out completely.
public let nightOffsetEdge = 0.3

/// How much of a hand-set offset applies (0…1) for the sun now, or nil once it is over.
/// One set by day fades out as the sun goes down and has no effect at night; it ends with the day
/// (offsetExpired), so tomorrow starts clean. One set at night ends as the sun comes up. Either way the
/// change is gradual, over 0.3 of the daylight fraction (about half an hour around sunrise or sunset).
/// A daytime one never fades faster than that half hour from when it was set (`age`, seconds): one set
/// in the last light would otherwise be gone in minutes.
public func offsetWeight(sun: Double, setAt: Double, age: Double? = nil) -> Double? {
    let edge = nightOffsetEdge, fade = 1800.0
    if setAt > 0 {
        let w = min(1, max(0, sun) / min(edge, setAt))
        guard let a = age, a >= 0, a < fade else { return w }
        return max(w, 1 - a / fade)
    }
    if sun >= edge { return nil }
    return 1 - sun / edge
}

/// Whether the next tick is due: `elapsed` seconds since the last one. A negative `elapsed` means the
/// clock was set back past the last tick, which must not hold ticks off until wall time catches up.
public func tickDue(elapsed: Double, interval: Double) -> Bool { elapsed < 0 || elapsed >= interval }

/// Whether the light sensor's history is due again: `elapsed` seconds since it was last tried. Hourly while
/// there is no reference (or only hours of it), daily otherwise; a clock set back counts as due.
public func lightHistoryDue(elapsed: Double, hasReference: Bool, young: Bool) -> Bool {
    elapsed < 0 || elapsed >= (hasReference && !young ? 86400 : 3600)
}

/// The time to store as "last tried" so the history is due again in an hour. With a reference in use the
/// wait is a day, so the stamp is moved back by the difference; otherwise the wait already is an hour
/// and the stamp is now (moving it back there made the retry fire on every tick).
public func lightRetryStamp(now: Double, hasReference: Bool, young: Bool) -> Double {
    hasReference && !young ? now + 3600 - 86400 : now
}

/// The longest a hand-set offset can live, whatever the sky does (a polar night or day never ends it).
public let offsetMaxAge = 36.0 * 3600
/// A daytime offset that is still older than this when the calendar day changes ends even with the sun up
/// (a computer that slept through the night wakes into a new day).
let dayOffsetCarryOver = 12.0 * 3600

/// A night offset without a location ends after this long (longer than any night but a polar one).
let nightOffsetFallback = 18.0 * 3600
/// How often the sun is sampled between setting an offset and now.
let offsetSampleStep = 600.0

/// An offset that no longer applies, even when no tick ran in between (the computer slept).
/// With a location it is decided from what the sun did between `offsetAt` and `now`, sampled every
/// 10 minutes, not from the current tick: one set at night ends once daylight reached the fade edge
/// (offsetWeight) at any point since, so sleeping through a sunrise cannot keep it, while a polar night
/// does; one set by day ends with the calendar day if the sun set in between, and only a polar day
/// (the sun never went down) carries it over midnight, for at most 12 hours. Without a location
/// (possible with Home Assistant as the source) a night offset ends after 18 hours and a day one with
/// the calendar day. Every offset ends after 36 hours. `dayOf` gives the local calendar day of a Unix
/// time; `sun` is the daylight fraction now.
public func offsetExpired(_ s: HoldState, now: Double, sun: Double, dayOf: (Double) -> Int,
                          place: (latitude: Double, longitude: Double)? = nil, tuning: Tuning = Tuning()) -> Bool {
    guard s.offset != nil, let at = s.offsetAt, now > 0 else { return false }
    let age = now - at
    if age > offsetMaxAge { return true }
    let byDay = (s.offsetSun ?? 0) > 0
    let newDay = dayOf(now) != dayOf(at)
    guard let p = place else { return byDay ? newDay : age > nightOffsetFallback }
    var lowest = sun, highest = sun
    var t = at
    while t < now {
        let f = daylightFraction(elevation: solarElevation(latitude: p.latitude, longitude: p.longitude,
                                                           at: Date(timeIntervalSince1970: t)), tuning: tuning)
        lowest = min(lowest, f); highest = max(highest, f)
        t += offsetSampleStep
    }
    if byDay { return newDay && (lowest <= 0 || age > dayOffsetCarryOver) }
    return highest >= nightOffsetEdge
}

/// Seconds since the hand-set offset was set; nil when unknown.
func offsetAge(_ s: HoldState, _ now: Double) -> Double? {
    guard now > 0, let at = s.offsetAt else { return nil }
    return now - at
}

/// The local calendar day of a Unix time.
public func localDay(_ t: Double, calendar: Calendar = .current) -> Int {
    calendar.ordinality(of: .day, in: .era, for: Date(timeIntervalSince1970: t)) ?? 0
}

/// One automatic decision for one monitor (macOS rules).
///
/// - A change of the HA "set" helper applies once, even when this Mac is idle, then is followed like a
///   hand-set level. The value seen on the first look is not a command, nor is the same value again
///   (a restart of Home Assistant gives the helper a new last_changed).
/// - Idle (someone may be using the other machine on these monitors): nothing else happens.
/// - A level set by hand keeps its distance from the target: set 52 when the target is 76 and the
///   screen follows the target 24 points lower as the blind opens and the sun rises. The distance
///   fades at dusk and ends at night (see offsetWeight); a new hand-set level replaces it.
public func decide(current c0: Int, want: Int, remote: RemoteSet?, state s0: HoldState,
                   here: Bool, auto: Bool, dragging: Bool, sun: Double, touched: Bool = true,
                   now: Double = 0, dayOf: (Double) -> Int = { localDay($0) },
                   place: (latitude: Double, longitude: Double)? = nil, tuning: Tuning = Tuning()) -> Step {
    var s = s0, c = c0, step = Step(state: s0, applied: c0)
    var fromRemote = false
    if let r = remote {
        // A restart of Home Assistant gives the helper a new last_changed with the same value: not a command.
        let same = s.remoteValue.map { $0 == r.value } ?? false
        if s.remoteSeen == nil { s.remoteSeen = r.changed; s.remoteValue = r.value }
        else if r.changed > s.remoteSeen! && same { s.remoteSeen = r.changed }
        else if r.changed > s.remoteSeen! {
            s.remoteSeen = r.changed; s.remoteValue = r.value
            let v = Int(min(max(r.value, 0), 100).rounded())
            if c != v { step.write = v }
            c = v; fromRemote = true
            step.remote = v; step.level = v
            s.lastSet = v; s.lastTarget = want
            s.offset = v == want ? nil : v - want; s.offsetSun = sun; s.offsetAt = now
        }
    }
    if !here && !fromRemote { step.state = s; step.skip = true; return step }
    if offsetExpired(s, now: now, sun: sun, dayOf: dayOf, place: place, tuning: tuning) { s.offset = nil; s.offsetSun = nil; s.offsetAt = nil }

    var applied = c
    if auto && !fromRemote && !dragging {
        if let last = s.lastSet, c != last {
            if touched || abs(c - last) > 1 {   // moved by hand since the last tick
                s.offset = c == want ? nil : c - want; s.offsetSun = sun; s.offsetAt = now
            } else {
                c = last   // a reading 1 off what Daylit wrote, with no hand on it: the monitor rounding
            }
        }
        var level = want
        if let o = s.offset {
            if let w = offsetWeight(sun: sun, setAt: s.offsetSun ?? sun, age: offsetAge(s, now)) {
                level = min(max(want + Int((Double(o) * w).rounded()), 0), 100)
            } else {
                s.offset = nil; s.offsetSun = nil; s.offsetAt = nil
            }
        }
        // A target 1 point away from what the monitor shows waits until it is 2 away, so a target hovering on
        // a rounding edge (99, 100, 99…) does not rewrite the monitor every few minutes. A hand-set level or a
        // "set" from Home Assistant is never held back: they are already on the monitor.
        if abs(level - c) == 1 && s.lastSet == c { level = c }
        if c != level { step.write = level }
        // The slider shows the level Daylit stands by, also when no write was needed: a reading 1 off what was
        // written (monitor rounding) shows the written level, as on Windows, not the rounded one.
        if level != c0 { step.level = level }
        applied = level; s.lastSet = level; s.lastTarget = want
    }
    // The badge shows only while the offset changes something (a daytime one rests at night).
    let w = s.offset == nil ? 0 : offsetWeight(sun: sun, setAt: s.offsetSun ?? sun, age: offsetAge(s, now)) ?? 0
    step.state = s; step.applied = applied; step.manual = s.offset != nil && (fromRemote || (auto && w > 0))
    return step
}

/// Which brightness a tick should trust after it waited (the Home Assistant read, a write to another
/// monitor). `atRead` is the level the model held when the monitor was read, `now` what it holds after
/// the wait. A level that moved in between came from the user's hand (slider, keys); it is newer than
/// the reading, so it wins and the tick decides on it. `held`: the slider is in the user's hand.
public func userLevelWins(atRead: Int?, now: Int?, held: Bool) -> Bool {
    guard now != nil else { return false }
    return held || atRead != now
}

/// The level a tick decides on for one monitor: the model's level when the user set one after the
/// reading (see userLevelWins), else the reading.
public func levelToDecideOn(read: Int, atRead: Int?, model: Int?, held: Bool) -> Int {
    userLevelWins(atRead: atRead, now: model, held: held) ? model ?? read : read
}

/// The slider value after a write of `new`: nil keeps the current one. A refused write changes nothing,
/// and a level the user set while Daylit was writing (or a held slider) is newer than the write.
public func levelAfterWrite(new: Int?, ok: Bool, atStart: Int?, now: Int?, held: Bool) -> Int? {
    guard ok, let new, !userLevelWins(atRead: atStart, now: now, held: held) else { return nil }
    return new
}

/// What a finished write leaves on its monitor.
public struct WriteCommit: Equatable {
    public var state: HoldState
    public var level: Int?
    /// False when the monitor now has another "set" helper than the one the write came from: its remote
    /// markers stay the new monitor's own, and a "set" of the old helper leaves no offset behind.
    public var carryRemote = true
}

/// The result of one write, for the monitor as it is now. Used when the monitor list was rebuilt under
/// the write: the new list's monitor takes the written state, or the next tick reads the new level
/// against the old lastSet and invents an offset. nil when the monitor's control changed in that
/// rebuild (the old level is on another scale). `clearedMeanwhile`: Apply cleared its offset meanwhile.
/// `sameHelper`: the rebuilt monitor still has the "set" helper (same address and entity) the write came from.
public func writeCommit(step: Step, before: HoldState, ok: Bool, clearedMeanwhile: Bool, controlChanged: Bool,
                        levelAtStart: Int?, levelNow: Int?, held: Bool, sameHelper: Bool = true) -> WriteCommit? {
    guard !controlChanged else { return nil }
    var st = step.state.afterWrite(ok: ok, before: before, fromRemote: step.remote != nil)
    if !sameHelper && step.remote != nil { st.offset = before.offset; st.offsetSun = before.offsetSun; st.offsetAt = before.offsetAt }
    if clearedMeanwhile { st = Suggest.afterApply(st) }
    return WriteCommit(state: st, level: levelAfterWrite(new: step.level, ok: ok, atStart: levelAtStart, now: levelNow, held: held), carryRemote: sameHelper)
}

/// Light mode when daylight comes in (sun up, blind open) or the room lights are bright and white;
/// dark otherwise. Each condition has a gap between its on and off thresholds so it does not flip
/// back and forth; in the gap the previous answer stays.
public struct LookRule: Equatable {
    public var daylight: Bool?
    public var whiteLights: Bool?
    public init() {}

    /// - lightsOn: the room lights are on and come from Home Assistant (bri 0-255, hs saturation 0 white ... ~60+ warm).
    /// - previous: what the OS shows now (dark = true), passed while there is no earlier answer (start,
    ///   config reload, feature switched on). Inside a gap it fills the missing answer so the result
    ///   keeps the OS as it is; outside a gap it is ignored. nil: a point inside each gap decides.
    public mutating func wantDark(elev: Double, pos: Double, hasBlind: Bool, lightsOn: Bool, bri: Double, sat: Double,
                                  tuning t: Tuning = Tuning(), previous: Bool? = nil) -> Bool {
        let hasBlind = hasBlind && t.room, lightsOn = lightsOn && t.room
        // Each condition's answer when the sample is outside its gap; nil inside it.
        let dayNow: Bool? = hasBlind
            ? (elev > t.lightSunAbove && pos >= t.lightBlindAbove ? true : elev < t.darkSunBelow || pos <= t.darkBlindBelow ? false : nil)
            : (elev > t.lightSunAbove ? true : elev < t.darkSunBelow ? false : nil)
        let lit = lightsOn && bri > 0, pct = bri / 2.55
        let whiteNow: Bool? = lit && pct >= t.whiteLightsAbove && sat <= t.whiteSaturationMax ? true
                            : !lit || pct < t.whiteLightsBelow || sat > t.warmSaturationMin ? false : nil
        // In a gap with no earlier answer, take the one that keeps the OS as it is (light: true, dark: false).
        // A condition is left to the default below when the other one already decides the result.
        if let dark = previous {
            let fillDay = dayNow == nil && daylight == nil, fillWhite = whiteNow == nil && whiteLights == nil
            if fillDay && (!dark || fillWhite || (whiteNow ?? whiteLights) == false) { daylight = !dark }
            if fillWhite && (!dark || fillDay || (dayNow ?? daylight) == false) { whiteLights = !dark }
        }
        // Before any answer, a point inside each gap decides (3° and 50% with the defaults).
        let midSun = (t.lightSunAbove + t.darkSunBelow) / 2 + min(0.5, (t.lightSunAbove - t.darkSunBelow) / 4)
        let midBlind = (t.lightBlindAbove + t.darkBlindBelow) / 2 + min(5, (t.lightBlindAbove - t.darkBlindBelow) / 4)
        let day = dayNow ?? daylight ?? (elev > midSun && (!hasBlind || pos >= midBlind))
        let white = whiteNow ?? whiteLights ?? false
        daylight = day; whiteLights = white
        return !(day || white)
    }
}

/// "lights 80% white" / "lights 40% warm": the colour matters to how bright the room feels, so show it.
public func lightsNote(lights: Bool, bri: Double, sat: Double, tuning t: Tuning = Tuning()) -> String {
    guard lights else { return "" }
    guard bri > 0 else { return " · lights on" }
    let tone = sat <= t.whiteSaturationMax ? " white" : sat > t.warmSaturationMin ? " warm" : ""
    return " · lights \(Int((HABounds.brightness(bri) / 2.55).rounded()))%\(tone)"
}

/// Whether a DDC monitor reports its brightness. Some monitors accept DDC writes but never answer
/// reads; they stay usable as "write-only", with the slider as the only record of their level.
public enum ReadState: Equatable {
    case unknown     // no successful read yet since it was detected
    case readable    // has answered a read (a later failure means it is showing another computer)
    case writeOnly   // never answered a read, but accepted a write the user made here
    case silent      // never answered a read and refused a write: not controllable from here

    /// After a read attempt.
    public func afterRead(ok: Bool) -> ReadState {
        ok ? .readable : self
    }
    /// After a write the user made (slider or keys). Only a user action can turn an unreadable monitor
    /// into a write-only one: it proves the monitor is showing this computer, so automatic writes
    /// that follow can't fight another machine on the same monitor.
    public func afterUserWrite(ok: Bool) -> ReadState {
        switch self {
        case .unknown, .silent: return ok ? .writeOnly : .silent
        case .readable, .writeOnly: return self
        }
    }
    /// The level automatic mode should treat as current: the reading, or for a write-only monitor
    /// the slider (what was last sent). nil = leave this monitor alone this tick.
    public func current(reading: Int?, slider: Int) -> Int? {
        if let r = reading { return r }
        return self == .writeOnly ? slider : nil
    }
    /// Whether the slider and keys may act on it.
    public var usable: Bool { self != .silent }

    /// The level the monitor last took, after a write of `sent` (from the slider, keys or automatic mode).
    public static func appliedAfter(ok: Bool, sent: Int, applied: Int?) -> Int? { ok ? sent : applied }
    /// Where the slider goes after a write the user made was refused. A write-only monitor has no reading to
    /// correct the slider, which is its only record of the level: it goes back to the level the monitor last
    /// took (`applied`). nil: leave the slider (a readable monitor's next reading corrects it; one that never
    /// took a write becomes silent and its row says so).
    public func revertAfterUserWrite(ok: Bool, applied: Int?) -> Int? {
        !ok && afterUserWrite(ok: ok) == .writeOnly ? applied : nil
    }
}

/// "Sync monitors": every external monitor keeps the offset it had when sync was switched on, so
/// moving one moves the others by the same amount. Offsets are relative to a shared base level;
/// any monitor in the group can set the base, so the group survives one monitor being unplugged.
public struct SyncOffsets: Equatable, Codable {
    public var offsets: [String: Int]
    /// Monitors taken out of the group by hand; they are not adopted again until they rejoin.
    public var excluded: Set<String> = []
    public init(offsets: [String: Int] = [:]) { self.offsets = offsets }
    enum CodingKeys: String, CodingKey { case offsets, excluded }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        offsets = try c.decode([String: Int].self, forKey: .offsets)
        excluded = try c.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? []   // saved before groups existed
    }

    public func isMember(_ key: String) -> Bool { offsets[key] != nil }

    /// Takes a monitor out of the group. The offsets are measured from a virtual base, not from one
    /// monitor, so the others keep theirs and nothing moves.
    public mutating func leave(_ key: String) { offsets[key] = nil; excluded.insert(key) }

    /// Puts a monitor back at its current offset from the group (`levels` are the connected monitors').
    public mutating func join(_ key: String, levels: [(key: String, level: Int)]) {
        excluded.remove(key)
        adopt(levels)
    }

    /// A member moved on its own (its monitor's buttons, or Home Assistant): it keeps the new level as its
    /// distance from the group, instead of being pulled back.
    public mutating func move(_ key: String, level: Int, base: Int) { if offsets[key] != nil { offsets[key] = level - base } }

    /// How many of `keys` are in the group.
    public func members(of keys: [String]) -> Int { keys.filter(isMember).count }

    /// Captures the current levels; the first monitor's level is the base (its offset is 0).
    public init(levels: [(key: String, level: Int)]) {
        offsets = [:]
        guard let first = levels.first else { return }
        for l in levels { offsets[l.key] = l.level - first.level }
    }

    /// The base level implied by one monitor being at `level`.
    public func base(key: String, level: Int) -> Int? { offsets[key].map { level - $0 } }

    /// Where a monitor goes for a base level, clamped to 0...100. The stored offset is not changed
    /// by clamping, so the monitors line up again once the base moves back.
    public func level(key: String, base: Int) -> Int? { offsets[key].map { min(max(base + $0, 0), 100) } }

    /// Adds monitors that joined after sync was switched on, at their current offset from the group.
    /// `levels` are the connected monitors' current levels. If none of them is in the group (all the
    /// old ones are unplugged), the group starts again from these levels.
    public mutating func adopt(_ levels: [(key: String, level: Int)]) {
        let levels = levels.filter { !excluded.contains($0.key) }
        guard let ref = levels.first(where: { offsets[$0.key] != nil }), let b = base(key: ref.key, level: ref.level) else {
            let keep = excluded
            self = SyncOffsets(levels: levels)
            excluded = keep
            return
        }
        for l in levels where offsets[l.key] == nil { offsets[l.key] = l.level - b }
    }

    /// One monitor was moved by hand to `level`: the levels for the other monitors in `keys`.
    public func follow(key: String, level: Int, keys: [String]) -> [String: Int] {
        guard let b = base(key: key, level: level) else { return [:] }
        var r: [String: Int] = [:]
        for k in keys where k != key { if let v = self.level(key: k, base: b) { r[k] = v } }
        return r
    }

    /// Automatic mode: the first connected monitor's target drives the group. Returns the target for
    /// each monitor in `keys` (the leader keeps its own target).
    public func targets(leader: String, leaderTarget: Int, keys: [String]) -> [String: Int] {
        guard let b = base(key: leader, level: leaderTarget) else { return [:] }
        var r: [String: Int] = [leader: leaderTarget]
        for k in keys where k != leader { if let v = level(key: k, base: b) { r[k] = v } }
        return r
    }
}

/// Hand-set state kept across restarts, so quitting or rebooting does not jump every monitor back to
/// the automatic target. Saved per monitor (keyed by its display identity) with the time it was saved;
/// an entry older than `maxAge` is forgotten, since the target has moved on by then anyway.
public struct SavedHolds: Equatable, Codable {
    public struct Entry: Equatable, Codable {
        public var lastSet: Int?
        public var lastTarget: Int?
        public var offset: Int?
        public var offsetSun: Double?
        public var offsetAt: Double?
        public var saved: Double     // Unix seconds
        public init(lastSet: Int?, lastTarget: Int?, offset: Int? = nil, offsetSun: Double? = nil, offsetAt: Double? = nil, saved: Double) {
            self.lastSet = lastSet; self.lastTarget = lastTarget; self.offset = offset; self.offsetSun = offsetSun
            self.offsetAt = offsetAt; self.saved = saved
        }
    }
    public static let maxAge: Double = 12 * 3600
    public var entries: [String: Entry]
    public init(entries: [String: Entry] = [:]) { self.entries = entries }

    /// Records a monitor's state; one with nothing to remember is removed. A state equal to the stored one
    /// (offset, when it was set and in which sun included) is not stored again, so the time means "last
    /// decided", not "last tick". Returns whether anything changed.
    @discardableResult
    public mutating func record(key: String, state: HoldState, now: Double) -> Bool {
        if state.lastSet == nil && state.lastTarget == nil { return entries.removeValue(forKey: key) != nil }
        if let e = entries[key], e.lastSet == state.lastSet, e.lastTarget == state.lastTarget, e.offset == state.offset,
           e.offsetSun == state.offsetSun, e.offsetAt == state.offsetAt { return false }
        entries[key] = Entry(lastSet: state.lastSet, lastTarget: state.lastTarget, offset: state.offset, offsetSun: state.offsetSun, offsetAt: state.offsetAt, saved: now)
        return true
    }
    /// The state to start a monitor with after a restart, or nil when there is none or it is too old.
    public func restore(key: String, now: Double, maxAge: Double = Self.maxAge) -> HoldState? {
        guard let e = entries[key], now - e.saved <= maxAge, now >= e.saved else { return nil }
        return HoldState(lastSet: e.lastSet, lastTarget: e.lastTarget, offset: e.offset, offsetSun: e.offsetSun,
                         offsetAt: e.offsetAt ?? (e.offset != nil ? e.saved : nil))   // saved before offsets had a time
    }
}

/// Home Assistant errors. A connection that fails right after launch, wake or docking (macOS checks the
/// local-network permission, or the network is still switching) usually works a few seconds later, so
/// it is retried quickly and only shown once Home Assistant has been unreachable for a while. A
/// rejected or missing token will not fix itself and shows at once. A gateway answer (502, 503, 504:
/// Home Assistant restarting behind a proxy) counts as a failed connection; any other status
/// (403, 404, 500...) is an answer that will not fix itself and shows at once.
public enum HAErrorRule {
    /// Whether an HTTP status is a brief outage rather than an answer to act on.
    public static func transient(status: Int) -> Bool { status == 502 || status == 503 || status == 504 }
    /// A redirect is never followed: the token must not leave for an address nobody approved, so a 3xx fails the call.
    public static func isRedirect(status: Int) -> Bool { status >= 300 && status < 400 }
    /// The cause for the log: a redirect says so, since "HTTP 302" alone reads like a Home Assistant fault.
    public static func statusCause(_ status: Int) -> String { isRedirect(status: status) ? "HTTP \(status) (redirect refused)" : "HTTP \(status)" }
    public static let retryDelays: [Double] = [2, 5]
    public static let showAfter: Double = 60
    /// Whether the panel should show the error: `downSince` is when the current outage started.
    public static func shouldShow(transient: Bool, downSince: Double?, now: Double) -> Bool {
        if !transient { return true }
        guard let since = downSince else { return false }
        return now - since >= showAfter
    }

    /// While Home Assistant stays down, a reminder in the log this often (seconds).
    public static let logEvery: Double = 600
    /// Whether a failing tick writes to the log: the first failure of an outage, a different error,
    /// then one reminder every `logEvery`. Not three lines every tick for as long as it lasts.
    public static func shouldLog(message: String, lastMessage: String?, lastLogged: Double?, now: Double) -> Bool {
        guard let at = lastLogged, message == lastMessage else { return true }
        return now - at >= logEvery
    }
}

/// The name shown for a monitor: macOS and Windows sometimes report an empty one (a display that is
/// still waking up, or one behind an adapter). Never an empty label in the panel or the log.
public enum DisplayName {
    public static func label(_ name: String, index: Int) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Display \(index + 1)" : n
    }
}

/// A fixed contrast per monitor (config `contrast`, DDC/CI VCP 0x12). It is written once at start and
/// again after a display change, wake or config reload; never on the regular tick and never automated.
/// Only over DDC: with HDR on (macOS's own brightness control) monitors usually ignore it.
public enum ContrastRule {
    /// The value to write now, or nil: not configured, not a DDC monitor, or already written since the
    /// last display change. Out-of-range values are clamped to 0…100, like the brightness levels.
    public static func toWrite(configured: Double?, ddc: Bool, written: Int?) -> Int? {
        guard let c = configured, c.isFinite, ddc else { return nil }
        let v = Int(min(100, max(0, c)).rounded())
        return v == written ? nil : v
    }
    /// The Settings window's contrast box: empty = not set (nil), else a whole number 0–100 (a decimal comma
    /// is fine, halves round up). `ok` is false for anything else, so the window can say what is wrong.
    public static func parseField(_ text: String) -> (ok: Bool, value: Int?) {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty { return (true, nil) }
        guard let v = Double(t), v.isFinite, (0...100).contains(v) else { return (false, nil) }
        return (true, Int(v.rounded()))
    }
    /// The same box when the file may hold a decimal: text equal to what the window loaded (`original`) means
    /// "not edited", so the file keeps its value (`keep`); only an edited box is parsed and rounded.
    public static func parseField(_ text: String, unchangedFrom original: String) -> (ok: Bool, value: Int?, keep: Bool) {
        if text == original { return (true, nil, true) }
        let r = parseField(text)
        return (r.ok, r.value, false)
    }
}

/// Color profile and DDC color preset per display, optionally one choice for light mode and another for dark.
/// Changing either is the user's choice, so Daylit writes only when its rule says so (`decide`) and never
/// fights a change made by hand:
///  - A choice is written once per "period": the whole run for a fixed choice, or one stretch of light (or dark)
///    mode when the choice follows the appearance. Inside a period a display that differs from the choice was
///    changed by hand (or by the monitor's own menu) and stays as it is: a wake, a display change or a config
///    reload never writes it again. The next switch of the appearance writes the new period's choice, as asked.
///  - Changing the choice itself (Settings, or the file) is a new target, so it is written once.
///  - A write the display refused is not recorded, so it is tried again at the next display change, wake or reload.
public enum ColorRule {
    public struct Choice: Equatable {
        public var profile: String?, preset: Int?
        public init(profile: String? = nil, preset: Int? = nil) { self.profile = profile; self.preset = preset }
    }
    /// What Daylit last settled for one property of one display: the period and the target.
    public struct Seen: Equatable {
        public var period: Bool?, target: String?
        public init(period: Bool? = nil, target: String? = nil) { self.period = period; self.target = target }
    }
    public enum Action: String { case skip, record, write }

    /// The choice that applies now. Without `byAppearance` the light values are the one choice. A missing
    /// value means "leave it as it is", also for dark mode: it does not fall back to the light one.
    public static func choice(profile: String?, preset: Int?, darkProfile: String?, darkPreset: Int?,
                              byAppearance: Bool, dark: Bool) -> Choice {
        let useDark = byAppearance && dark
        return Choice(profile: clean(useDark ? darkProfile : profile), preset: useDark ? darkPreset : preset)
    }
    /// Which stretch of time a choice belongs to: always the same for a fixed choice, else light or dark.
    public static func period(byAppearance: Bool, dark: Bool) -> Bool { byAppearance && dark }

    /// A profile name with spaces trimmed; empty means none.
    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
    /// Names (profile) or numbers (preset, as text) are the same when they only differ in case or spaces.
    public static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a = clean(a), let b = clean(b) else { return clean(a) == nil && clean(b) == nil }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }
    /// True when the target has not been settled yet for this period: nothing to look at otherwise, so the
    /// display need not even be read.
    public static func isFresh(target: String?, seen: Seen, period: Bool) -> Bool {
        guard clean(target) != nil else { return false }
        return seen.period != period || !same(seen.target, target)
    }
    /// What to do about one property: `write` it, `record` that it is already right (so a later change by hand is
    /// held), or `skip`. `current` nil (unreadable) counts as different.
    public static func decide(target: String?, current: String?, seen: Seen, period: Bool) -> Action {
        guard isFresh(target: target, seen: seen, period: period) else { return .skip }
        return clean(current) != nil && same(current, target) ? .record : .write
    }

    /// Clearing a profile choice puts back what was there before Daylit's first write, but only while the display still has
    /// the profile Daylit set: a different one was picked by hand since, and stays.
    public static func shouldRestore(lastWritten: String?, current: String?) -> Bool {
        clean(lastWritten) != nil && clean(current) != nil && same(lastWritten, current)
    }
    /// What to do with a recovery record when it is time to put the original back (Quit, a cleared choice, the next launch):
    /// `restore` while the display still has the profile Daylit set; `drop` when it has another one (the user's own change
    /// wins: Daylit does not fight it and forgets the record); `keep` when the display cannot be read right now (absent,
    /// HDR without a picker, the OS did not answer): the record stays and it is tried again later.
    public enum RestoreStep: Equatable { case restore, drop, keep }
    public static func restoreStep(lastWritten: String?, current: String?, readable: Bool) -> RestoreStep {
        guard readable else { return .keep }
        return shouldRestore(lastWritten: lastWritten, current: current) ? .restore : .drop
    }
    /// A put-back counts only when reading the display again shows the original (none = none). A write the OS acknowledged
    /// is not enough: the record is deleted only after this holds.
    public static func restoredAs(wanted: String?, readBack: String?) -> Bool { same(wanted, readBack) }
    /// The whole profile choice is "Don't change": no profile, and, when it follows the appearance, no dark profile either.
    /// A dark profile in the file is ignored while the switch is off.
    public static func profileCleared(profile: String?, darkProfile: String?, byAppearance: Bool) -> Bool {
        clean(profile) == nil && (!byAppearance || clean(darkProfile) == nil)
    }

    /// Entering a new stretch of light or dark mode starts it afresh even when nothing can be written yet (an idle PC leaves a
    /// DDC preset for later): what was settled in the stretch before no longer counts as settled in this one.
    public static func enteredStretch(seen: Seen, period: Bool) -> Seen {
        seen.period == period ? seen : Seen(period: period, target: nil)
    }

    /// A DDC color preset (VCP 0x14) value is one byte.
    public static func validPreset(_ v: Int) -> Bool { (0...255).contains(v) }

    /// The values a monitor lists for color preset (VCP 0x14) in its capabilities string, in its order, like
    /// `(prot(monitor)vcp(02 10 14(01 05 0B) 16)mccs_ver(2.2))` gives [1, 5, 11]. nil when the string cannot be read; an empty
    /// list when it reads fine but lists no preset values (so nothing may be sent). It is the parser of the input feature
    /// (`InputRule.capabilities`, VCP 0x60) asked for feature 0x14: one parser for every feature.
    public static func presets(fromCapabilities text: String) -> [Int]? { InputRule.capabilities(text, feature: 0x14) }

    /// The preset to send: `value` only when the monitor was seen to list it. No list (not read, or it failed), an
    /// empty one, or a value outside it (256, 0, a typo in the config) sends nothing.
    public static func presetToSend(_ value: Int?, listed: [Int]?) -> Int? {
        guard let v = value, validPreset(v), let listed, listed.contains(v) else { return nil }
        return v
    }

    /// After a pass with no target for this property, the record of the previous stretch is forgotten, so coming back to a
    /// stretch with a target settles it again (a dark mode with "Don't change" must not leave light mode's record behind).
    public static func settledAfterEmpty(target: String?, seen: Seen, period: Bool) -> Seen {
        guard clean(target) == nil else { return seen }
        return seen.period == period && seen.target == nil ? seen : Seen(period: period, target: nil)
    }

    /// The MCCS names for color preset values; anything else is shown by its number.
    public static func presetName(_ v: Int) -> String {
        let named: [Int: String] = [1: "sRGB", 2: "Native", 3: "4000 K", 4: "5000 K", 5: "6500 K", 6: "7500 K", 7: "8200 K",
                                    8: "9300 K", 9: "10000 K", 10: "11500 K", 11: "User 1", 12: "User 2", 13: "User 3"]
        return named[v] ?? "Preset \(v)"
    }
    /// An ICC profile header (the first 40 bytes are enough) of an RGB display profile: class `mntr`, color space `RGB `,
    /// signature `acsp`. Printer, scanner, gray and other profiles are not offered for a display.
    public static func isDisplayProfile(header: [UInt8]) -> Bool {
        header.count >= 40 && Array(header[36..<40]) == Array("acsp".utf8) && Array(header[12..<16]) == Array("mntr".utf8)
            && Array(header[16..<20]) == Array("RGB ".utf8)
    }
}

/// The OS side of putting a profile back, so the order of steps can be tested with a fake.
public protocol ColorProfileAccess {
    /// The display's profile now, comparable by name; `readable` is false when the OS did not answer.
    func current() -> (readable: Bool, name: String?)
    /// Makes `name` the display's profile (nil: the display's own); true when the OS took it.
    func put(_ name: String?) -> Bool
}

/// Putting back the profile Daylit changed. `done` means the record may be deleted: nothing to put back (the user changed
/// it themselves) or the original is in place and was read back. Anything else keeps the record.
public enum ColorRestore {
    public enum Result: Equatable { case done, retryLater, failed(String) }
    /// `last` and `confirmed` are the profiles Daylit has confirmed on this display (light and dark mode alternate): each reads as
    /// Daylit's. `pending` is a write not seen to show yet: while the display shows anything but that value (the original, or an
    /// earlier confirmed one) nothing is decided, the record stays and a later read settles it. A user who later picks exactly the
    /// value Daylit asked for is treated as Daylit's: the two cannot be told apart.
    public static func profile(last: String?, confirmed: [String] = [], pending: String? = nil, before: String?, access: some ColorProfileAccess) -> Result {
        let now = access.current()
        if now.readable, let pending, !ColorRule.same(now.name, pending) { return .retryLater }
        let ours = [last, pending].compactMap { $0 } + confirmed
        let step: ColorRule.RestoreStep = !now.readable ? .keep : ours.contains(where: { ColorRule.shouldRestore(lastWritten: $0, current: now.name) }) ? .restore : .drop
        switch step {
        case .keep: return .retryLater
        case .drop: return .done
        case .restore:
            guard access.put(before) else { return .failed("the system refused it") }
            let back = access.current()
            guard back.readable else { return .retryLater }
            return ColorRule.restoredAs(wanted: before, readBack: back.name) ? .done : .failed("the display did not show the original profile afterwards")
        }
    }
}

/// Dimming below the monitor's own lowest level (config `dimBelow`, 0–90, default 0 = off). One scale per
/// monitor, 0–100 as the slider and the automatic levels already use it, that continues below hardware 0:
/// the scale covers `dimBelow` extra points of software dimming, then the 100 points of hardware level.
///   extended level L = -dimBelow + scale * (100 + dimBelow) / 100       (L runs from -dimBelow to 100)
///   hardware level   = max(0, L), rounded;   picture factor = 1 + min(0, L) / 100  (1 = untouched)
/// So dimBelow 60 lets the picture fall to 40 % of the light the monitor has at hardware 0. The factor is only
/// below 1 while the hardware sits at 0. With dimBelow 0 the scale is the hardware level, as before.
/// Whole levels survive the round trip scale → hardware/factor → scale: a scale step is at least one hardware step.
public enum DimBelow {
    /// The largest `dimBelow`: the picture is never dimmed to black.
    public static let maxDim: Double = 90
    /// The configured value as used: unset, not a number or below 0 is off; above the maximum is the maximum.
    public static func effective(_ configured: Double?) -> Double {
        guard let c = configured, c.isFinite, c > 0 else { return 0 }
        return min(c, maxDim)
    }
    static func round4(_ x: Double) -> Double { (x * 10000).rounded(.toNearestOrAwayFromZero) / 10000 }
    /// The Settings window's box: empty = not set (nil), else a whole number 0–90 (a decimal comma is fine, halves
    /// round up). `ok` is false for anything else. Text equal to what the window loaded (`original`) means "not
    /// edited": the file keeps its value (`keep`).
    public static func parseField(_ text: String) -> (ok: Bool, value: Int?) {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if t.isEmpty { return (true, nil) }
        guard let v = Double(t), v.isFinite, (0...maxDim).contains(v) else { return (false, nil) }
        return (true, Int(v.rounded(.toNearestOrAwayFromZero)))
    }
    public static func parseField(_ text: String, unchangedFrom original: String) -> (ok: Bool, value: Int?, keep: Bool) {
        if text == original { return (true, nil, true) }
        let r = parseField(text)
        return (r.ok, r.value, false)
    }
    /// What to set for a scale position: the hardware level and the factor to multiply the picture by.
    public static func split(scale: Double, dimBelow: Double) -> (hardware: Int, factor: Double) {
        let d = effective(dimBelow)
        let s = scale.isFinite ? min(100, max(0, scale)) : 0
        if d == 0 { return (Int(s.rounded(.toNearestOrAwayFromZero)), 1) }
        let l = -d + s * (100 + d) / 100
        if l >= 0 { return (Int(l.rounded(.toNearestOrAwayFromZero)), 1) }
        return (0, round4(1 + l / 100))
    }
    /// The scale position for what the monitor shows: its hardware level and the factor in force (1 = none).
    /// A hardware level above 0 ignores the factor.
    public static func scale(hardware: Int, factor: Double, dimBelow: Double) -> Int {
        let d = effective(dimBelow)
        if d == 0 { return min(100, max(0, hardware)) }
        let l = hardware > 0 ? Double(hardware) : (factor.isFinite ? min(0, 100 * min(1, factor) - 100) : 0)
        let s = (l + d) * 100 / (100 + d)
        return Int(min(100, max(0, s)).rounded(.toNearestOrAwayFromZero))
    }
    /// Windows refuses a ramp that darkens the picture by much more than half (unless the GdiIcmGammaRange policy
    /// is set): the next `dimBelow` to try after a refused write. Above 50 → 50, then 5 less each time, down to 0 (off).
    public static func nextAfterRefusal(_ dimBelow: Double) -> Double {
        let d = effective(dimBelow)
        return d > 50 ? 50 : max(0, d - 5)
    }
}

/// Software brightness for a monitor with no hardware control (config `softwareDim`, on a monitor Daylit cannot
/// change any other way, with HDR off). The whole 0–100 scale is the light of the picture:
///   light  = 1 - (100 - scale) * depth / 10000        (100 = the full picture, 0 = `depth` percent less light)
///   factor = light ^ (1 / 2.2)                         (what the colour table is multiplied by)
/// The table holds encoded values and a display's light is about the signal to the power 2.2, so the table is scaled by
/// the 2.2th root of the light: half the light is a table at 0.73, not 0.5. `depth` is `maxDepth` (90): the picture
/// never goes below 10 % of its light, so it is never black. Windows may refuse a ramp that dark; it then uses less
/// depth (SoftDim.nextAfterRefusal). Whole positions survive the round trip scale → factor → scale.
public enum SoftDim {
    /// The deepest dimming: 10 % of the light is left at scale 0.
    public static let maxDepth: Double = DimBelow.maxDim
    /// How a display turns a signal into light.
    public static let gamma: Double = 2.2
    static func depthOf(_ depth: Double) -> Double { depth.isFinite ? min(maxDepth, max(0, depth)) : 0 }
    static func round6(_ x: Double) -> Double { (x * 1_000_000).rounded(.toNearestOrAwayFromZero) / 1_000_000 }
    /// The table factor for a scale position (1 = untouched).
    public static func factor(scale: Double, depth: Double) -> Double {
        let d = depthOf(depth)
        let s = scale.isFinite ? min(100, max(0, scale)) : 0
        let light = 1 - (100 - s) * d / 10000
        return round6(pow(light, 1 / gamma))
    }
    /// The scale position for the table factor in force (1 = none).
    public static func scale(factor: Double, depth: Double) -> Int {
        let d = depthOf(depth)
        if d == 0 || !factor.isFinite { return 100 }
        let light = pow(min(1, max(0, factor)), gamma)
        let s = 100 - (1 - light) * 10000 / d
        return Int(min(100, max(0, s)).rounded(.toNearestOrAwayFromZero))
    }
    /// Windows refuses a ramp whose values fall below about half (unless GdiIcmGammaRange is set), which here is about 22 %
    /// of the light, a depth of 78: the next depth to try after a refused ramp. Above 78 → 78, then 5 less each time, down to 0.
    public static func nextAfterRefusal(_ depth: Double) -> Double {
        let d = depthOf(depth)
        return d > 78 ? 78 : max(0, d - 5)
    }
    /// Reads in a row that must fail before a monitor counts as having no hardware control: one missed read is a blip.
    public static let readsToGiveUp = 3
    /// Whether a DDC monitor has no hardware control to speak of, so software brightness may take over: its reads have
    /// failed `readsToGiveUp` times in a row, it never answered one (a monitor that did and now stays quiet is showing
    /// another computer), and, if it is write-only, its writes have started failing too.
    /// Once decided it stays decided (`latched`) until a config reload or a DDC read that works: a software write that
    /// succeeds must not undo it, or a write-only monitor would flap between the two controls.
    public static func noHardware(failedReads: Int, readable: Bool, writeOnly: Bool, writeFailing: Bool, latched: Bool) -> Bool {
        latched || (failedReads >= readsToGiveUp && !readable && (!writeOnly || writeFailing))
    }
    /// After a restart the picture is at full light but the saved hand-set state remembers the level Daylit last set:
    /// the level to put back at start (nil: nothing to put back), so the first reading is not taken as a change by hand.
    public static func startLevel(lastSet: Int?) -> Int? {
        guard let l = lastSet, l < 100 else { return nil }
        return max(0, l)
    }
}

/// Keyboard shortcuts that would fight over the same keys.
public enum ShortcutRule {
    /// Indices of the first two combinations with the same key and modifiers, or nil.
    public static func clash(_ combos: [(key: UInt32, mods: UInt32)]) -> (first: Int, second: Int)? {
        for i in combos.indices {
            for j in combos.indices where j > i && combos[i].key == combos[j].key && combos[i].mods == combos[j].mods { return (i, j) }
        }
        return nil
    }
}

/// Which key was pressed while a shortcut box records: the ones with a job of their own, a modifier alone, or anything else.
public enum ShortcutKeyKind: Sendable { case escape, tab, modifier, other }

/// What a key press does while a shortcut box records (windows/Rules.cs is the twin; tests/parity/shortcuts.json holds the shared cases).
public enum ShortcutKeyAction: String, Sendable { case record, cancel, moveFocus, ignore, rejectShift, rejectNoModifier }

public enum ShortcutRecording {
    /// The text shown for a recorded key: a symbol for the keys that have no printable character (so a screen reader never reads a
    /// control character), otherwise the key's character in capitals. `code` is the virtual key code.
    public static func keyName(code: Int, characters: String?) -> String {
        let names: [Int: String] = [126: "↑", 125: "↓", 123: "←", 124: "→", 116: "⇞", 121: "⇟", 115: "↖", 119: "↘", 48: "⇥", 53: "⎋"]
        if let n = names[code] { return n }
        let c = (characters ?? "").uppercased()
        return c.isEmpty || c.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) ? "?" : c
    }

    /// Escape alone cancels (the old shortcut stays, no error); Tab and Shift+Tab leave the field; a modifier alone waits for the key;
    /// Shift is refused (it is added by the app for fine steps); a combination needs Ctrl or the platform key (Command / Windows), and Alt
    /// too where it does not type characters (`altCounts`: Windows yes, macOS Option no). Escape or Tab with Ctrl, Alt or the platform key
    /// is a combination like any other.
    public static func classify(_ key: ShortcutKeyKind, ctrl: Bool, alt: Bool, shift: Bool, meta: Bool, altCounts: Bool) -> ShortcutKeyAction {
        if key == .modifier { return .ignore }
        let held = ctrl || alt || meta
        if key == .tab && !held { return .moveFocus }
        if key == .escape && !held && !shift { return .cancel }
        if shift { return .rejectShift }
        if !(ctrl || meta || (altCounts && alt)) { return .rejectNoModifier }
        return .record
    }
}

/// The shortcuts that cannot be changed, listed once for the Keyboard Shortcuts pane of Settings and the menus (windows/Rules.cs is the
/// twin; tests/parity/shortcuts.json holds the shared cases). Both apps take the key's letter from here, so a window row and the
/// key that really fires cannot drift. The modifiers are the platform's own (⌃⌥⌘ on macOS, Ctrl+Alt on Windows).
public enum FixedShortcut: String, CaseIterable, Sendable {
    case sleep, turnOff, switchInput, volumeUp, volumeDown, usb

    /// The key shown after the modifiers.
    public var key: String {
        switch self {
        case .sleep: return "S"
        case .turnOff: return "O"
        case .switchInput: return "I"
        case .volumeUp: return "→"
        case .volumeDown: return "←"
        case .usb: return "U"
        }
    }
}

/// One line of the window's "Fixed shortcuts" list.
public struct ShortcutRow: Equatable, Sendable {
    public let shortcut: FixedShortcut
    public let title: String
    /// What the key acts on, in a few words.
    public let detail: String
    /// False: shown greyed, with `note` saying what to set up.
    public let available: Bool
    public let note: String?
}

public enum ShortcutList {
    public static let inputNote = "Set up input switching to use this"
    public static let volumeNote = "No monitor reports a volume to use this on"

    /// The fixed rows in the window's order. `inputSwitching`: some monitor has an input it may be sent to (`inputs` and
    /// `switchTo` in its config). `usbName`: the configured name of the USB switch, nil when there is none; only macOS has one,
    /// so Windows always passes nil and the row is left out.
    /// `volume`: some monitor reports a volume.
    static let volumeDetail = "The screen with the active window if it has a volume, else the first that does"
    /// `turnOffName`: the screen the Turn Off key is set to act on (config `turnOffTarget`), nil for the screen with the active window.
    public static func rows(inputSwitching: Bool, volume: Bool, usbName: String?, turnOffName: String? = nil) -> [ShortcutRow] {
        var r: [ShortcutRow] = [
            ShortcutRow(shortcut: .sleep, title: "Sleep screens", detail: "Every screen; move the mouse or press a key to wake them", available: true, note: nil),
            ShortcutRow(shortcut: .turnOff, title: "Turn off (keep USB)", detail: turnOffDetail(turnOffName), available: true, note: nil),
            ShortcutRow(shortcut: .switchInput, title: "Switch input", detail: "Sends a screen to its switchTo input: the one with the active window if it has one, else the first that does", available: inputSwitching, note: inputSwitching ? nil : inputNote),
            ShortcutRow(shortcut: .volumeUp, title: "Volume up", detail: volumeDetail, available: volume, note: volume ? nil : volumeNote),
            ShortcutRow(shortcut: .volumeDown, title: "Volume down", detail: volumeDetail, available: volume, note: volume ? nil : volumeNote),
        ]
        if let usbName { r.append(ShortcutRow(shortcut: .usb, title: "Turn \(usbName) off or on", detail: "USB Power", available: true, note: nil)) }
        return r
    }

    /// What the Turn Off row says the key acts on.
    public static func turnOffDetail(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "The screen with the active window; again to bring screens back" }
        return "\(name); again to bring it back"
    }

    /// What the Turn Off key does, given where `turnOffTarget` points (see TurnOffTarget). `targetShown`: index (into the caller's
    /// monitor list) of the connected screen the target names; `targetHeld`: index into the screens Daylit holds off of the one
    /// it names. A screen chosen as the target is toggled on its own, whatever else is held off. Without a target, or when the
    /// target is neither connected nor held off, the key does what it always did: with a screen held off it brings every one back,
    /// otherwise it turns off the screen with the active window.
    public enum KeyAction: Equatable, Sendable { case restoreAll, restore(Int), turnOff(Int), byFocus }
    public static func keyAction(heldOff: Int, targetShown: Int?, targetHeld: Int?) -> KeyAction {
        if let h = targetHeld { return .restore(h) }
        if let t = targetShown { return .turnOff(t) }
        return heldOff > 0 ? .restoreAll : .byFocus
    }

    /// What the hot key `turnOff` does now, so a menu item says it only where the key really acts on that item: with a screen
    /// held off it brings every one back (a "Turn On" item is the match only when exactly one is off); otherwise it turns off
    /// the screen with the active window. Where the window cannot be told (macOS also falls back to the only screen that shows
    /// a picture, Windows does not) no item is said to match: a missing label is better than a wrong one. With a chosen target
    /// (`keyAction`) the key acts on that screen only.
    public enum PowerTarget: Equatable, Sendable { case none, restore(Int), screen(Int) }
    /// `candidates`: indices (into the caller's monitor list) that may be turned off; `focused`: the index of the one with the
    /// active window, if it is one of them; `heldOff`: how many screens Daylit holds off. `targetShown` / `targetHeld`: see keyAction.
    public static func powerTarget(heldOff: Int, candidates: [Int], focused: Int?, targetShown: Int? = nil, targetHeld: Int? = nil) -> PowerTarget {
        switch keyAction(heldOff: heldOff, targetShown: targetShown, targetHeld: targetHeld) {
        case .restore(let i): return .restore(i)
        case .turnOff(let t): return candidates.contains(t) ? .screen(t) : .none
        case .restoreAll: return heldOff == 1 ? .restore(0) : .none
        case .byFocus:
            if let f = focused, candidates.contains(f) { return .screen(f) }
            return .none
        }
    }
}

/// `turnOffTarget` in config.json: the screen the Turn Off shortcut (⌃⌥⌘O / Ctrl+Alt+O) acts on, written as a monitor's `match`
/// (its config entry's, or its name when it has none), so it survives a rename of the label. Missing or empty: the screen with
/// the active window.
public enum TurnOffTarget {
    /// Which of `names` (the screens' names, in the caller's order) the target names: the first screen whose config entry the
    /// target is, by the same longest-match rule as MonitorMatch (`others`: the other entries' matches, so "Dell" does not take
    /// the screen that has its own "AW3821DW" entry). `label`: the target entry's label, which a screen turned off under that
    /// label (Windows records it) also answers to, unless another entry wins that screen. Nil when there is no target or no screen it names.
    public static func index(target: String?, label: String? = nil, others: [String] = [], names: [String]) -> Int? {
        guard let t = target?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        let l = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matches = [t] + others.filter { MonitorMatch.fold($0) != MonitorMatch.fold(t) }
        // The label answers only for a screen no other entry wins: the entry that wins a screen in the matcher owns its label.
        return names.firstIndex { n in
            let b = MonitorMatch.best(name: n, matches: matches)
            return b == 0 || (b == nil && !l.isEmpty && MonitorMatch.fold(n) == MonitorMatch.fold(l))
        }
    }

    /// What the picker stores for a screen: its config entry's `match`, else its own name.
    public static func value(match: String?, name: String) -> String {
        let m = match?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return m.isEmpty ? name : m
    }
}

/// How the panel's sliders and the on-screen indicator move when a level changes from outside the slider (keys,
/// hotkeys, automatic): the same times and the same curve on both apps (tests/parity/motion.json), so the Windows
/// glide cannot drift from the Mac one. The platforms only draw it; hardware writes are never animated.
public enum Motion {
    /// The bar and the panel slider glide to a new level in this long; a new level mid-way retargets from where it is.
    public static let glideSeconds = 0.18
    /// The indicator fades in this long (not when it is already showing), stays this long after the last press, then fades out.
    public static let fadeInSeconds = 0.15
    public static let holdSeconds = 1.2
    public static let fadeOutSeconds = 0.3
    /// The one curve for every glide and fade: a cubic Bézier from (0,0) to (1,1) with these control points
    /// (CSS ease-out), as a decelerating movement.
    public static let curve: (x1: Double, y1: Double, x2: Double, y2: Double) = (0, 0, 0.58, 1)

    /// The share of the way travelled after `t` (0…1) of the time: 0 at the start, 1 at the end, fast at first.
    public static func ease(_ t: Double) -> Double {
        guard t.isFinite else { return 1 }
        let t = min(1, max(0, t))
        func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s
        }
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {   // x grows with s, so halve until x(s) = t
            let mid = (lo + hi) / 2
            if bezier(mid, curve.x1, curve.x2) < t { lo = mid } else { hi = mid }
        }
        return bezier((lo + hi) / 2, curve.y1, curve.y2)
    }

    /// Whether a change from `from` to `to` is worth a glide: under one point (the hand's own change arriving rounded)
    /// the level just takes its value.
    public static func glides(from: Double, to: Double) -> Bool { abs(to - from) >= 1 }

    /// The level shown `elapsed` seconds into a glide from `from` to `to`.
    public static func shown(from: Double, to: Double, elapsed: Double) -> Double {
        from + (to - from) * ease(elapsed / glideSeconds)
    }
}

/// Sleep Screens (gear menu, `⌃⌥⌘S`): the wait before the screens sleep, the guard against a wake the user did not ask for,
/// and waking the screens when a keyboard or mouse that went away comes back. `windows/Rules.cs` (`SleepScreensRule`) is the
/// twin; tests/parity/sleep-screens.json runs the same cases on both.
public enum SleepScreensRule {
    /// Sleep Screens runs on the config in use (the last one that loaded), never on a fresh read of the file: a half-synced
    /// or broken file would otherwise turn the user's delay and wake setting into defaults. Nil: nothing loaded yet.
    public static func settings(inUse: Config?) -> (delay: Int, wakeOnDevices: Bool) {
        let c = inUse ?? Config()
        return (c.sleepDelay, c.wakeOnDevices)
    }

    public static let defaultDelay = 5
    public static let maxDelay = 60
    /// Screens that wake this soon after being put to sleep were woken by accident (a touch or nudge right after the click).
    public static let guardWindow = 2.0
    /// A key press this long before the wake still counts as what woke the screens (the wake notice can trail the key).
    public static let keyLookback = 1.0

    /// The wait in whole seconds from `sleepScreens.delay`: 5 when missing or not a number, else clamped to 0…60.
    public static func delay(_ configured: Double?) -> Int {
        guard let d = configured, d.isFinite else { return defaultDelay }
        return Int(min(Double(maxDelay), max(0, d)).rounded(.toNearestOrAwayFromZero))
    }

    /// The line shown when turning off the last screen starts a wait for Sleep Screens (without a wait: DisplayOff.sleptInsteadText).
    public static func sleepsInsteadText(after seconds: Int) -> String {
        "That's the only screen left, so Daylit will put the screens to sleep in \(seconds) s instead; choose Sleep Screens again to cancel."
    }

    /// Whether a key press belongs to this wake: any key event since the wake, or within `keyLookback` before it. `keyAgo` is how
    /// long ago the newest key event was (nil: none on record), `sinceWake` how long ago the screens woke. A mouse move after the
    /// key does not hide it, and a key pressed after the guard decided to retry still counts when this is asked again.
    public static func keyDuringWake(keyAgo: Double?, sinceWake: Double) -> Bool {
        guard let k = keyAgo, k.isFinite, k >= 0, sinceWake.isFinite else { return false }
        return k <= max(0, sinceWake) + keyLookback
    }

    /// Put the screens back to sleep: they woke within `guardWindow` of going to sleep (`wokeAfter`, measured at the wake itself),
    /// no key press belongs to the wake (a mouse move or touch, or nothing that can be told), and this has not been done once
    /// already for this sleep. A key press is a real wake.
    public static func shouldSleepAgain(wokeAfter: Double, keyPressed: Bool, alreadyRetried: Bool) -> Bool {
        guard !alreadyRetried, !keyPressed, wokeAfter.isFinite, wokeAfter >= 0, wokeAfter <= guardWindow else { return false }
        return true
    }
}

/// Which keyboard or mouse coming back wakes the screens: only one that went away while the screens were asleep from
/// Sleep Screens, so a device that reconnects on its own at night does not. Identities are whatever the OS calls the device.
public struct DeviceWake {
    public var enabled: Bool
    public private(set) var sleeping = false
    public private(set) var armed: Set<String> = []
    /// Only a device that goes away this soon after the screens went to sleep is armed: that is someone switching their devices
    /// off as they leave. One that drops later (a Bluetooth blip at 02:00) is never armed.
    public static let armWindow = 60.0
    public init(enabled: Bool) { self.enabled = enabled }

    /// The screens were put to sleep: nothing is armed yet.
    public mutating func sleepBegan() { sleeping = true; armed = [] }
    /// The screens woke (by anything): nothing stays armed.
    public mutating func sleepEnded() { sleeping = false; armed = [] }
    /// A keyboard or mouse went away `afterSleep` seconds after the screens went to sleep. Armed only while the screens sleep, the
    /// setting is on and that was within `armWindow`.
    public mutating func removed(_ id: String, afterSleep: Double) {
        if enabled && sleeping && afterSleep.isFinite && afterSleep >= 0 && afterSleep <= Self.armWindow { armed.insert(id) }
    }
    /// A keyboard or mouse appeared. True when the screens should wake: it is one that went away during this sleep.
    public mutating func added(_ id: String) -> Bool { enabled && sleeping && armed.remove(id) != nil }
}

/// What the on-screen indicator says when a hardware action from the menu or a shortcut does not work (the same words on
/// both apps: tests/parity/action-feedback.json). One short plain sentence, then the next step. "DDC/CI" is the name monitors
/// give this switch in their own menu.
public enum ActionFeedback {
    /// The monitor did not take an input switch. `input` is the name the menu showed.
    public static func inputFailed(monitor: String, input: String) -> String {
        "\(monitor) didn't switch to \(input). Check that DDC/CI is on in the monitor's menu."
    }

    /// The monitor did not take a volume change.
    public static func volumeFailed(monitor: String) -> String {
        "\(monitor) didn't change its volume. Check that DDC/CI is on in the monitor's menu."
    }

    /// Turning a screen off (or back on) failed. `reason` is the specific sentence the check gave, when there is one: it wins.
    public static func pictureFailed(turningOn: Bool, monitor: String, reason: String?) -> String {
        if let r = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty { return r }
        return turningOn ? "\(monitor) didn't turn back on. Try again, or unplug and replug its cable."
                         : "\(monitor) didn't turn off. Try again in a moment."
    }

    /// Windows only in practice (macOS has no Duplicate mode that hides the monitor): two displays share one screen, so the
    /// monitor cannot be told apart and Daylit sends it nothing. DDC/CI is not the cause, so it is not named.
    public static func duplicateScreen(monitor: String) -> String {
        "\(monitor) is in Duplicate mode, so Daylit can't control it. Switch to Extend mode and try again."
    }

    /// The shortcut cannot tell which screen to turn off (the active window's screen is a mirrored pair, or unknown).
    public static let screenUnclear = "Daylit can't tell which screen to turn off. Click a window on a single screen and try again."

    /// A failure message may show again once the last one had time to be read: `secondsSinceLast` nil is never shown.
    public static func canTellAgain(secondsSinceLast: Double?, text: String) -> Bool {
        guard let s = secondsSinceLast else { return true }
        return s >= holdSeconds(text)
    }

    /// How long the message stays: time to read it, 3 to 8 seconds.
    public static func holdSeconds(_ text: String) -> Double { min(8, max(3, Double(text.count) * 0.06)) }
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
public enum Warmth {
    /// The strongest `warmth`: 100 is the full warm white point.
    public static let maxStrength: Double = 100
    /// The channel factors at full strength (about 3400 K against 6500 K): red is never reduced.
    public static let full: (r: Double, g: Double, b: Double) = (1.0, 0.75, 0.54)
    /// Sun elevation, in degrees, where the warming starts and where it is complete.
    public static func window(nightOnly: Bool) -> (start: Double, end: Double) { nightOnly ? (0, -12) : (4, -8) }
    /// Seconds a change from nothing to full strength takes when it is not the sun's doing (a start, a wake, a reload).
    public static let glideSeconds: Double = 120
    /// A change in degree smaller than this is not written to the table.
    public static let minChange: Double = 0.004
    static func round4(_ x: Double) -> Double { (x * 10000).rounded(.toNearestOrAwayFromZero) / 10000 }

    /// The configured strength as used: unset, not a number or 0 or less is off; above 100 is 100.
    public static func effective(_ configured: Double?) -> Double {
        guard let c = configured, c.isFinite, c > 0 else { return 0 }
        return min(c, maxStrength)
    }
    /// How far the evening has come, 0 (daylight) to 1 (fully dark), by the sun's elevation.
    public static func amount(elevation: Double, nightOnly: Bool) -> Double {
        guard elevation.isFinite else { return 0 }
        let w = window(nightOnly: nightOnly)
        let t = min(1, max(0, (w.start - elevation) / (w.start - w.end)))
        return round4(t * t * (3 - 2 * t))
    }
    /// The warming now, 0 to 1: the configured strength times how far the evening has come.
    public static func degree(strength: Double?, amount: Double) -> Double {
        round4(effective(strength) / maxStrength * min(1, max(0, amount.isFinite ? amount : 0)))
    }
    /// What each channel of the table is multiplied by at a degree (1 = untouched).
    public static func factors(degree: Double) -> (r: Double, g: Double, b: Double) {
        let d = degree.isFinite ? min(1, max(0, degree)) : 0
        return (round4(1 + (full.r - 1) * d), round4(1 + (full.g - 1) * d), round4(1 + (full.b - 1) * d))
    }
    /// One glide step from `current` toward `target` over `seconds`: never faster than `glideSeconds` for the whole range.
    public static func step(current: Double, target: Double, seconds: Double) -> Double {
        guard current.isFinite, target.isFinite else { return 0 }
        let most = max(0, seconds.isFinite ? seconds : 0) / glideSeconds
        if abs(target - current) <= most { return target }
        return round4(target > current ? current + most : current - most)
    }
    /// Whether the table needs writing: the degree moved by `minChange`, or it reached or left zero.
    public static func changed(applied: Double, next: Double) -> Bool {
        abs(next - applied) >= minChange || ((next == 0) != (applied == 0))
    }
    /// Seconds to wait after a table write was refused before trying the same write again.
    public static let retrySeconds: Double = 60
    /// Whether a refused write may be tried again: never failed, or `retrySeconds` ago.
    public static func retryDue(failedAt: Double?, now: Double) -> Bool {
        guard let t = failedAt, t.isFinite, now.isFinite else { return true }
        return now - t >= retrySeconds || now < t
    }
    /// Whether the table needs a write: the degree moved enough, or Daylit no longer holds the display's table
    /// (a wake, a display change or a refused re-apply put it back) while some warmth is wanted.
    /// `tintHeld`: a warmth is still on the display though none is wanted (a refused restore): it is written away again.
    /// `eased`: Windows took less warmth than asked (a ramp that is too dark): asked again, a minute apart.
    public static func shouldWrite(next: Double, written: Double, held: Bool, tintHeld: Bool = false, eased: Bool = false) -> Bool {
        (next > 0 && !held) || (next == 0 && tintHeld) || (next > 0 && eased) || changed(applied: written, next: next)
    }
    /// The sun's elevation for warmth: the configured location's, else Home Assistant's last real reading if it is less than
    /// an hour old. nil = no signal: the warmth stays where it is. (A substitute Home Assistant's brightness uses for a missing
    /// sun entity is not a reading: it must not be passed here.)
    public static func elevation(location: Double?, home: Double?, homeAge: Double?) -> Double? {
        if let l = location, l.isFinite { return l }
        if let h = home, h.isFinite, let a = homeAge, a.isFinite, a >= 0, a < 3600 { return h }
        return nil
    }
    /// What each channel of the display's own table is multiplied by: the dim factor and the warmth together.
    public static func tableFactors(dim: Double, degree: Double) -> (r: Double, g: Double, b: Double) {
        tableFactors(dim: dim, tint: factors(degree: degree))
    }
    /// The same for channel factors already worked out (what the colour table code holds).
    public static func tableFactors(dim: Double, tint f: (r: Double, g: Double, b: Double)) -> (r: Double, g: Double, b: Double) {
        let d = dim.isFinite ? min(1, max(0, dim)) : 1
        return (round4(d * f.r), round4(d * f.g), round4(d * f.b))
    }
}
