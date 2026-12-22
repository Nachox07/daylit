import XCTest
@testable import DaylitCore

final class AudioPriorityTests: XCTestCase {
    static let waveLink = AudioDevice(name: "Wave Link MicrophoneFX", uid: "wavelink-fx", transport: .virtual)
    static let airPodsIn = AudioDevice(name: "AirPods Pro", uid: "airpods-in", transport: .bluetooth)
    static let airPodsOut = AudioDevice(name: "AirPods Pro", uid: "airpods-out", transport: .bluetooth)
    static let sony = AudioDevice(name: "WH-1000XM5", uid: "sony", transport: .bluetooth)
    static let builtIn = AudioDevice(name: "MacBook Pro Microphone", uid: "builtin", transport: .builtIn)
    static let speakers = AudioDevice(name: "MacBook Pro Speakers", uid: "speakers", transport: .builtIn)
    static let wave3 = "0fd9:0070"

    static let inputs = [
        AudioEntry(name: "Desk mic", match: "=Wave Link MicrophoneFX", when: AudioWhen(usb: [wave3])),
        AudioEntry(match: "=MacBook Pro Microphone"),
        AudioEntry(match: "AirPods"),
    ]
    static let outputs = [AudioEntry(match: "AirPods"), AudioEntry(match: "WH-1000XM5")]

    func world(_ inputs: [AudioDevice] = [], outputs: [AudioDevice] = [], usb: Set<String> = [], lid: Bool = false, host: String = "Desk Mac") -> AudioWorld {
        AudioWorld(inputs: inputs, outputs: outputs, usb: usb, lidClosed: lid, host: host)
    }
    func pick(_ d: AudioDirection, _ list: [AudioEntry], _ w: AudioWorld, current: String? = nil) -> AudioDecision {
        AudioPriority.decide(d, list: list, world: w, currentUID: current)
    }
    func pick(_ w: AudioWorld, current: String? = nil) -> AudioDecision { pick(.input, Self.inputs, w, current: current) }
    func chosen(_ d: AudioDecision) -> String? { if case .use(let x, _, _) = d { return x.uid } else { return nil } }

    func testVirtualSourceIsSkippedWhenItsUsbDeviceIsAbsent() {
        XCTAssertEqual(chosen(pick(world([Self.waveLink, Self.builtIn, Self.airPodsIn]), current: "wavelink-fx")), "builtin")
    }

    func testVirtualSourceIsUsedWhenItsUsbDeviceIsAttached() {
        XCTAssertEqual(chosen(pick(world([Self.waveLink, Self.builtIn], usb: ["0FD9:0070"]), current: "builtin")), "wavelink-fx")
    }

    func testLidClosedSkipsTheBuiltInMicrophone() {
        XCTAssertEqual(chosen(pick(world([Self.builtIn, Self.airPodsIn], lid: true))), "airpods-in")
        XCTAssertNil(chosen(pick(world([Self.builtIn], lid: true))))
    }

    func testLidClosedDoesNotSkipBuiltInSpeakers() {
        XCTAssertEqual(chosen(pick(.output, [AudioEntry(match: "Speakers")], world(outputs: [Self.speakers], lid: true))), "speakers")
    }

    func testInputsAndOutputsAreDecidedIndependently() {
        let w = world([Self.builtIn, Self.airPodsIn], outputs: [Self.airPodsOut, Self.sony])
        XCTAssertEqual(chosen(pick(.input, Self.inputs, w)), "builtin")
        XCTAssertEqual(chosen(pick(.output, Self.outputs, w)), "airpods-out")
    }

    func testAnInputListNeverReadsOutputDevices() {
        XCTAssertNil(chosen(pick(.input, [AudioEntry(match: "Speakers")], world([Self.builtIn], outputs: [Self.speakers]))))
    }

