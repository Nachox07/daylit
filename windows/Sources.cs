// Where automatic mode gets its inputs: the sun computed locally, or Home Assistant.
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace Daylit;

/// Inputs of one automatic decision. Levels: per monitor [day, blindDown, night], plus nightLights when it has one.
sealed record Inputs(double Elev, double Pos, bool Lights, double Bri, double Sat, double[][] Levels, bool? Auto, bool HasBlind) {
    /// Per monitor: the HA "set" helper's value and when it last changed (Unix s), or null without one.
    public (double Value, double Changed)?[] Remote { get; init; } = [];
    /// The light sensor's reading (-1: none or not a number) and seconds since it last reported (-1: no sensor).
    public double Light { get; init; } = -1;
    public double LightAge { get; init; } = -1;
    /// Its unit_of_measurement (W, kW, lx…); null when unknown.
    public string? LightUnit { get; init; }
    /// How clear the sky is, 0…1, when the light sensor says.
    public double? LightRatio { get; init; }
    /// Per monitor: Home Assistant's own [day, blindDown, night, nightLights] (-1 where it has no value), for the Settings
    /// chart; null when these inputs did not come from Home Assistant.
    public double[][]? FromHa { get; init; }
    /// `Elev` is Home Assistant's own sun reading (not the computed sun or the night substitute for a missing entity).
    public bool ElevReported { get; init; }
    /// The lights entity is missing or unavailable (Lights is false then).
    public bool LightsGone { get; init; }
    /// Configured entities Home Assistant does not have (autoSwitch, sun); empty when none is missing.
    public IReadOnlyList<string> Missing { get; init; } = [];
}

/// Where this computer may send its token (TokenDestinationRule): the address and token name it last approved, kept in
/// the registry (not in config.json, which a sync tool or a hand edit can change), so a changed address is asked about
/// before the token goes there.
static class TokenGate {
    static readonly object gate = new();

    public static TokenDestination? Destination(HaConfig? h) => TokenDestination.Create(h?.Url, h?.TokenName);
    public static TokenDestination? Remembered => Settings.ApprovedToken;

    /// The decision for this config. Read only: an address is remembered only by Trust / TrustUrlEdit.
    public static TokenDestinationRule.Decision Decide(HaConfig? h) {
        lock (gate) {
            var cur = Destination(h);
            return TokenDestinationRule.Decide(cur, Remembered, () => cur != null && Cred.Stored(cur.TokenName));   // presence only, never read
        }
    }

    /// Whether the token may go to this config's address now.
    public static bool Allows(HaConfig? h) => TokenDestinationRule.Allows(Decide(h));

    /// Approved on this computer: Use in the panel, or a token pasted in the token window (for the destination it showed).
    public static void Trust(TokenDestination? d) { lock (gate) { if (d != null) Settings.ApprovedToken = d; } }

    /// The URL typed in this computer's Settings window: approved, keeping the remembered token name.
    public static void TrustUrlEdit(TokenDestination? d) {
        lock (gate) { if (d != null) Settings.ApprovedToken = TokenDestinationRule.AfterUrlEdit(d, Remembered); }
    }
}

/// Home Assistant REST: one template call per tick returns everything; sensors are posted back.
static class HAClient {
    static readonly HttpClient http = HaErrorRule.NoRedirectClient(TimeSpan.FromSeconds(6));   // no redirects: the token must not follow one
    public static volatile string? Token;   // written on the UI thread, read by REST ticks and the push client
    public static string? LastError;
    /// The underlying cause of the last failure (exception or HTTP status), for the log.
    public static string? LastCause;
    /// The last failure was a connection problem that usually clears by itself (see HaErrorRule).
    public static bool Transient;

    record Answer(double? elev, double pos, bool lights, bool? auto, double[][] m, double bri = 0, double sat = 100, double light = -1, double lightAge = -1, string? lightUnit = null, bool lightsGone = false);

