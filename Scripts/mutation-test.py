#!/usr/bin/env python3
"""Sample Swift expression mutations. Compile the alternatives together, activate one per test process."""

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import random
import re
import shutil
import signal
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ARCHIVE = "ArchiveConformanceTests|ArchiveAndXMLTests|MarkupAndCompoundFileTests|zip64ForcedRoundTrip|cfbSiblingDistinctness|cfbContainerRejects|xmlWriterRejects|WriterContractTests|compoundStreamModel"
REFERENCES = "SheetReferenceTests|TableReferenceTests|ReferenceContractTests"
DATES = "completeFixedIncome|maturityAndOddCoupon|FinancialDate|FormulaOracleTests|dateSystemsAndLeap|macintosh1904|1900LeapYear|CalendarContractTests"
# Restrict numeric substitutions to the serializer or calculation being measured.
TARGETS = {
    "SwiftOfficeCore/Archive/ZIPArchiveWriter.swift": (ARCHIVE, "private static func dosTimestamp"),
    "SwiftOfficeCore/Archive/CFBContainerWriter.swift": (ARCHIVE, None),
    "SwiftOfficeCore/XML/XMLWriter.swift": (ARCHIVE, "private static func classifyASCIIName"),
    "SwiftXLSX/SheetReferences.swift": (REFERENCES, None),
    "SwiftXLSX/TableReferences.swift": (REFERENCES, None),
    "SwiftXLSX/Formula/FormulaFixedIncomeFunctions.swift": (DATES, "static func quasiPeriodFraction"),
    "SwiftDOCX/WordWriterInlines.swift": ("WordSaveFidelityTests|authoredDocumentRoundTrips|writesWellFormedOPCPackage|multiParagraphAndMultiRun|"
        "footnotesEndnotesComments|dropDownAndDate|rubySerializes|numberedListContinues|combinedExternalAndAnchor|"
        "all19OMML|WordInlineContractTests", None),
    "SwiftOffice/MediaMetadataScrubber.swift": ("NonInterferenceSanitizerTests|SanitizerEvasionTests", None),
    "SwiftOffice/ODFEncryption.swift": ("ODFEncryptionTests", None),
    "SwiftOffice/OPCSignatureWriter.swift": ("OPCSignatureWriterTests|SignatureCoverageTests", None),
    "SwiftOfficeCore/Archive/StrictMarkup.swift": ("StrictOOXMLConformanceTests|WordStrictTests|conformanceCycle", None),
    "SwiftXLSX/DelimitedTextCodec.swift": ("DelimitedText|TextFileOptionsTests|csvProperty", "// MARK: - Deterministic UTC"),
    "SwiftOfficeRender/Drawing/PDFAMetadata.swift": ("PDFAAndTaggedPDFTests|PDFConformanceRuleTests", None),
}
OPS = {"==": "!=", "!=": "==", ">": ">=", "<": "<=", ">=": ">", "<=": "<",
       "+": "-", "-": "+", "*": "/", "/": "*", "&&": "||", "||": "&&"}


def alternatives(path, line):
    if path.startswith("SwiftDOCX"):
        for match in re.finditer(r'XMLElement\(("[\w:]+")', line):
            yield "tag", match.start(1), match.end(1), '"w:missing"'
        return
    condition = re.match(r'\s*(?:} else )?(if|guard) ([^,{}]+where: \{[^{}]*\}\)|[^,{}]+?) (?:else )?\{', line)
    if condition and not re.search(r'\b(let|var|case|try)\b', condition[2]):
        expr = condition[2]
        if condition[1] == "guard":
            yield "guard", *condition.span(2), "true"
        else:
            yield "boolean", *condition.span(2), f"!({expr})"
        for op in re.finditer(r' (==|!=|<=?|>=?|&&|\|\|) ', expr):
            yield "operator", *condition.span(2), expr[:op.start(1)] + OPS[op[1]] + expr[op.end(1):]
    if path.endswith("References.swift"):
        return
    if path.endswith("Functions.swift"):
        expr = re.fullmatch(r'\s*(?:let \w+ = |return |\w+ = )([\w .()+*/%?-]+)', line)
        if expr and expr[1].count("(") == expr[1].count(")"):
            for op in re.finditer(r' ([-+*/]) ', expr[1]):
                yield "arithmetic", *expr.span(1), expr[1][:op.start(1)] + OPS[op[1]] + expr[1][op.end(1):]
        if line.lstrip().startswith(("case ", "for ", "while ", "func ")) or '"' in line:
            return
    elif not re.search(r'\b(?:writeUInt\d+LE|appendUInt\d+LE|out.append|data\[|data.append|let \w+Bytes: \[UInt8\])', line):
        return
    for number in re.finditer(r'(?<![.$\w])(0x[\da-fA-F_]+|\d[\d_]*(?:\.\d+)?)(?![.\w])', line):
        value = float(number[0]) if "." in number[0] else int(number[0], 0)
        yield "constant", *number.span(), str(value + 1 if value < 255 else value - 1)


