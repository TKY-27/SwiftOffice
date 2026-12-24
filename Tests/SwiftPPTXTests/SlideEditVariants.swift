import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

/// Files that programs write in another way than the plain fixture of the random edits.
enum SlideEditVariant: CaseIterable {
    case plain
    /// ISO/IEC 29500 Strict namespaces.
    case strict
    /// The workbook has another number in B3 and one more row than the chart.
    case stale
    /// 3-D columns with an axis into the depth.
    case solid
    /// A second chart, with number 17, shows the same workbook.
    case shared
    /// The categories are days.
    case dates
    /// A formula names the column of the first series, in lower case.
    case formula

    /// Cells that must stay as they are, because the chart does not show them or a formula needs them.
    var fixedCells: [String] {
        switch self {
        case .stale: ["2/cell/B3", "2/cell/A4", "2/cell/B4", "2/cell/C4"]
        case .formula: ["2/cell/B1"]
        default: []
        }
    }

    func deck() throws -> Presentation {
        var sheet = ChartWorkbookTests.sheet, backup = ChartWorkbookTests.backup
        switch self {
        case .stale:
            sheet = sheet.replacingOccurrences(of: "<v>2</v>", with: "<v>777</v>").replacingOccurrences(of: "<row r=\"8\">", with: """
            <row r="4"><c r="A4" t="inlineStr"><is><t>Mar</t></is></c><c r="B4"><v>888</v></c><c r="C4"><v>999</v></c></row><row r="8">
            """)
        case .dates:
            sheet = sheet.replacingOccurrences(of: "<c r=\"A2\" t=\"s\"><v>3</v>", with: "<c r=\"A2\"><v>37261</v>")
                .replacingOccurrences(of: "<c r=\"A3\" t=\"s\"><v>4</v>", with: "<c r=\"A3\"><v>37262</v>")
        case .formula: backup = backup.replacingOccurrences(of: "SUM(A4:A9)", with: "SUM(Table1[north])")
        default: break
        }
        return try ChartWorkbookTests.deck(sheet: sheet, backup: backup, chart: chart)
    }

    private func chart(_ xml: String) -> String {
        switch self {
        case .stale:
            ["A", "B", "C"].reduce(xml) { $0.replacingOccurrences(of: "$\($1)$2:$\($1)$3", with: "$\($1)$2:$\($1)$4") }
        case .solid: ChartWorkbookTests.solid(xml)
        case .dates: ChartWorkbookTests.dates(xml)
        default: xml
        }
    }

    /// Changes that concern the package around the chart.
    func finish(_ package: inout OPCPackage) throws {
        let slide = "/ppt/slides/slide1.xml", chart = ChartWorkbookTests.chartPath, second = "/ppt/charts/chart7.xml"
        if self == .shared {
            let root = try #require(package.partData(chart))
            package.setBinaryPart(second, contentType: OPCContentTypes.chart, data: root)
            package.relationshipsByPart[second] = package.relationships(for: chart)
            package.addRelationship(from: slide, type: OPCRelationshipTypes.chart, target: "../charts/chart7.xml", preferredId: "rId77")
            let xml = String(decoding: try #require(package.partData(slide)), as: UTF8.self)
            let pattern = "<p:graphicFrame>(?:(?!</p:graphicFrame>).)*<c:chart .*?</p:graphicFrame>"
            let frame = try #require(xml.range(of: pattern, options: .regularExpression))
            let copy = xml[frame].replacingOccurrences(of: "id=\"2\"", with: "id=\"17\"")
                .replacingOccurrences(of: "r:id=\"[^\"]*\"", with: "r:id=\"rId77\"", options: .regularExpression)
            var both = xml
            both.insert(contentsOf: copy, at: frame.upperBound)
            package.setBinaryPart(slide, data: Data(both.utf8))
        }
        guard self == .strict else { return }
        let address = "http://schemas\\.openxmlformats\\.org/(presentationml|drawingml|officeDocument)/2006/"
        func strict(_ text: String) -> String {
            text.replacingOccurrences(of: address, with: "http://purl.oclc.org/ooxml/$1/", options: .regularExpression)
                .replacingOccurrences(of: "/extended-properties", with: "/extendedProperties")
        }
        for path in package.partPaths where path.hasSuffix(".xml") {
            guard let data = package.partData(path) else { continue }
            package.setBinaryPart(path, data: Data(strict(String(decoding: data, as: UTF8.self)).utf8))
        }
        for (part, relationships) in package.relationshipsByPart {
            package.relationshipsByPart[part] = relationships.map {
                OPCRelationship(id: $0.id, type: strict($0.type), target: $0.target, isExternal: $0.isExternal)
            }
        }
    }
}

/// The rules of the ECMA-376 schema that an edit can break. Office repairs or refuses a file that breaks one.
enum ChartStructure {
    /// Children of a series that only some kinds have, and the order of all.
    private static let order = [
        "idx", "order", "tx", "spPr", "invertIfNegative", "pictureOptions", "marker", "explosion", "dPt", "dLbls", "trendline",
        "errBars", "cat", "xVal", "val", "yVal", "shape", "smooth", "bubbleSize", "bubble3D", "extLst"
    ]
    private static let special: [String: Set<String>] = [
        "bar": ["invertIfNegative", "pictureOptions", "trendline", "errBars", "shape"],
        "line": ["marker", "trendline", "errBars", "smooth"],
        "area": ["pictureOptions", "trendline", "errBars"], "pie": ["explosion"], "doughnut": ["explosion"], "radar": ["marker"],
        "scatter": ["marker", "trendline", "errBars", "smooth"], "bubble": ["invertIfNegative", "trendline", "errBars", "bubble3D"]
    ]
    private static let positions: [String: Set<String>] = [
        "bar": ["ctr", "inBase", "inEnd", "outEnd"], "line": ["b", "ctr", "l", "r", "t"], "scatter": ["b", "ctr", "l", "r", "t"],
        "pie": ["bestFit", "ctr", "inEnd", "outEnd"], "bubble": ["b", "ctr", "l", "r", "t"]
    ]

