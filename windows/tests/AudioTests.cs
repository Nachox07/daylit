// Audio device priority. The first two classes are the twins of mac/Tests' AudioPriorityTests and AudioSchedulerTests; the last one
// covers what only Windows has: the roles, the write and its failures, `--mic`, and what Windows reports about devices. Everything
// runs on fakes behind IAudioProvider, IAudioSystem and IAudioDefaultSetter: no test reads or changes a real device.
using System.Text.Json.Nodes;
using Xunit;

namespace Daylit.Tests;

static class Audio {
    public const string Wave3 = "0fd9:0070";
    public static readonly AudioDevice WaveLink = new("Wave Link MicrophoneFX", "wl", AudioTransport.Virtual);
    public static readonly AudioDevice BuiltIn = new("Internal Microphone Array", "bi", AudioTransport.BuiltIn);
    public static readonly AudioDevice AirPodsIn = new("AirPods Pro", "airpods-in", AudioTransport.Bluetooth);
    public static readonly AudioDevice AirPodsOut = new("AirPods Pro", "airpods-out", AudioTransport.Bluetooth);
    public static readonly AudioDevice Sony = new("WH-1000XM5", "sony", AudioTransport.Bluetooth);
    public static readonly AudioDevice Speakers = new("Internal Speakers", "speakers", AudioTransport.BuiltIn);

    public static AudioEntry Match(string match, AudioWhen? when = null, string? name = null) => new() { Match = match, When = when, Name = name };
    public static AudioWorld World(AudioDevice[]? inputs = null, AudioDevice[]? outputs = null, string[]? usb = null, bool lid = false, string host = "Desk PC") =>
        new() { Inputs = inputs ?? [], Outputs = outputs ?? [], Usb = usb ?? [], LidClosed = lid, Host = host };
}

public class AudioPriorityTests {
    static readonly AudioEntry[] Inputs = [
        Audio.Match("=Wave Link MicrophoneFX", new AudioWhen { Usb = [Audio.Wave3] }, "Desk mic"),
        Audio.Match("=Internal Microphone Array"),
        Audio.Match("AirPods"),
    ];
    static readonly AudioEntry[] Outputs = [Audio.Match("AirPods"), Audio.Match("WH-1000XM5")];

    static string? Chosen(AudioDirection d, AudioEntry[] list, AudioWorld w, string? current = null) => AudioPriority.Decide(d, list, w, current).Device?.Uid;
    static string? Chosen(AudioWorld w, string? current = null) => Chosen(AudioDirection.Input, Inputs, w, current);
    static string? In(AudioEntry[] list, AudioWorld w) => Chosen(AudioDirection.Input, list, w);

    [Fact] public void VirtualSourceIsSkippedWhenItsUsbDeviceIsAbsent() =>
        Assert.Equal("bi", Chosen(Audio.World([Audio.WaveLink, Audio.BuiltIn, Audio.AirPodsIn]), "wl"));

    [Fact] public void VirtualSourceIsUsedWhenItsUsbDeviceIsAttached() =>
        Assert.Equal("wl", Chosen(Audio.World([Audio.WaveLink, Audio.BuiltIn], usb: ["0FD9:0070"]), "bi"));

    [Fact] public void LidClosedSkipsTheBuiltInMicrophone() {
        Assert.Equal("airpods-in", Chosen(Audio.World([Audio.BuiltIn, Audio.AirPodsIn], lid: true)));
        Assert.Null(Chosen(Audio.World([Audio.BuiltIn], lid: true)));
    }

    [Fact] public void LidClosedDoesNotSkipBuiltInSpeakers() =>
        Assert.Equal("speakers", Chosen(AudioDirection.Output, [Audio.Match("Speakers")], Audio.World(outputs: [Audio.Speakers], lid: true)));

    [Fact] public void InputsAndOutputsAreDecidedIndependently() {
        var w = Audio.World([Audio.BuiltIn, Audio.AirPodsIn], [Audio.AirPodsOut, Audio.Sony]);
        Assert.Equal("bi", Chosen(w));
        Assert.Equal("airpods-out", Chosen(AudioDirection.Output, Outputs, w));
    }

    [Fact] public void AnInputListNeverReadsOutputDevices() =>
        Assert.Null(In([Audio.Match("Speakers")], Audio.World([Audio.BuiltIn], [Audio.Speakers])));

    [Fact] public void DuplicateNamesAreSkippedWithADiagnostic() {
        var w = Audio.World([Audio.AirPodsIn, Audio.AirPodsIn with { Uid = "airpods-2" }, Audio.BuiltIn]);
        AudioEntry[] list = [Audio.Match("AirPods"), Audio.Match("Microphone Array")];
        var r = AudioPriority.Report(AudioDirection.Input, list, w);
        Assert.False(r[0].Eligible);
        Assert.StartsWith("ambiguous", r[0].Why);
        Assert.Equal("bi", In(list, w));
    }

    [Fact] public void UidNamesOneDeviceAmongDuplicates() =>
        Assert.Equal("airpods-2", In([new AudioEntry { Uid = "airpods-2" }], Audio.World([Audio.AirPodsIn, Audio.AirPodsIn with { Uid = "airpods-2" }])));

    [Fact] public void HostConditionMatchesThisComputerOnly() {
        AudioEntry[] list = [Audio.Match("AirPods", new AudioWhen { Host = "office pc" }), Audio.Match("Microphone Array")];
        Assert.Equal("airpods-in", In(list, Audio.World([Audio.AirPodsIn, Audio.BuiltIn], host: "Office PC")));
        Assert.Equal("bi", In(list, Audio.World([Audio.AirPodsIn, Audio.BuiltIn], host: "Laptop")));
    }

    [Fact] public void LidConditionOpenAndClosed() {
        AudioEntry[] open = [Audio.Match("AirPods", new AudioWhen { Lid = "open" })], closed = [Audio.Match("AirPods", new AudioWhen { Lid = "closed" })];
        Assert.Equal("airpods-in", In(open, Audio.World([Audio.AirPodsIn])));
        Assert.Null(In(open, Audio.World([Audio.AirPodsIn], lid: true)));
        Assert.Equal("airpods-in", In(closed, Audio.World([Audio.AirPodsIn], lid: true)));
    }

