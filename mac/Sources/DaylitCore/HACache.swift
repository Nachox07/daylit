// What a config reload keeps of what Home Assistant last gave: the "set" helper already acted on, the
// last blind position, room lights and level row (used while Home Assistant is down). Each belongs to one
// Home Assistant (its address) and one entity; after either changes it is another helper's past. A kept
// "set" value would make the new helper's current value look like a command and move the monitor.
// windows/Rules.cs (HaCacheRule) is the twin; tests/parity/ha-cache.json holds the shared cases.
import Foundation

public enum HACacheRule {
    /// The address as compared here: trimmed, lower case, without trailing slashes; nil when empty.
    public static func address(_ url: String?) -> String? {
        guard var s = url?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// An entity id as compared here: trimmed; nil when empty.
    static func entity(_ e: String?) -> String? {
        guard let s = e?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// Whether a value cached for `oldEntity` at `oldURL` must go now that the config says `newEntity` at `newURL`.
    public static func stale(oldURL: String?, newURL: String?, oldEntity: String?, newEntity: String?) -> Bool {
        address(oldURL) != address(newURL) || entity(oldEntity) != entity(newEntity)
    }

    /// The server and entity an Automatic choice was made for, as one key; nil without an entity. A choice
    /// made for one Home Assistant is never sent to another, even with the same entity id.
    public static func pendingKey(url: String?, entity e: String?) -> String? {
        guard let e = entity(e) else { return nil }
        return (address(url) ?? "") + "|" + e
    }

    /// The saved last Automatic state, keyed like a pending choice. `savedKey` from before the key had the
    /// address in it is the entity alone (an entity id never holds "|"): it is taken once for the server the
    /// config names now, and `migrate` says to save it again under the new key.
    public static func lastAuto(value: Bool?, savedKey: String?, url: String?, entity e: String?) -> (value: Bool?, migrate: Bool) {
        guard let value, let savedKey, let key = pendingKey(url: url, entity: e) else { return (nil, false) }
        if savedKey == key { return (value, false) }
        return savedKey == entity(e) ? (value, true) : (nil, false)
    }

    /// How long lights that became unavailable keep their last state: Home Assistant starting up looks the same
    /// as a bulb switched off at the wall, and only the second one lasts.
    public static let lightsHoldSeconds: Double = 300

    /// Whether an outage being timed belongs to another server now, or to none: after a reload that names another
    /// address, or leaves Home Assistant as the source (`fromHA` false), the new server gets its own minute.
    public static func outageStale(oldURL: String?, newURL: String?, fromHA: Bool) -> Bool {
        !fromHA || address(oldURL) != address(newURL)
    }

    /// When the sun takes over in this outage (Unix seconds); nil with no outage or no location to compute it from.
    public static func fallbackDeadline(downSince: Double?, after: Double, hasLocation: Bool) -> Double? {
        guard hasLocation, let downSince else { return nil }
        return downSince + after
    }

    /// Seconds until the one check to schedule, or nil for none. A deadline at or before `decidedAt` (when a tick
    /// or the check itself last looked) is done with; one that passed since, as in a sleep, is due at once.
    public static func checkDelay(deadlines: [Double?], decidedAt: Double, now: Double) -> Double? {
        deadlines.compactMap { $0 }.filter { $0 > decidedAt }.min().map { max(0, $0 - now) }
    }

    /// A monitor's level helpers as one key for `stale`: [day, blindDown, night, nightLights]; nil when it has none.
    public static func levelsKey(day: String?, blindDown: String?, night: String?, nightLights: String?) -> String? {
        let parts = [day, blindDown, night, nightLights].map { entity($0) ?? "" }
        return parts.allSatisfy(\.isEmpty) ? nil : parts.joined(separator: "|")
    }
}

/// The last good value of each monitor level helper in this run, by server address and entity. While Home
/// Assistant starts it answers with helpers missing or `unavailable` (-1 in a row): the value seen before stands
/// in, so the monitors do not jump to the local numbers.
public struct HALevelMemory {
    private var seen: [String: Double] = [:]
    public init() {}

    /// `row` with those gaps filled; `entities` are the helpers behind [day, blindDown, night, nightLights].
    public mutating func apply(row: [Double], url: String?, entities: [String?]) -> [Double] {
        var out = row
        for (i, e) in entities.prefix(out.count).enumerated() {
            guard let key = HACacheRule.pendingKey(url: url, entity: e) else { continue }
            if out[i] >= 0 { seen[key] = out[i] } else if let v = seen[key] { out[i] = v }
        }
        return out
    }
}

/// The room lights as Home Assistant reports them.
public struct HARoom: Equatable {
    public var lights: Bool
    public var bri, sat: Double
    public init(lights: Bool, bri: Double, sat: Double) { self.lights = lights; self.bri = bri; self.sat = sat }
}

/// The last room lights seen in this run, by server address and entity. Unavailable lights keep them for
/// `HACacheRule.lightsHoldSeconds`, then count as off.
public struct HALightsMemory {
    private var seen: [String: HARoom] = [:]
    private var goneSince: [String: Double] = [:]
    public init() {}

    /// What this answer's lights count as; `gone` when Home Assistant has no value for the entity.
    public mutating func apply(url: String?, entity: String?, reported: HARoom, gone: Bool, now: Double) -> HARoom {
        guard let key = HACacheRule.pendingKey(url: url, entity: entity) else { return reported }
        if !gone { seen[key] = reported; goneSince[key] = nil; return reported }
        let since = goneSince[key] ?? now
        goneSince[key] = since
        guard let last = seen[key] else { return reported }
        if now - since < HACacheRule.lightsHoldSeconds { return last }
        seen[key] = reported   // time is up: off from here on, with nothing more to wait for
        return reported
    }

    /// The last state while Home Assistant does not answer; nil when none was seen.
    public func held(url: String?, entity: String?, now: Double) -> Bool? {
        guard let key = HACacheRule.pendingKey(url: url, entity: entity), let last = seen[key] else { return nil }
        if let since = goneSince[key], now - since >= HACacheRule.lightsHoldSeconds { return false }
        return last.lights
    }

    /// When unavailable lights that were on turn off; nil when nothing is waiting to.
    public func expiry(url: String?, entity: String?) -> Double? {
        guard let key = HACacheRule.pendingKey(url: url, entity: entity), seen[key]?.lights == true else { return nil }
        return goneSince[key].map { $0 + HACacheRule.lightsHoldSeconds }
    }
}
