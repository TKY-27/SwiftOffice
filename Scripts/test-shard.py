#!/usr/bin/env python3
"""Run one deterministic shard of `swift test --skip-build`.

Usage: test-shard.py <shard-index-1-based> <shard-count> [-- extra swift test args]

Discovers every test via `swift test --skip-build list`, groups tests by `Module.Type`
(and individual top-level `Module.func()` tests), balances groups across shards by test count
(largest first), and runs the selected shard. Every discovered test is assigned to exactly one shard.
"""
from __future__ import annotations

import collections
import re
import subprocess
import sys


def main() -> None:
    if len(sys.argv) < 3:
        sys.exit("Usage: test-shard.py <shard-index-1-based> <shard-count> [extra swift test args...]")
    shard = int(sys.argv[1])
    total_shards = int(sys.argv[2])
    extra = sys.argv[3:]
    if extra and extra[0] == "--":
        extra = extra[1:]
    if not (1 <= shard <= total_shards):
        sys.exit(f"Shard {shard} out of range 1..{total_shards}")

    listing = subprocess.run(
        ["swift", "test", "--skip-build", "list"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=True,
    )
    # Map each grouping key -> (count, regex fragment anchored at ^).
    counts: dict[str, int] = collections.Counter()
    fragments: dict[str, str] = {}
    total_tests = 0
    for raw in listing.stdout.splitlines():
        line = raw.strip()
        if not line:
            continue
        if "/" in line and "." in line.split("/", 1)[0]:
            key = line.split("/", 1)[0] + "/"
            fragments[key] = re.escape(key)
            counts[key] += 1
            total_tests += 1
        elif "." in line and line.endswith(")"):
            key = line
            fragments[key] = re.escape(line) + "$"
            counts[key] += 1
            total_tests += 1
    if total_tests == 0:
        sys.exit("No tests discovered by `swift test --skip-build list`.")

    # Longest-processing-time-first greedy bin packing with deterministic tie-breaking.
    # Heavy integration suites get explicit weights so slow single-test suites don't pile into shard 1.
    heavy_weights = {
        "SwiftOfficeTests.OfficeSamplesTests/": 420,
        "SwiftOfficeTests.MetamorphicAndPropertyTests/": 260,
        "SwiftOfficeTests.CLIIntegrationTests/": 220,
        "SwiftOfficeTests.NonInterferenceSanitizerTests/": 180,
        "SwiftPPTXTests.SlideEditPropertyTests/": 180,
        "SwiftOfficeTests.RenderingFidelityTests/": 150,
    }
    buckets: list[list[str]] = [[] for _ in range(total_shards)]
    loads = [0] * total_shards
    weighted = [
        (max(heavy_weights.get(key, 0), count * (2 if key.startswith("SwiftOfficeTests.") else 1)), key)
        for key, count in counts.items()
    ]
    for weight, key in sorted(weighted, key=lambda item: (-item[0], item[1])):
        target = min(range(total_shards), key=lambda idx: (loads[idx], idx))
        buckets[target].append(key)
        loads[target] += weight

    selected = sorted(buckets[shard - 1])
    selected_tests = sum(counts[k] for k in selected)
    print(
        f"Shard {shard}/{total_shards}: {len(selected)}/{len(counts)} groups, "
        f"{selected_tests}/{total_tests} tests",
        flush=True,
    )
    if not selected:
        return

    pattern = "^(" + "|".join(fragments[k] for k in selected) + ")"
    command = ["swift", "test", "--skip-build", "--parallel", "--filter", pattern, *extra]
    sys.exit(subprocess.run(command, check=False).returncode)


if __name__ == "__main__":
    main()
