#!/usr/bin/env python3
"""Report parser coverage from llvm-cov JSON files, or replay with --replay BINARY FUZZ_HOME."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

PARSERS = re.compile(
    r"SwiftOfficeCore/(Archive|XML|Crypto)/|Core/LegacyTextCodec|Render/Font/|Render/Text/|Render/Model/.*(Decoder|Codec|Parsers|Inspection|Reader)"
    r"|Reader|Import|Legacy|/ODF|OpenDocument|XMLDSig|XMLCanon|PackageInspector|Sanitizer|Parser|Scanner|DelimitedText|XLSX/Formula/|OMML"
    r"|SwiftXLSX/(StreamingSpreadsheet|PivotTableXMLCodec)\.swift$"
)


def replay(binary, home):
    corpora = sorted(p for p in (home / "corpora").glob("*") if p.is_dir())
    missing = set(json.loads(os.environ.get("EXPECTED_CORPORA", "[]"))) - {p.name for p in corpora}
    if missing:
        sys.exit("Missing corpus directories: " + ", ".join(sorted(missing)))
    if not corpora:
        sys.exit("No corpora to replay")
    reports = []
    failed = False
    print("| Corpus | Inputs replayed / total | Successful batches | Skipped (timeout) | Failed or missing profile | Total batches |")
    print("|---|---:|---:|---:|---:|---:|")
    for folder in corpora:
        inputs = sorted(p for p in folder.rglob("*") if p.is_file())
        batches = [inputs[i:i + 50] for i in range(0, len(inputs), 50)]
        with tempfile.TemporaryDirectory(dir=home) as tmp:
            def run(index):
                profile = Path(tmp) / f"{index}.profraw"
                env = dict(os.environ, FUZZ_TARGET=folder.name.split("-")[0], LLVM_PROFILE_FILE=str(profile))
                try:
                    result = subprocess.run([binary, *batches[index]], env=env, timeout=300, stdout=subprocess.DEVNULL)
                except subprocess.TimeoutExpired:
                    return "timeout"
                if result.returncode or not profile.exists() or not profile.stat().st_size:
                    return "failed"
                return profile

            with ThreadPoolExecutor(max_workers=os.cpu_count() or 1) as pool:
                outcomes = list(pool.map(run, range(len(batches))))
            profiles = [p for p in outcomes if isinstance(p, Path)]
            count = sum(len(batch) for batch, p in zip(batches, outcomes) if isinstance(p, Path))
            print(f"| {folder.name} | {count} / {len(inputs)} | {len(profiles)} | {outcomes.count('timeout')} | "
                  f"{outcomes.count('failed')} | {len(batches)} |", flush=True)
            failed |= not profiles or count != len(inputs)
            if not profiles:
                continue
            merged = home / "profiles" / (folder.name + ".profdata")
            merged.parent.mkdir(exist_ok=True)
            subprocess.run(["llvm-profdata", "merge", "-sparse", *profiles, "-o", merged], check=True)
            report = merged.with_suffix(".json")
            with report.open("w") as output:
                subprocess.run(["llvm-cov", "export", "-summary-only", binary, "-instr-profile", merged], stdout=output, check=True)
            reports.append(report)
    print()
    return reports, failed


paths, incomplete = sys.argv[1:], False
if paths and paths[0] == "--replay":
    paths, incomplete = replay(paths[1], Path(paths[2]))
if not paths:
    sys.exit("No successful coverage replays")
lines = {}
totals = {}
names = [Path(path).stem for path in paths]
for name, path in zip(names, paths):
    for file in json.loads(Path(path).read_text())["data"][0]["files"]:
        source = file["filename"].split("/Sources/", 1)[-1]
        if "/Fuzz/" in file["filename"] or not source.startswith("Swift"):
            continue
        count, covered = file["summary"]["lines"]["count"], file["summary"]["lines"]["covered"]
        for key in [source] if PARSERS.search(source) else []:
            lines.setdefault(key, {})[name] = (covered, count)
        total = totals.setdefault(name, [0, 0])
        total[0] += covered
        total[1] += count

print("| Source file | Lines | " + " | ".join(names) + " |")
print("|---" * (len(names) + 2) + "|")
print("| **All of the library** | " + str(max(total[1] for total in totals.values())) + " | "
      + " | ".join(f"{100 * totals[name][0] / totals[name][1]:.0f}%" for name in names) + " |")
for source, found in sorted(lines.items()):
    row = [f"{100 * found[name][0] / max(1, found[name][1]):.0f}%" if name in found and found[name][0] else "" for name in names]
    print(f"| {source} | {max(count for _, count in found.values())} | " + " | ".join(row) + " |")

if incomplete:
    sys.exit("Incomplete coverage replay")
