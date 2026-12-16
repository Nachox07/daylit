import XCTest
@testable import DaylitCore

final class AudioSetupTests: XCTestCase {
    /// A file with comments-free JSON in the user's own layout: an odd spacing, a number this code does not own, and entries that carry
    /// everything the pane does not edit (uid, usbAll, usbAbsent, input, output, lid, host, an unknown key, a name).
    static let file = """
    {
      "source": "sun",   "location": { "latitude": 51.4800000000000001, "longitude": 0.00 },
      "audio": {
        "communications": [ { "match": "Headset" } ],
        "inputs": [
          { "name": "Desk mic",  "match": "=Studio Mixer Stream", "when": { "usb": ["1234:5678"], "lid": "open", "host": "Studio Mac" } },
          {"uid":"BuiltInMicrophoneDevice","when":{"usbAll":["0fd9:0070","05ac:1114"],"usbAbsent":["046d:085c"],"input":"Mixer","future":1},"extra":true},
          { "match": "=MacBook Pro Microphone" }
        ],
        "outputs": [
          { "match": "Headphones", "when": { "output": "Speakers", "usb": ["0fd9:0070", "05ac:1114"] } },
          { "match": "=MacBook Pro Speakers" }
        ]
      },
      "monitors": [ { "match": "LG", "day": 70 } ]
    }
    """

    func draft(_ text: String = file) -> AudioDraft { AudioDraft(file: Data(text.utf8)) }
    func titles(_ d: AudioDraft, _ dir: AudioDirection) -> [String] { d.entries(dir).enumerated().map { AudioSetup.title($0.element, index: $0.offset) } }
    func saved(_ d: AudioDraft, _ text: String = file) throws -> String { String(decoding: try ConfigPatch.setAudio(d, in: Data(text.utf8)), as: UTF8.self) }
    func lines(_ s: String) -> [String] { s.components(separatedBy: "\n") }

    // MARK: file to rows to file

    func testRowsFollowTheFilesListsInOrder() {
        let d = draft()
        XCTAssertEqual(titles(d, .input), ["Desk mic", "BuiltInMicrophoneDevice", "MacBook Pro Microphone"])
        XCTAssertEqual(titles(d, .output), ["Headphones", "MacBook Pro Speakers"])
        XCTAssertNil(d.problem)
        XCTAssertFalse(d.changed)
    }

    func testSavingAnUntouchedDraftChangesNothingInTheFile() throws {
        XCTAssertEqual(try saved(draft()), Self.file)
    }

    func testSavingAfterReorderKeepsEveryEntryByteForByte() throws {
        var d = draft()
        d.move(.input, at: 1, by: -1)   // the uid entry with all its advanced conditions goes first
        let out = try saved(d)
        let first = "{\"uid\":\"BuiltInMicrophoneDevice\",\"when\":{\"usbAll\":[\"0fd9:0070\",\"05ac:1114\"],\"usbAbsent\":[\"046d:085c\"],\"input\":\"Mixer\",\"future\":1},\"extra\":true}"
        let desk = "{ \"name\": \"Desk mic\",  \"match\": \"=Studio Mixer Stream\", \"when\": { \"usb\": [\"1234:5678\"], \"lid\": \"open\", \"host\": \"Studio Mac\" } }"
        XCTAssertTrue(out.contains(first)); XCTAssertTrue(out.contains(desk))
        XCTAssertLessThan(out.range(of: first)!.lowerBound, out.range(of: desk)!.lowerBound)
        // Everything outside the changed list is the file's own text, the unusual number and the communications list included.
        XCTAssertTrue(out.contains("\"latitude\": 51.4800000000000001"))
        XCTAssertTrue(out.contains("\"communications\": [ { \"match\": \"Headset\" } ]"))
        XCTAssertTrue(out.contains("\"outputs\": [\n      { \"match\": \"Headphones\", \"when\": { \"output\": \"Speakers\", \"usb\": [\"0fd9:0070\", \"05ac:1114\"] } },"))
        let reread = draft(out)
        XCTAssertEqual(titles(reread, .input), ["BuiltInMicrophoneDevice", "Desk mic", "MacBook Pro Microphone"])
        XCTAssertEqual(reread.entries(.input)[0].uid, "BuiltInMicrophoneDevice")
        XCTAssertEqual(reread.entries(.input)[0].when?.usbAll, ["0fd9:0070", "05ac:1114"])
        XCTAssertEqual(reread.entries(.input)[0].when?.lid, nil)
    }

