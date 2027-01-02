import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Worksheet {
    /// Makes columns as wide as the text that their cells show, like AutoFit in Excel.
    ///
    /// ```swift
    /// sheet.autoFitColumns()       // all columns with text
    /// sheet.autoFitColumns(2...4)  // B to D
    /// ```
    ///
    /// Call it when the sheet is complete, because later changes to cells do not change the widths. Merged and wrapped
    /// cells do not count, and columns without other cells keep their width. A column gets at most 60 characters wide,
    /// so one long sentence does not push the others off the page. Formulas count with their results. If they refer to
    /// other sheets, calculate the workbook first with `recalculate()`.
    ///
    /// Widths are measured with the fonts of the cells, or a similar one where a font is not installed.
    ///
    /// - Parameter columns: Numbers of the columns, where 1 is A.
    public mutating func autoFitColumns(_ columns: ClosedRange<Int>? = nil) {
        let merged = Set(mergedRanges.filter { $0.columnCount > 1 }.map(\.normalized.start))
        let appearance = WorkbookAppearance()
        let sheet = Workbook(sheets: [self]).withMissingResults().sheets[0]
        var widths: [Int: Double] = [:]
        for (address, cell) in sheet.cells where columns?.contains(address.column) ?? true {
            guard !cell.style.wrapsText, !merged.contains(address) else { continue }
            let width = cell.naturalWidth(appearance: appearance)
            if width > 0 { widths[address.column] = max(widths[address.column] ?? 0, width) }
        }
        let digit = printLayout.columnWidthUnit.digitPixels
        for (column, points) in widths {
            // Columns have whole pixels. Excel rounds every letter to pixels too: columns that it fitted itself are
            // mostly two or three wider than the text.
            let pixels = (points / 0.75).rounded(.up) + 3
            columnWidths[column] = min(60, (pixels / digit * 256).rounded(.up) / 256)
        }
    }
}

private extension Cell {
    /// The width in points that the cell needs to show its text on one line, or 0 without any text.
    func naturalWidth(appearance: WorkbookAppearance) -> Double {
        let body = renderedBody(width: 1_000_000, room: (0, 0), zoom: 1, epoch1904: false, appearance: appearance)
        guard !body.plainText.isEmpty else { return 0 }
        if isRotated { return OfficeTextFont.lineHeight(of: body.paragraphs.first?.runs.first?.style ?? TextStyle()) }
        let lines = body.paragraphs.map { paragraph in
            paragraph.runs.reduce(0) { width, run in
                let font = OfficeTextFont.resolve(run.style, theme: .office)
                return width + font.advances(of: run.plainText, style: run.style, fontSize: run.style.fontSize ?? 11).reduce(0, +)
            }
        }
        return (lines.max() ?? 0) + body.insets.leading.points + body.insets.trailing.points
    }
}
