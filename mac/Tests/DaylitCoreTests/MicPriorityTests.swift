import XCTest
@testable import DaylitCore

final class MicPriorityTests: XCTestCase {
    static let waveLink = MicInput(name: "Wave Link MicrophoneFX", uid: "wavelink-fx", transport: .virtual)
    static let airPods = MicInput(name: "AirPods Pro", uid: "airpods", transport: .bluetooth)
    static let sony = MicInput(name: "WH-1000XM5", uid: "sony", transport: .bluetooth)
    static let builtIn = MicInput(name: "MacBook Pro Microphone", uid: "builtin", transport: .builtIn)
    static let wave3 = "0fd9:0070"
    static let list = [
        MicPriorityEntry(match: "Wave Link MicrophoneFX", whenUsb: [wave3]),
        MicPriorityEntry(match: "AirPods"),
        MicPriorityEntry(match: "WH-1000XM5"),
        MicPriorityEntry(match: "=MacBook Pro Microphone"),
    ]

    func decide(_ inputs: [MicInput], usb: Set<String> = [], lid: Bool = false, list: [MicPriorityEntry] = list, current: String? = nil) -> MicDecision {
        MicPriority.decide(inputs: inputs, usb: usb, lidClosed: lid, list: list, currentUID: current)
    }
    func chosen(_ d: MicDecision) -> String? { if case .use(let i, _, _) = d { return i.uid } else { return nil } }

    func testVirtualInputIsSkippedWhenItsUsbDeviceIsDetached() {
        let d = decide([Self.waveLink, Self.sony, Self.builtIn], usb: [], current: "wavelink-fx")
        XCTAssertEqual(chosen(d), "sony")
    }

    func testVirtualInputIsUsedWhenItsUsbDeviceIsAttached() {
        XCTAssertEqual(chosen(decide([Self.waveLink, Self.sony], usb: [Self.wave3], current: "sony")), "wavelink-fx")
    }

    func testUsbIdsAreComparedWithoutCase() {
        XCTAssertEqual(chosen(decide([Self.waveLink], usb: ["0FD9:0070"])), "wavelink-fx")
    }

    func testBuiltInIsSkippedWhileTheLidIsClosed() {
        XCTAssertEqual(chosen(decide([Self.builtIn, Self.sony], lid: true, list: [MicPriorityEntry(match: "MacBook"), MicPriorityEntry(match: "WH-")])), "sony")
    }

    func testBuiltInIsUsedWhileTheLidIsOpen() {
        XCTAssertEqual(chosen(decide([Self.builtIn], lid: false)), "builtin")
    }

    func testBuiltInAloneWithTheLidClosedChangesNothing() {
        XCTAssertEqual(decide([Self.builtIn], lid: true, current: "sony"), .noChange(reason: "no entry matches an available input"))
    }

    func testHeadphonesBelowTheWiredMicKeepTheWiredMic() {
        let d = decide([Self.airPods, Self.waveLink, Self.sony], usb: [Self.wave3], current: "wavelink-fx")
        XCTAssertEqual(d, .noChange(reason: "Wave Link MicrophoneFX is already the default"))
    }

    func testHeadphonesAreUsedWhenTheWiredMicIsGone() {
        XCTAssertEqual(chosen(decide([Self.airPods, Self.waveLink, Self.builtIn], usb: [], current: "wavelink-fx")), "airpods")
    }

    func testNoMatchingInputChangesNothing() {
        let other = MicInput(name: "Conference Speaker", uid: "spk", transport: .usb)
        XCTAssertEqual(decide([other], current: "spk"), .noChange(reason: "no entry matches an available input"))
    }

    func testEmptyListChangesNothing() {
        XCTAssertEqual(decide([Self.builtIn], list: []), .noChange(reason: "no entry matches an available input"))
    }

    func testAlreadyTheDefaultChangesNothing() {
        XCTAssertEqual(decide([Self.sony], current: "sony"), .noChange(reason: "WH-1000XM5 is already the default"))
    }

