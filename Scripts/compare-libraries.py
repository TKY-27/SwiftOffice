#!/usr/bin/env python3
"""Compare the swiftoffice CLI with openpyxl, XlsxWriter, python-docx and python-pptx on the same files.

Usage: compare-libraries.py <swiftoffice-cli> [--runs N] [--json]
Needs: pip install openpyxl xlsxwriter python-docx python-pptx

Each task runs in a new process and does the same visible work. The result is the process's CPU time (user + system,
fastest run) and that run's peak RSS, start-up included. CPU time is used because it depends less on what else the machine does
than elapsed time. The input files are generated here, so the numbers can be reproduced. A task's outputs are compared
before reporting timings.
"""
import argparse, json, os, platform, subprocess, sys, tempfile

ROWS, COLUMNS, PARAGRAPHS, SLIDES = 50_000, 10, 5_000, 300

MAKE = f"""
import csv, sys
import docx, openpyxl, pptx
folder = sys.argv[1]
with open(folder + "/data.csv", "w", newline="") as f:
    out = csv.writer(f)
    for r in range({ROWS}):
        out.writerow([r * c + 0.5 if c % 2 else f"Item {{r % 5000}}-{{c}}" for c in range({COLUMNS})])
book = openpyxl.Workbook(write_only=True)
sheet = book.create_sheet("Data")
for row in csv.reader(open(folder + "/data.csv")):
    sheet.append([float(v) if i % 2 else v for i, v in enumerate(row)])
book.save(folder + "/data.xlsx")
document = docx.Document()
for i in range({PARAGRAPHS}):
    p = document.add_paragraph(f"Paragraph {{i}} for " + "{{{{NAME}}}}: ")
    p.add_run("the quick brown fox").bold = True
    p.add_run(" jumps over the lazy dog.")
document.save(folder + "/data.docx")
deck = pptx.Presentation()
for i in range({SLIDES}):
    slide = deck.slides.add_slide(deck.slide_layouts[1])
    slide.shapes.title.text = f"Slide {{i}}"
    slide.placeholders[1].text = "First point\\nSecond point\\nThird point"
deck.save(folder + "/data.pptx")
"""

READ_XLSX = """
import sys, openpyxl
sheet = openpyxl.load_workbook(sys.argv[1], read_only=True).active
print(sheet.title)
for row in sheet.iter_rows(values_only=True):
    sys.stdout.write("\\t".join(str(v) for v in row) + "\\n")
"""
WRITE_OPENPYXL = """
import csv, sys, openpyxl
book = openpyxl.Workbook(write_only=True); sheet = book.create_sheet("Data")
for row in csv.reader(open(sys.argv[1])): sheet.append([float(v) if i % 2 else v for i, v in enumerate(row)])
book.save(sys.argv[2])
"""
WRITE_XLSXWRITER = """
import csv, sys, xlsxwriter
book = xlsxwriter.Workbook(sys.argv[2], {'constant_memory': True}); sheet = book.add_worksheet("Data")
for r, row in enumerate(csv.reader(open(sys.argv[1]))): sheet.write_row(r, 0, [float(v) if i % 2 else v for i, v in enumerate(row)])
book.close()
"""
READ_DOCX = """
import sys, docx
for p in docx.Document(sys.argv[1]).paragraphs: print(p.text)
"""
REPLACE_DOCX = """
import sys, docx
d = docx.Document(sys.argv[1])
for p in d.paragraphs:
    for r in p.runs:
        if "{{NAME}}" in r.text: r.text = r.text.replace("{{NAME}}", "Aiko")
d.save(sys.argv[2])
"""
READ_PPTX = """
import sys, pptx
for index, slide in enumerate(pptx.Presentation(sys.argv[1]).slides):
    if index: print()
    for shape in slide.shapes:
        if shape.has_text_frame: print(shape.text_frame.text)
"""


