// Settings → Audio (AudioSetup.cs): the lists as the window edits them and the saved text. The twin of
// mac/Tests/DaylitCoreTests/AudioSetupTests.swift, plus what only Windows does (adding by uid, CRLF, the combined save, USB names).
// Every device, ID and name is made up.
using System.Text.Json;
using Xunit;

namespace Daylit.Tests;

public class AudioSetupTests {
    const AudioDirection In = AudioDirection.Input, Out = AudioDirection.Output;

    /// A file in the user's own layout: odd spacing, a number this code does not own, and entries that carry everything the page does not
    /// edit (uid, usbAll, usbAbsent, input, output, lid, host, an unknown key, a name) plus a communications block.
    static readonly string Example = """
        {
          "source": "sun",   "location": { "latitude": 51.4800000000000001, "longitude": 0.00 },
          "audio": {
            "communications": { "inputs": [ { "match": "Headset" } ] },
            "inputs": [
              { "name": "Desk mic",  "match": "=Example Mixer Stream", "when": { "usb": ["1234:5678"], "lid": "open", "host": "Desk Computer" } },
              {"uid":"mic-1","when":{"usbAll":["1111:2222","3333:4444"],"usbAbsent":["5555:6666"],"input":"Mixer","future":1},"extra":true},
              { "match": "=Internal Microphone" }
            ],
            "outputs": [
              { "match": "Headphones", "when": { "output": "Speakers", "usb": ["1111:2222", "3333:4444"] } },
              { "match": "=Internal Speakers" }
            ]
          },
          "monitors": [ { "match": "LG", "day": 70 } ]
        }
        """.ReplaceLineEndings("\n");

    static List<string> Titles(AudioDraft d, AudioDirection dir) => d.Entries(dir).Select(AudioSetup.Title).ToList();
    static string Saved(AudioDraft d, string? text = null) => ConfigPatch.SetAudio(d, text ?? Example);

    [Fact]
    public void RowsFollowTheFilesListsInOrder() {
        var d = new AudioDraft(Example);
        Assert.Equal(["Desk mic", "mic-1", "Internal Microphone"], Titles(d, In));
        Assert.Equal(["Headphones", "Internal Speakers"], Titles(d, Out));
        Assert.Null(d.Problem);
        Assert.True(d.HasCommunications);
        Assert.False(d.AnyChanged);
    }

    [Fact]
    public void SavingAnUntouchedDraftChangesNothing() => Assert.Equal(Example, Saved(new AudioDraft(Example)));

    [Fact]
    public void ReorderingKeepsEveryEntryAsWritten() {
        var d = new AudioDraft(Example);
        d.Move(In, 1, -1);
        var text = Saved(d);
        var first = "{\"uid\":\"mic-1\",\"when\":{\"usbAll\":[\"1111:2222\",\"3333:4444\"],\"usbAbsent\":[\"5555:6666\"],\"input\":\"Mixer\",\"future\":1},\"extra\":true}";
        var desk = "{ \"name\": \"Desk mic\",  \"match\": \"=Example Mixer Stream\", \"when\": { \"usb\": [\"1234:5678\"], \"lid\": \"open\", \"host\": \"Desk Computer\" } }";
        Assert.True(text.IndexOf(first, StringComparison.Ordinal) >= 0 && text.IndexOf(first, StringComparison.Ordinal) < text.IndexOf(desk, StringComparison.Ordinal));
        Assert.Contains("\"latitude\": 51.4800000000000001", text);
        Assert.Contains("\"communications\": { \"inputs\": [ { \"match\": \"Headset\" } ] }", text);
        // Everything after the changed list is the file's own text.
        Assert.EndsWith(Example[Example.IndexOf("\"outputs\"", StringComparison.Ordinal)..], text);
    }

    [Fact]
    public void AMoveBackOrPastAnEndIsNotAnEdit() {
        var d = new AudioDraft(Example);
        d.Move(Out, 0, 1);
        Assert.Equal(["outputs"], d.ChangedKeys);
        d.Move(Out, 1, -1);
        d.Move(In, 0, -1); d.Move(In, 2, 1);
        Assert.False(d.AnyChanged);
        Assert.True(d.Touched);
    }

