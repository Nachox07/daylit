// Settings file: %APPDATA%\Daylit\config.json. Every key is optional; no file = zero config
// (detected monitors, sliders and hotkeys, no automatic mode). See config.example.json.
using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Daylit;

enum Source { Off, Sun, HomeAssistant }

sealed class Location {
    // Both required, as on the Mac: a missing longitude is not 0° (the sun would follow the wrong place).
    [JsonRequired] public double Latitude { get; set; }
    [JsonRequired] public double Longitude { get; set; }
}

sealed class HaConfig {
    public string? Url { get; set; }
    public string? TokenName { get; set; }
    public string? AutoSwitch { get; set; }   // input_boolean; without it, automatic mode is a local setting
    public string? Sun { get; set; }
    public string? Cover { get; set; }
    public string? Lights { get; set; }
    public string? Light { get; set; }        // optional outdoor light sensor (solar power W, or lux): a cloudy day dims the monitors
    public bool? Push { get; set; }           // Home Assistant says when something changed (Push.cs); on unless false
}

sealed class MonitorHa {
    public string? Sensor { get; set; }       // published only when set
    public string? Day { get; set; }          // input_number entities; override the local numbers
    public string? BlindDown { get; set; }
    public string? Night { get; set; }
    public string? NightLights { get; set; }  // optional input_number: the level after sunset with the room lights on
    public string? Set { get; set; }          // input_number: changing it in HA sets this monitor now, even when the PC is idle
}

sealed class MonitorConfig {
    public string? Match { get; set; }        // part of the monitor's name, case-insensitive
    public string? Label { get; set; }
    public string? Control { get; set; }      // macOS only; ignored here (HDR → SDR level, else DDC/CI)
    public double? Day { get; set; }
    public double? BlindDown { get; set; }
    public double? Night { get; set; }
    public double? NightLights { get; set; }  // optional: after sunset with the room lights on (none: night + the lights boost)
    public double? Contrast { get; set; }     // fixed contrast 0–100 over DDC/CI (VCP 0x12), set at start and after a display change
    public string? ColorProfile { get; set; }      // color profile to use (Windows: its file name; macOS: its name in ColorSync); missing = leave it alone
    public string? ColorProfileDark { get; set; }  // the same in dark mode, with ColorByAppearance
    public int? ColorPreset { get; set; }          // DDC color preset (VCP 0x14) value, one of those the monitor lists
    public int? ColorPresetDark { get; set; }      // the same in dark mode, with ColorByAppearance
    public bool? ColorByAppearance { get; set; }   // true: colorProfile / colorPreset are for light mode and the *Dark ones for dark mode
    [JsonIgnore] public int? SwitchToNumber => InputRule.Whole(SwitchTo);
    public InputConfig?[]? Inputs { get; set; }  // VCP 0x60 values and names (InputRule): names for the inputs the monitor lists; the only ones offered when it lists none
    public double? SwitchTo { get; set; }     // the input the input hotkey sends this monitor to
    public double? DimBelow { get; set; }     // 0–90: how far software dimming may go below hardware 0 (Rules.cs DimBelow); missing or 0 = off
    public bool? SoftwareDim { get; set; }    // true: a monitor with no hardware control is dimmed in software (Rules.cs SoftDim); default off
    public double? Warmth { get; set; }       // 0–100: how warm the picture gets in the evening (Rules.cs Warmth); missing or 0 = off
    public bool? WarmthNightOnly { get; set; }   // true: warm only once the sun has set (Rules.cs Warmth.Window); default off
    public MonitorHa? HomeAssistant { get; set; }
}

/// `sleepScreens` in config.json: how Sleep Screens behaves (SleepScreensRule).
sealed class SleepScreensConfig {
    public double? Delay { get; set; }          // seconds to wait before the screens sleep, 0–60 (default 5)
    public bool? WakeOnDevices { get; set; }    // wake the screens when a keyboard or mouse that went away during the sleep comes back (default true)
}

sealed class Config {
    public string? Source { get; set; }
    public Location? Location { get; set; }
    public bool? PauseOnBattery { get; set; }   // default for the panel switch (true when missing)
    public bool? CheckUpdates { get; set; }     // ask GitHub once a day whether a newer release exists (default true; UpdateCheck)
    public HaConfig? HomeAssistant { get; set; }
    public MonitorConfig[]? Monitors { get; set; }
    public Tuning? Tuning { get; set; }
    public AudioConfig? Audio { get; set; }     // the default input and output are picked from these lists (Audio.cs); a missing list = Daylit never touches that default
    public SleepScreensConfig? SleepScreens { get; set; }   // the wait before Sleep Screens, and waking on a keyboard or mouse coming back
    public string? TurnOffTarget { get; set; }   // the screen the Turn off shortcut acts on, as a monitor's `match`; missing = the screen with the active window (TurnOffTarget)
    [JsonIgnore] public int SleepDelay => SleepScreensRule.Delay(SleepScreens?.Delay);
    [JsonIgnore] public bool WakeOnDevices => SleepScreens?.WakeOnDevices ?? true;
    [JsonIgnore] public Tuning Tuned => Tuning ?? new Tuning();

    public const double DefaultDay = 70, DefaultBlindDown = 40, DefaultNight = 20;
    public string TokenName => TokenDestination.ResolveName(HomeAssistant?.TokenName);
    public bool HasHa => !string.IsNullOrWhiteSpace(HomeAssistant?.Url);

    /// The source in effect, after defaults and consistency checks.
    [JsonIgnore] public Source Effective { get; private set; } = Daylit.Source.Off;

    public static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Daylit");
    public static readonly string PathName = Path.Combine(Dir, "config.json");
    /// The path as %APPDATA%\…, for output a user may paste somewhere (no user name).
    public static string DisplayPath => @"%APPDATA%\Daylit\config.json";

    static readonly JsonSerializerOptions Json = new() {
        PropertyNameCaseInsensitive = true, ReadCommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true };

    /// True when the error text says the file could not be read as a config at all (not JSON for a config): everything in it is
    /// then missing, which is not the user clearing their choices.
    public static bool IsUnreadable(string? error) => error?.StartsWith("config.json is not valid", StringComparison.Ordinal) == true;

    /// Never fails: a broken file gives the defaults plus an error to show in the panel.
    public static (Config cfg, string? error) Load() => Load(PathName);

    public static (Config cfg, string? error) Load(string path) {
        string? text;
        try { text = File.Exists(path) ? File.ReadAllText(path) : null; }
        catch (Exception e) { return (Resolve(new Config(), out _), "config.json is not valid: " + Short(e.Message)); }
        var (c, err, _) = Parse(text);
        return (c, err);
    }

    /// What a problem with the file is about: not JSON for a config, a value that fails a check, or a source it cannot use.
    public enum Problem { None, Json, Value, Source }

    /// The config in the file's text (null: no file), the problem to show, and what kind of problem it is.
    public static (Config cfg, string? error, Problem problem) Parse(string? text) {
        Config c;
        try {
            c = text == null ? new Config() : JsonSerializer.Deserialize<Config>(text, Json) ?? throw new JsonException("the file holds null, not an object");
        } catch (Exception e) {
            return (Resolve(new Config(), out _), "config.json is not valid: " + Short(e.Message), Problem.Json);
        }
        var err = Validate(c);
        if (err != null) {   // keep what is safe: monitors and local settings; drop the source settings
            var safe = new Config { PauseOnBattery = c.PauseOnBattery, CheckUpdates = c.CheckUpdates, Audio = c.Audio, SleepScreens = c.SleepScreens, TurnOffTarget = c.TurnOffTarget, Monitors = c.Monitors?.Where(m => !string.IsNullOrWhiteSpace(m?.Match)).ToArray() };
            return (Resolve(safe, out _), err, Problem.Value);
        }
        var r = Resolve(c, out err);
        return (r, err, err == null ? Problem.None : Problem.Source);
    }

