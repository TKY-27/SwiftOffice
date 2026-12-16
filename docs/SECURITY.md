# Security, Threat Model & Content Disarm and Reconstruction (CDR)

SwiftOffice is designed to process untrusted Office, OpenDocument, and legacy binary documents inside sandboxed servers, government document gateways, and CLI pipelines without network access or external parser dependencies.

## Memory & Resource Hardening (`SecurityLimits`)

Every archive, CFB container, XML part, legacy binary stream, and rasterizer pass enforces `SecurityLimits` (`.standard` or custom):

- **Archive & Decompression Bounds**: Enforces `maxArchiveSize`, `maxEntryCount`, `maxEntryUncompressedSize`, `maxTotalUncompressedSize`, and `maxCompressionRatio` (zip-bomb defense) across `ZIPArchive`, `StreamingZIPEntryStream`, and `CFBContainer`.
- **XML & XXE Hardening**: `XMLTreeParser` and `ChunkedXMLStreamBuffer` reject `<!DOCTYPE` and `<!ENTITY` declarations unconditionally, enforce `maxXMLDepth`, `maxXMLNodeCount`, and per-element attribute bounds, reject invalid XML 1.0 control characters on serialization, and perform zero external entity or network resolution.
- **Macro Policy (`allowMacroAndTemplateVariants`)**: Macro-enabled packages (`.docm`, `.dotm`, `.xlsm`, `.xltm`, `.pptm`, `.potm`, `.ppsm`), macro-bearing `[MS-XLSB]` packages (`vbaProject.bin`), and macro-bearing legacy OLE2/CFB / BIFF8 documents (`_VBA_PROJECT_CUR`, `VBA/`, `OBPROJ` `0x00D3`, and Excel 4.0 macro sheets) are rejected by default (`allowMacroAndTemplateVariants: false`) — including **post-decryption** after `[MS-OFFCRYPTO]` Agile/Standard or BIFF8 `FILEPASS` decryption.

## Clean-Room Content Disarm & Reconstruction (`SanitizeOptions`)

`OfficeDocument.sanitize(options:)` and `swiftoffice sanitize --profile <standard|strict|government>` provide three deterministic profiles:

| Control | `.standard` | `.strict` | `.government` |
|---|---|---|---|
| Clear Core, Extended & Custom Metadata (`docProps/*`) | Yes | Yes | Yes |
| Strip Comments, Tracked Revisions & Author Initials | Yes | Yes | Yes |
| Strip PowerPoint Speaker Notes | Yes | Yes | Yes |
| Block Unsafe External Links, UNC Paths, DDE & `WEBSERVICE` | No | Yes | Yes |
| Strip Hidden Content (`<w:vanish/>`, `<w:webHidden/>`, `hidden` & `veryHidden` worksheets, hidden slides/rows/cols) | No | Yes | Yes |
| Strip Unmodeled `.preserved` XML Subtrees | No | No | Yes |
| Clean-Room Package Rebuild (discard source ZIP, `customXml`, ActiveX/OLE, macros, signatures; convert `.docm`/`.xlsm`/`.pptm` → `.docx`/`.xlsx`/`.pptx`) | No | No | Yes |

Blocked external and exploit vectors in `.strict` and `.government` include `smb://`, `cifs://`, `ms-msdt:`, `ms-officecmd:`, `search-ms:`, `file://`, `javascript:`, `vbscript:`, `data:`, `mhtml:`, `jar:`, `ldap://`, UNC paths (`\\server\share\payload` and `//server/share`), Windows drive paths (`C:\...`), Word `DDE`/`DDEAUTO`/`INCLUDEPICTURE`/`INCLUDETEXT` fields (including split-run complex `w:fldChar` fields), and Excel `WEBSERVICE(...)` formulas.

## Cryptographic XML-DSig Verification (`OfficeDocument.inspect(data:)`)

`PackageInspector` and `XMLDSigCrypto` inspect `_xmlsignatures/*.xml` parts in pure Swift without external crypto libraries:

1. **Strict `<Reference>` Transform & Digest Evaluation**:
   - Package-part `<Reference>` URIs without `<Transforms>` are hashed directly over the part's **raw octet stream** per W3C XML-DSig §4.3.3.2 and ECMA-376 Part 2 §13.2.4 (preventing canonicalization-fallback malleability), while verifying `?ContentType=` query parameters against `[Content_Types].xml`.
   - Applies W3C Canonical XML 1.0 (`xml-c14n`), Exclusive C14N (`xml-exc-c14n#`), and ECMA-376 `RelationshipTransform` (`http://schemas.openxmlformats.org/package/2006/RelationshipTransform`) strictly when declared in `<Transforms>`, and rejects unrecognized transform algorithms.
   - Dereferences `#idPackageObject` and `<Manifest>` `<Reference>` graphs with cycle detection, reporting `<Reference>` digest outcomes in `verifiedSignatureDigests` and `failedSignatureDigests`.
2. **Cryptographic `<SignatureValue>` & X.509 Verification**:
   - Parses ASN.1 DER `<X509Certificate>` chains to extract subject common names (`signerSubjects`) and RSA (2048–4096-bit) or ECDSA (NIST P-256 / P-384, uncompressed and compressed SEC1 points) public keys, verifying ASN.1 DER ECDSA and RSA PKCS#1 v1.5 signatures across certificate chains.
   - Verifies RSA PKCS#1 v1.5 (`rsa-sha1`, `rsa-sha256`, `rsa-sha384`, `rsa-sha512`) with strict EMSA-PKCS1-v1_5 padding and constant-time comparison, and ECDSA (`ecdsa-sha1`..`ecdsa-sha512`) requiring raw fixed-width IEEE P1363 `r || s` `<SignatureValue>` payloads (rejecting ASN.1 DER in `<SignatureValue>` per W3C XMLDSig 1.1) over canonicalized `<SignedInfo>`, reporting outcomes in `verifiedSignatures` and `failedSignatures`.

## Authenticated `[MS-OFFCRYPTO]` Encryption

- **Agile v4.4 Encryption & Decryption**: Uses AES-256-CBC with 100,000 SHA-512 spin iterations, random 16-byte salts, and constant-time HMAC-SHA512 verification over both the key-encryptor verifier and the encrypted package stream before parsing inner ZIP data.
- **Password Hygiene in CLI**: `swiftoffice` supports `--password-stdin`, `--output-password-stdin`, `--password-env <VAR>`, `--output-password-env <VAR>`, `SWIFTOFFICE_PASSWORD`, and `SWIFTOFFICE_OUTPUT_PASSWORD` so secrets do not appear in process argument tables (`ps`).

## Reporting Vulnerabilities

See the root [SECURITY.md](../SECURITY.md) policy for private disclosure instructions.
