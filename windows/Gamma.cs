using System.IO;

namespace Daylit;

/// A disposable handle on one screen's gamma ramp, opened for a name that was just resolved to a monitor.
/// Windows: a device context (CreateDCW "DISPLAY"). Tests give it three behaviours (pinned to the monitor it was opened on,
/// following the name, invalid after a display change), because what a real driver does is the one thing code cannot show.
interface IRampHandle : IDisposable {
    bool Read(ushort[] ramp);
    /// Sets the ramp and reads it back: Ok only when what the display holds now is that ramp.
    Gamma.Put Set(ushort[] ramp, out ushort[]? readBack);
}

/// What Gamma needs from Windows: the displays and a handle on one screen name (tests give it a fake).
interface IRampIo {
    /// The active displays. `complete` is false when any of them could not be read (Native.ActiveDisplays skips a path whose
    /// query fails): such a listing cannot show that a name is held by one monitor only.
    List<Display> Active(out bool complete);
    IRampHandle? Open(string gdi);
}

/// Software dimming (Rules.cs DimBelow and SoftDim) and the evening warmth (Rules.cs Warmth): the display's gamma ramp multiplied
/// by the dim factor on all three channels and by the warmth on each channel's own. This is the one owner of a display's ramp: both
/// are written together, so neither undoes the other. The ramp in force
/// is saved the first time (also in a small file, so a Daylit that was killed or crashed puts it back at the next
/// start) and the dimmed ramps are that ramp times the factor.
/// Everything is keyed by the monitor's device path, never by the DISPLAYn name, and the name is looked up only at the moment of
/// the call (Open): after a dock reshuffle DISPLAY2 can be another monitor, and a `Display` captured before it still carries the old
/// name. Every read and write goes through one handle that was opened for a name that a fresh listing said belongs to that monitor
/// alone, and confirmed by a second listing.
/// Windows does not restore a ramp when a process ends, so every exit path calls RestoreAll. It also refuses a
/// ramp that darkens the picture by much more than half (SetDeviceGammaRamp returns false) unless the policy
/// value GdiIcmGammaRange is set, and can return true without installing one: every set is read back, and a ramp
/// that is not the one installed counts as refused. A refused ramp is a failed write, never a partial one.
/// Ramps do nothing while the display is in HDR, so nothing is written there.
static class Gamma {
    internal static IRampIo Io = null!;   // set at load by Displays.cs (WinRampIo); tests set their own
    internal static string File_ = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", "gamma.json");
    const int Size = 3 * 256;
    const int Tolerance = 512;   // of 65535: a driver may round a ramp to its own steps
    static readonly object gate = new();
    static readonly Dictionary<string, ushort[]> saved = new();     // by device path: the original ramp of a display Daylit dimmed
    static readonly Dictionary<string, double> applied = new();     // the dim factor actually installed (1 = none; set whenever Daylit holds the ramp)
    public static readonly (double r, double g, double b) Neutral = (1, 1, 1);
    static readonly Dictionary<string, (double r, double g, double b)> tintWanted = new();   // the warmth asked for
    static readonly Dictionary<string, (double r, double g, double b)> tintIn = new();       // the warmth installed: less than asked when Windows refused a ramp that dark
    static readonly Dictionary<string, string> at = new();          // the GDI name each ramp of ours was last installed on: evidence for cleaning up, never where a ramp is sent
    static readonly List<(string Key, string Gdi)> leaked = new();   // a ramp of ours that may have reached the monitor that held this name when the names moved mid-write: evidence for ResetStale
    static readonly Dictionary<string, ushort[]> pending = new();   // originals still to put back: a crashed run's, an unplugged monitor's, or one a blocked restore left

    // MARK: topology settling

    // A display change or a wake can move the DISPLAYn names, and the notification arrives after the fact. From then until the monitors
    // were listed again (App.ReapplyGamma) no original is acquired (a first capture or an adoption in Verify): what a name shows in that
    // gap may be another monitor's ramp. An acquisition also gives up when a change arrived while it ran.
    static int generation;
    static bool settling;
    static DateTime settlingSince;
    static readonly TimeSpan SettlingLimit = TimeSpan.FromSeconds(30);   // a change whose event never comes must not close the gate for good
    /// A display change or a wake happened.
    public static void TopologyChanged() { lock (settleLock) { generation++; settling = true; settlingSince = DateTime.UtcNow; } }
    /// The monitors were listed again after the change numbered `gen` (Generation, read before the listing): settled unless another came since.
    public static void Settled(int gen) { lock (settleLock) { if (gen == generation) settling = false; } }
    public static int Generation { get { lock (settleLock) return generation; } }
    static readonly object settleLock = new();
    static bool Settling { get { lock (settleLock) return settling && DateTime.UtcNow - settlingSince < SettlingLimit; } }

