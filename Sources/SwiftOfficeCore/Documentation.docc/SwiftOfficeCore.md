# ``SwiftOfficeCore``

Zero-dependency ZIP/ZIP64 archive engine, OLE2 container detector, UTF-8 XML parser and serializer, OPC relationship graph, and security limits.

@Metadata {
    @DisplayName("SwiftOfficeCore")
}

## Overview

`SwiftOfficeCore` implements Open Packaging Conventions (ECMA-376 Part 2) with lazy entry decompression and passthrough serialization, Markup Compatibility (`mc:AlternateContent`), unified ``DocumentProperties``, and configurable ``SecurityLimits``.

## Topics

### Packaging and Archives

- ``OPCPackage``
- ``OPCRelationship``
- ``OPCNamespaces``
- ``OPCRelationshipTypes``
- ``OPCContentTypes``
- ``ZIPArchive``
- ``ZIPEntry``
- ``OfficeFormat``
- ``OfficePackageVariant``

### XML DOM

- ``XMLElement``
- ``XMLAttribute``
- ``XMLChild``

### Metadata, Validation, and Security

- ``DocumentProperties``
- ``SecurityLimits``
- ``OfficeError``
- ``ValidationReport``
- ``ValidationIssue``
