# ``SwiftOfficeCore``

Zero-dependency ZIP/ZIP64 archive engine, OLE2/CFB container codec, `[MS-OFFCRYPTO]` Agile/Standard cryptography, UTF-8 XML parser and serializer, OPC relationship graph, and resource limits.

@Metadata {
    @DisplayName("SwiftOfficeCore")
}

## Overview

`SwiftOfficeCore` implements Open Packaging Conventions (ECMA-376 Part 2) with lazy entry decompression and passthrough serialization, 64 KB chunked `StreamingZIPEntryStream`, `PureDeflateCodec` (RFC 1951/1950), Compound File Binary v3/v4 (`CFBContainer`), `[MS-OFFCRYPTO]` Agile v4.4 encryption/decryption and Standard v2.2–4.2 decryption (`OOXMLCrypto`), Markup Compatibility (`mc:AlternateContent`), single-pass reversed Aho-Corasick ``TemplateReplacementPlan``, unified ``DocumentProperties``, and configurable ``SecurityLimits``.

```swift
import SwiftOfficeCore

var limits = SecurityLimits.standard
limits.maxArchiveSize = 64 * 1024 * 1024

let archive = try ZIPArchive(data: rawPackageBytes, limits: limits)
let plan = TemplateReplacementPlan(["{{ORG}}": "Akashi Labs", "{{YEAR}}": "2026"])
let (patched, replacements) = plan.apply(to: "Prepared for {{ORG}} ({{YEAR}})")
```

## Topics

### Packaging, Archives, and Containers

- ``OPCPackage``
- ``OPCRelationship``
- ``OPCNamespaces``
- ``OPCRelationshipTypes``
- ``OPCContentTypes``
- ``ZIPArchive``
- ``ZIPEntry``
- ``CFBContainer``
- ``PureDeflateCodec``
- ``PureCRC32``
- ``PureAdler32``
- ``OfficeFormat``
- ``OfficePackageVariant``

### Cryptography and Template Replacement

- ``OOXMLCrypto``
- ``EncryptionMetadata``
- ``OfficeHashAlgorithm``
- ``TemplateReplacementPlan``

### XML DOM and Markup Compatibility

- ``XMLDocument``
- ``XMLElement``
- ``XMLAttribute``
- ``XMLChild``
- ``XMLTreeParser``
- ``XMLWriter``
- ``MarkupCompatibility``

### Metadata, Validation, and Security

- ``DocumentProperties``
- ``SecurityLimits``
- ``OfficeError``
- ``ValidationReport``
- ``ValidationIssue``
- ``ValidationLocation``