    // MARK: finding the monitor behind a name

    /// Why a monitor could not be opened: the ramp is then left alone.
    enum Why { Ok, Gone, Shared, Incomplete, Moved, NoHandle }
    static readonly Dictionary<string, Why> lastWhy = new();   // so a display that stays blocked is logged once
    static string Short(string key) => key.Length > 40 ? key[..40] + "…" : key;

    /// A monitor's device path that Daylit made up because Windows gave none (adapter:target numbers). It changes at every boot, so
    /// a saved ramp under it could be put on another monitor later: such a key is never written to the file or read back from it.
    internal static bool IsFallbackKey(string key) => System.Text.RegularExpressions.Regex.IsMatch(key, @"^-?\d+:\d+:\d+$");

    /// The one place a name is turned into a monitor. A fresh listing says which display `key` is and that it is the only one with
    /// its name: two displays with one name (Duplicate mode, a mirror) share one ramp, and a listing that is not complete cannot say.
    static Display? Exclusive(string key, out Why why) {
        List<Display> list; bool complete;
        try { list = Io.Active(out complete); } catch { why = Why.Incomplete; return null; }
        if (!complete) { why = Why.Incomplete; return null; }
        var mine = list.Where(x => x.Key == key).ToList();
        if (mine.Count == 0) { why = Why.Gone; return null; }
        var d = mine[0];
        if (mine.Count > 1 || d.Gdi == "" || list.Count(x => x.Gdi == d.Gdi) > 1) { why = Why.Shared; return null; }
        why = Why.Ok;
        return d;
    }

    /// A handle on the monitor `key`, opened for the name a fresh listing gave it, and confirmed by a second listing. Dispose it.
    sealed class Owned : IDisposable {
        public readonly string Key; public readonly Display D; readonly IRampHandle h;
        public Owned(string key, Display d, IRampHandle h) { Key = key; D = d; this.h = h; }
        public bool Read(ushort[] ramp) => h.Read(ramp);
        public Put Set(ushort[] ramp, out ushort[]? back) => h.Set(ramp, out back);
        /// Still the monitor behind the name, alone. Asked again after the work, so what was read or set is known to have been that monitor's
        /// (a swap that lasts is caught; one that swaps back between two listings is not, see the PR text).
        public bool Confirm() { var d = Exclusive(Key, out _); return d != null && d.Gdi == D.Gdi; }
        public void Dispose() { try { h.Dispose(); } catch { } }
    }
    static Owned? Open(string key, out Why why) {
        var d = Exclusive(key, out why);
        if (d == null) { Note(key, why); return null; }
        IRampHandle? h;
        try { h = Io.Open(d.Gdi); } catch { h = null; }
        if (h == null) { why = Why.NoHandle; Note(key, why); return null; }
        var o = new Owned(key, d, h);
        var again = Exclusive(key, out why);
        if (again == null || again.Gdi != d.Gdi) {
            if (again != null) why = Why.Moved;
            o.Dispose(); Note(key, why); return null;
        }
        lastWhy.Remove(key);
        return o;
    }
    static void Note(string key, Why why) {
        if (lastWhy.TryGetValue(key, out var w) && w == why) return;
        lastWhy[key] = why;
        Log.Write($"gamma: the ramp of {Short(key)} is left alone: " + why switch {
            Why.Gone => "the monitor is not listed", Why.Shared => "another display has the same name (Duplicate mode)",
            Why.Incomplete => "the display list was incomplete", Why.Moved => "its name changed hands while it was opened", _ => "no handle on its screen" });
    }
    /// Reading is not always blocking: Moved, Shared, Gone and Incomplete say the ramp is not ours to touch; NoHandle may pass.
    static bool Blocked(Why why) => why is Why.Gone or Why.Shared or Why.Incomplete or Why.Moved;

