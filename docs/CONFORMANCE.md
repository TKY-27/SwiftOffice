# Standards

This page says which parts of which standards the code covers. For what that means for your files, read [Compatibility](COMPATIBILITY.md).

No outside body has certified conformance to any of these standards.

## Office Open XML (ECMA-376, ISO/IEC 29500)

| Area | Covered | Not covered |
|---|---|---|
| Packaging | Content types, relationships, case-insensitive part names, ZIP64 | Parts stored in interleaved pieces |
| Markup compatibility | `mc:AlternateContent`, `mc:Ignorable`; both branches are kept on save | |
| Transitional documents | Read and write | |
| Strict documents | Read and write. Pass `.strict` or `.preserve` to `data(conformance:)` or `StreamingXLSXWriter` | `write(to:)`, the command line and the C, Python and Node.js libraries have no such option. Strict workbooks leave out the legacy drawing of cell notes. Preserved markup is not validated against ISO schemas |
| Word | Text, styles, lists, tables, sections, headers, footers, notes, comments, tracked changes, fields, content controls, drawings, all 19 math elements | See [Compatibility](COMPATIBILITY.md#rendering) for layout |
| Excel | Cells, styles, formulas, tables, names, charts, pictures, validation, conditional formatting, pivot tables, sparklines, dynamic arrays | Slicers, timelines and threaded comments can be read and are kept, but not changed |
| PowerPoint | Slides, layouts, masters, notes, comments, tables, charts, pictures, transitions, sections | Animations and SmartArt can be read and are kept, but not changed. Replacing text reaches SmartArt. |
| Digital signatures | Read, verify, sign and co-sign OPC packages with RSA-SHA256 or P-256-SHA256. See [Security](SECURITY.md) | Trust and revocation checks |

`Scripts/validate-ecma376-xsd.py` checks XML, relationships and VML in saved samples. Its three counts are disjoint. **Schema-validated** counts successful XSD or Relax NG checks. **XML-well-formed-only** counts mapped parts checked without a schema. **Unmapped** counts parsed parts with no schema mapping, including unqualified VML `<xml>` wrappers. Schema errors are reported separately. Encrypted compound files are skipped. CI requires the schemas and selects the ODF 1.2 or 1.3 pair by declared version.

`Scripts/validate-openxml` checks them with Microsoft's Open XML SDK for Office 2019 and Microsoft 365, and `office-rules.py` in the same folder checks rules that Office enforces and the SDK does not know, such as the characters of a table name.

To judge files that use every feature of the API, .NET 10 is needed:

```bash
SWIFTOFFICE_SAMPLES=/tmp/samples swift test --filter OfficeSamplesTests
dotnet run -c Release --project Scripts/validate-openxml -- /tmp/samples
python3 Scripts/validate-openxml/office-rules.py /tmp/samples
```

### Files opened in Office

Limited checks in December 2026 used Office for Mac 16. A script recorded open and repair results for edited Word and Excel files. PowerPoint checks used selected visual samples.

- **Excel:** 428 of 432 workbooks opened. Of the other four, two have originals that Excel refuses as well, one had been saved with the wrong file extension by the test, and one showed a defect that is fixed since.
- **Word:** all 68 files from 51 documents opened.
- **PowerPoint and charts:** samples of slides, charts, patterns and text spacing were compared by eye with pictures of PowerPoint. [Rendering](Rendering.md) names rules that were measured this way.

Office for Windows, the web and mobile devices remains untested. Successful opening does not guarantee visual parity. Check the files and fonts that matter to you.

## OpenDocument (OASIS 1.0 to 1.3)

Text documents, spreadsheets and presentations are read in versions 1.0 to 1.3 and written as 1.3, with formulas translated to and from OpenFormula. AES-256-CBC encryption with PBKDF2 is supported for 1.2 and 1.3 packages. See [Encryption](SECURITY.md#encryption).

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
| OpenType (ISO/IEC 14496-22) | TrueType and CFF outlines, font collections, character maps 4, 12 and 14, advance widths, kerning. `GSUB`, `GPOS` and `GDEF` shape Arabic, Hebrew, Thai, Khmer, Burmese, Sinhala and Indic scripts; [Rendering](Rendering.md#right-to-left-text--complex-scripts) lists what other scripts lack. |
| PDF 1.4 (ISO 32000-1) | Written with vector shapes, embedded font subsets, gradients, transparency, links and JPEG pictures. |
| PDF/A-2b, 2u and 2a (ISO 19005-2), PDF/UA-1 (ISO 14289-1) | Written as PDF 1.7 on request, see [PDF/A and accessible PDF](Rendering.md#pdfa-and-accessible-pdf). The samples of the test suite pass veraPDF 1.30. What a program can check is only a part of PDF/UA: nobody has reviewed the files for people who use screen readers. |
| PNG, JPEG, BMP | Read and drawn. PNG and JPEG are also written. |
| SVG | Written |

## Other

| Specification | Covered |
|---|---|
| XML 1.0 and namespaces | UTF-8 and UTF-16. Document type declarations are refused, except a public one without entities in OpenDocument files. |
| DEFLATE and zlib (RFC 1951, 1950) | Read and write, with a Swift implementation for platforms without zlib |
| CSV (RFC 4180) | Read and write, with other separators and with UTF-8, UTF-16, Windows-1252 and Shift_JIS detection |
| XML Signature | RSA PKCS#1 v1.5 with 2048 to 8192 bits, ECDSA on P-256 and P-384, canonical XML 1.0 and exclusive |
