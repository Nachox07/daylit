// Switching a monitor's input over DDC/CI (VCP code 0x60): which inputs may be offered, and what is never sent.
// mac/Sources/DaylitCore/Input.swift is the twin; tests/parity/inputs.json holds the shared cases.
//
// An input value is only ever sent when it is on the list `InputRule.Choices` builds:
//  - a monitor is opt-in: only the inputs written in its `inputs` in config.json are ever offered;
//  - on Windows each must also be in the list the monitor reports in its capabilities string (and nothing is
//    offered until that was read); macOS cannot read it (m1ddc has no command for it), so the config is trusted.
using System.Globalization;

namespace Daylit;

/// One entry of a monitor's `inputs` in config.json: the VCP 0x60 value and the name to show.
sealed class InputConfig {
    public double? Value { get; set; }   // read as a number so 17 and 17.0 are the same; InputRule.Whole turns it into the int
    public string? Name { get; set; }
    [System.Text.Json.Serialization.JsonIgnore] public int? Number => InputRule.Whole(Value);
}

readonly record struct InputChoice(int Value, string Name);

static class InputRule {
    /// VCP 0x60 values are one byte; 0 is not an input.
    public static bool Valid(int v) => v is >= 1 and <= 255;

    /// A JSON number that is a whole number (17 and 17.0 both are), else null: a fraction is a config problem the
    /// validation reports, not a file that cannot be read. macOS reads the same numbers the same way.
    public static int? Whole(double? x) => x is double d && double.IsFinite(d) && d == Math.Round(d) && Math.Abs(d) < 1e9 ? (int)d : null;

    /// The inputs a monitor lists for VCP 0x60 in its capabilities string, in its order. null when the string
    /// cannot be read: empty, brackets that do not match (a cut-off answer), a code that is not hex, or a list
    /// with brackets inside it. An empty list when it reads fine but the monitor has no input control, so
    /// nothing may be sent. Inside `vcp(...)` codes are two hex digits each, with or without spaces between
    /// them (some monitors run them together: `16181A5260(...)`), and a group may follow after a space.
    public static List<int>? Capabilities(string text, int feature = 0x60) => Parse(text, feature)?.Inputs;

    /// The feature codes a monitor lists in its capabilities string (`vcp(10 12 62 ...)`), whatever they are; null when
    /// the string cannot be read (the same cases as `Capabilities`). Volume (0x62) is looked up here.
    public static HashSet<int>? Features(string text) => Parse(text, 0x60)?.Codes;

    static (List<int> Inputs, HashSet<int> Codes)? Parse(string text, int feature) {
        // The string ends at the first NUL (the real terminator); whatever the buffer holds after it is not part of it.
        var t = (text.IndexOf('\0') is var nul and >= 0 ? text[..nul] : text).Trim();
        if (t.Length == 0 || Groups(t) is not { Count: 1 } top || top[0].Name.Length != 0 || top[0].Body is not { } body || Groups(body) is not { } parts) return null;
        var list = new List<int>();
        var codes = new HashSet<int>();
        foreach (var p in parts) {
            if (!p.Name.Equals("vcp", StringComparison.OrdinalIgnoreCase)) continue;
            if (p.Body is not { } b || InputsInVcp(b, feature, codes) is not { } v) return null;
            foreach (var x in v) if (!list.Contains(x)) list.Add(x);
        }
        return (list, codes);
    }

    static bool IsSpace(char c) => c is ' ' or '\t' or '\n' or '\r';

