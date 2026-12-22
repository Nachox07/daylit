// The app's state and the tick: reads the monitors, asks the source, applies the decisions from DaylitCore.
import SwiftUI
import AppKit
import ServiceManagement
import DaylitCore

@MainActor final class Daylit: ObservableObject {

    @Published var mons: [Mon] = []
    @Published var builtIn: BuiltIn?     // lid open: manual slider only (config "builtIn": false hides it)
    var draggingBuiltIn = false
    @Published var source: Source = .off
    @Published var auto = UserDefaults.standard.object(forKey: "auto") as? Bool ?? true
    @Published var detail = ""          // one line under the Automatic switch
    /// TV mode (TVMode.swift): no automatic work at all; the monitors are mirrored onto the TV's screen.
    @Published var tvOn = false
    /// The hardware levels from before TV mode dimmed the monitors, by monitor key, until a tick puts them back.
    /// Saved, so a Daylit that quit or crashed during TV mode still puts them back when it starts again.
    private var tvRecovery: TV.BrightnessRecovery = {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "tvSaved"), let saved = try? PropertyListDecoder().decode(TV.BrightnessRecovery.self, from: data) { return saved }
        return TV.BrightnessRecovery(levels: defaults.dictionary(forKey: "tvSaved") as? [String: Int] ?? [:])
    }() {
        didSet {
            guard tvRecovery != oldValue else { return }
            if tvRecovery.levels.isEmpty { UserDefaults.standard.removeObject(forKey: "tvSaved") }
            else if let data = try? PropertyListEncoder().encode(tvRecovery) { UserDefaults.standard.set(data, forKey: "tvSaved") }
        }
    }
    /// Software-only dimming uses the colour tables, which macOS restores when Daylit exits.
    private var tvSoftwareRecovery: [String: Double] = [:]
    var hasTVBrightnessToRestore: Bool { !tvRecovery.levels.isEmpty || !tvSoftwareRecovery.isEmpty }
    @Published var lightStatus: String?  // the daylight sensor's state, for the Settings window
    @Published var problem: String? {   // config / connection problem, shown as a caption
        didSet { if problem != LocalNetworkBlock.message { localNetworkBlocked = false } }   // Open Settings only under its own message
    }
    @Published var localNetworkBlocked = false   // the problem is macOS's Local Network permission: the panel offers Open Settings
    @Published var accessibilityNeeded = false   // brightness keys wait for Accessibility permission: the panel explains and offers Allow Brightness Keys…
    @Published var accessibilityHintDismissed = UserDefaults.standard.bool(forKey: "accessibilityHintDismissed")
    /// The Home Assistant address or token name changed underneath (iCloud, a hand edit): the panel asks before the
    /// token goes there (DaylitCore.TokenDestinationRule). nil: nothing to ask, or "Not now" for the hour.
    @Published var tokenQuestion: String?
    /// The destination held back and already logged, and the one "Not now" was chosen for, and when.
    var tokenHeld: TokenDestination?
    var tokenDismissed: TokenDestination?
    var tokenDismissedAt: Date?
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var pauseOnBattery = true
    @Published var hasBattery = Power.hasBattery
    @Published var onBattery = Power.onBattery
    @Published var lookOn = UserDefaults.standard.bool(forKey: "autoLook")   // off by default on the Mac
    @Published var dark = false
    /// "Sync monitors": moving one external monitor moves the others, keeping their offsets.
    @Published var sync = UserDefaults.standard.bool(forKey: "syncMonitors")
    /// A newer release (DaylitCore.UpdateCheck): whether the panel shows its line, with its What's new list open,
    /// and what a check from the gear menu found when there is nothing to show ("You're up to date").
    @Published var update: UpdateCheck.Available?
    @Published var updateShown = false
    @Published var updateExpanded = false
    @Published var updateNote: String?
    /// Installed with Homebrew: the line shows the brew command instead of Download.
    var homebrew = UpdateCheck.isHomebrew(bundlePath: Bundle.main.bundlePath)
    var updateLastCheck: Date?
    var updateLastError: String?, updateLoggedAt: Date?
    var updateNoteClear: Task<Void, Never>?
    @Published var live: LiveInputs?     // the last tick's blind, lights, clouds and hand-set distances, for the Settings chart
    var syncOffsets: SyncOffsets = {
        guard let d = UserDefaults.standard.data(forKey: "syncOffsets"), let o = try? JSONDecoder().decode(SyncOffsets.self, from: d) else { return SyncOffsets() }
        return o
    }()
    /// Hand-set state kept across restarts (DaylitCore.SavedHolds), so a restart doesn't jump the monitors.
    var holds: SavedHolds = {
        guard let d = UserDefaults.standard.data(forKey: "holds"), let h = try? JSONDecoder().decode(SavedHolds.self, from: d) else { return SavedHolds() }
        return h
    }()
    /// A change of levels to offer in the panel (DaylitCore.Suggest), and why the last Apply failed.
    @Published var suggestion: Suggestion?
    @Published var suggestError: String?
    /// Hand changes waiting to settle, and the settled ones (corrections.json, this Mac only).
    var recorder = Recorder()
    var corrections: [Sample] = []
    /// Work the suggestion out again at the end of the next tick (start, reload, a new sample, Apply, Not now).
    var suggestDirty = true
    /// When time alone changes the suggestion (Suggest.nextChange): a sample aging out, a "Not now" ending.
    var suggestNext: Double?
    /// Bumped by Apply and Not now. updateSuggestion drops its result when it changed during its Home
    /// Assistant reads, so a card the user already handled does not come back.
    var suggestEpoch = 0
    /// Per monitor, bumped where Apply clears its hand-set offset. The tick copies a monitor's hold state, awaits
    /// the write, then stores the state back: if this changed meanwhile, the copy still has the offset Apply just
    /// cleared, so the tick clears it again in its own result (and carries on normally) instead of restoring it.
    var offsetCleared: [String: Int] = [:]
    /// input_number min/max/step per entity, kept until the config reloads (a failed read is not kept).
    var stepCache: [String: NumberStep] = [:]
    /// Entities Home Assistant answered for without min/max/step: not asked again until the config reloads.
    var notNumber: Set<String> = []
    /// What the last suggestion was worked out from: each monitor's levels, and whether Home Assistant answered.
    var suggestLevels: [String: [Double]] = [:]
    var suggestFromHA: Bool?
    /// "Not now": per monitor key, no suggestion until then (Unix seconds).
    var suggestDismissed: [String: Double] = UserDefaults.standard.dictionary(forKey: "suggestDismissed") as? [String: Double] ?? [:]
    var lookDark: Bool?
    var look = LookRule()          // light/dark decision with hysteresis (DaylitCore)
    /// On battery with the pause switch on: no automatic work at all (sliders and keys still work).
    var paused: Bool { pauseOnBattery && hasBattery && onBattery }
    var config = Config()
    var configProblem: String?
    /// "Keep settings in iCloud Drive" (UserDefaults: it cannot live in the file it moves).
    @Published var iCloudOn = UserDefaults.standard.bool(forKey: ConfigLocation.defaultsKey)
    @Published var iCloudNote: String?   // what turning it on or off did, or why it could not
    /// The last config that loaded, kept while the file is broken or still downloading from iCloud.
    var lastGood: Config?
    /// The file as last loaded: a change (here, or another Mac through iCloud) reloads on the next check.
    var configStamp: ConfigLocation.Stamp?
    var dragging: Set<CGDirectDisplayID> = []
    let ddcQ = DispatchQueue(label: "ddc")
    /// Slider and key values for DDC monitors: the newest one waiting, and the monitors with a write under way.
    /// One write at a time per monitor, always the newest value, so the screen follows a drag as fast as DDC allows.
    var ddcWant: [CGDirectDisplayID: Int] = [:]
    var ddcBusy: Set<CGDirectDisplayID> = []
    var busy = false, again = false, wasHere = true
    var generation = 0
    var lastTick = Date.distantPast
    var timer: Timer?
    var screenDebounce: DispatchWorkItem?
    /// Push updates from Home Assistant (on unless homeAssistant.push is false): says when to tick. Created on first use, so previews have none.
    lazy var push = PushClient(tick: { [weak self] in self?.refresh() }, recovered: { [weak self] in self?.publishAgain(); self?.refresh() }, lastTick: { [weak self] in self?.lastTick ?? .distantPast },
                                 daylightLimit: { [weak self] in PushRule.daylightLimit(onBattery: Power.onBattery, tuning: self?.config.tuned ?? Tuning()) })

    /// A model with fixed state and no side effects (no displays, keys, timers or network): snapshots.
    init(preview: Void) {}

    init() {
        corrections = Self.loadCorrections()
        reload()
        if ProcessInfo.processInfo.environment["DAYLIT_NO_KEYS"] != "1" { Keys.shared.start(self) }   // tests: no key tap
        HotKeys.shared.start({ [weak self] up, fine in self?.hotkey(up: up, fine: fine) }, theme: { [weak self] in self?.toggleDark() },
                            input: { [weak self] in self?.inputHotkey() },
                            fixed: { [weak self] id in if id == 9 { self?.turnOffHotkey() } else if id == 10 { ScreenOff.shared.sleepHotkey() } else if id == 11 { UsbSwitchController.shared.request(on: nil) } else { self?.volumeHotkey(up: id == 7) } })
        // A cheap check every 5 s; the real work runs every 30 s (120 s on battery) or on an event.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in Task { @MainActor in self.check() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                log("wake"); for i in self.mons.indices { self.mons[i].lastSet = nil }   // as after idle
                self.syncHACheck()   // an outage deadline that passed during the sleep is checked at once
                VolumeState.attempts.removeAll()   // a wake may have changed which computer a monitor shows: volume is probed afresh
                try? await Task.sleep(nanoseconds: 3_000_000_000); self.redetect(); self.push.reconnect("wake") }
        }
        // Quit puts the display's colour tables back at once (macOS also does when the process ends, crash included).
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Gamma.restoreAll()
                // A signal, an update restart or a logout is not the user's Quit: the next launch writes the saved choice again, so
                // putting the profile back now would only flash the screen. The records stay for the next Quit or a cleared choice.
                if ScreenOff.userQuit { self.restoreColorAtQuit() } else { Log.write("color: profiles left as they are (the system ended Daylit); records kept") }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in self.screensChanged(); TVMode.shared.screensChanged() }
        }
        startUpdateChecks()
    }

    // MARK: setup

    func reload() {
        let p = Config.path
        if ConfigLocation.state(of: p) == .evicted {
            // iCloud Drive removed the file from this Mac to save space: ask for it back.
            do { try FileManager.default.startDownloadingUbiquitousItem(at: p); Log.write("config: downloading from iCloud Drive") }
            catch { Log.write("config: iCloud Drive download did not start: \(error.localizedDescription)") }
        }
        configStamp = ConfigLocation.stamp(of: p)
        let (c, err, kept) = Config.reload(from: p, lastGood: lastGood)
        if !kept && ConfigLocation.state(of: p) == .present { lastGood = c }
        if kept { Log.write("config: keeping the last settings that loaded") }
        // A removed or changed entity (or another Home Assistant) must not keep its last state alive through an outage.
        let (was, now) = (config.homeAssistant, c.homeAssistant)
        if HACacheRule.stale(oldURL: was?.url, newURL: now?.url, oldEntity: was?.cover, newEntity: now?.cover) { lastHAPos = nil }
        config = c
        pauseOnBattery = UserDefaults.standard.object(forKey: "pauseOnBattery") as? Bool ?? c.pauseOnBattery ?? true
        lookDark = nil; look = LookRule()
        // A suggestion worked out under the old config must not be applied under the new one.
        suggestDirty = true; stepCache = [:]; notNumber = []; suggestEpoch += 1; suggestion = nil; suggestError = nil
        let (src, srcErr) = c.resolvedSource()
        source = src
        if HACacheRule.outageStale(oldURL: was?.url, newURL: now?.url, fromHA: src == .homeAssistant) { haDownSince = nil; haLoggedAt = nil; lastHAError = nil }
        // Outside Home Assistant mode the local Automatic setting decides again, not the switch HA last gave
        // (as on Windows); in it, the next tick takes HA's switch.
        if src != .homeAssistant { auto = UserDefaults.standard.object(forKey: "auto") as? Bool ?? true }
        UsbSwitchController.shared.configure(c.usbSwitch)
        AudioController.shared.configure(c.audio)
        let ddcNote = DDC.configure(c.ddcTool)
        if let ddcNote { log(ddcNote) }
        configProblem = err ?? srcErr ?? ddcNote   // shown in the panel too: an ignored ddcTool is easy to miss in the file
        problem = configProblem
        HAClient.clearTokenCache()
        tokenQuestion = nil   // the next tick asks again if the new config's address is still not approved
        log("config \(p.path): source=\(src) problem=\(configProblem ?? "none")")
        if src == .sun, let l = c.location {
            log(String(format: "sun elevation now %.2f° at %.3f, %.3f", solarElevation(latitude: l.latitude, longitude: l.longitude), l.latitude, l.longitude))
        }
        // DDC gets another chance, unless the monitor's config still asks for software brightness: its decision is kept,
        // so a reload does not give seconds of full light or wipe a hand-set level.
        for i in mons.indices where !(mons[i].ddcGaveUp && config.monitor(for: mons[i].name)?.softwareDim == true) {
            mons[i].ddcGaveUp = false; mons[i].readFails = 0
        }
        haCheck?.invalidate()   // a check set under the old config; the reload's own tick sets it again if it still applies
        _ = lastHAAuto          // taken over now, while the config still names the server it was saved on (HACacheRule.lastAuto)
        redetect()
        syncPush(force: true)   // a reload rebuilds the entity list and resubscribes
        refreshUpdateLine()     // checkUpdates turned off hides the line
    }

    /// Opens or closes the push socket for the current config, source, pause, Automatic and monitors (PushRule.wanted).
    func syncPush(force: Bool = false) {
        guard PushRule.wanted(push: config.homeAssistant?.push, source: source, paused: paused, auto: auto, hasMonitors: !mons.isEmpty),
              let ha = config.homeAssistant, let url = PushRule.socketURL(ha.url ?? ""),
              TokenGate.allows(ha) else { push.update(nil); return }   // a changed address waits for Use in the panel
        push.update(.init(url: url, haURL: ha.url ?? "", tokenName: HAConfig.resolvedTokenName(ha), entities: PushRule.entities(config),
                          daylight: ha.light), force: force)
    }

    func screensChanged() {
        screenDebounce?.cancel()
        let w = DispatchWorkItem { Task { @MainActor in self.redetect() } }
        screenDebounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// Rebuilds the monitor list from the connected displays, keeping per-monitor state where possible.
    func redetect() {
        generation += 1
        Gamma.resume()
        let old = Dictionary(mons.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        // After a display change or wake macOS may have reset the colour tables, or not: put them back to the system's
        // and dim again below, so the saved originals are never already-dimmed tables.
        let dimmed = Dictionary(mons.filter { $0.softFactor < 1 }.map { ($0.uuid, ($0.softFactor, $0.control)) }, uniquingKeysWith: { a, _ in a })
        Gamma.restoreAll()
        mons = externalScreens().map { s in
            let cfg = config.monitor(for: s.name)
            var control: Control
            let nativeOK = Native.usable(s.id)
            switch cfg?.control {
            case "native": control = .native
            case "ddc": control = .ddc
            default: control = nativeOK ? .native : DDC.available ? .ddc : .none
            }
            // No hardware control and no HDR (colour tables do nothing in HDR): the picture is all that can be dimmed.
            let hdr = Gamma.isHDR(s.id)
            let noHardware = control == .none || (control == .native && !nativeOK)
            var soft = noHardware && !hdr
            let gaveUp = old[s.uuid]?.ddcGaveUp == true && control == .ddc && !hdr   // DDC did not answer before: stay on software until a reload
            if gaveUp { soft = true }
            if soft && cfg?.softwareDim == true { control = .software }
            var m = Mon(id: s.id, uuid: s.uuid, name: s.name, label: cfg?.label ?? s.name, control: control,
                        day: cfg?.day ?? 70, blindDown: cfg?.blindDown ?? 40, night: cfg?.night ?? 20, ha: cfg?.homeAssistant)
            m.softwareCapable = soft
            m.softwareDimWanted = cfg?.softwareDim == true
            m.ddcGaveUp = gaveUp && control == .software
            m.contrast = cfg?.contrast
            m.colorProfile = cfg?.colorProfile; m.colorProfileDark = cfg?.colorProfileDark; m.colorByAppearance = cfg?.colorByAppearance ?? false
            m.inputs = cfg?.inputs ?? []
            m.switchTo = cfg?.switchTo?.value
            m.nightLights = cfg?.nightLights
            m.warmth = Warmth.effective(cfg?.warmth); m.warmthNightOnly = cfg?.warmthNightOnly == true
            if m.warmth > 0, let o = old[s.uuid], o.warmth > 0 { m.warmDegree = o.warmDegree }   // the glide goes on from where it was
            // Colour tables do nothing in HDR: there the scale is the hardware level only.
            if control == .native || control == .ddc, DimBelow.effective(cfg?.dimBelow) > 0 {
                if hdr { if old[s.uuid]?.dimBelow != 0 { Log.write("display: \(m.label) is in HDR, so dimming below the minimum is off for it") } }
                else { m.dimBelow = DimBelow.effective(cfg?.dimBelow) }
            }
            // A factor is kept only in the mode it was set in: the tables went back to the system's above, and a monitor
            // that leaves software mode (or changes what its scale means) is not dimmed again.
            m.softFactor = dimmed[s.uuid].flatMap { $0.1 == control && (control == .software || m.dimBelow > 0) ? $0.0 : nil } ?? 1
            m.haURL = config.homeAssistant?.url
            if control == .ddc { m.level = 50 }   // a starting guess until the monitor reports (or a write sets it)
            if control == .software { m.noControl = nil }
            else if control == .native && !nativeOK {
                m.noControl = "No brightness control right now. Turn on HDR for this display, or DDC/CI in its menu."
            } else if control == .none {
                m.noControl = "No brightness control. Turn on HDR for this display, or DDC/CI in its menu (\(DDC.hint))."
            }
            if let o = old[s.uuid] {
                m.level = o.level
                // Another "set" helper, or another Home Assistant: its current value is not a command (HACacheRule).
                if !HACacheRule.stale(oldURL: o.haURL, newURL: m.haURL, oldEntity: o.ha?.set, newEntity: m.ha?.set) {
                    m.remoteSeen = o.remoteSeen; m.remoteValue = o.remoteValue
                }
                if HACacheRule.stale(oldURL: o.haURL, newURL: m.haURL, oldEntity: levelsKey(o.ha), newEntity: levelsKey(m.ha)) {
                    lastHALevels[s.uuid] = nil   // the old helpers' row must not stand in for the new ones during an outage
                }
                m.volume = o.volume; m.volumeMax = o.volumeMax   // the speakers do not depend on the brightness control
                // The scale means something else with another control or another dimBelow: what was held on it is gone.
                if o.control == control && o.dimBelow == m.dimBelow {
                    m.lastSet = o.lastSet; m.lastTarget = o.lastTarget; m.offset = o.offset; m.offsetSun = o.offsetSun; m.offsetAt = o.offsetAt
                    m.published = o.published; m.readState = o.readState; m.applied = o.applied
                }
                else {
                    // Another control reads on its own scale: the new reading is not a level set by hand.
                    Log.write("control: \(m.label) now uses \(control.rawValue) (was \(o.control.rawValue))")
                }
            }
            else if let h = holds.restore(key: s.uuid, now: Date().timeIntervalSince1970, maxAge: config.tuned.manualKeepHours * 3600) {
                m.lastSet = h.lastSet; m.lastTarget = h.lastTarget; m.offset = h.offset; m.offsetSun = h.offsetSun; m.offsetAt = h.offsetAt
            }
            if control == .native, let v = Native.get(s.id) { m.level = Double(DimBelow.scale(hardware: v, factor: m.softFactor, dimBelow: m.dimBelow)) }
            // After a restart the picture is at full light, but the saved hold remembers the level last set: put it back, or the
            // first reading would look like a change by hand.
            if control == .software, old[s.uuid] == nil, let l = SoftDim.startLevel(lastSet: m.lastSet) {
                m.softFactor = SoftDim.factor(scale: Double(l), depth: SoftDim.maxDepth)
            }
            if control == .software { m.level = Double(SoftDim.scale(factor: m.softFactor, depth: SoftDim.maxDepth)) }
            if old[s.uuid] == nil { Log.write("display: \(m.label) (\(s.name)) via \(control.rawValue)" + (m.noControl != nil ? ", no brightness control right now" : "")) }
            else if old[s.uuid]?.noControl != m.noControl {
                Log.write("control: \(m.label) " + (m.noControl == nil ? "brightness control is back (\(control.rawValue))" : "has no brightness control right now"))
            }
            log("display \"\(s.name)\" id=\(s.id) uuid=\(s.uuid) control=\(control.rawValue)\(cfg != nil ? " (config \"\(cfg!.match)\")" : "")")
            return m
        }
        if mons.isEmpty { log("no external displays") }
        // A monitor's cached Home Assistant row goes with it, as on Windows: when it comes back its helpers may have
        // changed, and with nothing to compare them against the old row could stand in for the new ones.
        let present = Set(mons.map(\.uuid))
        lastHALevels = lastHALevels.filter { present.contains($0.key) }
        for k in recorder.pending.keys where !present.contains(k) { recorder.drop(k) }   // an unplugged monitor's change did not hold
        builtIn = config.builtIn == false ? nil : builtInScreen()
        HotKeys.shared.inputWanted = mons.contains { InputRule.target(switchTo: $0.switchTo, in: inputChoices($0)) != nil }
        HotKeys.shared.registerInput()
        probeVolume()
        syncVolumeHotkeys()
        syncPowerHotkey()
        // Dim again what was dimmed. A refused write leaves the picture undimmed, and the level says so.
        for i in mons.indices where mons[i].softFactor < 1 {
            let f = mons[i].softFactor
            if Gamma.apply(mons[i].id, factor: f) { continue }
            Log.write("display: \(mons[i].label) did not take software dimming after the change; it shows its lowest level for now")
            mons[i].softFactor = 1; mons[i].lastSet = nil
            mons[i].level = mons[i].control == .software ? 100 : Double(DimBelow.scale(hardware: 0, factor: 1, dimBelow: mons[i].dimBelow))
        }
        applyWarmth(seconds: 0)   // the tables were put back above: warmth goes on again where the glide was
        applyContrast()
        applyColor()
        // Profiles installed since the last scan are found: the scan runs in the background and applies again when done.
        ColorProfiles.refresh { [weak self] in Task { @MainActor in self?.applyColor() } }
        refresh()
    }

    /// Quit puts back the profile Daylit changed on each display. A display that is gone, or that ColorSync does not answer
    /// for, keeps its record: the next launch (or the next check with the choice cleared) tries again. The next launch writes
    /// the saved choice again, as it does at every start.
    func restoreColorAtQuit() {
        for uuid in ColorProfiles.pendingUUIDs() {
            let label = mons.first { $0.uuid == uuid }?.label ?? "a display"
            switch ColorProfiles.restore(uuid: uuid) {
            case .done: Log.write("color: \(label) profile put back at quit")
            case .retryLater: Log.write("color: \(label) profile not put back at quit (display not readable); kept for the next launch")
            case .failed(let why): Log.write("color: \(label) profile not put back at quit: \(why); kept for the next launch")
            }
        }
    }

    /// The color profile each display should have now (ColorRule): written when its choice is new for this stretch of
    /// light or dark mode, never over a change made by hand in the same stretch. Local to this Mac, so it does not wait
    /// for the user to be back, and it runs with no source and on battery too. What was settled is kept by display (its
    /// UUID) for the whole run, so a monitor that is unplugged and plugged back in the same stretch is not written over.
    func applyColor() {
        // A config that did not parse has no monitors: that is not the user clearing their choices, so nothing is touched
        // (no restore, no bookkeeping) until a file parses again.
        if Config.isUnreadable(configProblem) { return }
        let dark = Appearance.isDark
        for i in mons.indices {
            let m = mons[i]
            // The whole profile choice is cleared (a dark one counts only with the switch on): put back what Daylit changed.
            if !m.colorRestoreFailed, ColorRule.profileCleared(profile: m.colorProfile, darkProfile: m.colorProfileDark, byAppearance: m.colorByAppearance),
               ColorProfiles.hasUndo(uuid: m.uuid) {
                switch ColorProfiles.restore(uuid: m.uuid) {
                case .done: colorChangedAt[m.uuid] = Date(); Log.write("color: \(m.label) profile put back")
                case .retryLater: break   // ColorSync did not answer: the record stays and the next check asks again
                case .failed(let why):
                    mons[i].colorRestoreFailed = true
                    Log.write("color: \(m.label) could not put its profile back: \(why)")
                }
            }
            let target = ColorRule.choice(profile: m.colorProfile, preset: nil, darkProfile: m.colorProfileDark, darkPreset: nil,
                                          byAppearance: m.colorByAppearance, dark: dark).profile
            let period = ColorRule.period(byAppearance: m.colorByAppearance, dark: dark)
            var seen = colorSeen[m.uuid] ?? ColorRule.Seen()
            seen = ColorRule.settledAfterEmpty(target: target, seen: seen, period: period)
            colorSeen[m.uuid] = seen
            guard let target, ColorRule.isFresh(target: target, seen: seen, period: period) else { continue }
            let settled = ColorRule.Seen(period: period, target: target)
            if m.colorFailed == settled { continue }
            switch ColorRule.decide(target: target, current: ColorProfiles.current(m.id), seen: seen, period: period) {
            case .skip: break
            case .record: colorSeen[m.uuid] = settled
            case .write:
                // The installed profiles come from a cache refreshed in the background, never a scan on the main thread.
                guard let list = ColorProfiles.cached() else {
                    ColorProfiles.refresh { [weak self] in Task { @MainActor in self?.applyColor() } }
                    continue
                }
                switch ColorProfiles.set(target, uuid: m.uuid, installed: list) {
                case .done:
                    colorSeen[m.uuid] = settled
                    colorChangedAt[m.uuid] = Date()
                    Log.write("color: \(m.label) set to \"\(target)\"" + (m.colorByAppearance ? " (\(dark ? "dark" : "light") mode)" : ""))
                case .missing:
                    // Right after login ColorSync may still be filling its list: look again at the next checks (every 5 s)
                    // before giving up, and give up for this display until the next display change, wake or reload.
                    ColorProfiles.refresh()
                    mons[i].colorMissing += 1
                    if mons[i].colorMissing >= 6 {
                        mons[i].colorFailed = settled
                        Log.write("color: \(m.label) did not take \"\(target)\": profile is not installed")
                    }
                case .refused(let why):
                    // Not recorded as settled, and not tried again until the next display change, wake or reload.
                    Log.write("color: \(m.label) did not take \"\(target)\": \(why)")
                    mons[i].colorFailed = settled
                }
            }
        }
    }

    /// The sun's elevation for warmth: from the configured location (the same sun as the brightness), else from Home
    /// Assistant's last answer if it is less than an hour old. nil = no signal: the warmth stays where it is.
    func warmElevation() -> Double? {
        Warmth.elevation(location: config.location.map { solarElevation(latitude: $0.latitude, longitude: $0.longitude) },
                         home: lastHAElev?.value, homeAge: lastHAElev.map { Date().timeIntervalSince($0.at) })
    }

    /// Evening warmth (Warmth): each monitor with `warmth` set glides toward the amount the sun's elevation gives, and the colour
    /// tables are written with the dim factor in force (Gamma has one owner of the tables). A monitor with warmth off is never
    /// touched; one in HDR gets none (colour tables do nothing there) and is put back. `seconds` is the time since the last
    /// call, which sets how far the glide may move (0 after a display change or wake: the tables are written where it was).
    func applyWarmth(seconds: Double? = nil) {
        guard mons.contains(where: { $0.warmth > 0 || $0.warmDegree > 0 || !Gamma.isNeutral(Gamma.tint($0.id)) }) else { return }   // nothing warm: no work
        let now = Date()
        let dt = seconds ?? min(10, max(0, now.timeIntervalSince(lastWarmAt ?? now)))
        lastWarmAt = now
        let elev = mons.contains(where: { $0.warmth > 0 }) ? warmElevation() : nil
        for i in mons.indices {
            let m = mons[i]
            let wasWarm = m.warmDegree > 0 || !Gamma.isNeutral(Gamma.tint(m.id))
            if m.warmth == 0 && !wasWarm { continue }   // off: never touched
            let hdr = Gamma.isHDR(m.id)
            if hdr {
                if wasWarm {
                    if !Gamma.isNeutral(Gamma.tint(m.id)) { _ = Gamma.setTint(m.id, Gamma.neutral) }
                    mons[i].warmDegree = 0; mons[i].warmWritten = 0
                    Log.write("display: \(m.label) is in HDR, so evening warmth is off for it")
                }
                continue
            }
            let target: Double
            if m.warmth == 0 { target = 0 }
            else if let elev { target = Warmth.degree(strength: m.warmth, amount: Warmth.amount(elevation: elev, nightOnly: m.warmthNightOnly)) }
            else { target = m.warmDegree }
            let next = Warmth.step(current: m.warmDegree, target: target, seconds: dt)
            mons[i].warmDegree = next
            // Written when it moved enough, and again when the tables were put back under it (a display change, a wake).
            guard Warmth.shouldWrite(next: next, written: m.warmWritten, held: Gamma.installed(m.id), tintHeld: !Gamma.isNeutral(Gamma.tint(m.id))),
                  Warmth.retryDue(failedAt: m.warmFailedAt, now: now.timeIntervalSince1970) else { continue }
            // Only over tables that were just read back as Daylit's own: a step written over a table that could not be read (or a
            // profile's new one) would make the old table the one that comes back.
            if Gamma.installed(m.id), Gamma.installedMatches(m.id, factor: m.softFactor) != true { continue }
            let t = next > 0 ? Warmth.factors(degree: next) : Gamma.neutral
            if Gamma.setTint(m.id, t) { mons[i].warmWritten = next; mons[i].warmFailedAt = nil; continue }
            // Refused: what is on the display is what was there (or nothing): the record says so, and it is tried again in a
            // minute, so a sunrise still clears a warmth that stayed on.
            if mons[i].warmFailedAt == nil { Log.write("display: \(m.label) did not take evening warmth; trying again every minute") }
            mons[i].warmFailedAt = now.timeIntervalSince1970
            if Gamma.isNeutral(Gamma.tint(m.id)) { mons[i].warmWritten = 0 }
        }
    }

    /// A DDC monitor that never answers, with `softwareDim` on: the picture is all that can be dimmed. Stays until a config reload.
    func fallBackToSoftware(_ i: Int) {
        Gamma.restore(mons[i].id)   // a picture factor on the hardware scale (dimBelow) means nothing on this one
        mons[i].control = .software; mons[i].softwareCapable = true; mons[i].ddcGaveUp = true
        mons[i].dimBelow = 0; mons[i].softFactor = 1; mons[i].noControl = nil
        mons[i].lastSet = nil; mons[i].lastTarget = nil; mons[i].offset = nil; mons[i].offsetSun = nil; mons[i].offsetAt = nil
        mons[i].level = 100
        Log.write("display: \(mons[i].label) does not answer DDC; software brightness takes over")
    }

    /// Another program may have replaced the colour tables (a profile loader, night shift): where the tables in force are
    /// not the ones Daylit set, set them again; where that fails, the monitor shows its full picture and says so.
    func verifyPictures() {
        for i in mons.indices where (mons[i].softFactor < 1 || mons[i].warmWritten > 0) && !Gamma.isHDR(mons[i].id) {
            if Gamma.installedMatches(mons[i].id, factor: mons[i].softFactor) != false { continue }   // matches, or could not be read: nothing to adopt
            // A change of colour profile by Daylit resets the tables: that is not another program's doing.
            let ours = colorChangedAt[mons[i].uuid].map { Date().timeIntervalSince($0) < 60 } ?? false
            switch Gamma.adoptForeign(mons[i].id, factor: mons[i].softFactor, ours: ours) {
            case .adopted:
                Log.write("display: \(mons[i].label) had its colour tables " + (ours ? "reset by the colour profile change" : "changed by another program") + "; they are now its original and Daylit's dimming and warmth go on top")
                continue
            case .stopped:
                Log.write("display: \(mons[i].label) had its colour tables changed again by another program within 10 minutes; software dimming is off for it until a display change or reload")
            case .failed:
                Log.write("display: \(mons[i].label) had its colour tables changed by another program and Daylit could not set its own again")
            }
            if mons[i].warmWritten > 0 { mons[i].warmWritten = 0; mons[i].warmFailedAt = Date().timeIntervalSince1970 }   // the same went for the warmth: not fought over
            mons[i].softFactor = 1; mons[i].lastSet = nil
            mons[i].level = mons[i].control == .software ? 100 : Double(DimBelow.scale(hardware: 0, factor: 1, dimBelow: mons[i].dimBelow))
        }
    }

    /// The configured contrast, written once per redetect (start, reload, display change, wake), ahead
    /// of the tick's brightness read on the same serial DDC queue. Never on the regular tick. An idle Mac
    /// leaves it for when the user is back: the monitor may be showing another computer.
    func applyContrast() {
        guard idleSeconds() < config.tuned.idleSeconds else { return }
        for i in mons.indices {
            let m = mons[i]
            guard let v = ContrastRule.toWrite(configured: m.contrast, ddc: m.control == .ddc, written: m.contrastSet) else { continue }
            mons[i].contrastSet = v   // a refused write is logged, and tried again at the next redetect
            let uuid = m.uuid, label = m.label
            ddcQ.async {
                let ok = DDC.setContrast(uuid, v)
                Log.write(ok ? "contrast: \(label) set to \(v)"
                             : "display: \(label) did not take contrast \(v); trying again after the next display change, wake or reload")
            }
        }
    }

    // MARK: actions

    /// Run a tick now (or right after the current one).
    func refresh() {
        if busy { again = true; return }
        Task { await tick() }
    }

    func check() {
        if Appearance.isDark != dark { dark = Appearance.isDark }
        // One stat every 5 s: an edit, or iCloud bringing another Mac's change, reloads within seconds.
        if let was = configStamp, ConfigLocation.stamp(of: Config.path) != was {
            Log.write("config: changed on disk, reloading"); reload(); return
        }
        // Switching HDR on or off changes whether macOS can set an external display's brightness, and it
        // does not always post a screen-change notification: re-probe cheaply and re-detect on a change.
        let probe = externalScreens().map { "\($0.uuid)=\(Native.usable($0.id)),\(Gamma.isHDR($0.id))" }.joined(separator: ",")
        if probe != lastProbe { let first = lastProbe == nil; lastProbe = probe; if !first { redetect(); return } }
        applyContrast()   // one left pending while idle, also with no source or paused on battery
        applyColor()      // a switch of light / dark mode, from the system or from Daylit
        // Another program (or a colour profile) may have replaced the tables of a dimmed or warmed display: looked at on every check
        // (it only reads displays Daylit holds), also with no source, so a reset never leaves a dimmed screen at full light.
        verifyPictures()
        applyWarmth()     // local to this Mac and follows the sun: runs with no source, paused on battery and with Automatic off too
        let battery = Power.onBattery
        if battery != onBattery {
            onBattery = battery
            if hasBattery && pauseOnBattery && source != .off {
                Log.write(battery ? "battery: paused" : "power: resumed")
                if !battery { UsbSwitchController.shared.invalidateProbe(); syncPush(); refresh(); return }   // open the socket at once, not at the next check
                detail = "Paused on battery"
            }
        }
        syncPush()   // pause, Automatic (also from Home Assistant) and monitors can change between checks
        if paused { haCheck?.invalidate() }
        if paused { recorder.dropAll() }   // a change pending before the pause did not hold through it
        if !tvOn, mons.contains(where: { tvRecovery.levels[$0.uuid] != nil || tvSoftwareRecovery[$0.uuid] != nil }),
           tickDue(elapsed: Date().timeIntervalSince(lastTick), interval: 30) { refresh(); return }
        if paused || mons.isEmpty { return }   // nothing to do until power or a monitor comes back
        let here = idleSeconds() < config.tuned.idleSeconds
        if here && !wasHere {
            // Back at this Mac: publish again even if nothing changed, in case another machine wrote meanwhile.
            Log.write("back: applying targets")
            // Another machine may have changed the monitors meanwhile: that reading is not a hand-set level.
            for i in mons.indices { mons[i].published = nil; mons[i].lastSet = nil }
            wasHere = here
            refresh(); return
        }
        if !here && wasHere {
            if source != .off { Log.write("idle: paused") }
            recorder.dropAll()   // a hand change pending when the Mac went idle did not hold while the user was away
        }
        wasHere = here
        guard source != .off else { return }
        let interval = PushRule.pollInterval(healthy: push.healthy, onBattery: Power.onBattery, tuning: config.tuned)
        if tickDue(elapsed: Date().timeIntervalSince(lastTick), interval: interval) { refresh() }
    }

    /// A level set by hand (slider or keys). With sync on, the other monitors follow with their offsets.
    func userSet(_ i: Int, _ v: Double) {
        guard !tvOn, mons.indices.contains(i) else { return }
        setLevel(i, v)
        guard sync, mons.count > 1 else { return }
        adoptSync()
        let follow = syncOffsets.follow(key: mons[i].uuid, level: Int(v), keys: mons.map(\.uuid))
        for (j, m) in mons.enumerated() where j != i && m.control != .none && m.readState.usable {
            if let lv = follow[m.uuid], Int(m.level) != lv { setLevel(j, Double(lv)) }
        }
    }

    /// Brings newly connected monitors into the sync group at their current offset.
    func adoptSync() {
        let before = syncOffsets
        syncOffsets.adopt(mons.filter { $0.control != .none }.map { (key: $0.uuid, level: Int($0.level)) })
        if syncOffsets != before { saveSync() }
    }

    func saveSync() {
        if let d = try? JSONEncoder().encode(syncOffsets) { UserDefaults.standard.set(d, forKey: "syncOffsets") }
    }

    func setSync(_ on: Bool) {
        sync = on
        UserDefaults.standard.set(on, forKey: "syncMonitors")
        if on {
            // Capture the offsets as they are now: each monitor keeps how much brighter or darker it is.
            syncOffsets = SyncOffsets(levels: mons.filter { $0.control != .none }.map { (key: $0.uuid, level: Int($0.level)) })
            saveSync()
            Log.write("sync: on " + mons.map { "\($0.label) \(syncOffsets.offsets[$0.uuid].map { $0 >= 0 ? "+\($0)" : "\($0)" } ?? "-")" }.joined(separator: ", "))
        } else {
            Log.write("sync: off")
        }
        refresh()
    }

    /// Linked, and every connected monitor is in the group (false while some were taken out).
    var syncAll: Bool { sync && syncOffsets.members(of: mons.map(\.uuid)) == mons.filter { $0.control != .none }.count }

    func isLinked(_ m: Mon) -> Bool { sync && mons.count > 1 && syncOffsets.isMember(m.uuid) }

    /// With three or more monitors: takes one out of the group or puts it back. A group of one is off.
    func toggleMember(_ i: Int) {
        guard sync, mons.indices.contains(i) else { return }
        let m = mons[i]
        if syncOffsets.isMember(m.uuid) {
            syncOffsets.leave(m.uuid)
            Log.write("sync: \(m.label) left the group")
            if syncOffsets.members(of: mons.map(\.uuid)) < 2 { setSync(false); return }
        } else {
            syncOffsets.join(m.uuid, levels: mons.filter { $0.control != .none }.map { (key: $0.uuid, level: Int($0.level)) })
            Log.write("sync: \(m.label) joined at \(syncOffsets.offsets[m.uuid] ?? 0)")
        }
        saveSync()
        objectWillChange.send()
    }

    func setLevel(_ i: Int, _ v: Double) {
        guard mons.indices.contains(i) else { return }
        mons[i].level = v; mons[i].touched = true
        let m = mons[i]
        if m.control == .native {
            // Darker: the picture first, then the hardware; brighter: the other way round. Either way a refused picture
            // step leaves the hardware alone, and the next tick shows where the monitor really is.
            let (hw, f) = DimBelow.split(scale: v, dimBelow: m.dimBelow)
            let darker = f < m.softFactor
            if darker, !setPicture(i, f) { return }
            Native.set(m.id, hw)
            if !darker { _ = setPicture(i, f) }
            return
        }
        if m.control == .software { setPicture(i, SoftDim.factor(scale: v, depth: SoftDim.maxDepth)); return }
        guard m.control == .ddc else { return }
        ddcWant[m.id] = Int(v)
        sendDDC(m.id, m.uuid)
    }

    /// Sets a monitor's picture factor (software dimming). True when it is in force, or there was nothing to change.
    /// A refusal is logged and the level shown goes back to the picture in force; no tick is forced (a refusal that
    /// repeats must not make a loop), the next regular tick or display change tries again.
    @discardableResult func setPicture(_ i: Int, _ f: Double) -> Bool {
        guard mons.indices.contains(i), f != mons[i].softFactor else { return true }
        guard Gamma.apply(mons[i].id, factor: f) else {
            Log.write("display: \(mons[i].label) did not take software dimming (\(Int((f * 100).rounded()))% of its light)")
            if mons[i].control == .software { mons[i].level = Double(SoftDim.scale(factor: mons[i].softFactor, depth: SoftDim.maxDepth)) }
            return false
        }
        mons[i].softFactor = f
        return true
    }

    /// Sends the newest waiting value unless a write to this monitor is still under way; that write sends it when done.
    func sendDDC(_ id: CGDirectDisplayID, _ uuid: String) {
        guard !ddcBusy.contains(id), let val = ddcWant.removeValue(forKey: id) else { return }
        // `val` is a position on the scale: the monitor takes its hardware part, the picture factor is set here.
        guard let i = mons.firstIndex(where: { $0.id == id }) else { return }
        let (hw, f) = DimBelow.split(scale: Double(val), dimBelow: mons[i].dimBelow)
        let darker = f < mons[i].softFactor
        if darker, !setPicture(i, f) { sendDDC(id, uuid); return }   // a refused picture step: the hardware stays; the newest waiting value goes next
        ddcBusy.insert(id)
        ddcQ.async {
            let ok = DDC.set(uuid, hw)
            Task { @MainActor in
                self.ddcBusy.remove(id)
                var took = ok
                if ok, !darker, let j = self.mons.firstIndex(where: { $0.id == id }), !self.setPicture(j, f) { took = false }
                self.userWrote(id, ok: took, sent: val)
                self.sendDDC(id, uuid)
            }
        }
    }

    /// A slider or key write of `sent` reached (or didn't reach) a DDC monitor. One that never reports its level
    /// keeps the slider as its only record, so a refused write puts the slider back where the monitor really is.
    func userWrote(_ id: CGDirectDisplayID, ok: Bool, sent: Int) {
        guard let i = mons.firstIndex(where: { $0.id == id }) else { return }
        let before = mons[i].readState
        // Not over a newer value still waiting to be sent, or a slider still held: those are newer than this write.
        if let back = before.revertAfterUserWrite(ok: ok, applied: mons[i].applied), ddcWant[id] == nil, !dragging.contains(id) {
            mons[i].level = Double(back)
            Log.write("display: \(mons[i].label) did not take brightness \(sent)%; the slider is back at \(back)%")
        }
        mons[i].applied = ReadState.appliedAfter(ok: ok, sent: sent, applied: mons[i].applied)
        let after = before.afterUserWrite(ok: ok)
        guard after != before else { return }
        mons[i].readState = after
        mons[i].available = after == .writeOnly
        Log.write(after == .writeOnly ? "display: \(mons[i].label) accepts brightness but doesn't report it (write-only)"
                                      : "display: \(mons[i].label) did not accept a brightness change")
        syncInputHotkey()
    }

    /// The built-in screen's slider: macOS's own brightness, nothing automatic.
    func setBuiltIn(_ v: Double) {
        guard let b = builtIn else { return }
        builtIn?.level = v
        Native.set(b.id, Int(v))
    }

    func dragChanged(_ i: Int, _ editing: Bool) {
        guard mons.indices.contains(i) else { return }
        if editing { dragging.insert(mons[i].id) } else { dragging.remove(mons[i].id) }
    }

    /// The inputs this monitor may be switched to: the ones in its config.json `inputs` (m1ddc has no way to read what
    /// the monitor itself lists), none without DDC, and none for a monitor that refused DDC.
    func inputChoices(_ m: Mon) -> [InputChoice] {
        DDC.available && m.control != .none && m.readState != .silent ? InputRule.choices(listed: nil, configured: m.inputs) : []
    }

    /// Sends the monitor to `value` over DDC, only when it is one of its choices. On the serial DDC queue, so it
    /// never overlaps a brightness write.
    func switchInput(_ id: CGDirectDisplayID, to value: Int) {
        guard let m = mons.first(where: { $0.id == id }), inputChoices(m).contains(where: { $0.value == value }) else { return }
        let uuid = m.uuid, label = m.label
        let name = inputChoices(m).first { $0.value == value }?.name ?? "input \(value)"
        ddcQ.async {
            let ok = DDC.setInput(uuid, value)
            Log.write(ok ? "input: \(label) switched to \(name) (\(value))" : "input: \(label) did not take \(name) (\(value))")
            if !ok { Task { @MainActor in HUD.message(ActionFeedback.inputFailed(monitor: label, input: name)) } }
        }
    }

    /// Registers or releases the input hotkey when a monitor's eligibility changed (its DDC state, a reload).
    func syncInputHotkey() {
        let want = mons.contains { InputRule.target(switchTo: $0.switchTo, in: inputChoices($0)) != nil }
        guard want != HotKeys.shared.inputWanted else { return }
        HotKeys.shared.inputWanted = want
        HotKeys.shared.registerInput()
    }

    /// True when some monitor has an input it may be sent to (`inputs` and `switchTo` in its config): the input hotkey has work.
    var inputSwitchingSetUp: Bool { mons.contains { InputRule.target(switchTo: $0.switchTo, in: inputChoices($0)) != nil } }

    /// The monitor the input hotkey acts on: the one with the active window if it has a target, else the first that has one.
    func inputHotkeyMonitor() -> Mon? {
        let focused = Focus.screenID().flatMap { s in mons.first { $0.id == s } }
        return [focused].compactMap { $0 }.first { InputRule.target(switchTo: $0.switchTo, in: inputChoices($0)) != nil }
            ?? mons.first { InputRule.target(switchTo: $0.switchTo, in: inputChoices($0)) != nil }
    }

    /// The input hotkey: the monitor with the active window (else the first with a target) goes to its `switchTo`.
    func inputHotkey() {
        if let m = inputHotkeyMonitor(), let v = InputRule.target(switchTo: m.switchTo, in: inputChoices(m)) { switchInput(m.id, to: v) }
    }

    /// Where `turnOffTarget` points now: the connected monitor it names (`shown`, an index into `mons`), or the screen Daylit holds
    /// off under that name (`held`, an index into ScreenOff's list), and the name to show for it. All nil without a target or when
    /// it is not connected, so the Turn Off key then acts as it always did.
    func turnOffTargetNow() -> (shown: Int?, held: Int?, name: String?) {
        guard let t = config.turnOffTarget, !t.trimmingCharacters(in: .whitespaces).isEmpty else { return (nil, nil, nil) }
        let entries = config.monitors ?? []
        let own = entries.first { $0.match.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(t.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        let others = entries.map(\.match)
        let off = ScreenOff.shared.list.entries
        let shown = TurnOffTarget.index(target: t, label: own?.label, others: others, names: mons.map(\.name))
        let held = TurnOffTarget.index(target: t, label: own?.label, others: others, names: off.map(\.name))
        return (shown, held, shown.map { mons[$0].label } ?? held.map { off[$0].name })
    }

    /// The Turn Off key (⌃⌥⌘O): with a chosen `turnOffTarget` it toggles that screen alone; otherwise (and when the chosen screen
    /// is not connected) ScreenOff.hotkey does what it always did. The last screen with a picture sleeps instead (turnOffOrSleep).
    func turnOffHotkey() {
        let power = ScreenOff.shared
        let t = turnOffTargetNow()
        switch ShortcutList.keyAction(heldOff: power.list.entries.count, targetShown: t.shown, targetHeld: t.held) {
        case .restore(let i): if power.turnOn(power.list.entries[i].key) != nil { NSSound.beep() }
        case .turnOff(let i): if power.turnOffOrSleep(mons[i].uuid).error != nil { NSSound.beep() }
        case .restoreAll, .byFocus: power.hotkey()
        }
    }

    /// Brightness keys: change the monitor that holds the focused window.
    func key(up: Bool, fine: Bool, on id: CGDirectDisplayID) {
        guard let i = mons.firstIndex(where: { $0.id == id }), mons[i].control != .none, mons[i].readState.usable else { return }
        let step = Double(fine ? 1 : 6)
        userSet(i, min(max(mons[i].level + (up ? step : -step), 0), 100))
        HUD.show(mons[i].label, mons[i].level, on: id)
    }

    /// Keyboard shortcut: the managed monitor with the active window, else the first one that works.
    func hotkey(up: Bool, fine: Bool) {
        let id = Focus.screenID().flatMap { s in mons.first { $0.id == s && $0.control != .none }?.id }
            ?? mons.first { $0.control != .none && $0.available }?.id
        if let id { key(up: up, fine: fine, on: id) }
    }

    /// "Use" on the token question: this address and token name are approved on this Mac.
    func approveTokenDestination() {
        guard let cur = tokenHeld else { return }   // the destination the question named, not a newer one
        TokenGate.trust(cur)
        Log.write("home assistant: token approved for \(cur.host) on this Mac")
        tokenQuestion = nil; tokenHeld = nil; tokenDismissed = nil; tokenDismissedAt = nil
        syncPush(force: true)
        refresh()
    }

    /// "Not now": nothing is sent; the question comes back in an hour (TokenDestinationRule.snoozeSeconds).
    func dismissTokenQuestion() {
        tokenDismissed = tokenHeld; tokenDismissedAt = Date()
        tokenQuestion = nil
        Log.write("home assistant: not sending the token yet; asking again in \(Int(TokenDestinationRule.snoozeSeconds / 60)) min")
    }

    func setAuto(_ on: Bool) {
        auto = on
        if source == .homeAssistant, let ha = config.homeAssistant, let sw = ha.autoSwitch, !sw.isEmpty {
            // The choice is kept as pending until Home Assistant shows it (autoVerdict): an outage, or a read before
            // Home Assistant applied the call, must not bring back its older value. lastHAAuto is saved when
            // Home Assistant's own answer confirms it, not before.
            pendingAuto = AutoPending(value: on, delivered: false, changedAt: Date().timeIntervalSince1970)
            deliverAuto(ha)
        } else {
            UserDefaults.standard.set(on, forKey: "auto")
        }
        if on { for i in mons.indices { forgetHandSet(i) } }
        syncPush()
        refresh()
    }

    /// Sends the pending Automatic choice to Home Assistant's autoSwitch, one call at a time. A call it accepted
    /// marks the choice delivered; a failed one is tried again by the next tick.
    func deliverAuto(_ ha: HAConfig) {
        guard !deliveringAuto, let p = pendingAuto, let sw = ha.autoSwitch, !sw.isEmpty else { return }
        deliveringAuto = true
        let gen = generation
        Task {
            let r = await HAClient.call(ha, "/api/services/input_boolean/" + (p.value ? "turn_on" : "turn_off"), ["entity_id": sw])
            deliveringAuto = false
            guard gen == generation else { return }
            // Confirmed only if it is still the choice that was sent (same value and time), not a newer toggle.
            if case .success = r, pendingAuto == p { pendingAuto = AutoPending(value: p.value, delivered: true, changedAt: Date().timeIntervalSince1970); refresh() }
            else if let q = pendingAuto, q != p, !q.delivered { deliverAuto(ha) }   // chosen again during the call
        }
    }

    /// Back to the automatic level now (the Manual badge in the panel).
    func resume(_ i: Int) {
        guard mons.indices.contains(i) else { return }
        forgetHandSet(i)
        Log.write("resume: \(mons[i].label) back to automatic")
        refresh()
    }

    func forgetHandSet(_ i: Int) {
        mons[i].lastSet = nil; mons[i].offset = nil; mons[i].offsetSun = nil; mons[i].offsetAt = nil; mons[i].manual = false
        recorder.drop(mons[i].uuid)   // a change waiting to become a suggestion sample ends here too
    }

    func setPause(_ on: Bool) {
        pauseOnBattery = on
        UserDefaults.standard.set(on, forKey: "pauseOnBattery")
        Log.write("pause on battery: " + (on ? "on" : "off"))
        syncPush()
        syncHACheck()
        refresh()
    }

    func setLook(_ on: Bool) {
        lookOn = on
        UserDefaults.standard.set(on, forKey: "autoLook")
        lookDark = nil; look = LookRule()
        refresh()
    }

    /// Manual switch; it stays until the automatic decision next changes.
    func toggleDark() {
        if let e = Appearance.setDark(!Appearance.isDark) { problem = e; Log.write("theme: " + e) }
        Task { @MainActor in try? await Task.sleep(nanoseconds: 500_000_000); self.dark = Appearance.isDark }
    }

    // Light mode when daylight comes in (sun up, blind open) or the room lights are bright and white;
    // dark otherwise. Same rule as Windows, with a gap between on and off thresholds so it does not
    // flip back and forth. Only acts when the decision changes, so a manual switch stays until then.
    // With no earlier decision (start, reload, switched on) the current appearance settles a reading
    // inside a gap, so a restart does not undo a manual switch.
    func updateLook(_ s: Inputs) {
        guard lookOn else { lookDark = nil; look = LookRule(); return }
        let wantDark = look.wantDark(elev: s.elev, pos: s.pos, hasBlind: s.hasBlind, lightsOn: s.fromHA && s.lights, bri: s.bri, sat: s.sat,
                                     tuning: config.tuned, previous: lookDark == nil ? Appearance.isDark : nil)
        if wantDark != lookDark {
            if wantDark != Appearance.isDark {
                Log.write("theme: " + (wantDark ? "dark" : "light"))
                if let e = Appearance.setDark(wantDark) { problem = e; Log.write("theme: " + e) }
            }
            lookDark = wantDark
            dark = Appearance.isDark
        }
    }

    func setLogin(_ on: Bool) {
        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        login = SMAppService.mainApp.status == .enabled
    }

    /// Turns "Keep settings in iCloud Drive" on or off, moving the file (ConfigLocation), then loads it.
    func setICloud(_ on: Bool) {
        let loc = ConfigLocation.system
        do {
            if on {
                switch try loc.moveToICloud() {
                case .copiedLocal: iCloudNote = "Your settings are now in iCloud Drive."
                case .empty: iCloudNote = "Settings you save from now on go to iCloud Drive."
                case .adopted(let backedUp, let downloading):
                    iCloudNote = "Using the settings already in iCloud Drive"
                        + (downloading ? " (downloading)" : "")
                        + (backedUp ? ". This Mac's own are kept in ~/.config/daylit as config.local-backup-<time>.json." : ".")
                }
            } else {
                switch try loc.moveToLocal() {
                case .copiedBack(let backedUp):
                    iCloudNote = "This Mac keeps a copy of the iCloud settings in ~/.config/daylit."
                        + (backedUp ? " Its previous file is kept as a config.before-icloud-off-<time>.json file next to it." : "")
                case .nothingThere: iCloudNote = nil
                }
            }
        } catch ConfigLocation.MoveError.notDownloaded {
            try? FileManager.default.startDownloadingUbiquitousItem(at: loc.iCloud)
            iCloudNote = "The iCloud copy is still downloading. Try again in a moment."
            return
        } catch ConfigLocation.MoveError.localUnreadable(let why) {
            iCloudNote = "This Mac's own config.json cannot be read (\(why)), so iCloud was not turned off. Nothing was changed."
            return
        } catch ConfigLocation.MoveError.cloudCopyInvalid(let why) {
            iCloudNote = "The iCloud copy cannot be used (\(why)). This Mac keeps its own file and iCloud stays on."
            return
        } catch {
            iCloudNote = "Could not move the settings: \(error.localizedDescription)"
            return
        }
        UserDefaults.standard.set(on, forKey: ConfigLocation.defaultsKey)
        iCloudOn = on
        Log.write("config: iCloud Drive \(on ? "on" : "off")")
        reload()
    }

    /// Opens the config file in the default text editor, creating a starting one if there is none.
    func openConfig() {
        let p = Config.path
        switch ConfigLocation.openAction(for: p) {
        case .waitForDownload:
            // A starter written now would replace the iCloud copy that is about to arrive.
            try? FileManager.default.startDownloadingUbiquitousItem(at: p)
            iCloudNote = "config.json is still downloading from iCloud Drive. Try Open Config File again in a moment."
            return
        case .openExisting: break
        case .writeStarter:
            // Serialized, not interpolated: a monitor name with a quote or backslash stays valid JSON.
            let monitors: [[String: Any]] = mons.map { m in
                ["match": m.name, "label": m.label, "control": m.control == .none ? "auto" : m.control.rawValue,
                 "day": 70, "blindDown": 40, "night": 20]
            }
            let root: [String: Any] = ["monitors": monitors]
            if let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                // Exclusive creation: a download that finished since the check above is opened, never replaced.
                if (try? ConfigLocation.createStarter(data, at: p)) == .downloading {
                    try? FileManager.default.startDownloadingUbiquitousItem(at: p)
                    iCloudNote = "config.json is still downloading from iCloud Drive. Try Open Config File again in a moment."
                    return
                }
            }
        }
        let o = Process(); o.executableURL = URL(fileURLWithPath: "/usr/bin/open"); o.arguments = ["-t", p.path]
        try? o.run()
    }

    // MARK: tick

    struct Inputs {
        let elev, pos: Double; let lights: Bool; let levels: [String: [Double]]; var line: String
        var fromHA = false, hasBlind = false, bri = 0.0, sat = 100.0
        var elevReported = false        // `elev` is Home Assistant's own sun reading (not the computed sun or the night substitute)
        var light = 1.0                 // the daylight part's scale from the light sensor (1: clear or none)
        var lightRatio: Double? = nil   // how clear the sky is, 0…1, when the sensor says
        var lastLights: Bool? = nil     // sun fallback: the room lights Home Assistant last gave (nil: none seen)
        var reported: [String: [Double]] = [:]   // the rows as Home Assistant answered; `levels` keeps the last good ones
    }

    // MARK: light sensor

    /// The light sensor's clear-sky reference, rebuilt from its Home Assistant history once a day.
    var lightRef = LightReference()
    var lightRefAt: Date?
    var lightRefBusy = false
    /// Which sensor, unit and place the reference belongs to: a new one starts learning again.
    var lightRefFor = ""
    /// The sensor's unit and since when its history is in it, kept across restarts.
    var lightUnit: LightUnit? = UserDefaults.standard.data(forKey: "lightUnit").flatMap { try? JSONDecoder().decode(LightUnit.self, from: $0) }
    /// The scale in use, smoothed, and when it last moved.
    var lightNow: Double?
    var lightAt: Date?

    func refreshLightReference(_ ha: HAConfig) async {
        guard let e = ha.light, Config.isEntityId(e), let loc = config.location, !lightRefBusy else { return }
        let unit = lightUnit?.sensor == e ? lightUnit! : LightUnit(sensor: e, unit: "", since: 0)
        let key = "\(e) \(unit.unit) \(loc.latitude) \(loc.longitude)"
        if key != lightRefFor { lightRef = LightReference(); lightRefAt = nil; lightRefFor = key }
        // Hourly while there is no reference, or only hours of it since a unit change; then daily.
        let young = unit.historyDays(10, now: Date().timeIntervalSince1970) < 1
        if let at = lightRefAt, !lightHistoryDue(elapsed: Date().timeIntervalSince(at), hasReference: !lightRef.isEmpty, young: young) { return }
        lightRefBusy = true; defer { lightRefBusy = false }
        lightRefAt = Date()
        switch await HAClient.history(ha, e, days: unit.historyDays(10, now: Date().timeIntervalSince1970)) {
        case .success(let d):
            let samples = await Task.detached { lightSamples(history: d, latitude: loc.latitude, longitude: loc.longitude, since: unit.since) }.value
            guard key == lightRefFor else { return }   // the config changed meanwhile
            let fresh = LightReference(samples: samples)
            Log.write("light: clear-sky reference from \(samples.count) readings, \(fresh.bins.count) steps of the sky" +
                      (fresh.isEmpty ? " (not enough history, trying again in an hour)" : ""))
            if !fresh.isEmpty { lightRef = fresh }
            else if lightRef.isEmpty { lightStatus = "Not enough history in Home Assistant yet: trying again in an hour." }
            else { retryLightSoon(young) }   // an odd answer does not replace a good reference
        case .failure:
            Log.write("light: could not read its history (\(HAClient.lastCause ?? "no answer")), trying again in an hour")
            if lightRef.isEmpty { lightStatus = "Could not read the sensor's history from Home Assistant: trying again in an hour." }
            retryLightSoon(young)
        }
    }

    /// Keeps the sensor's unit; a change (W to kW) makes the reference learn again from now.
    func noteLightUnit(_ e: String, _ unit: String?) {
        let next = LightUnit.update(lightUnit, sensor: e, unit: unit, now: Date().timeIntervalSince1970)
        guard next != lightUnit else { return }
        if let was = lightUnit, was.sensor == e, !was.unit.isEmpty, next.unit != was.unit {
            Log.write("light: \(e) now reports in \(next.unit) (was \(was.unit)), learning its clear sky again from now")
        }
        lightUnit = next
        if let d = try? JSONEncoder().encode(next) { UserDefaults.standard.set(d, forKey: "lightUnit") }
    }

    /// Try the history again in an hour, keeping the reference in use until then.
    func retryLightSoon(_ young: Bool) {
        lightRefAt = Date(timeIntervalSince1970: lightRetryStamp(now: Date().timeIntervalSince1970, hasReference: !lightRef.isEmpty, young: young))
    }

    /// One step of the light scale toward `goal`, smoothed so a passing cloud does not jump the monitors.
    func stepLight(toward goal: Double) -> Double {
        let now = Date()
        lightNow = smoothLight(lightNow, toward: goal, dt: lightAt.map { now.timeIntervalSince($0) } ?? 0)
        lightAt = now
        return lightNow!
    }

    var lastHAError: String?
    /// When Home Assistant stopped answering. The sun takes over only after a minute, so a slow
    /// network at login or after wake does not jump the monitors to the fallback levels.
    var haDownSince: Date?
    /// When the current outage was last written to the log (see HAErrorRule.shouldLog).
    var haLoggedAt: Date?
    /// The last levels and blind position Home Assistant gave. With Home Assistant down, the sun drives
    /// the target but these stay, so a network blip does not swap them for the defaults and move the screens.
    var lastHALevels: [String: [Double]] = [:]
    var colorSeen: [String: ColorRule.Seen] = [:]   // by display UUID, for the whole run (applyColor)
    var lastHAPos: Double?
    /// The last good level helpers and room lights Home Assistant gave in this run, by server and entity: they
    /// fill the gaps of a partial recovery, and the lights stand while it is down.
    var haLevelsSeen = HALevelMemory()
    var haLights = HALightsMemory()
    var haCheck: Timer?
    var haDecidedAt = 0.0   // Unix s of the last look at the outage deadlines (syncHACheck)
    /// The Automatic state Home Assistant last gave, kept across restarts: the sun fallback uses it, so an outage
    /// never flips Automatic (nil: none seen yet).
    /// Saved with the server and autoSwitch it was seen on (pendingKey); read back only while the config names both.
    var lastHAAuto: Bool? {
        get {
            let d = UserDefaults.standard
            let last = HACacheRule.lastAuto(value: d.object(forKey: "lastHAAuto") as? Bool, savedKey: d.string(forKey: "lastHAAutoEntity"),
                                            url: config.homeAssistant?.url, entity: config.homeAssistant?.autoSwitch)
            // Saved by entity alone: keyed with this server from now on.
            if last.migrate, let key = HACacheRule.pendingKey(url: config.homeAssistant?.url, entity: config.homeAssistant?.autoSwitch) {
                d.set(key, forKey: "lastHAAutoEntity")
            }
            return last.value
        }
        set {
            if let v = newValue, let key = HACacheRule.pendingKey(url: config.homeAssistant?.url, entity: config.homeAssistant?.autoSwitch) {
                UserDefaults.standard.set(v, forKey: "lastHAAuto"); UserDefaults.standard.set(key, forKey: "lastHAAutoEntity")
            } else { UserDefaults.standard.removeObject(forKey: "lastHAAuto"); UserDefaults.standard.removeObject(forKey: "lastHAAutoEntity") }
        }
    }
    /// The user's Automatic choice that Home Assistant has not shown yet, kept across restarts with the autoSwitch it was made for.
    var pendingAuto: AutoPending? {
        get {
            let d = UserDefaults.standard
            guard let v = storedAutomatic(value: d.object(forKey: "pendingAuto") as? Bool, entity: d.string(forKey: "pendingAutoEntity"),
                                          configured: HACacheRule.pendingKey(url: config.homeAssistant?.url, entity: config.homeAssistant?.autoSwitch)) else { return nil }
            return AutoPending(value: v, delivered: d.bool(forKey: "pendingAutoDelivered"), changedAt: d.double(forKey: "pendingAutoAt"))
        }
        set {
            let d = UserDefaults.standard
            if let p = newValue, let key = HACacheRule.pendingKey(url: config.homeAssistant?.url, entity: config.homeAssistant?.autoSwitch) {
                d.set(p.value, forKey: "pendingAuto"); d.set(p.delivered, forKey: "pendingAutoDelivered"); d.set(p.changedAt, forKey: "pendingAutoAt")
                d.set(key, forKey: "pendingAutoEntity")
            } else { for k in ["pendingAuto", "pendingAutoDelivered", "pendingAutoAt", "pendingAutoEntity"] { d.removeObject(forKey: k) } }
        }
    }
    /// The one check of an outage that does not wait for the poll (slow while push is healthy, or on battery):
    /// when the sun is due to take over, and when unavailable room lights are due to count as off
    /// (HACacheRule.checkDelay). It only ticks; the tick applies its own idle, pause and hand-set rules.
    func syncHACheck() {
        haCheck?.invalidate(); haCheck = nil
        guard source == .homeAssistant, !paused else { return }
        let ha = config.homeAssistant
        guard let wait = HACacheRule.checkDelay(deadlines: [
            HACacheRule.fallbackDeadline(downSince: haDownSince?.timeIntervalSince1970, after: config.tuned.haFallbackSeconds,
                                         hasLocation: config.location != nil),
            haLights.expiry(url: ha?.url, entity: ha?.lights)], decidedAt: haDecidedAt, now: Date().timeIntervalSince1970) else { return }
        haCheck = Timer.scheduledTimer(withTimeInterval: max(0.1, wait), repeats: false) { _ in
            Task { @MainActor in self.haDecidedAt = max(self.haDecidedAt, Date().timeIntervalSince1970); self.refresh() }
        }
    }
    /// Every monitor's sensor is sent again on the next tick, changed or not.
    func publishAgain() { for i in mons.indices { mons[i].published = nil } }
    var deliveringAuto = false
    /// The missing-entity note last shown and when it was logged (the log gets it once, then every 10 minutes).
    var missingNoteShown: String?
    var missingNoteLoggedAt: Date?
    var lastProbe: String?
    var colorChangedAt: [String: Date] = [:]   // by display UUID: when Daylit last changed its colour profile (the tables are reset by that)
    var lastWarmAt: Date?                      // the last applyWarmth, for the glide's pace
    var lastHAElev: (value: Double, at: Date)? // the sun's elevation from Home Assistant, for warmth with no location configured

    func tick() async {
        if busy { again = true; return }
        busy = true
        defer {
            busy = false
            syncHACheck()
            if again { again = false; Task { await self.tick() } }
        }
        lastTick = Date()
        if tvOn { detail = "TV mode"; recorder.dropAll(); if live != nil { live = nil }; return }
        let gen = generation
        await restoreTVBrightness()
        guard gen == generation else { return }
        // The built-in screen's level can change under us (keys, auto-brightness): keep its slider current.
        if let b = builtIn, !draggingBuiltIn, let v = Native.get(b.id) { builtIn?.level = Double(v) }
        let snapshot = mons

        verifyPictures()
        // Current brightness: detects values set by hand (keys, the monitor's own buttons).
        let beforeRead: [Int?] = snapshot.map { Int($0.level) }   // a level set by hand during the read is newer than it
        var cur: [Int?] = []
        for m in snapshot { cur.append(await readBrightness(m)) }
        guard gen == generation else { return }   // displays changed meanwhile; a new tick follows
        for i in mons.indices {
            if mons[i].control == .ddc {
                mons[i].readState = mons[i].readState.afterRead(ok: cur[i] != nil)
                mons[i].readFails = cur[i] != nil ? 0 : mons[i].readFails + 1
                if cur[i] == nil, !Gamma.isHDR(mons[i].id),
                   SoftDim.noHardware(failedReads: mons[i].readFails, readable: mons[i].readState == .readable,
                                      writeOnly: mons[i].readState == .writeOnly, writeFailing: mons[i].writeFailing, latched: mons[i].ddcGaveUp) {
                    mons[i].softwareCapable = true   // Settings offers the box after the same failed reads as on Windows
                    // A monitor with a pending hardware restore still needs its DDC path.
                    if mons[i].softwareDimWanted, tvRecovery.levels[mons[i].uuid] == nil {
                        fallBackToSoftware(i)
                        cur[i] = SoftDim.scale(factor: mons[i].softFactor, depth: SoftDim.maxDepth)
                    }
                }
            }
            if mons[i].control == .ddc {
                // A write-only monitor: the slider is the record of its level.
                cur[i] = mons[i].readState.current(reading: cur[i], slider: Int(mons[i].level))
            }
            mons[i].available = cur[i] != nil
            syncInputHotkey()   // a monitor that turned silent no longer takes input commands
            if let v = cur[i] {
                let held = dragging.contains(mons[i].id)
                cur[i] = levelToDecideOn(read: v, atRead: beforeRead[i], model: Int(mons[i].level), held: held)
                if !held { mons[i].level = Double(cur[i]!) }
            }
            if tvRecovery.levels[mons[i].uuid] != nil || tvSoftwareRecovery[mons[i].uuid] != nil { cur[i] = nil }
        }

        // What the model held right after the read: a level that differs after the Home Assistant wait was set by hand.
        let atRead: [Int?] = mons.map { Int($0.level) }

        guard source != .off else { detail = ""; problem = configProblem; if live != nil { live = nil }; return }
        // Nothing to drive: no polling until a monitor appears (the display-change notification ticks again).
        guard !mons.isEmpty else { detail = ""; if live != nil { live = nil }; return }
        if paused { detail = "Paused on battery"; recorder.dropAll(); for i in mons.indices { mons[i].manual = false }; if live != nil { live = nil }; return }
        guard let inp = await inputs(), gen == generation else { return }
        if inp.fromHA && inp.elevReported { lastHAElev = (inp.elev, Date()) }   // a real sun reading only, never the night substitute for a missing entity
        // On battery since the wait for Home Assistant began: nothing automatic from this answer.
        if paused { detail = "Paused on battery"; recorder.dropAll(); for i in mons.indices { mons[i].manual = false }; if live != nil { live = nil }; return }

        let sun = daylightFraction(elevation: inp.elev, tuning: config.tuned)
        let here = idleSeconds() < config.tuned.idleSeconds
        /// The room lights for this monitor: in the sun fallback only one with a nightLights level keeps the last state.
        func lightsFor(_ m: Mon) -> Bool {
            roomLights(reported: inp.lights, fromHA: inp.fromHA, last: inp.lastLights, hasNightLights: nightLightsLevel(levels(of: m, inp)) != nil)
        }
        func ownTarget(_ m: Mon) -> Int {
            let lv = levels(of: m, inp)
            return target(day: lv[0], blindDown: lv[1], night: lv[2], elev: inp.elev, pos: inp.pos, lights: lightsFor(m),
                          tuning: config.tuned, light: inp.light, nightLights: nightLightsLevel(lv))
        }
        // Sync: the first group member that is reporting leads, with its own target and hand-set offset;
        // the others follow the level it lands on, each at its link offset (a hand-set level of theirs is
        // part of that offset, so they keep none of their own).
        if sync, mons.count > 1 { adoptSync() }
        let leader = sync && mons.count > 1 ? mons.indices.first(where: { cur[$0] != nil && syncOffsets.isMember(mons[$0].uuid) }) : nil
        var base: Int? = nil
        var linkedNow: [String: Int] = [:]   // linked followers: the level they land on (for the Settings chart)
        let now = Date().timeIntervalSince1970
        for i in leader.map({ l in [l] + mons.indices.filter { $0 != l } }) ?? Array(mons.indices) {
            if paused {   // on battery since an earlier monitor's write or publish: no more automatic writes
                saveHolds()   // what the monitors before this one did is kept
                detail = "Paused on battery"; recorder.dropAll(); for j in mons.indices { mons[j].manual = false }; if live != nil { live = nil }; return
            }
            guard let read = cur[i] else { continue }
            let m = mons[i]
            // A slider or key change during the Home Assistant wait is newer than the reading: decide on that level.
            // This decision uses it, so `touched` is cleared below like any other (a dragged slider keeps it).
            let c0 = levelToDecideOn(read: read, atRead: atRead[i], model: Int(m.level), held: dragging.contains(m.id))
            var state = HoldState(lastSet: m.lastSet, lastTarget: m.lastTarget, remoteSeen: m.remoteSeen, offset: m.offset, offsetSun: m.offsetSun, offsetAt: m.offsetAt, remoteValue: m.remoteValue)
            let clearedAt = offsetCleared[m.uuid]
            var want = ownTarget(m)
            let follower = base != nil && syncOffsets.isMember(m.uuid)
            if let b = base, follower {
                // Moved on its own (its buttons) since the last tick: that is its new place in the group.
                if here && auto, let last = m.lastSet, c0 != last, m.touched || abs(c0 - last) > 1, c0 != syncOffsets.level(key: m.uuid, base: b) {
                    syncOffsets.move(m.uuid, level: c0, base: b); saveSync()
                    Log.write("sync: \(m.label) moved by hand, now \(c0 - b >= 0 ? "+" : "")\(c0 - b) from the group")
                }
                want = syncOffsets.level(key: m.uuid, base: b) ?? want
                state.lastSet = nil; state.offset = nil; state.offsetSun = nil; state.offsetAt = nil
            }
            let step = decide(current: c0, want: want, remote: RemoteSet(row: inp.levels[m.uuid]), state: state,
                              here: here, auto: auto, dragging: dragging.contains(m.id), sun: sun, touched: m.touched, now: now,
                              place: config.location.map { ($0.latitude, $0.longitude) }, tuning: config.tuned)
            if !dragging.contains(m.id) { mons[i].touched = false }
            if let v = step.remote, !m.writeFailing { Log.write("remote: \(m.label) \(c0)% → \(v)% from Home Assistant") }
            /// Suggestions (DaylitCore.Suggest): a new hand-set level becomes a sample once it has held 5 minutes.
            func noteHand(_ st: HoldState, ok: Bool) {
                if step.remote != nil {
                    // A Home Assistant "set" applied this tick overrides whatever was pending by hand: that change ends here.
                    recorder.drop(m.uuid)
                } else if Suggest.isHandChange(before: state, after: step.state, remote: step.remote, now: now) {
                    let ctx = SampleContext(follower: follower, writeFailed: !ok, idle: !here, paused: paused,
                                            sunFallback: source == .homeAssistant && !inp.fromHA)
                    // An offset back at 0 (st.offset == nil) passes nil, which ends the pending change.
                    recorder.handChanged(monitor: m.uuid, sample: st.offset.flatMap { o in
                        Suggest.makeSample(monitor: m.uuid, chosen: want + o, auto: want, elev: inp.elev, pos: inp.pos, lights: lightsFor(m),
                                           light: inp.light, levels: levels(of: m, inp), tuning: config.tuned, now: now, context: ctx)
                    })
                }
            }
            /// Logged once when a failure starts and once when it ends, not every tick while it lasts.
            func noteWrite(_ j: Int, ok: Bool, level v: Int) {
                mons[j].applied = ReadState.appliedAfter(ok: ok, sent: v, applied: mons[j].applied)
                if ok == mons[j].writeFailing {
                    Log.write(ok ? "display: \(m.label) takes brightness changes again"
                                 : "display: \(m.label) did not take brightness \(v)%; trying again each tick")
                }
                mons[j].writeFailing = !ok
            }
            var ok = true
            if let v = step.write {
                if step.remote == nil && !m.writeFailing { Log.write("auto: \(m.label) \(c0)% → \(v)%") }
                ok = await write(m, v)
                guard gen == generation else {
                    // Displays changed during the write: record what was written on the live monitor, or the next
                    // tick reads the new level against the old lastSet and invents an offset.
                    if let j = mons.firstIndex(where: { $0.uuid == m.uuid }), let c = writeCommit(
                        step: step, before: state, ok: ok, clearedMeanwhile: offsetCleared[m.uuid] != clearedAt, controlChanged: mons[j].control != m.control,
                        levelAtStart: Int(m.level), levelNow: Int(mons[j].level), held: dragging.contains(mons[j].id),
                        sameHelper: !HACacheRule.stale(oldURL: m.haURL, newURL: mons[j].haURL, oldEntity: m.ha?.set, newEntity: mons[j].ha?.set)) {
                        if offsetCleared[m.uuid] != clearedAt { recorder.drop(m.uuid) }
                        noteWrite(j, ok: ok, level: v)
                        mons[j].lastSet = c.state.lastSet; mons[j].lastTarget = c.state.lastTarget
                        if c.carryRemote { mons[j].remoteSeen = c.state.remoteSeen; mons[j].remoteValue = c.state.remoteValue }
                        mons[j].offset = c.state.offset; mons[j].offsetSun = c.state.offsetSun; mons[j].offsetAt = c.state.offsetAt
                        if let l = c.level { mons[j].level = Double(l) }
                        noteHand(c.state, ok: ok)
                        saveHolds()
                    }
                    return
                }
                noteWrite(i, ok: ok, level: v)
            }
            // A "set" moves a linked follower's place in the group only once it reached the monitor.
            if let b = base, follower, let v = step.remote, ok { syncOffsets.move(m.uuid, level: v, base: b); saveSync() }
            // Apply cleared this monitor's offset while the write was under way: merge that clear into our result.
            let appliedMeanwhile = offsetCleared[m.uuid] != clearedAt
            // A refused write is retried next tick.
            let commit = writeCommit(step: step, before: state, ok: ok, clearedMeanwhile: appliedMeanwhile, controlChanged: false,
                                     levelAtStart: Int(m.level), levelNow: Int(mons[i].level), held: dragging.contains(m.id))!
            let st = commit.state
            if appliedMeanwhile { recorder.drop(m.uuid) }
            if i == leader { base = syncOffsets.base(key: m.uuid, level: ok ? step.applied : c0) }   // followers go where the leader really is
            mons[i].lastSet = st.lastSet; mons[i].lastTarget = st.lastTarget; mons[i].remoteSeen = st.remoteSeen; mons[i].remoteValue = st.remoteValue
            if st.offset != m.offset, let o = st.offset {
                Log.write("manual: \(m.label) kept \(o > 0 ? "+" : "")\(o) from the automatic level")
            }
            mons[i].offset = st.offset; mons[i].offsetSun = st.offsetSun; mons[i].offsetAt = st.offsetAt
            noteHand(st, ok: ok)
            let settleCtx = SampleContext(follower: follower, writeFailed: !ok, idle: !here, paused: paused,
                                          sunFallback: source == .homeAssistant && !inp.fromHA)
            if let done = recorder.settle(monitor: m.uuid, held: Suggest.settleHolds(auto: auto, offsetHeld: st.offset != nil, context: settleCtx),
                                          levels: levels(of: m, inp), now: now) {
                corrections.append(done); saveCorrections(); suggestDirty = true
            }
            if let v = commit.level { mons[i].level = Double(v) }   // not over a level set by hand during our own write
            if step.skip { continue }   // idle: the other machine on these monitors may be in use, so don't fight it
            let applied = ok ? step.applied : c0
            // A "set" that did not reach the monitor changed nothing saved: the badge stays as it was.
            let manual = step.remote != nil && !ok ? m.manual : step.manual && !appliedMeanwhile
            if follower { linkedNow[m.uuid] = applied }
            mons[i].manual = manual
            if source == .homeAssistant, inp.fromHA, let ha = config.homeAssistant, let sensor = m.ha?.sensor, Config.isEntityId(sensor), mons[i].published != applied || mons[i].publishedManual != manual
                || mons[i].publishedLight != inp.lightRatio.map({ Int(($0 * 10).rounded()) }) {
                let r = await HAClient.call(ha, "/api/states/" + sensor, ["state": applied, "attributes": [
                    "friendly_name": "\(m.label) brightness", "unit_of_measurement": "%", "icon": "mdi:monitor",
                    "target": want, "manual": manual, "offset": st.offset ?? 0, "daylight": (sun * 100).rounded() / 100,
                    "light": inp.lightRatio.map { ($0 * 100).rounded() / 100 as Any } ?? NSNull(),   // how clear the sky is
                    "sun_elevation": inp.elev, "blind": inp.pos, "lights": inp.lights, "source": "macOS"]])
                guard gen == generation else { return }
                if case .success = r {   // retried next tick if the post failed
                    mons[i].published = applied; mons[i].publishedManual = manual
                    mons[i].publishedLight = inp.lightRatio.map { Int(($0 * 10).rounded()) }   // steps of 10%, not every tick
                    Log.write("publish: \(sensor) = \(applied)" + (manual ? " (manual)" : ""))
                }
            }
        }
        saveHolds()
        let nowSun = daylightFraction(elevation: inp.elev, tuning: config.tuned)
        var offs: [String: (value: Int, weight: Double)] = [:]
        for m in mons {
            if let o = m.offset, let w = offsetWeight(sun: nowSun, setAt: m.offsetSun ?? nowSun, age: m.offsetAt.map { now - $0 }) { offs[m.uuid] = (o, w) }
        }
        let leaderLabel = leader.map { mons[$0].label } ?? ""
        let next = LiveInputs(elev: inp.elev, pos: inp.hasBlind ? inp.pos : nil, lights: inp.lights, light: inp.light, levels: inp.levels,
                              offsets: offs, linked: linkedNow, leader: leaderLabel, applying: auto && here,
                              setHelper: source == .homeAssistant && inp.fromHA && mons.contains { !($0.ha?.set ?? "").trimmingCharacters(in: .whitespaces).isEmpty },
                              lightsUsed: Dictionary(mons.map { ($0.uuid, lightsFor($0)) }, uniquingKeysWith: { a, _ in a }))
        if live != next { live = next }
        if here { updateLook(inp) }   // an idle Mac leaves the appearance alone too
        detail = here || !auto ? inp.line : "Paused — this Mac is idle"
        log("tick: \(detail) · auto=\(auto)")
        await updateSuggestion(inp)
    }

    func saveHolds() {
        let before = holds, now = Date().timeIntervalSince1970
        for m in mons {
            let st = HoldState(lastSet: m.lastSet, lastTarget: m.lastTarget, offset: m.offset, offsetSun: m.offsetSun, offsetAt: m.offsetAt)
            holds.record(key: m.uuid, state: st, now: now)   // re-saves only when the state changed
        }
        if holds != before, let d = try? JSONEncoder().encode(holds) { UserDefaults.standard.set(d, forKey: "holds") }
    }

    /// Save a known level before each write. Even a failed write may have changed the picture.
    func tvStart(level: Int, cancellation: () -> String?) async -> String? {
        tvOn = true
        detail = "TV mode"
        generation += 1   // a tick waiting on Home Assistant must not write over the dimming
        let gen = generation
        let connected = externalScreens()
        guard connected.count == mons.count, connected.allSatisfy({ s in mons.contains { $0.uuid == s.uuid && $0.id == s.id } }) else {
            return "the display list is still updating"
        }
        for (i, m) in mons.enumerated() {
            if let why = cancellation() { return why }
            guard !ddcBusy.contains(m.id) else { return "a brightness change is in progress on \(m.label)" }
            let saved = tvRecovery.levels[m.uuid]
            let raw = saved == nil ? await readHardwareBrightness(m) : nil
            if let why = cancellation() { return why }
            guard gen == generation else { return "the displays or settings changed while TV mode was starting" }
            if m.control == .software {
                guard saved == nil else { return "Daylit is still restoring hardware brightness on \(m.label)" }
                if tvSoftwareRecovery[m.uuid] == nil {
                    if SoftDim.scale(factor: m.softFactor, depth: SoftDim.maxDepth) == level { continue }
                    tvSoftwareRecovery[m.uuid] = m.softFactor
                }
            } else if saved == nil {
                let reading = raw.map { scaleOf(m, hardware: $0) }
                guard m.control == .native || m.control == .ddc,
                      let before = TV.brightnessBeforeDimming(reading: reading, state: m.readState, applied: m.applied) else {
                    return "could not read or confirm the brightness of \(m.label)"
                }
                if before == level { continue }
                let (hardware, picture) = DimBelow.split(scale: Double(before), dimBelow: m.dimBelow)
                tvRecovery.save(m.uuid, level: .init(value: raw ?? hardware, hardware: m.control == .ddc ? .ddc : .native,
                                                    picture: raw == nil ? picture : m.softFactor))
            }
            let ok = await write(m, level)
            if let why = cancellation() { return why }
            guard gen == generation else { return "the displays or settings changed while TV mode was starting" }
            guard ok else { return "could not dim \(m.label)" }
            mons[i].level = Double(level)
            Log.write("tv: dimmed \(m.label) to \(level)%")
        }
        return nil
    }

    /// TV mode ended: the next tick puts each monitor back at its level from before, then automatic work resumes.
    func tvEnd() {
        tvOn = false
        detail = ""
        screensChanged()   // the monitors are screens of their own again
    }

    private func restoreTVBrightness() async {
        guard hasTVBrightnessToRestore else { return }
        let gen = generation
        for (i, m) in mons.enumerated() {
            let saved = tvRecovery.levels[m.uuid], software = tvSoftwareRecovery[m.uuid]
            guard saved != nil || software != nil, !ddcBusy.contains(m.id), !dragging.contains(m.id),
                  externalScreens().contains(where: { $0.uuid == m.uuid && $0.id == m.id }) else { continue }
            if let saved {
                // Old records used the slider scale. Even after a DDC fallback, that scale belongs to hardware.
                let legacyHardware: TV.BrightnessRecovery.Hardware?
                switch m.control {
                case .native: legacyHardware = .native
                case .ddc: legacyHardware = .ddc
                case .software, .none: legacyHardware = m.ddcGaveUp ? .ddc : nil
                }
                let depth = m.ddcGaveUp ? DimBelow.effective(config.monitor(for: m.name)?.dimBelow) : m.dimBelow
                guard let target = saved.restoreTarget(legacyHardware: legacyHardware, dimBelow: depth) else { continue }
                let ok = target.via == .ddc ? await writeDDCBrightness(m.uuid, target.value) : Native.set(m.id, target.value)
                guard gen == generation else { return }
                guard ok else { Log.write("tv: could not restore hardware brightness of \(m.label)"); continue }
                if m.control == .ddc || m.control == .native {
                    let pictureRestored = setPicture(i, m.dimBelow > 0 ? target.picture : 1)
                    let level = scaleOf(m, hardware: target.value)
                    mons[i].lastSet = nil   // the restored level is not a change made by hand
                    mons[i].level = Double(level)
                    if m.control == .ddc, target.via == .ddc { userWrote(m.id, ok: true, sent: level) }
                    guard pictureRestored else { continue }
                }
                tvRecovery.didRestore(m.uuid, succeeded: true)
                Log.write("tv: restored hardware brightness of \(m.label) to \(target.value)%")
            }
            if let software {
                // A control change already reset the software-only colour tables during detection.
                if m.control == .software {
                    guard setPicture(i, software) else { continue }
                    mons[i].lastSet = nil
                    mons[i].level = Double(SoftDim.scale(factor: software, depth: SoftDim.maxDepth))
                }
                tvSoftwareRecovery[m.uuid] = nil
            }
        }
    }

    private func readHardwareBrightness(_ m: Mon) async -> Int? {
        switch m.control {
        case .native: return Native.get(m.id)
        case .ddc:
            return await withCheckedContinuation { c in ddcQ.async { c.resume(returning: DDC.get(m.uuid)) } }
        case .software, .none: return nil
        }
    }

    private func readBrightness(_ m: Mon) async -> Int? {
        if m.control == .software { return SoftDim.scale(factor: m.softFactor, depth: SoftDim.maxDepth) }
        return await readHardwareBrightness(m).map { scaleOf(m, hardware: $0) }
    }

    private func writeDDCBrightness(_ uuid: String, _ level: Int) async -> Bool {
        await withCheckedContinuation { c in ddcQ.async { c.resume(returning: DDC.set(uuid, level)) } }
    }

    /// A hardware reading as a position on the monitor's scale, with the picture factor in force now.
    func scaleOf(_ m: Mon, hardware: Int) -> Int {
        let now = mons.first { $0.uuid == m.uuid } ?? m
        return DimBelow.scale(hardware: hardware, factor: now.softFactor, dimBelow: now.dimBelow)
    }

    /// Sends an automatic level; false when the monitor did not take it.
    func write(_ m: Mon, _ v: Int) async -> Bool {
        log("set \"\(m.label)\" → \(v)")
        // `v` is a position on the scale (DimBelow): the hardware level, plus a picture factor below the hardware's lowest.
        // Darker: the picture first, then the hardware; brighter: the other way round. Not a success unless both took.
        let gen = generation
        let (hw, f) = m.control == .software ? (0, SoftDim.factor(scale: Double(v), depth: SoftDim.maxDepth))
                                              : DimBelow.split(scale: Double(v), dimBelow: m.dimBelow)
        let darker = f < (mons.first { $0.uuid == m.uuid }?.softFactor ?? 1)
        func picture() -> Bool {   // after any wait: the displays may have changed meanwhile
            guard gen == generation, let i = mons.firstIndex(where: { $0.uuid == m.uuid }) else { return false }
            return setPicture(i, f)
        }
        if darker, !picture() { return false }
        let ok: Bool
        switch m.control {
        case .native: ok = Native.set(m.id, hw)
        case .ddc: ok = await writeDDCBrightness(m.uuid, hw)
        case .none: return false
        case .software: return picture()
        }
        return ok && (darker || picture())
    }

    /// Sun, blind, lights and levels from the configured source; nil when there is nothing to act on.
    func inputs() async -> Inputs? {
        func fromSun(_ note: String?) -> Inputs? {
            guard let l = config.location else { return nil }
            let e = solarElevation(latitude: l.latitude, longitude: l.longitude)
            let where_ = e >= 0 ? String(format: "%.1f° above the horizon", e) : String(format: "%.1f° below the horizon", -e)
            let keep = source == .homeAssistant   // a sun-only config uses its own levels
            var i = Inputs(elev: e, pos: keep ? lastHAPos ?? 100 : 100, lights: false, levels: keep ? lastHALevels : [:],
                           line: note ?? "Sun · " + where_, hasBlind: keep && lastHAPos != nil)
            // A sun-only config has no lights.
            i.lastLights = keep ? haLights.held(url: config.homeAssistant?.url, entity: config.homeAssistant?.lights, now: Date().timeIntervalSince1970) : nil
            if lightNow != nil {   // no reading: back to the sun's rule, gently
                i.light = stepLight(toward: 1)
                if config.homeAssistant?.light != nil { lightStatus = "Home Assistant is not answering: going back to the sun's height alone." }
            }
            return i
        }
        switch source {
        case .off: return nil
        case .sun:
            problem = configProblem
            return fromSun(nil)
        case .homeAssistant:
            guard let ha = config.homeAssistant else { return nil }
            if let cur = TokenGate.destination(ha), TokenGate.decide(ha) == .ask {
                // Changed underneath since the token was last used here, or never approved here: no call at all until Use. The sun stands in, as in an outage.
                if tokenHeld != cur { tokenHeld = cur; Log.write(TokenDestinationRule.heldLine(current: cur, remembered: TokenGate.remembered)) }
                let show = TokenDestinationRule.showQuestion(current: cur, dismissed: tokenDismissed,
                                                             dismissedAt: tokenDismissedAt?.timeIntervalSince1970, now: Date().timeIntervalSince1970)
                let q = show ? TokenDestinationRule.question(current: cur, remembered: TokenGate.remembered) : nil
                if tokenQuestion != q { tokenQuestion = q }
                problem = configProblem
                guard config.location != nil else { detail = "Home Assistant · waiting for your OK"; return nil }
                auto = automaticFallback(hasSwitch: !(ha.autoSwitch ?? "").isEmpty, lastFromHA: lastHAAuto,
                                         local: UserDefaults.standard.object(forKey: "auto") as? Bool ?? true, pending: pendingAuto?.value)
                return fromSun(nil)
            }
            if tokenQuestion != nil { tokenQuestion = nil }
            tokenHeld = nil
            // A config reload during a wait below makes this answer (or failure) belong to the old config: record
            // nothing from it (outage time, cached levels, errors). The tick drops it too; a new tick follows.
            let gen = generation
            let readStarted = Date().timeIntervalSince1970   // a toggle or delivery after this is newer than what this read shows
            var result = await HAClient.state(ha, mons)
            guard gen == generation else { return nil }
            for delay in HAErrorRule.retryDelays {   // a first failure after launch, wake or docking is usually brief
                guard case .failure(let failure) = result, failure.isTransient else { break }
                if haDownSince == nil { Log.write("home assistant: retrying in \(Int(delay)) s (\(HAClient.lastCause ?? "no answer"))") }   // once, not every tick of an outage
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard gen == generation else { return nil }
                result = await HAClient.state(ha, mons)
                guard gen == generation else { return nil }
            }
            switch result {
            case .success(let s):
                let missing = s.missingEntities(ha)
                let note = HAState.noValueNote(missing)
                problem = HAState.problemLine(config: configProblem, missing: missing) ?? push.problem   // push last: the REST tick still works
                if let note {
                    if HAErrorRule.shouldLog(message: note, lastMessage: missingNoteShown, lastLogged: missingNoteLoggedAt?.timeIntervalSince1970,
                                             now: Date().timeIntervalSince1970) {
                        Log.write("home assistant: \(note)"); missingNoteLoggedAt = Date()
                    }
                } else { missingNoteLoggedAt = nil }
                missingNoteShown = note
                if lastHAError != nil {
                    let mins = haDownSince.map { Int(Date().timeIntervalSince($0) / 60) } ?? 0
                    Log.write("home assistant: ok" + (mins > 0 ? " again after \(mins) min" : ""))
                    lastHAError = nil
                }
                // A restarted Home Assistant forgets the states posted to it: publish them again after an outage.
                if haDownSince != nil { publishAgain() }
                haDownSince = nil; haLoggedAt = nil
                localNetworkBlocked = false
                // A helper Home Assistant gives no value for keeps its last good one; `reported` stays what it answered.
                haDecidedAt = Date().timeIntervalSince1970
                var rows = s.m
                for m in mons {
                    guard let row = s.m[m.uuid] else { continue }
                    rows[m.uuid] = haLevelsSeen.apply(row: row, url: ha.url, entities: [m.ha?.day, m.ha?.blindDown, m.ha?.night, m.ha?.nightLights])
                }
                lastHALevels = rows.mapValues(fallbackLevels)
                let room = haLights.apply(url: ha.url, entity: ha.lights, reported: HARoom(lights: s.lights, bri: s.bri, sat: s.sat),
                                          gone: s.lightsGone, now: haDecidedAt)
                let pos = ha.cover != nil ? blindPosition(reported: s.pos, last: lastHAPos) : 100
                lastHAPos = ha.cover != nil ? pos : nil
                // A choice made here and not shown by Home Assistant yet stands (an outage, a stale "on"): send it again.
                let verdict = autoVerdict(fromHA: s.auto, pending: pendingAuto, readStarted: readStarted)
                if pendingAuto != verdict.pending { pendingAuto = verdict.pending }
                if verdict.push != nil { deliverAuto(ha) }
                if let a = verdict.auto, lastHAAuto != a { lastHAAuto = a }
                // A switch Home Assistant has no value for leaves Automatic as it was, as in an outage.
                auto = automaticNow(hasSwitch: !(ha.autoSwitch ?? "").isEmpty, fromHA: verdict.auto, lastFromHA: lastHAAuto,
                                    local: UserDefaults.standard.object(forKey: "auto") as? Bool ?? true)
                // A sun entity Home Assistant does not have: the computed sun when there is a location, else night as before.
                let elev = s.elev ?? config.location.map { solarElevation(latitude: $0.latitude, longitude: $0.longitude) } ?? -10
                let sun = Int((daylightFraction(elevation: elev, tuning: config.tuned) * 100).rounded())
                var line = "Home Assistant · sun \(sun)%"
                if ha.cover != nil { line += " · blind \(Int(pos))%" }
                if ha.lights != nil { line += lightsNote(lights: room.lights, bri: room.bri, sat: room.sat, tuning: config.tuned) }
                var i = Inputs(elev: elev, pos: pos, lights: room.lights, levels: rows, line: line, fromHA: true,
                               hasBlind: ha.cover != nil, bri: room.bri, sat: room.sat)
                i.reported = s.m
                i.elevReported = s.elev != nil
                if let e = ha.light, Config.isEntityId(e), let loc = config.location {
                    noteLightUnit(e, s.lightUnit)
                    Task { await self.refreshLightReference(ha) }   // off the tick: the history call can take seconds
                    // A sensor that has not reported for 15 minutes is stuck, not dark.
                    let reading = (s.light ?? -1) >= 0 && (s.lightAge ?? 0) < 900 ? s.light : nil
                    // The sun here, as the reference was learned (Home Assistant's sun may be set elsewhere).
                    let here = solarElevation(latitude: loc.latitude, longitude: loc.longitude)
                    let ratio = lightRefFor.hasPrefix("\(e) \(lightUnit?.unit ?? "") ") ? lightRatio(value: reading, elev: here,
                                           morning: sunRising(latitude: loc.latitude, longitude: loc.longitude, at: Date()), reference: lightRef) : nil
                    i.lightRatio = ratio
                    i.light = stepLight(toward: lightCap(ratio: ratio, floor: config.tuned.cloudyDaylight / 100))
                    if let r = ratio {
                        i.line += " · light \(Int((r * 100).rounded()))%"
                        lightStatus = "Now \(Int((r * 100).rounded()))% of a clear sky, so daylight counts at most \(Int((i.light * 100).rounded()))%."
                    } else if !lightRef.isEmpty {
                        // A solar sensor sits at 0 and stops reporting after sunset: that is night, not a stuck sensor.
                        lightStatus = here <= 0 ? "The sun is down: the sensor counts again in the morning."
                            : reading == nil ? "No reading from the sensor right now: going back to the sun's height alone."
                            : "Too little sun to compare right now: the sun's height alone decides."
                    }
                } else {
                    lightStatus = nil
                    if lightNow != nil { i.light = stepLight(toward: 1) }
                }
                return i
            case .failure(let f):
                var blocked = false
                if f == .unreachable {
                    blocked = await LocalNetworkProbe.blocked(url: ha.url, errorCode: HAClient.lastCode)
                    guard gen == generation else { return nil }
                }
                let message = blocked ? LocalNetworkBlock.message : HAClient.describe(f, ha)
                let logMessage = blocked ? LocalNetworkBlock.logMessage : message
                if HAErrorRule.shouldLog(message: logMessage, lastMessage: lastHAError, lastLogged: haLoggedAt?.timeIntervalSince1970,
                                         now: Date().timeIntervalSince1970) {
                    let still = haLoggedAt != nil && logMessage == lastHAError
                    Log.write("home assistant: \(logMessage)" + (HAClient.lastCause.map { " (\($0))" } ?? "")
                              + (still ? ", still, for \(Int(Date().timeIntervalSince(haDownSince ?? Date()) / 60)) min" : ""))
                    haLoggedAt = Date()
                }
                lastHAError = logMessage
                if haDownSince == nil { haDownSince = Date() }
                haDecidedAt = Date().timeIntervalSince1970
                let transient = f.isTransient
                let show = HAErrorRule.shouldShow(transient: transient, downSince: haDownSince!.timeIntervalSince1970,
                                                  now: Date().timeIntervalSince1970)
                problem = show ? message : configProblem ?? push.problem
                localNetworkBlocked = blocked && show
                if f == .noToken || f == .rejected { detail = "Home Assistant · not connected" }
                if let due = HACacheRule.fallbackDeadline(downSince: haDownSince!.timeIntervalSince1970, after: config.tuned.haFallbackSeconds,
                                                          hasLocation: config.location != nil), due <= haDecidedAt {
                    auto = automaticFallback(hasSwitch: !(ha.autoSwitch ?? "").isEmpty, lastFromHA: lastHAAuto,
                                             local: UserDefaults.standard.object(forKey: "auto") as? Bool ?? true, pending: pendingAuto?.value)
                    return fromSun(nil)   // the error line under it says Home Assistant is unreachable
                }
                if show { detail = "Home Assistant · not connected" }
                return nil
            }
        }
    }
}

/// A monitor's Home Assistant level helpers as one key (HACacheRule.levelsKey).
private func levelsKey(_ h: MonitorHA?) -> String? {
    HACacheRule.levelsKey(day: h?.day, blindDown: h?.blindDown, night: h?.night, nightLights: h?.nightLights)
}

extension Daylit {
    /// A monitor Daylit controls is connected, so the keyboard's brightness keys have something to do.
    var hasControllableMonitor: Bool { mons.contains { $0.control != .none } }
    /// The brightness shortcut registered right now, for the permission explanation; nil when none is.
    var accessibilityDetail: String { AccessibilityPrompt.detail(shortcuts: HotKeys.shared.ok ? HotKeys.shared.pairText : nil) }
    /// "Not now" on the panel's explanation; Settings → Keyboard Shortcuts keeps offering the button.
    func dismissAccessibilityHint() {
        accessibilityHintDismissed = true
        UserDefaults.standard.set(true, forKey: "accessibilityHintDismissed")
    }
}
