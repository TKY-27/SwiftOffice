import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

package enum ChartSerializer {
    package static func excelColumnName(for zeroBasedIndex: Int) -> String {
        DrawingMLChartWriter.excelColumnName(for: zeroBasedIndex)
    }

    package static func buildChartDocument(
        for chart: SlideChart,
        workbookRelId: String?,
        defaultLanguage: String = "en-US"
    ) -> SwiftOfficeCore.XMLDocument {
        DrawingMLChartWriter.buildChartDocument(
            for: chart,
            workbookRelId: workbookRelId,
            defaultLanguage: defaultLanguage
        )
    }

    package static func buildEmbeddedWorkbook(
        for chart: SlideChart,
        deterministicTimestamps: Bool = true,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let isXY = chart.kind == .scatter || chart.kind == .scatterLines || chart.kind == .bubble
        let colStep = chart.kind == .bubble ? 2 : 1
        guard chart.series.count * colStep + 2 < CellAddress.maxColumn,
              chart.categories.count < CellAddress.maxRow,
              chart.series.allSatisfy({ $0.values.count < CellAddress.maxRow }) else {
            throw .securityLimitExceeded("Chart data exceeds the Excel worksheet grid")
        }
        var sheet = Worksheet(name: "Sheet1")
        if isXY {
            let hasExplicitX = chart.series.contains { $0.xValues != nil && !($0.xValues!.isEmpty) }
            if hasExplicitX || chart.categories.isEmpty {
                sheet[1, 1] = Cell(.text("X"))
                let maxCount = chart.series.map(\.values.count).max() ?? 0
                let firstX = chart.series.first?.xValues
                for row in 0..<maxCount {
                    let xVal = (firstX != nil && row < firstX!.count) ? firstX![row] : Double(row + 1)
                    sheet[row + 2, 1] = Cell(.number(xVal))
                }
            } else {
                for (row, category) in chart.categories.enumerated() {
                    sheet[row + 2, 1] = Cell(.text(category))
                }
            }
            var colCursor = 2
            for series in chart.series {
                sheet[1, colCursor] = Cell(.text(series.name))
                for (row, value) in series.values.enumerated() {
                    sheet[row + 2, colCursor] = Cell(.number(value))
                }
                colCursor += 1
                if chart.kind == .bubble {
                    sheet[1, colCursor] = Cell(.text("\(series.name) Size"))
                    for row in 0..<series.values.count {
                        let bVal = (series.bubbleSizes != nil && row < series.bubbleSizes!.count)
                            ? series.bubbleSizes![row] : 1.0
                        sheet[row + 2, colCursor] = Cell(.number(bVal))
                    }
                    colCursor += 1
                }
            }
        } else {
            for (row, category) in chart.categories.enumerated() {
                sheet[row + 2, 1] = Cell(.text(category))
            }
            for (column, series) in chart.series.enumerated() {
                sheet[1, column + 2] = Cell(.text(series.name))
                for (row, value) in series.values.enumerated() {
                    sheet[row + 2, column + 2] = Cell(.number(value))
                }
            }
        }
        do {
            return try Workbook(sheets: [sheet]).data(
                deterministicTimestamps: deterministicTimestamps, limits: limits
            )
        } catch let error as OfficeError {
            throw error
        } catch {
            throw .invalidArchive("Cannot encode chart workbook: \(error)")
        }
    }

}
