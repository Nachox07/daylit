// What Daylit does with its command line: start the app, run a command, or print the usage and exit 2.
// mac/Sources/DaylitCore/CliArgs.swift is the twin; tests/parity/cli-args.json holds the shared cases.
//
// An unknown flag, a missing argument or an extra one is a usage error, never a silent start of the app.
// macOS adds launch arguments of its own (-psn_<n>, -NS<name> <value>, -Apple<name> <value>); Windows has none.
namespace Daylit;

enum CliDecision { App, Command, Usage }

static class CliArgs {
    // Every flag each app knows (scripts/check-doc-contracts.py compares these lines with the help and the docs).
    static readonly HashSet<string> MacFlags = ["--list-monitors", "--check-config", "--version", "--help", "-h", "--render-snapshots", "--compare-snapshots", "--render-chart-frames", "--tv", "--screen", "--display", "--usb", "--mic"];
    static readonly HashSet<string> WindowsFlags = ["--list-monitors", "--check-config", "--version", "--help", "-h", "/?", "--render-snapshots", "--compare-snapshots", "--display", "--mic"];

    /// `windows` picks the commands of that app (the macOS twin drops the system's launch arguments first).
    public static CliDecision Classify(string[] args, bool windows = true) {
        if (!windows) args = WithoutLaunchArguments(args);
        if (args.Length == 0) return CliDecision.App;
        var cmd = args[0].ToLowerInvariant();
        int n = args.Length;
        if (!(windows ? WindowsFlags : MacFlags).Contains(cmd)) return CliDecision.Usage;
        CliDecision Ok(bool fits) => fits ? CliDecision.Command : CliDecision.Usage;
        switch (cmd) {
            case "--list-monitors" or "--check-config" or "--version" or "--help" or "-h" or "--mic": return Ok(n == 1);
            case "/?": return Ok(n == 1);
            case "--render-snapshots": return Ok(n == 2);
            case "--compare-snapshots": return Ok(n == 3);
            case "--render-chart-frames": return Ok(n == 2 || (n == 3 && args[2] == "dark"));
            case "--display":
                return windows ? Ok(n == 2 && args[1].Equals("sleep", StringComparison.OrdinalIgnoreCase)) : CliDecision.Command;
            case "--tv" or "--screen" or "--usb": return CliDecision.Command;   // each checks its own words
            default: return CliDecision.Usage;
        }
    }

    static string[] WithoutLaunchArguments(string[] args) {
        // Only the leading ones: everything from the first other argument on reaches the command untouched.
        int i = 0;
        while (i < args.Length) {
            var a = args[i];
            if (a.StartsWith("-psn_", StringComparison.Ordinal)) i += 1;
            else if ((a.StartsWith("-NS", StringComparison.Ordinal) || a.StartsWith("-Apple", StringComparison.Ordinal))
                     && i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal)) i += 2;
            else break;
        }
        return args[i..];
    }
}