    [Fact] public void UsbAllAndUsbAbsentConditions() {
        AudioEntry[] all = [Audio.Match("AirPods", new AudioWhen { UsbAll = ["1111:2222", "3333:4444"] })];
        Assert.Null(In(all, Audio.World([Audio.AirPodsIn], usb: ["1111:2222"])));
        Assert.NotNull(In(all, Audio.World([Audio.AirPodsIn], usb: ["1111:2222", "3333:4444"])));
        AudioEntry[] absent = [Audio.Match("AirPods", new AudioWhen { UsbAbsent = [Audio.Wave3] })];
        Assert.Null(In(absent, Audio.World([Audio.AirPodsIn], usb: [Audio.Wave3])));
        Assert.NotNull(In(absent, Audio.World([Audio.AirPodsIn])));
    }

    [Fact] public void InputAndOutputConditionsNeedAnotherDevicePresent() {
        AudioEntry[] e = [Audio.Match("Krisp", new AudioWhen { Output = "WH-1000XM5" })];
        var krisp = new AudioDevice("Krisp Microphone", "krisp", AudioTransport.Virtual);
        Assert.Null(In(e, Audio.World([krisp], [Audio.Speakers])));
        Assert.Equal("krisp", In(e, Audio.World([krisp], [Audio.Sony])));
        Assert.Equal("krisp", In([Audio.Match("Krisp", new AudioWhen { Input = "AirPods" })], Audio.World([krisp, Audio.AirPodsIn])));
    }

    [Fact] public void AllConditionsMustHold() {
        AudioEntry[] e = [Audio.Match("AirPods", new AudioWhen { Usb = [Audio.Wave3], Lid = "open" })];
        Assert.Null(In(e, Audio.World([Audio.AirPodsIn], usb: [Audio.Wave3], lid: true)));
        Assert.NotNull(In(e, Audio.World([Audio.AirPodsIn], usb: [Audio.Wave3])));
    }

    [Fact] public void HigherEntryBeatsLowerOne() =>
        Assert.Equal(AudioDecision.NoChange("Wave Link MicrophoneFX is already the default"),
                     AudioPriority.Decide(AudioDirection.Input, Inputs, Audio.World([Audio.WaveLink, Audio.AirPodsIn], usb: [Audio.Wave3]), "wl"));

    [Fact] public void NoEligibleEntryChangesNothing() {
        var other = new AudioDevice("Speaker", "s", AudioTransport.Usb);
        Assert.Equal(AudioDecision.NoChange("no entry has an eligible device"), AudioPriority.Decide(AudioDirection.Input, Inputs, Audio.World([other]), "s"));
        Assert.Equal(AudioDecision.NoChange("no entry has an eligible device"), AudioPriority.Decide(AudioDirection.Input, [], Audio.World([Audio.BuiltIn]), null));
    }

    static string? Stay(AudioDirection d, AudioEntry[] list, AudioWorld w, string? current) => AudioPriority.StayLine(d, current, AudioPriority.Report(d, list, w));

    [Fact] public void StayLineGivesEachEntrysReasonWhenNothingIsEligible() =>
        Assert.Equal("audio: input stays on Wave Link MicrophoneFX — nothing else is ready (Desk mic: none of 0fd9:0070 is attached; =Internal Microphone Array: built-in microphone is off while the lid is closed; AirPods: no live input device matches)",
                     Stay(AudioDirection.Input, Inputs, Audio.World([Audio.WaveLink, Audio.BuiltIn], lid: true), "Wave Link MicrophoneFX"));

    [Fact] public void StayLineIsNullWhenAnEntryIsEligibleOrTheListIsEmpty() {
        Assert.Null(Stay(AudioDirection.Input, Inputs, Audio.World([Audio.WaveLink, Audio.BuiltIn], usb: [Audio.Wave3]), "Wave Link MicrophoneFX"));
        Assert.Null(AudioPriority.StayLine(AudioDirection.Output, "AirPods Pro", []));
    }

    [Fact] public void StayLineChangesWhenTheReasonsChange() {
        var a = Stay(AudioDirection.Input, Inputs, Audio.World(lid: true), "X");
        var b = Stay(AudioDirection.Input, Inputs, Audio.World([Audio.BuiltIn], lid: true), "X");
        Assert.NotNull(a);
        Assert.NotEqual(a, b);
    }

    [Fact] public void StayLineWithoutADefaultSaysSo() =>
        Assert.StartsWith("audio: no default output and nothing is ready (", Stay(AudioDirection.Output, Outputs, Audio.World(), null));

    [Fact] public void DecisionAfterItsOwnWriteChangesNothing() {
        var w = Audio.World([Audio.BuiltIn, Audio.AirPodsIn]);
        var d = AudioPriority.Decide(AudioDirection.Input, Inputs, w, "airpods-in").Device!;
        Assert.Null(Chosen(w, d.Uid));
    }

    [Fact] public void ADeviceNeverSatisfiesItsOwnPrerequisite() {
        var krisp = new AudioDevice("Krisp Microphone", "krisp", AudioTransport.Virtual);
        AudioEntry[] e = [Audio.Match("Krisp", new AudioWhen { Input = "Microphone" })];
        Assert.Null(In(e, Audio.World([krisp])));
        Assert.Equal("krisp", In(e, Audio.World([krisp, Audio.BuiltIn])));
        var duplex = new AudioDevice("Headset", "hs", AudioTransport.Usb);
        Assert.Null(Chosen(AudioDirection.Output, [Audio.Match("Headset", new AudioWhen { Output = "Headset" })], Audio.World([duplex], [duplex])));
    }

    [Fact] public void LogLineNamesDirectionAndBothDevices() {
        Assert.Equal("audio: input Wave Link MicrophoneFX → WH-1000XM5 (r)", AudioPriority.LogLine(AudioDirection.Input, "Wave Link MicrophoneFX", Audio.Sony, "r"));
        Assert.Equal("audio: output none → WH-1000XM5 (r)", AudioPriority.LogLine(AudioDirection.Output, null, Audio.Sony, "r"));
    }

    // MARK: config

    static (Config cfg, string? error) Parse(string json) { var (c, e, _) = Config.Parse(json); return (c, e); }
    static List<string> Problems(Config c) => c.Audio is { } a ? AudioPriority.Validate(a) : [];

