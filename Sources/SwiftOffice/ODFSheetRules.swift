import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

private typealias Element = SwiftOfficeCore.XMLElement

enum ODFSheetRules {
    private static let comparisons: [(DataValidation.Operator, String)] = [
        (.lessThanOrEqual, "<="), (.greaterThanOrEqual, ">="), (.notEqual, "!="), (.notEqual, "<>"),
        (.equal, "="), (.lessThan, "<"), (.greaterThan, ">")
    ]
    private static let tests: [DataValidation.ValidationType: String] = [
        .whole: "whole-number", .decimal: "decimal-number", .date: "date", .time: "time"
    ]

    private static func formula(_ raw: String) -> String { String(OpenFormulaConverter.toOpenFormula(raw, forStorage: true).dropFirst(4)) }

    private static func condition(_ op: DataValidation.Operator?, _ values: [String], prefix: String) -> String? {
        guard let first = values.first, !first.isEmpty else { return nil }
        if let symbol = comparisons.first(where: { $0.0 == op })?.1 {
            return prefix + "()" + symbol + first
        }
        guard values.count == 2, !values[1].isEmpty else { return nil }
        return prefix + (op == .notBetween ? "-is-not-between(" : "-is-between(") + first + ";" + values[1] + ")"
    }

    private static func arguments(_ raw: String, _ function: String) -> String? {
        guard raw.hasPrefix(function + "("), raw.hasSuffix(")") else { return nil }
        return String(raw.dropFirst(function.count + 1).dropLast())
    }

    private static func parseCondition(_ raw: String, prefix: String) -> (DataValidation.Operator, [String])? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(prefix) {
            let comparison = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            for (op, symbol) in comparisons where comparison.hasPrefix(symbol) {
                let value = String(comparison.dropFirst(symbol.count))
                return (op, [OpenFormulaConverter.toExcelFormula(value)])
            }
        }
        for name in ["between", "not-between", "notbetween"] {
            let call = prefix.isEmpty ? name : String(prefix.dropLast(2)) + "-is-" + name
            if let args = arguments(text, call) {
                let values = ODFXML.split(args, separator: ";")
                let parts = values.count == 2 ? values : ODFXML.split(args, separator: ",")
                guard parts.count == 2 else { return nil }
                return (name == "between" ? .between : .notBetween, parts.map { OpenFormulaConverter.toExcelFormula($0) })
            }
        }
        return nil
    }

    private static func validationTest(_ rule: DataValidation) -> String? {
        let first = rule.formula1 ?? ""
        if rule.type == .list {
            let list: String
            if first.hasPrefix("\"") && first.hasSuffix("\"") {
                let parts = first.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
                list = parts.map { "\"" + $0 + "\"" }.joined(separator: ";")
            } else { list = formula(first) }
            return list.isEmpty ? nil : "cell-content-is-in-list(" + list + ")"
        }
        if rule.type == .custom { return formula(first).isEmpty ? nil : "is-true-formula(" + formula(first) + ")" }
        let values = [rule.formula1, rule.formula2].compactMap { $0 }.map(formula)
        if rule.type == .textLength { return condition(rule.operator, values, prefix: "cell-content-text-length") }
        guard let type = tests[rule.type] else { return nil }
        let test = "cell-content-is-" + type + "()"
        guard !values.isEmpty else { return test }
        return condition(rule.operator, values, prefix: "cell-content").map { test + " and " + $0 }
    }

    static func validation(_ rule: DataValidation, name: String, sheet: String) -> SwiftOfficeCore.XMLElement? {
        guard let origin = rule.ranges.first?.start else { return nil }
        var attrs = ["table:name": name, "table:allow-empty-cell": String(rule.allowsBlank),
                     "table:base-cell-address": OpenFormulaConverter.formatODFSheetName(sheet) + "." + origin.description]
        if rule.type != .none {
            guard let test = validationTest(rule) else { return nil }
            attrs["table:condition"] = "of:" + test
        }
        if rule.type == .list { attrs["table:display-list"] = "unsorted" }
        func message(_ type: String, _ title: String?, _ text: String?, _ show: Bool) -> Element {
            var properties = ["table:display": String(show)]
            properties["table:title"] = title
            if type == "error" { properties["table:message-type"] = rule.errorStyle.rawValue }
            let paragraphs = text.map { [Element.odfText("text:p", [:], $0)] } ?? []
            return Element(odfName: "table:" + type + "-message", properties, elements: paragraphs)
        }
        return Element(odfName: "table:content-validation", attrs, elements: [
            message("help", rule.promptTitle, rule.prompt, rule.showsInputMessage),
            message("error", rule.errorTitle, rule.error, rule.showsErrorMessage)
        ])
    }

    static func validation(_ node: SwiftOfficeCore.XMLElement, ranges: [CellRange]) -> DataValidation? {
        let help = node.firstChild(localName: "help-message"), error = node.firstChild(localName: "error-message")
        func message(_ node: Element?) -> String? {
            guard let node, !ODFXML.paragraphs(in: node).isEmpty else { return nil }
            return ODFXML.paragraphs(in: node).map(\.textContent).joined(separator: "\n")
        }
        var rule = DataValidation(
            ranges: ranges, type: .none, allowsBlank: node.attribute(localName: "allow-empty-cell") != "false",
            showsInputMessage: help?.attribute(localName: "display") == "true",
            showsErrorMessage: error?.attribute(localName: "display") == "true",
            errorStyle: error?.attribute(localName: "message-type").flatMap(DataValidation.ErrorStyle.init(rawValue:)) ?? .stop,
            promptTitle: help?.attribute(localName: "title"), prompt: message(help),
            errorTitle: error?.attribute(localName: "title"), error: message(error)
        )
        guard var text = node.attribute(localName: "condition") else { return rule }
        if text.hasPrefix("of:") { text.removeFirst(3) }
        if let list = arguments(text, "cell-content-is-in-list") {
            rule.type = .list
            if list.hasPrefix("\"") {
                rule.formula1 = "\"" + ODFXML.split(list, separator: ";").map {
                    String($0.trimmingCharacters(in: .whitespaces).dropFirst().dropLast())
                }.joined(separator: ",") + "\""
            } else { rule.formula1 = OpenFormulaConverter.toExcelFormula(list) }
        } else if let value = arguments(text, "is-true-formula") {
            rule.type = .custom
            rule.formula1 = OpenFormulaConverter.toExcelFormula(value)
        } else {
            var prefix = "cell-content()"
            if text.hasPrefix("cell-content-text-length") {
                rule.type = .textLength
                prefix = "cell-content-text-length()"
            } else if let test = tests.first(where: { text.hasPrefix("cell-content-is-" + $0.value + "()") }) {
                rule.type = test.key
                guard let rest = text.range(of: " and ") else { return rule }
                text = String(text[rest.upperBound...])
            } else { rule.type = .decimal }
            guard let (op, values) = parseCondition(text, prefix: prefix) else { return nil }
            rule.operator = op
            rule.formula1 = values.first
            rule.formula2 = values.dropFirst().first
        }
        return rule
    }
}

