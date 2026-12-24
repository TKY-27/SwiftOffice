import Foundation
import SwiftOfficeCore

extension Workbook {
    /// The tables and pivot tables of a sheet with the styles they name.
    func tableAreas(of sheet: Worksheet, styles: TableStyleSheet) -> [TableStyleArea] {
        sheet.tables.compactMap { Self.area(of: $0, styles: styles) } + pivotAreas(of: sheet, styles: styles)
    }

    private static func area(of table: SpreadsheetTable, styles: TableStyleSheet) -> TableStyleArea? {
        let info = table.sourceTableElement?.firstChild(localName: "tableStyleInfo")
        // Tables built in code are saved with this style and row stripes.
        guard table.sourceTableElement == nil || info != nil,
              let style = styles[name: info == nil ? "TableStyleMedium2" : info?[attribute: "name"] ?? ""] else { return nil }
        func shows(_ part: String) -> Bool { SpreadsheetXML.flag(info?[attribute: part]) }
        return TableStyleArea(
            range: table.range.normalized,
            style: style,
            headerRows: table.hasHeaderRow ? 1 : 0,
            hasTotalRow: table.hasTotalsRow,
            showsFirstColumn: shows("showFirstColumn"),
            showsLastColumn: shows("showLastColumn"),
            showsRowStripes: info == nil || shows("showRowStripes"),
            showsColumnStripes: shows("showColumnStripes")
        )
    }

    private func pivotAreas(of sheet: Worksheet, styles: TableStyleSheet) -> [TableStyleArea] {
        guard let source, let path = source.path(of: sheet) else { return [] }
        return source.package.relationships(for: path).filter { !$0.isExternal && $0.type.hasSuffix("/pivotTable") }
            .compactMap { relationship in
                guard let part = try? SpreadsheetXML.path(relationship, from: path),
                      let root = (try? source.package.xmlPart(part, limits: source.limits))?.root else { return nil }
                return Self.area(ofPivot: root, styles: styles)
            }
    }

    private static func area(ofPivot root: SwiftOfficeCore.XMLElement, styles: TableStyleSheet) -> TableStyleArea? {
        let info = root.firstChild(localName: "pivotTableStyleInfo")
        guard let name = info?[attribute: "name"], let style = styles[name: name],
              let location = root.firstChild(localName: "location"),
              let reference = location[attribute: "ref"],
              let range = try? CellRange(reference.contains(":") ? reference : "\(reference):\(reference)") else { return nil }
        func shows(_ part: String) -> Bool { SpreadsheetXML.flag(info?[attribute: part]) }
        let items = root.firstChild(localName: "rowItems")?.children(localName: "i") ?? []
        let headerRows = max(0, min(range.rowCount - 1, location[attribute: "firstDataRow"].flatMap(Int.init) ?? 1))
        var area = TableStyleArea(
            range: range, style: style, headerRows: headerRows,
            hasTotalRow: items.last?[attribute: "t"] == "grand" && range.rowCount > headerRows + 1,
            showsFirstColumn: shows("showRowHeaders"), showsLastColumn: shows("showLastColumn"),
            showsRowStripes: shows("showRowStripes"), showsColumnStripes: shows("showColStripes")
        )
        area.showsHeaderRows = shows("showColHeaders")
        // Rows that head or sum up a group. The innermost field has neither.
        let innermost = (root.firstChild(localName: "rowFields")?.children(localName: "field").count ?? 0) - 1
        for (index, item) in items.prefix(range.rowCount - headerRows).enumerated() {
            let level = item[attribute: "r"].flatMap(Int.init) ?? 0
            let isGroup = level + item.children(localName: "x").count - 1 < innermost
            switch item[attribute: "t"] {
            case nil, "data": if isGroup, area.showsFirstColumn {
                area.rowRegions[range.start.row + headerRows + index] = level == 0 ? .firstRowSubheading : .secondRowSubheading
            }
            case "grand", "blank": break
            default: area.rowRegions[range.start.row + headerRows + index] = level == 0 ? .firstSubtotalRow : .secondSubtotalRow
            }
        }
        return area
    }
}