    [Fact] public void ConfigReadsBothListsAndCommunications() {
        var (c, err) = Parse("""{"audio":{"inputs":[{"name":"Desk mic","match":"=X","when":{"usb":["0fd9:0070"],"lid":"open"}}],"outputs":[{"uid":"abc"}],"communications":{"inputs":[{"match":"y"}]}}}""");
        Assert.Null(err);
        var e = c.Audio!.Inputs![0];
        Assert.Equal(("Desk mic", "=X", "open", "0fd9:0070"), (e.Name!, e.Match!, e.When!.Lid!, e.When.Usb![0]));
        Assert.Equal("abc", c.Audio.Outputs![0].Uid);
        Assert.Equal("y", c.Audio.Communications!.Inputs![0].Match);
        Assert.Empty(Problems(c));
    }

    [Fact] public void MissingAudioMeansNothing() {
        Assert.Null(Parse("{}").cfg.Audio);
        Assert.Null(Parse("""{"audio":null}""").cfg.Audio);
    }

    [Fact] public void UnknownKeysFailTheCheckWithoutDroppingTheConfig() {
        var (c, err) = Parse("""{"source":"off","audio":{"inputs":[{"match":"x","wen":{}, "when":{"usbb":["0fd9:0070"]}}],"extra":1,"communications":{"input":[]}}}""");
        Assert.Null(err);
        Assert.Equal("off", c.Source);
        var p = Problems(c);
        Assert.Equal(4, p.Count);
        foreach (var key in new[] { "unknown key extra", "unknown key wen", "unknown key usbb", "audio.communications has unknown key input" })
            Assert.Contains(p, x => x.Contains(key));
    }

    [Theory]
    [InlineData("""{"inputs":[{"match":"x","when":{"usb":"0fd9:0070"}}]}""")]
    [InlineData("5")]
    [InlineData("""{"outputs":"AirPods"}""")]
    [InlineData("""{"inputs":[{"match":7}]}""")]
    [InlineData("""{"inputs":[null]}""")]
    [InlineData("""{"inputs":[{"match":"x"}],"communications":5}""")]
    [InlineData("""{"inputs":[{"match":"x"}],"communications":{"outputs":[{"when":1}]}}""")]
    public void AMalformedAudioBlockTurnsOnlyAudioOff(string audio) {
        var (c, err) = Parse($$"""{"source":"off","turnOffTarget":"X","audio":{{audio}}}""");
        Assert.Null(err);
        Assert.Equal(("off", "X"), (c.Source!, c.TurnOffTarget!));
        Assert.Contains("audio", Assert.Single(Problems(c)));
        Assert.Null(AudioEngine.Usable(c.Audio));
    }

    [Fact] public void ABadSourceSettingKeepsTheAudioBlock() {
        var (c, err) = Parse("""{"homeAssistant":{"url":"nope"},"audio":{"inputs":[{"match":"x"}]}}""");
        Assert.NotNull(err);
        Assert.NotNull(c.Audio);
    }

    [Fact] public void SavingSettingsKeepsTheAudioBlockAsWritten() {
        var saved = ConfigPatch.SetCheckUpdates(false, """{"audio":{"inputs":[{"match":"x","extra":1}],"communications":{"outputs":[{"uid":"u"}]}}}""");
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse("""{"inputs":[{"match":"x","extra":1}],"communications":{"outputs":[{"uid":"u"}]}}"""), JsonNode.Parse(saved)!["audio"]));
    }

    [Fact] public void ValidationRejectsBadEntries() {
        static int Count(AudioEntry e) => AudioPriority.Validate(new AudioConfig { Inputs = [e] }).Count;
        Assert.Equal(1, Count(new AudioEntry()));
        Assert.Equal(1, Count(new AudioEntry { Match = "x", Uid = "y" }));
        Assert.Equal(1, Count(Audio.Match("  ")));
        Assert.Equal(1, Count(Audio.Match("=")));
        Assert.Equal(1, Count(Audio.Match("x", new AudioWhen { Usb = ["Wave:3"] })));
        Assert.Equal(1, Count(Audio.Match("x", new AudioWhen { UsbAll = [] })));
        Assert.Equal(1, Count(Audio.Match("x", new AudioWhen { Lid = "shut" })));
        Assert.Equal(1, Count(Audio.Match("x", new AudioWhen { Host = " " })));
        Assert.Equal(0, Count(Audio.Match("x", new AudioWhen { Usb = ["0fd9:0070"], UsbAbsent = ["1111:2222"], Input = "a", Output = "b", Lid = "open", Host = "h" })));
    }
}

sealed class FakeAudioProvider : IAudioProvider {
    public AudioWorld W = Audio.World();
    public readonly Dictionary<AudioDirection, string> Defaults = [];
    public AudioWorld World() => W;
    public string? DefaultUid(AudioDirection d) => Defaults.GetValueOrDefault(d);
}

public class AudioSchedulerTests {
    const AudioDirection Input = AudioDirection.Input, Output = AudioDirection.Output;
    static readonly AudioDevice AirPods = new("AirPods", "ap-out", AudioTransport.Bluetooth);
    static readonly AudioDevice UsbSpeakers = new("Speakers", "spk", AudioTransport.Usb);
    static readonly AudioDevice Sony = new("WH-1000XM5", "sony-in", AudioTransport.Bluetooth);
    static readonly AudioDevice Zoom = new("Zoom", "zoom", AudioTransport.Usb);
    static readonly AudioDevice Other = new("Other", "o", AudioTransport.Usb);
    static AudioDevice WaveLink => Audio.WaveLink;
    static AudioDevice BuiltIn => Audio.BuiltIn;
    const string Wave3 = Audio.Wave3;

    readonly FakeAudioProvider sys = new();
    readonly AudioScheduler s;
    public AudioSchedulerTests() => s = new AudioScheduler(sys);

    static AudioConfig Config => new() {
        Inputs = [Audio.Match("=Wave Link MicrophoneFX", new AudioWhen { Usb = [Wave3] }), Audio.Match("=Internal Microphone Array")],
        Outputs = [Audio.Match("AirPods")],
    };
    void World(AudioDevice[]? inputs = null, AudioDevice[]? outputs = null, string[]? usb = null) => sys.W = Audio.World(inputs, outputs, usb);
    void Inputs(params AudioDevice[] d) => sys.W = sys.W with { Inputs = d };
    void Outputs(params AudioDevice[] d) => sys.W = sys.W with { Outputs = d };
    void Usb(params string[] ids) => sys.W = sys.W with { Usb = ids };
    void Defaults(string input, string output) { sys.Defaults[Input] = input; sys.Defaults[Output] = output; }
    static string? Chosen(Dictionary<AudioDirection, AudioDecision> all, AudioDirection d) => all.GetValueOrDefault(d)?.Device?.Uid;