def measure(command, runs):
    samples = []
    for _ in range(runs):
        with open(os.devnull, "wb") as sink:
            process = subprocess.Popen(command, stdout=sink)
            _, status, usage = os.wait4(process.pid, 0)
            process.returncode = os.waitstatus_to_exitcode(status)
        if process.returncode:
            sys.exit(f"failed: {' '.join(command[:3])}")
        rss = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
        samples.append((usage.ru_utime + usage.ru_stime, rss / 1e6))
    return min(samples, key=lambda sample: sample[0])


def output(command):
    return subprocess.run(command, capture_output=True, text=True, check=True).stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("cli")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--json", action="store_true")
    options = parser.parse_args()
    if options.runs < 1:
        parser.error("--runs must be positive")
    cli, python = os.path.abspath(options.cli), [sys.executable, "-c"]

    with tempfile.TemporaryDirectory() as folder:
        subprocess.run([*python, MAKE, folder], check=True)
        path = lambda name: os.path.join(folder, name)
        tasks = [
            (f"Read {ROWS * COLUMNS:,} cells", {
                "SwiftOffice": [cli, "text", path("data.xlsx")],
                "openpyxl (read-only)": [*python, READ_XLSX, path("data.xlsx")]}),
            (f"Write {ROWS * COLUMNS:,} cells from CSV", {
                "SwiftOffice": [cli, "convert", path("data.csv"), "-o", path("a.xlsx")],
                "openpyxl (write-only)": [*python, WRITE_OPENPYXL, path("data.csv"), path("b.xlsx")],
                "XlsxWriter (constant memory)": [*python, WRITE_XLSXWRITER, path("data.csv"), path("c.xlsx")]}),
            (f"Extract text from {PARAGRAPHS:,} paragraphs", {
                "SwiftOffice": [cli, "text", path("data.docx")],
                "python-docx": [*python, READ_DOCX, path("data.docx")]}),
            (f"Replace {PARAGRAPHS:,} placeholders in Word", {
                "SwiftOffice": [cli, "replace", path("data.docx"), "-o", path("a.docx"), "--set", "{{NAME}}=Aiko"],
                "python-docx": [*python, REPLACE_DOCX, path("data.docx"), path("b.docx")]}),
            (f"Extract text from {SLIDES} slides", {
                "SwiftOffice": [cli, "text", path("data.pptx")],
                "python-pptx": [*python, READ_PPTX, path("data.pptx")]}),
        ]
        results = [(name, {tool: measure(command, options.runs) for tool, command in tools.items()}) for name, tools in tasks]

        # The outputs must agree before the times mean anything.
        for tools in (tasks[0][1], tasks[2][1], tasks[4][1]):
            if len({output(command) for command in tools.values()}) != 1:
                sys.exit(f"outputs differ: {list(tools)}")
        expected = output([*python, READ_DOCX, path("data.docx")]).replace("{{NAME}}", "Aiko")
        if expected.count("Aiko") != PARAGRAPHS or any(
            output([*python, READ_DOCX, path(name)]) != expected for name in ("a.docx", "b.docx")
        ):
            sys.exit("placeholder replacement differs from expected text")
        import openpyxl
        rows = [[list(r) for r in openpyxl.load_workbook(path(n), read_only=True).worksheets[0].iter_rows(values_only=True)]
                for n in ("a.xlsx", "b.xlsx", "c.xlsx")]
        if not rows[0] == rows[1] == rows[2]:
            sys.exit("written workbooks differ")

    if options.json:
        print(json.dumps({"platform": platform.platform(), "python": platform.python_version(), "runs": options.runs,
                          "metrics": ["min_cpu_seconds", "same_run_peak_rss_mb"], "results": results}, indent=2))
        return
    print("| Task | Tool | Min CPU time | Peak RSS of that run |\n|---|---|---:|---:|")
    for name, tools in results:
        for tool, (cpu, memory) in tools.items():
            print(f"| {name} | {tool} | {cpu:.2f} s | {memory:.0f} MB |")
            name = ""


if __name__ == "__main__":
    main()