    static Config Resolve(Config c, out string? err) {
        err = null;
        var s = c.Source?.Trim().ToLowerInvariant();
        c.Effective = s switch {
            "off" => Daylit.Source.Off,
            "sun" => Daylit.Source.Sun,
            "homeassistant" => Daylit.Source.HomeAssistant,
            null or "" => c.HasHa ? Daylit.Source.HomeAssistant : c.Location != null ? Daylit.Source.Sun : Daylit.Source.Off,
            _ => Daylit.Source.Off,
        };
        if (s is not (null or "" or "off" or "sun" or "homeassistant")) err = $"config.json: unknown source \"{c.Source}\" (use off, sun or homeAssistant)";
        else if (c.Effective == Daylit.Source.HomeAssistant && !c.HasHa) {
            err = "config.json: source is homeAssistant but homeAssistant.url is missing";
            c.Effective = c.Location != null ? Daylit.Source.Sun : Daylit.Source.Off;
        } else if (c.Effective == Daylit.Source.Sun && c.Location == null) {
            err = "config.json: source is sun but location is missing";
            c.Effective = Daylit.Source.Off;
        }
        return c;
    }

    static string? Validate(Config c) {
        if (c.SleepScreens?.Delay is double delay && !double.IsFinite(delay)) return "config.json: sleepScreens.delay must be finite";
        if (c.HomeAssistant is { } h && !string.IsNullOrWhiteSpace(h.Url) &&
            (!Uri.TryCreate(h.Url, UriKind.Absolute, out var u) || (u.Scheme != "http" && u.Scheme != "https") || string.IsNullOrEmpty(u.Host)))
            return "config.json: homeAssistant.url is not an http(s) URL";
        // Entity ids are pasted into a Jinja template and URL paths, so only the plain domain.object_id form is accepted.
        var ids = new List<(string key, string? id)>();
        if (c.HomeAssistant is { } ha)
            ids.AddRange([("homeAssistant.autoSwitch", ha.AutoSwitch), ("homeAssistant.sun", ha.Sun),
                          ("homeAssistant.cover", ha.Cover), ("homeAssistant.lights", ha.Lights), ("homeAssistant.light", ha.Light)]);
        // Its clear-sky reference comes from history, which needs the sun's position at each reading.
        if (c.HomeAssistant?.Light is { Length: > 0 } && c.Location == null) return "config.json: homeAssistant.light needs a location";
        foreach (var m in c.Monitors ?? [])
            if (m?.HomeAssistant is { } mh) {
                string at = $"monitor \"{m.Match}\" homeAssistant.";
                ids.AddRange([(at + "sensor", mh.Sensor), (at + "day", mh.Day), (at + "blindDown", mh.BlindDown),
                              (at + "night", mh.Night), (at + "set", mh.Set), (at + "nightLights", mh.NightLights)]);
            }
        foreach (var m in c.Monitors ?? [])
            foreach (var (key, lv) in new[] { ("day", m?.Day), ("blindDown", m?.BlindDown), ("night", m?.Night) })
                if (lv is double d && !(double.IsFinite(d) && d >= 0 && d <= 100))
                    return $"config.json: monitor \"{m!.Match}\" {key} is 0 to 100";
        foreach (var m in c.Monitors ?? [])
            if (m?.NightLights is double nlv && !(double.IsFinite(nlv) && nlv >= 0 && nlv <= 100))
                return $"config.json: monitor \"{m.Match}\" nightLights is 0 to 100";
        if (c.Monitors?.Any(m => m?.Contrast is double contrast && !double.IsFinite(contrast)) == true) return "config.json: monitor contrast must be finite";
        foreach (var m in c.Monitors ?? [])
            foreach (var (key, pv) in new[] { ("colorPreset", m?.ColorPreset), ("colorPresetDark", m?.ColorPresetDark) })
                if (pv is int pr && !ColorRule.ValidPreset(pr)) return $"config.json: monitor \"{m!.Match}\" {key} is a whole number 0 to 255";
        foreach (var m in c.Monitors ?? [])
            if (m != null && InputRule.Validate(m.Inputs, m.SwitchTo, m.Match) is { } inputProblem) return inputProblem;
        foreach (var m in c.Monitors ?? [])
            if (m?.DimBelow is double dbv && !(double.IsFinite(dbv) && dbv >= 0 && dbv <= Daylit.DimBelow.MaxDim))
                return $"config.json: monitor \"{m.Match}\" dimBelow is 0 to {(int)Daylit.DimBelow.MaxDim}";
        foreach (var m in c.Monitors ?? [])
            if (m?.Warmth is double wv && !(double.IsFinite(wv) && wv >= 0 && wv <= Daylit.Warmth.MaxStrength))
                return $"config.json: monitor \"{m.Match}\" warmth is 0 to {(int)Daylit.Warmth.MaxStrength}";
        foreach (var (key, id) in ids)
            if (id != null && !IsEntityId(id)) return $"config.json: {key} is not an entity id like light.office";
        if (c.Location is { } l && (l.Latitude is < -90 or > 90 || l.Longitude is < -180 or > 180))
            return "config.json: location latitude/longitude out of range";
        if (c.Tuning?.Validate() is { } bad) return bad;
        if (c.Monitors != null)
            foreach (var m in c.Monitors)
                if (m == null || string.IsNullOrWhiteSpace(m.Match)) return "config.json: every monitor needs a match";
        return null;
    }

    public static bool IsEntityId(string s) {
        var parts = s.Split('.');
        return parts.Length == 2 && parts.All(p => p.Length > 0 && p.All(ch => ch is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '_'));
    }

    /// True when the token would travel unencrypted beyond the local network: http:// to a host that is
    /// not a private IP, a *.local name or a single-label name.
    public static bool IsCleartextToNonLocal(string url) {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var u) || u.Scheme != "http") return false;
        string host = u.Host.ToLowerInvariant().Trim('[', ']');
        if (host == "localhost" || host.EndsWith(".local") || (!host.Contains('.') && !host.Contains(':'))) return false;
        if (System.Net.IPAddress.TryParse(host, out var ip)) {
            if (System.Net.IPAddress.IsLoopback(ip)) return false;
            if (ip.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6)
                return !(ip.IsIPv6LinkLocal || ip.IsIPv6UniqueLocal || ip.IsIPv6SiteLocal);
            var b = ip.GetAddressBytes();
            return !(b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 169 && b[1] == 254));
        }
        return true;
    }

    static string Short(string s) => s.Length > 140 ? s[..140] + "…" : s;

    /// Written by "Open config file" when there is none yet.
    public const string Starter = """
        {
          "source": "off",
          "monitors": []
        }
        """;
}

/// What the settings window owns. Everything else in config.json is kept as it is.
sealed record SettingsEdit(string Source, double? Latitude, double? Longitude, IReadOnlyList<SettingsEdit.Monitor> Monitors,
                           string HaUrl = "", string AutoSwitch = "", string Sun = "", string Cover = "", string Lights = "",
                           IReadOnlyDictionary<string, double>? Tuning = null, bool? ThemeRoom = null) {
    /// `Name` is the connected display's name; `SuggestedMatch` is used only when no entry matches it yet.
    /// `ContrastEditable`: the window shows a contrast box for it (DDC only); otherwise `contrast` in the file is kept.
    /// `Contrast` null = not set: the key is removed. `NightLightsEditable`: the window shows the Lights on box;
    /// otherwise `nightLights` in the file is kept. `NightLights` null = not set: the key is removed.
    /// `DimBelowEditable`: the window shows the Dim below minimum box; otherwise `dimBelow` in the file is kept.
    /// `WarmthEditable`: the strength box was edited; otherwise `warmth` in the file is kept, a decimal included. `Warmth` null = not set: the key is removed, and `warmthNightOnly` with it. `WarmthNightOnlyEditable`: the switch was changed; otherwise `warmthNightOnly` is kept. `WarmthNightOnly` false = its key is removed.
    /// `SoftwareDimEditable`: the window shows the Software brightness box; otherwise `softwareDim` in the file is kept. `SoftwareDim` false = the key is removed.
    public sealed record Monitor(string Name, string SuggestedMatch, string Label, int Day, int BlindDown, int Night,
                                 int? Contrast = null, bool ContrastEditable = false,
                                 int? NightLights = null, bool NightLightsEditable = false,
                                 int? DimBelow = null, bool DimBelowEditable = false,
                                 bool SoftwareDim = false, bool SoftwareDimEditable = false,
                                 int? Warmth = null, bool WarmthEditable = false, bool WarmthNightOnly = false, bool WarmthNightOnlyEditable = false) {
        /// `ColorEditable`: the window shows the color pickers for it; otherwise the `color*` keys in the file are kept.
        /// A null choice is not set: the key is removed. `ColorByAppearance` false removes its key (off is the default).
        public bool ColorEditable { get; init; }
        public string? ColorProfile { get; init; }
        public string? ColorProfileDark { get; init; }
        public int? ColorPreset { get; init; }
        public int? ColorPresetDark { get; init; }
        public bool ColorByAppearance { get; init; }
    }
    /// homeAssistant.light: the daylight sensor.
    public string Light { get; init; } = "";
    /// `CheckUpdatesEditable`: the window shows the Automatically check for updates switch; otherwise checkUpdates in
    /// the file is kept. `CheckUpdates` null or true removes the key (on is the default); false is written as false.
    public bool CheckUpdatesEditable { get; init; }
    public bool? CheckUpdates { get; init; }
}