    /// Starts, lets the first decision happen, and returns the clock.
    double Settled() {
        s.Configure(Config, 0);
        s.Due(1);
        return 1;
    }

    [Fact] public void StartDecidesBothListsAfterTheQuietTime() {
        World([BuiltIn], [AirPods]);
        s.Configure(Config, 0);
        Assert.Empty(s.Due(0.5));
        var d = s.Due(1);
        Assert.Equal("bi", Chosen(d, Input));
        Assert.Equal("ap-out", Chosen(d, Output));
        Assert.False(s.HasPending);
    }

    [Fact] public void AnUnrelatedUsbAttachDoesNotOverrideAManualChoice() {
        World([BuiltIn], [AirPods, UsbSpeakers]);
        var t = Settled();
        Defaults("bi", "spk");
        Usb("05ac:024f");
        t += 5; s.Event(AudioEvent.Usb, t);
        Assert.False(s.HasPending);
        Assert.Empty(s.Due(t + 2));
    }

    [Fact] public void ARelevantUsbAttachDecidesOnlyTheListThatUsesIt() {
        World([BuiltIn, WaveLink], [AirPods]);
        var t = Settled();
        Defaults("bi", "ap-out");
        Usb(Wave3);
        t += 5; s.Event(AudioEvent.Usb, t);
        var d = s.Due(t + 1);
        Assert.Equal("wl", Chosen(d, Input));
        Assert.False(d.ContainsKey(Output));
    }

    [Fact] public void AnOutputDeviceChangeLeavesTheInputListAlone() {
        World([BuiltIn], [UsbSpeakers]);
        var t = Settled();
        Outputs(UsbSpeakers, AirPods);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Assert.Equal([Output], s.Due(t + 1).Keys);
    }

    [Fact] public void WakeLooksAtBothListsEvenWhenNothingChanged() {
        World([BuiltIn], [AirPods]);
        var t = Settled();
        Defaults("bi", "ap-out");
        t += 5; s.Event(AudioEvent.Wake, t);
        Assert.Equal(2, s.Due(t + 1).Count);
    }

    [Fact] public void ADefaultThatMovesToADeviceNotSeenYetStartsADecisionThatTheListWins() {
        World([BuiltIn, WaveLink], [AirPods], [Wave3]);
        var t = Settled();
        Defaults("wl", "ap-out");
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Assert.False(s.HasPending);
        Inputs(BuiltIn, WaveLink, Sony);
        sys.Defaults[Input] = "sony-in";
        t += 0.3;
        Assert.False(s.DefaultChanged(Input, "sony-in", t));
        Assert.True(s.HasPending);
        Assert.Empty(s.Due(t + 0.5));
        Assert.Equal("wl", Chosen(s.Due(t + 1), Input));
    }

    [Fact] public void ADefaultThatMovesToADeviceNotSeenYetKeepsAPendingDecisionFromAnotherEvent() {
        World([BuiltIn, WaveLink], [AirPods], [Wave3]);
        var t = Settled();
        Defaults("bi", "ap-out");
        Inputs(BuiltIn); Usb();
        t += 5; s.Event(AudioEvent.Usb, t);
        Assert.True(s.HasPending);
        Inputs(BuiltIn, WaveLink, Sony); Usb(Wave3);
        sys.Defaults[Input] = "sony-in";
        Assert.False(s.DefaultChanged(Input, "sony-in", t + 0.2));
        Assert.True(s.HasPending);
        Assert.Equal("wl", Chosen(s.Due(t + 1.5), Input));
    }

    [Fact] public void ADefaultThatDidNotChangeDoesNotCancelThatDirectionsDecision() {
        World([BuiltIn, WaveLink], [AirPods]);
        Defaults("bi", "ap-out");
        var t = Settled();
        Usb(Wave3);
        t += 5; s.Event(AudioEvent.Usb, t);
        Assert.False(s.DefaultChanged(Input, "bi", t + 0.1));
        Assert.True(s.HasPending);
        Assert.Equal("wl", Chosen(s.Due(t + 1), Input));
    }

    [Fact] public void AHandPickOfADeviceThatAppearedSilentlyLongBeforeStaysManual() {
        World([BuiltIn, WaveLink], [AirPods], [Wave3]);
        Defaults("wl", "ap-out");
        var t = Settled();
        Inputs(BuiltIn, WaveLink, Sony);
        t += 5; s.Refresh(t);
        t += 60;
        sys.Defaults[Input] = "sony-in";
        Assert.False(s.DefaultChanged(Input, "sony-in", t));
        Assert.False(s.HasPending);
        Assert.Empty(s.Due(t + 2));
    }

    [Fact] public void AHandPickOfAnOutputThatAppearedSilentlyInTheOtherDirectionStays() {
        World([BuiltIn, WaveLink], [AirPods], [Wave3]);
        Defaults("wl", "ap-out");
        var t = Settled();
        Outputs(AirPods, UsbSpeakers);
        t += 5; s.Refresh(t);
        t += 60;
        sys.Defaults[Output] = "spk";
        Assert.False(s.DefaultChanged(Output, "spk", t));
        t += 5; s.Event(AudioEvent.Usb, t);
        Assert.Empty(s.Due(t + 2));
    }

    [Fact] public void ADefaultNotificationBeforeTheDeviceListOneAfterALongIdleIsCorrected() {
        World([BuiltIn, WaveLink], [AirPods], [Wave3]);
        Defaults("wl", "ap-out");
        var t = Settled() + 300;
        Inputs(BuiltIn, WaveLink, Sony);
        sys.Defaults[Input] = "sony-in";
        Assert.False(s.DefaultChanged(Input, "sony-in", t));
        t += 0.2; s.Event(AudioEvent.DeviceList, t);
        Assert.Equal("wl", Chosen(s.Due(t + 1.2), Input));
    }

    [Fact] public void AManualPickOfAKnownDeviceSurvivesALaterUnrelatedUsbEvent() {
        World([BuiltIn, WaveLink], [AirPods], [Wave3]);
        Defaults("wl", "ap-out");
        var t = Settled();
        Inputs(BuiltIn, WaveLink, Sony);
        t += 5; s.Refresh(t);
        t += 30;
        sys.Defaults[Input] = "sony-in";
        Assert.False(s.DefaultChanged(Input, "sony-in", t));
        t += 5; Usb(Wave3, "05ac:024f"); s.Event(AudioEvent.Usb, t);
        Assert.Empty(s.Due(t + 2));
    }

