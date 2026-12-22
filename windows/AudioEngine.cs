// Keeps the Windows default audio devices on the first eligible entry of their lists: applies what AudioScheduler decides, and builds
// the `--mic` report. The app side is mac/Sources/Daylit/AudioPriority.swift. No COM or Win32 here: the devices are read and the
// default is written through the two interfaces below (AudioDevices.cs; fakes in the tests).
//
// `inputs`/`outputs` drive the console and multimedia roles, `communications` the communications role, each with its own scheduler.
// Without communications lists that role is never touched.
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Daylit;

/// Reads of the system. Nothing here can change anything.
interface IAudioSystem {
    AudioWorld World();
    /// The endpoint ID of the current default, or null.
    string? DefaultUid(AudioDirection d, AudioRole role);
}

/// The only write of this feature. Throws when Windows does not take it.
interface IAudioDefaultSetter {
    void SetDefault(string uid, AudioRole role);
}

sealed class AudioEngine {
    /// One set of lists and the roles they drive.
    sealed class Group(IAudioSystem system, string prefix, AudioRole[] roles) : IAudioProvider {
        public readonly string Prefix = prefix;   // in front of "input"/"output" in the log
        public readonly AudioRole[] Roles = roles;
        public AudioScheduler Scheduler = null!;
        public readonly Dictionary<AudioDirection, string> LastStay = [];   // the last "stays put" line, so only a different outcome is logged
        public AudioWorld World() => system.World();
        public string? DefaultUid(AudioDirection d) => AudioScheduler.Current(Roles.Select(r => system.DefaultUid(d, r)).ToList());
    }

    static readonly AudioDirection[] Directions = [AudioDirection.Input, AudioDirection.Output];

    readonly IAudioSystem system;
    readonly IAudioDefaultSetter setter;
    readonly Action<string> log;
    readonly Group main, comms;
    readonly HashSet<string> told = [];   // problems already logged, so a repeating one is logged once
    string? applied;                      // the block in use, as text, to tell a changed one

    public AudioEngine(IAudioSystem system, IAudioDefaultSetter setter, Action<string> log) {
        this.system = system; this.setter = setter; this.log = log;
        main = new Group(system, "", [AudioRole.Console, AudioRole.Multimedia]);
        comms = new Group(system, "communications ", [AudioRole.Communications]);
        main.Scheduler = new AudioScheduler(main); comms.Scheduler = new AudioScheduler(comms);
    }

    Group[] Groups => [main, comms];
    public bool IsOn => Groups.Any(g => g.Scheduler.IsOn);
    public bool HasPending => Groups.Any(g => g.Scheduler.HasPending);

    /// The block if it is valid and has at least one list, else null.
    public static AudioConfig? Usable(AudioConfig? c) =>
        c != null && AudioPriority.Validate(c).Count == 0 && (c.HasLists || c.CommunicationsBlock?.HasLists == true) ? c : null;

    /// A new config: an invalid block is logged and ignored; no list means that default is left alone. An unchanged block
    /// (a reload for something else) starts nothing, so a choice made by hand stays.
    public void Configure(AudioConfig? c, double now) {
        if (c != null && AudioPriority.Validate(c) is { Count: > 0 } problems) log($"audio: ignored: {string.Join("; ", problems)}");
        var next = Usable(c);
        var text = next == null ? null : JsonSerializer.Serialize(next);
        if (text == applied) return;
        applied = text;
        told.Clear();
        foreach (var g in Groups) g.LastStay.Clear();
        main.Scheduler.Configure(next, now);
        comms.Scheduler.Configure(next?.CommunicationsBlock, now);
    }

    public void Event(AudioEvent e, double now) { foreach (var g in Groups) g.Scheduler.Event(e, now); }
    public void Refresh(double now) { foreach (var g in Groups) g.Scheduler.Refresh(now); }

    /// A default device notification (one per role and per write): every direction is read again.
    public void DefaultsMaybeChanged(double now) {
        foreach (var g in Groups)
            foreach (var d in Directions)
                if (g.Scheduler.IsOn) g.Scheduler.DefaultChanged(d, g.DefaultUid(d), now);
    }

    /// Applies the decisions that are due.
    public void Tick(double now) {
        foreach (var g in Groups) {
            if (!g.Scheduler.HasPending) continue;
            var seen = Directions.ToDictionary(d => d, g.DefaultUid);
            foreach (var (d, decision) in g.Scheduler.Due(now)) Apply(g, d, decision, seen[d], now);
        }
    }

    void Note(string line) { if (told.Add(line)) log(line); }

