// Turn a monitor's picture off and keep its USB on (macOS only).
//
// Why: the monitor's own power button also switches its USB hub off (webcam, microphone, Ethernet behind it). Taking the
// display out of the desktop instead leaves the monitor with no signal, so it goes to standby with the hub still powered.
// How: the private SkyLight call SLSConfigureDisplayEnabled (CGSConfigureDisplayEnabled in CoreGraphics on older systems),
// inside one display configuration. It is looked up at run time; when the symbol is missing or the call fails Daylit says
// so and changes nothing. The DDC power code 0xD6=5 is the power button and is never used.
//
// A screen disabled this way stays disabled for the login session, also when Daylit crashes or is killed. So:
//  - everything Daylit turned off comes back when Daylit quits (menu, SIGTERM, SIGINT, SIGHUP all end in a normal quit);
//  - the list is kept in display-off.json (Application Support/Daylit), written before the call and cleared when empty,
//    and the next launch turns those screens back on. There is no boot stamp: an entry is cleared only when that same monitor
//    (by UUID) is seen active, and one whose identity cannot be confirmed is kept, so a stale entry after a restart is harmless;
//  - when no other screen is left (the others unplugged), everything comes back at once;
//  - a quit that is not the user's own Quit (a signal, logout, restart, an update that stops the app) also writes "remembered" in
//    that file, and the next launch turns those screens off again once each is seen active and identified (DisplayOff.Remembered).
//    Quit in Daylit's menu and any Turn On forget it.
// The main screen can be turned off too: first the largest other active screen is made main (every active screen moves by the
// same amount, so the arrangement keeps its shape) and the record names it. When the screen comes back (Turn On, quit, a crash
// recovery, or by itself) it is made main again only if that same screen is still the main one; a main chosen meanwhile stays.
// A screen macOS lists again by itself (unplugged and plugged, woken) is forgotten after a 10 s grace.
// Rules and the list bookkeeping: DaylitCore/DisplayOff.swift (shared with Windows). Windows has no twin of this file:
// its own mechanism is in windows/App.cs and Displays.cs.
import AppKit
import CoreGraphics
import DaylitCore
import IOKit
import VirtualDisplay

/// The private call, found at run time.
enum SkyLight {
    typealias ConfigureF = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> Int32
    /// The first symbol found, and its name for the log.
    static let found: (name: String, call: ConfigureF)? = {
        for (path, name) in [("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", "SLSConfigureDisplayEnabled"),
                             ("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", "CGSConfigureDisplayEnabled")] {
            if let h = dlopen(path, RTLD_NOW), let sym = dlsym(h, name) { return (name, unsafeBitCast(sym, to: ConfigureF.self)) }
        }
        return nil
    }()

    /// Enables or disables one display, for the login session.
    static func set(_ id: CGDirectDisplayID, enabled: Bool) -> DisplayCall {
        guard let f = found else { return .refused("this macOS has no SLSConfigureDisplayEnabled or CGSConfigureDisplayEnabled") }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return .refused("CGBeginDisplayConfiguration failed") }
        let r = f.call(cfg, id, enabled)
        guard r == 0 else { CGCancelDisplayConfiguration(cfg); return .refused("\(f.name) returned \(r)") }
        // Complete consumes the handle: a failure here is not cancelled, and the change may have gone through.
        let c = CGCompleteDisplayConfiguration(cfg, .forSession)
        return c == .success ? .done : .uncertain("CGCompleteDisplayConfiguration returned \(c.rawValue)")
    }
}

extension SkyLight {
    /// Puts displays at these places on the desktop in one configuration, for the login session. Moving every active screen by
    /// the same amount until another one sits at 0,0 is how the main screen changes. `.refused`: nothing was changed.
    static func place(_ moves: [OriginMove]) -> DisplayCall {
        guard !moves.isEmpty else { return .done }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return .refused("CGBeginDisplayConfiguration failed") }
        for m in moves {
            let r = CGConfigureDisplayOrigin(cfg, m.id, Int32(clamping: m.x), Int32(clamping: m.y))
            guard r == .success else { CGCancelDisplayConfiguration(cfg); return .refused("CGConfigureDisplayOrigin returned \(r.rawValue)") }
        }
        let c = CGCompleteDisplayConfiguration(cfg, .forSession)
        return c == .success ? .done : .uncertain("CGCompleteDisplayConfiguration returned \(c.rawValue)")
    }
}

