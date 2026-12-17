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
        public bool DisassociateStuck, PerUserStuck, PresetStuck, RefuseDefault, RefuseDisassociate, SaysNoButRemoves, AssociatedAnswers = true;
        public List<string> Calls = new();
        public (bool Readable, string? Name) CurrentDefault() => (Readable, Default);
        public bool? PerUserOn() => PerUserAnswers ? PerUser : null;
        public bool SetDefault(string file) { Calls.Add("default " + file); if (RefuseDefault) return false; Default = file; return true; }
        public List<string>? Associated() => AssociatedAnswers ? [.. Assoc] : null;
        public bool Disassociate(string file) { Calls.Add("disassociate " + file); if (RefuseDisassociate) return false; if (!DisassociateStuck) Assoc.Remove(file); return !SaysNoButRemoves; }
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

    [Fact] public void RestoreCountsAnAssociationAsRemovedWhenWindowsSaidNoButItIsGone() {
        var u = Rec(); var os = Os(); os.SaysNoButRemoves = true;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Empty(u.Added);
        Assert.True(u.IsEmpty);
        Assert.Equal(["orig.icm"], os.Assoc);
    }

    [Fact] public void RestoreStillReportsAnAssociationWindowsWouldNotRemove() {
        var u = Rec(); var os = Os(); os.RefuseDisassociate = true;
        Assert.Contains("would not remove the association", ColorRestorer.Run(u, os));
        Assert.Equal(["mine.icm"], u.Added);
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

    [Fact] public void ARequestedProfileNotShowingYetIsNeverPutBackOverAnotherProfile() {
        // Daylit asked for mine.icm and a read has not shown it; theirs.icm is showing. Nothing is written, the record waits for a later read.
        var u = new ColorUndoRecord { DefaultWas = "orig.icm", Pending = "mine.icm", PendingAt = DateTime.UtcNow }; var os = Os(); os.Default = "theirs.icm";
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os, withPreset: false).Kind);
        Assert.Equal("theirs.icm", os.Default);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("default"));
        Assert.Equal("mine.icm", u.Pending);
    }

    [Fact] public void AWriteStillPendingIsPutBackWhenItShowsTheRequestedProfile() {
        var u = new ColorUndoRecord { DefaultWas = "orig.icm", Pending = "mine.icm", PendingAt = DateTime.UtcNow }; var os = Os();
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

    [Fact] public void AnUnconfirmedPresetKeepsTheRecordWhileTheMonitorShowsAnEarlierConfirmedValue() {
        // 5 -> 8 -> 5 confirmed, then 8 sent again and not showing yet: Quit reads 5, which is also the last confirmed value.
        var u = new ColorUndoRecord { PresetWas = 5, PresetLast = 5 };
        u.PresetsConfirmed.AddRange([8, 5]);
        u.AfterPresetSend(true, 5, 8, 5, u.BeforePresetSend(5, 8));
        var os = Os(); os.Preset = 5;
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os).Kind);
        Assert.Equal([8], u.PresetPendings);
        Assert.Equal(5, u.PresetWas);
        Assert.False(u.IsEmpty);
        os.Preset = 8;   // it lands later
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void AnEarlierConfirmedPresetOfTheOtherModeReadsAsDaylitsWhenNothingIsPending() {
        var u = new ColorUndoRecord { PresetWas = 5, PresetLast = 11 }; u.PresetsConfirmed.AddRange([8, 11]);
        var os = Os(); os.Preset = 8;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
    }

    [Fact] public void AProfileOfTheOtherModeIsKeptWhileTheNextOneIsPending() {
        var u = new ColorUndoRecord { DefaultWas = "orig.icm", Last = "b.icm", Pending = "c.icm", PendingAt = DateTime.UtcNow };
        u.ProfilesConfirmed.Add("b.icm");
        var os = Os(); os.Default = "b.icm";
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os, withPreset: false).Kind);
        Assert.Equal("c.icm", u.Pending);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("default"));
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

    [Fact] public void PerUserProfilesAreTurnedOffAgainAfterDaylitsProfileIsGone() {
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm" }; var os = Os();
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.False(os.PerUser);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void PerUserProfilesStayOnWhenTheUserPickedTheirOwnProfile() {
        // Daylit turned per-user on and installed mine.icm; the user then picked theirs.icm. Turning per-user off would hide it.
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm" }; var os = Os(); os.Default = "theirs.icm";
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.True(os.PerUser);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("peruser"));
        Assert.True(u.IsEmpty);
    }

    [Fact] public void AFailedPerUserResetIsStillOwedOnTheNextTry() {
        // Per-user was off before, so Daylit's profile stays the default until the switch is turned off: the retry still sees it.
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm" }; var os = Os(); os.PerUserStuck = true;
        Assert.Equal(RestoreKind.Failed, ColorRestorer.RunKind(u, os).Kind);
        Assert.True(u.PerUserTurnedOn);
        os.PerUserStuck = false;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.False(os.PerUser);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void ARetryThatFindsTheUsersNewProfileDropsThePerUserPartAndNeverTurnsItOff() {
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm", ProfileDone = true, AfterOurs = "system.icm" };
        var os = Os(); os.Default = "theirs.icm";   // chosen by the user after the first, failed try
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.True(os.PerUser);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("peruser"));
        Assert.True(u.IsEmpty);
    }

    [Fact] public void ARetryThatStillSeesWhatDaylitLeftBehindTurnsPerUserOff() {
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm", ProfileDone = true, AfterOurs = "system.icm" };
        var os = Os(); os.Default = "system.icm";
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.False(os.PerUser);
    }

    [Fact] public void APresetThatStillShowsTheOriginalWhileOneIsPendingKeepsTheRecord() {
        var u = new ColorUndoRecord { PresetWas = 5 }; u.AfterPresetSend(true, 5, 8, 5, u.BeforePresetSend(5, 8));
        var os = Os(); os.Preset = 5;   // Quit reads the original: the monitor may yet switch to 8
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os).Kind);
        Assert.Equal([8], u.PresetPendings);
        Assert.Equal(5, u.PresetWas);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("preset"));
        Assert.False(u.IsEmpty);
        os.Preset = 8;   // a later read shows it: it is Daylit's
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void APendingValueUnconfirmedAfterSevenDaysIsDropped() {
        var u = new ColorUndoRecord { PresetWas = 5 }; u.AfterPresetSend(true, 5, 8, 5, u.BeforePresetSend(5, 8));
        var os = Os(); os.Preset = 5;
        Assert.Null(ColorRestorer.Run(u, os, now: DateTime.UtcNow.AddDays(8)));
        Assert.True(u.IsEmpty);
        Assert.Equal(5, os.Preset);
    }

    [Fact] public void AProfileThatStillShowsTheOriginalWhileOneIsPendingKeepsTheRecord() {
        var u = new ColorUndoRecord { DefaultWas = "orig.icm", Pending = "mine.icm", Added = ["mine.icm"], PendingAt = DateTime.UtcNow };
        var os = Os(); os.Default = "orig.icm";
        Assert.Equal(RestoreKind.RetryLater, ColorRestorer.RunKind(u, os, withPreset: false).Kind);
        Assert.Equal("mine.icm", u.Pending);
        Assert.Equal(["mine.icm"], u.Added);
        Assert.DoesNotContain(os.Calls, c => c.StartsWith("disassociate") || c.StartsWith("default"));
        os.Default = "mine.icm";   // it landed
        Assert.Null(ColorRestorer.Run(u, os, withPreset: false));
        Assert.Equal("orig.icm", os.Default);
        Assert.True(u.IsEmpty);
    }

    [Fact] public void AProfileWriteThatStillShowsTheOldValueStaysPendingAndAnotherValueIsNotDaylits() {
        var u = new ColorUndoRecord { Pending = "mine.icm" };
        Assert.False(u.AfterProfileWrite("mine.icm", ok: true, shown: "orig.icm", old: "orig.icm"));   // slow monitor: unknown
        Assert.Equal("mine.icm", u.Pending);
        Assert.False(u.AfterProfileWrite("mine.icm", ok: false, shown: null, old: "orig.icm"));        // unreadable: unknown
        Assert.Equal("mine.icm", u.Pending);
        Assert.True(u.AfterProfileWrite("mine.icm", ok: true, shown: "theirs.icm", old: "orig.icm"));
        Assert.Null(u.Pending);
        Assert.Null(u.Last);
        u.Pending = "mine.icm";
        Assert.True(u.AfterProfileWrite("mine.icm", ok: true, shown: "MINE.icm", old: "orig.icm"));
        Assert.Equal("mine.icm", u.Last);
        Assert.Null(u.Pending);
    }

    [Fact] public void ThePerUserQueryFailingKeepsTheRecord() {
        var u = new ColorUndoRecord { PerUserTurnedOn = true, Last = "mine.icm" }; var os = Os(); os.PerUserAnswers = false;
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
        var r = Rec(); r.Pending = "p.icm"; r.PresetPendings.Add(9); r.PerUserTurnedOn = true; r.Name = "Desk";
        Assert.True(ColorUndoStore.Save(path, new() { ["x"] = r }));
        var back = ColorUndoStore.Load(path)["x"];
        Assert.Equal(5, back.PresetWas);
        Assert.Equal(8, back.PresetLast);
        Assert.Equal([9], back.PresetPendings);
        Assert.Equal("p.icm", back.Pending);
        Assert.True(back.PerUserTurnedOn);
        Assert.Equal("Desk", back.Name);
        Directory.Delete(dir, true);
    }

    [Fact] public void ASlowMonitorStillShowingTheOldPresetIsUnknownNotRefused() {
        var u = new ColorUndoRecord();
        bool already = u.BeforePresetSend(5, 8);
        u.AfterPresetSend(wrote: true, shown: 5, sent: 8, original: 5, alreadyPending: already);   // both reads still show 5
        Assert.Equal(5, u.PresetWas);
        Assert.Equal([8], u.PresetPendings);
        Assert.False(u.IsEmpty);
        var os = Os(); os.Preset = 8;   // the monitor got there later
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
    }

    [Fact] public void ARefusalNeverClearsAnEarlierUnconfirmedPreset() {
        var u = new ColorUndoRecord();
        u.AfterPresetSend(true, null, 8, 5, u.BeforePresetSend(5, 8));   // 5 -> 8: no answer afterwards
        bool already = u.BeforePresetSend(8, 11);                          // dark mode reads 8 and sends 11
        u.AfterPresetSend(wrote: false, shown: null, sent: 11, original: 8, alreadyPending: already);
        Assert.Equal(5, u.PresetWas);                                      // the original stays
        Assert.Equal([8], u.PresetPendings);
        Assert.False(u.IsEmpty);
        var os = Os(); os.Preset = 8;
        Assert.Null(ColorRestorer.Run(u, os));
        Assert.Equal(5, os.Preset);
    }

    [Fact] public void ARefusalOfTheOnlyAttemptLeavesNothingBehind() {
        var u = new ColorUndoRecord();
        u.AfterPresetSend(false, null, 8, 5, u.BeforePresetSend(5, 8));
        Assert.True(u.IsEmpty);
    }

    [Fact] public void AConfirmedPresetBecomesDaylitsAndThePendingListClears() {
        var u = new ColorUndoRecord();
        u.AfterPresetSend(true, null, 8, 5, u.BeforePresetSend(5, 8));
        u.AfterPresetSend(true, 11, 11, 8, u.BeforePresetSend(8, 11));
        Assert.Equal(11, u.PresetLast);
        Assert.Empty(u.PresetPendings);
        Assert.Equal(5, u.PresetWas);
    }

    [Fact] public void APresetThatShowsAnotherValueIsNotDaylits() {
        var u = new ColorUndoRecord();
        u.AfterPresetSend(true, 2, 8, 5, u.BeforePresetSend(5, 8));   // the user's own choice, 2, is showing
        Assert.True(u.IsEmpty);
    }

    [Fact] public void AnOldRecordWhereDaylitTurnedPerUserOnIsMigrated() {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var path = Path.Combine(dir, "color-undo.json");
        File.WriteAllText(path, "{\"dev\":{\"PerUserWas\":false,\"DefaultWas\":\"orig.icm\",\"Last\":\"mine.icm\",\"Added\":[\"mine.icm\"]},\"dev2\":{\"PerUserWas\":true,\"DefaultWas\":\"a.icm\",\"Last\":\"b.icm\",\"Added\":[]}}");
        var back = ColorUndoStore.Load(path);
        Assert.True(back["dev"].PerUserTurnedOn);
        Assert.Null(back["dev"].PerUserWas);
        Assert.False(back["dev2"].PerUserTurnedOn);
        var os = Os(); os.Assoc = ["orig.icm", "mine.icm"];
        Assert.Null(ColorRestorer.Run(back["dev"], os));
        Assert.False(os.PerUser);   // the migrated flag turned it off again
        Directory.Delete(dir, true);
    }

    [Fact] public void TwoDisplaysWithTheSameKeyNeverMakeQuitThrow() {
        var labels = QuitHelp.LabelsByKey([("", "One"), ("", "Two"), ("a", "Three")]);
        Assert.Equal("One", labels[""]);
        Assert.Equal("Three", labels["a"]);
    }

    [Fact] public void EveryQuitWaitIsTheSmallerOfItsOwnTimeoutAndTheTimeLeft() {
        var now = new DateTime(2026, 1, 1, 12, 0, 0, DateTimeKind.Utc);
        Assert.Equal(2000, QuitHelp.WaitMs(2000, now.AddSeconds(8), now));
        Assert.Equal(300, QuitHelp.WaitMs(2000, now.AddMilliseconds(300), now));
        Assert.Equal(0, QuitHelp.WaitMs(500, now.AddSeconds(-1), now));   // nothing left: skipped, record kept
    }

    [Fact] public void TheProcessExitWaitSharesQuitsDeadline() {
        var now = new DateTime(2026, 1, 1, 12, 0, 0, DateTimeKind.Utc);
        Assert.Equal(10, QuitHelp.WaitSeconds(10, null, now));
        Assert.Equal(3, QuitHelp.WaitSeconds(10, now.AddSeconds(3), now));
        Assert.Equal(0, QuitHelp.WaitSeconds(10, now.AddSeconds(-1), now));   // the quit already used it all
        Assert.Equal(2, QuitHelp.WaitSeconds(2, now.AddSeconds(5), now));
    }

    [Fact] public void NothingNewStartsOnceTheQuitDeadlineIsReached() {
        var now = new DateTime(2026, 1, 1, 12, 0, 0, DateTimeKind.Utc);
        Assert.False(QuitHelp.Expired(null, now));
        Assert.False(QuitHelp.Expired(now.AddMilliseconds(1), now));
        Assert.True(QuitHelp.Expired(now, now));
        Assert.True(QuitHelp.Expired(now.AddSeconds(-3), now));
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