/// Which config entry a connected monitor belongs to: the longest `Match` (trimmed, case-insensitive, contained
/// in the monitor's name) wins, so a "Dell" entry does not take the "Dell AW3821DW" that has its own entry.
/// An empty match never matches; on equal length the first entry wins.
/// An exact entry, `"=LG HDR"`, matches only the monitor whose whole name is that text (trimmed, case-insensitive), and beats
/// every substring entry for it: use it when one monitor's name is part of another's. The rule never looks at which monitors
/// are connected. Same rule as mac/ (DaylitCore/Config.swift).
static class MonitorMatch {
    public static int? Best(string name, IEnumerable<string?> matches) {
        int? best = null; int length = 0, i = 0;
        var n = Fold(name);
        foreach (var m in matches) {
            var t = m?.Trim();
            if (ExactText(t) is { } x) {
                if (x.Length > 0 && n == Fold(x)) return i;   // an exact entry wins; the first of them
            }
            else if (!string.IsNullOrEmpty(t) && n.Contains(Fold(t), StringComparison.Ordinal) && t.Length > length) { best = i; length = t.Length; }
            i++;
        }
        return best;
    }

    /// A name as compared: trimmed, in canonical composed form (NFC), each character in lower case. Same rule as mac/ (MonitorMatch.fold),
    /// so "Büro TV" and "BÜRO TV" are one name on both, however they were typed.
    public static string Fold(string s) => s.Trim().Normalize(System.Text.NormalizationForm.FormC).ToLowerInvariant().Normalize(System.Text.NormalizationForm.FormC);

    /// The name an exact entry stands for (`=LG HDR` gives `LG HDR`, may be empty), or null for an ordinary substring entry.
    public static string? ExactText(string? trimmedMatch) => trimmedMatch != null && trimmedMatch.StartsWith('=') ? trimmedMatch[1..].Trim() : null;

    /// For `--check-config`: an entry whose match is part of several connected monitors' different names takes all of them, which is
    /// rarely meant. Names the monitors and the exact form that pins an entry to one of them. Read-only; nothing else uses the names.
    public static List<string> Notes(IReadOnlyList<string> names, IReadOnlyList<string?> matches) {
        var users = new SortedDictionary<int, List<string>>(); var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var n in names) {
            if (!seen.Add(n.Trim())) continue;
            if (Best(n, matches) is int b && ExactText(matches[b]?.Trim()) == null) { if (!users.TryGetValue(b, out var u)) users[b] = u = []; u.Add(n); }
        }
        var output = new List<string>();
        foreach (var (i, u) in users) {
            if (u.Count < 2) continue;
            var t = matches[i]!.Trim();
            var list = string.Join(", ", u.Select(x => $"\"{x}\""));
            var own = u.FirstOrDefault(x => string.Equals(x.Trim(), t, StringComparison.OrdinalIgnoreCase));
            output.Add(own != null ? $"config entry \"{t}\" fits several connected monitors ({list}); use \"match\": \"={own}\" for the {own} monitor"
                                   : $"config entry \"{t}\" fits several connected monitors ({list}); use \"match\": \"=<full name>\" to pin it to one");
        }
        return output;
    }

    /// Connected monitors that save into the same config entry (the one that matches them, or the one Save would create for the
    /// same suggested match), as lists of positions in `names`, in the order each entry is first seen. Settings shows one card
    /// for each, so no card is a copy whose edits are dropped. Same rule as mac/ (MonitorMatch.groups).
    public static List<List<int>> Groups(IReadOnlyList<string> names, IReadOnlyList<string?> matches) {
        var keys = new List<string>(); var members = new Dictionary<string, List<int>>();
        for (int i = 0; i < names.Count; i++) {
            var key = EntryKey(names[i], matches);
            if (!members.ContainsKey(key)) { keys.Add(key); members[key] = []; }
            members[key].Add(i);
        }
        return keys.Select(k => members[k]).ToList();
    }

    /// What a connected monitor saves into: its config entry (named by its match, not its position, so it does not move when the file
    /// is edited), or the entry Save would create for it. Same rule as mac/ (MonitorMatch.entryKey).
    public static string EntryKey(string name, IReadOnlyList<string?> matches) =>
        Best(name, matches) is int i ? "entry " + matches[i]!.Trim().ToLowerInvariant() : "new " + ConfigPatch.SuggestMatch(name).ToLowerInvariant();

    /// The match each card's entry would be created with (one name per card; `existing` the file's matches). It is the model, unless that
    /// would let one new entry take over another display: the entry that matches a display with the longest match wins, so an entry whose
    /// match is also in another display's name, and not shorter than that display's own entry, gets the full name (and the other display's
    /// new entry too, so its own stays the longest). Same rule as mac/ (MonitorMatch.newEntryMatches).
    public static string[] NewEntryMatches(IReadOnlyList<string> names, IReadOnlyList<string?> existing) {
        var m = names.Select(ConfigPatch.SuggestMatch).ToArray();
        var full = new bool[names.Count];
        var hasEntry = names.Select(n => Best(n, existing) != null).ToArray();
        int OwnLength(int j) => Best(names[j], existing) is int b ? (ExactText(existing[b]!.Trim()) != null ? int.MaxValue : existing[b]!.Trim().Length) : m[j].Length;   // an exact entry beats any new substring entry
        bool changed = true; int rounds = 0;
        while (changed && rounds++ < names.Count + 2) {
            changed = false;
            for (int i = 0; i < names.Count; i++) {
                if (hasEntry[i]) continue;
                for (int j = 0; j < names.Count; j++) {
                    if (j == i || string.Equals(names[j], names[i], StringComparison.OrdinalIgnoreCase)) continue;
                    if (!names[j].Contains(m[i], StringComparison.OrdinalIgnoreCase) || OwnLength(j) > m[i].Length) continue;
                    if (!hasEntry[j] && !full[j]) { m[j] = names[j]; full[j] = true; changed = true; }
                    else if (!full[i]) { m[i] = names[i]; full[i] = true; changed = true; }
                }
            }
        }
        return m;
    }

    /// The title of the card for monitors sharing an entry: "Model ×2" for the same model, the names joined otherwise.
    public static string CardTitle(IReadOnlyList<string> names) {
        var seen = new HashSet<string>(); var unique = new List<string>();
        foreach (var n in names) if (seen.Add(n.ToLowerInvariant())) unique.Add(n);
        if (unique.Count == 1) return names.Count > 1 ? $"{unique[0]} ×{names.Count}" : unique[0];
        return string.Join(" + ", unique);
    }
}

/// One value the window changes in config.json, found by comparing the form with what it wrote when it loaded.
/// `Path`: ["location", "latitude"], ["homeAssistant", "url"], or ["monitors", <entry's match, lowercased>, "day"]. A null `Value` removes the key.
/// `MatchText`: the entry's match as written, to create the entry when it is missing. `Display`: the connected display's name, to see which entry it uses.
sealed record ConfigChange(string[] Path, JsonNode? Value, string? MatchText = null, string? Display = null, bool Fill = false);

/// A change that cannot be written without deciding: the file changed what the user changed. `Path` is the path joined with \u001f.
/// `Group`: a monitors entry whose display now uses another entry (an entry was removed, or a more specific one added).
/// `Audio`: the file changed a list the window changed too (Settings → Audio).
sealed record ConfigConflict(string Label, string? Theirs, string? Mine, string Path, string? Group = null, bool Usb = false, bool Audio = false) {
    /// What to tell the user: "Dell U2720Q night changed on disk to 35; yours is 20".
    public string Text => $"{Label} changed on disk to {Theirs ?? "nothing"}; yours is {Mine ?? "removed"}";
}

/// What the settings window decides, apart from drawing it (the same rules, with the same cases, as mac/ SettingsRule in ConfigEdit.swift).
static class SettingsRule {
    /// A typed number: spaces trimmed, a comma read as the decimal point; null when it is not a number or not finite (NaN and Infinity parse
    /// as numbers but are never a setting).
    public static double? ParseNumber(string text) =>
        double.TryParse(text.Trim().Replace(',', '.'), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v) && double.IsFinite(v) ? v : null;

