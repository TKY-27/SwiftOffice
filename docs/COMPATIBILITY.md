# Compatibility Matrix

SwiftOffice processes OOXML, OASIS OpenDocument 1.0–1.3 (ODF 1.3 default output), legacy binary Office 97–2003 / `.xlsb`, and RFC 4180 CSV/TSV documents locally across Apple platforms, Linux, Windows, and WebAssembly (`wasm32-unknown-wasi`) without an installed Office suite.

## Host Platforms

| Capability | macOS 14+ / iOS 17+ / visionOS 1+ / tvOS 17+ / watchOS 10+ | Linux (`x86_64`, `aarch64`) | Windows | WebAssembly (`wasm32-unknown-wasi`, 6 library modules) |
| --- | --- | --- | --- | --- |
| Read, Write & Round-Trip `.docx`, `.xlsx`, `.pptx` | Full | Full | Full (`PureDeflateCodec`) | Full (`PureDeflateCodec`) |
| Macro-Free Templates (`.dotx`, `.xltx`, `.potx`, `.ppsx`) | Full | Full | Full | Full |
| Macro-Enabled Packages (`.docm`, `.xlsm`, `.pptm`, `.dotm`, `.xltm`, `.potm`, `.ppsm`) | Opt-in (`allowMacroAndTemplateVariants: true`) | Opt-in (`allowMacroAndTemplateVariants: true`) | Opt-in (`allowMacroAndTemplateVariants: true`) | Opt-in (`allowMacroAndTemplateVariants: true`) |
| OASIS OpenDocument 1.0–1.3 (`.odt`, `.ods`, `.odp`) | Full (1.0–1.3 read, ODF 1.3 default write, sparse `XFD1048576` + 3D OpenFormula) | Full | Full | Full |
| Legacy Binary Office (`.doc`, `.xls` BIFF8 + `FILEPASS`, `.ppt`, `.xlsb`) | Full (import & convert) | Full | Full | Full |
| `[MS-OFFCRYPTO]` Agile v4.4 Encrypt/Decrypt & Standard v2.2–4.2 Decrypt | Full | Full | Full | Full |
| Excel Formula Recalculation (456 Excel functions incl. 26 Fixed-Income Bond functions) | Full | Full | Full | Full |
| O(1) 64 KB `StreamingXLSXReader` & ZIP64 `StreamingXLSXWriter` | Full | Full | Full | Full |
| `.government` Clean-Room CDR, Myers LCS `diff` & RSA/ECDSA XML-DSig `inspect` | Full | Full | Full | Full |
| Export: Vector PDF 1.4 (`PDFDrawing` + OpenType CFF `'OTTO'` / TrueType fonts) | Full (CoreGraphics/CoreText or `PDFDrawing`) | Full (`PDFDrawing`) | Full (`PDFDrawing`) | Full (`PDFDrawing`) |
| Export: SVG, HTML5, Markdown, Plain Text, JSON, CSV, TSV | Full | Full | Full | Full |
| Export: Headless PNG & JPEG (`SoftwareCanvas`, `PNGCodec`, `JPEGCodec`) | Full (CoreGraphics/ImageIO + `SoftwareCanvas`) | Full (`SoftwareCanvas`) | Full (`SoftwareCanvas`) | Full (`SoftwareCanvas`) |
| `[MS-EMF]` & `[MS-WMF]` Vector Metafiles (`MetafileDecoder`) | Full | Full | Full | Full |
| C99 (`libSwiftOfficeC`), Node.js In-Process N-API (`process.dlopen`), Python (`ctypes`) | Full | Full | Full (C99 / Node.js / Python) | Library targets via Swift/Wasm (`SwiftOffice`) |
| `swiftoffice` CLI | Full | Full | Full (Windows) | Library targets only (no WASI CLI binary) |

## Application Interoperability

| Feature Area | Microsoft Office 365 / 2021 | LibreOffice 24.x | Apple iWork 14.x (Pages / Numbers / Keynote) | Notes |
| --- | --- | --- | --- | --- |
| Unedited OOXML Round-Trip | Byte-identical | Byte-identical | Byte-identical | Original ZIP archive bytes are returned untouched |
| Edited OOXML Preservation | Preserves themes, styles, `customXml`, SmartArt, opted-in VBA | Preserves standard OOXML parts | Opens without warnings | `.government` CDR intentionally discards unmodeled parts via clean-room rebuild |
| Word Multi-Section, Headers, Footers & Fields | Full (`PAGE`, `NUMPAGES`, `DATE`, `TOC`) | Full | Cached values displayed | Two-pass pagination updates page fields across body, headers, and footers |
| Word 19-Construct OMML Math & LaTeX / MathML | Full (`m:oMath` / `m:oMathPara`) | Full | Math rendered in PDF/SVG/PNG | Supports LaTeX → OMML parsing and `toLaTeX()` / `toMathML()` export |
| Excel Dynamic Arrays, `PivotTable` & `x14` Sparklines | Full (`GROUPBY`, `PIVOTBY`, `XLOOKUP`, `LAMBDA`, `LINEST`) | Calc 24.8+ evaluates `XLOOKUP`/`FILTER`/`LET` | Displays cached values from `recalculate()` | Call `recalculate()` before distributing to previewers without formula engines |
| Excel Wareki (`ggge`, `元年`) & `[DBNum1..3]` | Full | Wareki supported; `[DBNum]` partial | Rendered via `SwiftOfficeRender` | `<conditionalFormatting>` and `<dataValidations>` survive round-trip |
| PowerPoint Master/Layout Inheritance, 19-Kind Charts & 85+ Shapes | Full | Full | Full | SmartArt renders cached `dsp:drawing` shape trees while retaining `dgm:*` parts |

## Security Defaults

- **VBA / XLM Macro Execution**: Embedded macros are never executed; macro-bearing OOXML, `.xlsb`, and legacy OLE2/CFB / BIFF8 documents are rejected unless `allowMacroAndTemplateVariants: true` is passed (or disarmed via `.government` clean-room CDR).
- **External Network & XXE**: XML DTDs (`<!DOCTYPE`, `<!ENTITY`) are rejected unconditionally, and external URLs are never fetched during parsing, recalculation, or rendering.