    func testMovingAnEntryBackWhereItWasIsNotAnEdit() {
        var d = draft()
        d.move(.output, at: 0, by: 1)
        XCTAssertTrue(d.changed(.output)); XCTAssertFalse(d.changed(.input))
        XCTAssertEqual(d.changedKeys, ["outputs"])
        d.move(.output, at: 1, by: -1)
        XCTAssertFalse(d.changed)
    }

    func testMovingPastAnEndDoesNothing() {
        var d = draft()
        d.move(.input, at: 0, by: -1); d.move(.input, at: 2, by: 1)
        XCTAssertFalse(d.changed)
    }

    func testAdvancedConditionsAreListedAsNotEditedHere() {
        let d = draft()
        XCTAssertEqual(AudioSetup.extras(d.rows(.input)[0].entry), ["lid", "host"])
        XCTAssertEqual(AudioSetup.extras(d.rows(.input)[1].entry), ["uid", "usbAll", "usbAbsent", "input", "future", "extra"])
        XCTAssertEqual(AudioSetup.extras(d.rows(.input)[2].entry), [])
        XCTAssertEqual(AudioSetup.extras(d.rows(.output)[0].entry), ["usb (several)", "output"])
        XCTAssertTrue(AudioSetup.usbEditable(d.entries(.input)[0]))
        XCTAssertFalse(AudioSetup.usbEditable(d.entries(.output)[0]))
    }

    // MARK: add and remove

    func testAddingADeviceWritesAnExactNameMatchAtTheEnd() throws {
        var d = draft()
        d.add(.output, deviceName: "Studio \"Display\" Speakers")
        XCTAssertEqual(d.entries(.output).last?.match, "=Studio \"Display\" Speakers")
        let out = try saved(d)
        XCTAssertEqual(draft(out).entries(.output).last?.match, "=Studio \"Display\" Speakers")
        XCTAssertEqual(draft(out).entries(.output).count, 3)
        XCTAssertEqual(draft(out).entries(.input).count, 3)
    }

    func testRemovingAnEntryDropsOnlyThatEntry() throws {
        var d = draft()
        d.remove(.input, at: 1)
        let out = try saved(d)
        XCTAssertEqual(titles(draft(out), .input), ["Desk mic", "MacBook Pro Microphone"])
        XCTAssertFalse(out.contains("BuiltInMicrophoneDevice"))
        XCTAssertEqual(titles(draft(out), .output), ["Headphones", "MacBook Pro Speakers"])
    }

    func testAddMenuOffersOnlyDevicesNotAlreadyNamedExactly() {
        let mic = AudioDevice(name: "MacBook Pro Microphone", uid: "a", transport: .builtIn)
        let mixer = AudioDevice(name: "Studio Mixer Stream", uid: "b", transport: .virtual)
        let other = AudioDevice(name: "Webcam Mic", uid: "c", transport: .usb)
        let offered = AudioSetup.addable([mic, mixer, other], list: draft().entries(.input))
        XCTAssertEqual(offered.map(\.uid), ["c"])
    }

    // MARK: empty lists

    func testEmptyingAListRemovesItsKeyAndLeavesTheOtherList() throws {
        var d = draft()
        for _ in 0..<2 { d.remove(.output, at: 0) }
        let out = try saved(d)
        XCTAssertFalse(out.contains("\"outputs\""))
        XCTAssertEqual(draft(out).entries(.output), [])
        XCTAssertEqual(titles(draft(out), .input).count, 3)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
    }

    func testEmptyingBothListsRemovesTheAudioBlockUnlessItHoldsOtherKeys() throws {
        var d = draft()
        for _ in 0..<3 { d.remove(.input, at: 0) }
        for _ in 0..<2 { d.remove(.output, at: 0) }
        let withOther = try saved(d)
        XCTAssertTrue(withOther.contains("\"communications\""), "an unknown key keeps the block")
        XCTAssertFalse(withOther.contains("\"inputs\"")); XCTAssertFalse(withOther.contains("\"outputs\""))

        let plain = "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ] }, \"source\": \"off\" }"
        var p = draft(plain)
        p.remove(.input, at: 0)
        let out = try saved(p, plain)
        XCTAssertFalse(out.contains("audio"))
        XCTAssertTrue(out.contains("\"source\": \"off\""))
    }