/// Puts every display to sleep, the way macOS does when the Mac is idle (documented: `pmset displaysleepnow`). The Mac itself stays
/// awake, so Ethernet and the USB hubs behind a monitor keep working; a mouse move or key wakes the displays. Measured with the lid
/// closed and one external monitor: the monitor went to standby, the Mac stayed awake for 90 s and a mouse move woke it. This is what
/// replaces "turn off" for the last screen that shows a picture, which Daylit must never take out of the desktop (macOS would sleep
/// the Mac within seconds). pmset is used rather than an IOKit call because no public IOKit call asks for display sleep.
enum DisplaySleep {
    /// Nil when the displays were told to sleep, else why not. Waits at most 3 s for pmset.
    static func now() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { Log.write("display sleep: could not run pmset: \(error.localizedDescription)"); return "Daylit could not put the screens to sleep (pmset did not start)." }
        let deadline = Date().addingTimeInterval(3)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if p.isRunning { p.terminate(); Log.write("display sleep: pmset did not finish in 3 s"); return "Daylit could not put the screens to sleep (pmset did not answer)." }
        guard p.terminationStatus == 0 else { Log.write("display sleep: pmset exited with \(p.terminationStatus)"); return "Daylit could not put the screens to sleep (pmset failed)." }
        Log.write("display sleep: asked the displays to sleep (pmset displaysleepnow)")
        return nil
    }
}

@MainActor final class ScreenOff: ObservableObject {
    static let shared = ScreenOff()

    @Published private(set) var list = DisplayOff.List()
    /// When each screen was turned off (system uptime): a screen still listed in the first seconds is not "back".
    private var since: [String: Double] = [:]
    private static let grace: Double = 10
    private var observer: NSObjectProtocol?
    /// Runs while something is off: a closed lid and an unplugged last screen can leave only a second or two before the Mac sleeps,
    /// and the screen-change notification alone has been too late for that.
    private var lidTimer: Timer?
    /// The restore when no other screen is left: back-off after a failure, one log line per failed attempt (NoScreenRestore).
    private let noScreenRestore = NoScreenRestore()
    /// Same for the screens awaiting recovery after a crash or kill, which no longer depends on "no other screen is left".
    private let recoveryRestore = NoScreenRestore()
    /// While an attempt runs on that path its log lines are collected, so a failed attempt writes one line, not three.
    private var attemptLog: [String]?
    private func dlog(_ line: String) { if attemptLog != nil { attemptLog?.append(line) } else { Log.write(line) } }
    private var restoring = false
    /// Screens this process turned off itself (not read from the file): their saved display number was read from a live screen.
    private var ownTurnedOff: Set<String> = []
    /// Screens an earlier Daylit left off that are not confirmed back yet. Kept apart from screens held off on purpose: they are
    /// retried at every display change (a dock may appear long after launch) until each is seen active.
    private var awaitingRecovery: Set<String> = []
    /// Screens an earlier Daylit had off when something other than the user's Quit ended it: each is turned off again once it is
    /// seen active and identified (`applyRemembered`). Kept in the state file until then, or until it expires.
    private var remembered: [DisplayOff.Remembered] = []
    /// Every quit is the user's (everything comes back and nothing is remembered: Quit in the menu, Cmd-Q, the Dock, Activity Monitor)
    /// unless it came from a signal (an update or reinstall stopping Daylit, `kill`) or macOS is logging out, restarting or shutting down.
    nonisolated(unsafe) static var endedByTheSystem = false
    nonisolated static var userQuit: Bool { !endedByTheSystem }
    /// Screens the user asked to turn on: never remembered as off, even while macOS has not yet shown them active.
    private var userTurnedOn: Set<String> = []
    /// This process holds the per-user lock (InstanceLock): only then may it turn screens off, answer `--display` or recover
    /// from the state file. Two processes (an unbundled copy next to the app) must never write the same recovery file.
    private(set) var ownsLock = false
    var answers: [String: TV.Answer] = [:]   // by request id, for the command line (ScreenOffCommand.swift)
    weak var model: Daylit?

