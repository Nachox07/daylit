using Xunit;

// Gamma.cs is compiled here without Displays.cs and Win.cs: these are the two types it needs from them.
namespace Daylit {
    sealed class Display {
        public string Gdi = "", DevicePath = ""; public bool Hdr, SharedGdi;
        public string Key => DevicePath;
    }
    static class Log { public static void Write(string msg) { } }
}

namespace Daylit.Tests {
    /// What a handle on a screen name does when Windows moves the names. Code cannot show which of these a real driver does.
    public enum Sem { Pinned, Follows, Invalidated }

    /// A fake display layer: which monitor holds which name, the ramp each monitor holds, and the monitor every ramp was physically set on.
    /// Pinned: a handle stays on the monitor that held the name when it was opened. Follows: it goes to whoever holds the name now.
    /// Invalidated: it stops working once the names have moved since it was opened.
    sealed class FakeRamps : IRampIo {
        public Sem Semantics;
        public Dictionary<string, string> Names = new();            // monitor key -> screen name
        public Dictionary<string, ushort[]> Held = new();           // monitor key -> its ramp
        public List<(string Key, ushort[] Ramp)> Sets = new();      // the physical recipient of every set
        public bool Complete = true;                                // false: the listing skipped a display
        public Action<string, int>? Probe;                          // (event, how many times it happened): a swap can land at any step
        readonly Dictionary<string, int> counts = new();
        int epoch;
        public void Reset() { counts.Clear(); Sets.Clear(); Probe = null; }   // steps are counted from here
        void P(string ev) { counts[ev] = counts.GetValueOrDefault(ev) + 1; Probe?.Invoke(ev, counts[ev]); }
        public List<Display> Active(out bool complete) {
            P("list"); complete = Complete;
            return Names.Select(n => new Display { DevicePath = n.Key, Gdi = n.Value }).ToList();
        }
        string? KeyOf(string gdi) => Names.FirstOrDefault(n => n.Value == gdi).Key;
        public IRampHandle? Open(string gdi) {
            P("open-before");
            if (KeyOf(gdi) is not string k) return null;
            var h = new Handle(this, gdi, k, epoch);
            P("open-after");
            return h;
        }
        public void Swap(string a, string b) { (Names[a], Names[b]) = (Names[b], Names[a]); epoch++; }
        sealed class Handle(FakeRamps f, string gdi, string bound, int opened) : IRampHandle {
            string? Target() => f.Semantics switch { Sem.Pinned => bound, Sem.Follows => f.KeyOf(gdi), _ => opened == f.epoch ? bound : null };
            public bool Read(ushort[] ramp) { f.P("read"); if (Target() is not string t) return false; f.Held[t].CopyTo(ramp, 0); return true; }
            public Gamma.Put Set(ushort[] ramp, out ushort[]? readBack) {
                readBack = null; f.P("set");
                if (Target() is not string t) return Gamma.Put.Error;
                f.Sets.Add((t, (ushort[])ramp.Clone())); f.Held[t] = (ushort[])ramp.Clone();
                f.P("readback");
                if (Target() is not string t2) return Gamma.Put.Error;
                readBack = (ushort[])f.Held[t2].Clone();
                return readBack.SequenceEqual(ramp) ? Gamma.Put.Ok : Gamma.Put.Refused;
            }
            public void Dispose() { }
        }
    }

    [Collection("Gamma")]   // Gamma is static state: these tests run one after the other
    public class GammaTests : IDisposable {
        static ushort[] Ramp(int step) { var r = new ushort[768]; for (int i = 0; i < 768; i++) r[i] = (ushort)((i % 256) * 257 - step * (i % 256)); return r; }
        static readonly ushort[] RampA = Ramp(0), RampB = Ramp(40), RampC = Ramp(20);
        readonly FakeRamps io = new();
        readonly string file = Path.Combine(Path.GetTempPath(), "daylit-gamma-" + Guid.NewGuid().ToString("N") + ".json");
        const string D2 = @"\\.\DISPLAY2", D3 = @"\\.\DISPLAY3";
        public GammaTests() {
            Gamma.File_ = file; Gamma.Io = io; Gamma.Clear();
            io.Names["A"] = D2; io.Names["B"] = D3;
            io.Held["A"] = (ushort[])RampA.Clone(); io.Held["B"] = (ushort[])RampB.Clone();
        }
        public void Dispose() { Gamma.RestoreAll(); Gamma.Clear(); if (File.Exists(file)) File.Delete(file); }
        static Display Cap(string key, string gdi) => new() { DevicePath = key, Gdi = gdi };
        static bool Same(ushort[] a, ushort[] b) => a.SequenceEqual(b);
        Dictionary<string, ushort[]> OnDisk() => File.Exists(file) ? System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, ushort[]>>(File.ReadAllText(file))! : new();
        List<Display> Listing() => io.Active(out _);

