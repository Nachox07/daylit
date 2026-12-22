// Editing one member of a JSON object in the file's own text, so everything else (layout, key order, unknown keys, how a number is
// spelled) stays as the user wrote it. The twin of mac/Sources/DaylitCore/JSONTextEdit.swift. It reads JSON without comments, with or
// without trailing commas; a caller with a commented file strips the comments first or refuses.
using System.Text;
using System.Text.Json;

namespace Daylit;

static class JsonTextEdit {
    internal readonly record struct Member(string Key, int KeyStart, int ValueStart, int ValueEnd);

    static bool Space(char c) => c is ' ' or '\t' or '\r' or '\n';
    static int SkipSpace(string t, int i) { while (i < t.Length && Space(t[i])) i++; return i; }

    /// The end of the string that starts at `i` (a quote): one past its closing quote, or -1.
    static int StringEnd(string t, int i) {
        for (int j = i + 1; j < t.Length; j++) {
            if (t[j] == '\\') { j++; continue; }
            if (t[j] == '"') return j + 1;
        }
        return -1;
    }

    /// One past the value that starts at `i`, or -1.
    static int ValueEnd(string t, int i) {
        if (i >= t.Length) return -1;
        if (t[i] == '"') return StringEnd(t, i);
        if (t[i] is '{' or '[') {
            int depth = 0, j = i;
            while (j < t.Length) {
                if (t[j] == '"') { j = StringEnd(t, j); if (j < 0) return -1; continue; }
                if (t[j] is '{' or '[') depth++;
                else if (t[j] is '}' or ']' && --depth == 0) return j + 1;
                j++;
            }
            return -1;
        }
        int k = i;
        while (k < t.Length && !Space(t[k]) && t[k] is not (',' or '}' or ']')) k++;
        return k > i ? k : -1;
    }

    /// The members of the object whose `{` is at `open`, and the index of its `}`; null when it is not an object.
    internal static (List<Member> Members, int Close)? Members(string t, int open) {
        if (open >= t.Length || t[open] != '{') return null;
        var result = new List<Member>();
        int i = open + 1;
        while (true) {
            while (i < t.Length && (Space(t[i]) || t[i] == ',')) i++;
            if (i >= t.Length) return null;
            if (t[i] == '}') return (result, i);
            if (t[i] != '"') return null;
            int keyEnd = StringEnd(t, i);
            if (keyEnd < 0) return null;
            string key;
            try { key = JsonSerializer.Deserialize<string>(t[i..keyEnd])!; } catch (JsonException) { return null; }
            int j = SkipSpace(t, keyEnd);
            if (j >= t.Length || t[j] != ':') return null;
            j = SkipSpace(t, j + 1);
            int end = ValueEnd(t, j);
            if (end < 0) return null;
            result.Add(new Member(key, i, j, end));
            i = end;
        }
    }

    /// The `{` of the object at `path` (keys down from the top-level object), or -1 when the path is missing or not objects.
    static int Object(string t, string[] path) {
        int open = SkipSpace(t, 0);
        foreach (var key in path) {
            if (Members(t, open)?.Members is not { } members) return -1;
            int at = members.FindIndex(m => m.Key == key);
            if (at < 0 || t[members[at].ValueStart] != '{') return -1;
            open = members[at].ValueStart;
        }
        return open < t.Length && t[open] == '{' ? open : -1;
    }

    static (List<Member> Members, int Open, int Close)? At(string t, string[] path) {
        int open = Object(t, path);
        return open >= 0 && Members(t, open) is var (members, close) ? (members, open, close) : null;
    }

    /// A string as JSON text, escaped as the Mac writes it (slashes and non-ASCII as they are).
    public static string Quote(string s) {
        var o = new StringBuilder("\"");
        foreach (var c in s)
            o.Append(c switch {
                '"' => "\\\"", '\\' => "\\\\", '\n' => "\\n", '\r' => "\\r", '\t' => "\\t", '\b' => "\\b", '\f' => "\\f",
                < ' ' => $"\\u{(int)c:x4}", _ => c.ToString(),
            });
        return o.Append('"').ToString();
    }

    /// Sets (`json` given) or removes (`json` null) `key` in the object at `path`, touching nothing else. False when the object is not there.
    public static bool Put(ref string text, string[] path, string key, string? json) {
        if (At(text, path) is not var (members, open, close)) return false;
        int existing = members.FindIndex(m => m.Key == key);
        if (json == null) {
            if (existing < 0) return true;
            int start = members[existing].KeyStart, end = members[existing].ValueEnd;
            while (start > open + 1 && Space(text[start - 1])) start--;
            int after = SkipSpace(text, end);
            if (after < text.Length && text[after] == ',') end = after + 1;
            else if (start > open + 1 && text[start - 1] == ',') start--;   // the last member: its comma goes instead
            text = text.Remove(start, end - start);
            return true;
        }
        if (existing >= 0) {
            var m = members[existing];
            text = text[..m.ValueStart] + json + text[m.ValueEnd..];
            return true;
        }
        string nl = NewLine(text), indent = new(' ', 2 * (path.Length + 1)), member = $"{Quote(key)}: {json}";
        if (members.Count > 0) text = text.Insert(members[^1].ValueEnd, "," + nl + indent + member);
        else text = text[..(open + 1)] + nl + indent + member + nl + new string(' ', 2 * path.Length) + text[close..];
        return true;
    }

    /// The file's own line ending, so an edit does not mix two.
    public static string NewLine(string text) => text.Contains("\r\n", StringComparison.Ordinal) ? "\r\n" : "\n";

    /// The text of each element of the array held by `key` in the object at `path`, exactly as written. Null when the member is missing, is
    /// not an array, or the text cannot be read.
    public static List<string>? Elements(string t, string[] path, string key) {
        if (At(t, path) is not var (members, _, _)) return null;
        int at = members.FindIndex(m => m.Key == key);
        if (at < 0 || t[members[at].ValueStart] != '[') return null;
        var result = new List<string>();
        int i = members[at].ValueStart + 1;
        while (true) {
            while (i < t.Length && (Space(t[i]) || t[i] == ',')) i++;
            if (i >= t.Length) return null;
            if (t[i] == ']') return result;
            int end = ValueEnd(t, i);
            if (end < 0) return null;
            result.Add(t[i..end]);
            i = end;
        }
    }

    /// How many members of the object at `path` have this key (escaped spellings count as the same key). `Put` and `Elements` act on the
    /// first one only, so a caller that edits a key checks for more than one first.
    public static int Count(string text, string[] path, string key) => At(text, path) is var (members, _, _) ? members.Count(m => m.Key == key) : 0;

    /// Whether the object at `path` has the same key twice. False when it is not there.
    public static bool HasRepeatedKeys(string text, string[] path) =>
        At(text, path) is var (members, _, _) && members.Select(m => m.Key).Distinct(StringComparer.Ordinal).Count() != members.Count;

    public static bool IsEmpty(string text, string[] path) => At(text, path) is var (members, _, _) && members.Count == 0;
}
