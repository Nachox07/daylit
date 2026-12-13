using System.Text.Json.Nodes;
using Daylit;
using Xunit;

namespace Daylit.Tests;

/// What Settings' Save does with a file that changed under it, on a real file: the form's changes are found, compared with what the file
/// holds now, and written onto it in one go (the shared cases in tests/parity/config-edit.json cover the rules; these run it on disk).
public class SettingsPatchTests {
    static SettingsEdit.Monitor Mon(string name, string match, int day = 70) => new(name, match, name, day, 40, 20);
    static SettingsEdit Edit(params SettingsEdit.Monitor[] mons) => new("off", null, null, mons);

    static (List<string> conflicts, JsonObject saved) Save(string file, SettingsEdit loaded, SettingsEdit edit, string baseline, bool keepMine = false) {
        var now = File.ReadAllText(file);
        var changes = ConfigPatch.Changes(loaded, edit, baseline);
        var conflicts = ConfigPatch.Conflicts(changes, baseline, now, usbDirty: false);
        File.WriteAllText(file, ConfigPatch.ApplyChanges(ConfigPatch.Resolve(changes, conflicts, keepMine), now));
        return (conflicts.Select(c => c.Text).ToList(), JsonNode.Parse(File.ReadAllText(file))!.AsObject());
    }

    [Fact]
    public void AnEditOfAMonitorThatWasUnpluggedIsWrittenAndTheFilesOtherChangeStays() {
        var file = Path.GetTempFileName();
        try {
            File.WriteAllText(file, """{"source":"off","custom":1,"monitors":[{"match":"Dell","day":70,"night":35}]}""");
            var r = Save(file, Edit(Mon("Dell U2720Q", "Dell")), Edit(Mon("Dell U2720Q", "Dell", 80)), """{"source":"off","monitors":[{"match":"Dell","day":70,"night":20}]}""");
            Assert.Empty(r.conflicts);
            Assert.Equal(1, (int)r.saved["custom"]!);
            var m = r.saved["monitors"]!.AsArray()[0]!.AsObject();
            Assert.Equal(80, (int)m["day"]!);
            Assert.Equal(35, (int)m["night"]!);   // the file's change, not the form's stale 20
        } finally { File.Delete(file); }
    }

    [Fact]
    public void AMoreSpecificEntryAddedMeanwhileIsAskedAboutAndTheValuesStayWhereTheyWereMade() {
        const string baseline = """{"source":"off","monitors":[{"match":"Dell","day":70}]}""";
        const string changed = """{"source":"off","monitors":[{"match":"Dell","day":70},{"match":"U2720Q","day":50}]}""";
        var loaded = Edit(Mon("Dell U2720Q", "Dell")); var now = Edit(Mon("Dell U2720Q", "Dell", 80));
        var f1 = Path.GetTempFileName(); var f2 = Path.GetTempFileName();
        try {
            File.WriteAllText(f1, changed); File.WriteAllText(f2, changed);
            var theirs = Save(f1, loaded, now, baseline, keepMine: false);
            Assert.Single(theirs.conflicts);
            Assert.Equal([70, 50], theirs.saved["monitors"]!.AsArray().Select(x => (int)x!["day"]!).ToArray());
            var mine = Save(f2, loaded, now, baseline, keepMine: true);
            Assert.Equal([80, 50], mine.saved["monitors"]!.AsArray().Select(x => (int)x!["day"]!).ToArray());
        } finally { File.Delete(f1); File.Delete(f2); }
    }

    [Fact]
    public void ANumberTheUserDidNotTouchKeepsItsExactText() {
        var text = """{"monitors":[{"match":"A","day":62.7500}],"tuning":{"brightness":{"sunDay":12.3400}}}""";
        var s = ConfigPatch.ApplyChanges([new ConfigChange(["turnOffTarget"], JsonValue.Create("Dell"))], text);
        Assert.Contains("62.7500", s);
        Assert.Contains("12.3400", s);
    }

