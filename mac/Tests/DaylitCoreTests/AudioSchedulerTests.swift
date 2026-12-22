import XCTest
@testable import DaylitCore

final class FakeAudioSystem: AudioProviding {
    var w = AudioWorld(host: "Desk Mac")
    var defaults: [AudioDirection: String] = [:]
    func world() -> AudioWorld { w }
    func defaultUID(_ d: AudioDirection) -> String? { defaults[d] }
}

final class AudioSchedulerTests: XCTestCase {
    let wave3 = "0fd9:0070"
    let waveLink = AudioDevice(name: "Wave Link MicrophoneFX", uid: "wl", transport: .virtual)
    let builtIn = AudioDevice(name: "MacBook Pro Microphone", uid: "bi", transport: .builtIn)
    let airPods = AudioDevice(name: "AirPods", uid: "ap-out", transport: .bluetooth)
    let speakers = AudioDevice(name: "Speakers", uid: "spk", transport: .usb)

    let sys = FakeAudioSystem()
    lazy var s = AudioScheduler(provider: sys)

    var audio: AudioConfig {
        AudioConfig(inputs: [AudioEntry(match: "=Wave Link MicrophoneFX", when: AudioWhen(usb: [wave3])), AudioEntry(match: "=MacBook Pro Microphone")],
                    outputs: [AudioEntry(match: "AirPods")])
    }
    func chosen(_ d: AudioDecision?) -> String? { if case .use(let x, _, _)? = d { return x.uid } else { return nil } }

    /// Starts, lets the first decision happen, and returns the clock.
    func settled(_ cfg: AudioConfig? = nil) -> TimeInterval {
        s.configure(cfg ?? audio, now: 0)
        _ = s.due(now: 1)
        return 1
    }

