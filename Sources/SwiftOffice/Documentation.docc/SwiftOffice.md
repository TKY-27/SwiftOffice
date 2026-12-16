# ``SwiftOffice``

Read, author, encrypt, recalculate, sanitize, diff, inspect, validate, and render Word, Excel, PowerPoint, OpenDocument, and legacy binary Office documents through a unified Swift 6 API.

@Metadata {
    @DisplayName("SwiftOffice")
}

## Overview

`SwiftOffice` inspects container signatures (`[MS-OFFCRYPTO]` OLE2/CFB, legacy binary `[MS-DOC]`/`[MS-XLS]`/`[MS-PPT]`, OASIS OpenDocument 1.0–1.3 with ODF 1.3 default output, `[MS-XLSB]`, and ECMA-376 OPC root relationships) rather than filename extensions. It unifies metadata, simultaneous placeholder substitution, 456-function Excel 365 + Fixed-Income formula recalculation, `.government` clean-room Content Disarm & Reconstruction (CDR), Myers O(ND) LCS structural diffing, cryptographic RSA/ECDSA XML-DSig inspection, validation, cross-format conversion, and vector/raster rendering under ``OfficeDocument``, while re-exporting `SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`, `SwiftOfficeRender`, and `SwiftOfficeCore`.

```swift
import Foundation
import SwiftOffice

var document = try OfficeDocument(contentsOf: inputURL, password: "Secret!2026")
document.replaceText(["{{CLIENT}}": "Example Corp", "{{YEAR}}": "2026"])
document.recalculate()

let cdr = document.sanitize(options: .government)
precondition(cdr.performedCleanRoomRebuild)

let report = document.validate()
precondition(!report.hasErrors, report.description)

let pdf = try document.export(.pdf)
try document.write(to: nativeOutputURL)
try document.convert(to: odsOutputURL)
```

Native persistence via `write(to:password:)` serializes the document's native OOXML bytes atomically without format conversion based on `url.pathExtension`. Cross-format serialization (`.odt`, `.ods`, `.odp`, `.csv`, `.tsv`, `.pdf`, `.svg`, `.png`, `.jpeg`, `.html`, `.md`, `.txt`, or encrypted OOXML variants) is performed explicitly via `convert(to:targetExtension:password:)` and `convertData(to:password:)`.

## Topics

### Unified Document Facade

- ``OfficeDocument``
- ``DocumentSummary``
- ``DocumentTextMatch``

### Content Disarm & Reconstruction (CDR)

- ``SanitizeOptions``
- ``SanitizeReport``
- ``WorksheetVisibility``

### Cryptographic Inspection & Structural Diff

- ``PackageInspectionReport``
- ``DocumentDiff``

### OpenDocument & Legacy Binary Codecs

- ``OpenDocumentCodec``
- ``LegacyBinaryImporter``
