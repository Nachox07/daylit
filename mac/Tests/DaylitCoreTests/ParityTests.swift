// The shared cases in tests/parity/: the Windows tests run the same files (windows/tests/ParityTests.cs),
// so the two apps cannot drift apart on these rules. CONTRIBUTING.md → Shared test cases says how to add one.
import XCTest
@testable import DaylitCore

/// ColorSync as the restore sees it, for the shared cases: what the display shows, and which steps the system refuses.
private final class FakeProfile: ColorProfileAccess {
    var shown: String?, readable: Bool, putOk: Bool, stuck: Bool, unreadableAfter: Bool, put: [Any] = []
    init(_ i: [String: Any]) {
        shown = i["current"] as? String; readable = (i["readable"] as? NSNumber)?.boolValue ?? false; putOk = (i["putOk"] as? NSNumber)?.boolValue ?? false
        stuck = (i["stuck"] as? NSNumber)?.boolValue ?? false; unreadableAfter = (i["unreadableAfter"] as? NSNumber)?.boolValue ?? false
    }
    func current() -> (readable: Bool, name: String?) { (readable, shown) }
    func put(_ name: String?) -> Bool {
        put.append(name.map { $0 as Any } ?? NSNull())
        if putOk && !stuck { shown = name }
        if unreadableAfter { readable = false }
        return putOk
    }
}