    public const string EmptyFileProblem = "config.json is empty; nothing was written. Restore it, or delete the file to start again";

    /// A level as a whole number from 0 to 100, rounded half away from zero. A number that is not finite is 0, and a huge one is 100.
    public static int Percent(double v) => double.IsFinite(v) ? (int)Math.Min(100, Math.Max(0, Math.Round(v, MidpointRounding.AwayFromZero))) : 0;

    /// The Brightness-follows choice for what the file says: its source, ignoring case and spaces, or what the file resolves to
    /// when it has none or one Daylit does not know.
    public static string SourceTag(string? raw, string resolved) => raw?.Trim().ToLowerInvariant() switch {
        "off" => "off", "sun" => "sun", "homeassistant" => "homeAssistant", _ => resolved };

    /// Closing the window (Cancel, the close button, Alt+F4): with unsaved edits it asks Save, Discard or Keep Editing.
    public static string CloseAction(bool dirty) => dirty ? "ask" : "close";

    /// What Save, Reload config and a changed file do about the draft. `replacesDraft`: the action would put the file's values in
    /// the window (Reload config). Edits are never replaced without asking; a window with no edits just shows the new file.
    public static string DiskAction(bool fileChanged, bool dirty, bool replacesDraft) {
        if (replacesDraft) return dirty ? "ask" : "reload";
        return "proceed";   // a Save writes only the values that were edited, so a changed file is no reason to stop (conflicts are asked about)
    }

    /// The banner for a config that did not load cleanly, or null. `problem` is what Config.Load reported.
    public static string? ProblemBanner(string? problem) {
        var p = problem?.Trim();
        if (string.IsNullOrEmpty(p)) return null;
        if (p.StartsWith("config.json: ", StringComparison.Ordinal)) p = p["config.json: ".Length..];
        else if (p.StartsWith("config.json ", StringComparison.Ordinal)) p = "the file " + p["config.json ".Length..];
        return "config.json has a problem: " + p;
    }

    /// Save needs a config that loaded cleanly and a draft that is not waiting on an answer about a changed file.
    public static bool CanSave(string? problem, bool fileConflict) => problem == null && !fileConflict;
}

static partial class ConfigPatch {
    static readonly JsonDocumentOptions Read = new() { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true };

    /// The file's top-level object for a read-modify-write. No file (null) starts a new one. A file that exists but holds nothing
    /// (empty, or only spaces) is refused: it is more likely a sync or a crash than a config to start over, and writing a fallback
    /// config over it would hide that.
    internal static JsonObject RootObject(string? original) {
        if (original == null) return new JsonObject();
        if (string.IsNullOrWhiteSpace(original)) throw new InvalidDataException(SettingsRule.EmptyFileProblem);
        return JsonNode.Parse(original, documentOptions: Read) as JsonObject ?? throw new InvalidDataException("config.json is not a JSON object");
    }

    /// A level the window shows as a whole number: written only when the number differs from the file's, so an untouched 62.75 stays 62.75.
    static void KeepOrSetLevel(JsonObject entry, string key, int v) {
        int c = Math.Clamp(v, 0, 100);
        if (entry[key] is JsonValue old && old.TryGetValue<double>(out var o) && o is >= 0 and <= 100 && SettingsRule.Percent(o) == c) return;
        entry[key] = c;
    }

    /// A latitude or longitude the window shows to two decimals: the file's number is kept when it shows as the same two decimals.
    static void KeepOrSetCoordinate(JsonObject loc, string key, double v) {
        if (loc[key] is JsonValue old && old.TryGetValue<double>(out var o) && double.IsFinite(o) && Round2(o) == Round2(v)) return;
        loc[key] = Round2(v);
    }

    /// True when the file has // or /* */ comments outside strings, which saving does not keep.
    public static bool HasComments(string text) {
        bool inString = false;
        for (int i = 0; i < text.Length; i++) {
            char c = text[i];
            if (inString) { if (c == '\\') i++; else if (c == '"') inString = false; continue; }
            if (c == '"') inString = true;
            else if (c == '/' && i + 1 < text.Length && text[i + 1] is '/' or '*') return true;
        }
        return false;
    }

    /// A short, stable part of a monitor name: the model ("AW3821DW") rather than the brand.
    public static string SuggestMatch(string name) =>
        name.Split(' ', StringSplitOptions.RemoveEmptyEntries).LastOrDefault(t => t.Any(char.IsDigit) && t.Any(char.IsLetter)) ?? name;

    /// The file with the edit applied. Unknown keys, unplugged monitors and per-monitor settings the window
    /// does not show (Home Assistant helpers, control, contrast and nightLights where they have no box) are kept; comments are not. Throws when the result
    /// would not load, or when the file is not a JSON object.
    public static string Apply(SettingsEdit e, string? original) => Serialize(ApplyTree(e, original));

    /// The edit written as JSON text, checked to load.
    public static string Serialize(JsonObject tree) {
        var text = tree.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        Check(text);
        return text;
    }

    /// The file's JSON with the edit applied, before it is checked or written: the tree `Apply` saves, and what a three-way merge compares.
    public static JsonObject ApplyTree(SettingsEdit e, string? original) {
        var root = RootObject(original);
        root["source"] = e.Source;
        if (e.Latitude is double lat && e.Longitude is double lon) {
            var loc = root["location"] as JsonObject ?? new JsonObject();   // keeps any other key in it
            root.Remove("location");
            KeepOrSetCoordinate(loc, "latitude", lat); KeepOrSetCoordinate(loc, "longitude", lon);
            root["location"] = loc;
        } else root.Remove("location");

        var ha = root["homeAssistant"] as JsonObject ?? new JsonObject();
        foreach (var (k, v) in new[] { ("url", e.HaUrl), ("autoSwitch", e.AutoSwitch), ("sun", e.Sun), ("cover", e.Cover), ("lights", e.Lights), ("light", e.Light) }) {
            var t = v.Trim();
            if (t == "") ha.Remove(k); else ha[k] = t;
        }
        root.Remove("homeAssistant");
        if (ha.Count > 0) root["homeAssistant"] = ha;
        if (e.CheckUpdatesEditable) { if (e.CheckUpdates == false) root["checkUpdates"] = false; else root.Remove("checkUpdates"); }

        if (root["monitors"] is { } raw && (raw is not JsonArray arr || arr.Any(x => x is not JsonObject)))
            throw new InvalidDataException("monitors must be a list of objects; fix it with Open config file");
        var list = root["monitors"] as JsonArray ?? new JsonArray();
        root.Remove("monitors");
        var claimed = new HashSet<JsonObject>();   // an entry matching two connected monitors takes the first one's levels only
        foreach (var m in e.Monitors) {
            var entry = BestEntry(list, m.Name);
            if (entry != null && !claimed.Add(entry)) continue;
            if (entry == null) { entry = new JsonObject { ["match"] = m.SuggestedMatch }; list.Add(entry); claimed.Add(entry); }
            var label = m.Label.Trim();
            if (label == "" || label == m.Name) entry.Remove("label"); else entry["label"] = label;
            KeepOrSetLevel(entry, "day", m.Day); KeepOrSetLevel(entry, "blindDown", m.BlindDown); KeepOrSetLevel(entry, "night", m.Night);
            if (m.ContrastEditable) {
                if (m.Contrast is int ct) entry["contrast"] = Math.Clamp(ct, 0, 100); else entry.Remove("contrast");
            }
            if (m.NightLightsEditable) {
                if (m.NightLights is int lit) entry["nightLights"] = Math.Clamp(lit, 0, 100); else entry.Remove("nightLights");
            }
            if (m.ColorEditable) {
                SetOrRemove(entry, "colorProfile", m.ColorProfile);
                SetOrRemove(entry, "colorProfileDark", m.ColorByAppearance ? m.ColorProfileDark : null);   // the dark choice only exists with the switch on
                SetOrRemove(entry, "colorPreset", m.ColorPreset is int cp ? (int?)Math.Clamp(cp, 0, 255) : null);
                SetOrRemove(entry, "colorPresetDark", m.ColorByAppearance && m.ColorPresetDark is int cd ? (int?)Math.Clamp(cd, 0, 255) : null);
                if (m.ColorByAppearance) entry["colorByAppearance"] = true; else entry.Remove("colorByAppearance");
            }
            if (m.SoftwareDimEditable) { if (m.SoftwareDim) entry["softwareDim"] = true; else entry.Remove("softwareDim"); }
            if (m.WarmthEditable) {
                if (m.Warmth is int wm) entry["warmth"] = Math.Clamp(wm, 0, (int)Daylit.Warmth.MaxStrength); else { entry.Remove("warmth"); entry.Remove("warmthNightOnly"); }   // the switch means nothing without a strength
            }
            if (m.WarmthNightOnlyEditable) { if (m.WarmthNightOnly && entry.ContainsKey("warmth")) entry["warmthNightOnly"] = true; else entry.Remove("warmthNightOnly"); }   // off is the default
            if (m.DimBelowEditable) {
                if (m.DimBelow is int db) entry["dimBelow"] = Math.Clamp(db, 0, (int)Daylit.DimBelow.MaxDim); else entry.Remove("dimBelow");
            }
        }
        if (list.Count > 0) root["monitors"] = list;

        // Tuning: a known key is written only where it differs from its default; unknown keys are kept.
        var tune = root["tuning"] as JsonObject ?? new JsonObject();
        root.Remove("tuning");
        foreach (var f in TuningField.All) {
            var group = tune[f.Group] as JsonObject ?? new JsonObject();
            tune.Remove(f.Group);
            if (e.Tuning != null && e.Tuning.TryGetValue(f.Id, out var v) && v != f.Default) {
                // untouched: the file's own spelling stays
                if (!(group[f.Key] is JsonValue old && old.TryGetValue<double>(out var oldNumber) && oldNumber == v))
                    group[f.Key] = v == Math.Round(v) ? (JsonNode)(long)v : (JsonNode)(decimal)v;
            }
            else group.Remove(f.Key);
            if (group.Count > 0) tune[f.Group] = group;
        }
        var theme = tune["theme"] as JsonObject ?? new JsonObject();
        tune.Remove("theme");
        if (e.ThemeRoom == false) theme["room"] = false; else theme.Remove("room");
        if (theme.Count > 0) tune["theme"] = theme;
        if (tune.Count > 0) root["tuning"] = tune;
        return root;
    }

