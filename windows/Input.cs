// Switching a monitor's input over DDC/CI (VCP code 0x60): which inputs may be offered, and what is never sent.
// mac/Sources/DaylitCore/Input.swift is the twin; tests/parity/inputs.json holds the shared cases.
//
// An input value is only ever sent when it is on the list `InputRule.Choices` builds:
//  - the inputs the monitor itself lists in its capabilities string, when that can be read (the usual case
//    here), in the monitor's order; config.json only gives them names; or
//  - when it cannot be read, only the inputs written in config.json.
using System.Globalization;

namespace Daylit;

/// One entry of a monitor's `inputs` in config.json: the VCP 0x60 value and the name to show.
sealed class InputConfig {
    public int? Value { get; set; }
    public string? Name { get; set; }
}

readonly record struct InputChoice(int Value, string Name);

static class InputRule {
    /// VCP 0x60 values are one byte; 0 is not an input.
    public static bool Valid(int v) => v is >= 1 and <= 255;

    /// The inputs a monitor lists for VCP 0x60 in its capabilities string, in its order. null when the string
    /// cannot be read (empty, or its brackets do not match: a cut-off answer). An empty list when it reads
    /// fine but the monitor has no input control, so nothing may be sent.
    public static List<int>? Capabilities(string text) {
        var t = text.Replace("\0", "").Trim();
        if (t.Length == 0 || Groups(t) is not { Count: 1 } top || top[0].Name.Length != 0 || top[0].Body is not { } body || Groups(body) is not { } parts) return null;
        if (parts.FirstOrDefault(p => p.Name.Equals("vcp", StringComparison.OrdinalIgnoreCase)).Body is not { } vcp) return [];
        if (Groups(vcp) is not { } features) return null;
        if (features.FirstOrDefault(f => Hex(f.Name) == 0x60).Body is not { } input) return [];
        var list = new List<int>();
        foreach (var token in input.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
            if (Hex(token) is int v && Valid(v) && !list.Contains(v)) list.Add(v);
        return list;
    }

    static bool IsSpace(char c) => c is ' ' or '\t' or '\n' or '\r';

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
            if (j < b.Length && b[j] == '(') {
                int depth = 0, k = j;
                while (k < b.Length) {
                    if (b[k] == '(') depth++; else if (b[k] == ')') { depth--; if (depth == 0) break; }
                    k++;
                }
                if (depth != 0 || k >= b.Length) return null;
                list.Add((name, b[(j + 1)..k]));
                i = k + 1;
            } else {
                list.Add((name, null));
                i = j;
            }
        }
        return list;
    }

    /// One or two hex digits, as a capabilities string writes a byte.
    static int? Hex(string s) =>
        s.Length is >= 1 and <= 2 && s.All(Uri.IsHexDigit) ? int.Parse(s, NumberStyles.HexNumber, CultureInfo.InvariantCulture) : null;

    /// The usual name of a VCP 0x60 value (MCCS 2.2; 27 is what USB-C monitors commonly use).
    public static string StandardName(int value) => value switch {
        1 => "VGA 1", 2 => "VGA 2", 3 => "DVI 1", 4 => "DVI 2", 5 => "Composite 1", 6 => "Composite 2",
        7 => "S-Video 1", 8 => "S-Video 2", 9 => "Tuner 1", 10 => "Tuner 2", 11 => "Tuner 3",
        12 => "Component 1", 13 => "Component 2", 14 => "Component 3", 15 => "DisplayPort 1", 16 => "DisplayPort 2",
        17 => "HDMI 1", 18 => "HDMI 2", 27 => "USB-C", _ => $"Input {value}",
    };

    /// The inputs Daylit may offer and send. `listed`: what the monitor reports (null: unknown). A name from the
    /// config wins over the standard one; a configured input the monitor does not list is dropped.
    public static List<InputChoice> Choices(IEnumerable<int>? listed, IEnumerable<InputConfig?>? configured) {
        var cfg = (configured ?? []).Where(c => c != null).Select(c => c!).ToList();
        var names = new Dictionary<int, string>();
        foreach (var c in cfg)
            if (c.Value is int v && Valid(v) && !names.ContainsKey(v) && c.Name?.Trim() is { Length: > 0 } n) names[v] = n;
        var values = listed ?? cfg.Where(c => c.Value != null).Select(c => c.Value!.Value);
        var list = new List<InputChoice>();
        foreach (var v in values)
            if (Valid(v) && !list.Any(c => c.Value == v)) list.Add(new InputChoice(v, names.GetValueOrDefault(v) ?? StandardName(v)));
        return list;
    }

    /// What the hotkey sends: `switchTo`, only when it is one of the choices.
    public static int? Target(int? switchTo, IReadOnlyCollection<InputChoice> choices) =>
        switchTo is int v && choices.Any(c => c.Value == v) ? v : null;

    /// The first problem in a monitor's input settings, or null.
    public static string? Validate(IEnumerable<InputConfig?>? inputs, int? switchTo, string? match) {
        int i = 0;
        foreach (var c in inputs ?? []) {
            if (c?.Value is not int v || !Valid(v)) return $"config.json: monitor \"{match}\" inputs[{i}] needs a value from 1 to 255";
            i++;
        }
        if (switchTo is int s && !Valid(s)) return $"config.json: monitor \"{match}\" switchTo is 1 to 255";
        return null;
    }
}
