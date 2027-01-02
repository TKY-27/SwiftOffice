# SwiftOffice

English | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [한국어](README.ko.md)

[![CI](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml/badge.svg)](https://github.com/TKY-27/SwiftOffice/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/TKY-27/SwiftOffice)](https://github.com/TKY-27/SwiftOffice/releases/latest)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-macOS%20%7C%20iOS%20%7C%20Linux%20%7C%20Windows%20%7C%20WASI-blue.svg)](docs/COMPATIBILITY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

Pure-Swift library, CLI, and C99 / Python / Node.js SDK for reading, editing, calculating, converting, and rendering Word, Excel, PowerPoint, OpenDocument, and CSV/TSV files. Zero external SwiftPM dependencies and no Microsoft Office installation required.

![Rendered PowerPoint slide with KPI cards, column chart, and table](docs/images/quickstart.png)

| Word | Excel |
|---|---|
| ![Rendered Word report with wrapped text, column chart, and table](docs/images/report.png) | ![Rendered Excel budget with formulas, color scale, and bar chart](docs/images/budget.png) |

Generated and rendered to PNG by SwiftOffice: [QuickStart.swift](Examples/Sources/QuickStart/QuickStart.swift) · [Gallery.swift](Examples/Sources/Gallery/Gallery.swift).

## Features

- **In-place OOXML editing.** Replace text, update cells, and merge presentations while preserving untouched package parts where possible. Structural edits and format conversions may rewrite or omit unsupported elements; see [Round-Trip Preservation](docs/COMPATIBILITY.md#round-trip-preservation).
- **Excel formula engine.** Evaluates 450+ Excel functions, including dynamic arrays, `LAMBDA`, `LET`, `XLOOKUP`, `TRIMRANGE`, `GETPIVOTDATA`, `FORECAST.ETS*`, and bond/financial functions.
- **Offline rendering.** Exports documents to PDF, SVG, PNG, JPEG, HTML, Markdown, and plain text on every platform, with optional PDF/A-2 (2b/2u/2a) and tagged PDF (PDF/UA-1).
- **Format conversion.** Reads `.docx`, `.xlsx`, `.pptx`, legacy binary formats (`.doc`, `.xls`, `.ppt`, `.xlsb`), OpenDocument (`.odt`, `.ods`, `.odp`), and CSV/TSV; writes OOXML (Transitional and Strict), OpenDocument, and CSV/TSV.
- **Security & bounded parsing.** `SecurityLimits` bounds input size, XML depth, and amplification vectors. Macros never execute and external links are never fetched. For untrusted uploads, isolate workers and enforce process memory and time limits externally.
- **Encryption, signatures, and sanitization.** Reads and writes password-encrypted Office and OpenDocument files, verifies and creates OPC XMLDSig signatures, and strips metadata, comments, hidden content, external links, and macros.

## Installation

Requires **Swift 6.0+**. Supports macOS 14+, iOS 17+, tvOS 17+, watchOS 10+, visionOS 1+, Linux, Windows, and WebAssembly (WASI). On Linux, install zlib development headers first (`apt-get install zlib1g-dev`).

### Swift Package Manager

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

Add `SwiftOffice` to your target for all formats, or import `SwiftDOCX`, `SwiftXLSX`, or `SwiftPPTX` individually. Update to the latest compatible release with `swift package update SwiftOffice`.

### Homebrew & Prebuilt Binaries

```bash
# Homebrew (macOS / Linux)
brew install https://github.com/TKY-27/SwiftOffice/releases/latest/download/swiftoffice.rb

# Build CLI from source
swift build -c release --product swiftoffice
```

Prebuilt CLI archives, C99 shared libraries, Python wheels, and the Node.js package are published on [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest) with no Swift toolchain required at runtime.

## Quick Start

Fill placeholders in `template.pptx` and export the updated deck and PDF:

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

Build and recalculate a workbook:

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

Write flat `Codable` records, decode by header, and convert with diagnostics:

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

Stream rows from a large workbook without loading the entire sheet into memory:

```swift
let reader = try StreamingXLSXReader(url: url)
for try await row in try reader.rows(ofSheetAt: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

See the [API Guide](docs/SwiftOffice.md) for encryption, sanitization, diffing, and validation, and [Examples](Examples) for runnable programs.

## Command Line

```bash
swiftoffice convert report.docx -o report.pdf
swiftoffice text slides.pptx --markdown
swiftoffice recalc budget.xlsx -o budget.xlsx
swiftoffice placeholders letter.docx
swiftoffice replace letter.docx -o out.docx --set "{{NAME}}=Aiko"
swiftoffice export slides.pptx -o slide.png
swiftoffice diff old.xlsx new.xlsx
```

Run `swiftoffice --help` or `swiftoffice <command> --help` for full options. Pass `-` to read from stdin or write to stdout.

## C, Python, and Node.js Bindings

All three bindings share one native `SwiftOfficeC` library distributed in [GitHub Releases](https://github.com/TKY-27/SwiftOffice/releases/latest):

| Platform | Architectures | Runtime Requirements |
|---|---|---|
| macOS 14+ | arm64, x86-64 | None |
| Linux (glibc 2.35+, e.g., Ubuntu 22.04+) | arm64, x86-64 | `zlib`, `libgcc`, `libstdc++` |
| Windows (verified on Windows Server 2022) | x86-64 | [Microsoft Visual C++ Redistributable](https://aka.ms/vs/17/release/vc_redist.x64.exe) |

| Language | Package | Interface |
|---|---|---|
| C99 | [`swiftoffice.h`](Sources/SwiftOfficeC/include/swiftoffice.h) | Opaque handles, status codes, thread-local error messages |
| Python | [`Bindings/Python`](Bindings/Python) | Typed `Document` context manager via stdlib `ctypes` |
| Node.js | [`Bindings/Node`](Bindings/Node) | Synchronous Node-API `Document` with `using` / `close()` and TypeScript declarations |

Upgrade by installing the wheel or tarball from the latest release (`pip install --upgrade ./swiftoffice-*.whl` or `npm install ./swiftoffice-sdk-*.tgz`). On unsupported targets or from a source checkout, run `swift build -c release --product SwiftOfficeC` and set `SWIFTOFFICE_LIB_PATH`.

Verify release downloads against `SHA256SUMS.txt` and GitHub SLSA build provenance:

```bash
asset=swiftoffice-1.0.0-macos-universal.tar.gz
awk -v file="$asset" '$2 == file' SHA256SUMS.txt | shasum -a 256 -c -
gh attestation verify "$asset" --repo TKY-27/SwiftOffice
```

## Supported Formats

| Family | Read | Write |
|---|---|---|
| Word | `.docx` `.docm` `.dotx` `.dotm` `.doc` `.odt` | `.docx` `.docm` `.dotx` `.dotm` `.odt` |
| Excel | `.xlsx` `.xlsm` `.xltx` `.xltm` `.xlsb` `.xls` `.ods` `.csv` `.tsv` | `.xlsx` `.xlsm` `.xltx` `.xltm` `.ods` `.csv` `.tsv` |
| PowerPoint | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.ppt` `.odp` | `.pptx` `.pptm` `.potx` `.potm` `.ppsx` `.ppsm` `.odp` |
| Export only | — | PDF, PDF/A-2, SVG, PNG, JPEG, HTML, Markdown, plain text |

Macro-enabled files require explicit opt-in (`allowMacros: true` / `--allow-macros`). See [Compatibility](docs/COMPATIBILITY.md) for format and platform details.

## Sanitization

`OfficeDocument.sanitize(options:)` supports three profiles:

- **`.standard`** (default): clears metadata, comments, and speaker notes, and accepts Word tracked changes. Retains macros.
- **`.strict`**: adds removal of external links, hidden content, derived caches, and JPEG/PNG/SVG picture metadata. Retains macros.
- **`.maximum`**: rebuilds the package without macros, digital signatures, or unsupported embedded objects, and cleans JPEG/PNG/SVG metadata.

See [Security](docs/SECURITY.md#sanitizing) for profile details and non-JPEG/PNG/SVG media caveats.

## Limitations

- **Layout fidelity:** Page layout approximates Word and PowerPoint but is not pixel-identical. Line and page breaks can shift, particularly when document fonts are missing.
- **Legacy binary import:** `.doc` import recovers text, tables, headers, footers, notes, and direct run formatting (not styles or images). `.ppt` import recovers slide text, tables, and most images (not master/slide styling).
- **Memory model:** Saving a workbook loads the full worksheet into memory; `StreamingXLSXReader` and `StreamingXLSXWriter` avoid full-sheet materialization.
- **Office testing scope:** [Office for Mac 16 checks](docs/CONFORMANCE.md#files-opened-in-office) cover scripted opens in Word, Excel, and PowerPoint plus visual spot-checks; Office for Windows, web, and mobile are untested.
- **Platform testing scope:** Automated tests run on macOS, Linux (x86-64), Windows (x86-64), WebAssembly, and iOS Simulator. iOS, tvOS, watchOS, and visionOS device targets are compile-verified only.
- **WebAssembly:** File I/O is unavailable; read and write `Data` directly and allocate at least [1 MB of stack](docs/COMPATIBILITY.md#platforms).
- **Security audit:** No independent third-party audit has been performed on the cryptography or sanitizer; see [Security](docs/SECURITY.md).

## Documentation

[API Guide](docs/SwiftOffice.md) · [Architecture](docs/ARCHITECTURE.md) · [Compatibility](docs/COMPATIBILITY.md) · [Rendering](docs/Rendering.md) · [Security](docs/SECURITY.md) · [Standards](docs/CONFORMANCE.md) · [Benchmarks](docs/BENCHMARKS.md) · [Verification](docs/Verification.md) · [Changelog](CHANGELOG.md)

## Contributing & License

Issues and pull requests are welcome in English or Japanese. See [CONTRIBUTING.md](.github/CONTRIBUTING.md) and report security vulnerabilities privately via [SECURITY.md](SECURITY.md).

Licensed under the [MIT License](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for bundled notices.
