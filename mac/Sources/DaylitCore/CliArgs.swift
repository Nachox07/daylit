// What Daylit does with its command line: start the app, run a command, or print the usage and exit 2.
// windows/CliArgs.cs is the twin; tests/parity/cli-args.json holds the shared cases.
//
// An unknown flag, a missing argument or an extra one is a usage error, never a silent start of the app.
// macOS adds launch arguments of its own (-psn_<n>, -NS<name> <value>, -Apple<name> <value>); they are
// dropped before the decision, so a normal launch still starts the app. --tv, --screen and --usb (macOS)
// and --display list|off|on|sleep (macOS) check their own words and exit 2 themselves.
import Foundation

public enum CliArgs {
    public enum Decision: String, Sendable { case app, command, usage }

    /// Every flag each app knows (scripts/check-doc-contracts.py compares these lines with the help and the docs).
    static let macFlags: Set<String> = ["--list-monitors", "--check-config", "--version", "--help", "-h", "--render-snapshots", "--compare-snapshots", "--render-chart-frames", "--tv", "--screen", "--display", "--usb", "--mic"]
    static let windowsFlags: Set<String> = ["--list-monitors", "--check-config", "--version", "--help", "-h", "/?", "--render-snapshots", "--compare-snapshots", "--display", "--mic"]

    /// The arguments without the ones the system adds at launch (macOS): `-psn_…` alone, `-NS…` and `-Apple…` with the
    /// value that follows. Only the leading ones go: the system puts them before anything else, so everything from the
    /// first other argument on reaches the command (and its own parser) untouched.
    public static func withoutLaunchArguments(_ args: [String]) -> [String] {
        var i = 0
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("-psn_") { i += 1 }
            else if (a.hasPrefix("-NS") || a.hasPrefix("-Apple")), i + 1 < args.count, !args[i + 1].hasPrefix("--") { i += 2 }
            else { break }
        }
        return Array(args[i...])
    }

    /// `windows` picks the commands of that app; on macOS the launch arguments are dropped first.
    public static func classify(_ rawArgs: [String], windows: Bool = false) -> Decision {
        let args = windows ? rawArgs : withoutLaunchArguments(rawArgs)
        guard let first = args.first else { return .app }
        let cmd = first.lowercased(), n = args.count
        guard (windows ? windowsFlags : macFlags).contains(cmd) else { return .usage }
        switch cmd {
        case "--list-monitors", "--check-config", "--version", "--help", "-h", "--mic":
            return n == 1 ? .command : .usage
        case "/?":
            return n == 1 ? .command : .usage
        case "--render-snapshots":
            return n == 2 ? .command : .usage
        case "--compare-snapshots":
            return n == 3 ? .command : .usage
        case "--render-chart-frames":
            return n == 2 || (n == 3 && args[2] == "dark") ? .command : .usage
        case "--display":
            if windows { return n == 2 && args[1].lowercased() == "sleep" ? .command : .usage }
            return .command   // its own parser checks the rest
        case "--tv", "--screen", "--usb":
            return .command   // each checks its own words
        default:
            return .usage
        }
    }
}
