#!/usr/bin/env python3
"""Prints the share of lines that each corpus reaches, for every source file with a parser. Usage: coverage.py <llvm-cov summary>..."""
import json
import re
import sys
from pathlib import Path

PARSERS = re.compile(
    r"SwiftOfficeCore/(Archive|XML|Crypto)/|Core/LegacyTextCodec|Render/Font/|Render/Text/|Render/Model/.*(Decoder|Codec|Parsers|Inspection|Reader)"
    r"|Reader|Import|Legacy|/ODF|OpenDocument|XMLDSig|XMLCanon|PackageInspector|Sanitizer|Parser|Scanner|DelimitedText|XLSX/Formula/|OMML"
)

lines = {}
totals = {}
names = [Path(path).stem for path in sys.argv[1:]]
for name, path in zip(names, sys.argv[1:]):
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