    func testDuplicateNamesAreSkippedWithADiagnostic() {
        let twin = AudioDevice(name: "AirPods Pro", uid: "airpods-2", transport: .bluetooth)
        let w = world([Self.airPodsIn, twin, Self.builtIn])
        let r = AudioPriority.report(.input, list: [AudioEntry(match: "AirPods"), AudioEntry(match: "MacBook")], world: w)
        XCTAssertFalse(r[0].eligible)
        XCTAssertTrue(r[0].why.hasPrefix("ambiguous"))
        XCTAssertEqual(chosen(pick(.input, [AudioEntry(match: "AirPods"), AudioEntry(match: "MacBook")], w)), "builtin")
    }

    func testUidNamesOneDeviceAmongDuplicates() {
        let twin = AudioDevice(name: "AirPods Pro", uid: "airpods-2", transport: .bluetooth)
        XCTAssertEqual(chosen(pick(.input, [AudioEntry(uid: "airpods-2")], world([Self.airPodsIn, twin]))), "airpods-2")
    }

    func testHostConditionMatchesThisComputerOnly() {
        let list = [AudioEntry(match: "AirPods", when: AudioWhen(host: "office mac")), AudioEntry(match: "MacBook")]
        XCTAssertEqual(chosen(pick(.input, list, world([Self.airPodsIn, Self.builtIn], host: "Office Mac"))), "airpods-in")
        XCTAssertEqual(chosen(pick(.input, list, world([Self.airPodsIn, Self.builtIn], host: "Laptop"))), "builtin")
    }

    func testLidConditionOpenAndClosed() {
        let open = AudioEntry(match: "AirPods", when: AudioWhen(lid: "open")), closed = AudioEntry(match: "AirPods", when: AudioWhen(lid: "closed"))
        XCTAssertEqual(chosen(pick(.input, [open], world([Self.airPodsIn], lid: false))), "airpods-in")
        XCTAssertNil(chosen(pick(.input, [open], world([Self.airPodsIn], lid: true))))
        XCTAssertEqual(chosen(pick(.input, [closed], world([Self.airPodsIn], lid: true))), "airpods-in")
    }

    func testUsbAllAndUsbAbsentConditions() {
        let all = [AudioEntry(match: "AirPods", when: AudioWhen(usbAll: ["1111:2222", "3333:4444"]))]
        XCTAssertNil(chosen(pick(.input, all, world([Self.airPodsIn], usb: ["1111:2222"]))))
        XCTAssertNotNil(chosen(pick(.input, all, world([Self.airPodsIn], usb: ["1111:2222", "3333:4444"]))))
        let absent = [AudioEntry(match: "AirPods", when: AudioWhen(usbAbsent: [Self.wave3]))]
        XCTAssertNil(chosen(pick(.input, absent, world([Self.airPodsIn], usb: [Self.wave3]))))
        XCTAssertNotNil(chosen(pick(.input, absent, world([Self.airPodsIn]))))
    }

    func testInputAndOutputConditionsNeedAnotherDevicePresent() {
        let e = [AudioEntry(match: "Krisp", when: AudioWhen(output: "WH-1000XM5"))]
        let krisp = AudioDevice(name: "Krisp Microphone", uid: "krisp", transport: .virtual)
        XCTAssertNil(chosen(pick(.input, e, world([krisp], outputs: [Self.speakers]))))
        XCTAssertEqual(chosen(pick(.input, e, world([krisp], outputs: [Self.sony]))), "krisp")
        let f = [AudioEntry(match: "Krisp", when: AudioWhen(input: "AirPods"))]
        XCTAssertEqual(chosen(pick(.input, f, world([krisp, Self.airPodsIn]))), "krisp")
    }

    func testAllConditionsMustHold() {
        let e = [AudioEntry(match: "AirPods", when: AudioWhen(usb: [Self.wave3], lid: "open"))]
        XCTAssertNil(chosen(pick(.input, e, world([Self.airPodsIn], usb: [Self.wave3], lid: true))))
        XCTAssertNotNil(chosen(pick(.input, e, world([Self.airPodsIn], usb: [Self.wave3], lid: false))))
    }

    func testHigherEntryBeatsLowerOne() {
        let w = world([Self.waveLink, Self.airPodsIn], usb: [Self.wave3])
        XCTAssertEqual(pick(w, current: "wavelink-fx"), .noChange(reason: "Wave Link MicrophoneFX is already the default"))
    }