    [Theory]
    [InlineData("Dell U2720Q", "Dell U2720QX")]
    [InlineData("Dell X1", "Foo Y1 X1")]
    [InlineData("LG 27UP850", "Dell U2720Q")]
    public void NoNewEntryTakesAnotherDisplayOver(string a, string b) {
        string[] names = [a, b];
        var m = MonitorMatch.NewEntryMatches(names, []);
        for (int j = 0; j < names.Length; j++)
            Assert.Equal(j, MonitorMatch.Best(names[j], m.Select(x => (string?)x)));
    }

    // The review's scenarios: explicit operations, nothing synthesized.

    static (List<string> conflicts, JsonObject saved) Run(string baseline, SettingsEdit loaded, SettingsEdit edit, bool keepMine = false, bool usbDirty = false, string? current = null) {
        var now = current ?? baseline;
        var changes = ConfigPatch.Changes(loaded, edit, baseline);
        var conflicts = ConfigPatch.Conflicts(changes, baseline, now, usbDirty);
        return (conflicts.Select(c => c.Text).ToList(), JsonNode.Parse(ConfigPatch.ApplyChanges(ConfigPatch.Resolve(changes, conflicts, keepMine), now))!.AsObject());
    }
    static JsonObject Entry(JsonObject r, int i = 0) => r["monitors"]!.AsArray()[i]!.AsObject();

    [Fact]
    public void ClearingOptionalMonitorValuesRemovesThem() {
        var file = """{"monitors":[{"match":"Dell","day":70,"contrast":60,"warmth":40,"warmthNightOnly":true,"softwareDim":true}]}""";
        var m = Mon("Dell U2720Q", "Dell") with { ContrastEditable = true, Contrast = null, WarmthEditable = true, Warmth = null, SoftwareDimEditable = true, SoftwareDim = false };
        var e = Entry(Run(file, Edit(Mon("Dell U2720Q", "Dell")), Edit(m)).saved);
        Assert.Null(e["contrast"]); Assert.Null(e["warmth"]); Assert.Null(e["warmthNightOnly"]); Assert.Null(e["softwareDim"]);
        Assert.Equal(70, (int)e["day"]!);
    }

    [Fact]
    public void ColorProfileRemovalReachesTheFile() {
        var file = """{"monitors":[{"match":"Dell","colorProfile":"sRGB"}]}""";
        var loadedMon = Mon("Dell U2720Q", "Dell") with { ColorProfile = "sRGB" };
        var m = loadedMon with { ColorEditable = true, ColorProfile = null };
        Assert.Null(Entry(Run(file, Edit(loadedMon), Edit(m)).saved)["colorProfile"]);
    }

    [Fact]
    public void AUsbSelectionChangedInTheFileUnderUsbEditsIsAConflict() {
        var r = Run("""{"usbSwitch":{"devices":["046d:085c"]}}""", Edit(), Edit(), usbDirty: true, current: """{"usbSwitch":{"devices":["0fd9:0070"]}}""");
        Assert.Single(r.conflicts);
    }

    [Fact]
    public void ClearingEverythingTheWindowShowsKeepsTheHiddenHomeAssistantKeys() {
        var file = """{"source":"homeAssistant","homeAssistant":{"url":"http://ha.local:8123","tokenName":"mine","push":false},"tuning":{"brightness":{"sunDay":20},"future":1}}""";
        var l = new SettingsEdit("homeAssistant", null, null, [], HaUrl: "http://ha.local:8123", Tuning: new Dictionary<string, double> { ["brightness.sunDay"] = 20 });
        var r = Run(file, l, Edit()).saved;
        var ha = r["homeAssistant"]!.AsObject();
        Assert.Equal("mine", (string)ha["tokenName"]!); Assert.False((bool)ha["push"]!); Assert.False(ha.ContainsKey("url"));
        Assert.Equal(1, (int)r["tuning"]!["future"]!);
    }

