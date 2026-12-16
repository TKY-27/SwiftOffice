# SwiftOffice

English | [日本語](README.ja.md)

SwiftOffice is a zero-dependency Swift 6 SDK, C99 shared library (`libSwiftOfficeC`), Python and Node.js bindings, and CLI (`swiftoffice`) for reading, authoring, encrypting, recalculating, sanitizing, diffing, inspecting, validating, and rendering Office and OpenDocument files.

## Supported Formats

| Family | Read | Write / Convert |
|---|---|---|
| WordprocessingML | `.docx`, `.docm`, `.dotx`, `.dotm` | `.docx`, `.docm`, `.dotx`, `.dotm` |
| SpreadsheetML | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` | `.xlsx`, `.xlsm`, `.xltx`, `.xltm` |
| PresentationML | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` | `.pptx`, `.pptm`, `.potx`, `.potm`, `.ppsx`, `.ppsm` |
| OpenDocument 1.0–1.3 | `.odt`, `.ods`, `.odp` (1.0–1.3) | `.odt`, `.ods`, `.odp` (ODF 1.3 default, sparse `XFD1048576` `.ods` + 3D OpenFormula) |
| Legacy Binary Office | `.doc` (`[MS-DOC]`), `.xls` (`[MS-XLS]` BIFF8 + `FILEPASS`), `.ppt` (`[MS-PPT]`), `.xlsb` (`[MS-XLSB]`) | Convert to OOXML, ODF, PDF, SVG, PNG, JPEG, HTML5, CSV, TSV, Markdown, Text |
| Delimited Text | `.csv` (RFC 4180), `.tsv` | `.csv`, `.tsv` (formula-injection escaped by default) |
| Encrypted OOXML | `[MS-OFFCRYPTO]` Agile v4.4 (AES-256-CBC / SHA-512) and Standard v2.2–4.2 (AES-ECB / SHA-1) | `[MS-OFFCRYPTO]` Agile v4.4 (AES-256-CBC / SHA-512) |
| Render & Math Outputs | — | Vector PDF 1.4, SVG, PNG, JPEG, HTML5, Markdown, Plain Text, JSON, OMML ↔ LaTeX / MathML |

## Requirements

- Swift 6.0 or later (`Sendable` strict concurrency across all public types)
- Platforms: macOS 14+, iOS 17+, tvOS 17+, watchOS 10+, visionOS 1+, Linux (`x86_64` and `aarch64`), Windows, and `wasm32-unknown-wasi`
- Zero external Swift package dependencies (`FoundationXML` and `FoundationNetworking` are never imported)

## Quick Start (Swift)

Add `SwiftOffice` to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/TKY-27/SwiftOffice.git", from: "1.0.0")
]
```

Open, substitute placeholders, recalculate formulas, run clean-room Content Disarm & Reconstruction (CDR), verify cryptographic XML-DSig signatures, diff revisions, and render to PDF or PNG:

```swift
import SwiftOffice

var doc = try OfficeDocument(contentsOf: inputURL, password: "Secret!2026")
doc.replaceText(["{{CLIENT}}": "Akashi Corp.", "{{QUARTER}}": "Q4"])
doc.recalculate()

let cdrReport = doc.sanitize(options: .government)
let inspection = try OfficeDocument.inspect(data: try doc.data())
let pdf = try doc.export(.pdf)
let png = try doc.pages().page(at: 0).softwarePNGData(scale: 2.0)
let encrypted = try doc.convertData(to: .xlsx, password: "NextSecret!2026")
```

Stream multi-hundred-megabyte workbooks in O(1) 64 KB chunk memory with `StreamingXLSXReader` and ZIP64-capable `StreamingXLSXWriter`:

```swift
import SwiftXLSX

