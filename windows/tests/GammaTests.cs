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
    /// A fake display layer: which monitor holds which name, the ramp each monitor holds, and every ramp that was set.
    sealed class FakeRamps : IRampIo {
        public Dictionary<string, string> Names = new();            // monitor key -> screen name
        public Dictionary<string, ushort[]> Held = new();           // monitor key -> its ramp
        public List<(string Key, ushort[] Ramp)> Sets = new();
        public Action? OnRead;                                      // runs during a read (a swap in the middle of a write)
        public Action? OnSet;
        public int Listings; public Action<int>? OnList;            // the listing's call number, so a swap can land between two looks
        public List<Display> Active() { OnList?.Invoke(++Listings); return Names.Select(n => new Display { DevicePath = n.Key, Gdi = n.Value }).ToList(); }
        string? KeyOf(string gdi) => Names.FirstOrDefault(n => n.Value == gdi).Key;
        public bool Read(string gdi, ushort[] ramp) { OnRead?.Invoke(); if (KeyOf(gdi) is not string k) return false; Held[k].CopyTo(ramp, 0); return true; }
        public Gamma.Put Set(string gdi, ushort[] ramp, out ushort[]? readBack) {
            OnSet?.Invoke(); readBack = null;
            if (KeyOf(gdi) is not string k) return Gamma.Put.Error;
            Sets.Add((k, ramp)); Held[k] = (ushort[])ramp.Clone(); readBack = (ushort[])ramp.Clone(); return Gamma.Put.Ok;
        }
        public void Swap(string a, string b) => (Names[a], Names[b]) = (Names[b], Names[a]);
    }

    [Collection("Gamma")]   // Gamma is static state: these tests run one after the other
    public class GammaTests : IDisposable {
        static ushort[] Ramp(int step) { var r = new ushort[768]; for (int i = 0; i < 768; i++) r[i] = (ushort)((i % 256) * 257 - step * (i % 256)); return r; }
        static readonly ushort[] RampA = Ramp(0), RampB = Ramp(40);
        readonly FakeRamps io = new();
        readonly string file = Path.Combine(Path.GetTempPath(), "daylit-gamma-" + Guid.NewGuid().ToString("N") + ".json");
        public GammaTests() {
            Gamma.File_ = file; Gamma.Io = io; Gamma.Clear();
            io.Names["A"] = @"\\.\DISPLAY2"; io.Names["B"] = @"\\.\DISPLAY3";
            io.Held["A"] = (ushort[])RampA.Clone(); io.Held["B"] = (ushort[])RampB.Clone();
        }
        public void Dispose() { Gamma.RestoreAll(); Gamma.Clear(); if (File.Exists(file)) File.Delete(file); }
        static Display Cap(string key, string gdi) => new() { DevicePath = key, Gdi = gdi };
        static bool Same(ushort[] a, ushort[] b) => a.SequenceEqual(b);

        [Fact] public void ADimmedMonitorKeepsItsOwnOriginalAndGetsItBack() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Assert.Equal(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
            Assert.True(Gamma.Restore(a));
            Assert.True(Same(RampA, io.Held["A"]));
        }

        [Fact] public void AStaleCaptureAfterASwapNeverAdoptsTheOtherMonitorsRampAsTheOriginal() {
            var staleA = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(staleA, 0.7);
            io.Swap("A", "B");                                    // DISPLAY2 is B now; B's own ramp sits there
            io.Sets.Clear();
            Assert.False(Gamma.Verify(staleA));                   // the ramp read through DISPLAY2 is B's, not ours
            Assert.Empty(io.Sets);                                // nothing installed anywhere
            io.Swap("A", "B");                                    // docked back
            Assert.True(Gamma.Restore(Cap("A", @"\\.\DISPLAY2")));
            Assert.True(Same(RampA, io.Held["A"]));               // A got A's original, not B's ramp
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void AStaleCaptureNeverSavesTheOtherMonitorsRampAsAnOriginalOnTheFirstWrite() {
            io.Swap("A", "B");
            var staleA = Cap("A", @"\\.\DISPLAY2");               // captured before the swap: DISPLAY2 is B's now
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(staleA, 0.7));
            Assert.Empty(io.Sets);
            Assert.False(Gamma.Installed(staleA));
        }

        [Fact] public void ASwapDuringTheFirstReadIsCaughtByTheCheckAfterIt() {
            var a = Cap("A", @"\\.\DISPLAY2");
            io.OnRead = () => { io.OnRead = null; io.Swap("A", "B"); };   // the swap lands while the ramp is being read
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(a, 0.7));
            Assert.Empty(io.Sets);
        }

        [Fact] public void ASwapBetweenTheCheckAndTheSetIsCaughtByTheCheckBeforeEachSet() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Sets.Clear();
            Assert.Equal(Gamma.Put.Ok, Gamma.Apply(a, 0.6));
            Assert.Single(io.Sets);
            io.Swap("A", "B"); io.Sets.Clear();
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(a, 0.5));    // each set re-lists first
            Assert.Empty(io.Sets);
        }

        [Fact] public void AnOriginalWaitingForItsMonitorIsNotPutOnTheMonitorThatTookItsName() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Names.Remove("A");                                  // unplugged: its original waits
            Gamma.Detach("A", io.Active());
            io.Names["A"] = @"\\.\DISPLAY3"; io.Names["B"] = @"\\.\DISPLAY2";   // plugged back, names reshuffled
            io.Sets.Clear();
            Gamma.Reapply(io.Active());
            Assert.All(io.Sets, s => Assert.Equal("A", s.Key));    // only ever put on its own monitor
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void ARestoreRefusedForAMismatchDropsTheDimmingAndKeepsTheOriginalWaiting() {
            var staleA = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(staleA, 0.7);
            io.Swap("A", "B"); io.Sets.Clear();
            Assert.False(Gamma.Restore(staleA));                   // a config reload with a stale capture
            Assert.Empty(io.Sets);
            Assert.False(Gamma.Installed(staleA));                 // no dim factor left to be re-applied
            Assert.Equal(1.0, Gamma.Applied(staleA));
            Gamma.Reapply(io.Active());                            // A is on DISPLAY3 now: its original goes back there, nothing is dimmed again
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        // The tests below put a swap between an earlier look and the install: they fail if the check inside the install path goes.
        [Fact] public void ASwapBetweenTheLookAndTheInstallIsCaughtByTheCheckInsideTheInstall() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Sets.Clear(); io.Listings = 0;
            io.OnList = n => { if (n == 2) { io.OnList = null; io.Swap("A", "B"); } };   // look 1 is Write's, look 2 is the install's own
            Assert.NotEqual(Gamma.Put.Ok, Gamma.Apply(a, 0.6));
            Assert.Empty(io.Sets);
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void ASwapThatSettlesBackAroundTheReadIsNotTakenForTheOriginal() {
            var staleA = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(staleA, 0.7);
            io.Swap("A", "B"); io.Sets.Clear(); io.Listings = 0;
            io.OnList = n => { if (n == 1) io.Swap("A", "B"); };   // the dock settles back just before the first look
            Gamma.Verify(staleA);                                   // read B's ramp through DISPLAY2, then A's: they differ
            Assert.Empty(io.Sets);
            io.OnList = null;
            Assert.True(Gamma.Restore(staleA));
            Assert.True(Same(RampA, io.Held["A"]));                 // never B's ramp as A's original
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void ARestoreWhoseInstallFindsAnotherMonitorDropsTheDimmingAndWaits() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Sets.Clear(); io.Listings = 0;
            io.OnList = n => { if (n == 1) { io.OnList = null; io.Swap("A", "B"); } };
            Assert.False(Gamma.Restore(a));
            Assert.Empty(io.Sets);
            Assert.False(Gamma.Installed(a));
            Assert.Equal(1.0, Gamma.Applied(a));
            Gamma.Reapply(io.Active());                             // the original goes to A, on its new name, and A is not dimmed again
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void AResetOfAStaleNameIsNotWrittenWhenTheNameChangesHandsAgain() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Swap("A", "B");                                      // B holds DISPLAY2 and still carries the dimmed ramp that was written there
            io.Held["B"] = (ushort[])io.Held["A"].Clone(); io.Held["A"] = (ushort[])RampA.Clone();
            var listing = io.Active(); io.Sets.Clear(); io.Listings = 0;
            io.OnList = n => { if (n == 1) { io.OnList = null; io.Swap("A", "B"); } };
            Gamma.Reapply(listing);
            Assert.DoesNotContain(io.Sets, x => x.Key == "B" && x.Ramp[255] == 65535 && x.Ramp[1] == 257);   // no default ramp on whoever holds the name now
        }

        [Fact] public void APendingOriginalGoesBackOnItsOwnMonitorWhenDaylitQuits() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Names.Remove("A"); Gamma.Detach("A", io.Active());   // unplugged: the original waits
            io.Held["A"] = new ushort[768];                         // whatever it holds when it is back
            io.Names["A"] = @"\\.\DISPLAY3"; io.Names["B"] = @"\\.\DISPLAY2";
            Gamma.RestoreAll();
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void APendingOriginalIsNotPutOnTheMonitorThatTookTheNameWhenDaylitQuits() {
            var a = Cap("A", @"\\.\DISPLAY2");
            Gamma.Apply(a, 0.7);
            io.Names.Remove("A"); Gamma.Detach("A", io.Active());
            io.Names["A"] = @"\\.\DISPLAY3"; io.Names["B"] = @"\\.\DISPLAY2"; io.Sets.Clear(); io.Listings = 0;
            io.OnList = n => { if (n == 2) { io.OnList = null; io.Swap("A", "B"); } };   // look 1 is RestoreAll's, look 2 the install's
            Gamma.RestoreAll();
            Assert.Empty(io.Sets);
        }

        [Fact] public void ARampLeftByACrashGoesBackOnItsOwnMonitorEvenWhenTheNamesMoved() {
            var staleDimmed = (ushort[])RampA.Select(v => (ushort)(v * 0.7)).ToArray();
            io.Held["A"] = staleDimmed;
            File.WriteAllText(file, System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ushort[]> { ["A"] = RampA }));
            io.Names["A"] = @"\\.\DISPLAY3"; io.Names["B"] = @"\\.\DISPLAY2";
            Gamma.RecoverAfterCrash();
            Assert.True(Same(RampA, io.Held["A"]));
            Assert.True(Same(RampB, io.Held["B"]));
        }

        [Fact] public void ARampLeftByACrashIsNotPutOnAnotherMonitorWhenTheNamesSwapDuringRecovery() {
            File.WriteAllText(file, System.Text.Json.JsonSerializer.Serialize(new Dictionary<string, ushort[]> { ["A"] = RampA }));
            io.Listings = 0;
            io.OnList = n => { if (n == 2) { io.OnList = null; io.Swap("A", "B"); } };   // look 1 is the start's, look 2 the install's
            Gamma.RecoverAfterCrash();
            Assert.Empty(io.Sets);
            Assert.True(Same(RampB, io.Held["B"]));
            Assert.True(File.Exists(file));                          // the original is still kept for A
        }
    }
}