    [Fact]
    public void RemovingDropsOnlyThatEntryAndEmptyingRemovesTheList() {
        var d = new AudioDraft(Example);
        d.Remove(In, 1);
        Assert.Equal(["Desk mic", "Internal Microphone"], Titles(new AudioDraft(Saved(d)), In));
        d.Remove(Out, 0); d.Remove(Out, 0);
        var text = Saved(d);
        Assert.DoesNotContain("\"outputs\"", text);
        Assert.Contains("\"communications\"", text);
        using var parsed = JsonDocument.Parse(text);
    }

    [Fact]
    public void AnEmptyOrMissingFileGivesADraftThatCanBeSaved() {
        foreach (var file in new[] { null, "" }) {
            var d = new AudioDraft(file);
            d.Add(Out, "Speakers");
            Assert.Equal("=Speakers", new AudioDraft(ConfigPatch.SetAudio(d, file)).Entries(Out)[0].Match);
        }
    }

    [Fact]
    public void AddingWritesTheExactNameUnlessTwoDevicesShareIt() {
        AudioDevice one = new("Speakers (Example Device)", "{0}.a", AudioTransport.Usb), other = new("speakers (example device)", "{0}.b", AudioTransport.Usb),
                    alone = new("Altavoces (Example \"Headset\")", "{0}.c", AudioTransport.Bluetooth);
        AudioDevice[] present = [one, other, alone];
        var d = new AudioDraft("{}");
        d.Add(Out, alone, present);
        d.Add(Out, other, present);
        Assert.Equal("=Altavoces (Example \"Headset\")", d.Entries(Out)[0].Match);
        Assert.Null(d.Entries(Out)[1].Match);
        Assert.Equal("{0}.b", d.Entries(Out)[1].Uid);
        Assert.Equal("speakers (example device)", AudioSetup.Title(d.Entries(Out)[1], 1));
        Assert.Empty(d.Problems());
        // Each written entry names exactly the device that was picked.
        var reports = AudioPriority.Report(Out, d.Entries(Out), new AudioWorld { Outputs = present });
        Assert.Equal(["{0}.c", "{0}.b"], reports.Select(r => r.Device!.Uid));
        // The one taken by uid is no longer offered; its namesake still is.
        Assert.Equal(["{0}.a"], AudioSetup.Addable(present, d.Entries(Out)).Select(x => x.Uid));
    }

    [Fact]
    public void TheClickDecidesFromTheDevicesThereThen() {
        AudioDevice chosen = new("Mic", "a", AudioTransport.Usb), namesake = new("mic", "b", AudioTransport.Usb);
        var d = new AudioDraft("{}");
        Assert.False(d.AddChosen(In, chosen.Uid, [namesake]));   // unplugged while the menu was open
        Assert.False(d.AnyChanged);
        Assert.False(d.Touched);
        Assert.True(d.AddChosen(In, chosen.Uid, [chosen, namesake]));   // a namesake arrived: by uid
        Assert.Equal("a", d.Entries(In)[0].Uid);
        Assert.Null(d.Entries(In)[0].Match);
        Assert.True(d.AddChosen(Out, chosen.Uid, [chosen]));
        Assert.Equal("=Mic", d.Entries(Out)[0].Match);
    }

    [Fact]
    public void AnExactNameThatTwoDevicesShareStillOffersBoth() {
        AudioDevice[] present = [new("Mic", "a", AudioTransport.Usb), new("Mic", "b", AudioTransport.Usb)];
        var list = new AudioDraft("""{ "audio": { "inputs": [ { "match": "=Mic" } ] } }""").Entries(In);
        Assert.Equal(2, AudioSetup.Addable(present, list).Count);
        Assert.Equal("Mic (1 of 2)", AudioSetup.AddTitle(present[0], present, "b"));
        Assert.Equal("Mic (2 of 2, the default now)", AudioSetup.AddTitle(present[1], present, "b"));
    }