    /// The token for this config's address, or null when it may not go there yet (TokenGate) or none is stored.
    static string? TokenFor(HaConfig? h) => TokenGate.Allows(h) ? Token : null;

    public static Task<string?> Call(Config c, string path, object body) => Send(c, path, body, ownToken: false, null);

    /// The Settings window's Test: only the token it read for the pair the gate approved, never the running one (which
    /// belongs to the running config and may be for another address). null sends no token and fails as "no token".
    public static Task<string?> CallWithToken(Config c, string path, object body, string? token) => Send(c, path, body, ownToken: true, token);

    static async Task<string?> Send(Config c, string path, object body, bool ownToken, string? token) {
        if (c.HomeAssistant?.Url is not { } url) { LastError = "Home Assistant is not configured"; Transient = false; return null; }
        var decision = TokenGate.Decide(c.HomeAssistant);
        if (decision is TokenDestinationRule.Decision.Ask or TokenDestinationRule.Decision.Hold) {
            LastError = "Waiting for you to approve the Home Assistant address (panel)"; LastCause = null; Transient = false; return null;
        }
        var tok = TokenDestinationRule.TokenToSend(decision, ownToken, token, Token);   // one read: Load() can set Token to null meanwhile; NoToken: nothing was stored when checked, so none is read now
        if (tok == null) { LastError = "No Home Assistant token (Settings → Home Assistant → Token…)"; Transient = false; return null; }
        try {
            using var req = new HttpRequestMessage(HttpMethod.Post, url.TrimEnd('/') + path) {
                Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json") };
            req.Headers.Authorization = new("Bearer", tok);
            using var r = await http.SendAsync(req);
            Transient = false;
            if (!r.IsSuccessStatusCode && HaErrorRule.Transient((int)r.StatusCode)) Transient = true;
            if ((int)r.StatusCode == 401) { LastError = "Home Assistant rejected the token"; LastCause = "HTTP 401"; return null; }
            if (!r.IsSuccessStatusCode) {
                LastError = HaErrorRule.IsRedirect((int)r.StatusCode) ? "Home Assistant redirected the request; Daylit does not follow redirects" : $"Home Assistant answered {(int)r.StatusCode}";
                LastCause = HaErrorRule.StatusCause((int)r.StatusCode); return null;
            }
            LastError = null; LastCause = null;
            return await r.Content.ReadAsStringAsync();
        } catch (Exception e) {
            LastError = "Cannot reach Home Assistant"; Transient = true;
            var inner = e.InnerException ?? e;
            LastCause = $"{inner.GetType().Name}: {inner.Message}";
            return null;
        }
    }

    public static async Task<Inputs?> State(Config c, IReadOnlyList<Mon> mons) {
        var h = c.HomeAssistant!;
        var s = await Call(c, "/api/template", new { template = HaTemplate.Build(h, mons.Select(m => m.Spec?.HomeAssistant)) });
        if (s == null) return null;
        try {
            var a = JsonSerializer.Deserialize<Answer>(s);
            if (a == null || a.m == null || a.m.Length != mons.Count || a.m.Any(v => v == null || v.Length != 6)) {
                LastError = "Unexpected answer from Home Assistant"; Transient = false; return null;
            }
            // Every number kept to the range it can really have: an absurd answer must not reach the formulas.
            a = a with { elev = a.elev is double e0 ? HaBounds.Elevation(e0) : null, pos = HaBounds.Position(a.pos),
                         bri = HaBounds.Brightness(a.bri), sat = HaBounds.Saturation(a.sat), light = HaBounds.Reading(a.light),
                         lightAge = HaBounds.Age(a.lightAge), m = a.m.Select(HaBounds.Row).ToArray() };
            // Local numbers wherever HA has no value; nightLights as a fourth when either has one.
            var levels = mons.Select((m, i) => Chart.EffectiveLevels(m.LocalLevels, a.m[i])).ToArray();
            var remote = a.m.Select(v => v[4] >= 0 && v[5] > 0 ? ((double, double)?)(v[4], v[5]) : null).ToArray();
            // A sun entity Home Assistant does not have: the computed sun when there is a location, else night as before.
            double elev = a.elev ?? (c.Location is { } loc ? Sun.Elevation(DateTimeOffset.UtcNow, loc.Latitude, loc.Longitude) : -10);
            var missing = HaTemplate.Missing(h, a.elev == null, a.auto == null);
            return new Inputs(elev, a.pos, a.lights, a.bri, a.sat, levels, a.auto, !string.IsNullOrWhiteSpace(h.Cover)) { ElevReported = a.elev != null, LightsGone = a.lightsGone, Remote = remote, Light = a.light, LightAge = a.lightAge, LightUnit = a.lightUnit, FromHa = a.m.Select(v => v[..4]).ToArray(), Missing = missing };
        } catch { LastError = "Unexpected answer from Home Assistant"; Transient = false; return null; }
    }

    static readonly HttpClient slow = HaErrorRule.NoRedirectClient(TimeSpan.FromSeconds(60));

    /// The last `days` of a sensor's history, as Home Assistant returns it, or the cause of the failure.
    /// Leaves LastError and Transient alone: it runs beside the tick, which reads them.
    public static async Task<(string? Body, string? Cause)> History(Config c, string entity, double days) {
        if (c.HomeAssistant?.Url is not { } url || TokenFor(c.HomeAssistant) is not { } tok) return (null, "not configured");
        static string Iso(DateTimeOffset t) =>
            t.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture).Replace("+", "%2B");   // "+" would read as a space
        var end = DateTimeOffset.UtcNow; var start = end.AddDays(-days);
        string path = $"/api/history/period/{Iso(start)}?end_time={Iso(end)}&filter_entity_id={entity}&minimal_response&no_attributes";
        try {
            using var req = new HttpRequestMessage(HttpMethod.Get, url.TrimEnd('/') + path);
            req.Headers.Authorization = new("Bearer", tok);
            using var r = await slow.SendAsync(req);
            if (!r.IsSuccessStatusCode) return (null, HaErrorRule.StatusCause((int)r.StatusCode));
            return (await r.Content.ReadAsStringAsync(), null);
        } catch (Exception e) {
            var inner = e.InnerException ?? e;
            return (null, $"{inner.GetType().Name}: {inner.Message}");
        }
    }

