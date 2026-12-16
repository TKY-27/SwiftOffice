# Standards Conformance

SwiftOffice implements international and vendor binary/XML document specifications across ISO/IEC, ECMA, OASIS, W3C, and Microsoft Open Specifications without external dependencies.

## Conformance Matrix

| Specification | Scope in SwiftOffice | Status |
|---|---|---|
| **ECMA-376 / ISO/IEC 29500** (5th Ed.) Part 1 & Part 2 | Open Packaging Conventions (OPC), WordprocessingML, SpreadsheetML, PresentationML, DrawingML, ChartML (19 kinds), and §22.1 Office Math Markup Language (all 19 OMML constructs) | Implemented (Transitional & Strict namespace read, Transitional write) |
| **ECMA-376 Part 2 §13.2.4** | Digital Signatures (`_xmlsignatures/*.xml`), `#idPackageObject` `<Manifest>`, `?ContentType=` validation, and `RelationshipTransform` | Implemented |
| **ECMA-376 Part 3** | Markup Compatibility and Extensibility (`mc:AlternateContent`, `mc:Choice`, `mc:Fallback`) | Implemented |
| **W3C XML-DSig** (`xmldsig-core`) & **W3C C14N 1.0 / Exc-C14N** | Raw octet-stream part digests when `<Transforms>` is absent, Canonical XML 1.0, Exclusive XML Canonicalization, RSA PKCS#1 v1.5 (`SHA-1/256/384/512`), and ECDSA (`NIST P-256 / P-384`) over X.509 DER certificates | Implemented |
| **OASIS OpenDocument 1.0–1.3** (1.0–1.3 read, 1.3 default write) | `.odt` (Text), `.ods` (Spreadsheet with sparse `XFD1048576` `table:number-rows-repeated` / `table:number-columns-repeated`), `.odp` (Presentation), Part 2 OpenFormula (`of:=`, 3D sheet ranges, defined names), and Part 3 unencrypted stored-first `mimetype` ZIP layout | Implemented |
| **`[MS-OFFCRYPTO]`** | Agile Encryption v4.4 (AES-256-CBC / SHA-512 encrypt & decrypt), Standard Encryption v2.2–4.2 (AES-128/192/256-ECB / SHA-1 decrypt), and BIFF8 `FILEPASS` (Method 1 XOR including `"VelvetSweatshop"`, Binary RC4 MD5, CryptoAPI RC4 SHA-1) | Implemented |
| **`[MS-CFB]`** | Compound File Binary File Format v3 (512-byte sectors) and v4 (4096-byte sectors) read, v3 deterministic write | Implemented |
| **`[MS-DOC]`** | Word 97–2003 binary `WordDocument` + `0Table`/`1Table` piece-table (`CLX`/`Pcd`), fields, hyperlinks, and tables | Implemented |
| **`[MS-XLS]`** | Excel 97–2003 BIFF8 `Workbook` globals, `SST` odd-byte-boundary `CONTINUE` (`0x003C`) UTF-16LE splits, `CODEPAGE` (`CP932`..`CP1258`, `CP874`, `CP936`, `CP949`, `CP950`), `RK`/`MULRK`, formulas, `veryHidden` sheets, merges, and hyperlinks | Implemented |
| **`[MS-PPT]`** | PowerPoint 97–2003 binary record tree (`SlideContainer`, `TextCharsAtom`, `TextBytesAtom`, master/slide text, notes) | Implemented |
| **`[MS-XLSB]`** | Excel Binary Workbook (`xl/workbook.bin`, `sharedStrings.bin`, `styles.bin`, `sheetN.bin` varint records) | Implemented |
| **`[MS-XLSX]`** | Excel 2010+ extensions (`x14:sparklineGroups`, dynamic arrays `xda:dynamicArrayProperties`, `_xlfn.` / `_XLETA.` functions) | Implemented |
| **`[MS-EMF]` & `[MS-WMF]`** | Enhanced Metafile and Windows Metafile vector record decoding (`MetafileDecoder`) into Bézier/polygon/text drawing commands | Implemented |
| **ISO/IEC 14496-22 (OpenType / OFF)** | SFNT `'glyf'`/`'loca'` TrueType outlines, `'OTTO'` / `'CFF '` Compact Font Format Type 2 CharStrings (`CFFCharStringInterpreter`), `'ttcf'` font collections, `'cmap'` formats 4/12/14, and `'hmtx'`/`'kern'` metrics | Implemented |
| **ISO 32000-1 (PDF 1.4)** | Compact vector PDF generation (`/FlateDecode` streams, subset/embedded fonts, Type 2/3 axial & radial shadings, `/SMask` alpha, `/DCTDecode` JPEG, `/Link` annotations, per-page `/MediaBox [0 0 W H]`) | Implemented |
| **RFC 1950 / 1951 / 4180** | zlib & DEFLATE (`PureDeflateCodec`), CRC-32 & Adler-32, PKWARE APPNOTE 6.3.10 ZIP64, and RFC 4180 CSV/TSV | Implemented |