    func testFirstEntryCreatesTheAudioBlockInAFileWithoutOne() throws {
        let text = "{\n  \"source\": \"off\"\n}"
        var d = draft(text)
        d.add(.input, deviceName: "MacBook Pro Microphone")
        let out = try saved(d, text)
        XCTAssertEqual(draft(out).entries(.input).map(\.match), ["=MacBook Pro Microphone"])
        XCTAssertTrue(out.hasPrefix("{\n  \"source\": \"off\",\n  \"audio\": {"))
        XCTAssertNil(draft(out).entries(.output).first)
        XCTAssertFalse(out.contains("outputs"))
    }

    func testAnEmptyOrMissingFileGivesAnEmptyDraftThatCanBeSaved() throws {
        XCTAssertFalse(AudioDraft(file: nil).changed)
        var d = AudioDraft(file: Data())
        d.add(.output, deviceName: "Speakers")
        let out = String(decoding: try ConfigPatch.setAudio(d, in: nil), as: UTF8.self)
        XCTAssertEqual(draft(out).entries(.output).map(\.match), ["=Speakers"])
    }

    // MARK: the USB prerequisite

    func testSettingTheUsbPrerequisiteWritesWhenUsbAndKeepsTheRestOfTheEntry() throws {
        var d = draft()
        d.setUsb(.input, at: 0, to: "0fd9:0070")
        XCTAssertEqual(d.entries(.input)[0].when?.usb, ["0fd9:0070"])
        let out = try saved(d)
        XCTAssertTrue(out.contains("{ \"name\": \"Desk mic\",  \"match\": \"=Studio Mixer Stream\", \"when\": { \"usb\": [\"0fd9:0070\"], \"lid\": \"open\", \"host\": \"Studio Mac\" } }"))
        let e = draft(out).entries(.input)[0]
        XCTAssertEqual(e.when?.usb, ["0fd9:0070"]); XCTAssertEqual(e.when?.lid, "open"); XCTAssertEqual(e.when?.host, "Studio Mac")
    }

    func testSettingAUsbPrerequisiteOnAnEntryWithoutConditionsAddsAWhen() throws {
        var d = draft()
        d.setUsb(.input, at: 2, to: "05ac:1114")
        let out = try saved(d)
        let e = draft(out).entries(.input)[2]
        XCTAssertEqual(e.match, "=MacBook Pro Microphone"); XCTAssertEqual(e.when?.usb, ["05ac:1114"])
        XCTAssertEqual(titles(draft(out), .input).count, 3)
    }

    func testClearingTheUsbPrerequisiteKeepsOtherConditionsAndDropsAnEmptyWhen() throws {
        var d = draft()
        d.setUsb(.input, at: 0, to: nil)
        XCTAssertNil(d.entries(.input)[0].when?.usb)
        XCTAssertEqual(d.entries(.input)[0].when?.lid, "open")
        var only = draft("{ \"audio\": { \"inputs\": [ { \"match\": \"=A\", \"when\": { \"usb\": [\"1111:2222\"] } } ] } }")
        only.setUsb(.input, at: 0, to: nil)
        XCTAssertNil(only.entries(.input)[0].when)
        XCTAssertFalse(only.rows(.input)[0].raw.contains("when"))
    }

    func testAnEntryWithSeveralUsbIdsIsNotRewrittenByTheOtherEdits() throws {
        var d = draft()
        d.move(.output, at: 0, by: 1)
        let out = try saved(d)
        XCTAssertEqual(draft(out).entries(.output)[1].when?.usb, ["0fd9:0070", "05ac:1114"])
    }

    func testUsbChoicesListAttachedDevicesByNameAndKeepAnAbsentCurrentOne() {
        let attached = [AudioUsbDevice(id: "0fd9:0070", name: "Microphone"), AudioUsbDevice(id: "046d:085c", name: "Webcam"), AudioUsbDevice(id: "0FD9:0070", name: "Microphone")]
        XCTAssertEqual(AudioSetup.usbChoices(attached: attached, current: nil).map(\.id), ["0fd9:0070", "046d:085c"])
        let kept = AudioSetup.usbChoices(attached: attached, current: "1234:5678")
        XCTAssertEqual(kept.last, AudioUsbChoice(id: "1234:5678", title: "Not connected (1234:5678)"))
        XCTAssertEqual(AudioSetup.usbChoices(attached: attached, current: "0FD9:0070").count, 2)
    }