    [Fact] public void AnInterveningDefaultChangeBetweenOwnWriteAndAcknowledgementDoesNotCancelALaterDecision() {
        World([BuiltIn, WaveLink], [AirPods, UsbSpeakers], [Wave3]);
        Defaults("bi", "ap-out");
        var t = Settled();
        s.WillWrite(Input, "wl", t);
        Defaults("wl", "spk");
        t += 0.1;
        s.DefaultChanged(Input, "wl", t); s.DefaultChanged(Output, "spk", t);
        t += 1; Usb(); Inputs(BuiltIn); s.Event(AudioEvent.Usb, t);
        Assert.False(s.DefaultChanged(Input, "wl", t + 0.1));
        Assert.True(s.HasPending);
    }

    [Fact] public void ADeviceThatDisconnectsAndReconnectsInOneBurstIsCorrected() {
        World([BuiltIn, WaveLink, Sony], [AirPods], [Wave3]);
        Defaults("wl", "ap-out");
        var t = Settled();
        Inputs(BuiltIn, WaveLink);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Inputs(BuiltIn, WaveLink, Sony);
        t += 0.5; s.Event(AudioEvent.DeviceList, t);
        sys.Defaults[Input] = "sony-in";
        Assert.False(s.DefaultChanged(Input, "sony-in", t + 0.1));
        Assert.Equal("wl", Chosen(s.Due(t + 1.5), Input));
    }

    [Fact] public void ADefaultChangedByHandToAKnownDeviceStaysAManualChoice() {
        World([BuiltIn, WaveLink, Sony], [AirPods], [Wave3]);
        var t = Settled();
        Defaults("wl", "ap-out");
        t += 5;
        sys.Defaults[Input] = "sony-in";
        Assert.False(s.DefaultChanged(Input, "sony-in", t));
        Assert.False(s.HasPending);
        Assert.Empty(s.Due(t + 2));
    }

    [Fact] public void AManualChangeWhilePendingCancelsThatDecision() {
        World([BuiltIn], [UsbSpeakers, Zoom]);
        var t = Settled();
        Defaults("bi", "spk");
        Outputs(UsbSpeakers, Zoom, AirPods);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        sys.Defaults[Output] = "zoom";
        Assert.True(s.DefaultChanged(Output, "zoom", t + 0.1));
        Assert.Empty(s.Due(t + 3));
        Outputs(UsbSpeakers, AirPods, Other);
        t += 10; s.Event(AudioEvent.DeviceList, t);
        Assert.True(s.HasPending);
    }

    [Fact] public void TheSystemsOwnReactionToAnEventDoesNotCancelTheDecision() {
        World([BuiltIn], [UsbSpeakers]);
        var t = Settled();
        Outputs(UsbSpeakers, AirPods);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Assert.False(s.DefaultChanged(Output, "ap-out", t + 0.2));
        Assert.Equal("ap-out", Chosen(s.Due(t + 1), Output));
    }

    [Fact] public void DaylitsOwnWriteIsNotAManualChoiceAndStartsNothing() {
        World([BuiltIn], [UsbSpeakers, AirPods]);
        var t = Settled();
        Outputs(UsbSpeakers, AirPods, Other);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        s.WillWrite(Output, "ap-out", t + 1);
        Assert.False(s.DefaultChanged(Output, "ap-out", t + 1.2));
        Assert.True(s.HasPending);
        Assert.Equal("ap-out", Chosen(s.Due(t + 2), Output));
        Assert.False(s.HasPending);
    }

    [Fact] public void AFlappingDeviceStillDecidesByTheDeadline() {
        World([BuiltIn, WaveLink], []);
        var t = Settled();
        double? decided = null;
        for (int i = 0; i < 40; i++) {
            t += 0.75;
            if (i % 2 == 0) Usb(Wave3); else Usb();
            s.Event(AudioEvent.Usb, t);
            if (s.Due(t).Count > 0) { decided = t; break; }
        }
        Assert.NotNull(decided);
        Assert.True(decided - 1.75 <= AudioScheduler.Deadline + 0.75);
        Assert.True(decided - 1.75 >= AudioScheduler.Deadline, "not before the deadline while events keep coming");
    }

    [Fact] public void AConfigChangeStartsANewWait() {
        World([BuiltIn]);
        s.Configure(Config, 0);
        s.Configure(Config, 7);
        Assert.Empty(s.Due(7.5));
        Assert.NotEmpty(s.Due(8));
    }

    [Fact] public void ACancelledDecisionIsNotBroughtBackByAnUnrelatedEvent() {
        World([BuiltIn], [UsbSpeakers, Zoom]);
        var t = Settled();
        Defaults("bi", "spk");
        Outputs(UsbSpeakers, Zoom, Other);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Assert.True(s.DefaultChanged(Output, "zoom", t + 1));
        t += 3; Usb("05ac:024f"); s.Event(AudioEvent.Usb, t);
        t += 3; s.Event(AudioEvent.Lid, t);
        Assert.False(s.HasPending);
        Assert.Empty(s.Due(t + 5));
    }

    [Fact] public void ADefaultThatDiesLetsTheNextEntryWin() {
        World([BuiltIn, WaveLink], usb: [Wave3]);
        var t = Settled();
        sys.Defaults[Input] = "wl";
        Inputs(BuiltIn);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Assert.Equal("bi", Chosen(s.Due(t + 1), Input));
    }

    // Unplugging the default device: Windows moves the default to another one it already had, in either order with the device event.
    [Theory, InlineData(true), InlineData(false)]
    public void WindowsFallbackFromAGoneDefaultIsNotAManualChoice(bool defaultFirst) {
        World([BuiltIn, WaveLink, Sony], usb: [Wave3]);
        sys.Defaults[Input] = "wl";
        var t = Settled() + 60;
        Inputs(BuiltIn, Sony);
        sys.Defaults[Input] = "sony-in";
        if (defaultFirst) Assert.False(s.DefaultChanged(Input, "sony-in", t));
        s.Event(AudioEvent.DeviceList, t);
        if (!defaultFirst) Assert.False(s.DefaultChanged(Input, "sony-in", t));
        Assert.Equal("bi", Chosen(s.Due(t + 1), Input));
    }

