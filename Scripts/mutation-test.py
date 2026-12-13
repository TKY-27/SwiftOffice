#!/usr/bin/env python3
"""Single-Line Semantic AST/Operator Mutation Testing Harness for SwiftOffice."""
import argparse, json, re, signal, subprocess, sys
from pathlib import Path

MUTATIONS = [
    ("CORE-01-CRC32-POLY", "SwiftOfficeCore", "SwiftOfficeTests", [
        (r"0xEDB8_?8320\b", "0xEDB88321"), (r"0x04C1_?1DB7\b", "0x04C11DB6")]),
    ("CORE-02-ZIP-BOUNDS", "SwiftOfficeCore", "SwiftOfficeTests", [
        (r">\s*(data|bytes)\.count\b", r">= \1.count"), (r"<=\s*(data|bytes)\.count\b", r"< \1.count")]),
    ("CORE-03-CRYPTO-TAG", "SwiftOfficeCore", "SwiftOfficeTests", [
        (r"(diff\s*\|=\s*)[^\n]+", r"\g<1>1"),
        (r"\b(hmac|mac|tag|verifier\w*|computed\w*)\s*==\s*", r"\1 != "),
        (r"\b(hmac|mac|tag|verifier\w*|computed\w*)\s*!=\s*", r"\1 == ")]),
    ("XLSX-01-FORMULA-PREC", "SwiftXLSX", "SwiftXLSXTests", [
        (r'(case\s+"\*",\s*"/":\s*return\s+)[1-9]\d*', r"\g<1>0"),
        (r'("\*"\s*:\s*)[2-9]\b', r"\g<1>0"),
        (r"(\*\s*rhs\b)", "+ rhs")]),
    ("XLSX-02-LEAP-1900", "SwiftXLSX", "SwiftXLSXTests", [
        (r"(>=|>)\s*(59|60)\b", r"\1 365"), (r"\b25569\b", "25570")]),
    ("XLSX-03-DBNUM2-MAP", "SwiftXLSX", "SwiftXLSXTests", [
        (r'"壹"', '"玖"'), (r'"壱"', '"九"'), (r"(?i)dbnum2", "DBNum9")]),
    ("DOCX-01-RUN-FORMAT", "SwiftDOCX", "SwiftDOCXTests", [
        (r"<w:b\b", "<w:i"), (r'"w:b"', '"w:i"')]),
    ("DOCX-02-TWIPS-TABLE", "SwiftDOCX", "SwiftDOCXTests", [
        (r"\b1440\b", "720"), (r"<w:tbl\b", "<w:tc"), (r'"w:tbl"', '"w:tc"')]),
    ("PPTX-01-EMU-SCALE", "SwiftPPTX", "SwiftPPTXTests", [
        (r"\b12_?700\b", "1270"), (r"\b914_?400\b", "91440")]),
    ("PPTX-02-SLIDE-SHAPE", "SwiftPPTX", "SwiftPPTXTests", [
        (r"(\*\s*)100\b", r"\g<1>10"), (r"<p:sp\b", "<p:grpSp"), (r"<a:t>", "<a:t/>")]),
]
COMPILE_ERR_RE = re.compile(r"\.swift:\d+:\d+:\s+error:")

def locate_site(repo: Path, module: str, patterns: list[tuple[str, str]]):
    files = sorted((repo / "Sources" / module).rglob("*.swift"))
    for pat, repl in patterns:
        rx = re.compile(pat)
        for f in files:
            lines = f.read_text(encoding="utf-8").splitlines(keepends=True)
            for idx, line in enumerate(lines):
                if line.lstrip().startswith("//"): continue
                mutated, cnt = rx.subn(repl, line, count=1)
                if cnt == 1 and mutated != line:
                    return f, idx, line, mutated, lines
    return None

def write_atomic_restore(path: Path, raw: bytes) -> None:
    prev = signal.signal(signal.SIGINT, signal.SIG_IGN)
    try: path.write_bytes(raw)
    finally: signal.signal(signal.SIGINT, prev)

def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=".")
    ap.add_argument("--filter", default=None)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()
    repo = Path(args.repo).resolve()
    results, killed = [], 0
    for mid, mod, default_suite, pats in MUTATIONS:
        suite = args.filter or default_suite
        site = locate_site(repo, mod, pats)
        if site is None:
            results.append({"id": mid, "module": mod, "status": "UNMATCHED"})
            continue
        fpath, idx, orig_line, mut_line, lines = site
        orig_bytes = fpath.read_bytes()
        mutated_lines = list(lines); mutated_lines[idx] = mut_line
        try:
            fpath.write_bytes("".join(mutated_lines).encode("utf-8"))
            proc = subprocess.run(["swift", "test", "--package-path", str(repo), "--filter", suite], capture_output=True, text=True, timeout=300)
            out = (proc.stdout or "") + "\n" + (proc.stderr or "")
            if proc.returncode != 0 and not COMPILE_ERR_RE.search(out):
                status = "KILLED"; killed += 1
            elif proc.returncode != 0:
                status = "COMPILE_ERROR"
            else:
                status = "SURVIVED"
        finally:
            write_atomic_restore(fpath, orig_bytes)
        results.append({"id": mid, "file": f"{fpath.relative_to(repo)}:{idx + 1}", "status": status,
                        "diff": f"{orig_line.strip()} -> {mut_line.strip()}"})
        if not args.json:
            print(f"[{status}] {mid} ({fpath.relative_to(repo)}:{idx + 1})")
    total = len(results)
    score = round((100.0 * killed / total), 2) if total else 0.0
    summary = {"total": total, "killed": killed, "survived": total - killed, "mutation_score_pct": score, "results": results}
    print(json.dumps(summary, indent=2) if args.json else f"killed={killed}/{total} mutation_score_pct={score}%")
    return 0 if (total == len(MUTATIONS) and killed == total) else 1

if __name__ == "__main__":
    sys.exit(main())
