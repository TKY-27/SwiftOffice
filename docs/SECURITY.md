# Security

This page describes how SwiftOffice treats files from strangers, what sanitizing removes and leaves, and what signatures and encryption can tell you. No independent party has audited the code.

## Untrusted files

SwiftOffice treats every file as untrusted. It never opens a network connection or a file that a document names, and it never runs a macro.

- **Size.** `SecurityLimits` caps file size, unpacked size, compression ratio, number of parts, and depth and number of XML elements. The checks run before memory is reserved. [Compatibility](COMPATIBILITY.md#limits) lists the defaults. They also apply to encrypted files after they are decrypted, to compound files and to pictures.
- **Work.** The limits also cover content that a file writes once and uses many times: parts that thousands of references name, repeated cells and spaces in OpenDocument, comments that span a whole document, chains of styles, and what signatures ask to be hashed. Going over one throws `OfficeError.limitExceeded`. They bound the work of opening a file, not its time: a file within the default limits can still take many seconds and more than a gigabyte of memory. Lower the limits, and run the work in a process that you can stop, if strangers can send you files.
- **Formulas.** Reading the text of a workbook or exporting it calculates formulas that have no saved result, up to a fixed amount of work. `recalculate()` has no such limit, because you asked for it.
- **XML.** Document type declarations and entities are refused, so entity expansion and external entities cannot be used. OpenDocument files may contain a public `DOCTYPE` without entities, and it is ignored.
- **Macros.** Files with VBA macros, and `.xls` files with Excel 4.0 macro sheets, are refused unless you pass `allowMacros: true`. The check also covers `.doc`, `.ppt` and `.xlsb` files, and encrypted files after they are decrypted.
- **CSV.** Exported text that a spreadsheet would read as a formula gets an apostrophe in front, unless you turn that off.

## Sanitizing

`OfficeDocument.sanitize(options:limits:)` and `swiftoffice sanitize --profile <standard|strict|maximum>` have three profiles. The default is `standard`. If a step fails, the call throws and the document stays unchanged. The options apply to the saved package: every relationship and every XML part is checked, both branches of `mc:AlternateContent` included, and markup is recognized by namespace, not by prefix.

| Control | `.standard` | `.strict` | `.maximum` |
|---|---|---|---|
| Clear core, extended and custom properties and the thumbnail; the author's file path and sharing user in workbooks; Word's numbers of editing sessions (`rsid`); printer settings | Yes | Yes | Yes |
| Remove comments with their authors, accept tracked changes, drop co-authoring and shared-workbook logs | Yes | Yes | Yes |
| Remove PowerPoint speaker notes | Yes | Yes | Yes |
| Remove external relationships and active references (below) | No | Yes | Yes |
| Remove hidden content (below) | No | Yes | Yes |
| Remove objects that SwiftOffice cannot edit | No | No | Yes |
| Rebuild the package from the model: no `customXml`, OLE objects, ActiveX, macros or signatures; `.docm`/`.xlsm`/`.pptm` become `.docx`/`.xlsx`/`.pptx` | No | No | Yes |

**External and active references.** All relationships with `TargetMode="External"`, in every part. Also:

- Word: `DDE`, `DDEAUTO`, `LINK`, `IMPORT`, `INCLUDE`, `INCLUDETEXT`, `INCLUDEPICTURE`, `DATABASE`, `DATA`, `RD`, `AUTOTEXT`, `AUTOTEXTLIST`, `GLOSSARY`, `MACROBUTTON`, `PRINT` and external `HYPERLINK` fields, also when split over runs or paragraphs, nested, or placed in text boxes, headers and notes. The displayed result stays. Attached templates, `altChunk` and its imported file, subdocuments, mail merge sources, framesets and online videos.
- Excel: external workbook links, connections, query tables, Power Query, the data model and real-time data; formulas that read another workbook or call `WEBSERVICE`, `IMAGE`, `STOCKHISTORY`, `RTD`, cube functions and similar, in cells, defined names, conditional formats, validations, tables, sparklines and charts. The last calculated cell value stays.
- PowerPoint: slide actions that run a program or macro or open a file, linked media, linked objects and HTML publishing targets.
- Any format: web extensions, addresses written directly into VML, and scripts, event handlers and references that leave the file in SVG images.

**Hidden content.** Word text hidden by `vanish` or `webHidden`, directly or through styles, hidden table rows, and the glossary document. Excel hidden and very hidden sheets of every kind, hidden rows and columns, hidden defined names, shared strings that no cell uses, and pivot and chart caches that still hold removed cells. PowerPoint hidden slides with their notes and media. Document variables of Word and tags that add-ins put into presentations.

**Embedded documents.** An embedded `.docx`, `.xlsx` or `.pptx` file is sanitized with the same options, up to four levels deep; deeper nesting and an embedded document that cannot be read throw.

**What the profiles do not do:**

- `.standard` and `.strict` keep macros, ActiveX controls, `customXml` and embedded OLE objects. Embedded files that are not Word, Excel or PowerPoint OOXML (`.bin`, `.xls`, `.xlsb`, encrypted or other files) stay as they are and are not inspected. `.maximum` drops all of them.
- Hidden content means the marks listed above. White or tiny text, text covered by other shapes, off-slide shapes, shapes hidden in the selection pane, cropped image areas, `;;;` number formats and text hidden only by conditional table formatting stay.
- `.maximum` builds Word files from the model. A bookmark that covered part of a paragraph can cover more of it afterwards.
- A formula that puts the name of another workbook together from text, for example with `INDIRECT`, stays. Excel resolves it only while that workbook is open.
- Metadata inside images and other media files stays. `.standard` and `.strict` also keep sensitivity labels.
- An SVG image with a DTD makes `.strict` and `.maximum` throw, because the XML parser refuses DTDs.

## Digital signatures

`OfficeDocument.inspect(data:)` checks each signature of the file. `signatureDetails` answers these questions separately:

| Question | Property |
|---|---|
| Do the listed parts still match their digests? | `isDigestVerified` |
| Was the list signed with the key of the signing certificate? | `isSignatureVerified` |
| Does the list include every content part and relationship? What is missing? | `coversAllContentParts`, `uncoveredParts` |
| Does it rely on SHA-1? | `usesWeakAlgorithms` |
| Is the embedded certificate chain consistent, in date, and ending at an embedded self-signed root? | `isChainVerifiedWithinPackage` |
| Does anyone trust that root? | Not evaluated. That is for you to decide |

`verifiedSignatures` counts signatures that pass every row except the last. **It never means that the signer is trusted.** Anyone can create a self-signed certificate with any name, so compare the certificate with one you already trust before you rely on `signerSubjects`.

- **Coverage.** A part counts as covered only when its reference also names its content type (ECMA-376 Part 2). A relationship counts only when its `RelationshipTransform` selects it. Document properties and the thumbnail are left out, because Office never signs them. Word also leaves `customXml` parts unsigned in some versions; they are then listed in `uncoveredParts`, and the signature is not counted as verified.
- **References.** Parts without `<Transforms>` are hashed as raw bytes. Canonical XML 1.0, Exclusive Canonical XML and `RelationshipTransform` apply only when declared; any other transform, a duplicate `Id`, or a repeated fragment fails. So does `RelationshipTransform` on anything but a relationship part. A file may have 64 signatures, each with 16 certificates, four transforms per reference and manifests eight levels deep; more is refused or fails.
- **Algorithms.** RSA PKCS#1 v1.5 with 2048 to 8192-bit moduli, odd exponents of at most 64 bits and strict padding, and ECDSA on P-256 and P-384 with fixed-width `r || s`. RSA-PSS, P-521, DSA and shorter RSA keys are reported as failed. SHA-1 signatures, the Office 2007 and 2010 default, are checked but never count as verified.
- **Certificates.** `KeyInfo` is not signed. When the signature holds the XAdES `SigningCertificate` property, only the certificate it names is accepted. Every issuer must be marked as a certificate authority. Key usage, extended key usage, path length, name constraints, other critical extensions and revocation are not evaluated. Dates are checked against the signed signing time, which is the signer's own claim: `timeSource` says so, and time stamps are not verified.
- OpenDocument and binary Office signatures are listed but not verified.

## Encryption

Files with a password use the encryption that Office uses (MS-OFFCRYPTO). New files have one of two versions, and old workbooks a third:

- **Agile (v4.4), read and write.** AES-256-CBC with 100,000 SHA-512 spin iterations and random 16-byte salts when writing. When reading, the HMAC over the encrypted package is compared in constant time before anything is decrypted, so a changed file throws `OfficeError.damaged` and a wrong password `.wrongPassword`. A descriptor without the HMAC is refused, and spin counts above 5,000,000 or key, block, hash and salt sizes outside the specification are refused before use.
- **Standard (v2.2 to v4.2), read only. It has no integrity check.** The format defines none and uses AES in ECB mode: a wrong password is detected, but someone can change or reorder encrypted blocks without detection. Do not treat a document that opens this way as authentic. `encryptionMetadata.scheme` tells you which scheme a file uses.

- **Old `.xls` files (XOR, RC4 with 40 to 128 bits), read only.** This hides nothing from someone who wants to read or change the file, and changes are not detected. `encryptionMetadata.scheme` is `standard` for them too; `hashAlgorithm` and `cipherAlgorithm` tell them apart.

Passwords and keys are ordinary values in memory and are not erased after use. On Linux, Windows and WebAssembly, AES is written in Swift with lookup tables, which other programs on the same processor could in theory observe; Apple platforms use CommonCrypto. Random salts and keys come from the operating system.

On the command line, `swiftoffice` supports `--password-stdin`, `--output-password-stdin`, `--password-env <VAR>`, `--output-password-env <VAR>`, `SWIFTOFFICE_PASSWORD` and `SWIFTOFFICE_OUTPUT_PASSWORD`, so that other users of the computer cannot see a password in the list of processes.

## Report a vulnerability

Please report it privately, as the [security policy](../SECURITY.md) describes.
