#!/usr/bin/env python3
"""Generate a small, deterministic boundary corpus for the shared native tests."""

import argparse
import json
import sys
from pathlib import Path

OUTPUT = Path(__file__).resolve().parents[1] / "tests/parity/numeric-inputs.json"

# JSON literals stay as text until they reach the production config decoder.
EXTREMES = ("1e308", "1e30", "-1e308", '"NaN"', '"Infinity"', '"-Infinity"')
NUMBERS = (1e308, 1e30, -1e308, -3, 17.5, "NaN", "Infinity", "-Infinity")


def case(name, fn, inputs, output):
    return {"name": name, "fn": fn, "in": inputs, "out": output}


def config_cases():
    # Each template makes just one field vary in an otherwise valid configuration.
    # Each row gives two ordinary samples and whether the field clamps any finite value.
    fields = [
        ("location.latitude", '{"location":{"latitude":@,"longitude":0}}', "-17.5", "91", False),
        ("location.longitude", '{"location":{"latitude":0,"longitude":@}}', "-17.5", "-181", False),
        ("sleepScreens.delay", '{"sleepScreens":{"delay":@}}', "17.5", "-3", True),
    ]
    for key in ("day", "blindDown", "night", "nightLights", "contrast", "dimBelow",
                "warmth", "colorPreset", "colorPresetDark"):
        whole = key.startswith("colorPreset")
        template = '{"monitors":[{"match":"Test","' + key + '":@}]}'
        fields.append((f"monitors.{key}", template, "17" if whole else "17.5",
                       "17.5" if whole else "-3", key == "contrast"))
    fields += [
        ("monitors.inputs.value", '{"monitors":[{"match":"Test","inputs":[{"value":@}]}]}', "17", "17.5", False),
        ("monitors.switchTo", '{"monitors":[{"match":"Test","inputs":[{"value":17}],"switchTo":@}]}', "17", "17.5", False),
    ]
    # The fractional samples also respect the ordering constraints between tuning keys.
    for group, samples in {
        "brightness": {"sunNight": -3.5, "sunDay": 12.5, "lightsBoost": 5.5,
                       "lightsBoostSunBelow": -3.5, "cloudyDaylight": 35.5},
        "theme": {"lightSunAbove": 3.5, "darkSunBelow": 1.5, "lightBlindAbove": 55.5,
                  "darkBlindBelow": 35.5, "whiteLightsAbove": 78.5, "whiteLightsBelow": 66.5,
                  "whiteSaturationMax": 35.5, "warmSaturationMin": 45.5},
        "timing": {"pollSeconds": 30.5, "batteryPollSeconds": 120.5, "idleSeconds": 300.5,
                   "haFallbackSeconds": 60.5, "manualKeepHours": 12.5},
    }.items():
        for key, sample in samples.items():
            path = f"tuning.{group}.{key}"
            template = '{"tuning":{"' + group + '":{"' + key + '":@}}}'
            fields.append((path, template, str(sample), "-20", False))

    for path, template, valid, boundary, clamps in fields:
        for literal in (*EXTREMES, valid, boundary):
            accepted = literal == valid or clamps and not literal.startswith('"')
            yield case(f"{path} = {literal}", "config", {"text": template.replace("@", literal)}, accepted)
    for text in ('{"monitors":{}}', '{"location":{"latitude":0}}',
                 '{"sleepScreens":{"delay":1e309}}', '{"sleepScreens":{"delay":-1e309}}',
                 '{"monitors":[{"match":"Test","contrast":1e309}]}',
                 '{"monitors":[{"match":"Test","contrast":-1e309}]}',
                 '{"tuning":{"brightness":{"sunDay":1e309}}}'):
        yield case(text, "config", {"text": text}, False)


def rule_cases():
    # Outcomes align with NUMBERS. Reuse the same native entry points as the hand-written cases.
    for file, fn, key, extra, expected in (
        ("levels", "clampLevel", "v", {}, (100, 100, 0, 0, 17.5, 0, 100, 0)),
        ("levels", "target", "elev", {"levels": [70, 40, 20], "pos": 100, "lights": False},
         (70, 70, 20, 20, 70, 20, 70, 20)),
        ("levels", "target", "pos", {"levels": [70, 40, 20], "elev": 15, "lights": False},
         (70, 70, 40, 40, 45, 40, 70, 40)),
        ("ha-numbers", "bound", "v", {"kind": "elevation"}, (90, 90, -90, -3, 17.5, -10, 90, -90)),
        ("ha-numbers", "bound", "v", {"kind": "position"}, (100, 100, -1, -1, 17.5, -1, 100, -1)),
        ("ha-numbers", "bound", "v", {"kind": "reading"}, (-1, -1, -1, -1, 17.5, -1, -1, -1)),
        ("ha-numbers", "bound", "v", {"kind": "brightness"}, (255, 255, 0, 0, 17.5, 0, 255, 0)),
        ("ha-numbers", "bound", "v", {"kind": "saturation"}, (100, 100, 0, 0, 17.5, 0, 100, 0)),
        ("ha-numbers", "bound", "v", {"kind": "age"}, (1e11, 1e11, -1, -1, 17.5, -1, 1e11, -1)),
        ("sleep-screens", "delay", "configured", {}, (60, 60, 0, 0, 18, 5, 5, 5)),
        ("dim-below", "effective", "v", {}, (90, 90, 0, 0, 17.5, 0, 0, 0)),
        ("warmth", "effective", "v", {}, (100, 100, 0, 0, 17.5, 0, 0, 0)),
        ("suggest", "roundToStep", "v", {"step": {"min": 0, "max": 100, "step": 1}},
         (100, 100, 0, 0, 18, None, None, None)),
        ("numeric-inputs", "wholeInput", "v", {}, (None, None, None, -3, None, None, None, None)),
        ("numeric-inputs", "contrast", "v", {}, (100, 100, 0, 0, 18, None, None, None)),
    ):
        assert len(NUMBERS) == len(expected)
        for value, outcome in zip(NUMBERS, expected):
            inputs = {**extra, key: value}
            label = extra.get("kind", fn)
            yield case(f"{label} {key} = {value}", f"{file}/{fn}", inputs, outcome)
    for step in ({"min": 0, "max": 100, "step": 1e-310},
                 {"min": -1e308, "max": 100, "step": 0.1}):
        yield case(f"step index overflows for {step}", "suggest/roundToStep", {"v": 50, "step": step}, None)
    for attributes in ('{"min":0,"max":100,"step":1e309}', '{"min":-1e309,"max":100,"step":1}',
                       '{"min":0,"max":1e309,"step":1}'):
        yield case(f"overflowing helper attributes {attributes}", "suggest/numberStep",
                   {"json": '{"attributes":' + attributes + "}"}, None)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="fail if the committed corpus needs regeneration")
    args = parser.parse_args()
    rows = (json.dumps(row, allow_nan=False) for row in (*config_cases(), *rule_cases()))
    contents = ('{\n  "about": "Generated by scripts/generate-numeric-cases.py.",\n  "cases": [\n    '
                + ",\n    ".join(rows) + "\n  ]\n}\n")
    if not args.check:
        OUTPUT.write_text(contents, encoding="utf-8")
    elif not OUTPUT.exists() or OUTPUT.read_text(encoding="utf-8") != contents:
        print(f"{OUTPUT.name} is stale. Run python3 -I scripts/generate-numeric-cases.py.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
