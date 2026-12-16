# Architecture

SwiftOffice is organized into eight strictly layered Swift targets (plus a conditional Linux `CZLib` system library target and four test targets in `Package.swift`) with zero external Swift package dependencies. Format modules (`SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`) depend only on `SwiftOfficeCore` and `SwiftOfficeRender` and never cross-depend on one another.

## Target Dependency Graph

```text
[CZLib (system zlib on Linux)]
 └── SwiftOfficeCore
      └── SwiftOfficeRender
           ├── SwiftDOCX
           ├── SwiftXLSX
           └── SwiftPPTX
                └── SwiftOffice
                     ├── SwiftOfficeC   (C99 ABI + Node.js in-process N-API)
                     └── SwiftOfficeCLI (swiftoffice executable)
```

## Module Responsibilities

### 1. `SwiftOfficeCore`
- **ZIP, ZIP64 & 64 KB Streaming**: `ZIPArchive` supports lazy entry decompression, unmodified compressed-entry passthrough, deterministic DOS timestamps (`1980-01-01 00:00:00`), and 64-bit ZIP64 Extended Information Extra Fields (`0x0001`), EOCD (`0x06064b50`), and locators (`0x07064b50`). `StreamingZIPEntryStream` decompresses arbitrarily large entries incrementally in fixed 64 KB sliding buffers.
- **Cross-Platform Compression**: Uses system `zlib` on Apple and Linux hosts and falls back to `PureDeflateCodec` (pure-Swift RFC 1951 DEFLATE + RFC 1950 zlib + CRC-32 + Adler-32) on `wasm32-unknown-wasi` and Windows.
- **OLE2 / CFB v3 & v4 (`CFBContainer`)**: Parses and serializes Microsoft Compound File Binary (`[MS-CFB]`) containers (512-byte v3 and 4096-byte v4 sectors, DIFAT/FAT/MiniFAT chains, and red-black directory trees).
- **`[MS-OFFCRYPTO]` Cryptography (`OOXMLCrypto`)**: Implements Agile Encryption v4.4 (AES-256-CBC, SHA-512, 100,000-spin key derivation, and per-segment HMAC-SHA512 verification) for both decryption and encryption, plus Standard Encryption v2.2–4.2 (AES-128/192/256-ECB + SHA-1) decryption.
- **OPC & XML**: Case-insensitive Open Packaging Conventions (`OPCPackage`) relationship and `[Content_Types].xml` resolution, streaming/tree UTF-8 XML parser (`XMLTreeParser`) and serializer (`XMLWriter`) with unconditional `<!DOCTYPE` / `<!ENTITY` rejection, `MarkupCompatibility`, `TemplateReplacementPlan` single-pass Aho-Corasick-style longest-match replacement, and `SecurityLimits`.

### 2. `SwiftOfficeRender`
- **Font Engine (`SFNTFontFace`, `CFFCharStringInterpreter`, `OfficeFontRegistry`)**: Parses TrueType (`'glyf'` / `'loca'`), OpenType CFF (`'OTTO'` / `'CFF '` Type 2 CharStrings with local/global subroutines, hints, and cubic Bézier outlines), and TrueType/OpenType Collections (`'ttcf'`, `.ttc` / `.otc`) in pure Swift for accurate glyph metrics, kerning, and vector outlines across all platforms.
- **DrawingML, ChartML & Metafiles**: Evaluates ECMA-376 `a:custGeom` shape guide DAGs and 85+ `DrawingMLPresetShape` definitions, renders all 19 ChartML chart kinds, and decodes `[MS-EMF]` and `[MS-WMF]` vector metafiles (`MetafileDecoder`) into vector path commands.
- **Vector & Headless Raster Backends**: Outputs compact ISO 32000-1 PDF 1.4 (`PDFDrawing` with subset/embedded fonts, gradients, alpha masks, `/DCTDecode` JPEG passthrough, and `/Link` annotations), standalone SVG, semantic HTML5 with Content-Security-Policy headers, and headless anti-aliased RGBA bitmaps (`SoftwareCanvas`, `PNGCodec`, `JPEGCodec`) without requiring CoreGraphics or X11.