    func testTheCurrentDefaultWinsAmongTheInputsOfOneEntry() {
        let a = MicInput(name: "Wave Link Stream", uid: "a", transport: .virtual), b = MicInput(name: "Wave Link MicrophoneFX", uid: "b", transport: .virtual)
        let list = [MicPriorityEntry(match: "Wave Link")]
        XCTAssertEqual(decide([a, b], list: list, current: "b"), .noChange(reason: "Wave Link MicrophoneFX is already the default"))
        XCTAssertEqual(chosen(decide([a, b], list: list, current: "other")), "a")
    }

    func testExactMatchDoesNotTakeALongerName() {
        let list = [MicPriorityEntry(match: "=Wave")]
        XCTAssertEqual(chosen(decide([Self.waveLink, MicInput(name: "wave", uid: "w", transport: .usb)], list: list)), "w")
    }

    func testMatchIsASubstringIgnoringCase() {
        XCTAssertEqual(chosen(decide([Self.airPods], list: [MicPriorityEntry(match: " airpods ")])), "airpods")
    }

    func testNothingIsDefaultSoTheFirstAvailableIsChosen() {
        XCTAssertEqual(chosen(decide([Self.sony, Self.airPods], current: nil)), "airpods")
    }

    func testCandidatesSayWhyAnInputCannotBeUsed() {
        let c = MicPriority.candidates(inputs: [Self.waveLink, Self.builtIn], usb: [], lidClosed: true,
                                       list: [Self.list[0], MicPriorityEntry(match: "MacBook")])
        XCTAssertEqual(c.map(\.entry), [0, 1])
        XCTAssertEqual(c[0].unavailable, "none of 0fd9:0070 is attached")
        XCTAssertEqual(c[1].unavailable, "built-in microphone is off while the lid is closed")
    }

    func testLogLineNamesBothInputs() {
        XCTAssertEqual(MicPriority.logLine(from: "Wave Link MicrophoneFX", to: Self.sony, reason: "entry 3 \"WH-1000XM5\""),
                       "mic: Wave Link MicrophoneFX → WH-1000XM5 (entry 3 \"WH-1000XM5\")")
        XCTAssertEqual(MicPriority.logLine(from: nil, to: Self.sony, reason: "r"), "mic: none → WH-1000XM5 (r)")
    }

    func testValidationAcceptsTheExampleList() { XCTAssertNil(MicPriority.validate(Self.list)) }

    func testValidationRejectsAnEmptyMatch() {
        XCTAssertNotNil(MicPriority.validate([MicPriorityEntry(match: "  ")]))
        XCTAssertNotNil(MicPriority.validate([MicPriorityEntry(match: "=")]))
    }

    func testValidationRejectsBadUsbIds() {
        XCTAssertNotNil(MicPriority.validate([MicPriorityEntry(match: "x", whenUsb: ["Wave:3"])]))
        XCTAssertNotNil(MicPriority.validate([MicPriorityEntry(match: "x", whenUsb: [])]))
    }

    func testConfigReadsTheListAndReportsProblems() {
        let json = #"{"micPriority":[{"match":"AirPods"},{"match":"Wave Link","whenUsb":["0fd9:0070"]}]}"#
        let (c, err) = Config.parse(Data(json.utf8))
        XCTAssertNil(err)
        XCTAssertEqual(c?.micPriority, [MicPriorityEntry(match: "AirPods"), MicPriorityEntry(match: "Wave Link", whenUsb: ["0fd9:0070"])])
        XCTAssertTrue(c?.problems(parseError: nil).isEmpty == true)
        let bad = Config.parse(Data(#"{"micPriority":[{"match":""}]}"#.utf8)).0
        XCTAssertEqual(bad?.problems(parseError: nil).count, 1)
    }

    func testMissingKeyMeansNoList() {
        XCTAssertNil(Config.parse(Data("{}".utf8)).0?.micPriority)
    }
}
