# Standards

This page says which parts of which standards the code covers. For what that means for your files, read [Compatibility](COMPATIBILITY.md).

No outside body has certified conformance to any of these standards.

## Office Open XML (ECMA-376, ISO/IEC 29500)

| Area | Covered | Not covered |
|---|---|---|
| Packaging | Content types, relationships, case-insensitive part names, ZIP64 | Parts stored in interleaved pieces |
| Markup compatibility | `mc:AlternateContent`, `mc:Ignorable`; both branches are kept on save | |
| Transitional documents | Read and write | |
| Strict documents | Read. Unchanged parts stay Strict | An edited Word document is written as Transitional. An edited workbook stays Strict, but new parts in it are Transitional. |
| Word | Text, styles, lists, tables, sections, headers, footers, notes, comments, tracked changes, fields, content controls, drawings, all 19 math elements | See [Compatibility](COMPATIBILITY.md#rendering) for layout |
| Excel | Cells, styles, formulas, tables, names, charts, pictures, validation, conditional formatting, pivot tables, sparklines, dynamic arrays | Slicers, timelines and threaded comments are kept but not modelled |
| PowerPoint | Slides, layouts, masters, notes, comments, tables, charts, pictures, transitions, sections | Animations and SmartArt are kept but not modelled. Replacing text reaches SmartArt. |
| Digital signatures | Reading and checking. See [Security](SECURITY.md) | Creating signatures |

Saved files are validated against the ECMA-376 schemas with `Scripts/validate-ecma376-xsd.py`. `Scripts/validate-openxml` checks them with Microsoft's Open XML SDK for Office 2019 and Microsoft 365, and `office-rules.py` in the same folder checks rules that Office enforces and the SDK does not know, such as the characters of a table name.

To judge files that use every feature of the API, .NET 10 is needed:

```bash
SWIFTOFFICE_SAMPLES=/tmp/samples swift test --filter OfficeSamplesTests
dotnet run -c Release --project Scripts/validate-openxml -- /tmp/samples
python3 Scripts/validate-openxml/office-rules.py /tmp/samples
```

### Files opened in Office

In December 2026, edited copies of real files were opened in Office for Mac 16, and a script recorded whether it asked to repair them:

- **Excel:** 428 of 432 workbooks opened. Of the other four, two have originals that Excel refuses as well, one had been saved with the wrong file extension by the test, and one showed a defect that is fixed since.
- **Word:** all 68 files from 51 documents opened.
- **PowerPoint and charts:** samples of slides, charts, patterns and text spacing were compared by eye with pictures of PowerPoint. [Rendering](Rendering.md) names rules that were measured this way.

Office for Windows, Office on the web and mobile versions were not used. A file that opens can still look different from what you expect, so check the kinds of files that matter to you.

## OpenDocument (OASIS 1.0 to 1.3)

Text documents, spreadsheets and presentations are read in versions 1.0 to 1.3 and written as 1.3, with formulas translated to and from OpenFormula. Encrypted OpenDocument files are refused.

## Microsoft formats

| Specification | Covered |
|---|---|
| MS-OFFCRYPTO | Agile encryption, read and write. Standard encryption, read. XOR and RC4 in `.xls`, read. |
| MS-CFB | Compound files, versions 3 and 4 read, version 3 write |
| MS-DOC, MS-XLS, MS-PPT, MS-XLSB | Import only. [Compatibility](COMPATIBILITY.md#older-and-other-formats) lists what each import recovers. |
| MS-EMF, MS-WMF | Classic GDI records, for drawing. EMF+ is not supported. |

## Fonts, pictures and pages

| Specification | Covered |
|---|---|
| OpenType (ISO/IEC 14496-22) | TrueType and CFF outlines, font collections, character maps 4, 12 and 14, advance widths, kerning. `GSUB`, `GPOS` and `GDEF` shape Arabic, Hebrew, Thai and Devanagari; [Rendering](Rendering.md#right-to-left-text--complex-scripts) lists what other scripts lack. |
| PDF 1.4 (ISO 32000-1) | Written with vector shapes, embedded font subsets, gradients, transparency, links and JPEG pictures. Not PDF/A or tagged PDF. |
| PNG, JPEG, BMP | Read and drawn. PNG and JPEG are also written. |
| SVG | Written |

## Other

| Specification | Covered |
|---|---|
| XML 1.0 and namespaces | UTF-8 and UTF-16. Document type declarations are refused, except a public one without entities in OpenDocument files. |
| DEFLATE and zlib (RFC 1951, 1950) | Read and write, with a Swift implementation for platforms without zlib |
| CSV (RFC 4180) | Read and write, with other separators and with UTF-8, UTF-16, Windows-1252 and Shift_JIS detection |
| XML Signature | RSA PKCS#1 v1.5 with 2048 to 8192 bits, ECDSA on P-256 and P-384, canonical XML 1.0 and exclusive |