        // MARK: basics

        [Theory, InlineData(Sem.Pinned), InlineData(Sem.Follows), InlineData(Sem.Invalidated)]
        public void ADimmedMonitorKeepsItsOwnOriginalAndGetsItBack(Sem sem) {
            io.Semantics = sem;
            var a = Cap("A", D2);
            Assert.Equal(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
            Assert.True(Same(RampA, Gamma.Originals()["A"]));
            Assert.True(Same(RampA, OnDisk()["A"]));
            Assert.True(Gamma.Restore(a));
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
            Assert.False(File.Exists(file));
        }

        [Theory, InlineData(Sem.Pinned), InlineData(Sem.Follows), InlineData(Sem.Invalidated)]
        public void ACaptureThatCarriesTheOldNameAfterASwapIsSentToTheMonitorNotTheName(Sem sem) {
            io.Semantics = sem;
            var staleA = Cap("A", D2);
            io.Swap("A", "B");                                      // DISPLAY2 is B's now
            Assert.Equal(Gamma.Put.Ok, Gamma.Apply(staleA, 0.7));
            Assert.All(io.Sets, s => Assert.Equal("A", s.Key));
            Assert.True(Same(RampA, Gamma.Originals()["A"]));       // never B's ramp as A's original
            Assert.True(Same(RampB, io.Held["B"]));
            Assert.True(Gamma.Restore(staleA));
            Assert.True(Same(RampA, io.Held["A"]));
        }

        // MARK: a swap at every step, under every handle behaviour

        /// Where a swap lands: the step and which time it happens, and whether it swaps back at the very next step (a dock that settles).
        public static IEnumerable<object[]> Swaps() {
            var steps = new (string Ev, int N)[] {
                ("open-before", 1), ("open-after", 1), ("list", 2), ("list", 3), ("read", 1),   // the first read: opening, confirming, reading
                ("read", 2), ("list", 6), ("open-before", 3), ("open-after", 3), ("list", 7), ("list", 8),   // the second read and the install's opening
                ("set", 1), ("readback", 1), ("list", 9) };                                                    // the install and its confirmation
            foreach (var sem in Enum.GetValues<Sem>())
                foreach (var (ev, n) in steps)
                    foreach (var back in new[] { false, true })
                        yield return new object[] { sem, ev, n, back };
        }

        [Theory, MemberData(nameof(Swaps))]
        public void ASwapAtAnyStepNeverSavesAnotherMonitorsRampAsAnOriginal(Sem sem, string ev, int n, bool back) {
            io.Semantics = sem;
            bool undo = false;
            io.Probe = (e, c) => {
                if (undo) { undo = false; io.Swap("A", "B"); return; }
                if (e == ev && c == n) { io.Swap("A", "B"); undo = back; }
            };
            Gamma.Apply(Cap("A", D2), 0.7);
            // Whatever happened, the original kept for A (in memory and in the file) is A's own, and B has none.
            foreach (var held in new[] { Gamma.Originals(), OnDisk() }) {
                Assert.DoesNotContain("B", held.Keys);
                if (held.TryGetValue("A", out var r)) Assert.True(Same(RampA, r));
            }
        }

        [Theory, MemberData(nameof(Swaps))]
        public void ASwapAtAnyStepSendsNoRampToTheWrongMonitorWhereTheNameWasChecked(Sem sem, string ev, int n, bool back) {
            // Two steps cannot be closed from here, whatever the listings say (see the PR text): a swap that swaps back between the
            // listing and the opening of a handle that is pinned or goes by name, and a handle that follows the name once it was confirmed.
            if (ev == "open-before" && back) return;
            if (sem == Sem.Follows && ev == "set") return;
            io.Semantics = sem;
            bool undo = false;
            io.Probe = (e, c) => {
                if (undo) { undo = false; io.Swap("A", "B"); return; }
                if (e == ev && c == n) { io.Swap("A", "B"); undo = back; }
            };
            Gamma.Apply(Cap("A", D2), 0.7);
            Assert.All(io.Sets, s => Assert.Equal("A", s.Key));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void ASwapThatSettlesBackBeforeTheChangeEventIsNotTakenForTheOriginal() {
            // A: dimmed. The names swap and swap back around one read, and no display-change event has reached Gamma yet.
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Semantics = Sem.Follows; io.Held["A"] = (ushort[])RampC.Clone();   // another program changed A's ramp: a real adoption would follow
            io.Reset();
            bool undo = false;
            io.Probe = (e, c) => {
                if (undo) { undo = false; io.Swap("A", "B"); return; }
                if (e == "read" && c == 2) { io.Swap("A", "B"); undo = true; }   // the second read goes through B's ramp
            };
            Assert.False(Gamma.Verify(a));
            Assert.True(Same(RampA, Gamma.Originals()["A"]));                    // two reads differed: nothing adopted
            Assert.Empty(io.Sets);
        }

        // MARK: settling

        [Fact] public void NoOriginalIsTakenWhileTheTopologyIsSettling() {
            var a = Cap("A", D2);
            Gamma.TopologyChanged();
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
            Assert.Empty(io.Sets);
            Assert.Empty(Gamma.Originals());
            Gamma.Settled(Gamma.Generation);
            Assert.Equal(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
            Assert.True(Same(RampA, Gamma.Originals()["A"]));
        }

        [Fact] public void ASettleForAnOlderChangeDoesNotEndTheGapOfANewerOne() {
            var a = Cap("A", D2);
            Gamma.TopologyChanged(); int old = Gamma.Generation;
            Gamma.TopologyChanged();
            Gamma.Settled(old);
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
        }

        [Fact] public void ARampAnotherProgramSetIsNotAdoptedWhileTheTopologyIsSettlingButIsAfterwards() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Held["A"] = (ushort[])RampC.Clone(); io.Sets.Clear();
            Gamma.TopologyChanged();
            Assert.False(Gamma.Verify(a));
            Assert.True(Same(RampA, Gamma.Originals()["A"]));
            Assert.Empty(io.Sets);
            Gamma.Settled(Gamma.Generation);
            Assert.True(Gamma.Verify(a));
            Assert.True(Same(RampC, Gamma.Originals()["A"]));
            Assert.True(Same(RampC, OnDisk()["A"]));
        }

        // MARK: Duplicate mode, incomplete listings

        [Fact] public void TwoMonitorsWithOneNameGetNoGammaIoAndKeepTheirOriginals() {
            var a = Cap("A", D2);
            io.Names["B"] = D2;                                     // Duplicate mode: one name, one ramp
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
            Assert.Empty(io.Sets);
            Assert.Empty(Gamma.Originals());
        }

        [Fact] public void AMonitorThatBecomesSharedKeepsItsOriginalAndIsReconciledAfterTheyAreSeparated() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Names["B"] = D2; io.Sets.Clear();                    // Duplicate mode starts
            Assert.False(Gamma.Restore(a));                         // refused, nothing written
            Assert.Empty(io.Sets);
            Assert.False(Gamma.Installed(a)); Assert.Equal(1.0, Gamma.Applied(a));
            Assert.True(Gamma.IsPending("A"));
            Assert.True(Same(RampA, OnDisk()["A"]));
            Gamma.Reapply(Listing());                                  // still shared: nothing written, nothing dimmed again
            Assert.Empty(io.Sets);
            io.Names["B"] = D3;                                     // separated
            Gamma.Reapply(Listing());
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.All(io.Sets, s => Assert.Equal("A", s.Key));
            Assert.False(Gamma.IsPending("A"));
        }

        [Fact] public void AnIncompleteListingCountsAsNotExclusive() {
            io.Complete = false;
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(Cap("A", D2), 0.7));
            Assert.Empty(io.Sets);
            Assert.Empty(Gamma.Originals());
        }