struct ODFRuleSpan {
    let range: CellRange
    var validation: String?
    var map: SwiftOfficeCore.XMLElement?
}

struct ODFActiveRules {
    private let spans: [ODFRuleSpan]
    private var pending: ArraySlice<Int>
    private var active: [Int] = []
    private var nextChange = 1
    private var remaining = SecurityLimits.standard.maxXMLNodeCount / 4
    private var bands: [Band] = []

    private struct Band {
        let end: Int
        var validation: String?
        var maps: [Element] = []
        var styles: [String?: String] = [:]

        mutating func apply(to cell: inout Element, registry: inout ODFWriterRegistry, remaining: inout Int) {
            if let validation { cell[attribute: "table:content-validation-name"] = validation }
            guard !maps.isEmpty else { return }
            let base = cell.attribute(localName: "style-name")
            if styles[base] == nil {
                remaining -= maps.count
                guard remaining >= 0 else { return }
                styles[base] = registry.mappedStyle(base, maps: maps)
            }
            cell[attribute: "table:style-name"] = styles[base]
        }
    }

    init(_ spans: [ODFRuleSpan]) {
        self.spans = spans
        pending = spans.indices.sorted { spans[$0].range.start.row < spans[$1].range.start.row }[...]
    }

    private mutating func update(_ row: Int) {
        active.removeAll { spans[$0].range.end.row < row }
        while let index = pending.first, spans[index].range.start.row <= row {
            active.append(index)
            pending = pending.dropFirst()
        }
        nextChange = pending.first.map { spans[$0].range.start.row } ?? Int.max
        var changes: [Int: [Int]] = [1: []]
        for index in active {
            let range = spans[index].range
            nextChange = min(nextChange, range.end.row + 1)
            changes[range.start.column, default: []].append(index)
            changes[range.end.column + 1, default: []].append(index)
        }
        bands.removeAll(keepingCapacity: true)
        var open: Set<Int> = []
        let boundaries = changes.keys.sorted()
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            for index in changes[start] ?? [] {
                if spans[index].range.start.column == start { open.insert(index) } else { open.remove(index) }
            }
            remaining -= open.count
            guard remaining >= 0 else { return }
            var band = Band(end: end)
            for index in open.sorted() { // Preserve rule priority across overlapping ranges.
                if let validation = spans[index].validation { band.validation = validation }
                if let map = spans[index].map { band.maps.append(map) }
            }
            bands.append(band)
        }
    }

    /// A band keeps its style mappings until a rule starts or ends, even across thousands of rows.
    mutating func apply(to node: inout SwiftOfficeCore.XMLElement, row: Int, registry: inout ODFWriterRegistry) {
        guard remaining >= 0 else { return }
        if row >= nextChange { update(row) }
        defer {
            if remaining < 0 {
                registry.report?.warn("ODF_CONTENT_DROPPED", "Some validation and conditional style mappings exceeded the worksheet limit.")
            }
        }
        guard remaining >= 0, !bands.isEmpty else { return }
        var cells: [XMLChild] = []
        var index = 0, column = 1
        var source = node.elementChildren[...]
        while index < bands.count {
            let original = source.popFirst()
            let limit = original.map { column + (Int($0.attribute(localName: "number-columns-repeated") ?? "") ?? 1) }
                ?? bands[index].end
            while column < limit {
                var cell = original ?? Element(odfName: "table:table-cell", [:])
                let end = index < bands.count ? min(limit, bands[index].end) : limit
                if index < bands.count {
                    bands[index].apply(to: &cell, registry: &registry, remaining: &remaining)
                    guard remaining >= 0 else { return }
                    if end == bands[index].end { index += 1 }
                }
                if original == nil || end < limit {
                    remaining -= 1
                    guard remaining >= 0 else { return }
                }
                if original == nil || cell.attribute(localName: "number-columns-repeated") != nil {
                    cell[attribute: "table:number-columns-repeated"] = end - column > 1 ? String(end - column) : nil
                }
                cells.append(.element(cell))
                column = end
            }
        }
        cells += source.map(XMLChild.element)
        node.children = cells
    }
}