    // MARK: the state file

    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Daylit/display-off.json")
    }

    /// Writes the record (removes the file when the list and the memory are empty). False when it could not be written.
    @discardableResult private func persist() -> Bool { persist(list) }

    /// Writes this list (the flow hands over the list it means, never the property: see DisplayOffFlow.turnOff).
    @discardableResult private func persist(_ l: DisplayOff.List, heldWhileAsleep: [String] = []) -> Bool {
        do {
            if l.isEmpty && remembered.isEmpty { try? FileManager.default.removeItem(at: Self.url); return true }
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = DisplayOff.encode(l, heldWhileAsleep: heldWhileAsleep, remembered: remembered) else { return false }
            try data.write(to: Self.url, options: .atomic)
            return true
        } catch { Log.write("display off: could not write display-off.json: \(error.localizedDescription)"); return false }
    }

    // MARK: reading the screens

    typealias Seen = ScreenState

    /// The lid of a laptop is closed (the power manager's AppleClamshellState). False on a Mac with no lid or when it cannot be read.
    static func lidClosed() -> Bool {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard svc != 0 else { return false }
        defer { IOObjectRelease(svc) }
        return (IORegistryEntryCreateCFProperty(svc, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool) == true
    }

    /// Every online screen that is not one of Daylit's virtual screens, nor macOS's placeholder.
    func seen() -> [Seen] {
        let lid = Self.lidClosed()
        var names: [CGDirectDisplayID: String] = [:]
        for s in NSScreen.screens { if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID { names[n] = s.localizedName } }
        let tv = TVMode.shared.displayID
        return onlineDisplays().compactMap { id in
            guard id != tv, !DLVirtualScreen.isDaylitScreen(id),
                  !VirtualScreen.isPlaceholder(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id)),
                  let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(), case let uuid = CFUUIDCreateString(nil, u) as String, !uuid.isEmpty else { return nil }
            let mirrored = CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
            let b = CGDisplayBounds(id)
            return Seen(id: id, uuid: uuid, name: names[id] ?? "Screen", builtIn: CGDisplayIsBuiltin(id) != 0, main: CGDisplayIsMain(id) != 0,
                        active: CGDisplayIsActive(id) != 0 && !mirrored, inMirrorSet: CGDisplayIsInMirrorSet(id) != 0, asleep: CGDisplayIsAsleep(id) != 0,
                        x: Int(b.origin.x), y: Int(b.origin.y), width: Int(b.width), height: Int(b.height),
                        lidShut: lid && CGDisplayIsBuiltin(id) != 0)
        }
    }

    /// Why this screen may not be turned off, or nil. Also when nothing may change the screens right now.
    func problem(_ uuid: String) -> String? { blocked() ?? DisplayOffFlow.check(uuid, in: seen(), off: list.keys) }

    /// Why nothing may change right now: another process owns the screens, or something else is changing them.
    private func blocked() -> String? {
        if !ownsLock { return "Another Daylit is running and owns the screens. Use that one." }
        return busyReason()
    }

    /// Nothing else may be changing the screens: a layout trial, a resolution trial, TV mode, or a screen mirrored by Daylit.
    private func busyReason() -> String? {
        if SkyLight.found == nil { return "This macOS does not have the call Daylit needs for this, so nothing was changed." }
        if TVMode.shared.busy || model?.tvOn == true { return "TV mode is on. Turn it off first." }
        if ScreenLayouts.shared.busy || ScreenModes.shared.trials.needsTimer { return "A layout or resolution change is waiting for Keep. Answer it first." }
        if !ScreenLayouts.shared.turnedOff.isEmpty { return "A screen is mirrored by Daylit (Settings → Screens). Turn it back on first." }
        return nil
    }

    // MARK: turning off and on

    /// A menu click has no other place to say why nothing happened: the on-screen indicator says it (no dialog to dismiss).
    /// `problem` is already a plain sentence with its next step; a blank one gets the generic words of ActionFeedback.
    static func report(_ problem: String?, turningOn: Bool = false, monitor: String = "That screen") {
        guard let problem else { return }
        HUD.message(ActionFeedback.pictureFailed(turningOn: turningOn, monitor: monitor, reason: problem))
    }

    /// Turns the picture of the screen off. Nil when done, else the reason it was not (also logged). The order of the steps
    /// (record, last check against the list from before, call with the last reading's display number) is DisplayOffFlow.turnOff.
    @discardableResult func turnOff(_ uuid: String) -> String? {
        let out = DisplayOffFlow.turnOff(uuid, list: list, blocked: blocked(), read: { self.seen() }, persist: { self.persist($0) },
                                         disable: { id in
            Log.write("display off: calling \(SkyLight.found?.name ?? "?") to disable display \(id)")
            return SkyLight.set(id, enabled: false)
        }, identity: Self.identityOf, move: { moves in
            Log.write("display off: moving \(moves.count) screen(s) so another one is the main screen")
            return SkyLight.place(moves)
        })
        list = out.list
        switch out.result {
        case .refused(let why):
            Log.write("display off: not turned off: \(why)")
            return why
        case .uncertain(let name, let err):
            ownTurnedOff.insert(uuid); userTurnedOn.remove(uuid)
            // It may have been applied: the record stays until the screen is seen active again (screensChanged) or turned on.
            since[uuid] = ProcessInfo.processInfo.systemUptime
            Log.write("display off: \(name): outcome unclear (\(err)); keeping it on the list until it is seen active again")
            watch()
            return "macOS gave an unclear answer (\(err)). If the screen went dark, Turn On brings it back; Daylit keeps track of it."
        case .done(let name):
            ownTurnedOff.insert(uuid); userTurnedOn.remove(uuid)
            since[uuid] = ProcessInfo.processInfo.systemUptime
            Log.write("display off: \(name) turned off; its USB stays on. Daylit turns it back on when it quits")
            watch()
            return nil
        }
    }

    /// Asking to turn this screen off would put the screens to sleep instead: it is refused only because it is the last screen
    /// that shows a picture (DisplayOffFlow.plan). Nothing else (TV mode, a layout trial) is considered: sleeping changes no layout.
    func sleepsInstead(_ uuid: String) -> Bool {
        if case .sleepScreens = DisplayOffFlow.plan(uuid, in: seen(), off: list.keys) { return true }
        return false
    }

    /// What every "turn this screen off" control does: turns the picture off, or, for the last screen that shows a picture, puts
    /// the screens to sleep. `error` is why nothing happened; `note` is the one line to show when it slept instead.
    func turnOffOrSleep(_ uuid: String) -> (error: String?, note: String?) {
        if sleepsInstead(uuid) {
            let r = SleepScreens.shared.request(cancelIfWaiting: false)
            if let why = r.error { return (why, nil) }
            Log.write("display off: the only screen left was not turned off; the screens go to sleep instead")
            if case .waiting(let n) = r { return (nil, SleepScreensRule.sleepsInsteadText(after: n)) }
            return (nil, DisplayOff.sleptInsteadText)
        }
        return (turnOff(uuid), nil)
    }

    /// Every display is asleep right now (macOS then lists none as active and refuses every change).
    func asleep() -> Bool { DisplayOffFlow.allAsleep(seen()) }

    /// Who owns a display number right now, when macOS says.
    private static func uuidOf(_ id: UInt32) -> String? {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        let s = CFUUIDCreateString(nil, u) as String
        return s.isEmpty ? nil : s
    }

    /// A display number's hardware identity, "vendor-model-serial", also while it is turned off (its UUID is not). Nil when the
    /// monitor reports no serial number: vendor and model alone cannot tell two monitors of the same model apart.
    private static func identityOf(_ id: UInt32) -> String? {
        let v = CGDisplayVendorNumber(id), m = CGDisplayModelNumber(id), s = CGDisplaySerialNumber(id)
        guard v != 0xFFFF_FFFF, m != 0xFFFF_FFFF, s != 0xFFFF_FFFF, s != 0 else { return nil }
        return "\(v)-\(m)-\(s)"
    }

    /// Turns a screen back on. Nil when done, else why not. `byUser` is false for Daylit's own restores (quit, recovery, no screen
    /// left): only the user turning a screen on makes Daylit forget it was off.
    @discardableResult func turnOn(_ uuid: String, byUser: Bool = true) -> String? {
        if byUser {
            userTurnedOn.insert(uuid)
            if remembered.contains(where: { $0.key == uuid }) { remembered.removeAll { $0.key == uuid }; persist() }
        }
        guard ownsLock || ScreenOff.restoringAtQuit, let e = list.entry(uuid) else { return DisplayOffProblem.unknown.text }
        if asleep() { return DisplayOffFlow.asleepText }   // nothing is sent and nothing is cleared while the displays sleep
        let id: UInt32
        switch DisplayOffFlow.restoreStep(e, screens: seen(), trusted: ownTurnedOff.contains(uuid), uuidOf: Self.uuidOf, identityOf: Self.identityOf) {
        case .alreadyActive:
            putMainBack(e)   // a crash between making another screen main and turning this one off leaves that move behind
            list.turnedOn(uuid); ownTurnedOff.remove(uuid); since[uuid] = nil; persist(); watch()
            dlog("display off: \(e.name) is already back on")
            return nil
        case .unclear(let why):
            dlog("display off: \(e.name): not touching anything, \(why); it stays on the list")
            return "\(e.name) could not be identified right now (\(why)). Daylit tries again at the next screen change; unplugging it and plugging it in again, or logging out, also brings it back."
        case .enable(let n): id = n
        }
        dlog("display off: turning \(e.name) back on (id \(id))")
        switch SkyLight.set(id, enabled: true) {
        case .done: break
        case .refused(let err), .uncertain(let err):
            dlog("display off: \(e.name) did not come back: \(err)")
            return "macOS would not turn \(e.name) back on (\(err)). Unplugging it and plugging it in again, or logging out, brings it back."
        }
        // The entry goes only once that very monitor is seen active: a successful call is not proof.
        guard Self.waitActive(uuid) else {
            dlog("display off: \(e.name) was asked to come back but is not active yet; keeping it on the list")
            watch()
            return "\(e.name) was asked to come back but macOS does not show it yet. Daylit keeps trying; unplugging it and plugging it in again also works."
        }
        putMainBack(e)
        list.turnedOn(uuid); ownTurnedOff.remove(uuid); since[uuid] = nil; persist()
        dlog("display off: \(e.name) is back on")
        watch()
        return nil
    }

    /// A screen that was the main one comes back as the main one, but only while the screen that took over is still the main
    /// one: a main screen chosen since (by the user, a layout or macOS) is left alone. The rule is DisplayOffFlow.restoreMain.
    private func putMainBack(_ e: DisplayOff.Entry) {
        guard let moves = DisplayOffFlow.restoreMain(e, screens: seen()) else { return }
        switch SkyLight.place(moves) {
        case .done: dlog("display off: \(e.name) is the main screen again")
        case .refused(let err), .uncertain(let err): dlog("display off: \(e.name) could not be made the main screen again: \(err)")
        }
    }

    /// True while Daylit is quitting: it restores even without the lock (it cannot have written anything without it).
    nonisolated(unsafe) static var restoringAtQuit = false

    /// Waits up to 2 s for macOS to show the screen as active.
    private static func waitActive(_ uuid: String) -> Bool {
        for _ in 0..<20 {
            if shared.seen().contains(where: { $0.uuid == uuid && $0.active }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    /// The hotkey: any screen held off comes back; otherwise the screen with the active window goes off, when it may.
    func hotkey() {
        if !list.isEmpty { restoreAll("hotkey", byUser: true); return }
        let focused = Focus.screenID().flatMap { f in seen().first { $0.id == f } }
        // Behind a closed lid the focus may not be readable: when exactly one screen shows a picture, that is the one.
        let shown = seen().filter(\.shows)
        guard let t = focused ?? (shown.count == 1 ? shown[0] : nil) else { HUD.message(ActionFeedback.screenUnclear); return }
        if let why = turnOffOrSleep(t.uuid).error { Self.report(why) }
    }

    /// The sleep hotkey: every display goes to sleep.
    func sleepHotkey() { Self.report(SleepScreens.shared.request().error) }

    /// Everything Daylit turned off comes back. At quit and when no screen is left. A screen that will not come back stays
    /// in the file for the next launch.
    func restoreAll(_ why: String, byUser: Bool = false) {
        guard !list.isEmpty, !restoring else { return }
        restoring = true; defer { restoring = false }
        dlog("display off: bringing \(list.entries.count) screen(s) back (\(why))")
        var refused: String?   // the first reason a screen would not come back
        for e in list.entries.reversed() { if let why = turnOn(e.key, byUser: byUser), refused == nil { refused = why } }   // last off, first on: a main screen handed on twice unwinds in turn
        guard !list.isEmpty else { return }
        if !ScreenOff.restoringAtQuit { Self.report(refused ?? "", turningOn: true, monitor: "A screen") }   // a blank reason gets the generic words
        // Quitting while every display sleeps: macOS refused the restore. The screens held off on purpose (not the ones still
        // awaiting recovery from a crash) are named in the file, and the next launch keeps them held off (DisplayOff.launchPlan).
        let held = list.keys.filter { !awaitingRecovery.contains($0) && !userTurnedOn.contains($0) }
        // The user's own Quit forgets everything, so it never leaves a screen held off for the next launch either.
        if ScreenOff.restoringAtQuit, !Self.userQuit, asleep(), !held.isEmpty, persist(list, heldWhileAsleep: held) {
            dlog("display off: \(held.count) screen(s) stay off: the displays are asleep, so the next launch keeps them held off")
        } else {
            dlog("display off: \(list.entries.map(\.name).joined(separator: ", ")) did not come back; the next launch tries again")
        }
    }

    /// At quit, before the restore: writes down which screens are off so the next launch can turn them off again, unless the user
    /// chose Quit (then it forgets). The restore that follows still turns every screen back on, as it always did.
    func rememberAtQuit() {
        guard ownsLock else { return }
        let held = list.entries.filter { !awaitingRecovery.contains($0.key) && !userTurnedOn.contains($0.key) && DisplayOff.canVerifyLater($0) }
        let before = remembered
        remembered = DisplayOff.rememberAtQuit(userQuit: Self.userQuit, held: held, pending: remembered, now: Date().timeIntervalSince1970)
        if remembered != before || !remembered.isEmpty { persist() }
        if Self.userQuit { Log.write("display off: Quit chosen in Daylit; screens come back and nothing is remembered") }
        else if !remembered.isEmpty { Log.write("display off: Daylit was ended, not quit; remembering \(remembered.map(\.name).joined(separator: ", ")) to turn off again at the next launch") }
    }

    /// An explicit Turn On for a screen that is not held off but is remembered (or whose turn-off is still pending): forget it.
    /// Its name when something was forgotten.
    func forgetRemembered(_ key: String) -> String? {
        guard let r = remembered.first(where: { $0.key == key }) else { return nil }
        remembered.removeAll { $0.key == key }; persist()
        Log.write("display off: \(r.name) will not be turned off again at launch (turned on by the user)")
        return r.name
    }

    /// Names and keys of the screens remembered as off and not yet turned off again.
    var rememberedScreens: [(name: String, key: String)] { remembered.map { ($0.name, $0.key) } }

    /// Turns off again the remembered screens that are now seen active and identified, never leaving no screen with a picture
    /// (DisplayOff.rememberedStep). A screen not seen yet, or the last one showing, is tried again at the next screen change and at
    /// the timed retries after launch; the memory stays in the file until it applies, expires, or the user turns the screen on.
    func applyRemembered(_ why: String) {
        guard ownsLock, !remembered.isEmpty, !restoring else { return }
        let now = Date().timeIntervalSince1970
        let live = DisplayOff.stillRemembered(remembered, now: now)
        var changed = live != remembered
        if changed { Log.write("display off: \(remembered.count - live.count) remembered screen(s) forgotten (older than 7 days)") }
        remembered = live
        // One screen at a time, reading the screens again before each, so a screen just turned off cannot count as the picture that stays.
        for r in live where !DisplayOffFlow.allAsleep(seen()) && busyReason() == nil {
            // Still on the list (a dock that was late and is awaiting recovery): keep the memory until it is back and seen.
            if list.contains(r.key) { continue }
            let s = seen()
            let target = s.first { $0.uuid == r.key }
            switch DisplayOff.rememberedStep(target: r.key, builtIn: target?.builtIn ?? false, active: DisplayOffFlow.picture(s, off: list.keys), off: list.keys) {
            case .wait: continue
            case .drop:
                remembered.removeAll { $0.key == r.key }; changed = true
                Log.write("display off: \(r.name) was remembered as off but is already off or cannot be turned off; forgotten")
            case .turnOff:
                guard let t = target else { continue }
                switch DisplayOff.rememberedIdentity(r, now: Self.identityOf(t.id)) {
                case .unreadable: continue
                case .other:
                    remembered.removeAll { $0.key == r.key }; changed = true
                    Log.write("display off: the screen with \(r.name)'s ID is not the same monitor any more; forgotten")
                case .same:
                    remembered.removeAll { $0.key == r.key }; changed = true
                    Log.write("display off: \(r.name) was off when Daylit was last ended (\(why)); turning it off again")
                    _ = turnOff(r.key)
                }
            }
        }
        if changed { persist(); watch() }
    }

    // MARK: at launch, and while something is off

    /// At launch: the screens a crashed or killed Daylit left off in this login session come back.
    func recover() {
        listenForQuit()
        ownsLock = InstanceLock.take()
        guard ownsLock else { Log.write("display off: another Daylit holds the lock; this one neither turns screens off nor recovers"); return }
        guard let data = try? Data(contentsOf: Self.url), !data.isEmpty else { return }
        guard let record = DisplayOff.decodeRecord(data) else {
            Log.write("display off: display-off.json is unreadable, ignored")
            try? FileManager.default.removeItem(at: Self.url)
            return
        }
        let entries = record.entries
        if entries.isEmpty && record.remembered.isEmpty { try? FileManager.default.removeItem(at: Self.url); return }
        // Screens the earlier Daylit held off on purpose while the displays slept stay held off (listed, "Turn On", restored at the
        // next quit), provided Turn On can verify them later. They are not `ownTurnedOff`, so identity is still proven. Anything
        // else (a crash, an old file, a quit with the displays awake, a screen awaiting recovery) is brought back below.
        let plan = DisplayOff.launchPlan(entries, held: record.heldWhileAsleep, active: seen().filter(\.active).map(\.uuid),
                                         remembered: record.remembered, now: Date().timeIntervalSince1970)
        remembered = plan.again
        // Every entry is in memory (and in the file) before the first one is restored, so a restore that succeeds can never
        // delete the record of one that has not been tried yet. The observer is on from the start.
        list = DisplayOff.List(entries.filter { e in !plan.back.contains { $0.key == e.key } })
        for e in plan.back { Log.write("display off: \(e.name) was left off while the displays slept but is active again"); putMainBack(e) }
        let now = ProcessInfo.processInfo.systemUptime
        for e in plan.held { since[e.key] = now }
        for e in plan.recover { since[e.key] = -.infinity }
        awaitingRecovery = Set(plan.recover.map(\.key))
        // The rewrite drops the record of the quit, so a later crash recovers as usual. If it fails the old file would keep
        // the screens dark across launches: then this launch recovers them instead.
        if !plan.held.isEmpty || !plan.back.isEmpty, !persist() {
            Log.write("display off: could not rewrite display-off.json; bringing the held screens back instead of keeping them off")
            awaitingRecovery = Set(list.keys)
            for e in plan.held { since[e.key] = -.infinity }
        } else if !plan.held.isEmpty {
            Log.write("display off: the earlier Daylit quit while the displays were asleep; keeping \(plan.held.map(\.name).joined(separator: ", ")) held off")
        } else if remembered != record.remembered { persist() }   // expired or unusable memories are dropped from the file
        watch()
        if !remembered.isEmpty {
            Log.write("display off: an earlier Daylit was ended while \(remembered.map(\.name).joined(separator: ", ")) was off; it is turned off again once seen")
            for t in [1.0, 5, 15, 45] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { ScreenOff.shared.applyRemembered("retry after \(Int(t)) s") } } }
        }
        guard !list.isEmpty else { return }
        if !awaitingRecovery.isEmpty { Log.write("display off: an earlier Daylit left \(awaitingRecovery.count) screen(s) off; bringing them back") }
        retryRecovery("launch")
        // Timed retries as well as the one at every display change.
        for t in [5.0, 15, 45] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { ScreenOff.shared.retryRecovery("retry after \(Int(t)) s") } }
        }
    }

    /// Tries again every screen still awaiting recovery; one that is back (or gone from the list) stops waiting.
    func retryRecovery(_ why: String) {
        retryRecoveryNow(why)
        applyRemembered(why)   // a screen that was awaiting recovery and is remembered is turned off again right when it is back
    }

    /// Screens awaiting recovery have their own back-off (the 1 s timer drives it), whether or not another screen is active:
    /// one that refuses must not wait for a screen notification that may never come. Same one-line-per-failure log as the
    /// no-screen-left restore.
    private func retryRecoveryNow(_ why: String, fromTimer: Bool = false) {
        awaitingRecovery = awaitingRecovery.filter { list.contains($0) }
        guard ownsLock, !awaitingRecovery.isEmpty, !restoring, !asleep() else { return }   // asleep: the wake retries (no log, no calls)
        recoveryRestore.run(fromTimer: fromTimer, now: ProcessInfo.processInfo.systemUptime, attempt: {
            restoring = true; defer { restoring = false }
            attemptLog = []
            for key in list.keys.reversed() where awaitingRecovery.contains(key) {
                if turnOn(key, byUser: false) == nil { awaitingRecovery.remove(key) }
            }
            let lines = attemptLog ?? []; attemptLog = nil
            if awaitingRecovery.isEmpty { lines.forEach { Log.write($0) }; return nil }
            let reason = lines.map { $0.replacingOccurrences(of: "display off: ", with: "") }.joined(separator: "; ")
            return "display off: \(awaitingRecovery.count) screen(s) still to bring back: \(reason)"
        }, write: { Log.write($0) })
        model?.syncPowerHotkey()
    }

    private func listenForQuit() {
        // The signal sources (SIGTERM, SIGINT, SIGHUP) are set up in VirtualScreens.listen and end in a normal quit.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScreenOff.restoringAtQuit = true; ScreenOff.shared.rememberAtQuit(); ScreenOff.shared.restoreAll("Daylit is quitting") }
        }
        // The displays woke (also from display sleep alone, which didWake does not cover): look again once they have settled.
        // Logout, restart and shutdown: seen before the terminate that follows.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            ScreenOff.endedByTheSystem = true
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            for t in [2.0, 8] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { ScreenOff.shared.screensChanged(why: "displays woke") } } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { ScreenOff.shared.screensChanged(why: "wake") } }
        }
    }

    /// The screen-change observer exists only while something is off.
    private func watch() {
        if list.isEmpty { lidTimer?.invalidate(); lidTimer = nil; noScreenRestore.trigger(); recoveryRestore.trigger() }
        else if lidTimer == nil {
            lidTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { _ = ScreenOff.shared.restoreIfNoScreenLeft("lid check", fromTimer: true); ScreenOff.shared.retryRecoveryNow("timer", fromTimer: true) } }
        }
        if list.isEmpty, remembered.isEmpty, let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        else if !list.isEmpty || !remembered.isEmpty, observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ScreenOff.shared.screensChanged(why: "display change") }
            }
        }
    }

    /// With nothing left that shows a picture (the others unplugged, or only the built-in panel behind a closed lid) every screen
    /// held off comes back at once, before the Mac sleeps with them off. DisplayOffFlow.mustRestoreAll is the rule.
    @discardableResult
    func restoreIfNoScreenLeft(_ why: String, fromTimer: Bool = false) -> Bool {
        guard ownsLock, !list.isEmpty, !restoring, DisplayOffFlow.mustRestoreAll(seen(), off: list.entries.count) else { return false }
        return noScreenRestore.run(fromTimer: fromTimer, now: ProcessInfo.processInfo.systemUptime, attempt: {
            attemptLog = []
            restoreAll("no other screen is left (\(why))")
            let lines = attemptLog ?? []; attemptLog = nil
            if list.isEmpty { lines.forEach { Log.write($0) }; return nil }
            // A screen that stayed off is now recovery's job: once another screen is active this restore no longer applies, and
            // recoveryRestore keeps retrying it with its own back-off.
            awaitingRecovery.formUnion(list.keys)
            // One line per failed attempt, without the trigger's name, so the same failure on the next try is a repeat.
            let reason = lines.filter { !$0.contains("bringing ") }.map { $0.replacingOccurrences(of: "display off: ", with: "") }.joined(separator: "; ")
            return "display off: no other screen is left and the restore failed: \(reason)"
        }, write: { Log.write($0) })
    }

    /// A screen macOS lists again is no longer off; with no active screen left everything comes back.
    func screensChanged(why: String) {
        defer { applyRemembered(why) }   // after anything cleared above (a recovered or reconciled screen), look at the remembered ones
        recoveryRestore.trigger()
        noScreenRestore.trigger()   // a real change (also while a restore runs): the restore may work now
        guard !list.isEmpty else { return }
        let s = seen()
        // While the displays sleep no screen is "active": that is not evidence that one is gone or back, so nothing is cleared,
        // restored or logged. The wake notification comes back here.
        guard !DisplayOffFlow.allAsleep(s) else { return }
        // One attempt per trigger: the restore above already tried every screen on the list, so the recovery retry and the second
        // look below would only repeat the same failed calls.
        let attempted = restoreIfNoScreenLeft(why)
        guard !list.isEmpty else { return }
        if !attempted { retryRecovery(why) }
        guard !list.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let settled = s.filter(\.active).map(\.uuid).filter { now - (since[$0] ?? -.infinity) > Self.grace }
        for e in list.reconcile(online: settled).reversed() { since[e.key] = nil; Log.write("display off: \(e.name) is back by itself (\(why))"); putMainBack(e) }
        persist(); watch()
        if !attempted { restoreIfNoScreenLeft(why) }
    }
}
