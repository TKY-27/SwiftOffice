# SwiftOffice

English | [日本語](README.ja.md)

Read, edit, calculate, convert and render Word, Excel and PowerPoint files in pure Swift. SwiftOffice has no package dependencies, needs no installed Office suite, and runs on Apple platforms, Linux, Windows and WebAssembly. It also comes as a command-line tool and as C, Python and Node.js libraries.

![A slide with three figures, a column chart and a table, rendered by SwiftOffice](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![A report with text that flows around a column chart, and a table](docs/images/report.png) | ![A budget with formulas, a color scale and a bar chart of its cells](docs/images/budget.png) |

SwiftOffice created these documents and rendered them to PNG. The programs are one file each: [the slide](Examples/Sources/QuickStart/QuickStart.swift), [the report and the budget](Examples/Sources/Gallery/Gallery.swift).

## What it does

- **Edits existing files.** Replace text, change cells or merge decks in place. Content you do not touch is kept, including parts SwiftOffice does not model. See [what a save preserves](docs/COMPATIBILITY.md#what-a-save-preserves).
- **Calculates workbooks.** It evaluates more than 450 Excel functions, including dynamic arrays, `LAMBDA`, `XLOOKUP` and the bond functions.
- **Renders without Office.** Documents export to PDF, SVG, PNG, JPEG, HTML and Markdown.
- **Converts formats.** It reads `.doc`, `.xls`, `.ppt`, `.xlsb`, OpenDocument and CSV files and writes OOXML, OpenDocument and CSV.
- **Treats files as untrusted.** Every parser has size, depth and memory limits. Macros never run, and no external link is ever fetched.
- **Handles protected files.** It opens and creates password-encrypted documents, checks digital signatures, and removes metadata, macros and external links.

## Install

SwiftOffice needs Swift 6.0 or later. It supports macOS 14, iOS 17, tvOS 17, watchOS 10, visionOS 1, Linux, Windows and WASI. On Linux, install the zlib headers first (`apt-get install zlib1g-dev`). There is no tagged release of the current code yet, so depend on the `main` branch:

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", branch: "main")
]
```

Add `SwiftOffice` to your target for every format, or only `SwiftDOCX`, `SwiftXLSX` or `SwiftPPTX`.

## Use it from Swift

Fill in a template and export it:

```swift
import SwiftOffice

var document = try OfficeDocument(contentsOf: template)
print(document.placeholders())
document.replaceText(["{{CAMPUS}}": "North"])
try document.write(to: output.appendingPathComponent("report-north.pptx"))
try document.export(.pdf).write(to: output.appendingPathComponent("report-north.pdf"))
```

Build a workbook and calculate it:

```swift
var sheet = Worksheet(name: "Budget", rows: [
    [Cell("Item", style: CellStyle(isBold: true)), "Quantity", "Price", "Total"],
    ["Desks", 12, 340.0],
    ["Chairs", 24, 95.5],
    ["Lamps", 12, 28.0]
])
for row in 2...4 {
    sheet["D\(row)"] = Cell(formula: "B\(row)*C\(row)")
}
sheet["D5"] = Cell(formula: "SUM(D2:D4)")
sheet.autoFitColumns()

var workbook = Workbook(sheets: [sheet])
workbook.recalculate()
```

Read a large workbook one row at a time:

```swift
let reader = try StreamingXLSXReader(url: url)
for try await row in try reader.rows(ofSheetAt: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

The [API guide](docs/SwiftOffice.md) covers encryption, sanitizing, comparing and validating documents. The [Examples](Examples) folder contains runnable programs.

## Use it from the command line

```bash
swift build -c release --product swiftoffice

swiftoffice convert report.docx -o report.pdf
swiftoffice text slides.pptx --markdown
swiftoffice recalc budget.xlsx -o budget.xlsx
swiftoffice placeholders letter.docx
swiftoffice replace letter.docx -o out.docx --set "{{NAME}}=Aiko"
swiftoffice export slides.pptx -o slide.png
swiftoffice diff old.xlsx new.xlsx
```

Run `swiftoffice --help` for all commands and `swiftoffice <command> --help` for the options of one. Use `-` to read from standard input or write to standard output.

## Use it from C, Python or Node.js

A release has an archive with the command-line tool and the C library, a Python wheel and an npm package for these systems. You do not need to install Swift.

| System | Processor | Also needed |
|---|---|---|
| macOS 14 or later | arm64, x86-64 | |
| Linux with glibc 2.35 or later, such as Ubuntu 22.04 | arm64, x86-64 | zlib, libgcc and libstdc++ |
| Windows, checked on Windows Server 2022 | x86-64 | [Microsoft Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

For other systems, or from a checkout, build the library with `swift build -c release --product SwiftOfficeC` and set `SWIFTOFFICE_LIB_PATH` to its path.

| Language | Package | Notes |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | Opaque handles, status codes and per-thread error messages |
| Python | [`Bindings/Python`](Bindings/Python) | Typed `Document` with a `with` block and standard-library `ctypes` |
| Node.js | [`Bindings/Node`](Bindings/Node) | Native `Document` with `using` or `close()` and TypeScript declarations |

## Formats

| | Read | Write |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| Rendered | | PDF, SVG, PNG, JPEG, HTML, Markdown, plain text |

Macro-enabled files open only when you allow them. [Compatibility](docs/COMPATIBILITY.md) lists the limits for each format and platform.

## Know before you use it

- Page layout is close to Word and PowerPoint but not identical. Line and page breaks can differ, most often when a font is missing.
- Importing `.doc` recovers text, tables, headers, footers, notes and formatting applied directly to text. Importing `.ppt` recovers slide text, tables and most pictures. Styles, slide design and the pictures of `.doc` files are not recovered.
- Saving loads the whole sheet into memory. Reading with `StreamingXLSXReader` does not.
- Saved files have not been systematically opened in Microsoft Office. They were checked with LibreOffice, the official schemas and other libraries.
- The tests run on macOS, Linux (Intel), Windows and WebAssembly with every change, and in an iOS simulator after every merge. For iOS, tvOS, watchOS and visionOS devices the libraries are only compiled. No test has run on a device.
- On WebAssembly the library reads and writes `Data`, not files, and needs [1 MB of stack](docs/COMPATIBILITY.md#platforms).
- No independent party has audited the cryptography or the sanitizer. See the [security notes](docs/SECURITY.md).

## Learn more

[Architecture](docs/ARCHITECTURE.md) · [Compatibility](docs/COMPATIBILITY.md) · [Rendering](docs/Rendering.md) · [Security](docs/SECURITY.md) · [Standards](docs/CONFORMANCE.md) · [Benchmarks](docs/BENCHMARKS.md) · [Changelog](CHANGELOG.md)

Bug reports and pull requests are welcome in English or Japanese. Start with the [contributing guide](.github/CONTRIBUTING.md), and report security problems [privately](SECURITY.md).

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