    /// One read of the monitor's ramp, through its own handle, with the identity confirmed after it.
    static ushort[]? ReadOnce(string key) {
        using var o = Open(key, out _);
        if (o == null) return null;
        var r = new ushort[Size];
        return o.Read(r) && o.Confirm() ? r : null;
    }
    /// An original is acquired from two reads through two separately opened handles that agree, with the topology settled and no
    /// display change seen meanwhile: a transient swap (and back) around one of the reads gives another monitor's ramp in only one.
    static ushort[]? Acquire(string key, ushort[]? first = null) {
        if (Settling) return null;
        int gen = Generation;
        var a = first ?? ReadOnce(key);
        if (a == null) return null;
        var b = ReadOnce(key);
        if (b == null || !a.SequenceEqual(b)) { if (b != null) Log.Write($"gamma: two reads of {Short(key)} differ; no original is taken from it now"); return null; }
        if (Settling || gen != Generation) return null;
        return b;
    }

    // MARK: state

    /// What putting a ramp on a display came to: Refused is Windows saying no (a ramp that is too dark, or one it did not
    /// install), Error is anything else (no device context, a failed read), Stopped is another program's doing (see Verify).
    public enum Put { Ok, Refused, Error, Stopped }
    static readonly HashSet<string> stopped = new();                // by device path: another program keeps changing the ramp
    static readonly Dictionary<string, DateTime> foreignAt = new(); // when the ramp was last found changed by another program
    public static bool IsStopped(Display d) { lock (gate) return stopped.Contains(d.Key); }
    /// A config reload: Daylit may dim this display again.
    public static void Resume(Display d) { lock (gate) stopped.Remove(d.Key); }
    static readonly Dictionary<string, ushort[]> lastRead = new();   // by GDI name: the ramp read back after Daylit's last write there (evidence for ResetStale only)
    static bool Close(ushort[] a, ushort[] b, int tolerance) { for (int i = 0; i < Size; i++) if (Math.Abs(a[i] - b[i]) > tolerance) return false; return true; }
    static bool Close(ushort[] a, ushort[] b) => Close(a, b, Tolerance);
    static ushort[] Scaled(ushort[] orig, double f, (double r, double g, double b) tint) {
        var ramp = new ushort[Size];
        var m = Warmth.TableFactors(f, tint);
        double[] by = { m.r, m.g, m.b };   // the ramp is red 256, green 256, blue 256
        for (int i = 0; i < Size; i++) ramp[i] = (ushort)Math.Round(orig[i] * by[i / 256], MidpointRounding.AwayFromZero);
        return ramp;
    }
    static ushort[] Scaled(ushort[] orig, double f) => Scaled(orig, f, Neutral);
    public static bool IsNeutral((double r, double g, double b) t) => t.r >= 1 && t.g >= 1 && t.b >= 1;
    /// `t` brought `fraction` of the way back to nothing (1 = nothing).
    static (double r, double g, double b) Soften((double r, double g, double b) t, double fraction) =>
        (1 - (1 - t.r) * (1 - fraction), 1 - (1 - t.g) * (1 - fraction), 1 - (1 - t.b) * (1 - fraction));
    static (double r, double g, double b) TintOf(string key) => tintIn.GetValueOrDefault(key, Neutral);
    /// The warmth asked for on this display (neutral when none).
    public static (double r, double g, double b) Tint(Display d) { lock (gate) return tintWanted.GetValueOrDefault(d.Key, Neutral); }
    /// Daylit holds this display's ramp (dimmed, warmed, or both).
    public static bool Installed(Display d) { lock (gate) return saved.ContainsKey(d.Key) && applied.ContainsKey(d.Key); }   // a refused re-apply keeps the original but not the ramp: that is not held

