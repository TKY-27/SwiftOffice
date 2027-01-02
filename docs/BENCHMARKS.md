# Benchmarks

## Current comparison

`Scripts/compare-libraries.py` runs each tool in a fresh process, including startup. It reports the minimum CPU time (user plus system) and the peak resident set size **from that same run**, in decimal MB. The default is three runs. Use `--json` for machine-readable results. Results depend on hardware, library versions and concurrent workloads.

The CLI loads the workbook. The Python comparisons use openpyxl’s read-only and write-only modes and XlsxWriter’s `constant_memory=True`. The CLI benchmark does not measure Swift’s streaming reader or writer.

Before printing results the script compares spreadsheet text including the sheet name, tabs and row breaks, checks written values row by row and compares extracted Word and PowerPoint text. It also compares the text after placeholder replacement. It does not measure visual fidelity or retention of formatting.

Run the comparison on macOS or Linux in a Python environment with the listed packages.

```bash
swift build -c release --product swiftoffice
python3 -m pip install openpyxl xlsxwriter python-docx python-pptx
python3 Scripts/compare-libraries.py .build/release/swiftoffice --runs 5
```

## Historical results

These figures predate the current method. The old script combined the fastest CPU time and highest peak memory across five runs, which could come from different processes. It used XlsxWriter’s default mode, skipped spreadsheet read parity and removed whitespace from text comparisons. The Word fixture also did not exercise the intended double-brace replacement. No timings from the revised script are published here.

| Task | Tool | CPU time | Peak memory |
|---|---|---:|---:|
| Read 500,000 cells | SwiftOffice | 1.11 s | 143 MB |
| | openpyxl (read-only) | 4.66 s | 54 MB |
| Write 500,000 cells from CSV | SwiftOffice | 1.10 s | 151 MB |
| | openpyxl (write-only) | 2.54 s | 46 MB |
| | XlsxWriter | 1.87 s | 104 MB |
| Extract text from 5,000 paragraphs | SwiftOffice | 0.08 s | 46 MB |
| | python-docx | 0.35 s | 49 MB |
| Replace 5,000 placeholders in Word | SwiftOffice | 0.12 s | 55 MB |
| | python-docx | 0.33 s | 51 MB |
| Extract text from 300 slides | SwiftOffice | 0.07 s | 16 MB |
| | python-pptx | 0.18 s | 47 MB |

Measured on 24 December 2026 on an Apple silicon Mac with macOS 27.2 and Swift 6.4.4, with openpyxl 3.1.5, XlsxWriter 3.3.7, python-docx 1.2.0 and python-pptx 1.0.2. Other programs were running at the same time.

## Built-in benchmark

`swiftoffice bench` times three fixed tasks. Use it to compare two versions of SwiftOffice on the same machine:

```bash
.build/release/swiftoffice bench --iterations 5 --json
```

| Name | Task |
|---|---|
| `xlsx_recalc_10k_dag` | Recalculate 2,751 formulas comprising 2,500 multiplications, one `SUM(C1:Z20000)` and 250 exact-match `VLOOKUP`s |
| `docx_template_replace_20keys` | Replace 20 placeholders in a Word document and save it |
| `pptx_10slides_svg_and_pdf` | Lay out ten slides, render the first slide as SVG and export all ten slides as PDF |

These tasks are small. They do not show how SwiftOffice behaves with large files.
