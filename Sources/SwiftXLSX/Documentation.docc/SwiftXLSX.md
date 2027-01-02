# ``SwiftXLSX``

Read, change, calculate and write Excel workbooks.

@Metadata {
    @DisplayName("SwiftXLSX")
}

## Overview

A ``Workbook`` has ``Worksheet`` values, and a worksheet has ``Cell`` values. Rows and columns count from 1, sheets from 0. A cell is reached by a reference such as `sheet["B2"]` or by its numbers, `sheet[2, 2]`.

Formulas are evaluated when you call `recalculate()`. For large workbooks, use ``StreamingXLSXReader`` and ``StreamingXLSXWriter``.

```swift
import SwiftXLSX

let header = CellStyle(backgroundColor: "#DCE6F1", isBold: true)
var sheet = Worksheet(name: "Sales", rows: [
    [Cell("Item", style: header), Cell("Amount", style: header)],
    ["Paper", 120],
    ["Ink", 80.5]
])
sheet["A4"] = "Total"
sheet["B4"] = Cell(style: CellStyle(numberFormat: "#,##0.00"), formula: "SUM(B2:B3)")
sheet.autoFitColumns()

var workbook = Workbook(sheets: [sheet])
workbook.recalculate()
print(try workbook.displayText(onSheetNamed: "Sales", at: "B4"))
let file = try workbook.data()
print(file.count)
```

## Topics

### Workbooks and Sheets

- ``Workbook``
- ``Worksheet``
- ``WorksheetVisibility``
- ``WorksheetFreezePane``
- ``OfficeError``

### Cells

- ``Cell``
- ``CellValue``
- ``CellAddress``
- ``CellRange``
- ``CellComment``
- ``WorksheetThreadedComment``

### Cell Formatting

- ``CellStyle``
- ``CellBorders``
- ``CellBorderEdge``
- ``CellBorderLineStyle``
- ``CellProtection``
- ``ConditionalFormatRule``

### Formulas

- ``FormulaEvaluationOptions``
- ``IterativeCalculationOptions``
- ``ExcelError``
- ``FormulaError``

### Tables, Pivot Tables, and Data Validation

- ``SpreadsheetTable``
- ``PivotTable``
- ``DataValidation``
- ``WorksheetSlicer``
- ``WorksheetTimeline``

### Charts and Pictures

- ``WorksheetDrawing``
- ``SparklineGroup``

### Printing

- ``WorksheetPageSetup``
- ``WorksheetPageMargins``

### Streaming I/O

- ``StreamingXLSXReader``
- ``StreamingXLSXWriter``
- ``StreamingRowStream``
- ``StreamingRow``
- ``StreamingCell``

### CSV and TSV

- ``DelimitedTextOptions``