final class ParityTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../tests/parity").standardizedFileURL

    /// Each file in tests/parity and the function that runs one of its cases (`fn`, `in`) → the result as JSON values.
    static let runners: [String: (String, [String: Any]) throws -> Any] = [
        "update.json": update, "ha-numbers.json": haNumbers, "levels.json": levels, "hold.json": hold,
        "config-load.json": config, "config-edit.json": configEdit, "suggest.json": suggest, "ha-cache.json": haCache, "read-state.json": readState,
        "write-commit.json": writeCommitCase, "inputs.json": inputs, "volume.json": volume, "display-off.json": displayOff, "color.json": color, "dim-below.json": dimBelow, "soft-dim.json": softDim, "warmth.json": warmth,
        "motion.json": motion, "push-status.json": pushStatus, "shortcuts.json": shortcuts, "sleep-screens.json": sleepScreens,
        "action-feedback.json": actionFeedback, "cli-args.json": cliArgs, "audio.json": audioCases,
        "audio-setup.json": audioSetupCases,
        "config-keys.json": configKeys, "token-destination.json": tokenDestination, "redirects.json": redirects, "config-roundtrip.json": configRoundTrip, "numeric-inputs.json": numericInputs,
    ]

    /// Catch fixtures that are missing or have no runner.
    func testEverySharedCase() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.dir.path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertFalse(files.isEmpty, "no cases found in \(Self.dir.path)")
        XCTAssertEqual(files, Self.runners.keys.sorted(), "tests/parity files must match the registered fixtures")
        for f in files where Self.runners[f] != nil { try run(f) }
    }

    func run(_ file: String) throws {
        let d = try Data(contentsOf: Self.dir.appendingPathComponent(file))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]], "\(file) has no cases")
        guard let runner = Self.runners[file] else { return }
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as? String ?? "?", fn = c["fn"] as? String ?? "?"
            let input = c["in"] as? [String: Any] ?? [:]
            do {
                let got = try runner(fn, input)
                if !Self.same(c["out"] ?? NSNull(), got) {
                    XCTFail("\(file): \(name): expected \(Self.show(c["out"] ?? NSNull())), got \(Self.show(got))")
                }
            } catch {
                XCTFail("\(file): \(name): \(error)")
            }
        }
    }

    struct UnknownFunction: Error, CustomStringConvertible { let fn: String; var description: String { "no runner for fn \"\(fn)\"" } }

    // MARK: the areas

    static func update(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "isNewer": return UpdateCheck.isNewer(str(i["a"]), than: str(i["b"]))
        case "parse": return UpdateCheck.parse(str(i["s"])).map { $0 as Any } ?? NSNull()
        case "isDevBuild": return UpdateCheck.isDevBuild(optStr(i["v"]))
        case "versionLine": return UpdateCheck.versionLine(optStr(i["v"]))
        case "releasePage": return UpdateCheck.releasePage(optStr(i["v"])) ?? NSNull()
        case "due": return UpdateCheck.due(elapsed: optNum(i["elapsed"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func haNumbers(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "bound":
            let v = num(i["v"])
            switch str(i["kind"]) {
            case "elevation": return HABounds.elevation(v)
            case "position": return HABounds.position(v)
            case "brightness": return HABounds.brightness(v)
            case "saturation": return HABounds.saturation(v)
            case "reading": return HABounds.reading(v)
            case "age": return HABounds.age(v)
            case let k: throw UnknownFunction(fn: "bound " + k)
            }
        case "row": return HABounds.row(nums(i["r"]))
        case "lightsNote": return lightsNote(lights: bool(i["lights"]), bri: num(i["bri"]), sat: num(i["sat"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func levels(_ fn: String, _ i: [String: Any]) throws -> Any {
        func nullable<T>(_ v: T?) -> Any { v.map { $0 as Any } ?? NSNull() }
        switch fn {
        case "target":
            let l = nums(i["levels"])
            return target(day: l[0], blindDown: l[1], night: l[2], elev: num(i["elev"]), pos: num(i["pos"]), lights: bool(i["lights"]),
                          light: optNum(i["light"]) ?? 1, nightLights: l.count > 3 && l[3] >= 0 ? l[3] : nil)
        case "blindPosition": return blindPosition(reported: num(i["reported"]), last: optNum(i["last"]))
        case "clampLevel": return clampLevel(num(i["v"]))
        case "automaticNow":
            return automaticNow(hasSwitch: bool(i["hasSwitch"]), fromHA: optBool(i["fromHA"]), lastFromHA: optBool(i["lastFromHA"]), local: bool(i["local"]))
        case "automaticFallback": return automaticFallback(hasSwitch: bool(i["hasSwitch"]), lastFromHA: optBool(i["lastFromHA"]), local: bool(i["local"]), pending: optBool(i["pending"]))
        case "autoVerdict":
            let p = (i["pending"] as? [String: Any]).map { AutoPending(value: bool($0["value"]), delivered: bool($0["delivered"]), changedAt: optNum($0["changedAt"]) ?? 0) }
            let v = autoVerdict(fromHA: optBool(i["fromHA"]), pending: p, readStarted: optNum(i["readStarted"]) ?? .infinity)
            return ["auto": nullable(v.auto), "pending": v.pending.map { ["value": $0.value, "delivered": $0.delivered] as [String: Any] } ?? NSNull(),
                    "push": nullable(v.push)] as [String: Any]
        case "storedAutomatic":
            return nullable(storedAutomatic(value: optBool(i["value"]), entity: optStr(i["entity"]), configured: optStr(i["configured"])))
        case "roomLights":
            return roomLights(reported: bool(i["reported"]), fromHA: bool(i["fromHA"]), last: optBool(i["last"]), hasNightLights: bool(i["hasNightLights"]))
        case "offsetWeight": return nullable(offsetWeight(sun: num(i["sun"]), setAt: num(i["setAt"]), age: optNum(i["age"])))
        case "userLevelWins": return userLevelWins(atRead: optInt(i["atRead"]), now: optInt(i["now"]), held: bool(i["held"]))
        case "levelToDecideOn": return levelToDecideOn(read: int(i["read"]), atRead: optInt(i["atRead"]), model: optInt(i["model"]), held: bool(i["held"]))
        case "levelAfterWrite":
            return nullable(levelAfterWrite(new: optInt(i["new"]), ok: bool(i["ok"]), atStart: optInt(i["atStart"]), now: optInt(i["now"]), held: bool(i["held"])))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func dimBelow(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "split":
            let r = DimBelow.split(scale: num(i["scale"]), dimBelow: num(i["dimBelow"]))
            return ["hardware": r.hardware, "factor": r.factor]
        case "scale": return DimBelow.scale(hardware: int(i["hardware"]), factor: num(i["factor"]), dimBelow: num(i["dimBelow"]))
        case "roundTrip":
            return nums(i["dimBelows"]).allSatisfy { d in
                (0...100).allSatisfy { s in
                    let r = DimBelow.split(scale: Double(s), dimBelow: d)
                    return DimBelow.scale(hardware: r.hardware, factor: r.factor, dimBelow: d) == s
                }
            }
        case "effective": return DimBelow.effective(optNum(i["v"]))
        case "nextAfterRefusal": return DimBelow.nextAfterRefusal(num(i["dimBelow"]))
        case "parseField":
            let r = DimBelow.parseField(str(i["text"]))
            return ["ok": r.ok, "value": r.value.map { $0 as Any } ?? NSNull()]
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func warmth(_ fn: String, _ i: [String: Any]) throws -> Any {
        func rgb(_ f: (r: Double, g: Double, b: Double)) -> [String: Any] { ["r": f.r, "g": f.g, "b": f.b] }
        switch fn {
        case "retryDue": return Warmth.retryDue(failedAt: optNum(i["failedAt"]), now: num(i["now"]))
        case "shouldWrite": return Warmth.shouldWrite(next: num(i["next"]), written: num(i["written"]), held: bool(i["held"]), tintHeld: bool(i["tintHeld"]), eased: bool(i["eased"]))
        case "elevation": return Warmth.elevation(location: optNum(i["location"]), home: optNum(i["home"]), homeAge: optNum(i["homeAge"])).map { $0 as Any } ?? NSNull()
        case "effective": return Warmth.effective(optNum(i["v"]))
        case "amount": return Warmth.amount(elevation: num(i["elevation"]), nightOnly: bool(i["nightOnly"]))
        case "degree": return Warmth.degree(strength: optNum(i["strength"]), amount: num(i["amount"]))
        case "factors": return rgb(Warmth.factors(degree: num(i["degree"])))
        case "step": return Warmth.step(current: num(i["current"]), target: num(i["target"]), seconds: num(i["seconds"]))
        case "changed": return Warmth.changed(applied: num(i["applied"]), next: num(i["next"]))
        case "tableFactors": return rgb(Warmth.tableFactors(dim: num(i["dim"]), degree: num(i["degree"])))
        case "monotonic":
            return (i["nightOnly"] as? [Any] ?? []).allSatisfy { n in
                let night = (n as? NSNumber)?.boolValue ?? false
                var last = 0.0
                for k in 0...120 {
                    let a = Warmth.amount(elevation: 30 - Double(k) * 0.5, nightOnly: night)
                    if a < last { return false }
                    last = a
                }
                return last == 1
            }
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func softDim(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "factor": return SoftDim.factor(scale: num(i["scale"]), depth: num(i["depth"]))
        case "scale": return SoftDim.scale(factor: num(i["factor"]), depth: num(i["depth"]))
        case "roundTrip":
            return nums(i["depths"]).allSatisfy { d in (0...100).allSatisfy { s in SoftDim.scale(factor: SoftDim.factor(scale: Double(s), depth: d), depth: d) == s } }
        case "nextAfterRefusal": return SoftDim.nextAfterRefusal(num(i["depth"]))
        case "noHardware":
            return SoftDim.noHardware(failedReads: int(i["failedReads"]), readable: bool(i["readable"]), writeOnly: bool(i["writeOnly"]), writeFailing: bool(i["writeFailing"]), latched: bool(i["latched"]))
        case "startLevel": return SoftDim.startLevel(lastSet: optInt(i["lastSet"])).map { $0 as Any } ?? NSNull()
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func actionFeedback(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "inputFailed": return ActionFeedback.inputFailed(monitor: str(i["monitor"]), input: str(i["input"]))
        case "volumeFailed": return ActionFeedback.volumeFailed(monitor: str(i["monitor"]))
        case "pictureFailed": return ActionFeedback.pictureFailed(turningOn: bool(i["turningOn"]), monitor: str(i["monitor"]), reason: optStr(i["reason"]))
        case "duplicateScreen": return ActionFeedback.duplicateScreen(monitor: str(i["monitor"]))
        case "screenUnclear": return ActionFeedback.screenUnclear
        case "canTellAgain": return ActionFeedback.canTellAgain(secondsSinceLast: (i["secondsSinceLast"] as? NSNumber)?.doubleValue, text: String(repeating: "x", count: int(i["length"])))
        case "holdSeconds": return ActionFeedback.holdSeconds(String(repeating: "x", count: int(i["length"])))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func motion(_ fn: String, _ i: [String: Any]) throws -> Any {
        func r6(_ v: Double) -> Double { (v * 1_000_000).rounded() / 1_000_000 }
        switch fn {
        case "constant":
            switch str(i["name"]) {
            case "glideSeconds": return Motion.glideSeconds
            case "fadeInSeconds": return Motion.fadeInSeconds
            case "holdSeconds": return Motion.holdSeconds
            case "fadeOutSeconds": return Motion.fadeOutSeconds
            case "curve": return [Motion.curve.x1, Motion.curve.y1, Motion.curve.x2, Motion.curve.y2]
            case let n: throw UnknownFunction(fn: "constant " + n)
            }
        case "ease": return r6(Motion.ease(num(i["t"])))
        case "glides": return Motion.glides(from: num(i["from"]), to: num(i["to"]))
        case "shown": return r6(Motion.shown(from: num(i["from"]), to: num(i["to"]), elapsed: num(i["elapsed"])))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func holdState(_ v: Any?) -> HoldState {
        let s = v as? [String: Any] ?? [:]
        return HoldState(lastSet: optInt(s["lastSet"]), lastTarget: optInt(s["lastTarget"]), remoteSeen: optNum(s["remoteSeen"]),
                         offset: optInt(s["offset"]), offsetSun: optNum(s["offsetSun"]), offsetAt: optNum(s["offsetAt"]),
                         remoteValue: optNum(s["remoteValue"]))
    }

    static func holdJSON(_ st: HoldState) -> [String: Any] {
        func n<T>(_ v: T?) -> Any { v.map { $0 as Any } ?? NSNull() }
        return ["lastSet": n(st.lastSet), "lastTarget": n(st.lastTarget), "remoteSeen": n(st.remoteSeen), "remoteValue": n(st.remoteValue),
                "offset": n(st.offset), "offsetSun": n(st.offsetSun), "offsetAt": n(st.offsetAt)]
    }

    /// Days are whole UTC days of the time, so the cases do not depend on the machine's time zone.
    static func utcDay(_ t: Double) -> Int { Int((t / 86400).rounded(.down)) }

    static func hold(_ fn: String, _ i: [String: Any]) throws -> Any {
        let place = (i["place"] as? [String: Any]).map { (latitude: num($0["lat"]), longitude: num($0["lon"])) }   // optional in every case
        if fn == "offsetExpired" {
            return offsetExpired(holdState(i["state"]), now: num(i["now"]), sun: num(i["sun"]), dayOf: utcDay, place: place)
        }
        guard fn == "decide" || fn == "slider" else { throw UnknownFunction(fn: fn) }
        let state = holdState(i["state"])
        let remote = (i["remote"] as? [String: Any]).map { RemoteSet(value: num($0["value"]), changed: num($0["changed"])) }
        let step = decide(current: int(i["current"]), want: int(i["want"]), remote: remote, state: state, here: bool(i["here"]),
                          auto: bool(i["auto"]), dragging: bool(i["dragging"]), sun: num(i["sun"]), touched: bool(i["touched"]),
                          now: num(i["now"]), dayOf: utcDay, place: place)
        func n<T>(_ v: T?) -> Any { v.map { $0 as Any } ?? NSNull() }
        if fn == "slider" { return step.level ?? int(i["current"]) }   // what the slider shows after the tick
        return ["write": n(step.write), "remote": n(step.remote), "applied": step.applied, "manual": step.manual,
                "state": holdJSON(step.state)] as [String: Any]
    }

    /// `level`: the new slider level the tick decided (null: none).
    static func color(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "choice":
            let c = ColorRule.choice(profile: optStr(i["profile"]), preset: optInt(i["preset"]), darkProfile: optStr(i["darkProfile"]),
                                     darkPreset: optInt(i["darkPreset"]), byAppearance: bool(i["byAppearance"]), dark: bool(i["dark"]))
            return ["profile": c.profile.map { $0 as Any } ?? NSNull(), "preset": c.preset.map { $0 as Any } ?? NSNull()] as [String: Any]
        case "decide":
            let seen = ColorRule.Seen(period: i["seenPeriod"] is NSNull || i["seenPeriod"] == nil ? nil : bool(i["seenPeriod"]), target: optStr(i["seenTarget"]))
            return ColorRule.decide(target: optStr(i["target"]), current: optStr(i["current"]), seen: seen, period: bool(i["period"])).rawValue
        case "timeline":
            // One display over several passes: a pass is an appearance switch, a wake, a reload or a display change.
            var display = optStr(i["display"])
            var seen = ColorRule.Seen()
            var shown: [Any] = []
            for step in i["steps"] as? [[String: Any]] ?? [] {
                if let hand = optStr(step["hand"]) { display = hand }
                let dark = bool(step["dark"]), byAppearance = bool(i["byAppearance"])
                let target = ColorRule.choice(profile: optStr(i["profile"]), preset: nil, darkProfile: optStr(i["darkProfile"]), darkPreset: nil,
                                              byAppearance: byAppearance, dark: dark).profile
                let period = ColorRule.period(byAppearance: byAppearance, dark: dark)
                seen = ColorRule.settledAfterEmpty(target: target, seen: seen, period: period)
                if bool(step["idle"]) { seen = ColorRule.enteredStretch(seen: seen, period: period); shown.append(display ?? NSNull()); continue }
                switch ColorRule.decide(target: target, current: display, seen: seen, period: period) {
                case .skip: break
                case .record: seen = .init(period: period, target: target)
                case .write: if !bool(step["refuse"]) { display = target; seen = .init(period: period, target: target) }
                }
                shown.append(display ?? NSNull())
            }
            return shown
        case "shouldRestore": return ColorRule.shouldRestore(lastWritten: optStr(i["lastWritten"]), current: optStr(i["current"]))
        case "restoreStep":
            let step = ColorRule.restoreStep(lastWritten: optStr(i["lastWritten"]), current: optStr(i["current"]), readable: bool(i["readable"]))
            return step == .restore ? "restore" : step == .drop ? "drop" : "keep"
        case "restoredAs": return ColorRule.restoredAs(wanted: optStr(i["wanted"]), readBack: optStr(i["readBack"]))
        case "colorRestore":
            let fake = FakeProfile(i)
            let r = ColorRestore.profile(last: optStr(i["last"]), confirmed: (i["confirmed"] as? [String]) ?? [], pending: optStr(i["pending"]), before: optStr(i["before"]), access: fake)
            let name: String
            switch r { case .done: name = "done"; case .retryLater: name = "retryLater"; case .failed: name = "failed" }
            return ["result": name, "put": fake.put] as [String: Any]
        case "profileCleared": return ColorRule.profileCleared(profile: optStr(i["profile"]), darkProfile: optStr(i["darkProfile"]), byAppearance: bool(i["byAppearance"]))
        case "presets": return ColorRule.presets(fromCapabilities: str(i["caps"])).map { $0 as Any } ?? NSNull()
        case "presetToSend":
            let listed = isNull(i["listed"]) ? nil : (i["listed"] as? [Any] ?? []).map { int($0) }
            return ColorRule.presetToSend(optInt(i["value"]), listed: listed).map { $0 as Any } ?? NSNull()
        case "presetName": return ColorRule.presetName(int(i["v"]))
        case "isDisplayProfile":
            let hex = Array(str(i["header"]))
            let bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) }
            return ColorRule.isDisplayProfile(header: bytes)
        default: throw UnknownFunction(fn: fn)
        }
    }
    static func writeCommitCase(_ fn: String, _ i: [String: Any]) throws -> Any {
        guard fn == "writeCommit" else { throw UnknownFunction(fn: fn) }
        var step = Step(state: holdState(i["state"]), applied: 0)
        step.level = optInt(i["level"])
        step.remote = optInt(i["remote"])
        guard let c = writeCommit(step: step, before: holdState(i["before"]), ok: bool(i["ok"]), clearedMeanwhile: bool(i["clearedMeanwhile"]),
                                  controlChanged: bool(i["controlChanged"]), levelAtStart: optInt(i["levelAtStart"]),
                                  levelNow: optInt(i["levelNow"]), held: bool(i["held"]), sameHelper: optBool(i["sameHelper"]) ?? true) else { return NSNull() }
        return ["state": holdJSON(c.state), "level": c.level.map { $0 as Any } ?? NSNull(), "carryRemote": c.carryRemote] as [String: Any]
    }

    static func config(_ fn: String, _ i: [String: Any]) throws -> Any {
        guard fn == "parse" else { throw UnknownFunction(fn: fn) }
        let (c, err) = Config.parse(Data(str(i["text"]).utf8))
        let (source, sourceProblem) = (c ?? Config()).resolvedSource()
        let problem = c == nil ? "json" : err != nil ? "value" : sourceProblem != nil ? "source" : "none"
        let name: String
        switch source { case .off: name = "off"; case .sun: name = "sun"; case .homeAssistant: name = "homeAssistant" }
        return ["problem": problem, "source": name]
    }

    /// A SettingsEdit from the shared cases' JSON.
    static func settingsEdit(_ json: Any?) -> SettingsEdit {
        let e = json as? [String: Any] ?? [:]
        let monitors = (e["monitors"] as? [[String: Any]] ?? []).map { j -> SettingsEdit.Monitor in
            var m = SettingsEdit.Monitor(name: str(j["name"]), suggestedMatch: str(j["suggestedMatch"]), label: str(j["label"]),
                                         day: int(j["day"]), blindDown: int(j["blindDown"]), night: int(j["night"]))
            m.colorEditable = bool(j["colorEditable"])
            m.colorProfile = optStr(j["colorProfile"]); m.colorProfileDark = optStr(j["colorProfileDark"])
            m.colorPreset = optInt(j["colorPreset"]); m.colorPresetDark = optInt(j["colorPresetDark"])
            m.colorByAppearance = bool(j["colorByAppearance"])
            m.warmthEditable = bool(j["warmthEditable"]); m.warmth = optInt(j["warmth"]); m.warmthNightOnly = bool(j["warmthNightOnly"]); m.warmthNightOnlyEditable = bool(j["warmthNightOnlyEditable"])
            m.contrastEditable = bool(j["contrastEditable"]); m.contrast = optInt(j["contrast"])
            m.nightLightsEditable = bool(j["nightLightsEditable"]); m.nightLights = optInt(j["nightLights"])
            m.dimBelowEditable = bool(j["dimBelowEditable"]); m.dimBelow = optInt(j["dimBelow"])
            m.softwareDimEditable = bool(j["softwareDimEditable"]); m.softwareDim = bool(j["softwareDim"])
            return m
        }
        var edit = SettingsEdit(source: str(e["source"]), latitude: optNum(e["latitude"]), longitude: optNum(e["longitude"]), monitors: monitors,
                                haURL: optStr(e["haURL"]) ?? "", autoSwitch: optStr(e["autoSwitch"]) ?? "", sun: optStr(e["sun"]) ?? "",
                                cover: optStr(e["cover"]) ?? "", lights: optStr(e["lights"]) ?? "")
        edit.tuning = (e["tuning"] as? [String: Any] ?? [:]).mapValues { num($0) }
        edit.light = optStr(e["light"]) ?? ""
        edit.themeRoom = optBool(e["themeRoom"])
        return edit
    }

    static func configEdit(_ fn: String, _ i: [String: Any]) throws -> Any {
        let original = optStr(i["original"]).map { Data($0.utf8) }
        func saved(_ make: () throws -> Data) -> Any {
            guard let d = try? make() else { return ["error": true] }
            return (try? JSONSerialization.jsonObject(with: d)) ?? ["error": true]
        }
        switch fn {
        case "setLevels":
            let levels = (i["levels"] as? [String: Any] ?? [:]).mapValues { int($0) }
            return saved { try ConfigPatch.setLevels(levels, display: str(i["display"]), suggestedMatch: str(i["suggestedMatch"]), in: original) }
        case "apply": return saved { try ConfigPatch.apply(settingsEdit(i["edit"]), to: original) }
        case "patch":
            // The form against the form as loaded, written onto the file as it is now, after the user's answer to the conflicts.
            do {
                let baseline = optStr(i["baseline"]).map { Data($0.utf8) }, current = optStr(i["current"]).map { Data($0.utf8) } ?? baseline
                let changes = try ConfigPatch.changes(loaded: settingsEdit(i["loaded"]), edit: settingsEdit(i["edit"]), baseline: baseline)
                let conflicts = ConfigPatch.conflicts(changes, baseline: baseline, current: current, usbDirty: bool(i["usbDirty"]))
                let kept = ConfigPatch.resolve(changes, conflicts, keepMine: bool(i["keepMine"]))
                let out = try ConfigPatch.applyChanges(kept, to: current)
                return ["saved": try JSONSerialization.jsonObject(with: out), "conflicts": conflicts.map(\.text)]
            } catch { return ["error": true] }
        case "setCheckUpdates": return saved { try ConfigPatch.setCheckUpdates(bool(i["on"]), in: original) }
        case "setTurnOffTarget": return saved { try ConfigPatch.setTurnOffTarget(optStr(i["target"]), in: original) }
        case "setSleepScreens": return saved { try ConfigPatch.setSleepScreens(delay: int(i["delay"]), wakeOnDevices: bool(i["wakeOnDevices"]), in: original) }
        case "hasComments": return ConfigText.hasComments(Data(str(i["text"]).utf8))
        case "percent": return SettingsRule.percent(num(i["v"]))
        case "sourceTag": return SettingsRule.sourceTag(optStr(i["raw"]), resolved: str(i["resolved"]))
        case "closeAction": return SettingsRule.closeAction(dirty: bool(i["dirty"])).rawValue
        case "diskAction": return SettingsRule.diskAction(fileChanged: bool(i["fileChanged"]), dirty: bool(i["dirty"]), replacesDraft: bool(i["replacesDraft"])).rawValue
        case "problemBanner": return SettingsRule.problemBanner(optStr(i["problem"])) ?? NSNull()
        case "canSave": return SettingsRule.canSave(problem: optStr(i["problem"]), fileConflict: bool(i["fileConflict"]))
        case "monitorGroups": return MonitorMatch.groups(names: strs(i["names"]), matches: strs(i["matches"]))
        case "cardTitle": return MonitorMatch.cardTitle(strs(i["names"]))
        case "parseNumber": return SettingsRule.number(str(i["text"])).map { $0 as Any } ?? NSNull()
        case "newEntryMatches": return MonitorMatch.newEntryMatches(names: strs(i["names"]), existing: strs(i["existing"]))
        case "bestMatch": return MonitorMatch.best(name: str(i["name"]), matches: strs(i["matches"])).map { $0 as Any } ?? NSNull()
        case "matchNotes": return MonitorMatch.notes(names: strs(i["names"]), matches: strs(i["matches"]))
        case "entryKey": return MonitorMatch.entryKey(name: str(i["name"]), matches: strs(i["matches"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    /// The config bytes a save produces, for the round-trip runner (the same helpers configEdit uses).
    static func configEditData(_ fn: String, _ i: [String: Any], _ original: Data?) throws -> Data {
        switch fn {
        case "setLevels":
            let levels = (i["levels"] as? [String: Any] ?? [:]).mapValues { int($0) }
            return try ConfigPatch.setLevels(levels, display: str(i["display"]), suggestedMatch: str(i["suggestedMatch"]), in: original)
        case "apply": return try ConfigPatch.apply(settingsEdit(i["edit"]), to: original)
        case "setCheckUpdates": return try ConfigPatch.setCheckUpdates(bool(i["on"]), in: original)
        case "setTurnOffTarget": return try ConfigPatch.setTurnOffTarget(optStr(i["target"]), in: original)
        case "setSleepScreens": return try ConfigPatch.setSleepScreens(delay: int(i["delay"]), wakeOnDevices: bool(i["wakeOnDevices"]), in: original)
        default: throw UnknownFunction(fn: fn)
        }
    }

    /// Project the stored values that JSONDecoder actually populated, without duplicating CodingKeys.
    static func configValues(_ value: Any) -> Any {
        if let n = value as? WholeNumber { return n.value.map { $0 as Any } ?? NSNull() }
        let m = Mirror(reflecting: value)
        switch m.displayStyle {
        case .optional: return m.children.first.map { configValues($0.value) } ?? NSNull()
        case .collection: return m.children.map { configValues($0.value) }
        case .struct:
            var fields: [String: Any] = [:]
            for (key, child) in m.children {
                let v = configValues(child)
                if let key, !(v is NSNull) { fields[key] = v }
            }
            return fields
        default: return value
        }
    }

    static func configKeys(_ fn: String, _ i: [String: Any]) throws -> Any {
        guard fn == "configKeys" else { throw UnknownFunction(fn: fn) }
        let input = try XCTUnwrap(i["config"])
        let (parsed, error) = Config.parse(try JSONSerialization.data(withJSONObject: input))
        let c = try XCTUnwrap(parsed, error ?? "config probe did not decode")
        XCTAssertNil(error)
        // The Windows-only keys are ignored here: macOS decodes the config without them.
        var expected = try XCTUnwrap(input as? [String: Any])
        for path in (i["windowsOnly"] as? [String] ?? []) {
            let keys = path.split(separator: ".").map(String.init)
            XCTAssertEqual(keys.count, 2)
            var block = try XCTUnwrap(expected[keys[0]] as? [String: Any])
            XCTAssertNotNil(block.removeValue(forKey: keys[1]))
            expected[keys[0]] = block
        }
        XCTAssertTrue(same(expected, configValues(c)), "decoded config: \(show(configValues(c)))")
        let (source, sourceError) = c.resolvedSource()
        XCTAssertNil(sourceError)
        return ["source": String(describing: source), "sleepDelay": c.sleepDelay, "wakeOnDevices": c.wakeOnDevices]
    }

    static func configRoundTrip(_ fn: String, _ i: [String: Any]) throws -> Any {
        let original = str(i["original"]), old = str(i["old"]), new = str(i["new"])
        XCTAssertEqual(original.components(separatedBy: old).count, 2, "edit must match exactly once")
        let expected = Data(original.replacingOccurrences(of: old, with: new).utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("daylit-config-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        func load(_ data: Data) throws -> Config {
            try data.write(to: url, options: .atomic)
            let (cfg, err) = Config.load(from: url)
            XCTAssertEqual(try Data(contentsOf: url), data, "loading must preserve the file bytes")
            XCTAssertNil(err)
            XCTAssertNil(cfg.resolvedSource().1)
            return cfg
        }
        func object(_ data: Data) throws -> NSDictionary {
            try XCTUnwrap(JSONSerialization.jsonObject(with: ConfigText.relaxed(data)) as? NSDictionary)
        }
        let before = Data(original.utf8)
        _ = try load(before)
        let saved = try configEditData(fn, i, before)
        let reloaded = try load(saved), wanted = try load(expected)
        return [
            "preserved": try object(saved) == object(expected),
            "effective": same(configValues(wanted), configValues(reloaded)) && wanted.resolvedSource().0 == reloaded.resolvedSource().0,
            "stable": try configEditData(fn, i, saved) == saved,
        ]
    }

    static func numericInputs(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "config": return (try config("parse", i) as? [String: String])?["problem"] == "none"
        case "numeric-inputs/wholeInput":
            // WholeNumber deliberately decodes from a raw numeric token.
            let number = try JSONSerialization.data(withJSONObject: i["v"] ?? NSNull(), options: .fragmentsAllowed)
            return (try? JSONDecoder().decode(WholeNumber.self, from: number))?.value.map { $0 as Any } ?? NSNull()
        case "numeric-inputs/contrast":
            return ContrastRule.toWrite(configured: num(i["v"]), ddc: true, written: nil).map { $0 as Any } ?? NSNull()
        default:
            let parts = fn.split(separator: "/").map(String.init)
            guard parts.count == 2, parts[0] != "numeric-inputs", let run = runners[parts[0] + ".json"] else {
                throw UnknownFunction(fn: fn)
            }
            return try run(parts[1], i)
        }
    }

    static func suggest(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "applyClearsOffset": return Suggest.applyClearsOffset(mainInHA: optBool(i["mainInHA"]), fileWritten: bool(i["fileWritten"]))
        case "roundToStep":
            let s = i["step"] as? [String: Any] ?? [:]
            return Suggest.roundToStep(num(i["v"]), NumberStep(min: num(s["min"]), max: num(s["max"]), step: num(s["step"]))).map { $0 as Any } ?? NSNull()
        case "fmt": return Suggestion.fmt(num(i["v"]))
        case "sameLevels": return Suggest.sameLevels(nums(i["a"]), nums(i["b"]))
        case "numberStep":
            guard let st = NumberStep.parse(Data(str(i["json"]).utf8)) else { return NSNull() }
            return ["min": st.min, "max": st.max, "step": st.step]
        case "settleHolds":
            let c = i["context"] as? [String: Any] ?? [:]
            let ctx = SampleContext(follower: bool(c["follower"]), writeFailed: bool(c["writeFailed"]), idle: bool(c["idle"]),
                                    paused: bool(c["paused"]), sunFallback: bool(c["sunFallback"]))
            return Suggest.settleHolds(auto: bool(i["auto"]), offsetHeld: bool(i["offsetHeld"]), context: ctx)
        case "nextChange":
            let samples = nums(i["at"]).map { Sample(monitor: "m", chosen: 50, auto: 60, s: 1, p: 1, elev: 20, lights: false, levels: [70, 40, 20], at: $0) }
            return Suggest.nextChange(samples: samples, dismissedUntil: nums(i["dismissedUntil"]), now: num(i["now"])).map { $0 as Any } ?? NSNull()
        case "due": return Suggest.due(optNum(i["next"]), now: num(i["now"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func pushStatus(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "every": return PushRule.every(num(i["seconds"]))
        case "statusLine":
            let source: Source = str(i["source"]) == "homeAssistant" ? .homeAssistant : str(i["source"]) == "sun" ? .sun : .off
            return PushRule.statusLine(push: optBool(i["push"]), source: source, auto: bool(i["auto"]), paused: bool(i["paused"]),
                                       hasMonitors: bool(i["hasMonitors"]), tokenStored: bool(i["tokenStored"]), addressApproved: bool(i["addressApproved"]), rejected: bool(i["rejected"]),
                                       connected: bool(i["connected"]), onBattery: bool(i["onBattery"]),
                                       pollSeconds: num(i["pollSeconds"]), batteryPollSeconds: num(i["batteryPollSeconds"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func inputs(_ fn: String, _ i: [String: Any]) throws -> Any {
        func configured() -> [InputConfig?] {
            (i["configured"] as? [Any] ?? []).map { e in
                (e as? [String: Any]).map { InputConfig(value: optInt($0["value"]), name: optStr($0["name"])) }
            }
        }
        let listed: [Int]? = isNull(i["listed"]) ? nil : (i["listed"] as? [Any] ?? []).map { int($0) }
        switch fn {
        case "capabilities": return InputRule.capabilities(str(i["text"])).map { $0 as Any } ?? NSNull()
        case "choices":
            return InputRule.choices(listed: listed, configured: configured()).map { ["value": $0.value, "name": $0.name] as [String: Any] }
        case "menuIsFlat": return InputRule.menuIsFlat(monitorCount: int(i["monitorCount"]))
        case "menuLabels": return InputRule.menuLabels((i["labels"] as? [Any] ?? []).map { str($0) })
        case "target":
            let c = InputRule.choices(listed: listed, configured: configured())
            return InputRule.target(switchTo: optInt(i["switchTo"]), in: c).map { $0 as Any } ?? NSNull()
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func shortcuts(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "rows":
            return ShortcutList.rows(inputSwitching: bool(i["inputSwitching"]), volume: bool(i["volume"]), usbName: optStr(i["usbName"]))
                .map { [$0.title, $0.shortcut.key, $0.available, $0.note.map { $0 as Any } ?? NSNull()] as [Any] }
        case "powerTarget":
            switch ShortcutList.powerTarget(heldOff: int(i["heldOff"]), candidates: (i["candidates"] as? [Any] ?? []).map { int($0) }, focused: optInt(i["focused"]),
                                            targetShown: optInt(i["targetShown"]), targetHeld: optInt(i["targetHeld"])) {
            case .none: return NSNull()
            case .restore(let n): return ["restore": n]
            case .screen(let n): return n
            }
        case "keyAction":
            switch ShortcutList.keyAction(heldOff: int(i["heldOff"]), targetShown: optInt(i["targetShown"]), targetHeld: optInt(i["targetHeld"])) {
            case .restoreAll: return "restoreAll"
            case .byFocus: return "byFocus"
            case .restore(let n): return ["restore": n]
            case .turnOff(let n): return ["turnOff": n]
            }
        case "turnOffDetail": return ShortcutList.turnOffDetail(optStr(i["name"]))
        case "targetIndex":
            return TurnOffTarget.index(target: optStr(i["target"]), label: optStr(i["label"]), others: (i["others"] as? [Any] ?? []).map { str($0) },
                                       names: (i["names"] as? [Any] ?? []).map { str($0) }).map { $0 as Any } ?? NSNull()
        case "targetValue": return TurnOffTarget.value(match: optStr(i["match"]), name: str(i["name"]))
        case "recordKey":
            let kind: ShortcutKeyKind = ["escape": .escape, "tab": .tab, "modifier": .modifier][str(i["key"])] ?? .other
            return ShortcutRecording.classify(kind, ctrl: bool(i["ctrl"]), alt: bool(i["alt"]), shift: bool(i["shift"]), meta: bool(i["meta"]),
                                              altCounts: bool(i["altCounts"])).rawValue
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func audioSetupCases(_ fn: String, _ i: [String: Any]) throws -> Any {
        func direction(_ v: Any?) -> AudioDirection { str(v) == "input" ? .input : .output }
        func device(_ v: Any?) throws -> AudioDevice {
            let o = try XCTUnwrap(v as? [String: Any])
            return AudioDevice(name: str(o["name"]), uid: str(o["uid"]), transport: try XCTUnwrap(AudioTransport(rawValue: str(o["transport"]))))
        }
        func devices(_ v: Any?) throws -> [AudioDevice] { try (v as? [Any] ?? []).map(device) }
        func list(_ v: Any?) throws -> [AudioEntry] { try JSONDecoder().decode([AudioEntry].self, from: JSONSerialization.data(withJSONObject: XCTUnwrap(v))) }
        func draft() -> AudioDraft { AudioDraft(file: Data(str(i["file"]).utf8)) }
        switch fn {
        case "statuses":
            let w = try XCTUnwrap(i["world"] as? [String: Any])
            let world = AudioWorld(inputs: try devices(w["inputs"]), outputs: try devices(w["outputs"]), usb: Set(w["usb"] as? [String] ?? []),
                                   lidClosed: (w["lidClosed"] as? NSNumber)?.boolValue ?? false, host: str(w["host"]))
            let reports = AudioPriority.report(direction(i["direction"]), list: try list(i["list"]), world: world)
            return AudioSetup.statuses(reports, currentUID: i["current"] as? String).map(\.text)
        case "rows":
            let d = draft()
            return ["rows": d.rows(direction(i["direction"])).enumerated().map { n, r in
                        ["title": AudioSetup.title(r.entry, index: n), "extras": AudioSetup.extras(r), "usbEditable": AudioSetup.usbEditable(r),
                         "usb": AudioSetup.usbID(r.entry).map { $0 as Any } ?? NSNull()] as [String: Any] },
                    "problem": d.problem != nil, "problems": d.problems().count] as [String: Any]
        case "usbChoices":
            let attached = (i["attached"] as? [[String: Any]] ?? []).map { AudioUsbDevice(id: str($0["id"]), name: str($0["name"])) }
            return AudioSetup.usbChoices(attached: attached, current: i["current"] as? String).map { ["id": $0.id, "title": $0.title] }
        case "addable":
            return AudioSetup.addable(try devices(i["devices"]), list: try list(i["list"])).map(\.uid)
        case "save":
            var d = draft()
            for o in i["ops"] as? [[String: Any]] ?? [] {
                let dir = direction(o["direction"]), index = (o["index"] as? NSNumber)?.intValue ?? 0
                switch str(o["op"]) {
                case "add": d.add(dir, deviceName: str(o["name"]))
                case "remove": d.remove(dir, at: index)
                case "move": d.move(dir, at: index, by: (o["by"] as? NSNumber)?.intValue ?? 0)
                case "usb": d.setUsb(dir, at: index, to: o["id"] as? String)
                default: XCTFail("unknown op")
                }
            }
            if !d.changed { return str(i["file"]) }
            do { return String(decoding: try ConfigPatch.setAudio(d, in: Data(str(i["file"]).utf8)), as: UTF8.self) }
            catch { return ["refused": true] }
        case "conflicts":
            return ConfigPatch.conflicts([], baseline: Data(str(i["base"]).utf8), current: Data(str(i["current"]).utf8), usbDirty: false,
                                         audioKeys: i["keys"] as? [String] ?? []).map(\.label)
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func audioCases(_ fn: String, _ i: [String: Any]) throws -> Any {
        func decode<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
            try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value ?? NSNull(), options: .fragmentsAllowed))
        }
        if fn == "validate" { return AudioPriority.validate(try decode(AudioConfig.self, i["audio"])) }
        let d: AudioDirection = str(i["direction"]) == "input" ? .input : .output
        func device(_ v: Any?) throws -> AudioDevice {
            let o = try XCTUnwrap(v as? [String: Any])
            return AudioDevice(name: str(o["name"]), uid: str(o["uid"]), transport: try XCTUnwrap(AudioTransport(rawValue: str(o["transport"]))))
        }
        if fn == "logLine" { return AudioPriority.logLine(d, from: i["from"] as? String, to: try device(i["to"]), reason: str(i["reason"])) }
        let list = try decode([AudioEntry].self, i["list"])
        let w = try XCTUnwrap(i["world"] as? [String: Any])
        let world = AudioWorld(inputs: try (w["inputs"] as? [Any] ?? []).map(device), outputs: try (w["outputs"] as? [Any] ?? []).map(device),
                               usb: (w["usb"] as? [String]).map(Set.init), lidClosed: (w["lidClosed"] as? NSNumber)?.boolValue ?? false, host: str(w["host"]))
        let current = i["current"] as? String
        switch fn {
        case "report":
            return AudioPriority.report(d, list: list, world: world).map {
                ["device": $0.device.map { $0.uid as Any } ?? NSNull(), "eligible": $0.eligible, "why": $0.why] as [String: Any]
            }
        case "decide":
            switch AudioPriority.decide(d, list: list, world: world, currentUID: current) {
            case .use(let dev, let entry, let reason): return ["use": dev.uid, "entry": entry, "reason": reason] as [String: Any]
            case .noChange(let reason): return ["noChange": reason]
            }
        case "stayLine":
            return AudioPriority.stayLine(d, current: current, reports: AudioPriority.report(d, list: list, world: world)).map { $0 as Any } ?? NSNull()
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func cliArgs(_ fn: String, _ i: [String: Any]) throws -> Any {
        let args = (i["args"] as? [Any] ?? []).map { str($0) }
        switch fn {
        case "mac": return CliArgs.classify(args, windows: false).rawValue
        case "windows": return CliArgs.classify(args, windows: true).rawValue
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func volume(_ fn: String, _ i: [String: Any]) throws -> Any {
        let listed: Set<Int>? = isNull(i["listed"]) ? nil : Set((i["listed"] as? [Any] ?? []).map { int($0) })
        switch fn {
        case "features": return InputRule.features(str(i["text"])).map { $0.sorted() as Any } ?? NSNull()
        case "offered": return VolumeRule.offered(listed: listed, readable: bool(i["readable"]))
        case "raw": return VolumeRule.raw(percent: int(i["percent"]), max: int(i["max"]))
        case "percent": return VolumeRule.percent(raw: int(i["raw"]), max: int(i["max"])).map { $0 as Any } ?? NSNull()
        case "pressed": return VolumeRule.pressed(current: int(i["current"]), up: bool(i["up"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func displayOff(_ fn: String, _ i: [String: Any]) throws -> Any {
        func strings(_ v: Any?) -> [String] { (v as? [Any] ?? []).map { str($0) } }
        func entry(_ d: [String: Any]) -> DisplayOff.Entry { DisplayOff.Entry(key: str(d["key"]), name: str(d["name"]), restore: str(d["restore"])) }
        func out(_ e: DisplayOff.Entry) -> [String: Any] { ["key": e.key, "name": e.name, "restore": e.restore] }
        switch fn {
        case "problem":
            switch DisplayOff.problem(target: str(i["target"]), builtIn: bool(i["builtIn"]), active: strings(i["active"]), off: strings(i["off"])) {
            case nil: return NSNull()
            case .unknown?: return "unknown"
            case .alreadyOff?: return "alreadyOff"
            case .builtIn?: return "builtIn"
            case .onlyScreen?: return "onlyScreen"
            }
        case "action":
            switch DisplayOff.action(target: str(i["target"]), builtIn: bool(i["builtIn"]), active: strings(i["active"]), off: strings(i["off"])) {
            case .turnOff: return "turnOff"
            case .sleepScreens: return "sleepScreens"
            case .refused(let p): return p == .unknown ? "unknown" : p == .alreadyOff ? "alreadyOff" : p == .builtIn ? "builtIn" : "onlyScreen"
            }
        case "newMain":
            let others = (i["others"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { DisplayOff.Candidate(key: str($0["key"]), width: int($0["width"]), height: int($0["height"])) }
            return DisplayOff.newMain(others).map { $0 as Any } ?? NSNull()
        case "mustRestoreNow": return DisplayOff.mustRestoreNow(active: int(i["active"]), off: int(i["off"]))
        case "list":
            var list = DisplayOff.List(), returned: [String] = []
            for case let s as [String: Any] in i["steps"] as? [Any] ?? [] {
                switch str(s["op"]) {
                case "off": list.turnedOff(entry(s))
                case "on": list.turnedOn(str(s["key"]))
                case "reconcile": returned += list.reconcile(online: strings(s["online"])).map(\.key)
                default: throw UnknownFunction(fn: str(s["op"]))
                }
            }
            return ["keys": list.keys, "returned": returned] as [String: Any]
        case "pick":
            switch DisplayOff.pick(match: str(i["match"]), names: strings(i["names"])) {
            case .one(let n): return n
            case .none: return "none"
            case .many: return "many"
            }
        case "rememberedStep":
            switch DisplayOff.rememberedStep(target: str(i["target"]), builtIn: bool(i["builtIn"]), active: strings(i["active"]), off: strings(i["off"])) {
            case .wait: return "wait"
            case .turnOff: return "turnOff"
            case .drop: return "drop"
            }
        case "rememberedIdentity":
            switch DisplayOff.rememberedIdentity(saved: i["saved"] as? String, now: i["now"] as? String) {
            case .same: return "same"
            case .unreadable: return "unreadable"
            case .other: return "other"
            }
        case "stillRemembered":
            let r = (i["remembered"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { DisplayOff.Remembered(key: str($0["key"]), name: "n", restore: "r", at: num($0["at"])) }
            return DisplayOff.stillRemembered(r, now: num(i["now"]), skip: Set(strings(i["skip"]))).map(\.key)
        case "rememberAtQuit":
            let held = strings(i["held"]).map { DisplayOff.Entry(key: $0, name: "n", restore: "r") }
            let pending = (i["pending"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.map { DisplayOff.Remembered(key: str($0["key"]), name: "n", restore: "r", at: num($0["at"])) }
            return DisplayOff.rememberAtQuit(userQuit: bool(i["userQuit"]), held: held, pending: pending, now: num(i["now"])).map { ["key": $0.key, "at": $0.at] as [String: Any] }
        case "decodeRemembered":
            guard let r = DisplayOff.decodeRecord(Data(str(i["text"]).utf8)) else { return NSNull() }
            return r.remembered.map(\.key)
        case "decode":
            return DisplayOff.decode(Data(str(i["text"]).utf8)).map { $0.map(out) as Any } ?? NSNull()
        case "roundTrip":
            let list = DisplayOff.List((i["entries"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).map(entry) })
            guard let data = DisplayOff.encode(list), let back = DisplayOff.decode(data) else { return NSNull() }
            return back.map(out)
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func sleepScreens(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "delay": return SleepScreensRule.delay(optNum(i["configured"]))
        case "keyDuringWake": return SleepScreensRule.keyDuringWake(keyAgo: optNum(i["keyAgo"]), sinceWake: num(i["sinceWake"]))
        case "sleepAgain": return SleepScreensRule.shouldSleepAgain(wokeAfter: num(i["wokeAfter"]), keyPressed: bool(i["keyPressed"]), alreadyRetried: bool(i["retried"]))
        case "deviceWake":
            var w = DeviceWake(enabled: bool(i["enabled"])), woke: [Bool] = []
            for case let s as [String: Any] in i["steps"] as? [Any] ?? [] {
                switch str(s["op"]) {
                case "sleep": w.sleepBegan()
                case "wake": w.sleepEnded()
                case "removed": w.removed(str(s["id"]), afterSleep: optNum(s["at"]) ?? 0)
                case "added": woke.append(w.added(str(s["id"])))
                default: throw UnknownFunction(fn: str(s["op"]))
                }
            }
            return woke
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func tokenDestination(_ fn: String, _ i: [String: Any]) throws -> Any {
        func dest(_ v: Any?) -> TokenDestination? {
            guard let o = v as? [String: Any] else { return nil }
            return TokenDestination(url: optStr(o["url"]), tokenName: optStr(o["tokenName"]))
        }
        func json(_ d: TokenDestination) -> [String: Any] { ["url": d.url, "tokenName": d.tokenName] }
        func decision(_ d: TokenDestinationRule.Decision) -> String {
            switch d { case .send: return "send"; case .noToken: return "noToken"; case .ask: return "ask"; case .hold: return "hold" }
        }
        switch fn {
        case "normalise": return TokenDestination.normalise(str(i["url"])).map { $0 as Any } ?? NSNull()
        case "shown": return TokenDestination(url: optStr(i["url"]), tokenName: optStr(i["tokenName"]))!.shown
        case "urlToApprove": return TokenDestinationRule.urlToApprove(typed: str(i["typed"]), loaded: str(i["loaded"]), written: optStr(i["written"])).map { $0 as Any } ?? NSNull()
        case "resolveName": return TokenDestination.resolveName(optStr(i["tokenName"]))
        case "tokenName": return TokenDestination(url: optStr(i["url"]), tokenName: optStr(i["tokenName"]))!.tokenName
        case "decide":
            return decision(TokenDestinationRule.decide(current: dest(i["current"]), remembered: dest(i["remembered"])) { bool(i["tokenStored"]) })
        case "allows":
            let d: TokenDestinationRule.Decision = [.send, .noToken, .ask, .hold].first { decision($0) == str(i["decision"]) } ?? .hold
            return TokenDestinationRule.allows(d)
        case "afterURLEdit":
            return json(TokenDestinationRule.afterURLEdit(current: dest(i["current"])!, remembered: dest(i["remembered"])))
        case "testMayUseToken": return TokenDestinationRule.testMayUseToken(typed: dest(i["typed"]), remembered: dest(i["remembered"]))
        case "question": return TokenDestinationRule.question(current: dest(i["current"])!, remembered: dest(i["remembered"]))
        case "heldLine": return TokenDestinationRule.heldLine(current: dest(i["current"])!, remembered: dest(i["remembered"]))
        case "showQuestion":
            return TokenDestinationRule.showQuestion(current: dest(i["current"])!, dismissed: dest(i["dismissed"]),
                                                     dismissedAt: optNum(i["dismissedAt"]), now: num(i["now"]))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func redirects(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "isRedirect": return HAErrorRule.isRedirect(status: Int(num(i["status"])))
        case "statusCause": return HAErrorRule.statusCause(Int(num(i["status"])))
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func haCache(_ fn: String, _ i: [String: Any]) throws -> Any {
        switch fn {
        case "stale": return HACacheRule.stale(oldURL: optStr(i["oldURL"]), newURL: optStr(i["newURL"]),
                                               oldEntity: optStr(i["oldEntity"]), newEntity: optStr(i["newEntity"]))
        case "pendingKey": return HACacheRule.pendingKey(url: optStr(i["url"]), entity: optStr(i["entity"])).map { $0 as Any } ?? NSNull()
        case "levelsKey": return HACacheRule.levelsKey(day: optStr(i["day"]), blindDown: optStr(i["blindDown"]), night: optStr(i["night"]),
                                                       nightLights: optStr(i["nightLights"])).map { $0 as Any } ?? NSNull()
        case "levels":
            var memory = HALevelMemory()
            return (i["steps"] as? [[String: Any]] ?? []).map { s in
                memory.apply(row: nums(s["row"]), url: optStr(s["url"]),
                             entities: ["day", "blindDown", "night", "nightLights"].map { optStr(s[$0]) })
            }
        case "lights":
            var memory = HALightsMemory()
            return (i["steps"] as? [[String: Any]] ?? []).map { s -> Any in
                let url = optStr(s["url"]), entity = optStr(s["entity"]), at = num(s["at"])
                if bool(s["ask"]) { return memory.held(url: url, entity: entity, now: at).map { $0 as Any } ?? NSNull() }
                let r = memory.apply(url: url, entity: entity, reported: HARoom(lights: bool(s["lights"]), bri: num(s["bri"]), sat: num(s["sat"])),
                                     gone: bool(s["gone"]), now: at)
                return ["lights": r.lights, "bri": r.bri, "sat": r.sat,
                        "expires": memory.expiry(url: url, entity: entity).map { $0 as Any } ?? NSNull()] as [String: Any]
            }
        case "lastAuto":
            let r = HACacheRule.lastAuto(value: isNull(i["value"]) ? nil : bool(i["value"]), savedKey: optStr(i["savedKey"]),
                                         url: optStr(i["url"]), entity: optStr(i["entity"]))
            return ["value": r.value.map { $0 as Any } ?? NSNull(), "migrate": r.migrate] as [String: Any]
        case "outageStale":
            return HACacheRule.outageStale(oldURL: optStr(i["oldURL"]), newURL: optStr(i["newURL"]), fromHA: bool(i["fromHA"]))
        case "resubscribed":
            var subscriptions = PushSubscriptions()
            return (0..<int(i["subscriptions"])).map { _ in subscriptions.subscribed() }
        case "fallbackDeadline":
            return HACacheRule.fallbackDeadline(downSince: optNum(i["downSince"]), after: num(i["after"]),
                                                hasLocation: bool(i["hasLocation"])).map { $0 as Any } ?? NSNull()
        case "checkDelay":
            return HACacheRule.checkDelay(deadlines: (i["deadlines"] as? [Any] ?? []).map { optNum($0) },
                                          decidedAt: num(i["decidedAt"]), now: num(i["now"])).map { $0 as Any } ?? NSNull()
        default: throw UnknownFunction(fn: fn)
        }
    }

    static func readState(_ fn: String, _ i: [String: Any]) throws -> Any {
        let states: [String: ReadState] = ["unknown": .unknown, "readable": .readable, "writeOnly": .writeOnly, "silent": .silent]
        func name(_ r: ReadState) -> String { states.first { $0.value == r }!.key }
        let st = states[str(i["state"])] ?? .unknown
        switch fn {
        case "afterRead": return name(st.afterRead(ok: bool(i["ok"])))
        case "afterUserWrite": return name(st.afterUserWrite(ok: bool(i["ok"])))
        case "current": return st.current(reading: optInt(i["reading"]), slider: int(i["slider"])).map { $0 as Any } ?? NSNull()
        case "usable": return st.usable
        case "appliedAfter": return ReadState.appliedAfter(ok: bool(i["ok"]), sent: int(i["sent"]), applied: optInt(i["applied"])).map { $0 as Any } ?? NSNull()
        case "revertAfterUserWrite": return st.revertAfterUserWrite(ok: bool(i["ok"]), applied: optInt(i["applied"])).map { $0 as Any } ?? NSNull()
        default: throw UnknownFunction(fn: fn)
        }
    }

    // MARK: JSON values

    static func isBool(_ v: Any?) -> Bool { (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }
    static func isNull(_ v: Any?) -> Bool { v == nil || v is NSNull }
    /// A number, or one of the texts "NaN", "Infinity", "-Infinity" (JSON has no such numbers).
    static func num(_ v: Any?) -> Double {
        if let s = v as? String { return s == "NaN" ? .nan : s == "Infinity" ? .infinity : s == "-Infinity" ? -.infinity : Double(s) ?? .nan }
        return (v as? NSNumber)?.doubleValue ?? .nan
    }
    static func optNum(_ v: Any?) -> Double? { isNull(v) ? nil : num(v) }
    static func strs(_ v: Any?) -> [String] { (v as? [Any] ?? []).map { str($0) } }
    static func nums(_ v: Any?) -> [Double] { (v as? [Any] ?? []).map { num($0) } }
    static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
    static func optInt(_ v: Any?) -> Int? { isNull(v) ? nil : int(v) }
    static func bool(_ v: Any?) -> Bool { (v as? NSNumber)?.boolValue ?? false }
    static func optBool(_ v: Any?) -> Bool? { isNull(v) ? nil : bool(v) }
    static func str(_ v: Any?) -> String { v as? String ?? "" }
    static func optStr(_ v: Any?) -> String? { v as? String }

    /// The expected JSON value and the result agree: numbers to 1e-9 (relative), lists and objects member by member.
    static func same(_ want: Any?, _ got: Any?) -> Bool {
        if isNull(want) || isNull(got) { return isNull(want) && isNull(got) }
        if isBool(want) || isBool(got) { return isBool(want) && isBool(got) && bool(want) == bool(got) }
        if let w = want as? NSNumber {
            guard let g = got as? NSNumber else { return false }
            let a = w.doubleValue, b = g.doubleValue
            return a == b || abs(a - b) <= 1e-9 * max(1, abs(a))
        }
        if let w = want as? String { return (got as? String) == w }
        if let w = want as? [Any] {
            guard let g = got as? [Any], g.count == w.count else { return false }
            return zip(w, g).allSatisfy { same($0, $1) }
        }
        if let w = want as? [String: Any] {
            guard let g = got as? [String: Any], Set(g.keys) == Set(w.keys) else { return false }
            return w.allSatisfy { same($0.value, g[$0.key]) }
        }
        return false
    }

    static func show(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject([v]) else { return "\(v)" }
        if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys]), let s = String(data: d, encoding: .utf8) { return s }
        return "\(v)"
    }
}