    public static Task<string?> Publish(Config c, Mon m, int applied, int target, bool manual, double sun, Inputs s) =>
        !Config.IsEntityId(m.Spec!.HomeAssistant!.Sensor ?? "") ? Task.FromResult<string?>(null) :
        Call(c, "/api/states/" + m.Spec!.HomeAssistant!.Sensor, new {
            state = applied,
            attributes = new Dictionary<string, object?> {
                ["friendly_name"] = m.Label + " brightness", ["unit_of_measurement"] = "%", ["icon"] = "mdi:monitor",
                ["target"] = target, ["manual"] = manual, ["offset"] = m.Offset ?? 0, ["daylight"] = Math.Round(sun * 100) / 100,
                ["light"] = s.LightRatio is double lr ? Math.Round(lr * 100, MidpointRounding.AwayFromZero) / 100 : null,   // how clear the sky is
                ["sun_elevation"] = s.Elev, ["blind"] = s.Pos, ["lights"] = s.Lights, ["source"] = "Windows" } });

    /// input_number/set_value: a level from an accepted suggestion (Suggest.cs). Returns null when it worked, otherwise
    /// why not (read straight after the call, so a tick's own error is not mistaken for it).
    public static async Task<string?> SetNumber(Config c, string entity, double value) {
        if (!Config.IsEntityId(entity)) return "not an entity id";
        var answer = await Call(c, "/api/services/input_number/set_value", new { entity_id = entity, value });
        return answer != null ? null : LastError ?? "no answer";
    }