        // MARK: blocked restores

        [Fact] public void ABlockedRestoreClearsTheDimmingKeepsTheOriginalAndIsNotReinstalledByReapply() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Complete = false; io.Sets.Clear();
            Assert.False(Gamma.Restore(a));
            Assert.Empty(io.Sets);
            Assert.False(Gamma.Installed(a)); Assert.Equal(1.0, Gamma.Applied(a));
            Assert.True(Gamma.IsPending("A"));
            Assert.True(Same(RampA, OnDisk()["A"]));
            io.Complete = true;
            Gamma.Reapply(Listing());                                  // the original goes back; the dimming is not put on again
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.False(Gamma.Installed(a));
            Gamma.Reapply(Listing());
            Assert.True(Same(RampA, io.Held["A"]));
        }

        [Fact] public void ARestoreWhoseNameMovesDuringItWaitsAndGoesBackOnTheMonitorsNewName() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Reset();
            io.Probe = (e, c) => { if (e == "list" && c == 2) { io.Probe = null; io.Swap("A", "B"); } };   // the restore's opening lists once, opens, then lists again: the swap lands between
            io.Semantics = Sem.Pinned;
            Gamma.Restore(a);
            Assert.All(io.Sets, s => Assert.Equal("A", s.Key));
            Assert.True(Same(RampB, io.Held["B"]));
            Gamma.Reapply(Listing());
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        // MARK: pending originals, quit, crash recovery