    static void SetOrRemove(JsonObject entry, string key, JsonNode? value) {
        if (value == null) entry.Remove(key); else entry[key] = value;
    }

    /// The entry of `monitors` for a connected monitor's name (see MonitorMatch).
    static JsonObject? BestEntry(JsonArray list, string name) {
        var entries = list.OfType<JsonObject>().ToList();
        return MonitorMatch.Best(name, entries.Select(o => o["match"]?.GetValueKind() == JsonValueKind.String ? o["match"]!.GetValue<string>() : null)) is int i ? entries[i] : null;
    }

    /// The file with some of one monitor's local levels changed (keys "day", "blindDown", "night"; whole numbers,
    /// clamped to 0–100) and everything else kept, as a suggestion's Apply needs. The entry is found as Apply finds
    /// it (its match is part of `display`, the monitor's name); without one, an entry with `suggestedMatch` is added.
    /// Comments are not kept (check HasComments first). Throws when the file is not a JSON object or the result would not load.
    public static string SetLevels(IReadOnlyDictionary<string, int> levels, string display, string suggestedMatch, string? original) {
        var root = RootObject(original);
        if (root["monitors"] is { } raw && (raw is not JsonArray arr || arr.Any(x => x is not JsonObject)))
            throw new InvalidDataException("monitors must be a list of objects; fix it with Open config file");
        var list = root["monitors"] as JsonArray ?? new JsonArray();
        root.Remove("monitors");
        var entry = BestEntry(list, display);
        if (entry == null) { entry = new JsonObject { ["match"] = suggestedMatch }; list.Add(entry); }
        foreach (var (k, v) in levels)
            if (k is "day" or "blindDown" or "night" or "nightLights") entry[k] = Math.Clamp(v, 0, 100);
        root["monitors"] = list;
        var text = root.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        Check(text);
        return text;
    }

    /// The file with only `checkUpdates` changed: on removes the key (on is the default), off writes false. Everything else is
    /// kept; comments are not (check HasComments first). Throws when the file is not a JSON object or the result would not load.
    public static string SetCheckUpdates(bool on, string? original) {
        var root = RootObject(original);
        if (on) root.Remove("checkUpdates"); else root["checkUpdates"] = false;
        var text = root.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        Check(text);
        return text;
    }

    /// The file with only `turnOffTarget` changed: a name or match is written, null or blank removes the key (the screen with the
    /// active window is the default). Everything else is kept; comments are not (check HasComments first). Throws when the file is
    /// not a JSON object or the result would not load.
    public static string SetTurnOffTarget(string? target, string? original) {
        var root = RootObject(original);
        var t = target?.Trim() ?? "";
        if (t == "") root.Remove("turnOffTarget"); else root["turnOffTarget"] = t;
        var text = root.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        Check(text);
        return text;
    }

    /// The file with only `sleepScreens` changed: the wait is written when it is not 5 s and `wakeOnDevices` when it is off (the
    /// defaults leave no key behind, and an empty block goes). Other keys in the block and everything else are kept; comments
    /// are not (check HasComments first). Throws when the file is not a JSON object or the result would not load.
    public static string SetSleepScreens(int delay, bool wakeOnDevices, string? original) {
        var root = RootObject(original);
        var block = root["sleepScreens"] as JsonObject ?? new JsonObject();
        int wait = SleepScreensRule.Delay(delay);
        if (wait == SleepScreensRule.DefaultDelay) block.Remove("delay"); else block["delay"] = wait;
        if (wakeOnDevices) block.Remove("wakeOnDevices"); else block["wakeOnDevices"] = false;
        root.Remove("sleepScreens");
        if (block.Count > 0) root["sleepScreens"] = block;
        var text = root.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        Check(text);
        return text;
    }

    /// Throws when the saved text would not load: not JSON for a config, or a value that fails a check. A source it
    /// cannot use yet (Home Assistant mode with no address) still saves; the panel says what is missing (as on macOS).
    static void Check(string text) {
        var (_, err, problem) = Config.Parse(text);
        if (problem is Config.Problem.Json or Config.Problem.Value) throw new InvalidDataException(err!.Replace("config.json: ", ""));
    }

    // MARK: what the user changed, against the file as it is now

    static string Join(IEnumerable<string> path) => string.Join('\u001f', path);
    /// The loader reads property names without regard to case ("Day" is "day"), so every lookup here does too.
    /// With the name twice in different cases the loader's last one wins, so that is the one found.
    static string? FindKey(JsonObject d, string name) => d.Select(p => p.Key).LastOrDefault(k => string.Equals(k, name, StringComparison.OrdinalIgnoreCase));
    static JsonNode? Get(JsonObject d, string name) => FindKey(d, name) is string k ? d[k] : null;
    static void RemoveAll(JsonObject d, string name) { foreach (var k in d.Select(p => p.Key).Where(k => string.Equals(k, name, StringComparison.OrdinalIgnoreCase)).ToList()) d.Remove(k); }

    /// An entry of "monitors" is named by its match, trimmed and lowercased.
    internal static string? EntryKey(JsonNode? match) => match?.GetValueKind() == JsonValueKind.String && match.GetValue<string>().Trim().ToLowerInvariant() is { Length: > 0 } t ? t : null;
    static string? EntryKey(string match) => EntryKey(JsonValue.Create(match));

    static Dictionary<string, JsonObject> Entries(JsonNode? v) {
        var result = new Dictionary<string, JsonObject>();
        if (v is JsonArray a) foreach (var e in a) if (e is JsonObject d && EntryKey(Get(d, "match")) is string k) result.TryAdd(k, d);
        return result;
    }

    static List<string?> MatchesOf(JsonObject root) =>
        Get(root, "monitors") is JsonArray a ? a.Select(e => e is JsonObject o && Get(o, "match") is { } m && m.GetValueKind() == JsonValueKind.String ? (string?)m.GetValue<string>() : "").ToList() : [];

    static JsonObject? TryRoot(string? text) {
        if (text == null || string.IsNullOrWhiteSpace(text)) return null;
        try { return JsonNode.Parse(text, documentOptions: Read) as JsonObject; } catch (JsonException) { return null; }
    }