    static func problems(in root: SwiftOfficeCore.XMLElement) -> [String] {
        guard let chart = root.firstChild(localName: "chart"), let area = chart.firstChild(localName: "plotArea") else {
            return ["no plot area"]
        }
        var result: [String] = []
        let axes = area.elementChildren.filter { $0.localName.hasSuffix("Ax") }.compactMap {
            $0.firstChild(localName: "axId")?[attribute: "val"]
        }
        let plots = area.elementChildren.filter { $0.localName.hasSuffix("Chart") }
        var numbers: [String] = [], used: Set<String> = []
        for plot in plots {
            let name = plot.localName, isSolid = name.contains("3D")
            let kind = String(name.replacingOccurrences(of: "3D", with: "").dropLast(5))
            let ids = plot.children(localName: "axId").compactMap { $0[attribute: "val"] }
            let count = ["pie", "doughnut"].contains(kind) ? 0...0 : !isSolid ? 2...2 : kind == "line" ? 3...3 : 2...3
            if !count.contains(ids.count) { result.append("\(name) has \(ids.count) axes") }
            result += ids.filter { !axes.contains($0) }.map { "no axis \($0)" }
            used.formUnion(ids)
            var allowed = (special[kind] ?? []).union(["idx", "order", "tx", "spPr", "dPt", "dLbls", "extLst"])
            allowed.formUnion(["scatter", "bubble"].contains(kind) ? ["xVal", "yVal"] : ["cat", "val"])
            if kind == "bubble" { allowed.insert("bubbleSize") }
            let stacks = plot.firstChild(localName: "grouping")?[attribute: "val"]?.lowercased().contains("stacked") == true
            for series in plot.children(localName: "ser") {
                let names = series.elementChildren.map(\.localName), ranks = names.compactMap(order.firstIndex)
                if ranks != ranks.sorted() || ranks.count != names.count { result.append("order \(names)") }
                result += names.filter { !allowed.contains($0) }.map { "\($0) in \(name)" }
                numbers.append(series.firstChild(localName: "idx")?[attribute: "val"] ?? "none")
                for labels in series.children(localName: "dLbls") {
                    let place = labels.firstChild(localName: "dLblPos")?[attribute: "val"]
                    let places = isSolid && kind != "pie" ? [] : (positions[kind] ?? []).subtracting(stacks ? ["outEnd"] : [])
                    if let place, !places.contains(place) { result.append("label at \(place) in \(name)") }
                }
            }
        }
        if Set(axes) != used { result.append("unused axes") }
        if Set(numbers).count != numbers.count || numbers.contains(where: { UInt32($0) == nil }) { result.append("numbers \(numbers)") }
        if chart.firstChild(localName: "view3D") != nil, !plots.contains(where: { $0.localName.contains("3D") }) { result.append("view3D") }
        return result
    }
}
