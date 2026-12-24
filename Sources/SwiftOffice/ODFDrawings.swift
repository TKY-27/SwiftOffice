import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement

extension ODFWriterRegistry {
    func dropped(_ kind: String) {
        report?.warn("ODF_CONTENT_DROPPED", "\(kind) cannot be written to OpenDocument.")
    }

    mutating func imageFrame(
        _ bytes: Data, name: String?, attributes: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        var children = [XMLElement(odfName: "draw:image", [
            "xlink:href": registerImage(bytes), "xlink:type": "simple", "xlink:show": "embed", "xlink:actuate": "onLoad"
        ])]
        if let name, !name.isEmpty { children.append(.odfText("svg:title", [:], name)) }
        return XMLElement(odfName: "draw:frame", attributes, elements: children)
    }

    mutating func chartFrame(
        _ chart: OfficeChart, width: Double, height: Double, name: String?, attributes: [String: String]
    ) -> SwiftOfficeCore.XMLElement? {
        let longest = max(width, height)
        guard width.isFinite, height.isFinite, width > 0, height > 0, longest <= 100_000 else {
            dropped("Chart with invalid dimensions")
            return nil
        }
        let size = OfficeSize.pt(width: width, height: height)
        let element = ChartElement(chart, frame: OfficeFrame(origin: .zero, size: size))
        let page = OfficePage(size: size, elements: [.chart(element)], theme: theme)
        // Limit the bitmap independently of the dimensions in the source document.
        let scale = min(2, 1_600 / longest)
        guard let bytes = try? page.export(.png(scale: scale)) else {
            dropped("Unrenderable chart")
            return nil
        }
        report?.warn("ODF_CHART_AS_PICTURE", "Charts become pictures. Their data and links cannot be edited in the picture.")
        var attrs = attributes
        attrs["svg:width"] = ODFXML.formatPoints(width)
        attrs["svg:height"] = ODFXML.formatPoints(height)
        let title = [chart.title, name, chart.series.first?.name].compactMap { $0 }.first { !$0.isEmpty } ?? "Chart"
        return imageFrame(bytes, name: title, attributes: attrs)
    }

    mutating func sheetDrawings(_ drawings: [WorksheetDrawing], on sheet: Worksheet) -> [SwiftOfficeCore.XMLElement] {
        var frames: [XMLElement] = []
        for object in drawings {
            let start = sheetPosition(object.from, offset: object.fromOffset, sheet: sheet)
            let end = object.to.map { sheetPosition($0, offset: object.toOffset, sheet: sheet) }
            let w = object.size?.width.points ?? ((end?.x ?? start.x) - start.x)
            let h = object.size?.height.points ?? ((end?.y ?? start.y) - start.y)
            let attrs = [
                "svg:x": ODFXML.formatPoints(start.x), "svg:y": ODFXML.formatPoints(start.y),
                "svg:width": ODFXML.formatPoints(max(1, w)), "svg:height": ODFXML.formatPoints(max(1, h))
            ]
            let name = object.altText ?? object.name
            switch object.content {
            case .chart(let chart):
                if let frame = chartFrame(chart, width: w, height: h, name: name, attributes: attrs) {
                    frames.append(frame)
                }
            case .picture(let image):
                if object.crop != .none { dropped("Worksheet picture cropping") }
                frames.append(imageFrame(image.data, name: name, attributes: attrs))
            }
        }
        return frames.isEmpty ? [] : [XMLElement(odfName: "table:shapes", [:], elements: frames)]
    }

    private func sheetPosition(_ anchor: CellAddress, offset: OfficePoint, sheet: Worksheet) -> (x: Double, y: Double) {
        // Match the column widths emitted by the ODS writer without walking a million empty rows.
        var x = Double(anchor.column - 1) * 48 + offset.x.points
        var y = Double(anchor.row - 1) * 15 + offset.y.points
        for (col, width) in sheet.columnWidths where col < anchor.column && !sheet.hiddenColumns.contains(col) {
            x += width * 7 - 48
        }
        for (row, height) in sheet.rowHeights where row < anchor.row && !sheet.hiddenRows.contains(row) { y += height - 15 }
        x -= Double(sheet.hiddenColumns.lazy.filter { $0 < anchor.column }.count) * 48
        y -= Double(sheet.hiddenRows.lazy.filter { $0 < anchor.row }.count) * 15
        return (x, y)
    }
}