    /// An input_number's min, max and step, so a suggestion rounds to a value it accepts; null when Home Assistant
    /// does not answer or the entity has none. Leaves LastError and Transient alone, like History.
    /// Answered is true when Home Assistant gave a 200 (Step is null then if the entity has no min/max/step).
    public static async Task<(NumberStep? Step, bool Answered)> GetNumberStep(Config c, string entity) {
        if (c.HomeAssistant?.Url is not { } url || TokenFor(c.HomeAssistant) is not { } tok || !Config.IsEntityId(entity)) return (null, false);
        try {
            using var req = new HttpRequestMessage(HttpMethod.Get, url.TrimEnd('/') + "/api/states/" + entity);
            req.Headers.Authorization = new("Bearer", tok);
            using var r = await http.SendAsync(req);
            return r.IsSuccessStatusCode ? (NumberStep.Parse(await r.Content.ReadAsStringAsync()), true) : (null, false);
        } catch { return (null, false); }
    }

    /// Settings → Test connection for an address that is not approved: asks Home Assistant's front page with no token at all.
    /// Any HTTP answer shows a server is there; the token is never sent. Returns null when something answered, else why not.
    public static async Task<string?> Probe(string url) {
        if (TokenDestination.Normalise(url) is null) return "That is not an http:// or https:// address.";
        try {
            using var req = new HttpRequestMessage(HttpMethod.Get, url.Trim().TrimEnd('/') + "/api/");
            using var r = await http.SendAsync(req);
            return null;
        } catch (Exception e) { var inner = e.InnerException ?? e; return $"Cannot reach Home Assistant ({inner.GetType().Name}: {inner.Message})"; }
    }

    public static Task<string?> SetSwitch(Config c, bool on) =>
        Call(c, "/api/services/input_boolean/" + (on ? "turn_on" : "turn_off"), new { entity_id = c.HomeAssistant!.AutoSwitch });
}

