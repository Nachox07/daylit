"""Check that the built snapshot CLI rejects missing and empty baseline directories."""

import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


def test_missing_or_empty_baseline_fails(executable):
    with TemporaryDirectory(prefix="daylit-snapshot-test-") as scratch:
        root = Path(scratch)
        current = root / "current"
        current.mkdir()
        empty = root / "empty"
        empty.mkdir()
        for baseline in (root / "missing", empty):
            result = subprocess.run(
                [executable, "--compare-snapshots", str(baseline), str(current)],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=30,
            )
            if result.returncode != 1 or "No baselines in" not in result.stdout:
                raise SystemExit(
                    f"{baseline.name} baseline: expected a baseline error and exit 1, "
                    f"got exit {result.returncode}\n{result.stdout}"
                )
            print(f"{baseline.name} baseline: comparison failed as expected")


if __name__ == "__main__":
    test_missing_or_empty_baseline_fails(str(Path(sys.argv[1]).resolve(strict=True)))
