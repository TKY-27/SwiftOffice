# ``SwiftOfficeCore``

Errors, limits, metadata and validation results that all Office modules share.

@Metadata {
    @DisplayName("SwiftOfficeCore")
}

## Overview

You rarely import this module yourself: `SwiftOffice`, `SwiftDOCX`, `SwiftXLSX` and `SwiftPPTX` include it.

Opening a file checks it against ``SecurityLimits`` before its content is unpacked. The default limits suit files from strangers.

```swift
import Foundation
import SwiftOfficeCore

var limits = SecurityLimits.standard
limits.maxArchiveSize = 20 * 1_024 * 1_024

do {
    let format = try OfficeFormat.detect(in: Data("not a document".utf8), limits: limits)
    print(format)
} catch {
    print(error)
}
```

## Topics

### Errors and Limits

- ``OfficeError``
- ``SecurityLimits``

### Validation Results

- ``ValidationReport``
- ``ValidationIssue``
- ``DocumentLocation``

### File Types, Metadata and Encryption

- ``OfficeFormat``
- ``OfficePackageVariant``
- ``DocumentProperties``
- ``EncryptionMetadata``
