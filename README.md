# SwiftOffice

[![CI](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml/badge.svg)](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/TKY-27/SwiftOffice)](https://github.com/TKY-27/SwiftOffice/releases/latest)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%20%7C%20iOS%20%7C%20Linux%20%7C%20Windows%20%7C%20WASI-blue.svg)](docs/COMPATIBILITY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

English | [日本語](README.ja.md)

Read, edit, calculate, convert and render Word, Excel and PowerPoint files in pure Swift. SwiftOffice has no external SwiftPM dependencies, needs no installed Office suite, and runs on Apple platforms, Linux, Windows and WebAssembly. It also comes as a command-line tool and as C, Python and Node.js libraries.

![A slide with three figures, a column chart and a table, rendered by SwiftOffice](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![A report with text that flows around a column chart, and a table](docs/images/report.png) | ![A budget with formulas, a color scale and a bar chart of its cells](docs/images/budget.png) |

SwiftOffice created these documents and rendered them to PNG. The programs are one file each: [the slide](Examples/Sources/QuickStart/QuickStart.swift), [the report and the budget](Examples/Sources/Gallery/Gallery.swift).

## What it does

- **Edits existing files.** Replace text, change cells or merge decks in place. SwiftOffice preserves untouched parts wherever possible. Structural edits and conversions can rewrite or drop content. See [what a save preserves](docs/COMPATIBILITY.md#what-a-save-preserves).
- **Calculates workbooks.** It evaluates more than 450 Excel functions, including dynamic arrays, `LAMBDA`, `XLOOKUP` and the bond functions.
- **Renders without Office.** Documents export to PDF, SVG, PNG, JPEG, HTML and Markdown. PDF/A-2 and tagged PDF are available on request.
- **Converts formats.** It reads `.doc`, `.xls`, `.ppt`, `.xlsb`, OpenDocument and CSV files and writes OOXML, OpenDocument and CSV.
- **Treats files as untrusted.** Parser limits bound input sizes, nesting and selected operations. For untrusted uploads, isolate workers and enforce memory and time limits outside SwiftOffice. Macros never run, and no external link is ever fetched.
- **Handles protected files.** It opens and creates password-encrypted Office and OpenDocument files, checks and creates digital signatures in Office files, and removes metadata, macros and external links.

## Install

SwiftOffice needs Swift 6.0 or later. It supports macOS 14, iOS 17, tvOS 17, watchOS 10, visionOS 1, Linux, Windows and WASI. On Linux, install the zlib headers first (`apt-get install zlib1g-dev`). Add the package:

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

Run `swift package update SwiftOffice` to update to the latest compatible release. Add `SwiftOffice` to your target for every format, or only `SwiftDOCX`, `SwiftXLSX` or `SwiftPPTX`.

## Use it from Swift

Run this in a folder containing a `template.pptx` with a `{{CAMPUS}}` placeholder. The presentation and PDF are written beside it.

```swift
import Foundation
import SwiftOffice

let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let template = output.appendingPathComponent("template.pptx")
let inspection = try OfficeDocument.inspect(contentsOf: template)
print(inspection.partCount)
var document = try OfficeDocument(contentsOf: template)
let report = try document.applyTemplate(["{{CAMPUS}}": "North"])
print(report.replacements, report.unresolvedTokens)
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

Write flat `Codable` records and read them back by header. `insertRows` overwrites the destination rectangle. Conversion returns both bytes and warnings.

```swift
struct Item: Codable {
    let name: String
    let quantity: Int
}
var stock = Worksheet(name: "Stock")
try stock.insertRows([Item(name: "Desk", quantity: 12)], startingAt: "A1")
let items = try stock.decodeRows(Item.self)
let result = try OfficeDocument(Workbook(sheets: [stock])).conversion(to: .ods)
print(items.count, result.data.count, result.issues)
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

Install on macOS or Linux from the latest [GitHub Release](https://github.com/TKY-27/SwiftOffice/releases/latest) with Homebrew, download a prebuilt archive, or build from source:

```bash
# Homebrew (macOS / Linux)
brew install https://github.com/TKY-27/SwiftOffice/releases/latest/download/swiftoffice.rb

# Or build from source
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

Each [GitHub Release](https://github.com/TKY-27/SwiftOffice/releases/latest) includes an archive with the command-line tool and the C library, a Python wheel and an npm package for these systems. You do not need to install Swift.

| System | Processor | Also needed |
|---|---|---|
| macOS 14 or later | arm64, x86-64 | |
| Linux with glibc 2.35 or later, such as Ubuntu 22.04 | arm64, x86-64 | zlib, libgcc and libstdc++ |
| Windows, checked on Windows Server 2022 | x86-64 | [Microsoft Visual C++ runtime](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

To upgrade, install the wheel or npm tarball from the latest release (`pip install --upgrade ./swiftoffice-*.whl` or `npm install ./swiftoffice-sdk-*.tgz`). For other systems, or from a checkout, build the library with `swift build -c release --product SwiftOfficeC` and set `SWIFTOFFICE_LIB_PATH` to its path.

| Language | Package | Notes |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | Opaque handles, status codes and per-thread error messages |
| Python | [`Bindings/Python`](Bindings/Python) | Typed `Document` with a `with` block and standard-library `ctypes` |
| Node.js | [`Bindings/Node`](Bindings/Node) | Native `Document` with `using` or `close()` and TypeScript declarations |

Download `SHA256SUMS.txt` and the desired asset from the same [release](https://github.com/TKY-27/SwiftOffice/releases/latest) to verify its checksum and GitHub build provenance. For the macOS archive, run:

```bash
asset=swiftoffice-1.0.0-macos-universal.tar.gz
awk -v file="$asset" '$2 == file' SHA256SUMS.txt | shasum -a 256 -c -
gh attestation verify "$asset" --repo TKY-27/SwiftOffice
```

## Formats

| | Read | Write |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| Rendered | | PDF, SVG, PNG, JPEG, HTML, Markdown, plain text |

Macro-enabled files open only when you allow them. [Compatibility](docs/COMPATIBILITY.md) lists the limits for each format and platform.

## Sanitizing

`OfficeDocument.sanitize(options:)` — The default `.standard` removes metadata, comments and speaker notes and accepts tracked changes in Word. `.strict` also removes external links and hidden content. Both retain macros. `.maximum` rebuilds the file, dropping macros, signatures and unsupported objects. `.strict` and `.maximum` also clean metadata in JPEG, PNG and SVG pictures; other media keep theirs. See [sanitizing](docs/SECURITY.md#sanitizing).

## Know before you use it

- Page layout is close to Word and PowerPoint but not identical. Line and page breaks can differ, most often when a font is missing.
- Importing `.doc` recovers text, tables, headers, footers, notes and formatting applied directly to text. Importing `.ppt` recovers slide text, tables and most pictures. Styles, slide design and the pictures of `.doc` files are not recovered.
- Saving loads the whole sheet into memory. Reading with `StreamingXLSXReader` does not.
- [Limited Office for Mac 16 checks](docs/CONFORMANCE.md#files-opened-in-office) included scripted opens in Word and Excel and visual samples in PowerPoint. Opening a file does not guarantee visual parity. Office for Windows, web and mobile is untested.
- The tests run on macOS, Linux (Intel), Windows and WebAssembly with every change, and in an iOS simulator after every merge. For iOS, tvOS, watchOS and visionOS devices the libraries are only compiled. No test has run on a device.
- On WebAssembly the library reads and writes `Data`, not files, and needs [1 MB of stack](docs/COMPATIBILITY.md#platforms).
- No independent party has audited the cryptography or the sanitizer. See the [security notes](docs/SECURITY.md).

## Learn more

[Architecture](docs/ARCHITECTURE.md) · [Compatibility](docs/COMPATIBILITY.md) · [Rendering](docs/Rendering.md) · [Security](docs/SECURITY.md) · [Standards](docs/CONFORMANCE.md) · [Benchmarks](docs/BENCHMARKS.md) · [Changelog](CHANGELOG.md)

Bug reports and pull requests are welcome in English or Japanese. Start with the [contributing guide](.github/CONTRIBUTING.md), and report security problems [privately](SECURITY.md).

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
