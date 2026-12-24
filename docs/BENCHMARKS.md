# Benchmarks

SwiftOffice uses less CPU time than the common Python libraries in every task below. On spreadsheets it needs more memory, because it loads the whole workbook while `openpyxl` and `XlsxWriter` stream it.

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

Every task runs in a new process, so the times include starting the program and the Python interpreter. The table shows the fastest of five runs. CPU time is the sum of user and system time. It changes less than elapsed time when the machine is busy.

Read these numbers with care:

- They compare a compiled command-line tool with Python scripts. Libraries for other languages were not measured.
- The script checks that the tools produce the same workbooks and the same text. It does not compare the text printed while reading the 500,000 cells.
- In Swift, `StreamingXLSXReader` and `StreamingXLSXWriter` work row by row. The command-line tool does not use them, and they were not measured here.

To repeat the comparison:

```bash
swift build -c release --product swiftoffice
pip install openpyxl xlsxwriter python-docx python-pptx
python3 Scripts/compare-libraries.py .build/release/swiftoffice --runs 5
```

## Built-in benchmark

`swiftoffice bench` times three fixed tasks. Use it to compare two versions of SwiftOffice on the same machine:

```bash
.build/release/swiftoffice bench --iterations 5 --json
```

| Name | Task |
|---|---|
| `xlsx_recalc_10k_dag` | Build and calculate 10,000 formulas that depend on each other, a whole-column `SUM` and 250 exact `VLOOKUP`s |
| `docx_template_replace_20keys` | Replace 20 placeholders in a Word document and save it |
| `pptx_10slides_svg_and_pdf` | Lay out ten slides and render them as SVG and PDF |

These tasks are small. They do not show how SwiftOffice behaves with large files.
