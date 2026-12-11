// External displays and how their brightness is read and set: macOS's own API (DisplayServices,
// works with HDR on) or DDC/CI through m1ddc. Also power source and idle time.
import AppKit
import CoreGraphics
import IOKit.ps
import DaylitCore
import VirtualDisplay

struct Screen { let id: CGDirectDisplayID; let uuid: String; let name: String }

/// Displays already reported as skipped, so the log says it once.
@MainActor private var skippedNoUUID = Set<CGDirectDisplayID>()

/// External displays only: the built-in screen keeps its own brightness handling.
@MainActor func externalScreens() -> [Screen] {
    if ProcessInfo.processInfo.environment["DAYLIT_DEBUG_NO_DISPLAYS"] == "1" { return [] }   // tests: the empty state
    let found: [(CGDirectDisplayID, String, String)] = NSScreen.screens.compactMap { s in
        guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) == 0, !DLVirtualScreen.isDaylitScreen(id) else { return nil }   // virtual screens (TV mode's and the extra ones) have no brightness
        let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
        // Everything is keyed by the UUID (holds, sync, DDC): several displays without one would share the key "".
        guard !uuid.isEmpty else {
            if skippedNoUUID.insert(id).inserted { Log.write("display \"\(s.localizedName)\" id=\(id) has no UUID: skipped") }
            return nil
        }
        return (id, uuid, s.localizedName)
    }
    return found.enumerated().map { i, d in Screen(id: d.0, uuid: d.1, name: DisplayName.label(d.2, index: i)) }
}

/// The laptop's own screen while the lid is open. Shown in the panel for manual use only: automatic
/// mode never touches it (macOS's auto-brightness and light sensor do that job better).
struct BuiltIn: Equatable { let id: CGDirectDisplayID; let name: String; var level: Double }

@MainActor func builtInScreen() -> BuiltIn? {
    for s in NSScreen.screens {
        guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) != 0, let v = Native.get(id) else { continue }
        return BuiltIn(id: id, name: s.localizedName, level: Double(v))
    }
    return nil
}

enum Native {
    typealias GetF = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias SetF = @convention(c) (UInt32, Float) -> Int32
    static let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    static let getF: GetF? = dlsym(h, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetF.self) }
    static let setF: SetF? = dlsym(h, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetF.self) }
    typealias CanF = @convention(c) (UInt32) -> Bool
    static let canF: CanF? = dlsym(h, "DisplayServicesCanChangeBrightness").map { unsafeBitCast($0, to: CanF.self) }
    /// macOS can set this display's brightness right now. External monitors usually only qualify while
    /// HDR is on, so this changes when HDR is switched on or off.
    static func usable(_ id: CGDirectDisplayID) -> Bool { (canF?(id) ?? true) && get(id) != nil }

    static func get(_ id: CGDirectDisplayID) -> Int? {
        guard let getF else { return nil }
        var b: Float = -1
        return getF(id, &b) == 0 && b >= 0 ? Int((b * 100).rounded()) : nil
    }
    /// True when macOS accepted the change.
    @discardableResult static func set(_ id: CGDirectDisplayID, _ v: Int) -> Bool { setF?(id, Float(v) / 100) == 0 }
}

