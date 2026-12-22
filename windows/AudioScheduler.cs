// When Daylit looks at the default audio devices again, with no COM or timers (the app feeds it events and a clock, and the tests
// feed it a fake one). mac/Sources/DaylitCore/AudioScheduler.swift is the twin. Rules:
// - A list is looked at again only when a fact it depends on differs from the last decision: the devices of its direction (and of the other
//   one when a condition names it), the USB IDs, the lid and the computer's name it mentions. A USB keyboard plugged in does not move a
//   default that the user chose by hand. Start, a config change and wake always look.
// - One decision a second after the last event, but never later than 8 s after the first event of a burst, however often events repeat.
// - A default that changes during the wait, and not by Daylit's own write, is a manual choice: that list's pending decision is dropped and
//   its snapshot brought up to date, so a later unrelated event does not bring it back.
// - A default that changes to a device first seen within 10 s (or not listed yet) is Windows selecting a newly available device, not a
//   choice. That starts or extends the direction's pending decision.
// - A default that moves away from a device that is no longer there is Windows' fallback, not a choice: nothing is dropped, and the
//   device's own event decides.
// - The app reports both directions on any default notification: a direction whose default is the one last reported did not change.
//
// A direction here can stand for two Windows roles (console and multimedia). Its default is then one ID when both agree, and both IDs
// joined by a line break when they differ (`Current`); the rules above look at the parts that changed.
namespace Daylit;

/// The facts one list's decision depends on.
sealed record AudioFacts(string Devices, string Usb, bool? LidClosed, string? Host);

/// What the scheduler reads from the system.
interface IAudioProvider {
    AudioWorld World();
    string? DefaultUid(AudioDirection d);
}

enum AudioEvent { Start, Config, DeviceList, Usb, Lid, Host, Wake }

sealed class AudioScheduler {
    public const double Quiet = 1;
    public const double Deadline = 8;
    const double OwnWriteWindow = 5;
    /// How long a device counts as newly available after it was first seen.
    const double NewDeviceWindow = 10;

    sealed class Pending(double first) {
        public readonly double First = first;
        public double Last = first;
        public readonly HashSet<string> Appeared = [];
    }

    readonly IAudioProvider provider;
    readonly Dictionary<AudioDirection, AudioEntry[]> lists = [];
    readonly Dictionary<AudioDirection, AudioFacts> snapshot = [];
    readonly Dictionary<AudioDirection, Pending> pending = [];
    readonly Dictionary<AudioDirection, Dictionary<string, double>> firstSeen = [];   // when each device of each direction was first seen
    readonly Dictionary<AudioDirection, string?> lastReported = [];
    readonly List<(AudioDirection d, string uid, double at)> ownWrites = [];

    public AudioScheduler(IAudioProvider provider) => this.provider = provider;

    public IReadOnlyDictionary<AudioDirection, AudioEntry[]> Lists => lists;
    public bool HasPending => pending.Count > 0;
    public bool IsOn => lists.Count > 0;

    /// The default of a direction across several roles, as one string: the ID they share, or each role's joined by line breaks.
    public static string? Current(IReadOnlyList<string?> roles) =>
        roles.Distinct().Count() == 1 ? roles[0] : string.Join("\n", roles.Select(x => x ?? ""));

    /// A new config: everything pending is forgotten, the snapshots too, and both lists look again.
    public void Configure(AudioConfig? audio, double now) {
        lists.Clear(); snapshot.Clear(); pending.Clear(); ownWrites.Clear(); firstSeen.Clear(); lastReported.Clear();
        foreach (var d in new[] { AudioDirection.Input, AudioDirection.Output })
            if (audio?.List(d) is { Length: > 0 } l) lists[d] = l;
        // The snapshot starts with what is there now, so "appeared in this burst" is never every device that existed before the first decision.
        if (IsOn) {
            var w = provider.World();
            foreach (var (d, l) in lists) { snapshot[d] = Facts(d, l, w); lastReported[d] = provider.DefaultUid(d); }
            Read(w, double.NegativeInfinity);   // what is there at the start is not new
        }
        Event(AudioEvent.Config, now);
    }

    public void Event(AudioEvent e, double now) {
        if (!IsOn) return;
        var w = provider.World();
        var fresh = Read(w, now);
        bool forces = e is AudioEvent.Start or AudioEvent.Config or AudioEvent.Wake;   // the others only when a fact differs
        foreach (var (d, list) in lists) {
            if (e == AudioEvent.Wake) lastReported[d] = provider.DefaultUid(d);
            var appeared = fresh[d];
            if (!forces && snapshot.TryGetValue(d, out var s) && Facts(d, list, w) == s) {
                // Nothing differs from the last decision, but a device that came back while a decision waits must still count as appeared.
                if (pending.TryGetValue(d, out var p) && appeared.Count > 0) { p.Last = now; p.Appeared.UnionWith(appeared); }
                continue;
            }
            if (!pending.TryGetValue(d, out var q)) pending[d] = q = new Pending(now);
            q.Last = now;
            q.Appeared.UnionWith(appeared);
        }
    }

    /// Looks at the devices without deciding anything (the app's periodic check), so one that became selectable silently gets its first-seen time.
    public void Refresh(double now) { if (IsOn) Read(provider.World(), now); }

