# Changelog

All notable changes to SwiftOffice are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.0] - 2026-12-13

### Added

- `SwiftOffice`: Unified `OfficeDocument` API with OPC root-relationship format detection, `OfficePackageVariant` inspection, `DocumentProperties` (`core.xml`, `app.xml`, `custom.xml`), single-pass placeholder replacement, spreadsheet recalculation, validation, `Codable`/`Equatable` conformance, and multi-format export.
- `swiftoffice`: Zero-dependency command-line executable supporting `info`, `validate`, `export`, `recalc`, `replace`, `text`, and `bench`.
- `SwiftDOCX`: Multi-section WordprocessingML engine with per-section page setups, newspaper columns, default/first/even headers and footers, two-pass `PAGE`/`NUMPAGES`/`DATE`/`TOC` pagination, footnotes, endnotes, comments, tracked revisions (`acceptAllRevisions()` / `rejectAllRevisions()`), content controls (`w:sdt`), East Asian Ruby (`w:ruby`), merged tables, floating/inline images, DrawingML shapes, 19-kind ChartML charts, and surgical `<w:t>` template patching.
- `SwiftXLSX`: SpreadsheetML reader/writer, topological and Gauss-Seidel iterative formula engine supporting 230+ Excel functions (`LAMBDA`, `LET`, `MAP`, `REDUCE`, `SCAN`, `BYROW`, `BYCOL`, `MAKEARRAY`, `XLOOKUP`, `XMATCH`, `FILTER`, `UNIQUE`, `SORT`, `SORTBY`, `SEQUENCE`, `_xlfn.` Excel 365 namespace prefixing, dynamic array spilling, 3D sheet ranges, and structured table references), and 4-section ECMA-376/Wareki/`[DBNum1..3]` number and date formatting.
- `SwiftPPTX`: PresentationML reader/writer with declarative `@PresentationBuilder` and `@SlideBuilder` layout containers (`Row`, `Column`, `GridBox`, `OverlayStack`, `Card`), master/layout inheritance, lossless preservation of unmodeled parts, SmartArt `dsp:drawing` fallback rendering, and WCAG/structural validation.
- `SwiftOfficeRender`: Cross-platform vector PDF 1.4 and SVG engines (macOS, iOS, visionOS, tvOS, watchOS, and Linux), Apple CoreGraphics/CoreText/ImageIO PDF/PNG/JPEG/thumbnail rendering, ECMA-376 `a:custGeom` 19-operation guide DAG evaluator, 85+ parametric preset geometries, and 19-kind ChartML chart rendering with decoupled embedded chart data serialization.
- `SwiftOfficeCore`: Lazy-decompression ZIP and ZIP64 archive engine with raw compressed-entry passthrough, OLE2/CFB MS-OFFCRYPTO vs. legacy binary detection, high-throughput UTF-8 XML parser and serializer, case-insensitive OPC part resolution, `MarkupCompatibility`, and `SecurityLimits`.
