#!/usr/bin/env python3
"""Semantic AST/Operator Mutation Testing Harness for SwiftOffice (all 7 modules, AC-3.3)."""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

# (id, module, relative_file, test_filter_or_C99_ABI, regex_pattern, replacement)
MUTATIONS: list[tuple[str, str, str, str, str, str]] = [
    # 1. SwiftOfficeCore (5)
    ("CORE-01-CRC32-POLY", "SwiftOfficeCore", "Sources/SwiftOfficeCore/Archive/PureDeflateCodec.swift",
     "SwiftOfficeTests", r"0xEDB8_8320\b", "0xEDB8_8321"),
    ("CORE-02-ZIP-SIZE-LIMIT", "SwiftOfficeCore", "Sources/SwiftOfficeCore/Archive/ZIPArchive.swift",
     "SwiftOfficeTests", r"if data\.count > limits\.maxArchiveSize \{", "if data.count < 0 {"),
    ("CORE-03-CRYPTO-MAC-EQ", "SwiftOfficeCore", "Sources/SwiftOfficeCore/Crypto/OfficeCryptoPrimitives.swift",
     "SwiftOfficeTests", r"accumulator \|= lhs\[idx\] \^ rhs\[idx\]", "accumulator |= 1"),
    ("CORE-04-AC-LEFTMOST-GREEDY", "SwiftOfficeCore", "Sources/SwiftOfficeCore/TemplateReplacementPlan.swift",
     "SwiftOfficeTests", r"cursor \+= Int\(info\.byteLength\)", "cursor += 1"),
    ("CORE-05-CFB-UTF16-UPCASE", "SwiftOfficeCore", "Sources/SwiftOfficeCore/Archive/CFBContainer.swift",
     "SwiftOfficeTests", r"return unit - 0x0020", "return unit"),

    # 2. SwiftOfficeRender (5)
    ("RENDER-01-EMU-PER-POINT", "SwiftOfficeRender", "Sources/SwiftOfficeRender/Core/Units.swift",
     "SwiftOfficeTests", r"emusPerPoint: Int64 = 12_700", "emusPerPoint: Int64 = 1_270"),
    ("RENDER-02-EMU-PER-INCH", "SwiftOfficeRender", "Sources/SwiftOfficeRender/Core/Units.swift",
     "SwiftOfficeTests", r"emusPerInch: Int64 = 914_400", "emusPerInch: Int64 = 91_440"),
    ("RENDER-03-CANVAS-FILL-RECT", "SwiftOfficeRender", "Sources/SwiftOfficeRender/Drawing/SoftwareCanvas.swift",
     "SwiftOfficeTests", r"fillPath\(path, color: color, rule: \.nonZero\)", "return"),
    ("RENDER-04-PDF-EMPTY-GUARD", "SwiftOfficeRender", "Sources/SwiftOfficeRender/Drawing/PDFDrawing.swift",
     "SwiftOfficeTests", r"guard !pages\.isEmpty else \{", "guard pages.isEmpty else {"),
    ("RENDER-05-PNG-SIGNATURE", "SwiftOfficeRender", "Sources/SwiftOfficeRender/Model/PNGCodec.swift",
     "SwiftOfficeTests", r"0x89, 0x50, 0x4E, 0x47", "0x00, 0x50, 0x4E, 0x47"),

    # 3. SwiftDOCX (5)
    ("DOCX-01-RUN-BOLD-TAG", "SwiftDOCX", "Sources/SwiftDOCX/WordWriterInlines.swift",
     "SwiftDOCXTests", r'XMLElement\("w:b"\)', 'XMLElement("w:i")'),
    ("DOCX-02-PAGE-BREAK-TYPE", "SwiftDOCX", "Sources/SwiftDOCX/WordWriterInlines.swift",
     "SwiftDOCXTests", r'\("w:type", "page"\)', '("w:type", "column")'),
    ("DOCX-03-TABLE-GRID-TAG", "SwiftDOCX", "Sources/SwiftDOCX/WordWriterDrawingsAndTables.swift",
     "SwiftDOCXTests", r'XMLElement\("w:tblGrid"', 'XMLElement("w:tc"'),
    ("DOCX-04-HTML-TABLE-EXPORT", "SwiftDOCX", "Sources/SwiftDOCX/WordHTML.swift",
     "SwiftDOCXTests", r'"<table\\\(clsAttr\)', r'"<div\\(clsAttr)'),
    ("DOCX-05-TEMPLATE-REPLACE", "SwiftDOCX", "Sources/SwiftDOCX/WordTemplate.swift",
     "SwiftDOCXTests", r"return patchTree\(&root\)", "return 0"),

    # 4. SwiftXLSX (5)
    ("XLSX-01-MUL-OP-TOKEN", "SwiftXLSX", "Sources/SwiftXLSX/Formula/FormulaParser.swift",
     "SwiftXLSXTests", r'"\*": \.star,', '"*": .plus,'),
    ("XLSX-02-EPOCH-1900-SERIAL", "SwiftXLSX", "Sources/SwiftXLSX/Formula/FormulaFixedIncomeFunctions.swift",
     "SwiftXLSXTests", r"unixDays = serial - 25569", "unixDays = serial - 25570"),
    ("XLSX-03-COUPON-360-PERIOD", "SwiftXLSX", "Sources/SwiftXLSX/Formula/FormulaFixedIncomeFunctions.swift",
     "SwiftXLSXTests", r"daysInPeriod = 360\.0 / Double\(frequency\)", "daysInPeriod = 365.0 / Double(frequency)"),
    ("XLSX-04-XLOOKUP-DISPATCH", "SwiftXLSX", "Sources/SwiftXLSX/Formula/FormulaLookupFunctions.swift",
     "SwiftXLSXTests", r'case "XLOOKUP": return try evalXLookup\(arguments: arguments, context: context\)',
     'case "XLOOKUP": throw .na'),
    ("XLSX-05-NUMFMT-PERCENT", "SwiftXLSX", "Sources/SwiftXLSX/SpreadsheetFormatNumericSpecs.swift",
     "SwiftXLSXTests", r'case "%": items\.append\(\.percent\); i \+= 1', 'case "%": i += 1'),

    # 5. SwiftPPTX (5)
    ("PPTX-01-DEFAULT-SLIDE-SIZE", "SwiftPPTX", "Sources/SwiftPPTX/Model/Presentation.swift",
     "SwiftPPTXTests", r"slideSize: SlideSize = \.widescreen16x9,", "slideSize: SlideSize = .standard4x3,"),
    ("PPTX-02-SHAPE-TREE-TAG", "SwiftPPTX", "Sources/SwiftPPTX/Serialization/PackageSlideWriter.swift",
     "SwiftPPTXTests", r'XMLElement\("p:spTree"', 'XMLElement("p:grpSp"'),
    ("PPTX-03-SHAPE-ELEMENT-TAG", "SwiftPPTX", "Sources/SwiftPPTX/Serialization/PackageElementWriter.swift",
     "SwiftPPTXTests", r'return SwiftOfficeCore\.XMLElement\("p:sp"', 'return SwiftOfficeCore.XMLElement("p:pic"'),
    ("PPTX-04-TEMPLATE-ENGINE", "SwiftPPTX", "Sources/SwiftPPTX/Serialization/TemplateEngine.swift",
     "SwiftPPTXTests", r"total \+= slides\[idx\]\.applyReplacementEngine\(engine\)", "total += 0"),
    ("PPTX-05-THEME-SCALE-WIDTH", "SwiftPPTX", "Sources/SwiftPPTX/Serialization/ThemeAndMasterSerializer.swift",
     "SwiftPPTXTests", r"widescreenWidthEmu: Double = 12_192_000\.0", "widescreenWidthEmu: Double = 1_219_200.0"),

    # 6. SwiftOffice (5)
    ("OFFICE-01-ODF-MIMETYPE-PAYLOAD", "SwiftOffice", "Sources/SwiftOffice/ODFWriterCore.swift",
     "SwiftOfficeTests", r"let mimePayload = Data\(mimeType\.utf8\)",
     'let mimePayload = Data("application/octet-stream".utf8)'),
    ("OFFICE-02-CDR-CLEANROOM-FLAG", "SwiftOffice", "Sources/SwiftOffice/DocumentSanitizer.swift",
     "SwiftOfficeTests", r"report\.performedCleanRoomRebuild = true", "report.performedCleanRoomRebuild = false"),
    ("OFFICE-03-MYERS-BACKTRACK-DIR", "SwiftOffice", "Sources/SwiftOffice/MyersLCS.swift",
     "SwiftOfficeTests", r"vPrev\[idx - 1\] < vPrev\[idx \+ 1\]", "vPrev[idx - 1] > vPrev[idx + 1]"),
    ("OFFICE-04-XMLDSIG-RSA-VERIFY", "SwiftOffice", "Sources/SwiftOffice/XMLDSigCrypto.swift",
     "SwiftOfficeTests", r"return OfficeCryptoPrimitives\.constantTimeEqual\(em, expected\)",
     "return !OfficeCryptoPrimitives.constantTimeEqual(em, expected)"),
    ("OFFICE-05-BIFF8-BOF-MAGIC", "SwiftOffice", "Sources/SwiftOffice/LegacyBIFF8Importer.swift",
     "SwiftOfficeTests", r"guard firstRec == 0x0809 \|\| firstRec == 0x0409 \|\| firstRec == 0x0209 else \{",
     "guard firstRec == 0xFFFF else {"),

    # 7. SwiftOfficeC (5 — compiled via SwiftOfficeC dynamic product & verified via C99 ABI test_c_api)
    ("CABI-01-NULL-PTR-GUARD", "SwiftOfficeC", "Sources/SwiftOfficeC/SwiftOfficeCCore.swift",
     "C99_ABI", r"if len == 0 \{", "if len == 0 || bytes == nil {"),
    ("CABI-02-MAX-SIZE-GUARD", "SwiftOfficeC", "Sources/SwiftOfficeC/SwiftOfficeCCore.swift",
     "C99_ABI", r"guard intLen <= maxBytes else \{", "guard intLen >= 0 else {"),
    ("CABI-03-DOC-FORMAT-XLSX", "SwiftOfficeC", "Sources/SwiftOfficeC/SwiftOfficeC.swift",
     "C99_ABI", r'case \.xlsx: return staticCString\("xlsx"\)', 'case .xlsx: return staticCString("docx")'),
    ("CABI-04-SINGLE-PAGE-NEG-IDX", "SwiftOfficeC", "Sources/SwiftOfficeC/SwiftOfficeCCore.swift",
     "C99_ABI", r"guard pageIndex >= 0 else \{", "guard pageIndex >= -999 else {"),
    ("CABI-05-ENCRYPTED-STATUS-CODE", "SwiftOfficeC", "Sources/SwiftOfficeC/SwiftOfficeCCore.swift",
     "C99_ABI", r"return StatusCode\.encryptedFailure", "return StatusCode.statusOK"),
]