extension ODFSheetRules {
    static func formats(_ sheet: Worksheet, spans: inout [ODFRuleSpan],
                        registry: inout ODFWriterRegistry) -> [SwiftOfficeCore.XMLElement] {
        var formats: [Element] = []
        for rule in sheet.conditionalFormats.sorted(by: { $0.priority < $1.priority }) {
            guard let origin = rule.ranges.first?.start else { continue }
            let base = OpenFormulaConverter.formatODFSheetName(sheet.name) + "." + origin.description
            let child: Element
            switch rule.type {
            case .expression, .cellIs:
                let values = rule.formulas.map(formula)
                let test: String
                let value: String
                if rule.type == .expression, let first = values.first, !first.isEmpty {
                    test = "is-true-formula(" + first + ")"
                    value = "formula-is(" + first + ")"
                } else if let comparison = condition(rule.operator, values, prefix: "cell-content") {
                    test = comparison
                    value = comparison.replacingOccurrences(of: "cell-content()", with: "")
                        .replacingOccurrences(of: "cell-content-is-", with: "")
                } else { registry.dropped("Unsupported conditional formulas"); continue }
                let style = registry.conditionalStyle(rule.style ?? CellStyle())
                let map = Element(odfName: "style:map", [
                    "style:condition": "of:" + test, "style:apply-style-name": style, "style:base-cell-address": base
                ])
                for range in rule.ranges { spans.append(ODFRuleSpan(range: range, map: map)) }
                child = Element(odfName: "calcext:condition", [
                    "calcext:apply-style-name": style, "calcext:base-cell-address": base, "calcext:value": value
                ])
            case .colorScale:
                let colors = rule.colorScaleColors
                let entries = colors.enumerated().map { index, color -> Element in
                    let type = index == 0 ? "minimum" : index == colors.count - 1 ? "maximum" : "percentile"
                    return Element(odfName: "calcext:color-scale-entry", [
                        "calcext:type": type, "calcext:value": type == "percentile" ? "50" : "0",
                        "calcext:color": registry.theme.resolveColor(color)?.hexDescription ?? "#000000"
                    ])
                }
                child = Element(odfName: "calcext:color-scale", [:], elements: entries)
            case .dataBar:
                let color = rule.colorScaleColors.first?.hexString ?? "638EC6"
                child = Element(odfName: "calcext:data-bar", ["calcext:positive-color": "#" + color], elements: [
                    Element(odfName: "calcext:formatting-entry", ["calcext:type": "minimum"]),
                    Element(odfName: "calcext:formatting-entry", ["calcext:type": "maximum"])
                ])
            default: registry.dropped("Unsupported conditional formatting rules"); continue
            }
            let attrs = ["calcext:target-range-address": ODFXML.addresses(rule.ranges, sheet: sheet.name)]
            formats.append(Element(odfName: "calcext:conditional-format", attrs, elements: [child]))
        }
        return formats.isEmpty ? [] : [Element(odfName: "calcext:conditional-formats", [:], elements: formats)]
    }

