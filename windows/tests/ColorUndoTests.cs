using System.Runtime.InteropServices;
using Xunit;

namespace Daylit.Tests;

public class ColorUndoTests {
    [Fact] public void EnumTypeMatchesTheWindowsHeaderLayout() =>
        // ENUMTYPEW: 18 numbers after the device name, which sits after three numbers and padding: 96 bytes on x64, 88 on x86.
        Assert.Equal(IntPtr.Size == 8 ? 96 : 88, Marshal.SizeOf<EnumType>());

    [Fact] public void UndoRecordsSurviveAFileRoundTrip() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "nested", "color-undo.json");
        var records = new Dictionary<string, ColorUndoRecord> {
            [@"\\?\DISPLAY#DEL41B1#1"] = new() { DefaultWas = "a.icm", Last = "b.icm", Added = ["b.icm"], PerUserTurnedOn = true, Name = "Desk" } };
        Assert.True(ColorUndoStore.Save(path, records));
        var back = ColorUndoStore.Load(path);
        var r = back[@"\\?\display#del41b1#1"];   // device paths are compared without regard to case
        Assert.True(r.PerUserTurnedOn);
        Assert.Equal("a.icm", r.DefaultWas);
        Assert.Equal("b.icm", r.Last);
        Assert.Equal(["b.icm"], r.Added);
        Directory.Delete(dir, true);
    }

    [Fact] public void NoRecordsRemovesTheFile() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "color-undo.json");
        ColorUndoStore.Save(path, new() { ["x"] = new() });
        Assert.True(File.Exists(path));
        ColorUndoStore.Save(path, new());
        Assert.False(File.Exists(path));
        Directory.Delete(dir, true);
    }

    [Fact] public void AFileThatIsNotJsonGivesNoRecords() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "color-undo.json");
        File.WriteAllText(path, "not json");
        Assert.Empty(ColorUndoStore.Load(path));
        Directory.Delete(dir, true);
    }

    /// A fake Windows: the monitor's default, associations, per-user switch and preset, with switches for refusing a step.
    sealed class FakeOs : IColorOs {
        public string? Default; public bool Readable = true, PerUser = true, PerUserAnswers = true;
        public List<string> Assoc = new(); public int? Preset; public bool PresetAnswers = true;
        public bool DisassociateStuck, PerUserStuck, PresetStuck, RefuseDefault, RefuseDisassociate, AssociatedAnswers = true;
        public List<string> Calls = new();
        public (bool Readable, string? Name) CurrentDefault() => (Readable, Default);
        public bool? PerUserOn() => PerUserAnswers ? PerUser : null;
        public bool SetDefault(string file) { Calls.Add("default " + file); if (RefuseDefault) return false; Default = file; return true; }
        public List<string>? Associated() => AssociatedAnswers ? [.. Assoc] : null;
        public bool Disassociate(string file) { Calls.Add("disassociate " + file); if (RefuseDisassociate) return false; if (!DisassociateStuck) Assoc.Remove(file); return true; }
        public bool SetPerUser(bool on) { Calls.Add("peruser " + on); if (!PerUserStuck) PerUser = on; return true; }
        public int? ReadPreset() => PresetAnswers ? Preset : null;
        public bool WritePreset(int v) { Calls.Add("preset " + v); if (!PresetStuck) Preset = v; return true; }
    }

    /// Daylit installed mine.icm (with an association) over orig.icm and sent preset 8 over 5; per-user profiles were already on.
    static ColorUndoRecord Rec() => new() { DefaultWas = "orig.icm", Last = "mine.icm", Added = ["mine.icm"], PresetWas = 5, PresetLast = 8 };
    static FakeOs Os() => new() { Default = "mine.icm", Assoc = ["orig.icm", "mine.icm"], Preset = 8 };

    [Fact] public void RestorePutsEverythingBackAndEmptiesTheRecord() {
        var u = Rec(); var os = Os();
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.True(u.IsEmpty);
        Assert.Equal("orig.icm", os.Default);
        Assert.Equal(["orig.icm"], os.Assoc);
        Assert.Equal(5, os.Preset);
    }

    [Fact] public void RestoreKeepsTheRecordWhenWindowsDidNotShowTheOriginalAfterwards() {
        var u = Rec(); var os = Os(); os.DisassociateStuck = true;
        Assert.NotNull(ColorRestorer.Run(u, os));
        Assert.Equal(["mine.icm"], u.Added);   // not consumed: tried again later
        Assert.False(u.IsEmpty);
    }

    [Fact] public void RestoreKeepsTheRecordWhenTheMonitorCannotBeRead() {
        var u = Rec(); var os = Os(); os.Readable = false;
        Assert.NotNull(ColorRestorer.Run(u, os));
        Assert.DoesNotContain(os.Calls, c => !c.StartsWith("preset"));   // the profile is untouched; the preset part is independent
        Assert.Equal("mine.icm", u.Last);
        Assert.False(u.IsEmpty);
    }

    [Fact] public void RestoreLeavesAProfileTheUserPickedAndDropsTheRecord() {
        var u = Rec(); var os = Os(); os.Default = "theirs.icm"; os.Assoc = ["orig.icm", "mine.icm", "theirs.icm"];
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal("theirs.icm", os.Default);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("default"));
        Assert.True(u.IsEmpty);
    }

    [Fact] public void ARequestedProfileThatNeverShowedIsNotPutBackOver() {
        // Daylit asked for mine.icm, but Windows shows the user's theirs.icm: the record never owned it (Last stays empty).
        var u = new ColorUndoRecord { DefaultWas = "orig.icm", Pending = "mine.icm" }; var os = Os(); os.Default = "theirs.icm";
        Assert.Null(ColorRestorer.Run(u, os, withPreset: false));
        Assert.Equal("theirs.icm", os.Default);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("default"));
    }

    [Fact] public void AWriteStillPendingIsPutBackWhenItShowsTheRequestedProfile() {
        var u = new ColorUndoRecord { DefaultWas = "orig.icm", Pending = "mine.icm" }; var os = Os();
        Assert.Null(ColorRestorer.Run(u, os, withPreset: false));
        Assert.Equal("orig.icm", os.Default);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void RestoreKeepsAnAssociationTheUserMadeTheirDefault() {
        var u = Rec(); u.Added = ["theirs.icm"]; var os = Os(); os.Default = "theirs.icm";
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("disassociate"));
    }

    [Fact] public void RestoreLeavesAPresetTheUserChangedAndDropsTheRecord() {
        var u = Rec(); var os = Os(); os.Preset = 11;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(11, os.Preset);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("preset"));
        Assert.True(u.IsEmpty);
    }

    [Fact] public void ARefusedPresetSendThatLeftTheEarlierOneInPlaceStillRestoresIt() {
        // 5 -> 8 worked; 11 was sent and refused, so the monitor still shows 8, and the record still has 8 as Daylit's.
        var u = Rec(); u.PresetPending = 11; var os = Os();
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
    }

    [Fact] public void RestoreKeepsThePresetWhenTheMonitorDoesNotAnswerOrDoesNotTakeIt() {
        var u = Rec(); var os = Os(); os.PresetAnswers = false;
        Assert.NotNull(ColorRestorer.Run(u, os));
        Assert.Equal(8, u.PresetLast);
        os.PresetAnswers = true; os.PresetStuck = true;
        Assert.NotNull(ColorRestorer.Run(u, os));
        Assert.Equal(8, u.PresetLast);
        os.PresetStuck = false;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void ThePresetIsPutBackWithoutTouchingTheProfile() {
        // Preset-only recovery: no profile work in the record, and the profile part (and so the device key) is never asked for.
        var u = new ColorUndoRecord { PresetWas = 5, PresetLast = 8 }; var os = Os(); os.Readable = false;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void RestoreWithoutThePresetLeavesAChosenPresetAlone() {
        var u = Rec(); var os = Os();
        Assert.Null(ColorRestorer.Run(u, os, withPreset: false));
        Assert.Equal(8, os.Preset);
        Assert.Equal(8, u.PresetLast);
        Assert.False(u.IsEmpty);
    }

    [Fact] public void RestoreWithoutTheProfileLeavesAChosenProfileAlone() {
        var u = Rec(); var os = Os();
        Assert.Null(ColorRestorer.Run(u, os, withProfile: false));
        Assert.Equal("mine.icm", os.Default);
        Assert.Equal(5, os.Preset);
        Assert.Equal("mine.icm", u.Last);
    }

    [Fact] public void ARefusedPutBackLeavesDaylitsProfileAssociatedAndTheRecordIntact() {
        var u = Rec(); var os = Os(); os.RefuseDefault = true;
        Assert.Equal(RestoreKind.Failed, ColorRestorer.RunKind(u, os).Kind);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("disassociate"));
        Assert.Equal("mine.icm", u.Last);
        Assert.Equal(["mine.icm"], u.Added);
    }

    [Fact] public void PerUserProfilesAreTurnedOffAgainWhateverTheProfileShows() {
        // Daylit turned per-user on; the user has since picked their own default. The switch is still Daylit's to undo.
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm" }; var os = Os(); os.Default = "theirs.icm";
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.False(os.PerUser);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void AFailedPerUserResetIsStillOwedOnTheNextTry() {
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm" }; var os = Os(); os.PerUserStuck = true;
        Assert.Equal(RestoreKind.Failed, ColorRestorer.RunKind(u, os).Kind);
        os.Default = "system.icm";   // removing Daylit's profile exposed another one: not a "manual change"
        Assert.True(u.PerUserTurnedOn);
        os.PerUserStuck = false;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.False(os.PerUser);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void ThePerUserQueryFailingKeepsTheRecord() {
        var u = new ColorUndoRecord { PerUserTurnedOn = true }; var os = Os(); os.PerUserAnswers = false;
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os).Kind);
        Assert.True(u.PerUserTurnedOn);
    }

    [Fact] public void AnAssociationThatIsAlreadyGoneCountsAsRemoved() {
        var u = Rec(); var os = Os(); os.Assoc = ["orig.icm"];   // a previous try removed it, then the listing failed
        os.RefuseDisassociate = true;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("disassociate"));
        Assert.Empty(u.Added);
    }

    [Fact] public void AnUnreadableAssociationListKeepsTheRecord() {
        var u = Rec(); var os = Os(); os.AssociatedAnswers = false;
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os).Kind);
        Assert.Equal(["mine.icm"], u.Added);
    }

    [Fact] public void ARecordWithAllFieldsSurvivesAFileRoundTrip() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "color-undo.json");
        var r = Rec(); r.Pending = "p.icm"; r.PresetPending = 9; r.PerUserTurnedOn = true; r.Name = "Desk";
        Assert.True(ColorUndoStore.Save(path, new() { ["x"] = r }));
        var back = ColorUndoStore.Load(path)["x"];
        Assert.Equal(5, back.PresetWas);
        Assert.Equal(8, back.PresetLast);
        Assert.Equal(9, back.PresetPending);
        Assert.Equal("p.icm", back.Pending);
        Assert.True(back.PerUserTurnedOn);
        Assert.Equal("Desk", back.Name);
        Directory.Delete(dir, true);
    }

    [Fact] public void OneMonitorsLockDoesNotHoldUpAnother() {
        var locks = new KeyedLocks();
        Assert.Same(locks.For(@"\\?\DISPLAY#A"), locks.For(@"\\?\display#a"));
        Assert.NotSame(locks.For("a"), locks.For("b"));
        bool other = false;
        lock (locks.For("a")) { var t = Task.Run(() => { lock (locks.For("b")) other = true; }); Assert.True(t.Wait(2000)); }
        Assert.True(other);
    }
}