let reader = try StreamingXLSXReader(url: largeWorkbookURL)
for try await row in try reader.rows(sheetIndex: 0) {
    print(row.rowIndex, row.value(atColumn: 1))
}
```

## Language Bindings (C99, Node.js N-API, Python)

Build the shared library (`libSwiftOfficeC.dylib`, `libSwiftOfficeC.so`, or `SwiftOfficeC.dll`) with `swift build -c release --product SwiftOfficeC`:

- **C99 (`swiftoffice.h`)**: `Sources/SwiftOfficeC/include/swiftoffice.h` provides opaque `swiftoffice_doc_t` handles, OS-native TLS thread-safe error strings (`swiftoffice_last_error`), and byte-buffer functions (including `_ex` `allow_macros` variants) for inspection, validation, text extraction, template replacement, recalculation, conversion, encryption, `.government` CDR, Myers LCS diff, and PDF/SVG/PNG export.
- **Node.js / TypeScript (In-Process N-API via `process.dlopen`)**: `Bindings/Node` loads `libSwiftOfficeC` directly in-process as a Node-API native addon (`process.dlopen`) supporting `allowMacros`, `Buffer.subarray` / `Uint8Array` views with non-zero `byteOffset`, `.d.ts` types, and zero npm dependencies (`node --test Bindings/Node/test/swiftoffice.test.mjs`).
- **Python (`ctypes` + Wheel)**: `Bindings/Python` (`pip install ./Bindings/Python`, `py.typed` included) binds `libSwiftOfficeC` via standard-library `ctypes` with `allow_macros` controls and zero third-party packages (`PYTHONPATH=Bindings/Python python3 -m unittest discover -s Bindings/Python/tests`).

## CLI (`swiftoffice`)

All file subcommands accept `-` for standard input, `-o -` for standard output, and `--password <pw>`, `--password-stdin`, `--password-env <VAR>`, or `SWIFTOFFICE_PASSWORD` (`convert` also accepts `--output-password <pw>`, `--output-password-stdin`, `--output-password-env <VAR>`, or `SWIFTOFFICE_OUTPUT_PASSWORD`):

```text
swiftoffice info [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->
swiftoffice inspect [--json] [--password <pw>] [--password-stdin] <input|->
swiftoffice validate [--strict] [--json] [--password <pw>] [--password-stdin] [--allow-macros] <file|->...
swiftoffice recalc [--allow-macros] [--password <pw>] [--password-stdin] <input.xlsx|-> [-o <output.xlsx|->]
swiftoffice replace [--allow-macros] [--password <pw>] [--password-stdin] <input|-> -o <output|-> [--set KEY=VALUE ...] [--map-json <json>]
swiftoffice convert [--allow-macros] <input|-> -o <output|-> [--to <docx|xlsx|pptx|odt|ods|odp|csv|tsv|pdf|html|md|txt>] [--password-stdin] [--output-password <pw>] [--output-password-stdin]
swiftoffice encrypt [--allow-macros] <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)
swiftoffice decrypt [--allow-macros] <input|-> -o <output|-> (--password <pw> | --password-stdin | --password-env <VAR>)
swiftoffice sanitize [--profile <standard|strict|government>] [--json] [--password <pw>] [--password-stdin] <input|-> -o <output|->
swiftoffice diff [--json] [--exit-code] [--password <pw>] [--password-stdin] [--allow-macros] <left|-> <right|->
swiftoffice export [--allow-macros] <file|-> --format <pdf|svg|png|jpeg|html|md|txt|json|csv|tsv> [-o <path|->] [--page <n>] [--scale <n>] [--password-stdin]
swiftoffice text [--markdown] [--notes] [--password <pw>] [--password-stdin] [--allow-macros] <file|->
swiftoffice completions <zsh|bash|fish>
swiftoffice bench [--iterations <n>] [--json]
```

## Architecture

| Target | Responsibility |
|---|---|
| `SwiftOfficeCore` | ZIP/ZIP64, 64 KB `StreamingZIPEntryStream`, `PureDeflateCodec` (RFC 1951/1950), OLE2/CFB v3/v4, `[MS-OFFCRYPTO]` Agile v4.4 & Standard v2.2–4.2, OPC, streaming XML, `SecurityLimits` |
| `SwiftOfficeRender` | Unified scene graph, OpenType CFF `'OTTO'` & TrueType `'glyf'`/`'ttcf'` font engine (`SFNTFontFace`, `CFFCharStringInterpreter`), DrawingML & 19-kind ChartML, `[MS-EMF]`/`[MS-WMF]` `MetafileDecoder`, `SoftwareCanvas` anti-aliased rasterizer, `PNGCodec`/`JPEGCodec`, SVG & PDF 1.4 |
| `SwiftDOCX` | WordprocessingML model, surgical split-run templates, revisions, comments, footnotes, East Asian ruby, 19-construct ECMA-376 §22.1 OMML AST + LaTeX parser (`toLaTeX`/`toMathML`), multi-section pagination |
| `SwiftXLSX` | SpreadsheetML model, 456 Excel functions including all 26 Fixed-Income Bond & Treasury functions (`PRICE`, `YIELD`, `PRICEMAT`, `YIELDMAT`, `DURATION`, `MDURATION`, `COUP*`, `ODDF*`, `ODDL*`, `TBILL*`, `GROUPBY`, `PIVOTBY`, `LINEST`, `REGEX*`), `PivotTable`, `x14` sparklines, O(1) 64 KB `StreamingXLSXReader` & ZIP64 `StreamingXLSXWriter`, Wareki/`[DBNum1..3]` formatter |
| `SwiftPPTX` | PresentationML model, master/layout/theme inheritance, charts, tables, deck merging, SmartArt `dsp:drawing` fallback, WCAG/structural validator |
| `SwiftOffice` | Unified format detection (`write(to:)` native save vs `convert(to:)`/`convertData(to:)`), legacy `.doc`/`.xls`/`.ppt`/`.xlsb` import, OpenDocument `.odt`/`.ods`/`.odp` codec, `.government` clean-room CDR `sanitize`, Myers LCS `diff`, cryptographic RSA/ECDSA XML-DSig `inspect` |
| `SwiftOfficeC` | C99 ABI (`swiftoffice.h`) and N-API native entry points (`libSwiftOfficeC`) |
| `SwiftOfficeCLI` | `swiftoffice` command-line executable |

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Security & CDR](docs/SECURITY.md)
- [Standards Conformance](docs/CONFORMANCE.md)
- [Benchmarks](docs/BENCHMARKS.md)
- [Compatibility Matrix](docs/COMPATIBILITY.md)
- [Rendering Guide](docs/Rendering.md)
- [Specification](docs/SPECIFICATION.md)
- [SwiftOffice API Guide](docs/SwiftOffice.md)

## License

[MIT](LICENSE) — Copyright (c) 2026 TKY-27.