    private struct RuleKey: Hashable {
        let type: ConditionalFormatRule.RuleType
        let comparison: DataValidation.Operator?
        let formulas: [String]
        let style: CellStyle?
    }

    static func readFormats(_ table: SwiftOfficeCore.XMLElement, maps: [(SwiftOfficeCore.XMLElement, [CellRange])],
                            catalog: ODFStyleCatalog, sheet: inout Worksheet, report: ConversionIssues) {
        var origins: [RuleKey: Set<CellAddress>] = [:]
        func add(_ entry: Element, _ ranges: [CellRange]) {
            guard !ranges.isEmpty else { report.dropped("Conditional formatting ranges"); return }
            var rule = ConditionalFormatRule(ranges: ranges, type: .cellIs, priority: sheet.conditionalFormats.count + 1)
            switch entry.localName {
            case "color-scale":
                rule.type = .colorScale
                rule.colorScaleColors = entry.elementChildren.compactMap {
                    ODFXML.normalizeHexColor($0.attribute(localName: "color")).map(OfficeColor.hex)
                }
            case "data-bar":
                rule.type = .dataBar
                if let color = ODFXML.normalizeHexColor(entry.attribute(localName: "positive-color")), color != "638EC6" {
                    rule.colorScaleColors = [.hex(color)]
                    report.formatting("Custom Excel data bar colors")
                }
            case "condition", "map":
                let style = entry.attribute(localName: "apply-style-name")
                rule.style = catalog.resolve(styleName: style, family: "table-cell").cellStyle
                var text = entry.attribute(localName: "value") ?? entry.attribute(localName: "condition") ?? ""
                if text.hasPrefix("of:") { text.removeFirst(3) }
                if let body = arguments(text, "is-true-formula") ?? arguments(text, "formula-is") {
                    rule.type = .expression
                    rule.formulas = [OpenFormulaConverter.toExcelFormula(body)]
                } else if let (op, values) = parseCondition(text, prefix: entry.localName == "map" ? "cell-content()" : "") {
                    rule.operator = op
                    rule.formulas = values
                } else { report.dropped("Conditional formatting condition"); return }
                let key = RuleKey(type: rule.type, comparison: rule.operator, formulas: rule.formulas, style: rule.style)
                let origin = ranges[0].start
                if entry.localName == "map", origins[key]?.contains(origin) == true { return }
                origins[key, default: []].insert(origin)
            default: report.dropped("Unsupported conditional formatting rules"); return
            }
            sheet.conditionalFormats.append(rule)
        }
        for node in table.firstChild(localName: "conditional-formats")?.elementChildren ?? [] {
            let raw = node.attribute(localName: "target-range-address") ?? ""
            let ranges = ODFXML.split(raw, separator: " ").compactMap { ODFXML.range($0)?.range }
            for entry in node.elementChildren { add(entry, ranges) }
        }
        for (map, ranges) in maps { add(map, ranges) }
    }
}

