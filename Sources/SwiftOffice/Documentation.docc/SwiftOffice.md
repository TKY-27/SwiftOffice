# ``SwiftOffice``

Read, author, edit, recalculate, validate, and render Word, Excel, and PowerPoint documents through a unified Swift 6 API.

@Metadata {
    @DisplayName("SwiftOffice")
}

## Overview

`SwiftOffice` inspects Open Packaging Conventions (OPC) root relationships rather than filename extensions, unifies document metadata, placeholder substitution, formula recalculation, structural validation, and rendering under ``OfficeDocument``, and re-exports `SwiftDOCX`, `SwiftXLSX`, `SwiftPPTX`, `SwiftOfficeRender`, and `SwiftOfficeCore`.

```swift
import Foundation
import SwiftOffice

var document = try OfficeDocument(contentsOf: inputURL)
document.replaceText(["{{CLIENT}}": "Example Corp", "{{YEAR}}": "2026"])
document.recalculate()

let report = document.validate()
precondition(!report.hasErrors, report.description)

let pdf = try document.export(.pdf)
try document.write(to: outputURL)
```

## Topics

### Unified Document Facade

- ``OfficeDocument``
