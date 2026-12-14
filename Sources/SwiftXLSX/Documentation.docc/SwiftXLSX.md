# ``SwiftXLSX``

Read, author, stream, format, recalculate, and validate SpreadsheetML (`.xlsx`) workbooks.

@Metadata {
    @DisplayName("SwiftXLSX")
}

## Overview

`SwiftXLSX` pairs lossless SpreadsheetML archive preservation and O(1) 64 KB streaming I/O (`StreamingXLSXReader` and ZIP64-capable `StreamingXLSXWriter`) with a dependency-ordered, multi-pass Spill DAG and iterative formula engine (325+ Excel 365 functions, all 26 Fixed-Income Bond and Treasury security functions across bases `0..4`, `LAMBDA` and `_XLETA.` closures, and dynamic array spilling), declarative `PivotTable` modeling, and a 4-section ECMA-376 number and date formatter supporting Japanese era dates (Wareki, `元年`) and `[DBNum1..3]` numerals.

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
- ``CellBorders-uji6``
- ``CellBorderEdge``
- ``CellBorderLineStyle``
- ``CellComment``

### Formula Engine and Date Conversion

- ``FormulaEvaluationOptions``
- ``IterativeCalculationOptions``
- ``ScalarValue``
- ``ExcelDateConverter``