    /// What the file holds at a path; null when nothing is there.
    static JsonNode? RawValue(JsonObject root, IReadOnlyList<string> path) {
        if (path.Count == 3 && path[0] == "monitors") return Entries(Get(root, "monitors")).GetValueOrDefault(path[1]) is { } e ? Get(e, path[2]) : null;
        JsonNode? cur = root;
        foreach (var k in path) { if (cur is not JsonObject d) return null; cur = Get(d, k); }
        return cur;
    }

    /// The values the user changed, as explicit operations: set a value, or remove a key. Each control is compared with what it showed when
    /// it loaded (`loaded`); only a control that differs makes an operation, so an untouched card, a monitor connected later, and keys the
    /// window does not show (tokenName, push, unknown tuning keys) never make one. A value that already equals what the file held when the
    /// window loaded it is no operation. `baseline` is the file as the window loaded it (null: none, or not readable).
    /// The operations are written onto whatever the file holds when Save runs (ApplyChanges).
    public static List<ConfigChange> Changes(SettingsEdit loaded, SettingsEdit edit, string? baseline) {
        var l = loaded; var e = edit;
        var result = new List<ConfigChange>();
        var rawBase = TryRoot(baseline) ?? new JsonObject();
        var locationOps = new List<ConfigChange>();   // not filtered against the file: both coordinates are always written together
        void Op(string[] path, JsonNode? v, SettingsEdit.Monitor? m = null) => result.Add(new ConfigChange(path, v, m?.SuggestedMatch, m?.Name));
        if (e.Source != l.Source) Op(["source"], JsonValue.Create(e.Source));
        static decimal? R(double? v) => v is double d ? Round2(d) : null;
        if (e.Latitude == null && e.Longitude == null && (l.Latitude != null || l.Longitude != null)) Op(["location"], null);   // both cleared: the whole object goes (a location without its coordinates would not load)
        else if (R(e.Latitude) != R(l.Latitude) || R(e.Longitude) != R(l.Longitude)) {
            // Either coordinate edited: both are written, so the object is always complete (even when it has to be created again).
            // The coordinate the user did not touch keeps the file's own number (written only when the file no longer has one).
            void Coord(string k, double? now, double? was) {
                if (R(now) != R(was)) locationOps.Add(new ConfigChange(["location", k], R(now) is decimal d ? JsonValue.Create(d) : null));
                else if (RawValue(rawBase, ["location", k]) is { } raw) locationOps.Add(new ConfigChange(["location", k], raw.DeepClone(), Fill: true));
            }
            Coord("latitude", e.Latitude, l.Latitude); Coord("longitude", e.Longitude, l.Longitude);
        }
        foreach (var (k, now, was) in new[] { ("url", e.HaUrl, l.HaUrl), ("autoSwitch", e.AutoSwitch, l.AutoSwitch), ("sun", e.Sun, l.Sun), ("cover", e.Cover, l.Cover), ("lights", e.Lights, l.Lights), ("light", e.Light, l.Light) }) {
            var n = now.Trim(); var o = was.Trim();
            if (n != o) Op(["homeAssistant", k], n == "" ? null : JsonValue.Create(n));
        }
        foreach (var f in TuningField.All) {
            double? nv = e.Tuning != null && e.Tuning.TryGetValue(f.Id, out var a) ? a : null;
            double? ov = l.Tuning != null && l.Tuning.TryGetValue(f.Id, out var b) ? b : null;
            if (nv == ov) continue;
            Op(["tuning", f.Group, f.Key], nv is double v && v != f.Default ? (v == Math.Round(v) ? (JsonNode)(long)v : (JsonNode)(decimal)v) : null);
        }
        if ((e.ThemeRoom ?? true) != (l.ThemeRoom ?? true)) Op(["tuning", "theme", "room"], e.ThemeRoom == false ? JsonValue.Create(false) : null);
        foreach (var m in e.Monitors) {
            var key = EntryKey(m.SuggestedMatch) ?? "";
            var lm = l.Monitors.FirstOrDefault(x => EntryKey(x.SuggestedMatch) == key);
            void Mon(string field, JsonNode? v) => Op(["monitors", key, field], v, m);
            static string? Shown(SettingsEdit.Monitor x) { var t = x.Label.Trim(); return t == "" || t == x.Name ? null : t; }
            if (Shown(m) != (lm == null ? null : Shown(lm))) Mon("label", Shown(m) is string sl ? JsonValue.Create(sl) : null);
            if (m.Day != lm?.Day) Mon("day", JsonValue.Create(Math.Clamp(m.Day, 0, 100)));
            if (m.BlindDown != lm?.BlindDown) Mon("blindDown", JsonValue.Create(Math.Clamp(m.BlindDown, 0, 100)));
            if (m.Night != lm?.Night) Mon("night", JsonValue.Create(Math.Clamp(m.Night, 0, 100)));
            if (m.ContrastEditable) Mon("contrast", m.Contrast is int ct ? JsonValue.Create(Math.Clamp(ct, 0, 100)) : null);
            if (m.NightLightsEditable) Mon("nightLights", m.NightLights is int nlv ? JsonValue.Create(Math.Clamp(nlv, 0, 100)) : null);
            if (m.DimBelowEditable) Mon("dimBelow", m.DimBelow is int db ? JsonValue.Create(Math.Clamp(db, 0, (int)Daylit.DimBelow.MaxDim)) : null);
            if (m.SoftwareDimEditable) Mon("softwareDim", m.SoftwareDim ? JsonValue.Create(true) : null);
            // The switch means nothing without a strength: turning the strength off takes both (so it comes after, and wins).
            if (m.WarmthNightOnlyEditable) Mon("warmthNightOnly", m.WarmthNightOnly && (m.Warmth != null || !m.WarmthEditable) ? JsonValue.Create(true) : null);
            if (m.WarmthEditable) {
                if (m.Warmth is int wm) Mon("warmth", JsonValue.Create(Math.Clamp(wm, 0, (int)Daylit.Warmth.MaxStrength))); else { Mon("warmth", null); Mon("warmthNightOnly", null); }
            }
            if (m.ColorEditable && lm != null) {
                if (m.ColorProfile != lm.ColorProfile) Mon("colorProfile", m.ColorProfile is string cp ? JsonValue.Create(cp) : null);
                if (m.ColorByAppearance != lm.ColorByAppearance) {
                    Mon("colorByAppearance", m.ColorByAppearance ? JsonValue.Create(true) : null);
                    if (!m.ColorByAppearance) { Mon("colorProfileDark", null); Mon("colorPresetDark", null); }   // the dark choice only exists with the switch on
                }
                if (m.ColorPreset != lm.ColorPreset) Mon("colorPreset", m.ColorPreset is int pr ? JsonValue.Create(Math.Clamp(pr, 0, 255)) : null);
                if (m.ColorByAppearance) {
                    if (m.ColorProfileDark != lm.ColorProfileDark) Mon("colorProfileDark", m.ColorProfileDark is string cd ? JsonValue.Create(cd) : null);
                    if (m.ColorPresetDark != lm.ColorPresetDark) Mon("colorPresetDark", m.ColorPresetDark is int pd ? JsonValue.Create(Math.Clamp(pd, 0, 255)) : null);
                }
            }
        }
        var baseTree = TryRoot(baseline) ?? new JsonObject();
        var kept = result.Where(c => !JsonNode.DeepEquals(RawValue(baseTree, c.Path), c.Value)).Concat(locationOps).ToList();
        // A file with no source of its own has the one the loader infers from what else it holds (a location means the sun). Whatever is
        // written, the source the user chose is written with it, so an explicit Nothing is never turned into Sun by the coordinates.
        if (!kept.Any(c => c.Path is ["source"]) && !(RawValue(baseTree, ["source"]) is { } rs && rs.GetValueKind() == JsonValueKind.String && rs.GetValue<string>().Trim() != "")) {
            bool hasLocation = RawValue(baseTree, ["location"]) != null;
            bool hasHA = RawValue(baseTree, ["homeAssistant", "url"]) is { } u0 && u0.GetValueKind() == JsonValueKind.String && u0.GetValue<string>().Trim() != "";
            foreach (var c in kept) {
                if (c.Path.Length > 0 && c.Path[0] == "location") hasLocation = c.Path.Length == 1 ? c.Value != null : (hasLocation || c.Value != null);
                if (c.Path is ["homeAssistant", "url"]) hasHA = c.Value is { } u && u.GetValueKind() == JsonValueKind.String && u.GetValue<string>().Trim() != "";
            }
            var inferred = hasHA ? "homeassistant" : hasLocation ? "sun" : "off";
            if (inferred != e.Source.ToLowerInvariant()) kept.Insert(0, new ConfigChange(["source"], JsonValue.Create(e.Source)));
        }
        return kept;
    }

