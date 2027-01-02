import Foundation
import SwiftOfficeCore
import SwiftXLSX

private typealias Element = SwiftOfficeCore.XMLElement

enum ODFSheetSettings {
    static func document(_ sheets: [Worksheet]) -> SwiftOfficeCore.XMLDocument? {
        var tables: [Element] = []
        for sheet in sheets {
            guard let pane = sheet.freezePane else { continue }
            let x = pane.frozenColumns, y = pane.frozenRows
            func item(_ name: String, _ value: Int, _ type: String = "int") -> Element {
                .odfText("config:config-item", ["config:name": name, "config:type": type], String(value))
            }
            tables.append(Element(odfName: "config:config-item-map-entry", ["config:name": sheet.name], elements: [
                item("HorizontalSplitMode", x > 0 ? 2 : 0, "short"), item("VerticalSplitMode", y > 0 ? 2 : 0, "short"),
                item("HorizontalSplitPosition", x), item("VerticalSplitPosition", y),
                item("PositionRight", x), item("PositionBottom", y)
            ]))
        }
        guard !tables.isEmpty else { return nil }
        let map = Element(odfName: "config:config-item-map-named", ["config:name": "Tables"], elements: tables)
        let entry = Element(odfName: "config:config-item-map-entry", [:], elements: [map])
        let views = Element(odfName: "config:config-item-map-indexed", ["config:name": "Views"], elements: [entry])
        let set = Element(odfName: "config:config-item-set", ["config:name": "ooo:view-settings"], elements: [views])
        let attributes = [
            "xmlns:office": ODFNamespaces.office, "office:version": "1.3",
            "xmlns:config": "urn:oasis:names:tc:opendocument:xmlns:config:1.0", "xmlns:ooo": "http://openoffice.org/2004/office"
        ]
        return SwiftOfficeCore.XMLDocument(root: Element(odfName: "office:document-settings", attributes, elements: [
            Element(odfName: "office:settings", [:], elements: [set])
        ]))
    }

    static func panes(_ root: SwiftOfficeCore.XMLElement) -> [String: WorksheetFreezePane] {
        var result: [String: WorksheetFreezePane] = [:]
        var pending = [root]
        while let node = pending.popLast() {
            guard node.localName == "config-item-map-entry", let name = node.attribute(localName: "name") else {
                pending += node.elementChildren
                continue
            }
            var values: [String: Int] = [:]
            for item in node.elementChildren where item.localName == "config-item" {
                if let key = item.attribute(localName: "name") { values[key] = Int(item.textContent) }
            }
            let x = values["HorizontalSplitMode"] == 2 ? values["HorizontalSplitPosition"] ?? values["PositionRight"] ?? 0 : 0
            let y = values["VerticalSplitMode"] == 2 ? values["VerticalSplitPosition"] ?? values["PositionBottom"] ?? 0 : 0
            if x > 0 || y > 0 {
                result[name] = WorksheetFreezePane(frozenRows: min(y, CellAddress.maxRow - 1),
                                                   frozenColumns: min(x, CellAddress.maxColumn - 1))
            }
        }
        return result
    }

    static func printName(_ name: String) -> Bool { ["_xlnm.print_area", "print_area"].contains(name.lowercased()) }

    static func printRanges(_ sheet: Worksheet, report: ConversionIssues?) -> String? {
        let kept = sheet.keptNames.first { printName($0.attribute(localName: "name") ?? "") }
        guard let formula = sheet.definedNames.first(where: { printName($0.key) })?.value ?? kept?.textContent else { return nil }
        let tokens = ODFXML.split(formula, separator: ",")
        let ranges = tokens.compactMap { token -> CellRange? in
            let address = String(token.split(separator: "!").last ?? "").trimmingCharacters(in: .whitespaces)
            if let single = try? CellAddress(address) { return CellRange(uncheckedStart: single, end: single) }
            return try? CellRange(address)
        }
        guard ranges.count == tokens.count else {
            report?.warn("ODF_CONTENT_DROPPED", "The print area could not be converted. Printing may include other cells.")
            return nil
        }
        return ODFXML.addresses(ranges, sheet: sheet.name)
    }

    static func readPrintRanges(_ node: SwiftOfficeCore.XMLElement, sheet: inout Worksheet, report: ConversionIssues) {
        guard let raw = node.attribute(localName: "print-ranges") else { return }
        let tokens = ODFXML.split(raw, separator: " ")
        let ranges = tokens.compactMap { ODFXML.range($0)?.range }
        guard ranges.count == tokens.count, !ranges.isEmpty else { report.dropped("Print ranges"); return }
        let name = OpenFormulaConverter.formatExcelSheetName(sheet.name)
        func absolute(_ cell: CellAddress) -> String { "$\(CellAddress.columnName(for: cell.column))$\(cell.row)" }
        sheet.definedNames["_xlnm.Print_Area"] = ranges.map {
            name + "!" + absolute($0.start) + ":" + absolute($0.end)
        }.joined(separator: ",")
    }
}

extension ODFXML {
    static func addresses(_ ranges: [CellRange], sheet: String) -> String {
        let name = OpenFormulaConverter.formatODFSheetName(sheet)
        return ranges.map { "\(name).\($0.start):.\($0.end)" }.joined(separator: " ")
    }

    static func split(_ raw: String, separator: Character) -> [String] {
        var quoted: Character?
        var depth = 0
        var values: [String] = []
        var start = raw.startIndex
        for index in raw.indices {
            let ch = raw[index]
            if ch == quoted {
                quoted = nil
            } else if quoted == nil {
                if ch == "'" || ch == "\"" {
                    quoted = ch
                } else if ch == "(" {
                    depth += 1
                } else if ch == ")" {
                    depth -= 1
                } else if depth == 0 && ch == separator {
                    if index != start { values.append(String(raw[start..<index])) }
                    start = raw.index(after: index)
                }
            }
        }
        if start < raw.endIndex { values.append(String(raw[start...])) }
        return values
    }
}