/// DDC/CI through m1ddc, addressing the display by its system UUID (the same one CoreGraphics reports).
enum DDC {
    nonisolated(unsafe) static var tool = defaultTool
    static let defaultTool = ["/opt/homebrew/bin/m1ddc", "/usr/local/bin/m1ddc"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/opt/homebrew/bin/m1ddc"
    /// True while a configured `ddcTool` is being ignored (the hint says so instead of "install m1ddc").
    nonisolated(unsafe) static var ignoredConfig = false
    /// Points `tool` at the configured m1ddc, or the default when `ddcTool` is unset or not Homebrew's m1ddc.
    /// Returns the note to show (and log) when a configured value was ignored.
    @discardableResult static func configure(_ configured: String?) -> String? {
        let r = DDCToolRule.resolve(configured: configured)
        tool = r.path ?? defaultTool
        ignoredConfig = r.note != nil
        return r.note
    }
    static var available: Bool { FileManager.default.isExecutableFile(atPath: tool) }
    /// Why DDC isn't available here: m1ddc only exists for Apple silicon.
    static var hint: String {
        #if arch(arm64)
        return ignoredConfig ? DDCToolRule.note : "install m1ddc for DDC monitors"
        #else
        return "DDC needs an Apple-silicon Mac"
        #endif
    }
    static var missingNote: String {
        #if arch(arm64)
        return ignoredConfig ? "m1ddc not found. " + DDCToolRule.note : "m1ddc not found: DDC monitors need it (brew install m1ddc)"
        #else
        return "DDC monitors are not supported on Intel Macs (m1ddc is Apple silicon only); monitors that accept macOS's own brightness control still work"
        #endif
    }

    /// How long one m1ddc call may take. A normal read or write answers in well under a second; a call
    /// still running after this is stuck (a monitor or adapter that never answers) and is stopped, so it
    /// cannot hold the DDC queue, and with it every other monitor, forever.
    static let deadline: TimeInterval = 10

    /// Collects a pipe's bytes on a background thread.
    private final class Drain: @unchecked Sendable {
        private(set) var data = Data()
        let done = DispatchSemaphore(value: 0)
        init(_ pipe: Pipe) {
            DispatchQueue.global(qos: .utility).async { [self] in
                data = pipe.fileHandleForReading.readDataToEndOfFile()
                done.signal()
            }
        }
    }

    static func run(_ args: [String]) -> String? { run(tool, args, deadline: deadline) }

    /// Runs `executable` with `args`; its trimmed output when it exits 0 within `deadline`, else nil.
    /// Both pipes are drained while it runs (a full stderr pipe would block it); a call past the deadline
    /// is terminated, then killed, and counts as a failed read or write.
    static func run(_ executable: String, _ args: [String], deadline: TimeInterval) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: executable); p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return nil }
        let stdout = Drain(out), stderr = Drain(err)
        if exited.wait(timeout: .now() + deadline) == .timedOut {
            p.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL); exited.wait() }
            Log.write("ddc: m1ddc \(args.joined(separator: " ")) gave no answer in \(Int(deadline)) s, stopped it")
            _ = stdout.done.wait(timeout: .now() + 1); _ = stderr.done.wait(timeout: .now() + 1)
            return nil
        }
        // A pipe a leftover child process still holds open must not block either: give the drains a moment.
        _ = stderr.done.wait(timeout: .now() + 1)
        guard stdout.done.wait(timeout: .now() + 1) == .success else { return nil }
        let s = String(data: stdout.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 ? s : nil
    }
    static func get(_ uuid: String) -> Int? { run(["display", uuid, "get", "luminance"]).flatMap { Int($0) }.flatMap { (0...100).contains($0) ? $0 : nil } }   // a garbled DDC answer (48750) is no reading
    /// True when m1ddc reports success (the monitor acknowledged the write).
    @discardableResult static func set(_ uuid: String, _ v: Int) -> Bool { run(["display", uuid, "set", "luminance", String(v)]) != nil }
    /// Switches the monitor's input (VCP 0x60). Callers send only values from `InputRule.choices`: m1ddc cannot read
    /// what a monitor supports, so nothing here may guess one. True when the monitor acknowledged the write.
    static func setInput(_ uuid: String, _ v: Int) -> Bool {
        guard InputRule.valid.contains(v) else { return false }
        return run(["display", uuid, "set", "input", String(v)]) != nil
    }
    /// The speaker volume (VCP 0x62) as a percent and the monitor's own scale, or nil when the monitor does not answer a read
    /// (no speakers, no DDC volume, or another computer on its input): then volume is not offered for it.
    static func getVolume(_ uuid: String) -> (percent: Int, max: Int)? {
        guard let raw = run(["display", uuid, "get", "volume"]).flatMap({ Int($0) }) else { return nil }
        let max = run(["display", uuid, "max", "volume"]).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? 100
        guard let p = VolumeRule.percent(raw: raw, max: max) else { return nil }
        return (p, max)
    }
    /// Sets the speaker volume, `percent` on the monitor's own scale `max`. True when the monitor acknowledged the write.
    static func setVolume(_ uuid: String, percent: Int, max: Int) -> Bool {
        run(["display", uuid, "set", "volume", String(VolumeRule.raw(percent: percent, max: max))]) != nil
    }
    /// Contrast (VCP 0x12), 0–100 scaled to the monitor's reported maximum (100 when it reports none),
    /// as on Windows. True when the monitor acknowledged the write.
    static func setContrast(_ uuid: String, _ v: Int) -> Bool {
        let max = run(["display", uuid, "max", "contrast"]).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? 100
        let raw = Int((Double(v * max) / 100).rounded(.toNearestOrEven))
        return run(["display", uuid, "set", "contrast", String(raw)]) != nil
    }
}

