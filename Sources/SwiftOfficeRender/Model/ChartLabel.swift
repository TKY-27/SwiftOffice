import SwiftOfficeCore

/// A number as a chart shows it for a category.
enum ChartLabel {
    static func text(_ number: Double, format: String, uses1904DateSystem: Bool) -> String {
        let isGeneral = format.isEmpty || format.lowercased() == "general"
        // Excel has dates until the year 9999. A file can hold any number.
        let isNoDate = SpreadsheetFormat.isDate(format) && !(0..<2_958_466).contains(number + (uses1904DateSystem ? 1_462 : 0))
        if isGeneral || isNoDate || !number.isFinite { return DrawingMLChartWriter.formatNumericValue(number) }
        return SpreadsheetFormat.formatValue(number, formatCode: format, epoch1904: uses1904DateSystem).text
    }
}