    [Fact]
    public void AMonitorConnectedLaterAndNotTouchedIsNotRewritten() {
        var r = Run("""{"monitors":[{"match":"Dell","day":62.75}]}""", Edit(Mon("Dell U2720Q", "Dell", 63)), Edit(Mon("Dell U2720Q", "Dell", 63)), current: """{"monitors":[{"match":"Dell","day":62.75}],"custom":1}""").saved;
        Assert.Equal(62.75, (double)Entry(r)["day"]!); Assert.False(Entry(r).ContainsKey("night"));
    }

    [Fact]
    public void AFileThatLoadedIncompleteIsSavedOnceTheEditsCompleteIt() {
        var r = Run("""{"source":"sun"}""", new SettingsEdit("sun", null, null, []), new SettingsEdit("sun", 40.42, -3.7, [])).saved;
        Assert.Equal(40.42, (double)r["location"]!["latitude"]!);
    }

    [Fact]
    public void TwoEditedMonitorsWhoseEntriesWereReplacedByOneAreBothAskedAboutAndNeitherIsLost() {
        var l = Edit(Mon("Dell U2720Q", "U2720Q"), Mon("Dell U2720QX", "U2720QX"));
        var now = Edit(Mon("Dell U2720Q", "U2720Q", 81), Mon("Dell U2720QX", "U2720QX", 82));
        var r = Run("""{"monitors":[{"match":"U2720Q"},{"match":"U2720QX"}]}""", l, now, keepMine: true, current: """{"monitors":[{"match":"Dell","day":60}]}""");
        Assert.Equal(2, r.conflicts.Count);
        Assert.Equal([60, 81, 82], r.saved["monitors"]!.AsArray().Select(x => (int)x!["day"]!).Order().ToArray());
    }

    [Fact]
    public void AValueWrittenInAnotherCaseIsStillAConflictAndIsReplacedNotDuplicated() {
        // The loader reads "Day" as "day", so a "Day" the file got meanwhile is the newer effective value.
        var baseline = """{"monitors":[{"match":"Dell"}]}""";
        var current = """{"monitors":[{"match":"Dell","Day":55}]}""";
        var r = Run(baseline, Edit(Mon("Dell U2720Q", "Dell")), Edit(Mon("Dell U2720Q", "Dell", 80)), current: current);
        Assert.Single(r.conflicts);
        Assert.Equal(55, (int)Entry(r.saved)["Day"]!);
        var mine = Run(baseline, Edit(Mon("Dell U2720Q", "Dell")), Edit(Mon("Dell U2720Q", "Dell", 80)), keepMine: true, current: current);
        Assert.Equal(80, (int)Entry(mine.saved)["day"]!);
        Assert.False(Entry(mine.saved).ContainsKey("Day"));
    }

    [Fact]
    public void AMonitorConnectedAfterAnExternalChangeIsComparedWithTheFileAtThatMoment() {
        const string opened = """{"monitors":[{"match":"Dell","day":70}]}""";
        const string onDisk = """{"monitors":[{"match":"Dell","day":70,"contrast":60}]}""";
        var loaded = Mon("Dell U2720Q", "Dell");
        var cleared = loaded with { ContrastEditable = true, Contrast = null };
        Assert.Empty(ConfigPatch.Changes(Edit(loaded), Edit(cleared), opened));
        var baseline = ConfigPatch.AdoptEntry("dell", opened, onDisk);
        var fresh = ConfigPatch.Changes(Edit(loaded), Edit(cleared), baseline);
        Assert.Single(fresh);
        Assert.Empty(ConfigPatch.Conflicts(fresh, baseline, onDisk, usbDirty: false));
    }

    [Fact]
    public void WhenTheFileHasADayInTwoCasesTheOneTheLoaderReadsIsTheOneCompared() {
        // The loader takes the last spelling: "Day":55 after "day":70 is the effective 55.
        var baseline = """{"monitors":[{"match":"Dell","day":70}]}""";
        var current = """{"monitors":[{"match":"Dell","day":70,"Day":55}]}""";
        var r = Run(baseline, Edit(Mon("Dell U2720Q", "Dell")), Edit(Mon("Dell U2720Q", "Dell", 80)), current: current);
        Assert.Single(r.conflicts);
        Assert.Contains("55", r.conflicts[0]);
    }

