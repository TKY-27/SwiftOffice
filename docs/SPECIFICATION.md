# SwiftOffice Technical Specification

SwiftOffice implements ECMA-376 Office Open XML (Transitional and Strict namespace compatibility) across WordprocessingML (`.docx`), SpreadsheetML (`.xlsx`), PresentationML (`.pptx`), DrawingML, ChartML, and Open Packaging Conventions (OPC).

## Architecture

| Target | Responsibility |
| --- | --- |
| [`SwiftOfficeCore`](../Sources/SwiftOfficeCore) | Lazy-decompression ZIP & ZIP64 archive engine with compressed-entry passthrough, OLE2/CFB header & directory scanner, UTF-8 XML parser/writer, case-insensitive OPC package & relationship graph, `MarkupCompatibility`, `DocumentProperties`, `OfficePackageVariant`, and `SecurityLimits` |
| [`SwiftOfficeRender`](../Sources/SwiftOfficeRender) | EMU/point unit types, theme & color transform math, `DrawingMLGeometry` (`a:custGeom` + 85+ presets), 19-kind `DrawingMLChartReader` / `DrawingMLChartWriter` (with decoupled embedded chart workbook serialization), cross-platform SVG & vector PDF 1.4 engines, and Apple CoreGraphics/CoreText/ImageIO rasterizer |
| [`SwiftDOCX`](../Sources/SwiftDOCX) | Independent WordprocessingML module: multi-section model, surgical `<w:t>` template patcher (`WordTemplate`), part reader/writer, validator, GFM/HTML5 converters, and two-pass paginator |
| [`SwiftXLSX`](../Sources/SwiftXLSX) | Independent SpreadsheetML module: Pratt formula parser, dependency-ordered & iterative evaluator (230+ functions, `_xlfn.` Excel 365 compatibility, `LAMBDA` closures, dynamic array spilling), 4-section ECMA-376/Wareki/`[DBNum]` formatter, drawing/chart serializer, and validator |
| [`SwiftPPTX`](../Sources/SwiftPPTX) | Independent PresentationML module: `@PresentationBuilder` / `@SlideBuilder` layout containers, master/layout inheritance resolver, lossless unmodeled part store, SmartArt `dsp:drawing` reader, and WCAG/structural validator |
| [`SwiftOffice`](../Sources/SwiftOffice) | Format-agnostic `OfficeDocument` facade unifying detection, properties, single-pass placeholder substitution, formula recalculation, validation, and rendering |
| `SwiftOfficeCLI` (`swiftoffice`) | Zero-dependency command-line executable (`info`, `validate`, `export`, `recalc`, `replace`, `text`, `bench`) |

`SwiftDOCX`, `SwiftXLSX`, and `SwiftPPTX` depend only on `SwiftOfficeCore` and `SwiftOfficeRender` and do not cross-depend on one another.

## Packaging, ZIP64 & Container Detection

- **Lazy ZIP & ZIP64**: `ZIPArchive` supports DEFLATE (via system `zlib`) and STORED entries, UTF-8 general purpose bit 11 filenames, data descriptors, and 64-bit ZIP64 Extended Information Extra Fields (`0x0001`), ZIP64 End of Central Directory records (`0x06064b50`), and locators (`0x07064b50`). Entries are decompressed on demand, and unmodified compressed entries pass their raw compressed bytes directly through on save. Output archives sort entry paths deterministically and use fixed DOS timestamps (`1980-01-01 00:00:00`) by default.
- **OLE2 / CFB Detection**: Inputs starting with `D0 CF 11 E0 A1 B1 1A E1` are scanned for UTF-16LE `EncryptedPackage` / `EncryptionInfo` markers to distinguish password-encrypted OOXML packages (`.encryptedDocument`) from legacy binary Office 97-2003 files (`.legacyBinaryFormat`).
- **Package Variants**: Macro-free documents and templates (`.docx`, `.dotx`, `.xlsx`, `.xltx`, `.pptx`, `.potx`, `.ppsx`) open safely by default and preserve their main-part content type on save; macro-enabled variants (`.docm`, `.dotm`, `.xlsm`, `.xltm`, `.pptm`, `.potm`, `.ppsm`) are rejected unless `allowMacroAndTemplateVariants: true` is supplied.
- **Security Limits**: `SecurityLimits` bounds archive byte size, per-entry and total uncompressed size, compression ratio (zip-bomb defense), entry count, XML element depth/count, DTD/XXE rejection (`<!DOCTYPE` / `<!ENTITY` blocked unconditionally), and image pixel dimensions.

## Units & Coordinate Systems

- **PresentationML & DrawingML**: Signed 64-bit English Metric Units (`Length`), where `1 inch = 914,400 EMU`, `1 pt = 12,700 EMU`, and `1 cm = 360,000 EMU`. Angles use `60,000` units per degree (`21,600,000` per full circle).
- **WordprocessingML**: Typographic points (`1/72 inch`) in public Swift APIs, serialized as twentieths of a point (`twips`, `1 pt = 20 dxa`), half-points (`w:sz`, `1 pt = 2`), eighths of a point (`w:sz` on borders), `240ths` of a line (`w:lineRule="auto"`), and EMU on `wp:inline` / `wp:anchor` drawings.
- **SpreadsheetML**: 1-based `(row, column)` grid coordinates up to `1,048,576 x 16,384` (`XFD1048576`), character-width column metrics, point row heights, and two-cell / one-cell `xdr:wsDr` anchors with embedded `xl/charts/chartN.xml` parts.

## Lossless Round-Trip Semantics

1. **Unedited Fast Path**: Unedited packages return the original archive bytes untouched.
2. **Surgical Text Patching**: Plain-text `replaceText` edits on imported `.docx` packages patch `<w:t>` runs in place while preserving proof markers, fields, bookmarks, and extensions; re-parsing verifies semantic equivalence before committing.
3. **Part & Subtree Preservation**: Edited packages regenerate modified parts while retaining unmodeled parts (`customXml`, themes, VBA/macros when opted in, unknown relationships, and `PreservedElement` slide XML subtrees) and garbage-collecting orphaned media/headers.

See [COMPATIBILITY.md](COMPATIBILITY.md) for platform and application support and [SECURITY.md](../SECURITY.md) for threat model details.
