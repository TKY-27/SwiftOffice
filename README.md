# SwiftOffice

Swift 6 SDK, C99 shared library, Python & Node.js bindings, and CLI for reading, authoring, encrypting, recalculating, sanitizing, diffing, validating, and rendering Office documents without external dependencies.

## Supported Formats

| Family | Read | Write / Convert |
|---|---|---|
| WordprocessingML | `.docx`, `.docm`, `.dotx`, `.dotm` | `.docx`, `.docm`, `.dotx`, `.dotm` |
| SpreadsheetML | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` |
| PresentationML | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` |
| OpenDocument 1.2 / 1.3 | `.odt`, `.ods`, `.odp` | `.odt`, `.ods`, `.odp` |
| Legacy Binary Office | `.doc` (`[MS-DOC]`), `.xls` (`[MS-XLS]` BIFF8), `.ppt` (`[MS-PPT]`), `.xlsb` (`[MS-XLSB]`) | Convert to OOXML / ODF / PDF / CSV / TSV |
| Delimited Text | `.csv` (RFC-4180), `.tsv` | `.csv`, `.tsv` |
| Encrypted OOXML | `[MS-OFFCRYPTO]` Agile v4.4 (AES-256-CBC / SHA-512) & Standard v2.2–4.2 (AES-ECB / SHA-1) | Agile v4.4 (AES-256-CBC / SHA-512) |
| Render & Text Outputs | — | Vector PDF 1.4, SVG, PNG, JPEG, HTML5, Markdown, Plain Text, OMML → LaTeX / MathML |

## Requirements

- Swift 6.0 or later (`Sendable` strict concurrency across all public types)
- Platforms: macOS 14+, iOS 17+, tvOS 17+, watchOS 10+, visionOS 1+, Linux (`x86_64` / `aarch64`), Windows, and `wasm32-unknown-wasi`
- Zero external Swift package dependencies (`FoundationXML` and `FoundationNetworking` are never imported)

## Quick Start (Swift)

Add `SwiftOffice` to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

Open, edit, recalculate, sanitize, encrypt, and render any supported document:

```swift
import SwiftOffice

var doc = try OfficeDocument(contentsOf: inputURL, password: "Secret!2026")
doc.replaceText(["{{CLIENT}}": "Akashi Corp.", "{{QUARTER}}": "Q4"])
doc.recalculate()
_ = doc.sanitize(options: .government)

let pdf = try doc.export(.pdf)
let png = try doc.pages().page(at: 0).softwarePNGData(scale: 2.0)
let encrypted = try doc.data(password: "NextSecret!2026")
```

For multi-hundred-megabyte workbooks, stream rows in O(1) row memory via `StreamingXLSXReader` and `StreamingXLSXWriter`:

```swift
import SwiftXLSX

let reader = try StreamingXLSXReader(url: largeWorkbookURL)
try reader.forEachRow(inSheet: 0) { row in
    print(row.rowIndex, row.value(atColumn: 1))
    return true
}
```

## Multi-Language Bindings (C99, Python, Node.js)

Build the C99 shared library (`libSwiftOfficeC.dylib` / `libSwiftOfficeC.so` / `SwiftOfficeC.dll`) with `swift build -c release --product SwiftOfficeC`:

- **C99 Header**: `Sources/SwiftOfficeC/include/swiftoffice.h`
- **Python (`ctypes`, zero dependencies)**: `PYTHONPATH=Bindings/Python python3 -m unittest discover -s Bindings/Python/tests`
- **Node.js / TypeScript (ESM + `.d.ts`, zero dependencies)**: `node --test Bindings/Node/test/swiftoffice.test.mjs`

## CLI (`swiftoffice`)

```text
swiftoffice info <file|-> [--password <pw>] [--json]
swiftoffice inspect <file|-> [--json]
swiftoffice validate <file|-> [--strict] [--password <pw>] [--json]
swiftoffice recalc <file.xlsx|-> [-o <out.xlsx|->]
swiftoffice replace <file|-> --find <k=v> [-o <out|->]
swiftoffice convert <input|-> -o <output> [--to <fmt>] [--password <pw>]
swiftoffice encrypt <input|-> -o <output|-> --password <pw>
swiftoffice decrypt <input|-> -o <output|-> --password <pw>
swiftoffice sanitize <input|-> -o <output|-> [--profile standard|strict|government] [--json]
swiftoffice diff <lhs> <rhs> [--json]
swiftoffice export <file|-> --format pdf|svg|png|jpeg|html|markdown|text [-o <out|->]
swiftoffice text <file|-> [--include-notes] [--password <pw>]
swiftoffice completions zsh|bash|fish
swiftoffice bench [--json]
```

## Architecture

| Target | Responsibility |
|---|---|
| `SwiftOfficeCore` | ZIP/ZIP64, `PureDeflateCodec` (RFC 1951/1950), OLE2/CFB v3/v4, `[MS-OFFCRYPTO]` Agile & Standard crypto, OPC, streaming XML, `SecurityLimits` |
| `SwiftOfficeRender` | Scene graph, DrawingML & ChartML, `[MS-EMF]`/`[MS-WMF]` `MetafileDecoder`, `SoftwareCanvas` anti-aliased rasterizer, `JPEGCodec`, SVG & PDF 1.4 |
| `SwiftDOCX` | WordprocessingML model, surgical split-run templates, revisions, footnotes, ruby, OMML (`toLaTeX`/`toMathML`), multi-section pagination |
| `SwiftXLSX` | SpreadsheetML model, 300+ Excel 365 functions (`GROUPBY`, `PIVOTBY`, `LINEST`, `REGEX*`, distributions, financials), `PivotTable`, `x14` sparklines, `StreamingXLSXReader`/`Writer`, CJK/Wareki formatter |
| `SwiftPPTX` | PresentationML model, master/layout/theme inheritance, charts, tables, deck merging, vector rendering |
| `SwiftOffice` | Unified format detection, legacy `.doc`/`.xls`/`.ppt`/`.xlsb` import, OpenDocument `.odt`/`.ods`/`.odp` codec, CDR `sanitize`, semantic `diff`, XML-DSig `inspect` |
| `SwiftOfficeC` | Stable C99 ABI (`swiftoffice.h`) for FFI runtimes |
| `SwiftOfficeCLI` | `swiftoffice` command-line executable |

## License

[MIT](LICENSE) — Copyright (c) 2026 TKY-27.