    /// The key a monitors entry is found by: its match, trimmed and lowercased; null when empty.
    public static string? KeyOfMatch(string match) => EntryKey(match);

    /// The baseline with one monitors entry taken from the file as it is now (or removed, when the file has none): for a monitor connected
    /// after the window opened, whose card starts as the file has it at that moment, so its edits are compared with that and not with
    /// an older copy.
    public static string AdoptEntry(string key, string? baseline, string? current) {
        var root = TryRoot(baseline) ?? new JsonObject();
        var cur = TryRoot(current) ?? new JsonObject();
        var list = new JsonArray();
        if (Get(root, "monitors") is JsonArray old) foreach (var e in old) if (!(e is JsonObject o && EntryKey(Get(o, "match")) == key)) list.Add(e?.DeepClone());
        if (Entries(Get(cur, "monitors")).GetValueOrDefault(key) is { } now) list.Add(now.DeepClone());
        RemoveAll(root, "monitors");
        if (list.Count > 0) root["monitors"] = list;
        return root.ToJsonString();
    }

    static string? Text(JsonNode? v) => v?.ToJsonString(new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping });

    /// What the file now holds against what it held when the window loaded it, for every change: a difference is a conflict, unless the
    /// file already has the user's value. A monitor whose entry changed (removed, or a more specific one added) is one conflict for the
    /// monitor, not one per value. `usbDirty`: the USB Power selection has unsaved edits (macOS); usbSwitch changing in the file is a conflict too.
    /// `audioKeys`: the `audio` lists (`inputs`, `outputs`) with unsaved edits; the file having changed one of those is a conflict too.
    public static List<ConfigConflict> Conflicts(IReadOnlyList<ConfigChange> changes, string? baseline, string? current, bool usbDirty, IReadOnlyList<string>? audioKeys = null) {
        var baseTree = TryRoot(baseline) ?? new JsonObject(); var cur = TryRoot(current) ?? new JsonObject();
        var result = new List<ConfigConflict>(); var seen = new HashSet<string>();
        static bool IsMonitor(ConfigChange c) => c.Path.Length == 3 && c.Path[0] == "monitors";
        foreach (var c in changes.Where(IsMonitor)) {
            var key = c.Path[1];
            if (c.Display == null || !seen.Add(key)) continue;
            if (MonitorMatch.EntryKey(c.Display, MatchesOf(baseTree)) == MonitorMatch.EntryKey(c.Display, MatchesOf(cur))) continue;
            // The entry the values were made for is gone, or the monitor now uses another one: asked about, never redirected.
            var matches = MatchesOf(cur);
            string? now = MonitorMatch.Best(c.Display, matches) is int i ? matches[i] : null;
            result.Add(new ConfigConflict($"{c.Display} config entry", now ?? "removed", c.MatchText, Join(["monitors", key]), key));
        }
        foreach (var c in changes) {   // every edited value is compared too, whether or not the entry moved
            var r = RawValue(baseTree, c.Path); var t = RawValue(cur, c.Path);
            if (JsonNode.DeepEquals(r, t) || JsonNode.DeepEquals(t, c.Value)) continue;
            var label = IsMonitor(c) ? $"{c.Display ?? c.Path[1]} {c.Path[2]}" : string.Join(" ", c.Path);
            result.Add(new ConfigConflict(label, Text(t), Text(c.Value), Join(c.Path)));
        }
        if (usbDirty && !JsonNode.DeepEquals(Get(baseTree, "usbSwitch"), Get(cur, "usbSwitch")))
            result.Add(new ConfigConflict("USB Power", Text(Get(cur, "usbSwitch")), "your selection", "usbSwitch", Usb: true));
        result.AddRange(AudioConflicts(baseline, current, audioKeys ?? []));
        return result;
    }

    /// The changes after the user's answer: `keepMine` writes them all (into the entry they were made for, creating it if it is gone);
    /// otherwise the changes the conflicts cover are left out and the file's values stay. A USB conflict is the caller's.
    public static List<ConfigChange> Resolve(IReadOnlyList<ConfigChange> changes, IReadOnlyList<ConfigConflict> conflicts, bool keepMine) =>
        DropLoneFills(changes.Where(c => keepMine || !conflicts.Any(k => !k.Usb && !k.Audio && (k.Group != null ? c.Path.Length == 3 && c.Path[0] == "monitors" && c.Path[1] == k.Group : k.Path == Join(c.Path)))).ToList());

    // A coordinate kept whole for an edit that was not written has nothing to be whole for.
    static List<ConfigChange> DropLoneFills(List<ConfigChange> list) =>
        list.Any(c => c.Path[0] == "location" && !c.Fill) ? list : list.Where(c => !c.Fill).ToList();

    /// The file with the changes written onto it, in order (the last for a path wins), and nothing else touched. Throws when the file is
    /// empty or not an object, or the result would not load.
    public static string ApplyChanges(IReadOnlyList<ConfigChange> changes, string? original) {
        var root = RootObject(original);
        if (Get(root, "monitors") is { } raw && (raw is not JsonArray arr || arr.Any(x => x is not JsonObject)))
            throw new InvalidDataException("monitors must be a list of objects; fix it with Open config file");
        foreach (var c in changes) {
            if (c.Path.Length == 3 && c.Path[0] == "monitors") {
                var list = Get(root, "monitors") as JsonArray;
                var entry = list?.OfType<JsonObject>().FirstOrDefault(o => EntryKey(Get(o, "match")) == c.Path[1]);
                if (entry == null) {
                    if (c.Value == null) continue;
                    entry = new JsonObject { ["match"] = c.MatchText ?? c.Path[1] };
                    if (list == null) { RemoveAll(root, "monitors"); list = new JsonArray(); root["monitors"] = list; }
                    list.Add(entry);
                }
                RemoveAll(entry, c.Path[2]);
                if (c.Value != null) entry[c.Path[2]] = c.Value.DeepClone();
            } else if (c.Fill && RawValue(root, c.Path) != null) continue;   // the file still has its own number
            else Set(root, c.Path, 0, c.Value);
        }
        if (Get(root, "monitors") is JsonArray l && l.Count == 0) RemoveAll(root, "monitors");
        return Serialize(root);
    }

    /// Sets (or, for null, removes) a value in nested objects, whatever the case of the names already there; an object left empty by a
    /// removal goes too.
    static void Set(JsonObject d, string[] path, int i, JsonNode? value) {
        var k = path[i];
        if (i == path.Length - 1) { RemoveAll(d, k); if (value != null) d[k] = value.DeepClone(); return; }
        // Descend into the object the loader reads (the last spelling) and change it where it is: another spelling's object, and the keys
        // in this one that are not ours, stay.
        var actual = FindKey(d, k);
        var child = actual == null ? null : d[actual] as JsonObject;
        if (child == null) { if (value == null) return; if (actual != null) d.Remove(actual); child = new JsonObject(); d[k] = child; actual = k; }
        Set(child, path, i + 1, value);
        if (child.Count == 0) d.Remove(actual!);
    }

    /// Two decimals, written exactly as shown in the window.
    static decimal Round2(double v) { var d = Math.Round((decimal)v, 2, MidpointRounding.AwayFromZero); return d == 0 ? 0m : d; }
}

/// The numbers behind the rules, from config.json's optional "tuning" block. Every key is optional; a missing
/// one keeps the value Daylit has always used. Same keys and defaults as the Mac (DaylitCore/Tuning.swift).
sealed class Tuning {
    public sealed class BrightnessPart { public double? SunNight { get; set; } public double? SunDay { get; set; }
                                         public double? LightsBoost { get; set; } public double? LightsBoostSunBelow { get; set; }
                                         public double? CloudyDaylight { get; set; } }   // with a light sensor: how much of the daylight part a fully overcast sky keeps (%)
    public sealed class ThemePart { public double? LightSunAbove { get; set; } public double? DarkSunBelow { get; set; }
                                    public double? LightBlindAbove { get; set; } public double? DarkBlindBelow { get; set; }
                                    public double? WhiteLightsAbove { get; set; } public double? WhiteLightsBelow { get; set; }
                                    public double? WhiteSaturationMax { get; set; } public double? WarmSaturationMin { get; set; }
                                    public bool? Room { get; set; } }
    public sealed class TimingPart { public double? PollSeconds { get; set; } public double? BatteryPollSeconds { get; set; }
                                     public double? IdleSeconds { get; set; } public double? HaFallbackSeconds { get; set; }
                                     public double? ManualKeepHours { get; set; } }
    public BrightnessPart? Brightness { get; set; }
    public ThemePart? Theme { get; set; }
    public TimingPart? Timing { get; set; }

