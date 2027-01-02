# Security

This page describes how SwiftOffice treats files from strangers, what sanitizing removes and leaves, and what signatures and encryption can tell you. No independent party has audited the code.

See the [security policy](../SECURITY.md) for supported versions, private reporting and coordinated disclosure.

## Untrusted files

For public uploads, process files in an isolated, low-privilege worker. Set external memory, CPU and wall-clock limits, cap concurrency and terminate workers that exceed the budget. Apply these controls throughout parsing, calculation, conversion and rendering. `SecurityLimits` cannot enforce process isolation or a total memory budget.

SwiftOffice treats every file as untrusted. It never opens a network connection or a file that a document names, and it never runs a macro.

- **Size.** `SecurityLimits` caps file size, unpacked size, compression ratio, number of parts, and depth and number of XML elements. Sizes that a file states are checked before memory is reserved for them, and what is really unpacked or built is counted while it grows. [Compatibility](COMPATIBILITY.md#limits) lists the most important defaults. They also apply to encrypted files after they are decrypted, to compound files and to pictures.
- **Work.** The limits also cover content that a file writes once and uses many times: parts that thousands of references name, repeated cells and spaces in OpenDocument, comments that span a whole document, chains of styles, and what signatures ask to be hashed. Going over one throws `OfficeError.limitExceeded`. They bound the work of opening a file, not its time: a file within the default limits can still take many seconds and more than a gigabyte of memory. Lower the limits, and run the work in a process that you can stop, if strangers can send you files.
- **Formulas.** Reading the text of a workbook or exporting it calculates formulas that have no saved result, up to a fixed amount of work. `StreamingXLSXReader` only reads saved results. `recalculate()` has no such limit, because you asked for it.
- **XML.** Document type declarations are refused, and with them entities that a file defines, so entity expansion and external entities cannot be used. The five entities of XML itself, such as `&amp;`, and character numbers work. OpenDocument files may contain a public `DOCTYPE` without definitions, and it is ignored.
- **Macros.** Files with VBA macros, and `.xls` files with Excel 4.0 macro sheets, are refused unless you pass `allowMacros: true`. The check also covers `.doc`, `.ppt` and `.xlsb` files, and encrypted files after they are decrypted. `OfficeDocument.inspect(data:)`, `OfficeDocument.inspect(contentsOf:)` and `StreamingXLSXReader` read files with macros without that permission, but leave the macros alone.
- **CSV.** Exported text that begins like a formula, for example with `=`, `+`, `-` or `@`, gets an apostrophe in front, unless you turn that off. Programs differ in what they take for a formula.

## Sanitizing

`OfficeDocument.sanitize(options:limits:)` and `swiftoffice sanitize --profile <standard|strict|maximum>` have three profiles. The default is `standard`. If a step fails, the call throws and the document stays unchanged. The options apply to the saved package, not only to what the model shows. Every relationship is checked, and parts that nothing refers to are removed. `.strict` and `.maximum` check the markup of every XML part, both branches of `mc:AlternateContent` included. `.standard` does so in Word files; in workbooks and presentations it checks the parts that its controls concern. Markup is recognized by namespace, not by prefix. Custom XML parts are your own data: `.strict` keeps their content as it is, but removes those of Power Query.

| Control | `.standard` | `.strict` | `.maximum` |
|---|---|---|---|
| Clear core, extended and custom properties and the thumbnail; the author's file path and sharing user in workbooks; Word's numbers of editing sessions (`rsid`); printer settings | Yes | Yes | Yes |
| Remove comments with their authors, accept tracked changes, drop co-authoring and shared-workbook logs | Yes | Yes | Yes |
| Remove PowerPoint speaker notes | Yes | Yes | Yes |
| Remove external relationships and active references (below) | No | Yes | Yes |
| Remove hidden content (below) | No | Yes | Yes |
| Remove metadata from JPEG, PNG and SVG pictures (below) | No | Yes | Yes |
| Remove objects that SwiftOffice cannot edit | No | No | Yes |
| Rebuild the package from the model: no `customXml`, OLE objects, ActiveX, macros or signatures; `.docm`/`.xlsm`/`.pptm` become `.docx`/`.xlsx`/`.pptx` | No | No | Yes |

**External and active references.** All relationships with `TargetMode="External"`, in every part. Also:

- Word: `DDE`, `DDEAUTO`, `LINK`, `IMPORT`, `INCLUDE`, `INCLUDETEXT`, `INCLUDEPICTURE`, `DATABASE`, `DATA`, `RD`, `AUTOTEXT`, `AUTOTEXTLIST`, `GLOSSARY`, `MACROBUTTON`, `PRINT` and external `HYPERLINK` fields, also when split over runs or paragraphs, nested, or placed in text boxes, headers and notes. The displayed result stays. Attached templates, `altChunk` and its imported file, subdocuments, mail merge sources, framesets and online videos.
- Excel: external workbook links, connections, query tables, Power Query, the data model and real-time data; formulas that read another workbook or call `WEBSERVICE`, `IMAGE`, `STOCKHISTORY`, `RTD`, cube functions and similar, in cells, defined names, conditional formats, validations, tables, sparklines and charts. The last calculated cell value stays.
- PowerPoint: slide actions that run a program or macro or open a file, linked media, linked objects and HTML publishing targets.
- Any format: web extensions, addresses written directly into VML, and scripts, event handlers and references that leave the file in SVG images.

**Hidden content.** Word text hidden by `vanish` or `webHidden`, directly or through styles, hidden table rows, and the glossary document. Excel hidden and very hidden sheets of every kind, hidden rows and columns with the objects that lie entirely in them, cells whose own number format shows nothing for their value (such as `;;;`), hidden defined names, and shared strings that no cell uses. PowerPoint hidden slides with their notes and media. In all three, objects hidden in the selection pane and hidden VML shapes. Document variables of Word and tags that add-ins put into presentations.

**Derived values.** Saved formula results, pivot caches and chart caches that depend on removed cells are cleared too. The formulas stay, so a visible total can change when it is next calculated.

**Embedded documents.** An embedded `.docx`, `.xlsx` or `.pptx` file is sanitized with the same options, up to four levels deep; deeper nesting and an embedded document that cannot be read throw.

**What the profiles do not do:**

- `.standard` and `.strict` do not look for macros, ActiveX controls, `customXml` or embedded OLE objects. These stay unless they belong to something that is removed, such as a hidden sheet. Embedded files that are not Word, Excel or PowerPoint OOXML (`.bin`, `.xls`, `.xlsb`, encrypted or other files) stay as they are and are not inspected. `.maximum` drops all of them.
- Hidden content means the marks listed above. White or tiny text, text covered by other shapes, off-slide shapes, cropped image areas, and content hidden only by conditional formatting or conditional table formatting stay.
- `.maximum` builds Word files from the model. A bookmark that covered part of a paragraph can cover more of it afterwards.
- A formula that puts the name of another workbook together from text, for example with `INDIRECT`, stays. Excel resolves it only while that workbook is open.
- `.standard` keeps metadata inside pictures; `SanitizeOptions(removesImageMetadata: true)` adds that step. `.strict` and `.maximum` clean JPEG, PNG and SVG but keep color profiles and the JPEG orientation. A JPEG or PNG that cannot be parsed becomes a blank one-pixel picture. Metadata in other formats, such as GIF, TIFF, EMF, audio and video, stays. `.standard` and `.strict` also keep sensitivity labels.
- An SVG image with a DTD makes `.strict` and `.maximum` throw, because the XML parser refuses DTDs.

## Digital signatures

`OfficeDocument.signedData(using:options:)` signs the serialized OOXML parts, their content types, content relationships, signing time and certificate chain. Pass an `OfficeSigningIdentity` with an unencrypted PEM or DER private key (PKCS#8, RSA PKCS#1 or P-256 SEC1) and leaf-first X.509 certificates. Include the root for in-package chain verification. You can also implement `DocumentSigner` to keep the key in a hardware token or OS keychain. The Swift integer and curve operations take variable time. Use an isolated signer for keys that require side-channel protection.

Signing preserves existing OPC signatures only when all of them verify against the serialized package. If any fails, the output replaces the entire signature set with the new signature. Keep the original file if you need its signatures for an audit.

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

- **Coverage.** A part counts as covered only when its reference also names its content type (ECMA-376 Part 2). A relationship counts when a `RelationshipTransform` selects it, by ID or by type, or when the whole relationship part is hashed. Document properties and the thumbnail are left out, because Office does not sign them, unless the content uses the part too. Word also leaves `customXml` parts unsigned in some versions; they are then listed in `uncoveredParts`, and the signature is not counted as verified.
- **References.** Parts without `<Transforms>` are hashed as raw bytes. Canonical XML 1.0 and Exclusive Canonical XML, both without comments, and `RelationshipTransform` apply only when declared; any other transform, a duplicate `Id`, or a repeated fragment fails. So does `RelationshipTransform` on anything but a relationship part. A file may have 64 signatures, each with 16 certificates, four transforms per reference and manifests eight levels deep; more is refused or fails.
- **Algorithms.** RSA PKCS#1 v1.5 with 2048 to 8192-bit moduli, odd exponents of at most 64 bits and strict padding, and ECDSA on P-256 and P-384 with fixed-width `r || s`. RSA-PSS, P-521, DSA and shorter RSA keys are reported as failed. SHA-1 signatures, the Office 2007 and 2010 default, are checked but never count as verified.
- **Certificates.** Do not count on `KeyInfo` being signed; it usually is not. When the signature holds the XAdES `SigningCertificate` property, only the certificate it names is accepted. Every issuer must be marked as a certificate authority. Key usage, extended key usage, path length, name constraints, other critical extensions and revocation are not evaluated. Dates are checked against the signing time in the signature if the signature protects it and its digests match, otherwise against the current time; `timeSource` says which. The signing time is the signer's own claim, and time stamps of an authority are not verified.
- Signatures of OpenDocument files and of the old binary formats (`.doc`, `.xls`, `.ppt`) are listed but not verified.

## Encryption

For OpenDocument, pass a password to `convertData(to:password:)` or `convert(to:format:password:)`. Each encrypted part uses raw DEFLATE followed by AES-256-CBC with independent random salts and IVs. Writers use a SHA-256 start key and 100,000 PBKDF2-HMAC-SHA1 rounds per part. Readers also accept SHA-1 start keys and explicitly declared HMAC-SHA256. The default budget is 10 million rounds across the package and at most five million per part. Set `SecurityLimits.maxEncryptionIterations` to adjust the total. Files with more than 100 encrypted parts at the default write settings require a higher read budget. **The checksum covers only the first 1,024 compressed bytes.** A wrong password and damaged ciphertext can produce the same error. The remaining contents and the manifest are unauthenticated. `encryptionMetadata.scheme` is `odf` for these files.

Microsoft Office files use MS-OFFCRYPTO. Encrypted `.xlsb` files open in the same way but cannot be written.

- **Agile (v4.4), read and write.** AES-256-CBC with 100,000 SHA-512 spin iterations and random 16-byte salts when writing. When reading, the HMAC over the encrypted package is compared in full before the document is decrypted. A changed package throws `OfficeError.damaged` and a wrong password `.wrongPassword`; damage elsewhere in the file can throw other errors. A descriptor without the HMAC is refused, and spin counts above 5,000,000 (the specification allows twice that) or key, block, hash and salt sizes outside the specification are refused before use.
- **Standard (v2.2, v3.2 and v4.2), read only. It has no integrity check.** The format defines none and uses AES in ECB mode: a wrong password is detected, but someone can change or reorder encrypted blocks without detection. Do not treat a document that opens this way as authentic. `encryptionMetadata.scheme` tells you which scheme a file uses.

- **Old `.xls` files (XOR, RC4 with 40 to 128 bits), read only.** This hides nothing from someone who wants to read or change the file, and changes are not detected. `encryptionMetadata.scheme` is `standard` for them too; `hashAlgorithm` and `cipherAlgorithm` tell them apart.

Without the password, `inspect(data:)` describes the encrypted file and not the document in it. `encryptionMetadata` is `nil` for a file whose encryption is damaged or unknown too, so `nil` alone does not say that everybody can read the file.

Passwords and keys are ordinary values in memory and are not erased after use. Where CommonCrypto is missing, as on Linux, Windows and WebAssembly, AES is written in Swift with lookup tables, which other programs on the same processor could in theory observe; Apple platforms use CommonCrypto. Random salts and keys come from the operating system.

On the command line, `swiftoffice` supports `--password-stdin`, `--output-password-stdin`, `--password-env <VAR>`, `--output-password-env <VAR>`, `SWIFTOFFICE_PASSWORD` and `SWIFTOFFICE_OUTPUT_PASSWORD`, so that a password does not have to stand in the list of processes, which other users of the computer can see.

## Report a vulnerability

Please report it privately, as the [security policy](../SECURITY.md) describes.