    [Fact] public void TwoRolesThatDisagreeAreNotMistakenForANewDevice() {
        World([BuiltIn, WaveLink, Sony], usb: [Wave3]);
        sys.Defaults[Input] = "wl";
        var t = Settled() + 60;
        var both = AudioScheduler.Current(["sony-in", "wl"])!;   // only the console role picked by hand
        sys.Defaults[Input] = both;
        s.DefaultChanged(Input, both, t);
        Assert.False(s.HasPending);
    }

    [Fact] public void AnUnrelatedEventBeforeTheFirstDecisionDoesNotMakeExistingDevicesNew() {
        World([BuiltIn, WaveLink], []);
        s.Configure(Config, 0);
        s.Event(AudioEvent.Usb, 0.3);
        Assert.True(s.DefaultChanged(Input, "bi", 0.5));
        Assert.False(s.Due(3).ContainsKey(Input));
    }

    [Fact] public void AWriteThatWasNotMarkedAsOwnIsAForeignChange() {
        World([BuiltIn], [UsbSpeakers]);
        var t = Settled();
        Outputs(UsbSpeakers, AirPods, Other);
        t += 5; s.Event(AudioEvent.DeviceList, t);
        Assert.True(s.DefaultChanged(Output, "spk", t + 0.5));
    }

    [Fact] public void ALidChangeAfterWakeIsNotDecidedTwice() {
        sys.W = Audio.World([BuiltIn], lid: true);
        var t = Settled();
        sys.Defaults[Input] = "manual";
        t += 3; s.Event(AudioEvent.Lid, t);
        Assert.False(s.HasPending);
    }

    [Fact] public void NoListsMeansNothingIsEverDecided() {
        World([BuiltIn]);
        s.Configure(null, 0);
        s.Event(AudioEvent.DeviceList, 1); s.Event(AudioEvent.Wake, 2);
        Assert.False(s.HasPending);
        Assert.Empty(s.Due(10));
    }
}

/// Windows as the engine sees it: three roles per direction, and a write that can be refused.
sealed class FakeWindowsAudio : IAudioSystem, IAudioDefaultSetter {
    public AudioWorld W = Audio.World();
    public readonly Dictionary<(AudioDirection, AudioRole), string> Defaults = [];
    public readonly List<(string uid, AudioRole role)> Writes = [];
    public readonly HashSet<AudioRole> Refused = [], Ignored = [];
    public Action? AfterWorld;                   // once, after the next world read: the facts move under a decision
    public Action<AudioRole>? AfterWrite;        // something else acting between two writes
    public AudioWorld World() {
        var w = W;
        var then = AfterWorld; AfterWorld = null; then?.Invoke();
        return w;
    }
    public string? DefaultUid(AudioDirection d, AudioRole r) => Defaults.GetValueOrDefault((d, r));
    public void SetDefault(string uid, AudioRole role) {
        Writes.Add((uid, role));
        if (Refused.Contains(role)) throw new InvalidCastException("no such interface");
        if (Ignored.Contains(role)) return;
        var d = W.Inputs.Any(x => x.Uid == uid) ? AudioDirection.Input : AudioDirection.Output;
        Defaults[(d, role)] = uid;
        AfterWrite?.Invoke(role);
    }
    public void All(AudioDirection d, string uid) { foreach (var r in Enum.GetValues<AudioRole>()) Defaults[(d, r)] = uid; }
}

public class AudioEngineTests {
    const AudioDirection Input = AudioDirection.Input, Output = AudioDirection.Output;
    const AudioRole Console = AudioRole.Console, Multimedia = AudioRole.Multimedia, Communications = AudioRole.Communications;
    static readonly AudioDevice UsbMic = new("Microphone (Example USB Mic)", "mic", AudioTransport.Usb);
    static readonly AudioDevice Virtual = new("Microphone (Example Mixer)", "virtual", AudioTransport.Virtual);
    static readonly AudioDevice Headset = new("Speakers (Example Headset)", "headset", AudioTransport.Bluetooth);
    static readonly AudioDevice Speakers = new("Speakers (Example Desk)", "desk", AudioTransport.Usb);

    readonly FakeWindowsAudio win = new();
    readonly List<string> log = [];
    readonly AudioEngine engine;
    public AudioEngineTests() {
        engine = new AudioEngine(win, win, log.Add);
        win.W = Audio.World([UsbMic, Virtual], [Headset, Speakers]);
        win.All(Input, "virtual"); win.All(Output, "desk");
    }

    static AudioConfig Lists(AudioLists? communications = null) =>
        new() { Inputs = [Audio.Match("Example USB Mic")], Outputs = [Audio.Match("Example Headset")], Communications = communications };

    double Start(AudioConfig c) { engine.Configure(c, 0); engine.Tick(1); return 1; }

    /// Windows sends one default notification per role and per write.
    void Notify(double t) { for (int i = 0; i < win.Writes.Count; i++) engine.DefaultsMaybeChanged(t); }

    [Fact] public void ListsDriveConsoleAndMultimediaAndNeverTouchCommunications() {
        Start(Lists());
        Assert.Equal([("mic", Console), ("mic", Multimedia), ("headset", Console), ("headset", Multimedia)], win.Writes);
        Assert.Equal("virtual", win.DefaultUid(Input, Communications));
        Assert.Equal("desk", win.DefaultUid(Output, Communications));
        Assert.Equal(["audio: input Microphone (Example Mixer) → Microphone (Example USB Mic) (entry 1 \"Example USB Mic\")",
                      "audio: output Speakers (Example Desk) → Speakers (Example Headset) (entry 1 \"Example Headset\")"], log);
    }

    [Fact] public void TheCommunicationsListsDriveOnlyThatRole() {
        Start(new AudioConfig { Communications = new AudioLists { Inputs = [Audio.Match("Example USB Mic")] } });
        Assert.Equal([("mic", Communications)], win.Writes);
        Assert.Equal("audio: communications input Microphone (Example Mixer) → Microphone (Example USB Mic) (entry 1 \"Example USB Mic\")", Assert.Single(log));
    }

    [Fact] public void TheTwoListsAndCommunicationsAreIndependent() {
        Start(Lists(new AudioLists { Outputs = [Audio.Match("Example Desk")] }));
        Assert.Equal("headset", win.DefaultUid(Output, Console));
        Assert.Equal("desk", win.DefaultUid(Output, Communications));
    }

