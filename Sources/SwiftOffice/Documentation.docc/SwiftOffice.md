# ``SwiftOffice``

Open, change, compare, clean, convert and save Word, Excel and PowerPoint files with one type.

@Metadata {
    @DisplayName("SwiftOffice")
}

## Overview

``OfficeDocument`` opens every supported format and tells you which one it was. To work with the content, switch over it and use ``WordDocument``, ``Workbook`` or ``Presentation``. This module includes the others, so one import is enough.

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

### Saving in Other Formats

- ``OfficeSaveFormat``
- ``OfficeExportFormat``

### Removing Private Content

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