COMPILE_ERR_RE = re.compile(r"\.swift:\d+:\d+:\s+error:")


def locate_site(repo: Path, rel_file: str, pat: str, repl: str, used_sites: set[tuple[str, int]]):
    fpath = repo / rel_file
    if not fpath.exists():
        return None
    rx = re.compile(pat)
    lines = fpath.read_text(encoding="utf-8").splitlines(keepends=True)
    for idx, line in enumerate(lines):
        if line.lstrip().startswith("//") or (rel_file, idx) in used_sites:
            continue
        mutated, cnt = rx.subn(repl, line, count=1)
        if cnt == 1 and mutated != line:
            used_sites.add((rel_file, idx))
            return fpath, idx, line, mutated, lines
    return None


def write_atomic_restore(path: Path, raw: bytes) -> None:
    prev_int = signal.signal(signal.SIGINT, signal.SIG_IGN)
    prev_term = signal.signal(signal.SIGTERM, signal.SIG_IGN)
    try:
        path.write_bytes(raw)
    finally:
        signal.signal(signal.SIGINT, prev_int)
        signal.signal(signal.SIGTERM, prev_term)


def run_bounded(cmd: list[str], timeout_sec: int, env: dict[str, str] | None = None) -> tuple[int, str, bool]:
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
        start_new_session=True,
    )
    try:
        out, err = proc.communicate(timeout=timeout_sec)
        return proc.returncode, (out or "") + "\n" + (err or ""), False
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            proc.kill()
        proc.communicate()
        return -1, "TIMEOUT_EXPIRED", True