    /// The byte written as two hex digits at `i`, or null.
    static int? Byte(string b, int i) =>
        i + 1 < b.Length && Uri.IsHexDigit(b[i]) && Uri.IsHexDigit(b[i + 1]) ? int.Parse(b.AsSpan(i, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture) : null;

    /// The index of the bracket that closes the one at `open`, or -1.
    static int Closing(string b, int open) {
        int depth = 0;
        for (int k = open; k < b.Length; k++) {
            if (b[k] == '(') depth++; else if (b[k] == ')') { depth--; if (depth == 0) return k; }
        }
        return -1;
    }

    /// The values of every feature 0x60 in a `vcp(...)` body; null when the body cannot be read.
    static List<int>? InputsInVcp(string b, int feature, HashSet<int> codes) {
        var list = new List<int>();
        int i = 0;
        while (i < b.Length) {
            if (IsSpace(b[i])) { i++; continue; }
            if (Byte(b, i) is not int code) return null;
            codes.Add(code);
            i += 2;
            int j = i;
            while (j < b.Length && IsSpace(b[j])) j++;
            if (j >= b.Length || b[j] != '(') continue;
            int k = Closing(b, j);
            if (k < 0) return null;
            if (code == feature) {
                if (Values(b[(j + 1)..k]) is not { } v) return null;
                foreach (var x in v) if (!list.Contains(x)) list.Add(x);
            }
            i = k + 1;
        }
        return list;
    }

    /// The input values in the brackets of feature 0x60: bytes, 0 skipped; null for anything else (a nested group too).
    static List<int>? Values(string b) {
        var list = new List<int>();
        int i = 0;
        while (i < b.Length) {
            if (IsSpace(b[i])) { i++; continue; }
            if (Byte(b, i) is not int v) return null;
            i += 2;
            if (Valid(v) && !list.Contains(v)) list.Add(v);
        }
        return list;
    }

    /// Words and bracketed bodies in a row: `name(body) other name2(body)`. null when brackets do not match.
    static List<(string Name, string? Body)>? Groups(string b) {
        var list = new List<(string, string?)>();
        int i = 0;
        while (i < b.Length) {
            if (IsSpace(b[i])) { i++; continue; }
            int j = i;
            while (j < b.Length && b[j] != '(' && b[j] != ')' && !IsSpace(b[j])) j++;
            var name = b[i..j];
            if (j < b.Length && b[j] == ')') return null;
            int open = j;
            while (open < b.Length && IsSpace(b[open])) open++;   // `vcp (` is `vcp(`
            if (open < b.Length && b[open] == '(') {
                int k = Closing(b, open);
                if (k < 0) return null;
                list.Add((name, b[(open + 1)..k]));
                i = k + 1;
            } else {
                list.Add((name, null));
                i = j;
            }
        }
        return list;
    }

    /// The usual name of a VCP 0x60 value (MCCS 2.2; 27 is what USB-C monitors commonly use).
    public static string StandardName(int value) => value switch {
        1 => "VGA 1", 2 => "VGA 2", 3 => "DVI 1", 4 => "DVI 2", 5 => "Composite 1", 6 => "Composite 2",
        7 => "S-Video 1", 8 => "S-Video 2", 9 => "Tuner 1", 10 => "Tuner 2", 11 => "Tuner 3",
        12 => "Component 1", 13 => "Component 2", 14 => "Component 3", 15 => "DisplayPort 1", 16 => "DisplayPort 2",
        17 => "HDMI 1", 18 => "HDMI 2", 27 => "USB-C", _ => $"Input {value}",
    };

    /// The inputs Daylit may offer and send, in the config's order: only what the config lists (a monitor with no
    /// `inputs` gets none), and, when `listed` is known, only what the monitor also lists. `listed` null means it
    /// cannot be checked. A config name wins over the standard one.
    public static List<InputChoice> Choices(IEnumerable<int>? listed, IEnumerable<InputConfig?>? configured) {
        var names = new Dictionary<int, string>();
        var values = new List<int>();
        foreach (var c in configured ?? []) {
            if (c?.Number is not int v || !Valid(v)) continue;
            if (!values.Contains(v)) values.Add(v);
            if (!names.ContainsKey(v) && c.Name?.Trim() is { Length: > 0 } n) names[v] = n;
        }
        var known = listed?.ToHashSet();
        return values.Where(v => known == null || known.Contains(v)).Select(v => new InputChoice(v, names.GetValueOrDefault(v) ?? StandardName(v))).ToList();
    }

    /// What the hotkey sends: `switchTo`, only when it is one of the choices.
    public static int? Target(int? switchTo, IReadOnlyCollection<InputChoice> choices) =>
        switchTo is int v && choices.Any(c => c.Value == v) ? v : null;

    /// Menu labels for monitors: the same name twice gets its place in the list, `Dell U2723QE (2)`.
    public static List<string> MenuLabels(IReadOnlyList<string> labels) {
        var seen = new Dictionary<string, int>();
        return labels.Select(l => {
            if (labels.Count(x => x == l) < 2) return l;
            seen[l] = seen.GetValueOrDefault(l) + 1;
            return $"{l} ({seen[l]})";
        }).ToList();
    }

    /// The menus list a monitor's own actions (turn off, inputs) flat only when exactly one screen is in play (connected,
    /// or held off by Daylit): with more, every monitor with an action gets a submenu named after it, so no item ever loses its monitor's name.
    public static bool MenuIsFlat(int monitorCount) => monitorCount == 1;

    /// The first problem in a monitor's input settings, or null.
    public static string? Validate(IEnumerable<InputConfig?>? inputs, double? switchTo, string? match) {
        int i = 0;
        var values = new List<int>();
        foreach (var c in inputs ?? []) {
            if (c?.Number is not int v || !Valid(v)) return $"config.json: monitor \"{match}\" inputs[{i}] needs a value from 1 to 255";
            values.Add(v);
            i++;
        }
        if (switchTo is double sd) {
            if (Whole(sd) is not int s || !Valid(s)) return $"config.json: monitor \"{match}\" switchTo is 1 to 255";
            if (!values.Contains(s)) return $"config.json: monitor \"{match}\" switchTo must be one of its inputs";
        }
        return null;
    }
}
