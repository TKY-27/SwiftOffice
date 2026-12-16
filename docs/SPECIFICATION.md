# SwiftOffice Technical Specification

SwiftOffice implements ECMA-376 Office Open XML (Transitional and Strict), OASIS OpenDocument 1.0–1.3 (ODF 1.3 default output), Microsoft Compound File Binary (`[MS-CFB]`), `[MS-OFFCRYPTO]` encryption/decryption, legacy Office 97–2003 / `[MS-XLSB]` binary import, and W3C XML-DSig verification in Swift 6 without external dependencies.

## Targets

| Target | Responsibility |
| --- | --- |
| [`SwiftOfficeCore`](../Sources/SwiftOfficeCore) | ZIP/ZIP64, 64 KB `StreamingZIPEntryStream`, `PureDeflateCodec` (RFC 1951/1950), OLE2/CFB v3/v4 (`CFBContainer`), `[MS-OFFCRYPTO]` Agile v4.4 & Standard v2.2–4.2 (`OOXMLCrypto`), OPC (`OPCPackage`), UTF-8 XML parser/writer, `MarkupCompatibility`, and `SecurityLimits` |
| [`SwiftOfficeRender`](../Sources/SwiftOfficeRender) | EMU/point unit types, OpenType CFF `'OTTO'` & TrueType `'glyf'`/`'ttcf'` SFNT font engine (`SFNTFontFace`, `CFFCharStringInterpreter`), `DrawingMLGeometry`, 19-kind ChartML, `[MS-EMF]`/`[MS-WMF]` `MetafileDecoder`, `SoftwareCanvas`, `PNGCodec`/`JPEGCodec`, SVG, and PDF 1.4 (`PDFDrawing`) |
| [`SwiftDOCX`](../Sources/SwiftDOCX) | WordprocessingML model, surgical `<w:t>` template patcher, 19-construct ECMA-376 §22.1 OMML AST + LaTeX parser (`toLaTeX`/`toMathML`), validator, HTML5/GFM converters, and two-pass paginator |
| [`SwiftXLSX`](../Sources/SwiftXLSX) | SpreadsheetML model, Pratt formula parser & evaluator (456 Excel functions including all 26 Fixed-Income Bond functions, `LAMBDA`/`_XLETA.`, dynamic array spilling), `PivotTable`, `x14:sparklineGroups`, O(1) 64 KB `StreamingXLSXReader` & ZIP64 `StreamingXLSXWriter`, Wareki/`[DBNum1..3]` formatter, and validator |
| [`SwiftPPTX`](../Sources/SwiftPPTX) | PresentationML model, declarative slide builders, master/layout inheritance, collision-safe deck merging, SmartArt `dsp:drawing` fallback, and WCAG/structural validator |
| [`SwiftOffice`](../Sources/SwiftOffice) | Format-agnostic `OfficeDocument` facade, legacy `.doc`/`.xls`/`.ppt`/`.xlsb` importers, OpenDocument `.odt`/`.ods`/`.odp` codec, `.government` clean-room CDR (`sanitize`), Myers O(ND) LCS structural `diff`, and cryptographic RSA/ECDSA XML-DSig `inspect` |
| [`SwiftOfficeC`](../Sources/SwiftOfficeC) | C99 ABI (`swiftoffice.h`) and in-process Node.js N-API native addon (`libSwiftOfficeC`) |
| [`SwiftOfficeCLI`](../Sources/SwiftOfficeCLI) | Unified 14-subcommand `swiftoffice` executable |

## Container Detection & Persistence Semantics

1. **Detection Precedence**: `OfficeDocument.init(data:password:limits:allowMacroAndTemplateVariants:)` evaluates `[MS-OFFCRYPTO]` encrypted OOXML first, followed by OLE2/CFB legacy streams (`Workbook`/`Book`, `WordDocument`, `PowerPoint Document`), OASIS OpenDocument (`mimetype` / `META-INF/manifest.xml`), `[MS-XLSB]` (`/xl/workbook.bin`), and ECMA-376 OPC root relationships.
2. **Native Persistence vs. Conversion**: `OfficeDocument.write(to:password:)` writes the document's native serialized bytes (`try data(password:)`) atomically to a local file URL without format conversion based on `url.pathExtension`. Format conversion is performed strictly via `OfficeDocument.convert(to:targetExtension:password:)` and `OfficeDocument.convertData(to:password:)`.
3. **Units**: PresentationML and DrawingML use 64-bit EMU (`1 inch = 914,400 EMU`, `1 pt = 12,700 EMU`); WordprocessingML uses typographic points (`1/72 inch`, serialized as `twips`); SpreadsheetML uses 1-based `(row, column)` coordinates up to `1,048,576 x 16,384` (`XFD1048576`).

See [ARCHITECTURE.md](ARCHITECTURE.md), [CONFORMANCE.md](CONFORMANCE.md), [SECURITY.md](SECURITY.md), and [BENCHMARKS.md](BENCHMARKS.md) for detailed module and security specifications.
