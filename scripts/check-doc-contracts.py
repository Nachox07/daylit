#!/usr/bin/env python3
"""Check documented config paths and CLI usage from source, without launching either app."""

import argparse
import json
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CORE = "mac/Sources/DaylitCore/"
PLATFORMS = ("macOS", "Windows")
FLAG = r'(?<![\w-])(?:--[a-z][a-z-]*|-h\b|/\?)'
# Flags in setup and contributor commands for external tools or repository scripts.
OTHER_FLAGS = {"--cask", "--clobber", "--ignore-missing", "--list-runtimes", "--quick",
               "--ref", "--show-bin-path", "--zap"}
# Inline code also names commands, values, runtime fields, and code symbols.
OTHER_SPANS = set("""
    add await camelCase canSetDefault colorcpl hostname config.example.json config.json corrections.json
    blind brightness cleared controllable daylight daylit.lock daylit.log ddc display
    false gamma.json hdr homeassistant ioreg kIOPMUserActiveLocal kill layouts.json
    list lowerCamelCase m1ddc manual native none notes null off offset on path problems
    rememberedStep remove screensDidWake security settings shouldSleepAgain sudo
    sunshine.log target tokenStored true uhubctl uuid
""".split())


def paths(value, prefix=""):
    """Include container keys, and visit every entry of an array."""
    if isinstance(value, dict):
        for key, child in value.items():
            path = prefix + key
            yield path
            yield from paths(child, path + ".")
    elif isinstance(value, list):
        for child in value:
            yield from paths(child, prefix)


def documented_keys(markdown):
    # Config names are written as inline code or quoted keys in JSON examples.
    # Remove fenced code markers so their language names aren't treated as inline code.
    markdown = re.sub(r"^ *`{3,}.*$", "", markdown, flags=re.M)
    names = set(re.findall(r'`([a-z][A-Za-z0-9]*(?:\.[a-z][A-Za-z0-9]*)*)`', markdown))
    names.update(re.findall(r'"([a-z][A-Za-z0-9]*)"\s*:', markdown))
    names -= OTHER_SPANS
    return {f"tuning.{name}" if name.startswith(("brightness.", "theme.", "timing.")) else name
            for name in names}


def config_doc_errors(example, probe, markdown):
    leaves = {path.rsplit(".", 1)[-1] for path in probe}
    for path in sorted(example - probe):
        yield f"config.example.json: {path} has no loader probe"
    for name in sorted(documented_keys(markdown)):
        if name not in (probe if "." in name else leaves):
            yield f"config documentation: {name} has no loader probe"


def config_fields(source, swift, extra_name=None):
    # Both loaders bind these stored members by name. Native parity probes also
    # check the actual decoded values, including custom decoders and key aliases.
    source = re.sub(r"//[^\n]*", "", source)
    declaration = r"\bstruct (\w+):[^{]+\{" if swift else r"\bsealed class (\w+)\s*\{"
    member = (r"^ *public (?:var|let) (\w+): *([\w.?\[\]]+)\s*(?=\n|$)" if swift else
              r"public ([\w.?\[\]]+) (\w+)\s*\{\s*get;\s*set;\s*\}")
    result = {}
    for start in re.finditer(declaration, source):
        depth = 1
        for brace in re.finditer(r"[{}]", source[start.end():]):
            depth += 1 if brace[0] == "{" else -1
            if not depth:
                break
        else:
            raise ValueError(f"unclosed config declaration {start[1]}")
        body = source[start.end():start.end() + brace.start()]
        fields = {}
        for field in re.finditer(member, body, re.M):
            before = body[:field.start()]
            if before.count("{") != before.count("}"):
                continue  # nested type
            key, kind = field.groups() if swift else field.groups()[::-1]
            key = key[0].lower() + key[1:]
            fields[key] = kind.translate(str.maketrans("", "", "?[]"))
        name = f"{extra_name}.{start[1]}" if extra_name else start[1]
        result[name] = fields
    return result


def loader_paths(read, platform):
    swift = platform == "macOS"
    files = [CORE + name + ".swift" for name in ("Config", "Input", "Tuning", "UsbSwitch", "Audio", "TV")]
    fields = {}
    for path in files if swift else ("windows/Config.cs", "windows/Input.cs", "windows/Audio.cs"):
        fields.update(config_fields(read(path), swift, "TV" if path.endswith("/TV.swift") else None))

    def walk(kind, prefix=""):
        for key, child in fields.get(kind, {}).items():
            path = prefix + key
            yield path
            if child != "WholeNumber":  # its decoder reads a single JSON number
                yield from walk(child, path + ".")

    return set(walk("Config"))


def usage(text):
    flags = set(re.findall(FLAG, text))
    subcommands = set()
    first = re.match(FLAG, text)
    if first and first[0] in {"--display", "--screen", "--tv", "--usb"}:
        for part in text[first.end():].replace("\\|", "|").split("|"):
            words = part.split()
            if words:
                subcommands.add(f"{first[0]} {words[0]}")
    return flags | subcommands