    // MARK: status

    func testStatusMarksTheActualDefaultInUseAndTheFirstOtherUsableEntryAsThePick() {
        let mic = AudioDevice(name: "MacBook Pro Microphone", uid: "builtin", transport: .builtIn)
        let mixer = AudioDevice(name: "Studio Mixer Stream", uid: "mixer", transport: .virtual)
        let d = draft()
        let w = AudioWorld(inputs: [mic, mixer], outputs: [], usb: [], lidClosed: false, host: "Studio Mac")
        let reports = AudioPriority.report(.input, list: d.entries(.input), world: w)
        let st = AudioSetup.statuses(reports, currentUID: "builtin")
        XCTAssertEqual(st[0].text, "Skipped: none of 1234:5678 is attached")
        XCTAssertEqual(st[1], .skipped(reports[1].why))
        XCTAssertEqual(st[2], .inUse)
        let two = [AudioEntry(match: "=MacBook Pro Microphone"), AudioEntry(match: "=Studio Mixer Stream")]
        let r2 = AudioPriority.report(.input, list: two, world: w)
        XCTAssertEqual(AudioSetup.statuses(r2, currentUID: "builtin").map(\.text), ["In use", "Ready"])
        XCTAssertEqual(AudioSetup.statuses(r2, currentUID: "mixer").map(\.text), ["Daylit's pick", "In use"], "a default chosen by hand is in use; the list's first choice is still named")
        XCTAssertEqual(AudioSetup.statuses(r2, currentUID: nil).map(\.text), ["Daylit's pick", "Ready"])
    }

    func testStatusReportsTheBuiltInMicrophoneAsSkippedWithTheLidClosed() {
        let mic = AudioDevice(name: "MacBook Pro Microphone", uid: "builtin", transport: .builtIn)
        let w = AudioWorld(inputs: [mic], outputs: [], usb: [], lidClosed: true, host: "")
        let st = AudioSetup.statuses(AudioPriority.report(.input, list: [AudioEntry(match: "=MacBook Pro Microphone")], world: w), currentUID: "builtin")
        XCTAssertEqual(st[0].text, "Skipped: built-in microphone is off while the lid is closed")
    }

    func testAnInvalidConditionIsReportedAsAProblemForTheWholeBlock() {
        XCTAssertEqual(draft("{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ] } }").problems(), [])
        XCTAssertEqual(draft().problems().count, 2, "the sample file has unknown keys, which Daylit reports and ignores")
        let bad = draft("{ \"audio\": { \"inputs\": [ { \"match\": \"=A\", \"when\": { \"lid\": \"ajar\" } } ] } }")
        XCTAssertEqual(bad.problems().count, 1)
        XCTAssertTrue(bad.problems()[0].contains("lid"))
        let unknown = draft("{ \"audio\": { \"inptus\": [], \"inputs\": [ { \"match\": \"=A\" } ] } }")
        XCTAssertTrue(unknown.problems().contains { $0.contains("inptus") })
    }

    // MARK: files the pane cannot edit, and refusals

    func testABlockWithAWrongTypeIsShownAsAProblemAndNeverEdited() throws {
        for text in ["{ \"audio\": 5 }", "{ \"audio\": { \"inputs\": \"x\" } }", "{ \"audio\": { \"outputs\": [ { \"match\": 3 } ] } }"] {
            var d = draft(text)
            XCTAssertNotNil(d.problem, text)
            d.add(.input, deviceName: "X")
            XCTAssertFalse(d.changed, text)
            XCTAssertEqual(d.entries(.input), [])
        }
    }

    func testNullAudioBlockIsTreatedAsNoListsAndReplacedOnFirstEntry() throws {
        let text = "{ \"audio\": null, \"source\": \"off\" }"
        var d = draft(text)
        XCTAssertNil(d.problem)
        d.add(.output, deviceName: "Speakers")
        let out = try saved(d, text)
        XCTAssertEqual(draft(out).entries(.output).map(\.match), ["=Speakers"])
        XCTAssertTrue(out.contains("\"source\": \"off\""))
    }