/// The Home Assistant token lives in Windows Credential Manager, never in config.json.
/// A DPAPI-encrypted backup copy sits in Daylit's folder: a background (S4U) logon before the user signs in can make Windows write the credential set back without the user-protected entries.
static class Cred {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CREDENTIAL { public uint Flags, Type; public string TargetName; public string? Comment; public long LastWritten;
        public uint BlobSize; public IntPtr Blob; public uint Persist, AttributeCount; public IntPtr Attributes; public string? TargetAlias, UserName; }
    [DllImport("advapi32", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredReadW(string target, uint type, uint flags, out IntPtr cred);
    [DllImport("advapi32", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredWriteW(ref CREDENTIAL c, uint flags);
    [DllImport("advapi32")] static extern void CredFree(IntPtr p);

    /// The token; when Credential Manager has lost it and the backup decrypts, the backup is used and written back.
    public static string? Read(string target) {
        var raw = ReadRaw(target);
        // A token saved by an older build has no backup yet: make one, once per target per run (the push getter calls Read often).
        if (!string.IsNullOrWhiteSpace(raw)) {
            bool first; lock (Backup.Gate) first = Backup.Checked.Add(target);
            if (first && TokenBackupRule.ShouldBackUp(raw, Backup.Exists(target))) Backup.Save(target, raw);
        }
        var o = TokenBackupRule.Decide(raw, raw == null ? Backup.Load(target) : null);   // the backup is only opened when the entry is missing
        if (o.Restore && o.Token != null) {
            bool ok; lock (Backup.Gate) ok = WriteRaw(target, "homeassistant", o.Token);
            if (ok) Log.Write("token: Credential Manager had lost it; restored from Daylit's encrypted backup");
            else Log.Write("token: Credential Manager had lost it; using Daylit's encrypted backup (could not write it back)");
        }
        return o.Token;
    }
    static string? ReadRaw(string target) {
        if (!CredReadW(target, 1 /* GENERIC */, 0, out var p))
            // Only "not found" means nothing is stored; any other failure returns "" (stored but unreadable), which push retries on backoff.
            return Marshal.GetLastWin32Error() == 1168 /* ERROR_NOT_FOUND */ ? null : "";
        try {
            var c = Marshal.PtrToStructure<CREDENTIAL>(p);
            return c.BlobSize == 0 ? null : Marshal.PtrToStringUni(c.Blob, (int)c.BlobSize / 2).Trim();
        } finally { CredFree(p); }
    }
    /// The stored token, or null when none is stored or it could not be read: for the REST client, which treats both as "no token".
    public static string? ReadUsable(string target) => Read(target) is { Length: > 0 } t ? t : null;
    /// Whether one is stored; the secret is never converted to a string.
    public static bool Stored(string target) {
        if (CredReadW(target, 1 /* GENERIC */, 0, out var p)) {
            try { if (Marshal.PtrToStructure<CREDENTIAL>(p).BlobSize > 0) return true; } finally { CredFree(p); }
        }
        // Nothing usable stored: Read restores a lost entry from the backup, and only then does it count as stored.
        return Read(target) is { Length: > 0 };
    }
    /// False when Windows refused to store it (the caller must not treat the token as saved).
    public static bool Write(string target, string user, string secret) {
        if (!WriteRaw(target, user, secret)) return false;
        Backup.Save(target, secret);
        return true;
    }
    static bool WriteRaw(string target, string user, string secret) {
        var b = Encoding.Unicode.GetBytes(secret); var h = Marshal.AllocHGlobal(b.Length);
        try {
            Marshal.Copy(b, 0, h, b.Length);
            var c = new CREDENTIAL { Type = 1, TargetName = target, UserName = user, BlobSize = (uint)b.Length, Blob = h, Persist = 2 /* LOCAL_MACHINE */ };
            return CredWriteW(ref c, 0);
        } finally { Marshal.FreeHGlobal(h); }
    }

    /// The encrypted copy: %LOCALAPPDATA%\Daylit\token-<name>.bin, DPAPI for the current user with a fixed app entropy. The token is never logged.
    static class Backup {
        public static readonly object Gate = new();   // UI and push threads both read the token: Save, Load and the restore write-back take turns
        public static readonly HashSet<string> Checked = new();   // targets already checked for a missing backup this run (under Gate)
        static bool loadFailLogged;   // logged once per run, never with error data
        static readonly byte[] Entropy = Encoding.UTF8.GetBytes("Daylit token backup v1");
        static string PathFor(string target) => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Daylit", TokenBackupRule.FileName(target));
        public static bool Exists(string target) { try { return System.IO.File.Exists(PathFor(target)); } catch { return false; } }
        public static void Save(string target, string secret) {
            lock (Gate) try {
                var path = PathFor(target);
                System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
                var enc = System.Security.Cryptography.ProtectedData.Protect(Encoding.UTF8.GetBytes(secret), Entropy, System.Security.Cryptography.DataProtectionScope.CurrentUser);
                var tmp = path + ".tmp";
                System.IO.File.WriteAllBytes(tmp, enc);
                System.IO.File.Move(tmp, path, true);
            } catch { Log.Write("token: could not write the encrypted backup"); }
        }
        public static string? Load(string target) {
            lock (Gate) try {
                var path = PathFor(target);
                if (!System.IO.File.Exists(path)) return null;
                return Encoding.UTF8.GetString(System.Security.Cryptography.ProtectedData.Unprotect(System.IO.File.ReadAllBytes(path), Entropy, System.Security.Cryptography.DataProtectionScope.CurrentUser));
            } catch { if (!loadFailLogged) { loadFailLogged = true; Log.Write("token: the encrypted backup could not be read (another account or machine?); asking for the token"); } return null; }
        }
    }
}