def cli_errors(read):
    table = read("CONTRIBUTING.md").split("## CLI and debug switches\n", 1)[1].split("\n## ", 1)[0]
    rows = re.findall(r"^\| `([^`]+)` \| (Both|macOS|Windows) \|", table, re.M)
    documented = {platform: set().union(*(usage(row) for row, os in rows if os in ("Both", platform)))
                  for platform in PLATFORMS}
    for platform, path, args_path, flags_name in zip(
            PLATFORMS, ("mac/Sources/Daylit/Cli.swift", "windows/Cli.cs"),
            (CORE + "CliArgs.swift", "windows/CliArgs.cs"), ("macFlags", "WindowsFlags")):
        source = read(path)
        help_text = source.split('"""', 2)[1]
        commands = re.findall(r"^ +Daylit(?:\.exe)? ([-/].*?) {2,}", help_text, re.M)
        help_items = set().union(*(usage(command) for command in commands))
        docs = documented[platform]
        # Also compare help to dispatch, so a flag missing in both places still fails.
        args_source = read(args_path)
        registry = re.search(r"\bstatic (?:let|readonly)[^\n]*\b(?i:" + flags_name + r")\b[^\n]+", args_source)[0]
        parsed = set(re.findall(FLAG, registry))
        if platform == "macOS":
            for command, file in (("display", "DisplayOffCommand"), ("screen", "VirtualScreen"), ("usb", "UsbSwitch")):
                parser = read(f"{CORE}{file}.swift").split("public static func parse(_ args:", 1)[1]
                cases = re.findall(r'^\s*case "([^"]+)"', parser.split("\n    }", 1)[0], re.M)
                parsed.update(word if word.startswith("--") else f"--{command} {word}" for word in cases)
            tv = re.search(r"enum Command:[^{]+\{\s*case ([a-z, ]+)", read(CORE + "TV.swift"))
            parsed.update(f"--tv {word.strip()}" for word in tv[1].split(","))
        else:
            parsed.update(f"--display {word}" for word in re.findall(r'args\[1\]\.Equals\("(\w+)"', args_source))
        for label, items in (("CLI documentation", docs), ("CLI dispatch", parsed)):
            for item in sorted(help_items - items):
                yield f"{platform} help: {item} missing from {label}"
            for item in sorted(items - help_items):
                yield f"{platform} {label}: {item} missing from help"

    all_commands = set.union(*documented.values())
    for doc in ("docs/setup.md", "AGENTS.md", "CONTRIBUTING.md"):
        markdown = read(doc)
        for flag in sorted(set(re.findall(FLAG, markdown)) - all_commands - OTHER_FLAGS):
            yield f"{doc}: {flag} is missing from the Daylit CLI table"
        # A Windows command must use flags available on Windows. Posix-style
        # examples also use Daylit as a generic command name for both apps.
        for command in re.findall(r'\bDaylit\.exe"? +(--[a-z][^`#\n]*)', markdown):
            for flag in sorted(set(re.findall(FLAG, command)) - documented["Windows"]):
                yield f"{doc}: {flag} is unavailable on Windows"


def check(read):
    example = set(paths(json.loads(read("config.example.json"))))
    case = json.loads(read("tests/parity/config-keys.json"))["cases"][0]["in"]
    probe = set(paths(case["config"]))
    mac_only = {p for p in probe if p.split(".")[0] in case["macOnly"]}
    yield from config_doc_errors(example, probe, read("docs/setup.md") + "\n" + read("AGENTS.md"))
    windows_only = {p for p in probe if any(p == w or p.startswith(w + ".") for w in case["windowsOnly"])}
    for platform in PLATFORMS:
        expected = probe - (windows_only if platform == "macOS" else mac_only)
        actual = loader_paths(read, platform)
        for path in sorted(expected - actual):
            yield f"{platform} config loader: missing {path}"
        for path in sorted(actual - expected):
            yield f"{platform} config loader: {path} has no probe or has an outdated platform exception"
    yield from cli_errors(read)


class ContractTests(unittest.TestCase):
    def test_paths_include_all_array_entries(self):
        self.assertEqual(set(paths({"monitors": [{"day": 10}, {"night": 20}]})),
                         {"monitors", "monitors.day", "monitors.night"})

    def test_keys_are_checked_by_path(self):
        errors = list(config_doc_errors({"wrong.day"}, {"monitors.day", "tuning.theme.room"},
                                       "`day` `theme.room` `monitors.room` `typo`"))
        self.assertEqual(errors, ["config.example.json: wrong.day has no loader probe",
                                  "config documentation: monitors.room has no loader probe",
                                  "config documentation: typo has no loader probe"])

    def test_help_options_and_subcommands(self):
        self.assertEqual(usage(r"--screen add <size> [--force] \| remove <id>"),
                         {"--screen", "--force", "--screen add", "--screen remove"})
        self.assertEqual(usage("--help | -h | /?"), {"--help", "-h", "/?"})

    def test_removed_loader_field_and_help_flag_fail_the_check(self):
        def altered(path):
            source = (ROOT / path).read_text(encoding="utf-8")
            if path == "windows/Config.cs":
                return source.replace("public bool? CheckUpdates { get; set; }", "")
            if path == "mac/Sources/Daylit/Cli.swift":
                return source.replace("Daylit --version ", "Daylit --other ")
            return source

        errors = list(check(altered))
        self.assertIn("Windows config loader: missing checkUpdates", errors)
        self.assertIn("macOS CLI documentation: --version missing from help", errors)
        self.assertIn("macOS help: --other missing from CLI documentation", errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="run checker tests before checking the repository")
    args = parser.parse_args()
    if args.self_test:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(ContractTests)
        if not unittest.TextTestRunner().run(suite).wasSuccessful():
            return 1
    errors = list(check(lambda path: (ROOT / path).read_text(encoding="utf-8")))
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Documentation contracts passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
