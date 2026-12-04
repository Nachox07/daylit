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
//    and the next launch turns those screens back on (a restart of the Mac brings them back by itself: the file then
//    carries an older boot time and is ignored);
//  - when no other screen is left (the others unplugged), everything comes back at once.
// A screen macOS lists again by itself (unplugged and plugged, woken) is forgotten after a 10 s grace.
// Rules and the list bookkeeping: DaylitCore/DisplayOff.swift (shared with Windows). Windows has no twin of this file:
// its own mechanism is in windows/App.cs and Displays.cs.
import AppKit
import CoreGraphics
import DaylitCore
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

    /// Enables or disables one display, for the login session. Nil when it worked, else what went wrong.
    static func set(_ id: CGDirectDisplayID, enabled: Bool) -> String? {
        guard let f = found else { return "this macOS has no SLSConfigureDisplayEnabled or CGSConfigureDisplayEnabled" }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else { return "CGBeginDisplayConfiguration failed" }
        let r = f.call(cfg, id, enabled)
        guard r == 0 else { CGCancelDisplayConfiguration(cfg); return "\(f.name) returned \(r)" }
        // Complete consumes the handle: a failure here is not cancelled.
        let c = CGCompleteDisplayConfiguration(cfg, .forSession)
        return c == .success ? nil : "CGCompleteDisplayConfiguration returned \(c.rawValue)"
    }
}

@MainActor final class ScreenOff: ObservableObject {
    static let shared = ScreenOff()

    @Published private(set) var list = DisplayOff.List()
    /// When each screen was turned off (system uptime): a screen still listed in the first seconds is not "back".
    private var since: [String: Double] = [:]
    private static let grace: Double = 10
    private var observer: NSObjectProtocol?
    private var restoring = false
    var answers: [String: TV.Answer] = [:]   // by request id, for the command line (ScreenOffCommand.swift)
    weak var model: Daylit?

