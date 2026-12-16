# ``SwiftXLSX``

Read, author, stream, format, recalculate, and validate SpreadsheetML (`.xlsx`) workbooks.

@Metadata {
    @DisplayName("SwiftXLSX")
}

## Overview

`SwiftXLSX` pairs lossless SpreadsheetML archive preservation and O(1) 64 KB streaming I/O (``StreamingXLSXReader`` and ZIP64-capable ``StreamingXLSXWriter``) with a dependency-ordered, multi-pass Spill DAG and iterative formula engine (456 Excel functions including all 26 Fixed-Income Bond and Treasury security functions across bases `0..4`, `LAMBDA` and `_XLETA.` closures, and dynamic array spilling), declarative ``PivotTable`` modeling, `x14:sparklineGroups`, and a 4-section ECMA-376 number and date formatter supporting Japanese era dates (Wareki, `元年`) and `[DBNum1..3]` numerals.

```swift
import SwiftXLSX

var book = Workbook()
var sheet = Worksheet(name: "Model")
try sheet.setValue(.number(1200), at: "B2")
try sheet.setValue(.number(350), at: "C2")
try sheet.setFormula("=SUM(B2:C2)", at: "D2")
book.sheets = [sheet]
book.recalculate()
```

## Topics

### Workbook, Worksheets, and Analytics

- ``Workbook``
- ``Worksheet``
- ``WorksheetFreezePane``
- ``SpreadsheetTable``
- ``PivotTable``
- ``SpreadsheetError``

### O(1) Streaming Reader and Writer

- ``StreamingXLSXReader``
- ``StreamingRowStream``
- ``StreamingRow``
- ``StreamingXLSXWriter``

### Cells, Coordinates, and Styling

- ``Cell``
- ``CellValue``
- ``CellAddress``
- ``CellRange``
- ``CellStyle``
- ``ExcelCellBorders``
- ``CellBorders-uji6``
- ``CellBorderEdge``
- ``CellBorderLineStyle``
- ``CellComment``

### Formula Engine and Date Conversion

- ``FormulaEvaluationOptions``
- ``IterativeCalculationOptions``
- ``ExcelError``
- ``FormulaParseError``
- ``ScalarValue``
- ``ExcelDateConverter``
