# Changelog

## 1.0.0 (2027-01-02)

Initial stable release of SwiftOffice — a pure-Swift library, CLI, and multi-language SDK (C99, Python, Node.js) for reading, editing, calculating, converting, and rendering Microsoft Office, OpenDocument, and CSV/TSV files with zero external SwiftPM dependencies.

### Highlights

- **Unified API (`OfficeDocument`).** Open, inspect, search, compare (`diff`), validate, convert, sanitize, and export Word, Excel, PowerPoint, OpenDocument, CSV/TSV, and legacy binary files (`.doc`, `.xls`, `.ppt`, `.xlsb`) with content-based format detection.
- **Word (`SwiftDOCX`).** Read and write rich text, styles, lists, tables, sections, headers, footers, footnotes, endnotes, comments, tracked changes, content controls, equations, pictures, shapes, SmartArt, and charts.
- **Excel (`SwiftXLSX`).** Read and write cells, styles, tables, charts, pictures, pivot tables, conditional formats, data validation, slicers, timelines, and threaded comments. Evaluates 450+ Excel functions including dynamic arrays, `LAMBDA`, `LET`, `XLOOKUP`, `TRIMRANGE` (and trim-reference operators `A1:.B9`, `A1.:B9`, `A1.:.B9`), `GETPIVOTDATA`, `FORECAST.ETS*`, `YEN`, and bond/financial functions. Supports `Codable` row helpers (`insertRows` / `decodeRows`), formula-safe sheet/table/column renaming, and streaming I/O (`StreamingXLSXReader` / `StreamingXLSXWriter`).
- **PowerPoint (`SwiftPPTX`).** Preserve untouched package parts on save while editing slides, masters, layouts, themes, sections, comments, transitions (preserving audio and extensions), animations, SmartArt, shapes, gradients, tables, charts, and embedded media.
- **Cross-format rendering & complex scripts.** Export documents to PDF, SVG, PNG, JPEG, HTML, Markdown, and plain text without Microsoft Office on every platform. Supports BiDi ordering and OpenType shaping across Arabic, Hebrew, Thai, Khmer, Myanmar, Sinhala, Devanagari, Bengali, Gurmukhi, Gujarati, Oriya, Tamil, Telugu, Kannada, Malayalam, plus Latin/Greek/Cyrillic kerning and ligatures in embedded PDF fonts. Charts render tick marks, 6 trendline types with equations and $R^2$, error bars, stock, and surface charts.
- **PDF/A-2 & Tagged PDF (PDF/UA-1).** Export archival PDF/A-2b, PDF/A-2u, and PDF/A-2a (`PDFExportOptions(conformance:)`) and screen-reader-ready tagged PDF (`isTagged: true`) with document language, title, bookmarks, headings, tables, and alternative text.
- **High-fidelity OpenDocument & reversible CSV/TSV.** Read and write ODT, ODS, and ODP with editable native `<chart:chart>` objects (18 chart types), table/section layout, data validation, conditional formats, frozen panes, print ranges, and password encryption. CSV/TSV supports automatic encoding detection, formula-injection escaping, loss diagnostics (`CSV_TYPE_CHANGED`, `CSV_TEXT_ESCAPED`), and lossless `DelimitedTextSidecar` round-trips.

### Standards & Security

- **ECMA-376 Strict OOXML.** Save DOCX, XLSX, PPTX, and streaming XLSX as `.strict`, `.transitional`, or `.preserve` matching the opened package vocabulary.
- **Encryption & digital signatures.** Open and write password-encrypted Office (Agile / Standard) and OpenDocument 1.2/1.3 (AES-256-CBC + PBKDF2) files. Inspect, verify, sign, and co-sign OPC XMLDSig packages (RSA-SHA256, ECDSA-P256-SHA256, and custom `DocumentSigner` implementations).
- **Non-interference sanitizing & bounded parsing.** `sanitize(options:)` offers `.standard`, `.strict`, and `.maximum` profiles covering metadata, comments, speaker notes, revisions, external links, hidden content, derived caches, macros, and JPEG/PNG/SVG picture metadata. `SecurityLimits` bounds untrusted inputs; macros never execute and external links are never fetched.

### Packaging & Platforms

- **Platforms:** macOS 14+, iOS 17+, tvOS 17+, watchOS 10+, visionOS 1+, Linux (x86_64 & aarch64, glibc 2.35+, zero non-system runtime dependencies), Windows (x86_64), and WebAssembly (WASI).
- **CLI & multi-language bindings:** `swiftoffice` CLI with shell completions, C99 shared library (`swiftoffice.h`), Python wheels (`swiftoffice`), Node.js/TypeScript SDK (`@swiftoffice/sdk`), Homebrew formula (`swiftoffice.rb`), CycloneDX/SPDX SBOMs, SHA-256 checksums, and GitHub SLSA v1 build provenance attestations.

[Compatibility](docs/COMPATIBILITY.md) lists detailed format and platform coverage.