def prepare_c_harness(repo: Path, work_dir: Path) -> tuple[Path, dict[str, str]]:
    subprocess.run(["swift", "build", "--package-path", str(repo), "--product", "SwiftOfficeC"],
                   check=True, capture_output=True, text=True)
    bin_dir = Path(subprocess.check_output(
        ["swift", "build", "--package-path", str(repo), "--show-bin-path"], text=True
    ).strip())
    cc = shutil.which("cc") or shutil.which("gcc") or "cc"
    exe = work_dir / "test_c_api"
    subprocess.run([
        cc, "-std=c99", "-Wall", "-Wextra", "-Werror", "-pedantic",
        f"-I{repo / 'Sources/SwiftOfficeC/include'}",
        str(repo / "Bindings/C/tests/test_c_api.c"),
        f"-L{bin_dir}", "-lSwiftOfficeC", f"-Wl,-rpath,{bin_dir}",
        "-o", str(exe),
    ], check=True, capture_output=True, text=True)
    env = dict(os.environ)
    if platform.system() == "Linux":
        env["LD_LIBRARY_PATH"] = f"{bin_dir}:{env.get('LD_LIBRARY_PATH', '')}"
    return exe, env


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=".")
    ap.add_argument("--filter", default=None)
    ap.add_argument("--only", default=None, help="Regex matching mutation IDs to run")
    ap.add_argument("--timeout", type=int, default=60)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    repo = Path(args.repo).resolve()
    only_rx = re.compile(args.only) if args.only else None
    selected = [m for m in MUTATIONS if not only_rx or only_rx.search(m[0])]

    used_sites: set[tuple[str, int]] = set()
    results = []
    killed = survived = unmatched = compile_errors = 0

    with tempfile.TemporaryDirectory() as td:
        c_exe: Path | None = None
        c_env: dict[str, str] = {}
        if not args.dry_run and any(m[3] == "C99_ABI" for m in selected):
            c_exe, c_env = prepare_c_harness(repo, Path(td))

        for mid, mod, rel_file, default_suite, pat, repl in selected:
            site = locate_site(repo, rel_file, pat, repl, used_sites)
            if site is None:
                unmatched += 1
                results.append({"id": mid, "module": mod, "status": "UNMATCHED"})
                if not args.json:
                    print(f"[UNMATCHED] {mid} ({rel_file})", flush=True)
                continue

            fpath, idx, orig_line, mut_line, lines = site
            loc = f"{fpath.relative_to(repo)}:{idx + 1}"
            if args.dry_run:
                results.append({"id": mid, "module": mod, "file": loc, "status": "MATCHED",
                                "diff": f"{orig_line.strip()} -> {mut_line.strip()}"})
                if not args.json:
                    print(f"[MATCHED] {mid} ({loc}): {orig_line.strip()} -> {mut_line.strip()}", flush=True)
                continue

            orig_bytes = fpath.read_bytes()
            mutated_lines = list(lines)
            mutated_lines[idx] = mut_line
            reason = ""
            try:
                fpath.write_bytes("".join(mutated_lines).encode("utf-8"))
                if default_suite == "C99_ABI" and not args.filter:
                    rc_b, out_b, to_b = run_bounded(
                        ["swift", "build", "--package-path", str(repo), "--product", "SwiftOfficeC"],
                        args.timeout,
                    )
                    if to_b:
                        status, reason = "KILLED", "BUILD_TIMEOUT"
                        killed += 1
                    elif rc_b != 0:
                        status, reason = "COMPILE_ERROR", "BUILD_FAILED"
                        compile_errors += 1
                    else:
                        assert c_exe is not None
                        rc_t, _, to_t = run_bounded([str(c_exe)], min(args.timeout, 60), env=c_env)
                        if to_t:
                            status, reason = "KILLED", "TIMEOUT"
                            killed += 1
                        elif rc_t != 0:
                            status = "KILLED"
                            killed += 1
                        else:
                            status = "SURVIVED"
                            survived += 1
                else:
                    suite = args.filter or default_suite
                    rc, out, timed_out = run_bounded(
                        ["swift", "test", "--parallel", "--package-path", str(repo), "--filter", suite],
                        args.timeout,
                    )
                    if timed_out:
                        status, reason = "KILLED", "TIMEOUT"
                        killed += 1
                    elif rc != 0 and not COMPILE_ERR_RE.search(out):
                        status = "KILLED"
                        killed += 1
                    elif rc != 0:
                        status = "COMPILE_ERROR"
                        compile_errors += 1
                    else:
                        status = "SURVIVED"
                        survived += 1
            finally:
                write_atomic_restore(fpath, orig_bytes)

            entry = {"id": mid, "module": mod, "file": loc, "status": status,
                     "diff": f"{orig_line.strip()} -> {mut_line.strip()}"}
            if reason:
                entry["reason"] = reason
            results.append(entry)
            if not args.json:
                tag = f"{status}:{reason}" if reason else status
                print(f"[{tag}] {mid} ({loc})", flush=True)

    total = len(results)
    if args.dry_run:
        ok = (total == len(selected) and unmatched == 0)
        print(f"dry_run_matched={total - unmatched}/{total} unmatched={unmatched}")
        return 0 if ok else 1

    modules_covered = sorted({r["module"] for r in results if r.get("status") == "KILLED"})
    score = round((100.0 * killed / total), 2) if total else 0.0
    summary = {
        "total": total,
        "killed": killed,
        "survived": survived,
        "unmatched": unmatched,
        "compile_errors": compile_errors,
        "modules_covered": modules_covered,
        "mutation_score_pct": score,
        "results": results,
    }
    if args.json:
        print(json.dumps(summary, indent=2))
    else:
        print(
            f"killed={killed}/{total} survived={survived} unmatched={unmatched} "
            f"compile_errors={compile_errors} modules={len(modules_covered)} mutation_score_pct={score}%"
        )
    return 0 if (total == len(selected) and killed == total and unmatched == 0 and compile_errors == 0 and survived == 0) else 1


if __name__ == "__main__":
    sys.exit(main())