def sample(count, seed):
    rng = random.Random(seed)
    sites = []
    for path, (_, end) in TARGETS.items():
        source = (ROOT / "Sources" / path).read_text()
        if end and end not in source:
            raise ValueError(f"Missing section boundary in {path}: {end}")
        section = source.partition(end)[0] if end else source
        for i, raw in enumerate(section.splitlines()):
            line = raw.split("//", 1)[0].rstrip()
            choices = list(alternatives(path, line))
            if choices:
                kind, start, stop, replacement = rng.choice(choices)
                sites.append(dict(path=path, line=i + 1, start=start, stop=stop, kind=kind,
                                  original=line[start:stop], replacement=replacement))
    if count < 1 or count > len(sites):
        raise ValueError(f"Sample size must be between 1 and {len(sites)}")
    return [dict(id=i, **site) for i, site in enumerate(rng.sample(sites, count), 1)]


def instrument(repo, sites):
    for path in {site["path"] for site in sites}:
        file = repo / "Sources" / path
        lines = file.read_text().splitlines(keepends=True)
        for site in sites:
            if site["path"] != path:
                continue
            i, start, stop = site["line"] - 1, site["start"], site["stop"]
            before, after = site["original"], site["replacement"]
            assert lines[i][start:stop] == before
            switch = f'(mutationID == {site["id"]} ? ({after}) : ({before}))'
            lines[i] = lines[i][:start] + switch + lines[i][stop:]
        file.write_text(''.join(lines) + '\nprivate let mutationID = Int(ProcessInfo.processInfo.environment["SO_MUTANT"] ?? "")\n')


def run_tests(repo, suite, mid, timeout):
    command = ["swift", "test", "--skip-build", "-j", "4", "--filter", suite]
    proc = subprocess.Popen(command, cwd=repo, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            env={**os.environ, "SO_MUTANT": str(mid), "SWIFT_BACKTRACE": "enable=no"},
                            start_new_session=True, text=True, errors="replace")
    try:
        log = proc.communicate(timeout=timeout)[0]
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.communicate()
        return "TIMEOUT", ""
    return classify(proc.returncode, log)


def classify(code, log):
    if code == 0 and re.search(r"Test run with [1-9]\d* tests? .*passed", log):
        return "SURVIVED", ""
    if code and "Test run started" in log:
        for line in log.splitlines():
            if re.search(r"recorded an issue|Fatal error", line):
                return "KILLED", line[:300]
            crash = re.search(r"unexpected signal(?: code)? (4|5|6|7|10|11)\b", line)
            if crash:
                return "KILLED", crash[0]
    return "ERROR", log[-600:]


def main():
    # A missing filter match or a tool failure must never improve the score.
    assert classify(0, "Test run with 0 tests passed")[0] == "ERROR"
    assert classify(1, "Test run started.\nerror: cannot launch process")[0] == "ERROR"
    assert classify(1, "Test run started.\nTest X recorded an issue")[0] == "KILLED"
    assert classify(0, "Test run with 1 test passed")[0] == "SURVIVED"
    expression = "xs.contains(where: { $0.isEmpty })"
    assert next(alternatives("StrictMarkup.swift", f"if {expression} {{"))[-1] == f"!({expression})"
    assert not list(alternatives("MediaMetadataScrubber.swift", "data.append($0 + $1)"))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--count", type=int, default=300)
    parser.add_argument("--seed", type=int, default=20261224)
    parser.add_argument("--shard", default="1/1", help="one-based shard, e.g. 2/6")
    parser.add_argument("--only", help="comma-separated sample IDs to reproduce")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--output", type=Path, help="JSON lines, including the edit and failure evidence")
    args = parser.parse_args()
    part, total = map(int, args.shard.split("/"))
    if not 1 <= part <= total:
        parser.error("invalid shard")
    sites = sample(args.count, args.seed)[part - 1::total]
    if args.only:
        ids = set(map(int, args.only.split(",")))
        sites = [s for s in sites if s["id"] in ids]
        if len(sites) != len(ids):
            parser.error("unknown ID in this shard")
    if not sites:
        parser.error("empty sample")
    if args.dry_run:
        for site in sites:
            print(json.dumps(site))
        return
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        shutil.copy(ROOT / "Package.swift", repo)
        for directory in ("Sources", "Tests"):
            shutil.copytree(ROOT / directory, repo / directory)
        instrument(repo, sites)
        measure(repo, sites, args.timeout, args.output)


def measure(repo, sites, timeout, output):
    subprocess.run(["swift", "build", "-j", "4", "--build-tests"], cwd=repo, check=True)
    suites = {TARGETS[s["path"]][0] for s in sites}
    for suite in sorted(suites):
        result, log = run_tests(repo, suite, 0, timeout)
        if result != "SURVIVED":
            raise SystemExit(f"Baseline failed for {suite}: {result} {log}")
    counts = Counter()
    with (output or Path(os.devnull)).open("w") as stream:
        for site in sites:
            status, detail = run_tests(repo, TARGETS[site["path"]][0], site["id"], timeout)
            print(json.dumps(dict(**site, status=status, detail=detail)), file=stream, flush=True)
            counts[status] += 1
            print(site["id"], status, site["path"], site["line"], detail[:100], flush=True)
    scored = counts["KILLED"] + counts["SURVIVED"]
    print(f'Killed {counts["KILLED"]}/{scored} {dict(counts)}')
    if counts["ERROR"] or counts["TIMEOUT"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
