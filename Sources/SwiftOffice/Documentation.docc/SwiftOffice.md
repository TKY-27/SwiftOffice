# ``SwiftOffice``

Read, edit, compare, sanitize, convert, and save Word, Excel, and PowerPoint documents through a unified API.

@Metadata {
    @DisplayName("SwiftOffice")
}

## Overview

``OfficeDocument`` detects and opens every supported document format. Switch over its cases to access the typed ``WordDocument``, ``Workbook``, or ``Presentation`` model directly. Importing `SwiftOffice` re-exports all format modules.

```swift
import Foundation
import SwiftOffice

let template = try Workbook(sheets: [Worksheet(name: "Offer", rows: [["Customer", "{{CUSTOMER}}"]])]).data()

var document = try OfficeDocument(data: template)
document.replaceText(["{{CUSTOMER}}": "Example Ltd."])

if case .spreadsheet(var workbook) = document {
    workbook.sheets[0]["B2"] = 1_200
    document = OfficeDocument(workbook)
}

let report = document.validate()
print(report.hasErrors ? report.description : "No errors")

let url = FileManager.default.temporaryDirectory.appendingPathComponent("offer.xlsx")
try document.write(to: url, password: "correct horse")
let pdf = try document.export(.pdf)
print(pdf.count)
```

## Topics

### Documents

- ``OfficeDocument``
- ``WordDocument``
- ``Workbook``
- ``Presentation``
- ``DocumentSummary``
- ``DocumentTextMatch``

### Format Conversion

- ``OfficeSaveFormat``
- ``OfficeExportFormat``

### Sanitization

- ``SanitizeOptions``
- ``SanitizeReport``

### Comparing and Inspecting

- ``DocumentDiff``
- ``PackageInspectionReport``
- ``SignatureInspectionDetail``

### Errors and Limits

- ``OfficeError``
- ``SecurityLimits``
- ``ValidationReport``
