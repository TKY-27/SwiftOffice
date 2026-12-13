# Compatibility Matrix

SwiftOffice processes ECMA-376 Office Open XML (Transitional and Strict) packages locally across Apple platforms and Linux without an installed Office suite.

## Host Platforms

| Capability | macOS 14+ | iOS / iPadOS 17+ / visionOS 1+ | tvOS 17+ / watchOS 10+ | Linux (`swift:6.0+`, `zlib1g-dev`) |
| --- | --- | --- | --- | --- |
| Read, Write & Round-Trip `.docx`, `.xlsx`, `.pptx` | Full | Full | Full | Full |
| Macro-Free Templates (`.dotx`, `.xltx`, `.potx`, `.ppsx`) | Full | Full | Full | Full |
| Macro-Enabled Packages (`.docm`, `.xlsm`, `.pptm`, `.dotm`, `.xltm`, `.potm`, `.ppsm`) | Opt-in (`allowMacroAndTemplateVariants: true`) | Opt-in (`allowMacroAndTemplateVariants: true`) | Opt-in (`allowMacroAndTemplateVariants: true`) | Opt-in (`allowMacroAndTemplateVariants: true`) |
| Excel Formula Recalculation (230+ functions, `LAMBDA`, spill `#`) | Full | Full | Full | Full |
| Structural, Formula & Accessibility Validation (`validate()`) | Full | Full | Full | Full |
| Export: Vector PDF (`OfficeExportFormat.pdf`) | Full (CoreGraphics / CoreText) | Full (CoreGraphics / CoreText) | Full (CoreGraphics / CoreText) | Full (Pure-Swift PDF 1.4 vector engine) |
| Export: SVG, HTML5, Markdown, Plain Text, JSON, CSV | Full | Full | Full | Full |
| Export: PNG, JPEG & `CGImage` Thumbnails | Full (CoreGraphics / ImageIO) | Full (CoreGraphics / ImageIO) | Full (CoreGraphics / ImageIO) | Not available (requires CoreGraphics / ImageIO) |
| `swiftoffice` CLI | Full | N/A | N/A | Full (PDF, SVG, HTML, MD, TXT, JSON, CSV, `info`, `validate`, `recalc`, `replace`, `text`, `bench`) |

## Application Interoperability

| Feature Area | Microsoft Office 365 / 2021 | LibreOffice 24.x | Apple iWork 14.x (Pages / Numbers / Keynote) | Notes & Edge Cases |
| --- | --- | --- | --- | --- |
| Unedited Round-Trip | Byte-identical | Byte-identical | Byte-identical | Original ZIP archive bytes are returned untouched |
| Edited Round-Trip Preservation | Preserves themes, styles, `customXml`, SmartArt, opted-in VBA/macros | Preserves standard OOXML parts | Opens without warnings; iWork remaps themes on re-save | Excel `calcChain.xml` is omitted on edit so Excel/Calc rebuilds calculation order cleanly |
| Word Multi-Section, Columns, Headers & Footers | Full | Full | Full | Mixed portrait/landscape sections and default/first/even headers/footers supported |
| Word Dynamic Fields (`PAGE`, `NUMPAGES`, `DATE`, `TOC`) | Cached values updated + native field codes retained | Native field codes retained | Cached values displayed | Two-pass pagination updates page numbers across body, headers, and footers |
| Word Revisions, Comments, Footnotes, Endnotes & Ruby (`w:ruby`) | Full | Full | Ruby & notes supported; revisions flattened on iWork save | `acceptAllRevisions()` and `rejectAllRevisions()` resolve body, headers, notes, and comments |
| Excel Formulas, `_xlfn.` Prefixing & Dynamic Arrays | Full (`XLOOKUP`, `LAMBDA`, `LET`, `MAP`, `FILTER`, `UNIQUE`, `SORT`, `SEQUENCE`) | Calc 24.8+ evaluates `XLOOKUP`/`FILTER`/`LET`; `LAMBDA` reads cached values | Numbers displays cached values from `recalculate()` | Call `recalculate()` before distributing workbooks to Numbers or previewers |
| Excel ECMA-376 Number Formats, Wareki (`ggge`) & `[DBNum1..3]` | Full | Standard & Wareki supported; `[DBNum]` partial | Formatted values rendered in `SwiftOfficeRender` | `<conditionalFormatting>` and `<dataValidations>` survive round-trip |
| PowerPoint `@SlideBuilder` & Master/Layout Inheritance | Full | Full | Full | Slide `<p:timing>` animations survive round-trip via `preservedSlideNodes` |
| 19-Kind ChartML & 85+ Preset / `a:custGeom` Vector Shapes | Full (embedded chart data preserved/generated) | Full | Full | 3D chart camera (`c:view3D`) renders as a 2D vector projection |
| SmartArt (`ppt/diagrams/drawingN.xml`) | Editable SmartArt + visual shapes | Visual shapes via `dsp:drawing` | Visual shapes via `dsp:drawing` | Renders cached `dsp:drawing` shape trees while retaining editable `dgm:*` parts |

## Explicitly Rejected or Out of Scope

- **Legacy Binary OLE2 (`.doc`, `.xls`, `.ppt`) & Binary Workbooks (`.xlsb`)**: Detected and rejected with `OfficeError.legacyBinaryFormat`.
- **Password-Encrypted OOXML (`MS-OFFCRYPTO`)**: Detected via OLE2 `EncryptionInfo` / `EncryptedPackage` streams and rejected with `OfficeError.encryptedDocument`.
- **VBA / Macro Execution**: Embedded VBA projects are never executed; macro-bearing archives are rejected unless `allowMacroAndTemplateVariants: true` is passed.
- **External Network, XXE & Remote Media**: XML DTDs (`<!DOCTYPE`, `<!ENTITY`) are blocked unconditionally, and external URLs are never fetched.
- **Legacy WMF / EMF Vector Metafile Rasterization**: Rejected with `OfficeError.unsupportedMediaFormat` during bitmap/PDF/SVG rendering.
