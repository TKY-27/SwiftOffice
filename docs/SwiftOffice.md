# SwiftOffice API and Format Coverage

`SwiftOffice` exposes a single `OfficeDocument` value enum wrapping `WordDocument`, `Workbook`, and `Presentation`, while re-exporting `SwiftOfficeCore`, `SwiftOfficeRender`, `SwiftDOCX`, `SwiftXLSX`, and `SwiftPPTX`.

## Format Detection & Package Variants

`OPCPackage.officeFormat(allowMacroAndTemplateVariants:)` and `OPCPackage.officeVariant()` inspect the `/` package relationships and `[Content_Types].xml`:

- Standard macro-free documents (`.docx`, `.xlsx`, `.pptx`) open by default.
- Template and macro-enabled variants (`.dotx`, `.docm`, `.dotm`, `.xltx`, `.xlsm`, `.xltm`, `.potx`, `.ppsx`, `.pptm`, `.potm`, `.ppsm`) are identified via `OfficePackageVariant` and open when `allowMacroAndTemplateVariants: true`.
- OLE2 Compound File Binary containers (`D0 CF 11 E0 A1 B1 1A E1`) are inspected before ZIP parsing to distinguish password-encrypted OOXML (`.encryptedDocument`) from legacy `.doc` / `.xls` / `.ppt` files (`.legacyBinaryFormat`).
- Standard ZIP and 64-bit ZIP64 archives are supported for reading and writing.

## Unified Operations

- `document.properties`: Reads and writes `DocumentProperties` across `docProps/core.xml`, `docProps/app.xml`, and typed `docProps/custom.xml` (`string`, `integer`, `double`, `boolean`, `date`).
- `document.replaceText(_:with:)` and `document.replaceText([String: String])`: Replaces placeholders across paragraphs, split formatting runs, headers/footers, tables, cells, and slides. Plain-text-only edits on imported `.docx` files patch `<w:t>` nodes in place to preserve unmodeled Word markup.
- `document.recalculate()`: Evaluates all formulas, dynamic arrays, defined names, 3D sheet ranges, and structured table references in `.spreadsheet` workbooks.
- `document.validate(limits:)`: Produces a `ValidationReport` with typed `ValidationIssue` severities (`.info`, `.warning`, `.error`) covering structure, unsafe hyperlink schemes, unresolved references, formula parse errors, table geometry, and missing alt text.
- `document.pages()` / `document.export(_:)`: Converts any document to `OfficePages` for `.svg`, `.pdf`, `.png`, `.jpeg`, `.html`, `.markdown()`, `.plainText()`, or `.json`.

## Module Capabilities

### `SwiftDOCX`
- Multi-section layouts (`WordSection` with per-section `WordPageSetup`, column counts/spacing, break types, page number start, and default/first/even headers & footers).
- Two-pass pagination resolving `PAGE`, `NUMPAGES`, `DATE`, and `TOC` fields.
- Footnotes (`word/footnotes.xml`), endnotes (`word/endnotes.xml`), comments (`word/comments.xml`), tracked revisions (`w:ins` / `w:del` + accept/reject), and structured document tags (`w:sdt`).
- East Asian Ruby (`w:ruby`), run typography (East Asian fonts, underline styles/colors, double strikethrough, small caps, all caps, character spacing), paragraph borders/shading/tab stops with leaders, merged tables with per-cell borders/padding/vertical alignment, floating (`wp:anchor`) and inline (`wp:inline`) images, DrawingML shapes (`wps:wsp`), and 19-kind ChartML charts with embedded `.xlsx` workbooks.

### `SwiftXLSX`
- Formula parser (Pratt AST with spill `#`, range `:`, intersection, union, percentage, exponentiation) and topological DAG evaluator with 160+ functions (`XLOOKUP`, `XMATCH`, `FILTER`, `UNIQUE`, `SORT`, `SORTBY`, `SEQUENCE`, `LET`, `LAMBDA`, `MAP`, `REDUCE`, `SCAN`, `BYROW`, `BYCOL`, `MAKEARRAY`, `SUMIFS`, `COUNTIFS`, `AVERAGEIFS`, `INDEX`, `MATCH`, `OFFSET`, `INDIRECT`, `SUBTOTAL`, `AGGREGATE`, financial `PMT`/`NPV`/`IRR`/`XIRR`, date `WORKDAY`/`NETWORKDAYS`, text `TEXT`/`TEXTJOIN`/`TEXTSPLIT`/`TEXTBEFORE`/`TEXTAFTER`, statistical, math, and logical suites).
- Tarjan strongly connected component circular reference detection and optional Gauss-Seidel iterative convergence (`IterativeCalculationOptions`).
- 4-section ECMA-376 number/date formatter with color tokens, conditional thresholds, continued-fraction approximation, elapsed durations, 1900/1904 date systems, Japanese Wareki (`ggge"年"m"月"d"日"`), and `[DBNum1..3]`.
- Theme + HLS tint colors, 64-color indexed palette, cell borders, vertical alignment, rotation, indent, shared formulas, defined names, tables, comments (with VML shapes), hyperlinks, autoFilter, freeze panes, tab colors, and worksheet pictures/charts.

### `SwiftPPTX` & `SwiftOfficeRender`
- Declarative slide layout engine (`Row`, `Column`, `GridBox`, `OverlayStack`, `Card`), master/layout inheritance, lossless preservation of unmodeled parts, and SmartArt (`dsp:drawing`) visual fallback rendering.
- All 19 ChartML chart kinds (`columnClustered`, `columnStacked`, `columnPercentStacked`, `barClustered`, `barStacked`, `barPercentStacked`, `line`, `lineStacked`, `linePercentStacked`, `pie`, `doughnut`, `area`, `areaStacked`, `areaPercentStacked`, `scatter`, `scatterLines`, `bubble`, `radar`, `radarFilled`).
- Full ECMA-376 `a:custGeom` guide evaluator (19 formula operations + elliptical `arcTo` Bézier conversion) and 85+ parametric `DrawingMLPresetShape` geometries rendered identically in CoreGraphics (PDF/PNG/JPEG) and cross-platform SVG.