### 3. `SwiftDOCX`
- **WordprocessingML Model & Surgical Templates**: Models multi-section page setups, columns, headers/footers, tables, footnotes/endnotes, comments, tracked revisions (`w:ins` / `w:del`), content controls (`w:sdt`), fields, and East Asian `w:ruby` annotations. Plain-text `replaceText` edits patch `<w:t>` runs surgically while preserving proof state and unmodeled markup.
- **19-Construct ECMA-376 §22.1 OMML & LaTeX Engine**: Models all 19 Office Math constructs (`acc`, `bar`, `box`, `borderBox`, `d`, `eqArr`, `f`, `func`, `groupChr`, `limLow`, `limUpp`, `m`, `nary`, `phant`, `rad`, `sPre`, `sSub`, `sSubSup`, `sSup`), parses LaTeX expressions into OMML ASTs (`OMMLLaTeXParser`), exports `toLaTeX()` and `toMathML()`, and lays out 2D equations in vector pages.

### 4. `SwiftXLSX`
- **Formula Engine (456 Excel Functions Including All 26 Fixed-Income Bond Functions)**: Pratt expression parser with dependency-ordered evaluation, 3-color DFS circular-reference detection, multi-pass dynamic-array Spill DAG (`#`), optional Gauss-Seidel iterative convergence, `LAMBDA` / `LET` / `_XLETA.` closures (`GROUPBY`, `PIVOTBY`, `PERCENTOF`), Householder QR `LINEST`/`TREND`, all 26 fixed-income bond & treasury functions across all 5 day-count bases (`0..4`), probability distributions, `REGEX*`, database `DSUM`..`DVARP`, and DBCS/CJK text functions.
- **O(1) 64 KB Streaming I/O**: `StreamingXLSXReader` pulls rows via 64 KB `StreamingZIPEntryStream` chunks (`StreamingRowStream` and `AsyncSequence`) in constant memory. `StreamingXLSXWriter` streams multi-sheet workbooks directly to a sink closure or file descriptor with automatic 64-bit ZIP64 descriptors above 4 GiB.
- **Analytics & Localization**: Declarative `PivotTable` live refresh and 3-part XML serialization, `[MS-XLSX]` `x14:sparklineGroups`, conditional formatting, `DataValidation`, 1900/1904 date epochs, Japanese Wareki (`ggge`, `元年`), and `[DBNum1..3]` number formatting.

### 5. `SwiftPPTX`
- **PresentationML & Layout**: Declarative slide builders, theme/master/layout inheritance resolution, 19-kind embedded-workbook charts, tables, speaker notes, slide comments, collision-safe `Presentation.append(contentsOf:)` deck merging, and SmartArt `dsp:drawing` visual rendering.

### 6. `SwiftOffice`
- **Unified Facade (`OfficeDocument`)**: Signature-based detection across encrypted OOXML, legacy OLE2/CFB (`.doc`, `.xls`, `.ppt`), OASIS ODF 1.0–1.3 (`.odt`, `.ods`, `.odp`, ODF 1.3 default output), `[MS-XLSB]` (`.xlsb`), CSV/TSV, and ECMA-376 OOXML. Separates native atomic persistence (`write(to:password:)`) from explicit format conversion (`convert(to:targetExtension:password:)` and `convertData(to:password:)`).
- **Enterprise Operations**: `.government` clean-room Content Disarm & Reconstruction (`DocumentSanitizer`), Myers O(ND) LCS structural diffing (`SemanticDiffer`), and forensic package + cryptographic RSA/ECDSA XML-DSig verification (`PackageInspector`, `XMLDSigCrypto`).

### 7. `SwiftOfficeC` & Language Bindings
- **`swiftoffice.h` (`libSwiftOfficeC`)**: C99 ABI exposing opaque `swiftoffice_doc_t` pointers, OS-native TLS thread-safe error strings, `_ex` `allow_macros` variants, and caller-freed byte buffers alongside Node-API (`napi_register_module_v1`) symbols so Node.js loads `libSwiftOfficeC` directly in-process via `process.dlopen` while C/C++ and Python (`ctypes`) link or `dlopen` the exact same shared library.

### 8. `SwiftOfficeCLI`
- **`swiftoffice`**: Unified 14-subcommand CLI supporting `-` stdin/stdout streaming and `--password`, `--password-stdin`, `--output-password-stdin`, `--password-env`, and `SWIFTOFFICE_PASSWORD` across macOS, Linux, and Windows.