/// Software dimming below the monitor's lowest level (DaylitCore DimBelow) and the evening warmth (DaylitCore Warmth): the
/// display's colour tables multiplied per channel, the dim factor on all three and the warmth on each of its own. The
/// tables in force are saved the first time and the written ones are those times the factors, so the display's own curve
/// is kept, not replaced. This is the one owner of a display's tables: dimming and warmth are written together, so neither
/// undoes the other. macOS puts every table back when the process ends (quit or crash), and `restoreAll` does it earlier
/// on a display change and when the app terminates.
/// Colour tables do nothing while the display is in HDR (macOS ignores them there, and says nothing), so
/// `isHDR` is how Daylit knows not to use this.
@MainActor enum Gamma {
    typealias Tint = (r: Double, g: Double, b: Double)
    static let neutral: Tint = (1, 1, 1)
    private struct Tables { var r: [Float], g: [Float], b: [Float] }
    private static var saved: [CGDirectDisplayID: Tables] = [:]
    private static var factors: [CGDirectDisplayID: Double] = [:]      // the dim factor in force on a display Daylit changed
    private static var tints: [CGDirectDisplayID: Tint] = [:]          // the warmth in force there
    private static var sizeOff: [CGDirectDisplayID: (size: Int, count: Int)] = [:]   // reads in a row that came back with the same other table size
    private static var stopped: Set<CGDirectDisplayID> = []            // another program keeps changing the tables: hands off until a display change or reload
    private static var foreignAt: [CGDirectDisplayID: Date] = [:]      // when the tables were last found changed by another program
    /// A display change or reload: Daylit may dim the displays it gave up on again.
    static func resume() { stopped = [] }