    func testSavingRefusesAFileWithCommentsAndOneThatIsNotAnObject() {
        var d = draft()
        d.remove(.output, at: 0)
        XCTAssertThrowsError(try saved(d, "{ // note\n \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ] } }"))
        XCTAssertThrowsError(try saved(d, "[1]"))
        XCTAssertThrowsError(try saved(d, "{ \"audio\": 5 }"))
    }

    // MARK: conflicts with the file

    func testConflictWhenTheFileChangedAListTheWindowChanged() {
        let base = Data(Self.file.utf8)
        let changed = Data(Self.file.replacingOccurrences(of: "=MacBook Pro Speakers", with: "=Other").utf8)
        XCTAssertEqual(ConfigPatch.conflicts([], baseline: base, current: changed, usbDirty: false, audioKeys: ["outputs"]).map(\.label), ["Audio outputs"])
        XCTAssertTrue(ConfigPatch.conflicts([], baseline: base, current: changed, usbDirty: false, audioKeys: ["outputs"])[0].audio)
        XCTAssertEqual(ConfigPatch.conflicts([], baseline: base, current: changed, usbDirty: false, audioKeys: ["inputs"]), [], "the other list is not in question")
        XCTAssertEqual(ConfigPatch.conflicts([], baseline: base, current: changed, usbDirty: false), [])
        XCTAssertEqual(ConfigPatch.conflicts([], baseline: base, current: base, usbDirty: false, audioKeys: ["outputs", "inputs"]), [])
    }
}

final class AudioSetupReviewTests: XCTestCase {
    func draft(_ text: String) -> AudioDraft { AudioDraft(file: Data(text.utf8)) }
    func saved(_ d: AudioDraft, _ text: String) throws -> String { String(decoding: try ConfigPatch.setAudio(d, in: Data(text.utf8)), as: UTF8.self) }

    func testUseTheFilesForOneListKeepsTheOtherListsEdits() throws {
        let base = "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" }, { \"match\": \"=B\" } ], \"outputs\": [ { \"match\": \"=X\" }, { \"match\": \"=Y\" } ] } }"
        var d = draft(base)
        d.move(.input, at: 0, by: 1); d.move(.output, at: 0, by: 1)
        XCTAssertEqual(d.changedKeys, ["inputs", "outputs"])
        let file = base.replacingOccurrences(of: "=B", with: "=C")   // the file changed the microphones meanwhile
        d.useFile(["inputs"], from: Data(file.utf8))
        XCTAssertEqual(d.changedKeys, ["outputs"])
        XCTAssertEqual(d.entries(.input).map(\.match), ["=A", "=C"])
        XCTAssertEqual(d.entries(.output).map(\.match), ["=Y", "=X"])
        let out = try saved(d, file)
        XCTAssertEqual(draft(out).entries(.input).map(\.match), ["=A", "=C"])
        XCTAssertEqual(draft(out).entries(.output).map(\.match), ["=Y", "=X"])
    }

    func testCommentsRefuseAnAudioSaveBeforeAnythingElseIsApplied() {
        let commented = Data("{ // keep me\n \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ] } }".utf8)
        XCTAssertThrowsError(try ConfigPatch.checkAudioEditable(in: commented))
        XCTAssertNoThrow(try ConfigPatch.checkAudioEditable(in: Data("{ \"audio\": {} }".utf8)))
        XCTAssertNoThrow(try ConfigPatch.checkAudioEditable(in: nil))
    }

    func testUntouchedEntriesKeepTrailingCommasAndLayoutWhenAnotherEntryMoves() throws {
        let text = "{ \"audio\": { \"inputs\": [ {\"uid\":\"mic\",\"when\":{\"lid\":\"open\",},}, { \"match\": \"=B\" }, ] } }"
        var d = draft(text)
        XCTAssertNil(d.problem)
        XCTAssertEqual(d.entries(.input).count, 2)
        d.move(.input, at: 1, by: -1)
        let out = try saved(d, text)
        XCTAssertTrue(out.contains("{\"uid\":\"mic\",\"when\":{\"lid\":\"open\",},}"))
        XCTAssertEqual(draft(out).entries(.input).map { $0.uid ?? $0.match }, ["=B", "mic"])
    }

    func testARepeatedListKeyIsRefusedForEditing() throws {
        for text in ["{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ], \"inputs\": [ { \"match\": \"=B\" } ] } }",
                     "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ], \"inp\\u0075ts\": [] } }",
                     "{ \"audio\": { \"outputs\": [] }, \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ] } }"] {
            var d = draft(text)
            XCTAssertNotNil(d.problem, text)
            d.remove(.input, at: 0)
            XCTAssertFalse(d.changed, text)
            XCTAssertThrowsError(try ConfigPatch.checkAudioEditable(in: Data(text.utf8)), text)
        }
    }