## Spreadsheet Formula & Localization Coverage

- **430 Excel 365 Core, Dynamic Array, Statistical & Engineering Functions (456 Total with Fixed-Income)**: Lookup (`XLOOKUP`, `XMATCH`, `INDEX`, `MATCH`, `VLOOKUP`, `HLOOKUP`, `OFFSET`, `INDIRECT`), Dynamic Arrays & Lambdas (`FILTER`, `UNIQUE`, `SORT`, `SORTBY`, `SEQUENCE`, `GROUPBY`, `PIVOTBY`, `PERCENTOF`, `LET`, `LAMBDA`, `MAP`, `REDUCE`, `SCAN`, `BYROW`, `BYCOL`, `MAKEARRAY`, `TOCOL`, `TOROW`, `WRAPROWS`, `WRAPCOLS`, `VSTACK`, `HSTACK`, `TAKE`, `DROP`, `CHOOSECOLS`, `CHOOSEROWS`, `EXPAND`), Statistical & Regression (Householder QR `LINEST`/`TREND`, `NORM.*`, `T.*`, `CHISQ.*`, `F.*`, `BETA.*`, `GAMMA.*`, `WEIBULL.DIST`, `POISSON.DIST`, `BINOM.*`, `HYPGEOM.DIST`, `NEGBINOM.DIST`, `LOGNORM.*`, `EXPON.DIST`), Special Math (`GAMMA`, `GAMMALN`, `ERF`, `ERFC`, `BESSELI`/`J`/`K`/`Y`, complex `IM*`, engineering base conversions), Text & Regex (`REGEXTEST`, `REGEXEXTRACT`, `REGEXREPLACE`, `TEXT`, `TEXTJOIN`, `TEXTSPLIT`, `TEXTBEFORE`, `TEXTAFTER`), Database (`DSUM`, `DAVERAGE`, `DCOUNT`, `DCOUNTA`, `DMAX`, `DMIN`, `DGET`, `DPRODUCT`, `DSTDEV`, `DSTDEVP`, `DVAR`, `DVARP`), and Financial (`PMT`, `IPMT`, `PPMT`, `NPV`, `IRR`, `MIRR`, `XIRR`, `XNPV`, `SLN`, `SYD`, `DDB`, `VDB`, `PDURATION`, `RRI`).
- **26 Fixed-Income Bond & Treasury Security Functions**: Exact Howard Hinnant civil-date calendar and all 5 day-count bases (`0` US NASD 30/360, `1` Actual/Actual, `2` Actual/360, `3` Actual/365, `4` European 30/360) across `ACCRINT`, `ACCRINTM`, `COUPDAYBS`, `COUPDAYS`, `COUPDAYSNC`, `COUPNCD`, `COUPNUM`, `COUPPCD`, `DISC`, `DURATION`, `INTRATE`, `MDURATION`, `ODDFPRICE`, `ODDFYIELD`, `ODDLPRICE`, `ODDLYIELD`, `PRICE`, `PRICEDISC`, `PRICEMAT`, `RECEIVED`, `TBILLEQ`, `TBILLPRICE`, `TBILLYIELD`, `YIELD`, `YIELDDISC`, and `YIELDMAT`.
- **East Asian & Regional Number Formatting**: Japanese Imperial Eras (`ggge"年"m"月"d"日"` with automatic `元年` first-year formatting across Meiji, Taisho, Showa, Heisei, and Reiwa), `[DBNum1]` (standard Kanji numerals), `[DBNum2]` (formal Daiji financial numerals), `[DBNum3]` (full-width digits), `G/標準`, `G/通用格式`, `G/표준`, `ASC`, `JIS`, and Thai `BAHTTEXT`.