    func testNoEligibleEntryChangesNothing() {
        XCTAssertEqual(pick(world([AudioDevice(name: "Speaker", uid: "s", transport: .usb)]), current: "s"), .noChange(reason: "no entry has an eligible device"))
        XCTAssertEqual(pick(.input, [], world([Self.builtIn])), .noChange(reason: "no entry has an eligible device"))
    }

    func testStayLineGivesEachEntrysReasonWhenNothingIsEligible() {
        let w = world([Self.waveLink, Self.builtIn], lid: true)
        let line = AudioPriority.stayLine(.input, current: "Wave Link MicrophoneFX", reports: AudioPriority.report(.input, list: Self.inputs, world: w))
        XCTAssertEqual(line, "audio: input stays on Wave Link MicrophoneFX — nothing else is ready (Desk mic: none of 0fd9:0070 is attached; =MacBook Pro Microphone: built-in microphone is off while the lid is closed; AirPods: no live input device matches)")
    }

    func testStayLineIsNilWhenAnEntryIsEligible() {
        let w = world([Self.waveLink, Self.builtIn], usb: [Self.wave3])
        XCTAssertNil(AudioPriority.stayLine(.input, current: "Wave Link MicrophoneFX", reports: AudioPriority.report(.input, list: Self.inputs, world: w)))
    }

    func testStayLineIsNilForAnEmptyList() {
        XCTAssertNil(AudioPriority.stayLine(.output, current: "AirPods Pro", reports: []))
    }

    func testStayLineChangesWhenTheReasonsChange() {
        let a = AudioPriority.stayLine(.input, current: "X", reports: AudioPriority.report(.input, list: Self.inputs, world: world([], lid: true)))
        let b = AudioPriority.stayLine(.input, current: "X", reports: AudioPriority.report(.input, list: Self.inputs, world: world([Self.builtIn], lid: true)))
        XCTAssertNotNil(a); XCTAssertNotEqual(a, b)
    }

    func testStayLineWithoutADefaultSaysSo() {
        let line = AudioPriority.stayLine(.output, current: nil, reports: AudioPriority.report(.output, list: Self.outputs, world: world()))
        XCTAssertEqual(line?.hasPrefix("audio: no default output and nothing is ready ("), true)
    }

    func testDecisionAfterItsOwnWriteChangesNothing() {
        let w = world([Self.builtIn, Self.airPodsIn])
        guard case .use(let d, _, _) = pick(w, current: "airpods-in") else { return XCTFail("expected a change") }
        XCTAssertEqual(pick(w, current: d.uid), .noChange(reason: "\(d.name) is already the default"))
    }

    func testADeviceNeverSatisfiesItsOwnPrerequisite() {
        let krisp = AudioDevice(name: "Krisp Microphone", uid: "krisp", transport: .virtual)
        let e = [AudioEntry(match: "Krisp", when: AudioWhen(input: "Microphone"))]
        XCTAssertNil(chosen(pick(.input, e, world([krisp]))))
        XCTAssertEqual(chosen(pick(.input, e, world([krisp, Self.builtIn]))), "krisp")
        let duplex = AudioDevice(name: "Headset", uid: "hs", transport: .usb)
        let o = [AudioEntry(match: "Headset", when: AudioWhen(output: "Headset"))]
        XCTAssertNil(chosen(pick(.output, o, world([duplex], outputs: [duplex]))))
    }

    func testLogLineNamesDirectionAndBothDevices() {
        XCTAssertEqual(AudioPriority.logLine(.input, from: "Wave Link MicrophoneFX", to: Self.sony, reason: "r"), "audio: input Wave Link MicrophoneFX → WH-1000XM5 (r)")
        XCTAssertEqual(AudioPriority.logLine(.output, from: nil, to: Self.sony, reason: "r"), "audio: output none → WH-1000XM5 (r)")
    }

    // MARK: config

    func parse(_ json: String) -> (Config?, String?) { Config.parse(Data(json.utf8)) }