    /// Sets the ramp and reads it back, on the monitor `key` only: Ok only when what the display holds now is that ramp. Every way a
    /// ramp is put on a display (dimming, restoring, crash recovery) goes through here. `blocked`: the monitor could not be opened
    /// as the only holder of its name (gone, shared, moved, incomplete listing), so nothing was written.
    ///
    /// KNOWN LIMIT: whether a handle stays on the monitor it was opened for when Windows moves the names is a driver behaviour that
    /// code cannot show (the PR text has a hardware check). A swap that lasts through the second listing is caught; one that swaps
    /// and swaps back between the listing and the open is not.
    static Put Install(string key, ushort[] ramp, out bool blocked) {
        blocked = false;
        using var o = Open(key, out var why);
        if (o == null) { blocked = Blocked(why); return Put.Error; }
        var p = o.Set(ramp, out var back);
        if (p == Put.Ok && !o.Confirm()) {
            // The name moved while the handle was in use: if the handle followed it, the ramp reached the other monitor. Keep the evidence (what
            // was written, on which name) so that ResetStale can take it off, and treat the topology as changed so that nothing is acquired
            // from that monitor until it has been listed again.
            if (back != null) lastRead[o.D.Gdi] = back;
            leaked.Add((key, o.D.Gdi)); TopologyChanged();
            Log.Write($"gamma: the name of {Short(key)} changed hands during the write; the ramp may not be where it was meant"); blocked = true; return Put.Error;
        }
        if (p == Put.Ok && back != null) lastRead[o.D.Gdi] = back;
        return p;
    }
    static Put Install(string key, ushort[] ramp) => Install(key, ramp, out _);

    /// The picture factor now installed on this display (1 = none).
    public static double Applied(Display d) { lock (gate) return applied.GetValueOrDefault(d.Key, 1.0); }

    /// Dims the display to `factor` (1 puts it back, unless a warmth is in force). Ok only when Windows took the ramp and holds it.
    /// A refused ramp leaves the one before it in place (no flash of full light).
    public static Put Apply(Display d, double factor) { lock (gate) return Write(d, factor, tintWanted.GetValueOrDefault(d.Key, Neutral)); }

    /// Warms the display to `tint` (neutral takes it off), keeping the dim factor in force. Windows refuses a ramp that is too
    /// dark: when dimming and warmth together are, the warmth is eased back by quarters until it is taken (the dimming wins).
    public static Put SetTint(Display d, (double r, double g, double b) tint) { lock (gate) return Write(d, applied.GetValueOrDefault(d.Key, 1.0), tint); }