    /// The display shows HDR right now: its colour tables would be ignored.
    static func isHDR(_ id: CGDirectDisplayID) -> Bool {
        guard let s = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id })
        else { return false }
        return s.maximumExtendedDynamicRangeColorComponentValue > 1.0
    }

    /// The warmth now in force on a display (neutral when none).
    static func tint(_ id: CGDirectDisplayID) -> Tint { tints[id] ?? neutral }
    /// Daylit holds this display's tables (dimmed, warmed, or both).
    static func installed(_ id: CGDirectDisplayID) -> Bool { saved[id] != nil }
    static func isNeutral(_ t: Tint) -> Bool { t.r >= 1 && t.g >= 1 && t.b >= 1 }

    private static func current(_ id: CGDirectDisplayID) -> Tables? {
        let n = max(2, CGDisplayGammaTableCapacity(id))
        var r = [CGGammaValue](repeating: 0, count: Int(n)), g = r, b = r
        var got: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, n, &r, &g, &b, &got) == .success, got > 1 else { return nil }
        return Tables(r: Array(r.prefix(Int(got))), g: Array(g.prefix(Int(got))), b: Array(b.prefix(Int(got))))
    }

    private static func put(_ id: CGDirectDisplayID, _ t: Tables, factor: Double, tint: Tint) -> Bool {
        let m = Warmth.tableFactors(dim: factor, tint: tint)
        let (fr, fg, fb) = (Float(m.r), Float(m.g), Float(m.b))
        return CGSetDisplayTransferByTable(id, UInt32(t.r.count), t.r.map { $0 * fr }, t.g.map { $0 * fg }, t.b.map { $0 * fb }) == .success
    }

    /// Dims the display to `factor` (1 puts it back, unless a warmth is in force). True only when macOS took the tables.
    static func apply(_ id: CGDirectDisplayID, factor: Double) -> Bool { write(id, factor: factor, tint: tint(id)) }

    /// Warms the display to `tint` (neutral takes it off), keeping the dim factor in force. True only when macOS took the tables.
    static func setTint(_ id: CGDirectDisplayID, _ tint: Tint) -> Bool { write(id, factor: factors[id] ?? 1, tint: tint) }

    private static func write(_ id: CGDirectDisplayID, factor: Double, tint: Tint) -> Bool {
        if factor >= 1 && isNeutral(tint) { restore(id); return saved[id] == nil }   // true only when the display is really back
        if stopped.contains(id) { return false }
        if saved[id] == nil {
            guard let t = current(id) else { return false }
            saved[id] = t
        }
        guard let t = saved[id] else { return false }
        let f = min(1, max(0, factor))
        if put(id, t, factor: f, tint: tint) { factors[id] = f; tints[id] = tint; return true }
        // Never leave a half-applied table behind: what was in force stays, or the display goes back.
        if let was = factors[id], put(id, t, factor: was, tint: tints[id] ?? neutral) { return false }
        restore(id)
        return false
    }

    /// Puts one display's own saved tables back, and no other display's: a ColorSync reset would touch them all.
    static func restore(_ id: CGDirectDisplayID) {
        guard let t = saved[id] else { return }
        // Kept until macOS took the tables back: a failed put-back must not forget the original.
        if CGSetDisplayTransferByTable(id, UInt32(t.r.count), t.r, t.g, t.b) == .success {
            saved.removeValue(forKey: id); factors.removeValue(forKey: id); tints.removeValue(forKey: id)
        }
    }

    enum Foreign { case adopted, stopped, failed }
    /// The tables in force are not the ones Daylit set. The first time they count as the display's new original and the
    /// factor and warmth go on top; if they change again within 10 minutes Daylit stops changing this display (until
    /// resume()) rather than fight the other program. `ours`: Daylit itself just changed the colour profile, which resets the
    /// tables: that is not another program, so it never counts toward giving up.
    static func adoptForeign(_ id: CGDirectDisplayID, factor: Double, ours: Bool = false) -> Foreign {
        if !ours {
            if let t = foreignAt[id], Date().timeIntervalSince(t) < 600 {
                saved.removeValue(forKey: id); factors.removeValue(forKey: id); tints.removeValue(forKey: id); stopped.insert(id)
                return .stopped
            }
            foreignAt[id] = Date()
        }
        guard let t = current(id) else { return .failed }
        // A change of size is adopted only if this read is that same size: any other read is still not a verdict.
        if let o = sizeOff[id], o.count >= 2, t.r.count != o.size { return .failed }
        sizeOff[id] = nil
        saved[id] = t
        return apply(id, factor: factor) ? .adopted : .failed
    }

    /// Every display Daylit changed back to its own tables. Nothing happens when Daylit never changed one.
    static func restoreAll() {
        for id in Array(saved.keys) { restore(id) }
    }

    /// The tables in force are the ones Daylit set for `factor` and the warmth in force: another program (a colour profile
    /// loader, night shift) may have replaced them. A display Daylit did not change has nothing to compare. nil = the tables
    /// could not be read just now: no answer, so nothing is adopted (a read that fails while Daylit's own tables are in place
    /// must never make them the display's "original").
    static func installedMatches(_ id: CGDirectDisplayID, factor: Double) -> Bool? {
        guard let t = saved[id] else { return true }
        var r = [CGGammaValue](repeating: 0, count: t.r.count), g = r, b = r
        var got: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, UInt32(t.r.count), &r, &g, &b, &got) == .success, got > 0 else { return nil }
        // A table of another size is not a verdict at once (a short read can be a glitch): never adopted from one read. The same other
        // size twice in a row is a real change (a new profile), and counts as foreign so it is adopted rather than stalling for ever.
        guard Int(got) == t.r.count else {
            let n = sizeOff[id]?.size == Int(got) ? sizeOff[id]!.count + 1 : 1
            sizeOff[id] = (Int(got), n)
            return n >= 2 ? false : nil
        }
        sizeOff[id] = nil
        let m = Warmth.tableFactors(dim: factor, tint: tint(id))
        let (fr, fg, fb) = (Float(m.r), Float(m.g), Float(m.b))
        return zip(r, t.r).allSatisfy { abs($0 - $1 * fr) < 0.02 } && zip(g, t.g).allSatisfy { abs($0 - $1 * fg) < 0.02 }
            && zip(b, t.b).allSatisfy { abs($0 - $1 * fb) < 0.02 }
    }
}