    /// Notes the first-seen time of the devices of both directions and forgets those that are gone. Returns the ones first seen now.
    Dictionary<AudioDirection, HashSet<string>> Read(AudioWorld w, double now) {
        var fresh = new Dictionary<AudioDirection, HashSet<string>>();
        foreach (var d in new[] { AudioDirection.Input, AudioDirection.Output }) {
            var here = Uids(d, w);
            var before = firstSeen.GetValueOrDefault(d) ?? [];
            fresh[d] = here.Where(u => !before.ContainsKey(u)).ToHashSet();
            firstSeen[d] = here.ToDictionary(u => u, u => before.TryGetValue(u, out var at) ? at : now);
        }
        return fresh;
    }

    static HashSet<string> Uids(AudioDirection d, AudioWorld w) => w.Devices(d).Select(x => x.Uid).ToHashSet();

    /// A decision that could not be applied because the facts moved under it: look again, after the usual settling.
    public void Retry(AudioDirection d, double now) { if (lists.ContainsKey(d)) pending[d] = new Pending(now); }

    /// Daylit wrote this default: its own notification is not a manual choice.
    public void WillWrite(AudioDirection d, string uid, double now) => ownWrites.Add((d, uid, now));

    /// A default changed (the app's listener). Returns whether it was a manual choice that dropped a pending decision.
    public bool DefaultChanged(AudioDirection d, string? uid, double now) {
        bool known = lastReported.TryGetValue(d, out var last);
        if (known && last == uid) return false;   // this direction did not change: the app reports both on any notification
        lastReported[d] = uid;
        ownWrites.RemoveAll(w => now - w.at > OwnWriteWindow);
        int i = ownWrites.FindIndex(w => w.d == d && w.uid == uid);
        if (i >= 0) { ownWrites.RemoveAt(i); return false; }
        if (!lists.TryGetValue(d, out var list)) return false;
        var world = provider.World();
        var fresh = Read(world, now)[d];
        // The roles that changed: what each had and has now ("" = no default).
        string[] was = (last ?? "").Split('\n'), now_ = (uid ?? "").Split('\n');
        var changed = Enumerable.Range(0, Math.Max(was.Length, now_.Length))
            .Select(n => (from: was[Math.Min(n, was.Length - 1)], to: now_[Math.Min(n, now_.Length - 1)]))
            .Where(c => c.from != c.to).ToList();
        var here = Uids(d, world);
        if (changed.All(c => c.from != "" && !here.Contains(c.from))) return false;   // what it was is gone: Windows' fallback
        var arrived = changed.Select(c => c.to).Where(to => to != "" && (
            (pending.TryGetValue(d, out var q) && q.Appeared.Contains(to)) || fresh.Contains(to)
            || now - (firstSeen[d].TryGetValue(to, out var at) ? at : now) <= NewDeviceWindow)).ToList();
        if (arrived.Count > 0) {
            if (!pending.TryGetValue(d, out var p)) pending[d] = p = new Pending(now);
            foreach (var to in arrived) if (p.Appeared.Add(to)) p.Last = now;
            return false;
        }
        bool dropped = pending.Remove(d);
        snapshot[d] = Facts(d, list, world);
        return dropped;
    }

    /// The decisions that are due now. The caller applies each one and calls `WillWrite` for what it wrote.
    public Dictionary<AudioDirection, AudioDecision> Due(double now) {
        var result = new Dictionary<AudioDirection, AudioDecision>();
        var ready = pending.Where(p => now - p.Value.First >= Deadline || now - p.Value.Last >= Quiet).Select(p => p.Key).ToList();
        if (ready.Count == 0) return result;
        var world = provider.World();
        Read(world, now);
        foreach (var d in ready) {
            pending.Remove(d);
            if (!lists.TryGetValue(d, out var list)) continue;
            snapshot[d] = Facts(d, list, world);
            result[d] = AudioPriority.Decide(d, list, world, provider.DefaultUid(d));
        }
        return result;
    }

    public static AudioFacts Facts(AudioDirection d, IReadOnlyList<AudioEntry> list, AudioWorld world) {
        var conds = list.Where(e => e.When != null).Select(e => e.When!).ToList();
        var wanted = conds.SelectMany(c => (c.Usb ?? []).Concat(c.UsbAll ?? []).Concat(c.UsbAbsent ?? [])).Select(x => x.Trim().ToLowerInvariant()).ToHashSet();
        var devices = world.Devices(d).Select(x => (d == AudioDirection.Input ? "in:" : "out:") + x.Uid).ToHashSet();
        if (conds.Any(c => c.Input != null)) devices.UnionWith(world.Inputs.Select(x => "in:" + x.Uid));
        if (conds.Any(c => c.Output != null)) devices.UnionWith(world.Outputs.Select(x => "out:" + x.Uid));
        static string Set(IEnumerable<string> s) => string.Join("\n", s.Distinct().Order(StringComparer.Ordinal));
        var usb = world.Usb is { } listed ? Set(listed.Select(x => x.ToLowerInvariant()).Where(wanted.Contains)) : wanted.Count > 0 ? "unknown" : "";
        return new AudioFacts(Set(devices), usb,
                              d == AudioDirection.Input || conds.Any(c => c.Lid != null) ? world.LidClosed : null,
                              conds.Any(c => c.Host != null) ? MonitorMatch.Fold(world.Host) : null);
    }
}