    static void Forget(string key) { applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); }

    static Put Write(Display d, double factor, (double r, double g, double b) tint) {
        string key = d.Key;
        if (factor >= 1 && IsNeutral(tint)) return Restore(d) ? Put.Ok : Put.Error;
        if (d.Hdr) return Put.Error;
        if (stopped.Contains(key)) return Put.Stopped;
        // A key Daylit made up cannot be saved to the file (it changes at every boot): no warmth over it, as for any ramp with no copy.
        if (IsFallbackKey(key) && !IsNeutral(tint)) { Log.Write($"gamma: {d.Gdi} has no device path, so no copy of its ramp can be kept; warmth is not applied"); return Put.Error; }
        bool fresh = false;
        if (!saved.TryGetValue(key, out var orig)) {
            // A ramp left by a crashed run, or by a restore that could not be done, is the original: what the display holds now is
            // already dimmed. It stays in `pending` (and in the file) until this write has taken, so a failed attempt never loses it.
            if (pending.TryGetValue(key, out var left)) orig = left;
            else if (Acquire(key) is not ushort[] got) return Put.Error;   // not settled, not the only holder of its name, or two reads that differ
            else orig = got;
            saved[key] = orig; fresh = true;
        }
        // The copy of the original is saved before the first change, so a crash after it can be undone. Warmth is not installed
        // without that copy, however the original came to be held (a hard kill would leave the display tinted with nothing to put
        // back); dimming alone keeps its older best-effort rule.
        if ((fresh || !backupOk) && !Persist() && !IsNeutral(tint)) {
            if (fresh) saved.Remove(key);
            Log.Write($"gamma: could not save a copy of the ramp of {d.Gdi}; warmth is not applied");
            return Put.Error;
        }
        Put r = Put.Refused; bool blocked = false;
        for (int k = 0; k <= 4; k++) {
            var t = k == 0 ? tint : Soften(tint, k / 4.0);
            r = Install(key, Scaled(orig, factor, t), out blocked);
            if (r == Put.Ok) {
                applied[key] = factor; at[key] = d.Gdi; tintWanted[key] = tint; tintIn[key] = t;
                if (pending.Remove(key)) Persist();
                if (k > 0) Log.Write($"gamma: {d.Gdi} refused the warmth together with the dimming; the warmth was eased back to {100 - k * 25}% of what was asked");
                return Put.Ok;
            }
            if (blocked || r != Put.Refused || IsNeutral(tint)) break;
        }
        if (blocked) RestoreKey(key);   // not ours to touch right now: the dimming is dropped, the original waits
        else if (applied.TryGetValue(key, out var prev)) Install(key, Scaled(orig, prev, TintOf(key)));
        else Restore(d);
        return r;
    }

    /// Windows took less warmth than was asked for this display (a ramp that is too dark, or no copy to protect it): it is asked again.
    public static bool Eased(Display d) { lock (gate) return tintWanted.TryGetValue(d.Key, out var w) && tintIn.TryGetValue(d.Key, out var i) && w != i; }
    /// The warmth is still on the display (not neutral), whatever was asked for.
    public static bool TintHeld(Display d) { lock (gate) return !IsNeutral(TintOf(d.Key)); }

    /// Puts one display's ramp back. True when it is back (or was never changed).
    public static bool Restore(Display d) { lock (gate) return RestoreKey(d.Key); }
    static bool RestoreKey(string key) {
        if (!saved.TryGetValue(key, out var orig)) { Forget(key); return true; }
        var put = Install(key, orig, out bool blocked);
        if (blocked) {
            // The monitor is not ours to write to right now (another one took its name, Duplicate mode, an incomplete listing). The
            // dimming is dropped so that no later Reapply puts it on again, and the original waits, in memory and in the file, for
            // the monitor to be found alone again: Reapply puts it back then.
            saved.Remove(key); pending[key] = orig; Forget(key); Persist();
            return false;
        }
        if (put != Put.Ok) return false;   // kept (and in the file) until it is verified back
        saved.Remove(key); Forget(key); Persist();
        return true;
    }

    /// A monitor that is gone: its ramp goes back if it is still connected, else its original waits (in memory and in the
    /// file) for the next time that monitor shows up.
    public static void Detach(string key, IReadOnlyList<Display> current) {
        lock (gate) {
            if (current.Any(x => x.Key == key)) { RestoreKey(key); return; }
            if (at.TryGetValue(key, out var gdi)) ResetStale(key, gdi, current);   // its name may be another monitor's by now
            if (saved.Remove(key, out var orig)) pending[key] = orig;
            Forget(key); Persist();
        }
    }

    /// Every display Daylit dimmed back to its own ramp: quit, crash and every other way out. Each goes through its own
    /// resolution (a fresh listing), so a ramp never goes to a display that took over the name.
    public static void RestoreAll() {
        List<Display> now;
        try { now = Io.Active(out _); } catch { now = new(); }
        lock (gate) {
            foreach (var key in saved.Keys.ToList()) Detach(key, now);
            // Originals still waiting (an unplugged monitor's, a crashed run's, or one a blocked restore left) go back too when their
            // own monitor is here.
            foreach (var (key, orig) in pending.ToList())
                if (now.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(key, orig) == Put.Ok) { pending.Remove(key); Persist(); }
        }
    }
    /// Forgets everything (tests only).
    internal static void Clear() { lock (gate) { saved.Clear(); applied.Clear(); tintWanted.Clear(); tintIn.Clear(); at.Clear(); pending.Clear(); stopped.Clear(); foreignAt.Clear(); lastRead.Clear(); lastWhy.Clear(); leaked.Clear(); retryAt = default; retryGap = RetryFirst; backupOk = true; lock (settleLock) { settling = false; generation = 0; } } }
    /// The originals as held (tests only): by monitor key, the saved and the waiting ones.
    internal static Dictionary<string, ushort[]> Originals() { lock (gate) { var all = new Dictionary<string, ushort[]>(pending); foreach (var (k, v) in saved) all[k] = v; return all; } }
    internal static bool IsPending(string key) { lock (gate) return pending.ContainsKey(key); }

    /// A ramp of ours on `gdi` that now belongs to another monitor (not dimmed by us) is taken off with the default ramp. The name
    /// is evidence only: the reset goes to the monitor that holds the name now, found and confirmed afresh, and only when it is the
    /// only holder (otherwise nothing is reset: whose ramp it is cannot be said).
    static void ResetStale(string key, string gdi, IReadOnlyList<Display> current) {
        var holder = current.FirstOrDefault(x => x.Gdi == gdi);
        if (holder == null || holder.Key == key || applied.ContainsKey(holder.Key) || holder.Hdr) return;
        if (!lastRead.TryGetValue(gdi, out var wrote)) return;
        // Daylit's last write there was the display's own ramp (nothing tinted or dimmed): the new holder may have the same one, and
        // there is nothing of ours to take off.
        if (saved.TryGetValue(key, out var orig) && Close(wrote, orig, 4)) return;
        using var o = Open(holder.Key, out _);
        if (o == null) return;
        // Only the very ramp Daylit last wrote to that name (within a few counts) is taken off: whatever the new holder has loaded
        // since, its own calibration even if it is close to ours, is left alone.
        var cur = new ushort[Size];
        if (o.D.Gdi != gdi || !o.Read(cur) || !Close(cur, wrote, 4)) return;
        var linear = new ushort[Size];
        for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) linear[c * 256 + i] = (ushort)(i * 257);
        if (o.Set(linear, out _) == Put.Ok && o.Confirm()) Log.Write($"gamma: {gdi} now belongs to another monitor; its ramp was reset");
    }

    /// After a display change or wake: `current` is the fresh enumeration. The dimming goes back on only for the same
    /// device path, wherever its name went; a display in HDR gets nothing (its ramp goes back); a ramp of ours left on
    /// a name that now belongs to another monitor is taken off with the default ramp; originals that were waiting for
    /// their monitor are put back when it is here and alone on its name.
    public static void Reapply(IReadOnlyList<Display> current) {
        lock (gate) {
            stopped.Clear();   // a display change: another go
            var evidence = at.Select(x => (x.Key, x.Value)).Concat(leaked).ToList();
            leaked.Clear();
            foreach (var (key, gdi) in evidence) ResetStale(key, gdi, current);
            foreach (var key in saved.Keys.ToList()) {
                var d = current.FirstOrDefault(x => x.Key == key);
                if (d == null) { Detach(key, current); continue; }
                if (d.Hdr) { Restore(d); continue; }
                if (!applied.TryGetValue(key, out var f)) continue;
                // The same write as any other, so a ramp that is too dark gets the warmth eased back instead of failing.
                if (Write(d, f, tintWanted.GetValueOrDefault(key, Neutral)) == Put.Ok) at[key] = d.Gdi;
                else { Forget(key); Log.Write($"gamma: could not set the ramp again on {d.Gdi}"); }   // the next write tries
            }
            foreach (var (key, orig) in pending.ToList())
                if (current.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(key, orig) == Put.Ok) { pending.Remove(key); Persist(); }
        }
    }

    static readonly TimeSpan RetryFirst = TimeSpan.FromSeconds(10), RetryMax = TimeSpan.FromMinutes(5);
    static DateTime retryAt; static TimeSpan retryGap = RetryFirst;
    /// Originals waiting for their monitor (a restore that was blocked, a crashed run's) are tried again on an ordinary tick, not only after a
    /// display change: a listing that was incomplete once must not leave a monitor dimmed until the next dock. A monitor that is not listed
    /// is not a failure (it is waited for); one that is listed and refuses doubles the wait, up to five minutes, and is logged once (Note).
    public static void RetryPending(IReadOnlyList<Display> current, DateTime now) {
        lock (gate) {
            if (pending.Count == 0 || now < retryAt || Settling) return;
            bool failed = false;
            foreach (var (key, orig) in pending.ToList()) {
                if (saved.ContainsKey(key)) continue;   // a write is using it
                if (current.FirstOrDefault(x => x.Key == key) is not Display d || d.Hdr) continue;
                if (Install(key, orig) == Put.Ok) { pending.Remove(key); Persist(); } else failed = true;
            }
            retryGap = failed ? TimeSpan.FromTicks(Math.Min(retryGap.Ticks * 2, RetryMax.Ticks)) : RetryFirst;
            retryAt = now + retryGap;
        }
    }

    /// The ramp installed is the one Daylit set: another program (a colour profile loader, night light) may have replaced
    /// it. If not, it is set again; if that fails the display counts as undimmed. `ours`: Daylit itself just changed the
    /// colour profile, which can reset the ramp: that is not another program, so it never counts toward giving up.
    /// True when the ramp is known to be Daylit's own (or was just adopted as the new original, or Daylit holds none here); false
    /// when it could not be read or put right: nothing may be written over a ramp that was not read back.
    public static bool Verify(Display d, bool ours = false) {
        lock (gate) {
            string key = d.Key;
            if (!applied.TryGetValue(key, out var f) || !saved.TryGetValue(key, out var orig) || d.Hdr) return true;
            var t = TintOf(key);
            var now = ReadOnce(key);
            if (now == null) return false;
            if (Close(now, Scaled(orig, f, t))) return true;
            // A ramp that is not ours may be another monitor's, read through a name it took over: never adopted as this one's original.
            // An original is adopted only with the topology settled and from two reads through two handles that agree (Acquire), so a
            // dock that swaps and settles back around one read is not taken for a steady state. Only then is anything saved.
            if (Acquire(key, now) is not ushort[] again) return false;
            if (Close(again, Scaled(orig, f, t))) return true;
            // Another program replaced the ramp. The first time it counts as the display's new original and the factors go
            // on top; if it changes again within 10 minutes Daylit stops changing this display rather than fight.
            if (!ours) {
                if (foreignAt.TryGetValue(key, out var seen) && DateTime.UtcNow - seen < TimeSpan.FromMinutes(10)) {
                    saved.Remove(key); Forget(key); stopped.Add(key); Persist();
                    Log.Write($"gamma: {d.Gdi} changed again by another program within 10 minutes; software dimming and warmth are off for it until a display change or reload");
                    return true;
                }
            }
            Log.Write($"gamma: {d.Gdi} was " + (ours ? "reset by the colour profile change" : "changed by another program") + "; its ramp is now the original and the dimming and warmth go on top");
            // The copy in the file must follow the new original. If it cannot be saved nothing is adopted: the display keeps the ramp it
            // has (no warmth, no dimming written over it), Daylit's record stays as it was, and this is tried again at the next look. A crash
            // during a lasting disk failure may bring back the previous profile's ramp: the other displays' copies are never touched.
            saved[key] = again;
            if (!Persist()) {
                saved[key] = orig;
                Log.Write($"gamma: could not save a copy of the new ramp of {d.Gdi}; it is left as it is until it can");
                return false;
            }
            if (!ours) foreignAt[key] = DateTime.UtcNow;
            if (Install(key, Scaled(again, f, t)) != Put.Ok) { Forget(key); return false; }
            return true;
        }
    }

    /// At start: ramps a Daylit that did not exit cleanly left dimmed go back, each on the display with the same device
    /// path. One that cannot be put back (its monitor is not connected, shared, in HDR, or the ramp is refused) stays in the file.
    public static void RecoverAfterCrash() {
        List<Display> now;
        try { now = Io.Active(out _); } catch { now = new(); }
        lock (gate) {
            try {
                if (!File.Exists(File_)) return;
                var left = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, ushort[]>>(File.ReadAllText(File_)) ?? new();
                foreach (var (key, ramp) in left) {
                    if (ramp.Length != Size) continue;
                    if (key.StartsWith("DISPLAY") || key.StartsWith(@"\\.\DISPLAY")) { Log.Write($"gamma: dropped a saved ramp that was kept by display name ({key})"); continue; }   // an older file: the name may be another monitor's by now
                    if (IsFallbackKey(key)) { Log.Write($"gamma: dropped a saved ramp that was kept by a made-up key ({key})"); continue; }   // changes at every boot
                    if (now.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(key, ramp) == Put.Ok) Log.Write($"gamma: put {d.Gdi} back after an unclean exit");
                    else pending[key] = ramp;
                }
                Persist();
            } catch (Exception e) { Log.Write("gamma: " + e.Message); }
        }
    }

    /// Writes the copies of the originals (to a new file that then replaces the old one, so a failed write never leaves half a
    /// file). False when it could not. A key Daylit made up is left out: it means nothing at the next start.
    static bool backupOk = true;   // the last Persist took
    static bool Persist() {
        try {
            var all = new Dictionary<string, ushort[]>();
            foreach (var (k, v) in pending) if (!IsFallbackKey(k)) all[k] = v;
            foreach (var (k, v) in saved) if (!IsFallbackKey(k)) all[k] = v;
            if (all.Count == 0) { File.Delete(File_); return backupOk = true; }
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            var tmp = File_ + ".tmp";
            File.WriteAllText(tmp, System.Text.Json.JsonSerializer.Serialize(all));
            File.Move(tmp, File_, overwrite: true);
            return backupOk = true;
        } catch { return backupOk = false; }   // the dimming still works; only the crash recovery is lost
    }
}