    func testStartDecidesBothListsAfterTheQuietTime() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [airPods]
        s.configure(audio, now: 0)
        XCTAssertTrue(s.due(now: 0.5).isEmpty)
        let d = s.due(now: 1)
        XCTAssertEqual(chosen(d[.input]), "bi")
        XCTAssertEqual(chosen(d[.output]), "ap-out")
        XCTAssertFalse(s.hasPending)
    }

    func testAnUnrelatedUsbAttachDoesNotOverrideAManualChoice() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [airPods, speakers]
        var t = settled()
        sys.defaults = [.input: "bi", .output: "spk"]   // the user picked the speakers by hand
        sys.w.usb = ["05ac:024f"]                       // a keyboard
        t += 5; s.event(.usb, now: t)
        XCTAssertFalse(s.hasPending)
        XCTAssertTrue(s.due(now: t + 2).isEmpty)
    }

    func testARelevantUsbAttachDecidesOnlyTheListThatUsesIt() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]
        var t = settled()
        sys.defaults = [.input: "bi", .output: "ap-out"]
        sys.w.usb = [wave3]
        t += 5; s.event(.usb, now: t)
        let d = s.due(now: t + 1)
        XCTAssertEqual(chosen(d[.input]), "wl")
        XCTAssertNil(d[.output])
    }

    func testAnOutputDeviceChangeLeavesTheInputListAlone() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [speakers]
        var t = settled()
        sys.w.outputs = [speakers, airPods]
        t += 5; s.event(.deviceList, now: t)
        let d = s.due(now: t + 1)
        XCTAssertEqual(d.keys.sorted { $0.rawValue < $1.rawValue }, [.output])
    }

    func testWakeLooksAtBothListsEvenWhenNothingChanged() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [airPods]
        var t = settled()
        sys.defaults = [.input: "bi", .output: "ap-out"]
        t += 5; s.event(.wake, now: t)
        XCTAssertEqual(s.due(now: t + 1).count, 2)
    }

    let sony = AudioDevice(name: "WH-1000XM5", uid: "sony-in", transport: .bluetooth)

    func testADefaultThatMovesToADeviceNotSeenYetStartsADecisionThatTheListWins() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        var t = settled()
        sys.defaults = [.input: "wl", .output: "ap-out"]
        t += 5; s.event(.deviceList, now: t)   // the headset is listed but not selectable yet: nothing differs
        XCTAssertFalse(s.hasPending)
        sys.w.inputs = [builtIn, waveLink, sony]
        sys.defaults[.input] = "sony-in"
        t += 0.3
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t))
        XCTAssertTrue(s.hasPending)
        XCTAssertTrue(s.due(now: t + 0.5).isEmpty)
        XCTAssertEqual(chosen(s.due(now: t + 1)[.input]), "wl")
    }

    func testADefaultThatMovesToADeviceNotSeenYetKeepsAPendingDecisionFromAnotherEvent() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        var t = settled()
        sys.defaults = [.input: "bi", .output: "ap-out"]
        sys.w.inputs = [builtIn]; sys.w.usb = []
        t += 5; s.event(.usb, now: t)   // the desk mic goes away: a pending decision whose appeared lacks the headset
        XCTAssertTrue(s.hasPending)
        sys.w.inputs = [builtIn, waveLink]; sys.w.usb = [wave3]
        sys.w.inputs.append(sony)
        sys.defaults[.input] = "sony-in"
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t + 0.2))
        XCTAssertTrue(s.hasPending)
        XCTAssertEqual(chosen(s.due(now: t + 1.5)[.input]), "wl")
    }

    func testADefaultThatDidNotChangeDoesNotCancelThatDirectionsDecision() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]
        sys.defaults = [.input: "bi", .output: "ap-out"]
        var t = settled()
        sys.w.usb = [wave3]
        t += 5; s.event(.usb, now: t)
        XCTAssertFalse(s.defaultChanged(.input, uid: "bi", now: t + 0.1))   // only the output changed: both are reported
        XCTAssertTrue(s.hasPending)
        XCTAssertEqual(chosen(s.due(now: t + 1)[.input]), "wl")
    }

    func testAHandPickOfADeviceThatAppearedSilentlyLongBeforeStaysManual() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        sys.defaults = [.input: "wl", .output: "ap-out"]
        var t = settled()
        sys.w.inputs = [builtIn, waveLink, sony]
        t += 5; s.refresh(now: t)   // the app's periodic look sees it
        t += 60
        sys.defaults[.input] = "sony-in"
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t))
        XCTAssertFalse(s.hasPending)
        XCTAssertTrue(s.due(now: t + 2).isEmpty)
    }

    func testAHandPickOfAnOutputThatAppearedSilentlyInTheOtherDirectionStays() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        sys.defaults = [.input: "wl", .output: "ap-out"]
        var t = settled()
        sys.w.outputs = [airPods, speakers]
        t += 5; s.refresh(now: t)
        t += 60
        sys.defaults[.output] = "spk"
        XCTAssertFalse(s.defaultChanged(.output, uid: "spk", now: t))
        t += 5; s.event(.usb, now: t)
        XCTAssertTrue(s.due(now: t + 2).isEmpty)
    }

    func testADefaultNotificationBeforeTheDeviceListOneAfterALongIdleIsCorrected() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        sys.defaults = [.input: "wl", .output: "ap-out"]
        var t = settled()
        t += 300
        sys.w.inputs = [builtIn, waveLink, sony]
        sys.defaults[.input] = "sony-in"
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t))
        t += 0.2; s.event(.deviceList, now: t)
        XCTAssertEqual(chosen(s.due(now: t + 1.2)[.input]), "wl")
    }

    func testAManualPickOfAKnownDeviceSurvivesALaterUnrelatedUsbEvent() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        sys.defaults = [.input: "wl", .output: "ap-out"]
        var t = settled()
        sys.w.inputs = [builtIn, waveLink, sony]
        t += 5; s.refresh(now: t)
        t += 30
        sys.defaults[.input] = "sony-in"
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t))
        t += 5; sys.w.usb = [wave3, "05ac:024f"]; s.event(.usb, now: t)
        XCTAssertTrue(s.due(now: t + 2).isEmpty)
    }

    func testAnInterveningDefaultChangeBetweenOwnWriteAndAcknowledgementDoesNotCancelALaterDecision() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = [airPods, speakers]; sys.w.usb = [wave3]
        sys.defaults = [.input: "bi", .output: "ap-out"]
        var t = settled()
        s.willWrite(.input, uid: "wl", now: t)
        sys.defaults[.input] = "wl"
        sys.defaults[.output] = "spk"
        t += 0.1
        s.defaultChanged(.input, uid: "wl", now: t); s.defaultChanged(.output, uid: "spk", now: t)   // a foreign notification carries both
        t += 1; sys.w.usb = []; sys.w.inputs = [builtIn]; s.event(.usb, now: t)
        XCTAssertFalse(s.defaultChanged(.input, uid: "wl", now: t + 0.1))   // the acknowledgement of Daylit's own write
        XCTAssertTrue(s.hasPending)
    }

    func testADeviceThatDisconnectsAndReconnectsInOneBurstIsCorrected() {
        sys.w.inputs = [builtIn, waveLink, sony]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        sys.defaults = [.input: "wl", .output: "ap-out"]
        var t = settled()
        sys.w.inputs = [builtIn, waveLink]
        t += 5; s.event(.deviceList, now: t)
        sys.w.inputs = [builtIn, waveLink, sony]
        t += 0.5; s.event(.deviceList, now: t)
        sys.defaults[.input] = "sony-in"
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t + 0.1))
        XCTAssertEqual(chosen(s.due(now: t + 1.5)[.input]), "wl")
    }

    func testADefaultChangedByHandToAKnownDeviceStaysAManualChoice() {
        sys.w.inputs = [builtIn, waveLink, sony]; sys.w.outputs = [airPods]; sys.w.usb = [wave3]
        var t = settled()
        sys.defaults = [.input: "wl", .output: "ap-out"]
        t += 5
        sys.defaults[.input] = "sony-in"
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t))
        XCTAssertFalse(s.hasPending)
        XCTAssertTrue(s.due(now: t + 2).isEmpty)
    }

    func testAManualChangeWhilePendingCancelsThatDecision() {
        let zoom = AudioDevice(name: "Zoom", uid: "zoom", transport: .usb)
        sys.w.inputs = [builtIn]; sys.w.outputs = [speakers, zoom]
        var t = settled()
        sys.defaults = [.input: "bi", .output: "spk"]
        sys.w.outputs = [speakers, zoom, airPods]
        t += 5; s.event(.deviceList, now: t)
        sys.defaults[.output] = "zoom"
        XCTAssertTrue(s.defaultChanged(.output, uid: "zoom", now: t + 0.1))   // a device that was already there: a choice
        XCTAssertTrue(s.due(now: t + 3).isEmpty)
        // the next relevant fact change decides again
        sys.w.outputs = [speakers, airPods, AudioDevice(name: "Other", uid: "o", transport: .usb)]
        t += 10; s.event(.deviceList, now: t)
        XCTAssertTrue(s.hasPending)
    }

    func testTheSystemsOwnReactionToAnEventDoesNotCancelTheDecision() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [speakers]
        var t = settled()
        sys.w.outputs = [speakers, airPods]
        t += 5; s.event(.deviceList, now: t)
        XCTAssertFalse(s.defaultChanged(.output, uid: "ap-out", now: t + 0.2))
        XCTAssertEqual(chosen(s.due(now: t + 1)[.output]), "ap-out")
    }

    func testDaylitsOwnWriteIsNotAManualChoiceAndStartsNothing() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [speakers, airPods]
        var t = settled()
        sys.w.outputs = [speakers, airPods, AudioDevice(name: "Other", uid: "o", transport: .usb)]
        t += 5; s.event(.deviceList, now: t)
        s.willWrite(.output, uid: "ap-out", now: t + 1)
        XCTAssertFalse(s.defaultChanged(.output, uid: "ap-out", now: t + 1.2))
        XCTAssertTrue(s.hasPending, "the notification of the write must not cancel or add anything")
        XCTAssertEqual(chosen(s.due(now: t + 2)[.output]), "ap-out")
        XCTAssertFalse(s.hasPending)
    }

    func testAFlappingDeviceStillDecidesByTheDeadline() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = []
        var t = settled()
        var decided: TimeInterval?
        for i in 0..<40 {
            t += 0.75
            sys.w.usb = i.isMultiple(of: 2) ? [wave3] : []
            s.event(.usb, now: t)
            if !s.due(now: t).isEmpty { decided = t; break }
        }
        let first = 1 + 0.75
        XCTAssertNotNil(decided)
        XCTAssertLessThanOrEqual(decided! - first, AudioScheduler.deadline + 0.75)
    }

    func testAConfigChangeStartsANewWait() {
        sys.w.inputs = [builtIn]
        s.configure(audio, now: 0)
        s.configure(audio, now: 7)
        XCTAssertTrue(s.due(now: 7.5).isEmpty)
        XCTAssertFalse(s.due(now: 8).isEmpty)
    }

    func testADeviceOfAnOffUsbGroupIsNotCountedAsAttached() {
        let listed: Set<String> = [wave3, "05ac:024f"]
        XCTAssertEqual(AudioPriority.attached(listed: listed, switchDevices: [wave3.uppercased()], switchState: .off), ["05ac:024f"])
        XCTAssertEqual(AudioPriority.attached(listed: listed, switchDevices: [wave3], switchState: .on), listed)
        XCTAssertEqual(AudioPriority.attached(listed: listed, switchDevices: [wave3], switchState: nil), listed)
        // the scheduler then keeps the silent virtual input out, and takes it back once the group is on
        sys.w.inputs = [builtIn, waveLink]
        sys.w.usb = AudioPriority.attached(listed: listed, switchDevices: [wave3], switchState: .off)
        s.configure(audio, now: 0)
        XCTAssertEqual(chosen(s.due(now: 1)[.input]), "bi")
        sys.defaults[.input] = "bi"
        sys.w.usb = AudioPriority.attached(listed: listed, switchDevices: [wave3], switchState: .on)
        s.event(.usb, now: 20)
        XCTAssertEqual(chosen(s.due(now: 21)[.input]), "wl")
    }

    func testACancelledDecisionIsNotBroughtBackByAnUnrelatedEvent() {
        let zoom = AudioDevice(name: "Zoom", uid: "zoom", transport: .usb)
        sys.w.inputs = [builtIn]; sys.w.outputs = [speakers, zoom]
        var t = settled()
        sys.defaults = [.input: "bi", .output: "spk"]
        sys.w.outputs = [speakers, zoom, AudioDevice(name: "Other", uid: "o", transport: .usb)]   // a device came...
        t += 5; s.event(.deviceList, now: t)
        sys.defaults[.output] = "spk"
        XCTAssertTrue(s.defaultChanged(.output, uid: "zoom", now: t + 1))                    // ...and the user chose by hand
        t += 3; sys.w.usb = ["05ac:024f"]; s.event(.usb, now: t)                              // a keyboard later
        t += 3; s.event(.lid, now: t)
        XCTAssertFalse(s.hasPending)
        XCTAssertTrue(s.due(now: t + 5).isEmpty)
    }

    func testADefaultThatDiesLetsTheNextEntryWin() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.usb = [wave3]
        var t = settled()
        sys.defaults[.input] = "wl"
        sys.w.inputs = [builtIn]                // the app drops a dead device from the world, then reports a device event
        t += 5; s.event(.deviceList, now: t)
        XCTAssertEqual(chosen(s.due(now: t + 1)[.input]), "bi")
    }

    // Unplugging the default device: macOS moves the default to another one it already had, in either order with the device event.
    func testMacOSFallbackFromAGoneDefaultIsNotAManualChoice() {
        for defaultFirst in [true, false] {
            let s = AudioScheduler(provider: sys)
            sys.w.inputs = [builtIn, waveLink, sony]; sys.w.usb = [wave3]
            sys.defaults[.input] = "wl"
            s.configure(audio, now: 0); _ = s.due(now: 1)
            let t: TimeInterval = 61
            sys.w.inputs = [builtIn, sony]
            sys.defaults[.input] = "sony-in"
            if defaultFirst { XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t)) }
            s.event(.deviceList, now: t)
            if !defaultFirst { XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t)) }
            XCTAssertEqual(chosen(s.due(now: t + 1)[.input]), "bi", "default first: \(defaultFirst)")
        }
    }

    func testAHandPickWhileTheOldDeviceIsStillThereStaysAChoiceEvenWhenAnotherWentAway() {
        sys.w.inputs = [builtIn, waveLink, sony]; sys.w.usb = [wave3]
        sys.defaults[.input] = "wl"
        var t = settled()
        sys.w.inputs = [waveLink, sony]                 // another device went away, not the default
        t += 60; s.event(.deviceList, now: t)
        sys.defaults[.input] = "sony-in"
        XCTAssertTrue(s.defaultChanged(.input, uid: "sony-in", now: t + 0.1))
        XCTAssertTrue(s.due(now: t + 3).isEmpty)
    }

    func testAnUnreadableUsbListStaysUnknownAndMakesTheListLookAgain() {
        XCTAssertNil(AudioPriority.attached(listed: nil, switchDevices: [wave3], switchState: .off))
        XCTAssertNil(AudioPriority.attached(listed: nil, switchDevices: [wave3], switchState: .on))
        XCTAssertNil(AudioPriority.attached(listed: nil, switchDevices: [], switchState: nil))
        sys.w.inputs = [builtIn, waveLink]; sys.w.usb = [wave3]
        var t = settled()
        sys.defaults[.input] = "wl"
        sys.w.usb = nil
        t += 5; s.event(.usb, now: t)
        XCTAssertEqual(chosen(s.due(now: t + 1)[.input]), "bi")
    }

    func testAPickStillQueuedWhenTheSettleTimeEndsCancelsTheDecision() {
        sys.w.inputs = [builtIn, waveLink, sony]; sys.w.usb = [wave3]
        sys.defaults[.input] = "wl"
        var t = settled()
        t += 60; s.event(.wake, now: t)
        sys.defaults[.input] = "sony-in"                  // picked by hand; its notification has not been handled yet
        let seen = s.reportDefaults(now: t + 1)
        XCTAssertEqual(seen[.input] ?? nil, "sony-in")
        XCTAssertNil(s.due(now: t + 1)[.input])
        XCTAssertFalse(s.defaultChanged(.input, uid: "sony-in", now: t + 1.1))   // the queued notification changes nothing
        XCTAssertNil(s.due(now: t + 30)[.input])
    }

    func testADecisionThatANewerReadNoLongerBacksIsNotWrittenAndIsMadeAgain() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.usb = [wave3]
        s.configure(audio, now: 0)
        guard case .use(let dev, let entry, _)? = s.due(now: 1)[.input] else { return XCTFail("expected a pick") }
        XCTAssertTrue(s.stillWins(.input, device: dev, entry: entry, world: sys.w, now: 1))
        XCTAssertFalse(s.hasPending)
        sys.w.usb = []                                    // gone between the decision's read and the write's
        XCTAssertFalse(s.stillWins(.input, device: dev, entry: entry, world: sys.w, now: 1))
        XCTAssertTrue(s.hasPending)
        XCTAssertNil(s.due(now: 1.5)[.input])             // the usual settling
        XCTAssertEqual(chosen(s.due(now: 2)[.input]), "bi")
        XCTAssertFalse(s.hasPending)
    }

    func testAnUnrelatedEventBeforeTheFirstDecisionDoesNotMakeExistingDevicesNew() {
        sys.w.inputs = [builtIn, waveLink]; sys.w.outputs = []
        s.configure(audio, now: 0)
        s.event(.usb, now: 0.3)                  // a keyboard, before the first decision
        XCTAssertTrue(s.defaultChanged(.input, uid: "bi", now: 0.5), "a pick of a device that was already there is a manual choice")
        XCTAssertNil(s.due(now: 3)[.input])
    }

    func testAWriteThatWasNotMarkedAsOwnIsAForeignChange() {
        sys.w.inputs = [builtIn]; sys.w.outputs = [speakers]
        var t = settled()
        sys.w.outputs = [speakers, airPods, AudioDevice(name: "Other", uid: "o", transport: .usb)]
        t += 5; s.event(.deviceList, now: t)
        // a failed write is never marked, so its uid is not excused
        XCTAssertTrue(s.defaultChanged(.output, uid: "spk", now: t + 0.5))
    }

    func testTheLidIsWatchedOnlyWhenAListUsesIt() {
        s.configure(AudioConfig(outputs: [AudioEntry(match: "AirPods")]), now: 0)
        XCTAssertFalse(s.watchesLid); XCTAssertFalse(s.watchesHost)
        s.configure(AudioConfig(outputs: [AudioEntry(match: "AirPods", when: AudioWhen(usb: [wave3], lid: "open", host: "x"))]), now: 0)
        XCTAssertTrue(s.watchesLid); XCTAssertTrue(s.watchesHost)
        s.configure(audio, now: 0)
        XCTAssertTrue(s.watchesLid, "the built-in microphone depends on the lid")
    }

    func testALidChangeAfterWakeIsNotDecidedTwice() {
        sys.w.inputs = [builtIn]; sys.w.lidClosed = true
        var t = settled()                       // the wake decision already read the closed lid
        sys.defaults[.input] = "manual"
        t += 3; s.event(.lid, now: t)           // the poll notices the same change later
        XCTAssertFalse(s.hasPending)
    }

    func testNoListsMeansNothingIsEverDecided() {
        sys.w.inputs = [builtIn]
        s.configure(nil, now: 0)
        s.event(.deviceList, now: 1); s.event(.wake, now: 2)
        XCTAssertFalse(s.hasPending)
        XCTAssertTrue(s.due(now: 10).isEmpty)
    }
}