    void Apply(Group g, AudioDirection d, AudioDecision decision, string? defaultAtStart, double now) {
        var list = g.Scheduler.Lists[d];
        var world = system.World();
        var reports = AudioPriority.Report(d, list, world);
        var at = g.Prefix + AudioPriority.Word(d);
        foreach (var r in reports.Where(r => r.Why.StartsWith("ambiguous", StringComparison.Ordinal)))
            Note($"audio: {at} entry {r.Index + 1} \"{r.Label}\" skipped: {r.Why}");
        string? Name(string? uid) => world.Devices(d).FirstOrDefault(x => x.Uid == uid)?.Name;
        var before = g.Roles.Select(r => system.DefaultUid(d, r)).ToList();
        if (decision.Device is not { } dev) {
            var line = AudioPriority.StayLine(d, Name(before[0]), reports)?.Insert("audio: ".Length, g.Prefix);
            if (line == null) g.LastStay.Remove(d);
            else if (g.LastStay.GetValueOrDefault(d) != line) { g.LastStay[d] = line; log(line); }
            return;
        }
        g.LastStay.Remove(d);
        // Right before writing: the device may have gone since the decision was read.
        if (world.Devices(d).All(x => x.Uid != dev.Uid)) return;
        if (before.All(x => x == dev.Uid)) return;
        // Someone else changed the default while this ran (its notification is queued behind us): that is their choice.
        if (AudioScheduler.Current(before) != defaultAtStart) return;

        string? error = null;
        for (int i = 0; i < g.Roles.Length; i++) {
            if (before[i] == dev.Uid) continue;
            try { setter.SetDefault(dev.Uid, g.Roles[i]); } catch (Exception e) { error ??= e.Message; }
        }
        // Read back: only what Windows kept counts.
        var after = g.Roles.Select(r => system.DefaultUid(d, r)).ToList();
        var written = AudioScheduler.Current(after);
        if (written != AudioScheduler.Current(before) && written != null) g.Scheduler.WillWrite(d, written, now);   // the notifications come after this turn
        var missed = g.Roles.Where((_, i) => after[i] != dev.Uid).ToList();
        var from = Name(before.FirstOrDefault(x => x != dev.Uid));
        var why = error ?? "Windows did not keep the change";
        if (missed.Count == 0)
            log(AudioPriority.LogLine(d, from, dev, decision.Reason).Insert("audio: ".Length, g.Prefix));
        else if (missed.Count < g.Roles.Length)
            Note($"audio: {at}: {dev.Name} is the default for {Roles(g.Roles.Except(missed))} but not for {Roles(missed)} ({why}); not retrying");
        else Note($"audio: could not set the default device, leaving it alone ({why})");
    }

    static string Roles(IEnumerable<AudioRole> roles) => string.Join(" and ", roles.Select(r => r.ToString().ToLowerInvariant()));

    // MARK: --mic

    /// `Daylit --mic`: what each list would do. It only takes the reading side, so it cannot change anything.
    public static JsonObject DryRun(IAudioSystem system, AudioConfig audio) {
        var world = system.World();
        var result = new JsonObject {
            ["host"] = world.Host, ["lidClosed"] = world.LidClosed,
            ["usbAttached"] = new JsonArray(world.Usb.Order(StringComparer.Ordinal).Select(x => (JsonNode?)JsonValue.Create(x)).ToArray()),
            ["inputs"] = Section(system, world, AudioDirection.Input, audio.List(AudioDirection.Input), [AudioRole.Console, AudioRole.Multimedia]),
            ["outputs"] = Section(system, world, AudioDirection.Output, audio.List(AudioDirection.Output), [AudioRole.Console, AudioRole.Multimedia]),
        };
        if (audio.CommunicationsBlock is { HasLists: true } c)
            result["communications"] = new JsonObject {
                ["inputs"] = Section(system, world, AudioDirection.Input, c.List(AudioDirection.Input), [AudioRole.Communications]),
                ["outputs"] = Section(system, world, AudioDirection.Output, c.List(AudioDirection.Output), [AudioRole.Communications]),
            };
        return result;
    }

    static JsonObject Section(IAudioSystem system, AudioWorld world, AudioDirection d, AudioEntry[] list, AudioRole[] roles) {
        var current = roles.Select(r => system.DefaultUid(d, r)).ToList();
        string? Name(string? uid) => world.Devices(d).FirstOrDefault(x => x.Uid == uid)?.Name;
        var section = new JsonObject {
            ["devices"] = new JsonArray(world.Devices(d).Select(x => (JsonNode?)new JsonObject {
                ["name"] = x.Name, ["uid"] = x.Uid, ["transport"] = JsonNamingPolicy.CamelCase.ConvertName(x.Transport.ToString()),
                ["default"] = x.Uid == current[0] }).ToArray()),
            ["default"] = Name(current[0]),
            ["roles"] = new JsonObject(roles.Select((r, i) => KeyValuePair.Create(r.ToString().ToLowerInvariant(), (JsonNode?)JsonValue.Create(Name(current[i]))))),
            ["entries"] = new JsonArray(AudioPriority.Report(d, list, world).Select(r => (JsonNode?)new JsonObject {
                ["entry"] = r.Index + 1, ["label"] = r.Label, ["device"] = r.Device?.Name, ["eligible"] = r.Eligible, ["why"] = r.Why }).ToArray()),
        };
        if (list.Length == 0) section["note"] = $"no list: Daylit never changes the default {AudioPriority.Word(d)}";
        else if (AudioPriority.Decide(d, list, world, AudioScheduler.Current(current)) is var pick && pick.Device is { } dev) {
            section["pick"] = new JsonObject { ["name"] = dev.Name, ["entry"] = pick.Entry + 1, ["reason"] = pick.Reason };
            section["change"] = true;
        } else { section["pick"] = null; section["change"] = false; section["reason"] = pick.Reason; }
        return section;
    }
}
