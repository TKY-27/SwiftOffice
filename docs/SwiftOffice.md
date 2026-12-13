# SwiftOffice API and Format Coverage

`SwiftOffice` exposes a single `OfficeDocument` value enum wrapping `WordDocument`, `Workbook`, and `Presentation`, while re-exporting `SwiftOfficeCore`, `SwiftOfficeRender`, `SwiftDOCX`, `SwiftXLSX`, and `SwiftPPTX`. Each format module (`SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`) depends only on `SwiftOfficeCore` and `SwiftOfficeRender` and can be linked independently.

## Format Detection & Package Variants

`OPCPackage.officeFormat(allowMacroAndTemplateVariants:)` and `OPCPackage.officeVariant()` inspect the `/` package relationships and `[Content_Types].xml`:

- Macro-free documents and templates (`.docx`, `.dotx`, `.xlsx`, `.xltx`, `.pptx`, `.potx`, `.ppsx`) open by default and preserve their `OfficePackageVariant` on save.
- Macro-enabled packages (`.docm`, `.dotm`, `.xlsm`, `.xltm`, `.pptm`, `.potm`, `.ppsm`) are rejected by default and open when `allowMacroAndTemplateVariants: true`.
- OLE2 Compound File Binary containers (`D0 CF 11 E0 A1 B1 1A E1`) are inspected before ZIP parsing to distinguish password-encrypted OOXML (`.encryptedDocument`) from legacy `.doc` / `.xls` / `.ppt` files (`.legacyBinaryFormat`).
- Standard ZIP and 64-bit ZIP64 archives are supported with lazy entry decompression and unmodified compressed-entry passthrough.

## Unified Operations

- `document.properties`: Reads and writes `DocumentProperties` across `docProps/core.xml`, `docProps/app.xml`, and typed `docProps/custom.xml` (`string`, `integer`, `double`, `boolean`, `date`).
- `document.replaceText(_:with:)` and `document.replaceText([String: String])`: Performs single-pass placeholder replacement across paragraphs, split formatting runs, headers/footers, tables, cells, comments, and slides. Plain-text-only edits on imported `.docx` files patch `<w:t>` nodes in place to preserve unmodeled Word markup.
- `document.recalculate()`: Evaluates formulas, dynamic arrays, defined names, 3D sheet ranges, and structured table references in `.spreadsheet` workbooks.
- `document.validate(limits:)`: Produces a `ValidationReport` with typed `ValidationIssue` severities (`.info`, `.warning`, `.error`) covering structure, unsafe hyperlink schemes, unresolved references, formula parse errors, table geometry, and missing alt text.
- `document.pages()` / `document.export(_:)`: Converts any document to `OfficePages` for `.pdf`, `.svg`, `.png`, `.jpeg`, `.html`, `.markdown()`, `.plainText()`, or `.json`.

## Command-Line Interface (`swiftoffice`)

The `swiftoffice` executable provides zero-dependency document inspection, validation, recalculation, templating, conversion, and benchmarking:

- `swiftoffice info [--json] <file>`: Inspects format, package variant, properties, unit counts, formula counts, and media parts.
- `swiftoffice validate [--strict] [--json] <file...>`: Runs structural, formula, link, and accessibility checks with CI-ready exit codes.
- `swiftoffice export <file> --format <pdf|svg|png|jpeg|html|md|txt|json|csv> [-o <out>] [--scale <n>] [--page <n>]`: Exports pages, sheets, or semantic text.
- `swiftoffice recalc <input.xlsx> [-o <output.xlsx>]`: Evaluates all workbook formulas and dynamic arrays.
- `swiftoffice replace <input> -o <output> --set KEY=VALUE ...`: Substitutes placeholder tokens across `.docx`, `.xlsx`, and `.pptx`.
- `swiftoffice text [--markdown] [--notes] <file>`: Extracts UTF-8 plain text or GitHub-flavored Markdown to stdout.
- `swiftoffice bench [--json]`: Runs reproducible throughput and latency benchmarks across DOCX, XLSX, and PPTX workloads.

## Module Capabilities

### `SwiftDOCX`
- Multi-section layouts (`WordSection` with per-section `WordPageSetup`, column counts/spacing, break types, page number start, and default/first/even headers & footers).
- Two-pass pagination resolving `PAGE`, `NUMPAGES`, `DATE`, and `TOC` fields across body, headers, and footers.
- Footnotes (`word/footnotes.xml`), endnotes (`word/endnotes.xml`), comments (`word/comments.xml`), tracked revisions (`w:ins` / `w:del` + `acceptAllRevisions()` / `rejectAllRevisions()`), and structured document tags (`w:sdt`).
- East Asian Ruby (`w:ruby`), run typography, paragraph borders/shading/tab stops with leaders, merged tables with per-cell borders/padding/vertical alignment, floating (`wp:anchor`) and inline (`wp:inline`) images, DrawingML shapes (`wps:wsp`), and 19-kind ChartML charts.

### `SwiftXLSX`
- Pratt formula parser and topological/iterative evaluator with 230+ Excel functions (`XLOOKUP`, `XMATCH`, `FILTER`, `UNIQUE`, `SORT`, `SORTBY`, `SEQUENCE`, `LET`, `LAMBDA`, `MAP`, `REDUCE`, `SCAN`, `BYROW`, `BYCOL`, `MAKEARRAY`, `SUMIFS`, `COUNTIFS`, `AVERAGEIFS`, `INDEX`, `MATCH`, `OFFSET`, `INDIRECT`, `SUBTOTAL`, `AGGREGATE`, financial `PMT`/`NPV`/`IRR`/`XIRR`, date `WORKDAY`/`NETWORKDAYS`, text `TEXT`/`TEXTJOIN`/`TEXTSPLIT`/`TEXTBEFORE`/`TEXTAFTER`, statistical, math, engineering, and information suites) and `_xlfn.` Excel 365 compatibility.
- Tarjan strongly connected component circular reference detection and optional Gauss-Seidel iterative convergence (`IterativeCalculationOptions`).
- 4-section ECMA-376 number/date formatter with color tokens, conditional thresholds, continued-fraction approximation, elapsed durations, 1900/1904 date systems, Japanese Wareki (`ggge"年"m"月"d"日"`), and `[DBNum1..3]`.
- Theme + HLS tint colors, 64-color indexed palette, cell borders, vertical alignment, rotation, indent, shared formulas, defined names, tables, comments (with VML shapes), hyperlinks, autoFilter, freeze panes, tab colors, and worksheet pictures/charts.

### `SwiftPPTX` & `SwiftOfficeRender`
- Declarative slide layout engine (`Row`, `Column`, `GridBox`, `OverlayStack`, `Card`), master/layout inheritance, lossless preservation of unmodeled parts, and SmartArt (`dsp:drawing`) visual fallback rendering.
- All 19 ChartML chart kinds (`columnClustered`, `columnStacked`, `columnPercentStacked`, `barClustered`, `barStacked`, `barPercentStacked`, `line`, `lineStacked`, `linePercentStacked`, `pie`, `doughnut`, `area`, `areaStacked`, `areaPercentStacked`, `scatter`, `scatterLines`, `bubble`, `radar`, `radarFilled`).
- Full ECMA-376 `a:custGeom` guide evaluator (19 formula operations + elliptical `arcTo` Bézier conversion) and 85+ parametric `DrawingMLPresetShape` geometries rendered across vector PDF, SVG, and CoreGraphics bitmaps.