extension ODFWriterRegistry {
    mutating func conditionalStyle(_ style: CellStyle) -> String {
        if let existing = conditionalStyles[style] { return existing }
        let name = "Conditional\(conditionalStyles.count + 1)"
        conditionalStyles[style] = name
        var base = style
        base.numberFormat = nil
        let key = internCellStyle(base)
        let nodes = key.flatMap { key in autoStyles.last { $0.attribute(localName: "name") == key }?.elementChildren } ?? []
        var attrs = ["style:family": "table-cell", "style:name": name]
        if let format = style.numberFormat, format != "General", !format.isEmpty {
            let dataName = name + "Format"
            if let formats = ODFNumberFormats.dataStyles(for: format, name: dataName) {
                sharedStyles += formats
                attrs["style:data-style-name"] = dataName
            } else { report?.formatting("Custom conditional number formats") }
        }
        sharedStyles.append(Element(odfName: "style:style", attrs, elements: nodes))
        return name
    }

    fileprivate mutating func mappedStyle(_ base: String?, maps: [Element]) -> String {
        var style = base.flatMap { name in autoStyles.last { $0.attribute(localName: "name") == name } }
            ?? Element(odfName: "style:style", ["style:family": "table-cell"])
        style.children += maps.map(XMLChild.element)
        if let known = mappedStyles[style] { return known }
        let name = "Mapped\(mappedStyles.count + 1)"
        mappedStyles[style] = name
        style[attribute: "style:name"] = name
        autoStyles.append(style)
        return name
    }
}

struct ODFRuleAssociations {
    private var names: [String] = []
    private var validations: [String: [CellRange]] = [:]
    private var styles: [String: [CellRange]] = [:]
    private var styleOrder: [String] = []

    mutating func record(_ cell: SwiftOfficeCore.XMLElement, style: String?,
                         row: Int, column: Int, rows: Int, columns: Int) {
        let name = cell.attribute(localName: "content-validation-name")
        guard name != nil || style != nil, row <= CellAddress.maxRow, column <= CellAddress.maxColumn else { return }
        let start = CellAddress(uncheckedRow: row, column: column)
        let end = CellAddress(uncheckedRow: min(row + rows - 1, CellAddress.maxRow),
                              column: min(column + columns - 1, CellAddress.maxColumn))
        func append(to ranges: inout [CellRange]) {
            if let last = ranges.last, last.start.row == row, last.end.row == end.row, last.end.column + 1 == column {
                ranges.removeLast()
                ranges.append(CellRange(uncheckedStart: last.start, end: end))
            } else { ranges.append(CellRange(uncheckedStart: start, end: end)) }
            if ranges.count > 1 {
                let a = ranges[ranges.count - 2], b = ranges[ranges.count - 1]
                if a.start.column == b.start.column, a.end.column == b.end.column, a.end.row + 1 == b.start.row {
                    ranges.removeLast(2)
                    ranges.append(CellRange(uncheckedStart: a.start, end: b.end))
                }
            }
        }
        if let name {
            if validations[name] == nil { names.append(name) }
            append(to: &validations[name, default: []])
        }
        if let style {
            if styles[style] == nil { styleOrder.append(style) }
            append(to: &styles[style, default: []])
        }
    }

    func apply(_ table: SwiftOfficeCore.XMLElement, validations definitions: [String: SwiftOfficeCore.XMLElement],
               catalog: ODFStyleCatalog, sheet: inout Worksheet, limit: Int, report: ConversionIssues) {
        for name in names {
            if let node = definitions[name], let rule = ODFSheetRules.validation(node, ranges: validations[name] ?? []) {
                sheet.dataValidations.append(rule)
            } else { report.dropped("Data validation condition") }
        }
        // Charge the expanded range lists, not the cells that shared each style.
        var remaining = limit
        var maps: [Element: [CellRange]] = [:]
        var order: [Element] = []
        styles: for name in styleOrder {
            guard let ranges = styles[name], let style = catalog.stylesByKey["table-cell|" + name] else { continue }
            for map in style.maps {
                guard ranges.count <= remaining else {
                    report.dropped("Additional conditional style mappings beyond the worksheet limit")
                    break styles
                }
                remaining -= ranges.count
                if maps[map] == nil { order.append(map) }
                maps[map, default: []] += ranges
            }
        }
        let ordered = order.map { ($0, maps[$0] ?? []) }
        ODFSheetRules.readFormats(table, maps: ordered, catalog: catalog, sheet: &sheet, report: report)
    }
}