    [Fact] public void OwnWritesStartNothingHoweverManyNotificationsCome() {
        var t = Start(Lists(new AudioLists { Inputs = [Audio.Match("Example USB Mic")] }));
        Notify(t + 0.1);
        Assert.False(engine.HasPending);
        engine.Tick(t + 10);
        Assert.Equal(5, win.Writes.Count);
    }

    [Fact] public void ADefaultChangedByHandIsNotReactedTo() {
        var t = Start(Lists()) + 60;
        Notify(t);
        win.All(Input, "virtual");
        engine.DefaultsMaybeChanged(t);
        Assert.False(engine.HasPending);
        engine.Tick(t + 10);
        Assert.Equal(4, win.Writes.Count);
    }

    [Theory, InlineData(Console), InlineData(Multimedia)]
    public void APickOfOneRoleCancelsThePendingDecision(object picked) {
        var role = (AudioRole)picked;
        var t = Start(Lists()) + 60;
        Notify(t);
        win.W = win.W with { Inputs = [UsbMic, Virtual, Headset with { Uid = "new", Name = "Microphone (Another)" }] };
        engine.Event(AudioEvent.DeviceList, t);
        win.Defaults[(Input, role)] = "virtual";
        engine.DefaultsMaybeChanged(t + 0.2);
        win.Writes.Clear();
        engine.Tick(t + 5);
        Assert.Empty(win.Writes);
    }

    [Fact] public void AChangeMadeJustBeforeTheWriteIsNotOverwritten() {
        // The notification is still queued behind the tick: the default differs from what the tick saw when it started.
        var changing = new ChangingAudio(win);
        var e = new AudioEngine(changing, win, log.Add);
        e.Configure(Lists(), 0);
        changing.Armed = true;
        e.Tick(1);
        Assert.DoesNotContain(win.Writes, w => w.uid == "mic");
    }

    /// Changes the input default right after the scheduler's decision reads the world.
    sealed class ChangingAudio(FakeWindowsAudio inner) : IAudioSystem {
        public bool Armed;
        public AudioWorld World() { var w = inner.World(); if (Armed) { Armed = false; inner.All(AudioDirection.Input, "other"); } return w; }
        public string? DefaultUid(AudioDirection d, AudioRole r) => inner.DefaultUid(d, r);
    }

    [Fact] public void APickStillQueuedWhenTheSettleTimeEndsIsNotOverwritten() {
        var t = Start(Lists()) + 60;
        Notify(t);
        win.Writes.Clear();
        engine.Event(AudioEvent.Wake, t);
        win.All(Input, "virtual");   // picked by hand; its notification has not been handled yet
        engine.Tick(t + 1);
        Assert.Empty(win.Writes);
        engine.DefaultsMaybeChanged(t + 1.1);
        engine.Tick(t + 30);
        Assert.Empty(win.Writes);
    }

    [Fact] public void ARoleChangedBetweenTheTwoWritesIsLeftAlone() {
        var other = UsbMic with { Uid = "other", Name = "Microphone (Other)" };
        win.W = win.W with { Inputs = [UsbMic, Virtual, other] };
        win.All(Output, "headset");
        win.AfterWrite = role => { if (role == Console) win.Defaults[(Input, Multimedia)] = "other"; };
        var t = Start(Lists());
        Assert.Equal([("mic", Console)], win.Writes);
        Notify(t + 0.1); engine.DefaultsMaybeChanged(t + 0.1); engine.Tick(t + 30);
        Assert.Single(win.Writes);
        Assert.Equal("other", win.DefaultUid(Input, Multimedia));
        Assert.Equal("audio: input: the default changed while Daylit was setting Microphone (Example USB Mic); leaving it as it is", Assert.Single(log));
    }

    [Fact] public void ADecisionThatANewerReadNoLongerBacksIsNotWrittenAndIsMadeAgain() {
        var c = new AudioConfig { Inputs = [Audio.Match("Example USB Mic", new AudioWhen { Usb = [Audio.Wave3] }), Audio.Match("Example Spare")] };
        var spare = UsbMic with { Uid = "spare", Name = "Microphone (Example Spare)" };
        win.W = win.W with { Inputs = [UsbMic, Virtual, spare], Usb = [Audio.Wave3] };
        engine.Configure(c, 0);
        win.AfterWorld = () => win.W = win.W with { Usb = [] };   // gone between the decision's read and the write's
        engine.Tick(1);
        Assert.Empty(win.Writes);
        Assert.True(engine.HasPending);
        engine.Tick(1.5);
        Assert.Empty(win.Writes);   // the usual settling
        engine.Tick(2);
        Assert.Equal([("spare", Console), ("spare", Multimedia)], win.Writes);
        Assert.False(engine.HasPending);
    }

    [Theory, InlineData("usb"), InlineData("usbAll"), InlineData("usbAbsent")]
    public void AnUnreadableUsbListSatisfiesNoUsbCondition(string condition) {
        string[] ids = [Audio.Wave3];
        var when = new AudioWhen { Usb = condition == "usb" ? ids : null, UsbAll = condition == "usbAll" ? ids : null, UsbAbsent = condition == "usbAbsent" ? ids : null };
        var c = new AudioConfig { Inputs = [Audio.Match("Example USB Mic", when), Audio.Match("Example Mixer")] };
        win.W = win.W with { Usb = null };
        win.All(Input, "other");
        Start(c);
        Assert.Equal([("virtual", Console), ("virtual", Multimedia)], win.Writes);   // the entry without a USB condition keeps working
        Assert.Contains("audio: input entry 1 \"Example USB Mic\" skipped: the USB devices could not be read", log);
        var mic = AudioEngine.DryRun(win, c);
        Assert.Null(mic["usbAttached"]);
        Assert.Equal("the USB devices could not be read", (string?)mic["inputs"]!["entries"]![0]!["why"]);
        Assert.NotEqual(AudioScheduler.Facts(Input, c.List(Input), win.W), AudioScheduler.Facts(Input, c.List(Input), win.W with { Usb = [] }));
    }

    [Fact] public void ItOnlyWritesTheRoleThatDiffers() {
        win.Defaults[(Input, Console)] = "mic";
        win.All(Output, "headset");
        Start(Lists());
        Assert.Equal([("mic", Multimedia)], win.Writes);
    }