enum Power {
    static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPMBatteryPowerKey
    }
    /// Macs without an internal battery (desktops) hide the pause-on-battery switch.
    static var hasBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return list.contains { ps in
            let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any]
            return d?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }
}

func idleSeconds() -> Double {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}

/// `software`: no hardware control, so the picture itself is dimmed (DaylitCore SoftDim); only on a monitor with config `softwareDim`.
enum Control: String { case native, ddc, none, software }

struct Mon: Identifiable {
    let id: CGDirectDisplayID
    let uuid: String
    let name: String
    let label: String
    var control: Control
    let day, blindDown, night: Double
    let ha: MonitorHA?
    var inputs: [InputConfig?] = []  // config: the only inputs offered (macOS cannot read what the monitor lists)
    var switchTo: Int? = nil         // config: where the input hotkey sends this monitor
    var volume: Int? = nil           // speaker volume in percent; nil = not offered (the monitor did not answer a volume read)
    var volumeMax = 100              // the monitor's own volume scale
    var contrast: Double? = nil   // config: fixed DDC contrast, written by Daylit.applyContrast
    var nightLights: Double? = nil   // config: the level after sunset with the room lights on (nil: night + the lights boost)
    var contrastSet: Int? = nil   // written since this monitor was (re)detected (ContrastRule)
    var colorProfile: String? = nil, colorProfileDark: String? = nil   // config: the color profile choice (ColorRule)
    var colorByAppearance = false                                      // config: the choice follows light / dark mode
    var colorRestoreFailed = false   // putting the profile back was refused: not tried again until the next redetect
    var colorMissing = 0   // passes that did not find the profile yet (ColorSync may still be filling its list)
    var colorFailed: ColorRule.Seen? = nil   // the settlement a refused write was for: not retried until the next redetect
    var level: Double = 0
    var available = true
    var readState: ReadState = .unknown   // DDC only: does it report its level (DaylitCore)
    var manual = false
    var lastSet: Int? = nil, lastTarget: Int? = nil, published: Int? = nil
    var offset: Int? = nil, offsetSun: Double? = nil, offsetAt: Double? = nil   // a hand-set level as a distance from the target (DaylitCore.decide)
    var publishedManual = false   // the manual flag last sent to Home Assistant
    var publishedLight: Int?      // and the sky's clearness, in tenths
    var touched = false   // moved with the slider or keys since the last tick
    var remoteSeen: Double? = nil    // last_changed of the HA "set" helper already acted on
    var remoteValue: Double? = nil   // its value then
    var haURL: String? = nil         // the Home Assistant address these were seen at (HACacheRule)
    var noControl: String? = nil     // why nothing can set this monitor right now, shown on its row
    var writeFailing = false         // the last automatic write was refused (logged once, retried each tick)
    var applied: Int? = nil          // DDC: the level the monitor last took (ReadState.appliedAfter)
    /// Software dimming below the monitor's lowest level (DimBelow): 0 = off. Config `dimBelow`, but 0 while the display is in HDR.
    var dimBelow: Double = 0
    /// Nothing but the picture can be changed on this monitor right now (no hardware control, not in HDR): Settings offers `softwareDim`.
    var softwareCapable = false
    var softwareDimWanted = false    // config `softwareDim`
    var readFails = 0                // DDC reads in a row that failed (SoftDim.noHardware)
    var ddcGaveUp = false            // its DDC does not answer: software brightness took over (until the config is reloaded)
    var softFactor: Double = 1       // the picture factor now in force (1 = untouched); the colour tables are put back at 1
    var warmth: Double = 0           // config `warmth` as used (Warmth.effective): 0 = off, never touched
    var warmthNightOnly = false      // config `warmthNightOnly`
    var warmDegree: Double = 0       // where the glide is: 0 untouched, 1 the full warm white point (Warmth)
    var warmWritten: Double = 0      // the degree last written to the colour tables
    var warmFailedAt: Double? = nil  // when macOS last refused the warmth (or another program keeps changing the tables): tried again a minute later (Warmth.retryDue)
}
