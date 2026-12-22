// Command-line helpers for setting Daylit up (by hand or by an AI agent; see AGENTS.md).
// Daylit is a GUI app, so pipe its output to wait for it:  Daylit.exe --list-monitors | Out-String
//   --list-monitors   connected monitors as JSON, with the "match" text to use in config.json
//   --check-config    validates %APPDATA%\Daylit\config.json against the connected monitors
// Both print JSON on stdout and exit 0 when fine, 1 when something needs fixing. An unknown flag, a missing or an
// extra argument prints the usage to stderr and exits 2 (CliArgs.cs decides).
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Daylit;

static class Cli {
    [DllImport("kernel32")] static extern bool AttachConsole(int pid);

    static readonly JsonSerializerOptions Out = new() { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };   // readable quotes and accents

    /// Null when the arguments are not a CLI command (start the tray app as usual).
    public static int? Run(string[] args) {
        var decision = CliArgs.Classify(args);
        if (decision == CliDecision.App) return null;
        AttachConsole(-1);   // so the output shows when run from a terminal without a pipe
        if (decision == CliDecision.Usage) return Usage();   // unknown flag, missing or extra argument: stderr, exit 2
        var cmd = args[0].ToLowerInvariant();
        if (cmd == "--render-snapshots") return Snapshots.Render(args[1]);
        if (cmd == "--compare-snapshots") return Snapshots.Compare(args[1], args[2]);
        if (cmd == "--mic") {   // reads only; needs no running app
            var (report, why) = AudioController.DryRun();
            if (report == null) Console.Error.WriteLine(why); else Console.Out.WriteLine(report);
            Console.Out.Flush(); Console.Error.Flush();
            return report == null ? 1 : 0;
        }
        if (cmd == "--display") {
            // Putting the displays to sleep changes nothing Daylit has to undo, so it needs no running app.
            if (Win.SleepDisplays() is { } why) { Console.Out.WriteLine(why); Console.Out.Flush(); return 1; }
            Console.Out.WriteLine("the screens were put to sleep; move the mouse to wake them"); Console.Out.Flush();
            return 0;
        }
        var (json, code) = cmd switch {
            "--list-monitors" => ListMonitors(),
            "--check-config" => CheckConfig(),
            "--version" => (UpdateCheck.VersionLine(Controller.AppVersion), 0),
            _ => (Help, 0),
        };
        Console.Out.WriteLine(json);
        Console.Out.Flush();
        return code;
    }

    static int Usage() { Console.Error.WriteLine(Help); Console.Error.Flush(); return 2; }

    const string Help = """
        Daylit — monitor brightness from the sun or Home Assistant.
          Daylit.exe                  start the tray app
          Daylit.exe --list-monitors  connected monitors as JSON (use "match" in config.json)
          Daylit.exe --check-config   validate %APPDATA%\Daylit\config.json
          Daylit.exe --version        the installed version
          Daylit.exe --mic            dry run of the audio lists: each entry, whether it is eligible and why not, and the input and output Daylit would pick (changes nothing)
          Daylit.exe --display sleep  put every screen to sleep (the PC stays awake; move the mouse to wake them)
          Daylit.exe --render-snapshots <dir>               UI snapshots for the visual tests
          Daylit.exe --compare-snapshots <baseline> <dir>   compare them; exit 1 on a change
          Daylit.exe --help | -h | /?   show this help
        Pipe the output to wait for it, e.g.  Daylit.exe --list-monitors | Out-String
        """;

    /// A short, stable part of the monitor name: the model ("AW3821DW") rather than the brand.
    static string SuggestMatch(string friendly) => ConfigPatch.SuggestMatch(friendly);

    static (string, int) ListMonitors() {
        var (cfg, _) = Config.Load();
        var list = Native.ActiveDisplays().Select(d => {
            var m = new Mon(d, Mon.Match(d, cfg.Monitors));
            int? level = null;
            if (!d.Internal) try { level = m.Read(); } catch { }
            return new {
                name = d.Friendly,
                match = SuggestMatch(d.Friendly),
                display = d.Gdi,
                builtIn = d.Internal,
                hdr = d.Hdr,
                control = d.Internal ? "none (built-in screens are left to Windows)" : m.Control,
                brightness = level,
                controllable = !d.Internal && level != null,
                configuredAs = m.Spec?.Label ?? m.Spec?.Match,
            };
        }).ToList();
        return (JsonSerializer.Serialize(new { monitors = list }, Out), 0);
    }

