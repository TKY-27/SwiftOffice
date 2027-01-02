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
        let columns = chart.series.reduce(1) { $0 + ($1.xValues == nil ? 1 : 2) }
        let rows = chart.series.reduce(chart.categories.count) { max($0, $1.values.count, $1.xValues?.count ?? 0) }
        guard columns <= CellAddress.maxColumn, rows < CellAddress.maxRow,
              rows + 1 <= SecurityLimits.standard.maxXMLNodeCount / columns else {
            tooLarge = true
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
        var attrs = attributes
        attrs["svg:width"] = ODFXML.formatPoints(width)
        attrs["svg:height"] = ODFXML.formatPoints(height)
        let title = [chart.title, name, chart.series.first?.name].compactMap { $0 }.first { !$0.isEmpty } ?? "Chart"
        guard let kind = ODFChartCodec.chartClass(chart.kind) else {
            report?.warn("ODF_CHART_AS_PICTURE", "This chart type becomes a picture. Its data cannot be edited.")
            return imageFrame(bytes, name: title, attributes: attrs)
        }
        charts.append(ODFChartCodec.document(chart, kind: kind, width: width, height: height, theme: theme, report: report))
        let path = "Object \(charts.count)"
        let preview = "ObjectReplacements/" + path
        mediaEntries.append(ODFMediaEntry(path: preview, mediaType: "image/png", data: bytes))
        func link(_ tag: String, _ href: String) -> XMLElement {
            XMLElement(odfName: tag, ["xlink:href": href, "xlink:type": "simple", "xlink:show": "embed", "xlink:actuate": "onLoad"])
        }
        return XMLElement(odfName: "draw:frame", attrs, elements: [
            link("draw:object", "./" + path), link("draw:image", preview), .odfText("svg:title", [:], title)
        ])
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

extension ODFPictures {
    func sheetObjects(in table: SwiftOfficeCore.XMLElement, sheets: [Worksheet],
                      report: ConversionIssues) throws(OfficeError) -> [WorksheetDrawing] {
        var result: [WorksheetDrawing] = []
        var pending = table.elementChildren.reversed().map { ($0, nil as CellAddress?) }
        var nextRow = 1, row = 1, column = 1
        while let (node, anchor) = pending.popLast() {
            if node.localName != "frame" {
                var origin = anchor
                switch node.localName {
                case "table-row":
                    row = nextRow
                    column = 1
                    nextRow = min(CellAddress.maxRow + 1, row + min(try ODFRepeats.tableCopies(node), CellAddress.maxRow))
                case "table-cell", "covered-table-cell":
                    origin = try? CellAddress(row: row, column: column)
                    column = min(CellAddress.maxColumn + 1, column + min(try ODFRepeats.tableCopies(node), CellAddress.maxColumn))
                case "table": continue
                default: break
                }
                pending.append(contentsOf: node.elementChildren.reversed().map { ($0, origin) })
                continue
            }
            let frame = ODFPlacement(node, x: 0, y: 0).frame
            let content: WorksheetDrawing.Content
            if let chart = try chart(node, sheets: sheets) {
                content = .chart(chart)
            } else {
                if node.firstChild(localName: "object") != nil { report.dropped("Embedded objects") }
                guard let href = node.firstChild(localName: "image")?.attribute(localName: "href"),
                      let bytes = try data(href) else {
                    if node.firstChild(localName: "image") != nil { report.dropped("Worksheet pictures") }
                    continue
                }
                content = .picture(ImageAsset(data: bytes))
            }
            let from = anchor ?? CellAddress(uncheckedRow: 1, column: 1)
            result.append(WorksheetDrawing(from: from, fromOffset: frame.origin, size: frame.size,
                                           content: content, isAuthored: true, isAbsoluteAnchor: anchor == nil))
        }
        return result
    }
}