    func testConfigReadsBothLists() {
        let (c, err) = parse(#"{"audio":{"inputs":[{"name":"Desk mic","match":"=X","when":{"usb":["0fd9:0070"],"lid":"open"}}],"outputs":[{"uid":"abc"}]}}"#)
        XCTAssertNil(err)
        XCTAssertEqual(c?.audio?.inputs, [AudioEntry(name: "Desk mic", match: "=X", when: AudioWhen(usb: ["0fd9:0070"], lid: "open"))])
        XCTAssertEqual(c?.audio?.outputs, [AudioEntry(uid: "abc")])
        XCTAssertEqual(c?.problems(parseError: nil), [])
    }

    func testMissingAudioMeansNothing() { XCTAssertNil(parse("{}").0?.audio) }

    func testCommunicationsIsIgnoredOnMac() {
        let (c, _) = parse(#"{"audio":{"inputs":[{"match":"x"}],"communications":{"inputs":[{"match":"y"}]}}}"#)
        XCTAssertEqual(c?.problems(parseError: nil), [])
    }

    func testCommunicationsContentIsNotCheckedOnMac() {
        for comms in ["5", #"{"inputs":[{"wen":1}],"extra":true}"#, #"{"outputs":"AirPods"}"#] {
            let (c, err) = parse(#"{"audio":{"inputs":[{"match":"x"}],"communications":\#(comms)}}"#)
            XCTAssertNil(err, comms)
            XCTAssertEqual(c?.audio?.inputs, [AudioEntry(match: "x")], comms)
            XCTAssertEqual(c?.problems(parseError: nil), [], comms)
        }
    }

    func testUnknownKeysFailTheCheckWithoutDroppingTheConfig() {
        let (c, err) = parse(#"{"source":"off","audio":{"inputs":[{"match":"x","wen":{}, "when":{"usbb":["0fd9:0070"]}}],"extra":1}}"#)
        XCTAssertNil(err)
        XCTAssertEqual(c?.source, "off")
        let p = c?.problems(parseError: nil) ?? []
        XCTAssertEqual(p.count, 3, "\(p)")
        XCTAssertTrue(p.contains { $0.contains("unknown key extra") })
        XCTAssertTrue(p.contains { $0.contains("unknown key wen") })
        XCTAssertTrue(p.contains { $0.contains("unknown key usbb") })
    }

    func testAMalformedAudioBlockLeavesTheRestOfTheConfigLoadable() {
        let usb = #""usbSwitch":{"name":"Webcam","devices":["0fd9:0070"]}"#
        for audio in [#"{"inputs":[{"match":"x","when":{"usb":"0fd9:0070"}}]}"#, "5", #"{"outputs":"AirPods"}"#, #"{"inputs":[{"match":7}]}"#] {
            let (c, err) = parse("{\(usb),\"source\":\"off\",\"audio\":\(audio)}")
            XCTAssertNil(err, audio)
            XCTAssertEqual(c?.usbSwitch?.devices, ["0fd9:0070"], audio)
            XCTAssertEqual(c?.source, "off")
            let p = c?.problems(parseError: nil) ?? []
            XCTAssertEqual(p.count, 1, "\(audio): \(p)")
            XCTAssertTrue(p.first?.contains("audio") == true)
        }
    }

    func testValidationRejectsBadEntries() {
        func problems(_ e: AudioEntry) -> [String] { AudioPriority.validate(AudioConfig(inputs: [e])) }
        XCTAssertEqual(problems(AudioEntry()).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "x", uid: "y")).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "  ")).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "=")).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "x", when: AudioWhen(usb: ["Wave:3"]))).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "x", when: AudioWhen(usbAll: []))).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "x", when: AudioWhen(lid: "shut"))).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "x", when: AudioWhen(host: " "))).count, 1)
        XCTAssertEqual(problems(AudioEntry(match: "x", when: AudioWhen(usb: ["0fd9:0070"], usbAbsent: ["1111:2222"], input: "a", output: "b", lid: "open", host: "h"))), [])
    }
}