    [Fact]
    public void TheUsbPrerequisiteChangesOnlyWhenUsb() {
        var d = new AudioDraft(Example);
        d.SetUsb(In, 0, "abcd:ef01");
        d.SetUsb(In, 2, "abcd:ef01");
        var back = new AudioDraft(Saved(d));
        Assert.Equal(["abcd:ef01"], back.Entries(In)[0].When!.Usb!);
        Assert.Equal("open", back.Entries(In)[0].When!.Lid);
        Assert.Equal("Desk Computer", back.Entries(In)[0].When!.Host);
        Assert.Equal(["abcd:ef01"], back.Entries(In)[2].When!.Usb!);
        d.SetUsb(In, 2, null);
        Assert.Null(d.Entries(In)[2].When);
        Assert.DoesNotContain("when", d.Rows(In)[2].Raw);
        d.SetUsb(In, 0, null);
        Assert.Null(d.Entries(In)[0].When!.Usb);
        Assert.Equal("open", d.Entries(In)[0].When!.Lid);
    }

    [Fact]
    public void StatusesAndProblems() {
        var world = new AudioWorld { Inputs = [new("Internal Microphone", "internal", AudioTransport.BuiltIn)] };
        var view = AudioSetup.Rows(new AudioDraft("""{ "audio": { "inputs": [ { "match": "Internal" }, { "match": "Headset" } ] } }"""), In, new AudioPageState(world, [], "internal", null));
        Assert.Equal(["In use", "Skipped: no live input device matches"], view.Select(v => v.Status!.Text));
        Assert.Equal(["Now: Internal Microphone", "Now: no matching device"], view.Select(v => v.Now));
        // With a problem in the block nothing is applied, so no status; a mistake in communications counts too.
        foreach (var bad in new[] { """{ "audio": { "inptus": [], "inputs": [ { "match": "A" } ] } }""",
                                    """{ "audio": { "communications": 5, "inputs": [ { "match": "A" } ] } }""",
                                    """{ "audio": { "communications": { "inputs": [ {} ] }, "inputs": [ { "match": "A" } ] } }""" }) {
            var d = new AudioDraft(bad);
            Assert.Null(d.Problem);
            Assert.Single(d.Problems());
            Assert.Null(AudioSetup.Rows(d, In, AudioPageState.Empty)[0].Status);
        }
    }

    [Fact]
    public void ABlockWithAWrongTypeIsNeverEdited() {
        foreach (var text in new[] { """{ "audio": 5 }""", """{ "audio": { "inputs": "x" } }""", """{ "audio": { "outputs": [ { "match": 3 } ] } }""",
                                     """{ "audio": { "inputs": [] }, "Audio": { "inputs": [] } }""" }) {
            var d = new AudioDraft(text);
            Assert.NotNull(d.Problem);
            d.Add(In, "X");
            Assert.False(d.AnyChanged);
        }
    }

    [Fact]
    public void TheBlockUnderAnotherCaseIsEditedWhereItIs() {
        var text = """{ "Audio": { "inputs": [ { "match": "=A" } ] } }""";
        var d = new AudioDraft(text);
        d.Add(In, "B");
        var saved = ConfigPatch.SetAudio(d, text);
        Assert.StartsWith("{ \"Audio\":", saved);
        Assert.Equal(2, Config.Parse(saved).cfg.Audio!.Inputs!.Length);
    }

    [Fact]
    public void CrLfFilesStayCrLf() {
        var text = Example.ReplaceLineEndings("\r\n");
        var d = new AudioDraft(text);
        d.Move(In, 1, -1);
        var saved = ConfigPatch.SetAudio(d, text);
        Assert.DoesNotContain("\n", saved.Replace("\r\n", ""));
    }

    [Fact]
    public void CommentsAndRepeatedKeysRefuseTheSaveBeforeAnythingElse() {
        var commented = "{ // keep me\n \"audio\": { \"inputs\": [ { \"match\": \"=A\" }, { \"match\": \"=B\" } ] } }";
        var d = new AudioDraft(commented);
        Assert.Equal(2, d.Rows(In).Count);
        d.Move(In, 0, 1);
        Assert.Throws<InvalidDataException>(() => ConfigPatch.SetAudio(d, commented));
        Assert.Throws<InvalidDataException>(() => ConfigPatch.SaveText([new(["source"], "off")], d, commented));
        d.Move(In, 0, 1);   // undone, but touched: other pages' changes would still drop the comments
        Assert.False(d.AnyChanged);
        Assert.Throws<InvalidDataException>(() => ConfigPatch.SaveText([new(["source"], "off")], d, commented));
        Assert.Null(ConfigPatch.SaveText([], d, commented));   // nothing to write, nothing to refuse
        Assert.Throws<InvalidDataException>(() => ConfigPatch.CheckAudioEditable("""{ "audio": { "inputs": [], "inputs": [] } }"""));
        Assert.Throws<InvalidDataException>(() => ConfigPatch.SaveText([], Added(), "  "));
        static AudioDraft Added() { var a = new AudioDraft(); a.Add(In, "A"); return a; }
    }

