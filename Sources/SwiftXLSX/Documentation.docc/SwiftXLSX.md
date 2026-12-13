# ``SwiftXLSX``

Read, author, format, recalculate, and validate SpreadsheetML (`.xlsx`) workbooks.

@Metadata {
    @DisplayName("SwiftXLSX")
}

## Overview

`SwiftXLSX` pairs lossless SpreadsheetML archive preservation with a dependency-ordered and iterative formula engine (230+ Excel functions, `LAMBDA` closures, `_xlfn.` Excel 365 compatibility, and dynamic array spilling) and a 4-section ECMA-376 number and date formatter supporting Japanese era dates (Wareki) and `[DBNum1..3]` numerals.

## Topics

### Workbook and Worksheets

- ``Workbook``
- ``Worksheet``
- ``WorksheetFreezePane``
- ``SpreadsheetTable``
- ``SpreadsheetError``

### Cells, Coordinates, and Styling

- ``Cell``
- ``CellValue``
- ``CellAddress``
- ``CellRange``
- ``CellStyle``
- ``CellBorders-uji6``
- ``CellBorderEdge``
- ``CellBorderLineStyle``
- ``CellComment``

### Formula Engine and Date Conversion

- ``FormulaEvaluationOptions``
- ``IterativeCalculationOptions``
- ``ScalarValue``
- ``ExcelDateConverter``
