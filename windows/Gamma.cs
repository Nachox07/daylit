using System.IO;

namespace Daylit;

/// Software dimming (Rules.cs DimBelow and SoftDim) and the evening warmth (Rules.cs Warmth): the display's gamma ramp multiplied
/// by the dim factor on all three channels and by the warmth on each channel's own. This is the one owner of a display's ramp: both
/// are written together, so neither undoes the other. The ramp in force
/// is saved the first time (also in a small file, so a Daylit that was killed or crashed puts it back at the next
/// start) and the dimmed ramps are that ramp times the factor.
/// Everything is keyed by the monitor's device path, never by the DISPLAYn name: after a dock reshuffle DISPLAY2 can
/// be another monitor, so a ramp is only ever put on the display whose path matches, found by enumerating first.
/// Windows does not restore a ramp when a process ends, so every exit path calls RestoreAll. It also refuses a
/// ramp that darkens the picture by much more than half (SetDeviceGammaRamp returns false) unless the policy
/// value GdiIcmGammaRange is set, and can return true without installing one: every set is read back, and a ramp
/// that is not the one installed counts as refused. A refused ramp is a failed write, never a partial one.
/// Ramps do nothing while the display is in HDR, so nothing is written there.
/// What Gamma needs from Windows: the displays, a ramp read, a ramp set and read back (tests give it a fake).
interface IRampIo {
    List<Display> Active();
    bool Read(string gdi, ushort[] ramp);
    Gamma.Put Set(string gdi, ushort[] ramp, out ushort[]? readBack);
}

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
    static readonly Dictionary<string, string> at = new();          // the GDI name each ramp of ours was installed on
    static readonly Dictionary<string, ushort[]> pending = new();   // originals still to put back: a crashed run's, or an unplugged monitor's

    /// The monitor behind `d.Gdi` right now is `d` (a fresh listing, RampOwner). A `Display` captured before a dock swap still
    /// carries the old name, which can be another monitor's by now: its ramp is then neither read as an original nor written to.
    static bool Behind(Display d, string doing) {
        Display[] now;
        try { now = Io.Active().ToArray(); } catch { now = Array.Empty<Display>(); }
        var who = RampOwner.Check(d.Key, d.Gdi, now.Select(x => (x.Key, x.Gdi)));
        if (RampOwner.MayTouch(who)) return true;
        Log.Write($"gamma: {d.Gdi} " + (who == RampOwner.Holder.Other ? "now belongs to another monitor" : "is not listed for this monitor any more") + $"; its ramp is left alone ({doing})");
        return false;
    }
    static bool Get(string gdi, ushort[] ramp) => Io.Read(gdi, ramp);
    /// What putting a ramp on a display came to: Refused is Windows saying no (a ramp that is too dark, or one it did not
    /// install), Error is anything else (no device context, a failed read), Stopped is another program's doing (see Verify).
    public enum Put { Ok, Refused, Error, Stopped }
    static readonly HashSet<string> stopped = new();                // by device path: another program keeps changing the ramp
    static readonly Dictionary<string, DateTime> foreignAt = new(); // when the ramp was last found changed by another program
    public static bool IsStopped(Display d) { lock (gate) return stopped.Contains(d.Key); }
    /// A config reload: Daylit may dim this display again.
    public static void Resume(Display d) { lock (gate) stopped.Remove(d.Key); }
    static readonly Dictionary<string, ushort[]> lastRead = new();   // by GDI name: the ramp read back after Daylit's last write there
    static bool Close(ushort[] a, ushort[] b, int tolerance) { for (int i = 0; i < Size; i++) if (Math.Abs(a[i] - b[i]) > tolerance) return false; return true; }
    static bool Close(ushort[] a, ushort[] b) { for (int i = 0; i < Size; i++) if (Math.Abs(a[i] - b[i]) > Tolerance) return false; return true; }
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
    /// Sets the ramp and reads it back: Ok only when what the display holds now is that ramp. Every way a ramp is put on a
    /// display (dimming, restoring, crash recovery) goes through here, and only for a display that is still the monitor the ramp
    /// is for: the listing is taken again right before the set, so a dock swap in the middle of a write is never acted on.
    ///
    /// KNOWN LIMIT: the listing and SetDeviceGammaRamp are two separate calls, and Windows offers no way to set a ramp "on this monitor
    /// if it still holds this name". A dock swap landing in those few milliseconds can still put a ramp on the wrong screen. That window
    /// cannot be closed from here; the check right before each set only makes it as small as it can be, and the next display change
    /// (Reapply) puts things right, since originals stay saved by monitor.
    static Put Install(Display d, ushort[] ramp, string doing) => Install(d, ramp, doing, out _);
    /// `moved`: the install did not happen because the monitor behind the name is no longer `d`.
    static Put Install(Display d, ushort[] ramp, string doing, out bool moved) {
        moved = !Behind(d, doing);
        return moved ? Put.Error : InstallAt(d.Gdi, ramp);
    }
    /// The same by name alone: only for taking a ramp of ours off a name that another monitor holds (ResetStale).
    static Put InstallAt(string gdi, ushort[] ramp) {
        var p = Io.Set(gdi, ramp, out var back);
        if (p == Put.Ok && back != null) lastRead[gdi] = back;
        return p;
    }

    /// The picture factor now installed on this display (1 = none).
    public static double Applied(Display d) { lock (gate) return applied.GetValueOrDefault(d.Key, 1.0); }

    /// Dims the display to `factor` (1 puts it back, unless a warmth is in force). Ok only when Windows took the ramp and holds it.
    /// A refused ramp leaves the one before it in place (no flash of full light).
    public static Put Apply(Display d, double factor) { lock (gate) return Write(d, factor, tintWanted.GetValueOrDefault(d.Key, Neutral)); }

    /// Warms the display to `tint` (neutral takes it off), keeping the dim factor in force. Windows refuses a ramp that is too
    /// dark: when dimming and warmth together are, the warmth is eased back by quarters until it is taken (the dimming wins).
    public static Put SetTint(Display d, (double r, double g, double b) tint) { lock (gate) return Write(d, applied.GetValueOrDefault(d.Key, 1.0), tint); }

    static Put Write(Display d, double factor, (double r, double g, double b) tint) {
        string key = d.Key;
        // Two monitors in Duplicate mode share one screen name, so one ramp: a tint written there would reach the one that opted out.
        if (d.SharedGdi) tint = Neutral;
        if (factor >= 1 && IsNeutral(tint)) return Restore(d) ? Put.Ok : Put.Error;
        if (d.Hdr) return Put.Error;
        if (stopped.Contains(key)) return Put.Stopped;
        if (!Behind(d, "write")) return Put.Error;   // before the original is read or any ramp is put on
        bool fresh = false;
        if (!saved.TryGetValue(key, out var orig)) {
            // A ramp left by a crashed run is the original: what the display holds now is already dimmed. It stays in `pending`
            // (and in the file) until this write has taken, so a failed attempt never loses it.
            if (pending.TryGetValue(key, out var left)) orig = left;
            else { orig = new ushort[Size]; if (!Get(d.Gdi, orig) || !Behind(d, "first read")) return Put.Error; }   // checked again after the read: a name taken over during it gives another monitor's ramp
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
        Put r = Put.Refused;
        for (int k = 0; k <= 4; k++) {
            var t = k == 0 ? tint : Soften(tint, k / 4.0);
            r = Install(d, Scaled(orig, factor, t), "write");
            if (r == Put.Ok) {
                applied[key] = factor; at[key] = d.Gdi; tintWanted[key] = tint; tintIn[key] = t;
                if (pending.Remove(key)) Persist();
                if (k > 0) Log.Write($"gamma: {d.Gdi} refused the warmth together with the dimming; the warmth was eased back to {100 - k * 25}% of what was asked");
                return Put.Ok;
            }
            if (r != Put.Refused || IsNeutral(tint)) break;
        }
        if (applied.TryGetValue(key, out var prev)) Install(d, Scaled(orig, prev, TintOf(key)), "write"); else Restore(d);
        return r;
    }

    /// Windows took less warmth than was asked for this display (a ramp that is too dark, or no copy to protect it): it is asked again.
    public static bool Eased(Display d) { lock (gate) return tintWanted.TryGetValue(d.Key, out var w) && tintIn.TryGetValue(d.Key, out var i) && w != i; }
    /// The warmth is still on the display (not neutral), whatever was asked for.
    public static bool TintHeld(Display d) { lock (gate) return !IsNeutral(TintOf(d.Key)); }

    /// Puts one display's ramp back. True when it is back (or was never changed).
    public static bool Restore(Display d) {
        lock (gate) {
            string key = d.Key;
            if (!saved.TryGetValue(key, out var orig)) { applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); return true; }
            var put = Install(d, orig, "restore", out bool moved);
            if (moved) {
                // The original goes on waiting for its own monitor (in memory and in the file) and the dimming is dropped, so a later
                // Reapply puts the original back there and never dims it again. (The check and the set are one step: a swap between
                // an earlier look and the set lands here too.)
                saved.Remove(key); pending[key] = orig; applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); Persist();
                return false;
            }
            if (put != Put.Ok) return false;   // kept (and in the file) until it is verified back
            saved.Remove(key); applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); Persist();
            return true;
        }
    }

    /// A monitor that is gone: its ramp goes back if it is still connected, else its original waits (in memory and in the
    /// file) for the next time that monitor shows up.
    public static void Detach(string key, IReadOnlyList<Display> current) {
        lock (gate) {
            if (current.FirstOrDefault(x => x.Key == key) is Display d) { Restore(d); return; }
            if (at.TryGetValue(key, out var gdi)) ResetStale(key, gdi, current);   // its name may be another monitor's by now
            if (saved.Remove(key, out var orig)) pending[key] = orig;
            applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); Persist();
        }
    }

    /// Every display Daylit dimmed back to its own ramp: quit, crash and every other way out. The displays are
    /// enumerated again first, so a ramp never goes to a display that took over the name.
    public static void RestoreAll() {
        List<Display> now;
        try { now = Io.Active(); } catch { now = new(); }
        lock (gate) {
            foreach (var key in saved.Keys.ToList()) Detach(key, now);
            // Originals still waiting (an unplugged monitor's, a crashed run's, or one a failed restore left) go back too when their
            // own monitor is here, each through the guarded install against its own identity.
            foreach (var (key, orig) in pending.ToList())
                if (now.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(d, orig, "pending restore on exit") == Put.Ok) { pending.Remove(key); Persist(); }
        }
    }
    /// Forgets everything (tests only).
    internal static void Clear() { lock (gate) { saved.Clear(); applied.Clear(); tintWanted.Clear(); tintIn.Clear(); at.Clear(); pending.Clear(); stopped.Clear(); foreignAt.Clear(); lastRead.Clear(); backupOk = true; } }

    /// A ramp of ours on `gdi` that now belongs to another monitor (not dimmed by us) is taken off with the default ramp.
    static void ResetStale(string key, string gdi, IReadOnlyList<Display> current) {
        var holder = current.FirstOrDefault(x => x.Gdi == gdi);
        if (holder == null || holder.Key == key || applied.ContainsKey(holder.Key) || holder.Hdr) return;
        // Only the very ramp Daylit last wrote to that name (within a few counts) is taken off: whatever the new holder has loaded
        // since, its own calibration even if it is close to ours, is left alone.
        var cur = new ushort[Size];
        if (!lastRead.TryGetValue(gdi, out var wrote) || !Get(gdi, cur) || !Close(cur, wrote, 4)) return;
        // Daylit's last write there was the display's own ramp (nothing tinted or dimmed): the new holder may have the same one, and
        // there is nothing of ours to take off.
        if (saved.TryGetValue(key, out var orig) && Close(wrote, orig, 4)) return;
        var linear = new ushort[Size];
        for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) linear[c * 256 + i] = (ushort)(i * 257);
        // Through the guarded install, against the monitor that holds the name: if the name changes hands again, nothing is written.
        if (Install(holder, linear, "reset") == Put.Ok) Log.Write($"gamma: {gdi} now belongs to another monitor; its ramp was reset");
    }

    /// After a display change or wake: `current` is the fresh enumeration. The dimming goes back on only for the same
    /// device path, wherever its name went; a display in HDR gets nothing (its ramp goes back); a ramp of ours left on
    /// a name that now belongs to another monitor is taken off with the default ramp; originals that were waiting for
    /// their monitor are put back when it is here.
    public static void Reapply(IReadOnlyList<Display> current) {
        lock (gate) {
            stopped.Clear();   // a display change: another go
            foreach (var (key, gdi) in at.ToList()) ResetStale(key, gdi, current);
            foreach (var key in saved.Keys.ToList()) {
                var d = current.FirstOrDefault(x => x.Key == key);
                if (d == null) { Detach(key, current); continue; }
                if (d.Hdr) { Restore(d); continue; }
                if (!applied.TryGetValue(key, out var f)) continue;
                // The same write as any other, so a ramp that is too dark gets the warmth eased back instead of failing.
                if (Write(d, f, tintWanted.GetValueOrDefault(key, Neutral)) == Put.Ok) at[key] = d.Gdi;
                else { applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); Log.Write($"gamma: could not set the ramp again on {d.Gdi}"); }   // the next write tries
            }
            foreach (var (key, orig) in pending.ToList())
                if (current.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(d, orig, "pending restore") == Put.Ok) { pending.Remove(key); Persist(); }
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
            var now = new ushort[Size];
            if (!Get(d.Gdi, now)) return false;
            if (Close(now, Scaled(orig, f, t))) return true;
            // A ramp that is not ours may be another monitor's, read through a name it took over: never adopted as this one's original.
            // The identity is confirmed before AND after a second read, and the two reads must be the same ramp, so a dock that swaps
            // and settles back around one read is not taken for a steady state. Only then is anything saved.
            if (!Behind(d, "verify")) return false;
            var again = new ushort[Size];
            if (!Get(d.Gdi, again) || !Behind(d, "verify") || !now.SequenceEqual(again)) return false;
            if (Close(again, Scaled(orig, f, t))) return true;
            // Another program replaced the ramp. The first time it counts as the display's new original and the factors go
            // on top; if it changes again within 10 minutes Daylit stops changing this display rather than fight.
            if (!ours) {
                if (foreignAt.TryGetValue(key, out var seen) && DateTime.UtcNow - seen < TimeSpan.FromMinutes(10)) {
                    saved.Remove(key); applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); stopped.Add(key); Persist();
                    Log.Write($"gamma: {d.Gdi} changed again by another program within 10 minutes; software dimming and warmth are off for it until a display change or reload");
                    return true;
                }
            }
            Log.Write($"gamma: {d.Gdi} was " + (ours ? "reset by the colour profile change" : "changed by another program") + "; its ramp is now the original and the dimming and warmth go on top");
            // The copy in the file must follow the new original. If it cannot be saved nothing is adopted: the display keeps the ramp it
            // has (no warmth, no dimming written over it), Daylit's record stays as it was, and this is tried again at the next look. A crash
            // during a lasting disk failure may bring back the previous profile's ramp: the other displays' copies are never touched.
            saved[key] = now;
            if (!Persist()) {
                saved[key] = orig;
                Log.Write($"gamma: could not save a copy of the new ramp of {d.Gdi}; it is left as it is until it can");
                return false;
            }
            if (!ours) foreignAt[key] = DateTime.UtcNow;
            if (Install(d, Scaled(now, f, t), "verify") != Put.Ok) { applied.Remove(key); at.Remove(key); tintWanted.Remove(key); tintIn.Remove(key); return false; }
            return true;
        }
    }

    /// At start: ramps a Daylit that did not exit cleanly left dimmed go back, each on the display with the same device
    /// path. One that cannot be put back (its monitor is not connected, in HDR, or the ramp is refused) stays in the file.
    public static void RecoverAfterCrash() {
        List<Display> now;
        try { now = Io.Active(); } catch { now = new(); }
        lock (gate) {
            try {
                if (!File.Exists(File_)) return;
                var left = System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, ushort[]>>(File.ReadAllText(File_)) ?? new();
                foreach (var (key, ramp) in left) {
                    if (ramp.Length != Size) continue;
                    if (key.StartsWith("DISPLAY") || key.StartsWith(@"\\.\DISPLAY")) { Log.Write($"gamma: dropped a saved ramp that was kept by display name ({key})"); continue; }   // an older file: the name may be another monitor now
                    if (now.FirstOrDefault(x => x.Key == key) is Display d && !d.Hdr && Install(d, ramp, "recovery") == Put.Ok) Log.Write($"gamma: put {d.Gdi} back after an unclean exit");
                    else pending[key] = ramp;
                }
                Persist();
            } catch (Exception e) { Log.Write("gamma: " + e.Message); }
        }
    }

    /// Writes the copies of the originals (to a new file that then replaces the old one, so a failed write never leaves half a
    /// file). False when it could not.
    static bool backupOk = true;   // the last Persist took
    static bool Persist() {
        try {
            var all = new Dictionary<string, ushort[]>(pending);
            foreach (var (k, v) in saved) all[k] = v;
            if (all.Count == 0) { File.Delete(File_); return backupOk = true; }
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            var tmp = File_ + ".tmp";
            File.WriteAllText(tmp, System.Text.Json.JsonSerializer.Serialize(all));
            File.Move(tmp, File_, overwrite: true);
            return backupOk = true;
        } catch { return backupOk = false; }   // the dimming still works; only the crash recovery is lost
    }
}
