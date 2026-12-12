// `Daylit --display list | off <screen> | on <screen> | sleep` (macOS only): the app side answers, the command line side asks.
// The work is always done by the running app, never by the command line process: a screen turned off needs a Daylit
// that stays alive to turn it back on when it quits. Same messages and answer files as `--tv` and `--screen`.
// The words and the request are in DaylitCore/DisplayOffCommand.swift; the turning off itself in ScreenOff.swift.
import AppKit
import DaylitCore

extension Daylit {
    /// The turn-off shortcut is registered while a screen is off (it brings it back) or some screen may be turned off.
    func syncPowerHotkey() {
        // The last screen that shows a picture is slept instead of turned off, so the shortcut still has something to do there.
        HotKeys.shared.want(9, !ScreenOff.shared.list.isEmpty || mons.contains { ScreenOff.shared.problem($0.uuid) == nil || ScreenOff.shared.sleepsInstead($0.uuid) })
        HotKeys.shared.want(10, true)   // putting the displays to sleep is always possible
    }
}

private struct PickError: Error { let text: String }

extension ScreenOff {
    /// Listens for `Daylit --display …`: a distributed-notification observer costs nothing while idle.
    func listenForRequests() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name(DisplayOffCommand.requestName), object: nil, queue: .main) { n in
            guard let r = n.userInfo.flatMap(DisplayOffCommand.Request.init) else { return }
            Task { @MainActor in if ScreenOff.shared.ownsLock { ScreenOff.shared.handle(r) } }   // another copy of Daylit must not answer too
        }
    }

    /// Answers by request id: the command line repeats a request until it hears back, and must get the same answer.
    private func handle(_ r: DisplayOffCommand.Request) {
        if let a = answers[r.id] { AnswerFiles.write(a); return }
        let a = answer(r)
        if answers.count > 32 { answers.removeAll() }
        answers[r.id] = a
        AnswerFiles.write(a)
    }

    private func answer(_ r: DisplayOffCommand.Request) -> TV.Answer {
        func done(_ ok: Bool, _ m: String) -> TV.Answer { TV.Answer(id: r.id, ok: ok, message: m) }
        /// A screen by its UUID or by (part of) its name.
        func pick(_ match: String, _ items: [(name: String, uuid: String)]) -> Result<String, PickError> {
            if let u = items.first(where: { $0.uuid.caseInsensitiveCompare(match) == .orderedSame }) { return .success(u.uuid) }
            switch DisplayOff.pick(match: match, names: items.map(\.name)) {
            case .one(let i): return .success(items[i].uuid)
            case .none: return .failure(PickError(text: "No screen matches \"\(match)\". See: Daylit --display list"))
            case .many: return .failure(PickError(text: "More than one screen matches \"\(match)\". Use more of the name, or its UUID (see: Daylit --display list)."))
            }
        }
        switch r.action {
        case .list:
            var lines = seen().map { s -> String in
                let state = s.active ? "on" : "mirrored or inactive"
                let can = s.active ? (problem(s.uuid) == nil ? "can be turned off" : sleepsInstead(s.uuid) ? "the last screen: turning it off puts the screens to sleep instead" : problem(s.uuid) ?? "") : "-"
                return "\(s.name)\t\(s.uuid)\t\(state)\t\(can)"
            }
            lines += list.entries.map { "\($0.name)\t\($0.key)\toff (picture off, USB kept)\tcan be turned on" }
            return done(true, lines.isEmpty ? "No screens." : lines.joined(separator: "\n"))
        case .off(let m):
            switch pick(m, seen().filter { $0.active && !$0.builtIn }.map { ($0.name, $0.uuid) }) {
            case .failure(let why): return done(false, why.text)
            case .success(let u):
                let name = seen().first { $0.uuid == u }?.name ?? u
                let r = turnOffOrSleep(u)
                if let why = r.error { return done(false, why) }
                if let note = r.note { return done(true, note) }
                return done(true, "turned off: \(name). Its USB stays on. Daylit turns it back on when it quits, or: Daylit --display on \"\(name)\"")
            }
        case .sleep:
            if let why = DisplaySleep.now() { return done(false, why) }
            return done(true, "the screens were put to sleep; move the mouse to wake them")
        case .on(let m):
            // Held-off screens, and screens only remembered as off (already on, with a turn-off waiting at launch).
            let held = list.entries.map { ($0.name, $0.key) }
            let pending = rememberedScreens.filter { r in !held.contains { $0.1 == r.key } }.map { ($0.name, $0.key) }
            switch pick(m, held + pending) {
            case .failure(let why): return done(false, held.isEmpty && pending.isEmpty ? "Daylit has not turned any screen off." : why.text)
            case .success(let u):
                if !list.contains(u), let name = forgetRemembered(u) { return done(true, "\(name) is already on; Daylit will not turn it off again at launch") }
                let name = list.entry(u)?.name ?? u
                if let why = turnOn(u) { return done(false, why) }
                return done(true, "turned on: \(name)")
            }
        }
    }
}

enum DisplayOffClient {
    /// `Daylit --display list|off|on`: asks the running app. Exit 0 done, 1 failed, 2 usage.
    static func run(_ args: [String]) -> Int32 {
        let action: DisplayOffCommand.Action
        switch DisplayOffCommand.parse(args) {
        case .success(let a): action = a
        case .failure(let e): TVClient.fail(e.message); return 2
        }
        // Putting the displays to sleep changes nothing Daylit has to undo, so it needs no running app.
        if case .sleep = action {
            if let why = DisplaySleep.now() { TVClient.fail(why); return 1 }
            print("the screens were put to sleep; move the mouse to wake them")
            return 0
        }
        // Never started from here: a screen turned off needs a Daylit that stays running to turn it back on.
        guard TVClient.isUp() else {
            if case .list = action { print("Daylit is not running, so it has not turned any screen off in this session (start it, then run this again)."); return 0 }
            TVClient.fail("Daylit is not running. Start it first: a screen turned off needs the running app to turn it back on.")
            return 1
        }
        let req = DisplayOffCommand.Request(id: UUID().uuidString, action: action)
        guard let a = TVClient.ask(post: DisplayOffCommand.requestName, info: req.userInfo, id: req.id, deadline: Date().addingTimeInterval(DisplayOffCommand.answerWait)) else {
            TVClient.fail("Daylit did not answer within \(Int(DisplayOffCommand.answerWait)) s; check with: Daylit --display list")
            return 1
        }
        if a.ok { if !a.message.isEmpty { print(a.message) }; return 0 }
        TVClient.fail(a.message); return 1
    }
}