    [Fact]
    public void AChangeInsideDuplicateCaseVariantParentsKeepsTheOtherSpellingsKeys() {
        var file = """{"homeAssistant":{"tokenName":"a"},"HomeAssistant":{"url":"http://x:1","push":false}}""";
        var l = new SettingsEdit("off", null, null, [], HaUrl: "http://x:1"); var e = new SettingsEdit("off", null, null, []);
        var saved = Run(file, l, e).saved;
        Assert.Equal("a", (string)saved["homeAssistant"]!["tokenName"]!);
        Assert.False((bool)saved["HomeAssistant"]!["push"]!);
        Assert.False(saved["HomeAssistant"]!.AsObject().ContainsKey("url"));
    }

    [Theory]
    [InlineData("NaN")]
    [InlineData("Infinity")]
    [InlineData("-Infinity")]
    public void ANonFiniteNumberIsNotANumber(string text) => Assert.Null(SettingsRule.ParseNumber(text));

    [Fact]
    public void NothingChosenAfterTryingSunStaysNothingWhenCoordinatesAreSaved() {
        var file = Path.GetTempFileName();
        try {
            File.WriteAllText(file, "{}");
            var r = Save(file, Edit(), new SettingsEdit("off", 40.4, -3.7, []), "{}");
            Assert.Equal("off", (string)r.saved["source"]!);   // without it the loader would infer the sun from the location
        } finally { File.Delete(file); }
    }

    [Fact]
    public void AFileWhoseEffectiveSourceIsSunNeedsNoExplicitSourceForALocationEdit() {
        const string text = """{"location":{"latitude":40.4,"longitude":-3.7}}""";
        var loaded = new SettingsEdit("sun", 40.4, -3.7, []);
        var f1 = Path.GetTempFileName(); var f2 = Path.GetTempFileName();
        try {
            File.WriteAllText(f1, text); File.WriteAllText(f2, text);
            Assert.Null(Save(f1, loaded, new SettingsEdit("sun", 41, -3.7, []), text).saved["source"]);
            Assert.Equal("off", (string)Save(f2, loaded, new SettingsEdit("off", 40.4, -3.7, []), text).saved["source"]!);
        } finally { File.Delete(f1); File.Delete(f2); }
    }

    [Fact]
    public void EditingOneCoordinateWritesBothSoSaveMineRecreatesTheWholeLocation() {
        const string baseline = """{"source":"off","location":{"latitude":40.4,"longitude":-3.7}}""";
        var file = Path.GetTempFileName();
        try {
            File.WriteAllText(file, """{"source":"off"}""");
            var r = Save(file, new SettingsEdit("off", 40.4, -3.7, []), new SettingsEdit("off", 41, -3.7, []), baseline, keepMine: true);
            var loc = r.saved["location"]!.AsObject();
            Assert.Equal(41, (double)loc["latitude"]!);
            Assert.Equal(-3.7, (double)loc["longitude"]!);
        } finally { File.Delete(file); }
    }

    [Fact]
    public void EditingLatitudeKeepsTheFilesOwnLongitudeNumber() {
        const string baseline = """{"source":"off","location":{"latitude":40.416775,"longitude":-3.703790}}""";
        var loaded = new SettingsEdit("off", 40.42, -3.7, []); var e = new SettingsEdit("off", 51.48, -3.7, []);
        var f1 = Path.GetTempFileName(); var f2 = Path.GetTempFileName();
        try {
            File.WriteAllText(f1, baseline);
            File.WriteAllText(f2, """{"source":"off","location":{"latitude":40.416775,"longitude":-3.70001}}""");
            Assert.Equal(-3.70379, (double)Save(f1, loaded, e, baseline).saved["location"]!["longitude"]!);
            Assert.Equal(-3.70001, (double)Save(f2, loaded, e, baseline).saved["location"]!["longitude"]!);
        } finally { File.Delete(f1); File.Delete(f2); }
    }
}