    static (string, int) CheckConfig() {
        bool exists = File.Exists(Config.PathName);
        var (cfg, error) = Config.Load();
        var displays = Native.ActiveDisplays().Where(d => !d.Internal).ToList();
        var problems = new List<string>();
        if (error != null) problems.Add(error);
        if (cfg.Audio is { } audio) problems.AddRange(AudioPriority.Validate(audio));   // a bad block turns only audio off
        var lightsNotes = new List<string>();
        var monitors = (cfg.Monitors ?? []).Select(m => {
            var hit = displays.FirstOrDefault(d => ReferenceEquals(Mon.Match(d, cfg.Monitors), m));
            var ha = m.HomeAssistant;
            if (ha != null && cfg.Effective != Source.HomeAssistant)
                problems.Add($"monitor \"{m.Match}\" has homeAssistant entities but the source is {cfg.Effective}");
            if ((m.NightLights != null || ha?.NightLights != null) && (cfg.Effective != Source.HomeAssistant || string.IsNullOrWhiteSpace(cfg.HomeAssistant?.Lights)))
                lightsNotes.Add($"monitor \"{m.Match}\": nightLights needs homeAssistant.lights; without it the lights count as off");
            return new { match = m.Match, label = m.Label, connected = hit?.Friendly };
        }).ToList();
        bool tokenStored = cfg.Effective == Source.HomeAssistant && Cred.Stored(cfg.TokenName);
        var notes = new List<string>();
        notes.AddRange(lightsNotes);
        notes.AddRange(MonitorMatch.Notes(displays.Select(d => d.Friendly).ToList(), (cfg.Monitors ?? []).Select(m => (string?)m.Match).ToList()));
        if (!exists) notes.Add("no config.json: Daylit runs with sliders and hotkeys only");
        foreach (var m in monitors.Where(m => m.connected == null)) notes.Add($"monitor \"{m.match}\" is not connected right now (fine if it is used elsewhere)");
        if (cfg.Effective == Source.HomeAssistant && !tokenStored)
            notes.Add($"no Home Assistant token stored yet as \"{cfg.TokenName}\": the app asks for it on start (the user pastes it)");
        // Read only: the check never approves or remembers an address.
        if (cfg.Effective == Source.HomeAssistant) {
            var remembered = TokenGate.Remembered;
            if (TokenDestinationRule.Decide(TokenGate.Destination(cfg.HomeAssistant), remembered, () => tokenStored) == TokenDestinationRule.Decision.Ask)
                notes.Add(remembered == null
                    ? "no Home Assistant address is approved for this computer's token yet: nothing is sent until the user chooses Use in the panel"
                    : "homeAssistant.url or tokenName changed since this computer last used its token: nothing is sent until the user chooses Use in the panel");
        }
        if (cfg.Effective == Source.HomeAssistant && cfg.HomeAssistant?.Url is { } haUrl && Config.IsCleartextToNonLocal(haUrl))
            notes.Add("homeAssistant.url is http:// to a host outside the local network: the token travels unencrypted; use https://");
        if (cfg.Effective != Source.HomeAssistant && cfg.HomeAssistant?.Push == true)
            notes.Add($"homeAssistant.push is on but the source is {cfg.Effective}: push updates only run with Home Assistant");
        var result = new {
            ok = problems.Count == 0,
            path = Config.DisplayPath,
            exists,
            source = cfg.Effective.ToString(),
            problems,
            notes,
            monitors,
            // the numbers in use, defaults included
            tuning = TuningField.All.ToDictionary(f => f.Id, f => TuningField.SetValues(cfg.Tuning).GetValueOrDefault(f.Id, f.Default))
                .Append(new KeyValuePair<string, double>("theme.room", cfg.Tuned.Room ? 1 : 0)).ToDictionary(),
            homeAssistant = cfg.Effective == Source.HomeAssistant ? new { url = "[redacted]", tokenName = cfg.TokenName, tokenStored, push = PushRule.IsOn(cfg.HomeAssistant?.Push) } : null,
        };
        return (JsonSerializer.Serialize(result, Out), problems.Count == 0 ? 0 : 1);
    }
}