    public double SunNight => Brightness?.SunNight ?? -3;
    public double SunDay => Brightness?.SunDay ?? 12;
    public double LightsBoost => Brightness?.LightsBoost ?? 5;
    public double LightsBoostSunBelow => Brightness?.LightsBoostSunBelow ?? 1.5;
    public double CloudyDaylight => Brightness?.CloudyDaylight ?? 35;
    public double LightSunAbove => Theme?.LightSunAbove ?? 4;
    public double DarkSunBelow => Theme?.DarkSunBelow ?? 1;
    public double LightBlindAbove => Theme?.LightBlindAbove ?? 55;
    public double DarkBlindBelow => Theme?.DarkBlindBelow ?? 35;
    public double WhiteLightsAbove => Theme?.WhiteLightsAbove ?? 78.4;
    public double WhiteLightsBelow => Theme?.WhiteLightsBelow ?? 66.6;
    public double WhiteSaturationMax => Theme?.WhiteSaturationMax ?? 35;
    public double WarmSaturationMin => Theme?.WarmSaturationMin ?? 45;
    public bool Room => Theme?.Room ?? true;
    public double PollSeconds => Timing?.PollSeconds ?? 30;
    public double BatteryPollSeconds => Timing?.BatteryPollSeconds ?? 120;
    public double IdleSeconds => Timing?.IdleSeconds ?? 300;
    public double HaFallbackSeconds => Timing?.HaFallbackSeconds ?? 60;
    public double ManualKeepHours => Timing?.ManualKeepHours ?? 12;

    /// Sun elevation → 0 (night) … 1 (full day).
    public double Fraction(double elev) => Math.Clamp((elev - SunNight) / (SunDay - SunNight), 0, 1);

    /// First impossible value, or null.
    public string? Validate() {
        static string F(double v) => v.ToString(System.Globalization.CultureInfo.InvariantCulture);
        string? Range(double v, double lo, double hi, string key) => v >= lo && v <= hi ? null : $"config.json: tuning.{key} must be {F(lo)}–{F(hi)}";
        string?[] checks = [
            Range(SunNight, -18, 30, "brightness.sunNight"), Range(SunDay, -18, 60, "brightness.sunDay"),
            SunDay > SunNight ? null : "config.json: tuning.brightness.sunDay must be above sunNight",
            Range(LightsBoost, 0, 100, "brightness.lightsBoost"), Range(LightsBoostSunBelow, -18, 60, "brightness.lightsBoostSunBelow"),
            Range(CloudyDaylight, 0, 100, "brightness.cloudyDaylight"),
            Range(LightSunAbove, -18, 60, "theme.lightSunAbove"), Range(DarkSunBelow, -18, 60, "theme.darkSunBelow"),
            LightSunAbove >= DarkSunBelow ? null : "config.json: tuning.theme.lightSunAbove must not be below darkSunBelow",
            Range(LightBlindAbove, 0, 100, "theme.lightBlindAbove"), Range(DarkBlindBelow, 0, 100, "theme.darkBlindBelow"),
            LightBlindAbove >= DarkBlindBelow ? null : "config.json: tuning.theme.lightBlindAbove must not be below darkBlindBelow",
            Range(WhiteLightsAbove, 0, 100, "theme.whiteLightsAbove"), Range(WhiteLightsBelow, 0, 100, "theme.whiteLightsBelow"),
            WhiteLightsAbove >= WhiteLightsBelow ? null : "config.json: tuning.theme.whiteLightsAbove must not be below whiteLightsBelow",
            Range(WhiteSaturationMax, 0, 100, "theme.whiteSaturationMax"), Range(WarmSaturationMin, 0, 100, "theme.warmSaturationMin"),
            WarmSaturationMin >= WhiteSaturationMax ? null : "config.json: tuning.theme.warmSaturationMin must not be below whiteSaturationMax",
            Range(PollSeconds, 5, 3600, "timing.pollSeconds"), Range(BatteryPollSeconds, 5, 3600, "timing.batteryPollSeconds"),
            Range(IdleSeconds, 30, 86400, "timing.idleSeconds"), Range(HaFallbackSeconds, 0, 3600, "timing.haFallbackSeconds"),
            Range(ManualKeepHours, 0, 168, "timing.manualKeepHours"),
        ];
        return checks.FirstOrDefault(c => c != null);
    }
}

/// One number the settings window shows: where it lives in "tuning", its label, unit and default (same list as the Mac).
sealed record TuningField(string Group, string Key, string Label, string Unit, double Default) {
    public string Id => Group + "." + Key;
    public static readonly TuningField[] Appearance = [
        new("theme", "lightSunAbove", "Light once the sun is above", "°", 4),
        new("theme", "darkSunBelow", "Dark again below", "°", 1),
        new("theme", "lightBlindAbove", "Light needs the blind open at least", "%", 55),
        new("theme", "darkBlindBelow", "Dark at or below", "%", 35),
        new("theme", "whiteLightsAbove", "White lights count as daylight from", "%", 78.4),
        new("theme", "whiteLightsBelow", "…and stop counting below", "%", 66.6),
        new("theme", "whiteSaturationMax", "White: colour saturation up to", "", 35),
        new("theme", "warmSaturationMin", "Warm: colour saturation above", "", 45),
    ];
    public static readonly TuningField[] Tuning = [
        new("brightness", "sunNight", "Night level at or below", "°", -3),
        new("brightness", "sunDay", "Full day level from", "°", 12),
        new("brightness", "lightsBoost", "Room lights at dusk add", "points", 5),
        new("brightness", "lightsBoostSunBelow", "…while the sun is below", "°", 1.5),
        new("brightness", "cloudyDaylight", "Under a fully overcast sky, daylight counts at most", "%", 35),
        new("timing", "pollSeconds", "Check every", "s", 30),
        new("timing", "batteryPollSeconds", "Check on battery every", "s", 120),
        new("timing", "idleSeconds", "Idle (another computer may be in use) after", "s", 300),
        new("timing", "haFallbackSeconds", "Sun takes over when Home Assistant is down for", "s", 60),
        new("timing", "manualKeepHours", "Keep hand-set levels after a restart for", "h", 12),
    ];
    public static IEnumerable<TuningField> All => Appearance.Concat(Tuning);

    /// The values set in a config's tuning block, keyed "group.key".
    public static Dictionary<string, double> SetValues(Tuning? t) {
        var d = new Dictionary<string, double>();
        void Add(string k, double? v) { if (v is double x) d[k] = x; }
        Add("brightness.sunNight", t?.Brightness?.SunNight); Add("brightness.sunDay", t?.Brightness?.SunDay);
        Add("brightness.lightsBoost", t?.Brightness?.LightsBoost); Add("brightness.lightsBoostSunBelow", t?.Brightness?.LightsBoostSunBelow);
        Add("brightness.cloudyDaylight", t?.Brightness?.CloudyDaylight);
        Add("theme.lightSunAbove", t?.Theme?.LightSunAbove); Add("theme.darkSunBelow", t?.Theme?.DarkSunBelow);
        Add("theme.lightBlindAbove", t?.Theme?.LightBlindAbove); Add("theme.darkBlindBelow", t?.Theme?.DarkBlindBelow);
        Add("theme.whiteLightsAbove", t?.Theme?.WhiteLightsAbove); Add("theme.whiteLightsBelow", t?.Theme?.WhiteLightsBelow);
        Add("theme.whiteSaturationMax", t?.Theme?.WhiteSaturationMax); Add("theme.warmSaturationMin", t?.Theme?.WarmSaturationMin);
        Add("timing.pollSeconds", t?.Timing?.PollSeconds); Add("timing.batteryPollSeconds", t?.Timing?.BatteryPollSeconds);
        Add("timing.idleSeconds", t?.Timing?.IdleSeconds); Add("timing.haFallbackSeconds", t?.Timing?.HaFallbackSeconds);
        Add("timing.manualKeepHours", t?.Timing?.ManualKeepHours);
        return d;
    }
}