    [Fact] public void OneRoleTakingAndTheOtherNotIsLoggedOnceAndNotRetried() {
        win.Ignored.Add(Multimedia);
        win.All(Output, "headset");
        var t = Start(Lists());
        Notify(t + 0.1); engine.Tick(t + 30);
        Assert.Equal(2, win.Writes.Count);
        Assert.False(engine.HasPending);
        Assert.Equal("audio: input: Microphone (Example USB Mic) is the default for console but not for multimedia (Windows did not keep the change); not retrying", Assert.Single(log));
    }

    [Fact] public void AMissingInterfaceLeavesTheDevicesAloneAndIsLoggedOnce() {
        win.Refused.UnionWith(Enum.GetValues<AudioRole>());
        var t = Start(Lists());
        Assert.Equal("virtual", win.DefaultUid(Input, Console));
        Assert.Equal("desk", win.DefaultUid(Output, Console));
        engine.Event(AudioEvent.Wake, t + 5); engine.Tick(t + 6);
        Assert.Equal("audio: could not set the default device, leaving it alone (no such interface)", Assert.Single(log));
    }

    [Fact] public void AWriteWindowsIgnoresIsNotLoggedAsAChange() {
        win.Ignored.UnionWith(Enum.GetValues<AudioRole>());
        Start(Lists());
        Assert.DoesNotContain(log, l => l.Contains('→'));
        Assert.Equal("audio: could not set the default device, leaving it alone (Windows did not keep the change)", Assert.Single(log));
    }

    [Fact] public void APcWithNoRealMicrophoneLeavesTheDefaultAlone() {
        win.W = Audio.World([Virtual], [Headset]);
        var t = Start(new AudioConfig { Inputs = [Audio.Match("Example USB Mic")] });
        engine.Event(AudioEvent.Wake, t + 5); engine.Tick(t + 6);
        Assert.Empty(win.Writes);
        Assert.Equal("audio: input stays on Microphone (Example Mixer) — nothing else is ready (Example USB Mic: no live input device matches)", Assert.Single(log));
    }

    [Fact] public void NothingIsWrittenBeforeOneSecondOfQuiet() {
        engine.Configure(Lists(), 0);
        win.W = win.W with { Inputs = [UsbMic, Virtual, Virtual with { Uid = "late", Name = "Microphone (Late)" }], Outputs = [Headset, Speakers, Speakers with { Uid = "late-out", Name = "Speakers (Late)" }] };
        engine.Event(AudioEvent.DeviceList, 0.6);
        engine.Tick(0.9); engine.Tick(1.5);
        Assert.Empty(win.Writes);
        engine.Tick(8);
        Assert.NotEmpty(win.Writes);
    }

    [Fact] public void AReloadThatDoesNotChangeTheBlockKeepsAChoiceMadeByHand() {
        var t = Start(Lists()) + 60;
        Notify(t);
        win.All(Input, "virtual");
        engine.DefaultsMaybeChanged(t);
        engine.Configure(Lists(), t + 1);
        Assert.False(engine.HasPending);
        var changed = Lists(); changed.Inputs = [Audio.Match("Example USB Mic", name: "Desk")];
        engine.Configure(changed, t + 2);
        engine.Tick(t + 3);
        Assert.Equal("mic", win.DefaultUid(Input, Console));
    }

    [Fact] public void AnInvalidBlockIsLoggedAndNothingIsManaged() {
        engine.Configure(new AudioConfig { Inputs = [new AudioEntry()] }, 0);
        engine.Tick(5);
        Assert.False(engine.IsOn);
        Assert.Empty(win.Writes);
        Assert.Equal("audio: ignored: config.json: audio.inputs entry 1 needs either match or uid", Assert.Single(log));
    }

    [Fact] public void RemovingTheListsTurnsItOff() {
        var t = Start(Lists());
        engine.Configure(null, t + 1);
        Assert.False(engine.IsOn);
    }

    [Fact] public void MicReportsBothRolesAndCommunicationsAndWritesNothing() {
        win.Defaults[(Input, Multimedia)] = "mic";
        var r = AudioEngine.DryRun(win, Lists(new AudioLists { Inputs = [Audio.Match("Example Mixer")] }));
        Assert.Empty(win.Writes);
        var inputs = r["inputs"]!;
        Assert.Equal("Microphone (Example Mixer)", (string?)inputs["default"]);
        Assert.Equal("Microphone (Example Mixer)", (string?)inputs["roles"]!["console"]);
        Assert.Equal("Microphone (Example USB Mic)", (string?)inputs["roles"]!["multimedia"]);
        Assert.True((bool)inputs["change"]!);   // console still differs
        Assert.Equal("virtual", (string?)inputs["devices"]![1]!["transport"]);
        Assert.False((bool)r["communications"]!["inputs"]!["change"]!);
        Assert.Equal("Microphone (Example Mixer)", (string?)r["communications"]!["inputs"]!["roles"]!["communications"]);
        Assert.StartsWith("no list", (string?)r["communications"]!["outputs"]!["note"]);
        Assert.Null(AudioEngine.DryRun(win, Lists())["communications"]);
    }

    [Theory]
    [InlineData("USB", 4, AudioTransport.Usb)]
    [InlineData("BTHENUM", 5, AudioTransport.Bluetooth)]
    [InlineData("BTHHFENUM", 5, AudioTransport.Bluetooth)]
    [InlineData("ROOT", 4, AudioTransport.Virtual)]
    [InlineData("SWD", 1, AudioTransport.Virtual)]
    [InlineData("HDAUDIO", 4, AudioTransport.BuiltIn)]
    [InlineData("INTELAUDIO", 4, AudioTransport.BuiltIn)]
    [InlineData("HDAUDIO", 9, AudioTransport.Other)]
    [InlineData(null, null, AudioTransport.Other)]
    public void TheTransportComesFromTheEnumerator(string? enumerator, int? formFactor, object expected) =>
        Assert.Equal(expected, AudioPriority.Transport(enumerator, formFactor));

    [Fact] public void UsbIdsComeFromInstanceIds() =>
        Assert.Equal(["1234:5678", "abcd:00ef"], AudioPriority.UsbIds([@"USB\VID_1234&PID_5678&MI_00\6&1&0&0000", @"USB\VID_1234&PID_5678\X",
            @"usb\vid_ABCD&pid_00EF\1", @"USB\ROOT_HUB30\4&1", @"ROOT\MEDIA\0000"]).Order());
}