        [Fact] public void AnOriginalWaitingForItsMonitorIsNotPutOnTheMonitorThatTookItsName() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Names.Remove("A");                                   // unplugged: its original waits
            Gamma.Detach("A", Listing());
            io.Names["A"] = D3; io.Names["B"] = D2;                 // plugged back, names reshuffled
            io.Sets.Clear();
            Gamma.Reapply(Listing());
            Assert.All(io.Sets, s => Assert.Equal("A", s.Key));
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void APendingOriginalGoesBackOnItsOwnMonitorWhenDaylitQuitsEvenWhenTheNamesMoved() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Names.Remove("A"); Gamma.Detach("A", Listing());
            io.Held["A"] = new ushort[768];
            io.Names["A"] = D3; io.Names["B"] = D2;
            Gamma.RestoreAll();
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void AMonitorUnpluggedJustBeforeQuitKeepsItsOriginalInTheFile() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Names.Remove("A");                                   // gone, and the display refresh has not run yet
            io.Sets.Clear();
            Gamma.RestoreAll();
            Assert.Empty(io.Sets);
            Assert.True(Same(RampA, OnDisk()["A"]));
        }

        [Fact] public void ARampLeftByACrashGoesBackOnItsOwnMonitorEvenWhenTheNamesMoved() {
            io.Held["A"] = RampA.Select(v => (ushort)(v * 0.7)).ToArray();
            File.WriteAllText(file, System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ushort[]> { ["A"] = RampA }));
            io.Names["A"] = D3; io.Names["B"] = D2;
            Gamma.RecoverAfterCrash();
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Theory, InlineData(Sem.Pinned), InlineData(Sem.Follows), InlineData(Sem.Invalidated)]
        public void ARampLeftByACrashIsNotPutOnAnotherMonitorWhenTheNamesSwapDuringRecovery(Sem sem) {
            io.Semantics = sem;
            File.WriteAllText(file, System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ushort[]> { ["A"] = RampA }));
            io.Held["A"] = RampA.Select(v => (ushort)(v * 0.7)).ToArray();   // what the crashed run left
            io.Probe = (e, c) => { if (e == "list" && c == 3) { io.Probe = null; io.Swap("A", "B"); } };   // the start's listing is 1, the opening's two are 2 and 3
            Gamma.RecoverAfterCrash();
            Assert.Empty(io.Sets);
            Assert.True(Same(RampB, io.Held["B"]));
            Assert.True(Same(RampA, OnDisk()["A"]));                // still kept for A
            Gamma.Reapply(Listing());                                  // and goes back on A's new name
            Assert.True(Same(RampA, io.Held["A"]));
        }

        // MARK: retrying a blocked restore, a write whose name moved

        [Fact] public void ABlockedRestoreIsTriedAgainOnLaterTicksWithABackoffAndThenPutBack() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Complete = false;
            Assert.False(Gamma.Restore(a));                          // the listing was incomplete: the original waits
            var shown = Listing(); var t0 = new DateTime(2026, 12, 17, 12, 0, 0, DateTimeKind.Utc);
            int lists = 0; io.Reset(); io.Probe = (e, c) => { if (e == "list") lists++; };
            Gamma.RetryPending(shown, t0);                           // still incomplete: refused, waits longer
            Assert.True(lists > 0); Assert.Empty(io.Sets);
            int after = lists;
            Gamma.RetryPending(shown, t0.AddSeconds(5));             // inside the wait: nothing is even listed
            Assert.Equal(after, lists);
            io.Complete = true;
            Gamma.RetryPending(shown, t0.AddSeconds(15));            // inside the doubled wait (20 s)
            Assert.Empty(io.Sets);
            Gamma.RetryPending(shown, t0.AddSeconds(25));
            Assert.True(Same(RampA, io.Held["A"]));                  // put back by an ordinary tick
            Assert.False(Gamma.IsPending("A"));
            Assert.False(Gamma.Installed(a));                        // and not dimmed again
            Assert.False(File.Exists(file));
        }

        [Fact] public void ARampLeftByACrashThatCouldNotBePutBackIsRetriedOnTicks() {
            io.Held["A"] = RampA.Select(v => (ushort)(v * 0.7)).ToArray();
            File.WriteAllText(file, System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ushort[]> { ["A"] = RampA }));
            io.Complete = false;
            Gamma.RecoverAfterCrash();
            Assert.True(Gamma.IsPending("A"));
            io.Complete = true;
            Gamma.RetryPending(Listing(), DateTime.UtcNow.AddMinutes(1));
            Assert.True(Same(RampA, io.Held["A"]));
        }

        [Fact] public void AWriteWhoseNameMovedUnderAFollowingHandleIsTakenOffTheOtherMonitorAndNothingIsAdoptedFromItMeanwhile() {
            io.Semantics = Sem.Follows;
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.5); io.Reset();                         // A is dimmed on DISPLAY2
            io.Probe = (e, c) => { if (e == "set" && c == 1) { io.Probe = null; io.Swap("A", "B"); } };
            Gamma.Apply(a, 0.7);                                     // the handle follows DISPLAY2 to B: B gets A's dimmed ramp
            Assert.Contains(io.Sets, s => s.Key == "B");
            Assert.False(Same(RampB, io.Held["B"]));
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(Cap("B", D2), 0.7));   // the topology counts as changed: B's ramp is not taken as B's original
            Assert.DoesNotContain("B", Gamma.Originals().Keys);
            Gamma.Reapply(Listing());                                // the evidence says whose ramp it was: taken off B
            var linear = new ushort[768]; for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) linear[c * 256 + i] = (ushort)(i * 257);
            Assert.True(Same(linear, io.Held["B"]));
            Assert.True(Same(RampA, io.Held["A"]));                  // A itself was put back on its new name
        }

        // MARK: stale cleanup, made-up keys

        [Fact] public void AStaleRampIsNotResetWhenWhoOwnsTheNameCannotBeSaid() {
            var a = Cap("A", D2);
            Gamma.Apply(a, 0.7);
            io.Swap("A", "B");                                      // B holds DISPLAY2 and still carries the dimmed ramp written there
            io.Held["B"] = (ushort[])io.Held["A"].Clone(); io.Held["A"] = (ushort[])RampA.Clone();
            io.Complete = false; io.Sets.Clear();
            Gamma.Reapply(Listing());
            Assert.DoesNotContain(io.Sets, s => s.Key == "B");
        }

        [Fact] public void AMadeUpKeyIsNeverWrittenToTheFileNorReadBackFromIt() {
            const string fallback = "5:6:7";
            io.Names[fallback] = @"\\.\DISPLAY4"; io.Held[fallback] = (ushort[])RampC.Clone();
            Assert.Equal(Gamma.Put.Ok, Gamma.Apply(Cap(fallback, @"\\.\DISPLAY4"), 0.7));
            Assert.False(File.Exists(file));                        // nothing about it on disk
            Assert.NotEqual(Gamma.Put.Ok, Gamma.SetTint(Cap(fallback, @"\\.\DISPLAY4"), (1, 0.9, 0.8)));   // no copy can be kept: no warmth
            Gamma.Restore(Cap(fallback, @"\\.\DISPLAY4"));
            File.WriteAllText(file, System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ushort[]> { [fallback] = RampA, ["A"] = RampA }));
            io.Sets.Clear();
            Gamma.RecoverAfterCrash();
            Assert.DoesNotContain(io.Sets, s => s.Key == fallback);
            Assert.DoesNotContain(fallback, OnDisk().Keys);
        }
    }
}
