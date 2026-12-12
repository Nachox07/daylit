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
    public void AMoreSpecificEntryAddedMeanwhileIsAskedAboutAndTheValuesGoToIt() {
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
            Assert.Equal([70, 80], mine.saved["monitors"]!.AsArray().Select(x => (int)x!["day"]!).ToArray());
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
}