    // MARK: the state file

    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Daylit/display-off.json")
    }

    /// Seconds since 1970 at which this start of the Mac happened.
    static var boot: Int {
        var tv = timeval(); var size = MemoryLayout<timeval>.size
        return sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 ? Int(tv.tv_sec) : 0
    }

    private func persist() {
        do {
            if list.isEmpty { try? FileManager.default.removeItem(at: Self.url); return }
            try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = DisplayOff.encode(list, boot: Self.boot) else { return }
            try data.write(to: Self.url, options: .atomic)
        } catch { Log.write("display off: could not write display-off.json: \(error.localizedDescription)") }
    }

    // MARK: reading the screens

    struct Seen { let id: CGDirectDisplayID; let uuid: String; let name: String; let builtIn: Bool; let main: Bool; let active: Bool }

    /// Every online screen that is not one of Daylit's virtual screens.
    func seen() -> [Seen] {
        var names: [CGDirectDisplayID: String] = [:]
        for s in NSScreen.screens { if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID { names[n] = s.localizedName } }
        let tv = TVMode.shared.displayID
        return onlineDisplays().compactMap { id in
            guard id != tv, !DLVirtualScreen.isDaylitScreen(id),
                  let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(), case let uuid = CFUUIDCreateString(nil, u) as String, !uuid.isEmpty else { return nil }
            let mirrored = CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
            return Seen(id: id, uuid: uuid, name: names[id] ?? "Screen", builtIn: CGDisplayIsBuiltin(id) != 0, main: CGDisplayIsMain(id) != 0,
                        active: CGDisplayIsActive(id) != 0 && !mirrored)
        }
    }

    /// Why this screen may not be turned off, or nil. Also when nothing may change the screens right now.
    func problem(_ uuid: String) -> String? {
        if let busy = busyReason() { return busy }
        let s = seen()
        guard let t = s.first(where: { $0.uuid == uuid }) else { return DisplayOffProblem.unknown.text }
        return DisplayOff.problem(target: uuid, builtIn: t.builtIn, isMain: t.main, active: s.filter(\.active).map(\.uuid), off: list.keys)?.text
    }

    /// Nothing else may be changing the screens: a layout trial, a resolution trial, TV mode, or a screen mirrored by Daylit.
    private func busyReason() -> String? {
        if SkyLight.found == nil { return "This macOS does not have the call Daylit needs for this, so nothing was changed." }
        if TVMode.shared.busy || model?.tvOn == true { return "TV mode is on. Turn it off first." }
        if ScreenLayouts.shared.busy || ScreenModes.shared.trials.needsTimer { return "A layout or resolution change is waiting for Keep. Answer it first." }
        if !ScreenLayouts.shared.turnedOff.isEmpty { return "A screen is mirrored by Daylit (Settings → Layouts). Turn it back on first." }
        return nil
    }

    // MARK: turning off and on

    /// A menu click has no other place to say why nothing happened.
    static func report(_ problem: String?) {
        guard let problem else { return }
        let a = NSAlert()
        a.messageText = "Daylit could not do that"
        a.informativeText = problem
        a.runModal()
    }

    /// Turns the picture of the screen off. Nil when done, else the reason it was not (also logged).
    @discardableResult func turnOff(_ uuid: String) -> String? {
        if let why = problem(uuid) { Log.write("display off: refused: \(why)"); return why }
        guard let t = seen().first(where: { $0.uuid == uuid }) else { return DisplayOffProblem.unknown.text }
        Log.write("display off: turning off \(t.name) (id \(t.id), \(uuid)) with \(SkyLight.found?.name ?? "?")")
        // The record goes to disk first: if Daylit dies right after the call, the next launch still knows what to bring back.
        let entry = DisplayOff.Entry(key: uuid, name: t.name, restore: String(t.id))
        list.turnedOff(entry); persist()
        if let err = SkyLight.set(t.id, enabled: false) {
            list.turnedOn(uuid); persist()
            let msg = "macOS refused: \(err). Nothing was changed."
            Log.write("display off: \(t.name) not turned off: \(err)")
            return msg
        }
        since[uuid] = ProcessInfo.processInfo.systemUptime
        Log.write("display off: \(t.name) turned off; its USB stays on. Daylit turns it back on when it quits")
        watch()
        return nil
    }

    /// Turns a screen back on. Nil when done, else why not.
    @discardableResult func turnOn(_ uuid: String) -> String? {
        guard let e = list.entry(uuid), let id = UInt32(e.restore) else { return DisplayOffProblem.unknown.text }
        Log.write("display off: turning \(e.name) back on (id \(id))")
        if let err = SkyLight.set(id, enabled: true) {
            Log.write("display off: \(e.name) did not come back: \(err)")
            return "macOS would not turn \(e.name) back on (\(err)). Unplugging it and plugging it in again, or logging out, brings it back."
        }
        list.turnedOn(uuid); since[uuid] = nil; persist()
        Log.write("display off: \(e.name) is back on")
        watch()
        return nil
    }

    /// The hotkey: any screen held off comes back; otherwise the screen with the active window goes off, when it may.
    func hotkey() {
        if let e = list.entries.first { _ = turnOn(e.key); return }
        let focused = Focus.screenID().flatMap { f in seen().first { $0.id == f } }
        guard let t = focused, turnOff(t.uuid) == nil else { NSSound.beep(); return }
    }

    /// Everything Daylit turned off comes back. At quit and when no screen is left. A screen that will not come back stays
    /// in the file for the next launch.
    func restoreAll(_ why: String) {
        guard !list.isEmpty, !restoring else { return }
        restoring = true; defer { restoring = false }
        Log.write("display off: bringing \(list.entries.count) screen(s) back (\(why))")
        for e in list.entries { _ = turnOn(e.key) }
        if !list.isEmpty { Log.write("display off: \(list.entries.map(\.name).joined(separator: ", ")) did not come back; the next launch tries again") }
    }

    // MARK: at launch, and while something is off

    /// At launch: the screens a crashed or killed Daylit left off in this login session come back.
    func recover() {
        listenForQuit()
        guard let data = try? Data(contentsOf: Self.url), !data.isEmpty else { return }
        guard let entries = DisplayOff.decode(data, boot: Self.boot) else {
            Log.write("display off: display-off.json is unreadable, ignored")
            try? FileManager.default.removeItem(at: Self.url)
            return
        }
        if entries.isEmpty { try? FileManager.default.removeItem(at: Self.url); return }   // from before the last restart
        let online = Set(seen().map(\.uuid))
        Log.write("display off: an earlier Daylit left \(entries.count) screen(s) off; bringing them back")
        for e in entries {
            if online.contains(e.key) { Log.write("display off: \(e.name) is already back"); continue }
            list.turnedOff(e)
            _ = turnOn(e.key)
        }
        persist()
    }

    private func listenForQuit() {
        // The signal sources (SIGTERM, SIGINT, SIGHUP) are set up in VirtualScreens.listen and end in a normal quit.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScreenOff.shared.restoreAll("Daylit is quitting") }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { ScreenOff.shared.screensChanged(why: "wake") } }
        }
    }

    /// The screen-change observer exists only while something is off.
    private func watch() {
        if list.isEmpty, let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        else if !list.isEmpty, observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ScreenOff.shared.screensChanged(why: "display change") }
            }
        }
    }

    /// A screen macOS lists again is no longer off; with no active screen left everything comes back.
    func screensChanged(why: String) {
        guard !list.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let s = seen()
        let settled = s.map(\.uuid).filter { now - (since[$0] ?? -.infinity) > Self.grace }
        for e in list.reconcile(online: settled) { since[e.key] = nil; Log.write("display off: \(e.name) is back by itself (\(why))") }
        persist(); watch()
        if DisplayOff.mustRestoreNow(active: s.filter(\.active).count, off: list.entries.count) { restoreAll("no other screen is left") }
    }
}