    [Fact]
    public void ASaveWithOtherPagesChangesKeepsTheAudioBlocksText() {
        var untouched = ConfigPatch.SaveText([new(["source"], "off")], new AudioDraft(Example), Example)!;
        Assert.Equal(Block(Example), Block(untouched));
        Assert.Equal("off", Config.Parse(untouched).cfg.Source);
        var d = new AudioDraft(Example);
        d.Remove(In, 1);
        var both = ConfigPatch.SaveText([new(["source"], "off")], d, Example)!;
        Assert.Equal(Block(ConfigPatch.SetAudio(d, Example)), Block(both));
        Assert.Equal("off", Config.Parse(both).cfg.Source);
        Assert.Null(ConfigPatch.SaveText([], new AudioDraft(Example), Example));
        // Emptied lists leave no block behind, with other changes too.
        var plain = """{ "audio": { "inputs": [ { "match": "=A" } ] }, "source": "sun", "location": { "latitude": 1, "longitude": 2 } }""";
        var empty = new AudioDraft(plain);
        empty.Remove(In, 0);
        Assert.DoesNotContain("audio", ConfigPatch.SaveText([new(["source"], "off")], empty, plain));

        static string Block(string text) {
            using var doc = JsonDocument.Parse(text);
            return doc.RootElement.GetProperty("audio").GetRawText();
        }
    }

    [Fact]
    public void UseTheFilesForOneListKeepsTheOthersEdits() {
        var basis = """{ "audio": { "inputs": [ { "match": "=A" }, { "match": "=B" } ], "outputs": [ { "match": "=X" }, { "match": "=Y" } ] } }""";
        var d = new AudioDraft(basis);
        d.Move(In, 0, 1); d.Move(Out, 0, 1);
        var file = basis.Replace("=B", "=C");
        Assert.Equal(["Audio inputs"], ConfigPatch.Conflicts([], basis, file, false, d.ChangedKeys).Select(c => c.Label));
        d.UseFile(["inputs"], file);
        Assert.Equal(["outputs"], d.ChangedKeys);
        Assert.Equal(["=A", "=C"], d.Entries(In).Select(e => e.Match!));
        d.UseFile(["inputs"], """{ "audio": 5 }""");
        Assert.NotNull(d.FileProblem);
        Assert.Equal(["=Y", "=X"], d.Entries(Out).Select(e => e.Match!));
        Assert.Throws<InvalidDataException>(() => ConfigPatch.SetAudio(d, basis));
    }

    [Fact]
    public void AudioConflictsStayOutOfResolve() {
        var conflicts = ConfigPatch.Conflicts([], """{ "audio": { "inputs": [] } }""", """{ "audio": { "inputs": [ { "match": "a" } ] } }""", false, ["inputs"]);
        Assert.True(conflicts.Single().Audio);
        List<ConfigChange> changes = [new(["source"], "off")];
        Assert.Equal(changes, ConfigPatch.Resolve(changes, conflicts, keepMine: false));
    }

    [Fact]
    public void UsbDevicesAreNamedByTheDeviceNotItsInterfaces() {
        var list = AudioSetup.UsbDevices([
            (@"USB\VID_1234&PID_5678&MI_00\1", "Interface"), (@"USB\VID_1234&PID_5678\X", " Example Mixer "),
            (@"USB\VID_ABCD&PID_EF01\X", null), (@"USB\ROOT_HUB30\4", "Root hub")]);
        Assert.Equal([new("1234:5678", "Example Mixer"), new("abcd:ef01", "USB device")], list);
    }
}