    func testAnUppercaseUsbIdIsTheSelectedChoiceOfTheAttachedDevice() {
        let d = draft("{ \"audio\": { \"inputs\": [ { \"match\": \"=A\", \"when\": { \"usb\": [\" 0FD9:0070 \"] } } ] } }")
        let current = AudioSetup.usbID(d.entries(.input)[0])
        XCTAssertEqual(current, "0fd9:0070")
        let choices = AudioSetup.usbChoices(attached: [AudioUsbDevice(id: "0fd9:0070", name: "Microphone")], current: current)
        XCTAssertEqual(choices.map(\.id), ["0fd9:0070"], "selected from the list, no extra not-connected line")
        XCTAssertTrue(d.rows(.input)[0].raw.contains(" 0FD9:0070 "), "the file's spelling stays until the picker changes it")
    }

    func testUseTheFilesWhenTheFileIsNowInvalidKeepsBothDraftsAndRefusesToSave() throws {
        let base = "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" }, { \"match\": \"=B\" } ], \"outputs\": [ { \"match\": \"=X\" }, { \"match\": \"=Y\" } ] } }"
        var d = draft(base)
        d.move(.input, at: 0, by: 1); d.move(.output, at: 0, by: 1)
        let broken = "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" } ], \"inputs\": [], \"outputs\": [ { \"match\": \"=X\" } ] } }"
        d.useFile(["inputs"], from: Data(broken.utf8))
        XCTAssertNotNil(d.fileProblem)
        XCTAssertEqual(d.entries(.input).map(\.match), ["=B", "=A"])
        XCTAssertEqual(d.entries(.output).map(\.match), ["=Y", "=X"])
        XCTAssertThrowsError(try ConfigPatch.setAudio(d, in: Data(base.utf8)))
        var fixed = d
        fixed.useFile(["inputs"], from: Data(base.utf8))
        XCTAssertNil(fixed.fileProblem)
    }

    func testAnEditUndoneStillMarksTheDraftTouchedSoACommentedFileStaysRefused() {
        let base = "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\" }, { \"match\": \"=B\" } ] } }"
        var d = draft(base)
        XCTAssertFalse(d.touched)
        d.move(.input, at: 0, by: 1)
        d.useFile(["inputs"], from: Data(base.utf8))
        XCTAssertFalse(d.changed)
        XCTAssertTrue(d.touched, "the window's comment check does not depend on the list still differing")
        XCTAssertThrowsError(try ConfigPatch.checkAudioEditable(in: Data("{ // c\n \"source\": \"off\" }".utf8)))
    }

    func testAnEntryWithARepeatedWhenKeyIsReadOnlyReportedAndKeptAsWritten() throws {
        let text = "{ \"audio\": { \"inputs\": [ { \"match\": \"=A\", \"when\": { \"usb\": [\"1111:2222\"], \"usb\": [\"3333:4444\"] } }, { \"match\": \"=B\" } ] } }"
        var d = draft(text)
        XCTAssertTrue(d.rows(.input)[0].hasRepeatedKeys)
        XCTAssertFalse(d.rows(.input)[1].hasRepeatedKeys)
        XCTAssertFalse(AudioSetup.usbEditable(d.rows(.input)[0]))
        XCTAssertTrue(AudioSetup.extras(d.rows(.input)[0]).contains("repeated keys"))
        XCTAssertTrue(d.problems().contains { $0.contains("entry 1 has a key more than once") })
        d.setUsb(.input, at: 0, to: nil)
        XCTAssertFalse(d.changed, "clearing is refused, not half done")
        d.move(.input, at: 0, by: 1)
        let out = try saved(d, text)
        XCTAssertTrue(out.contains("{ \"match\": \"=A\", \"when\": { \"usb\": [\"1111:2222\"], \"usb\": [\"3333:4444\"] } }"))
        let twice = draft("{ \"audio\": { \"inputs\": [ { \"match\": \"=A\", \"match\": \"=B\" } ] } }")
        XCTAssertTrue(twice.rows(.input)[0].hasRepeatedKeys)
    }
}
