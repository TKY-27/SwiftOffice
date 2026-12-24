import Foundation
import SwiftOfficeCore

/// What a file says about a conditional format beyond the properties of `ConditionalFormatRule`.
struct ConditionalFormatDetails: Sendable, Hashable, Codable {
    static let attributeNames = ["stopIfTrue", "timePeriod", "stdDev", "equalAverage"]

    /// Those of `attributeNames` that are not at their default.
    var attributes: [String: String] = [:]
    /// The `dataBar` or `iconSet` element.
    var graphic: SwiftOfficeCore.XMLElement?
    /// This element in the extension for Excel 2010 and later, which these versions prefer.
    var extendedGraphic: SwiftOfficeCore.XMLElement?
    /// Connects the two.
    var id: String?
    /// The rule stands only in the extension, because Excel 2007 could not show it.
    var isExtended = false
}

extension ConditionalFormatRule {
    /// The cell that relative references are written for: the corner of the area around all ranges.
    var origin: CellAddress? {
        guard let first = ranges.first else { return nil }
        return ranges.dropFirst().reduce(first.normalized) { $0.boundingUnion(with: $1) }.start
    }

    var stopsIfTrue: Bool { SpreadsheetXML.flag(details?.attributes["stopIfTrue"]) }

    /// The formula that Excel writes, and needs, for a rule about text, blanks, errors or dates.
    var standardFormula: String? {
        guard let cell = origin?.description else { return nil }
        let literal = "\"" + (text ?? "").replacingOccurrences(of: "\"", with: "\"\"") + "\""
        switch type {
        case .blanks: return "LEN(TRIM(\(cell)))=0"
        case .notBlanks: return "LEN(TRIM(\(cell)))>0"
        case .containsErrors: return "ISERROR(\(cell))"
        case .notContainsErrors: return "NOT(ISERROR(\(cell)))"
        case .timePeriod: return Self.formula(forPeriod: details?.attributes["timePeriod"] ?? "today", of: cell)
        case .containsText, .notContainsText, .beginsWith, .endsWith:
            guard text?.isEmpty == false else { return nil }
        default: return nil
        }
        switch type {
        case .containsText: return "NOT(ISERROR(SEARCH(\(literal),\(cell))))"
        case .notContainsText: return "ISERROR(SEARCH(\(literal),\(cell)))"
        case .beginsWith: return "LEFT(\(cell),LEN(\(literal)))=\(literal)"
        default: return "RIGHT(\(cell),LEN(\(literal)))=\(literal)"
        }
    }

    private static func formula(forPeriod period: String, of cell: String) -> String? {
        func month(_ offset: String) -> String {
            let day = offset.isEmpty ? "TODAY()" : "EDATE(TODAY(),\(offset))"
            return "AND(MONTH(\(cell))=MONTH(\(day)),YEAR(\(cell))=YEAR(\(day)))"
        }
        let age = "TODAY()-ROUNDDOWN(\(cell),0)", distance = "ROUNDDOWN(\(cell),0)-TODAY()", weekday = "WEEKDAY(TODAY())"
        switch period {
        case "today": return "FLOOR(\(cell),1)=TODAY()"
        case "yesterday": return "FLOOR(\(cell),1)=TODAY()-1"
        case "tomorrow": return "FLOOR(\(cell),1)=TODAY()+1"
        case "last7Days": return "AND(TODAY()-FLOOR(\(cell),1)<=6,FLOOR(\(cell),1)<=TODAY())"
        case "lastWeek": return "AND(\(age)>=(\(weekday)),\(age)<(\(weekday)+7))"
        case "thisWeek": return "AND(\(age)<=\(weekday)-1,\(distance)<=7-\(weekday))"
        case "nextWeek": return "AND(\(distance)>(7-\(weekday)),\(distance)<(15-\(weekday)))"
        case "lastMonth": return month("0-1")
        case "thisMonth": return month("")
        case "nextMonth": return month("0+1")
        default: return nil
        }
    }

    /// The formula, relative to `origin`, that is TRUE where the rule applies. `nil` for rules that compare the cells of
    /// their ranges with each other.
    var condition: String? {
        func clean(_ formula: String) -> String {
            let text = ExcelNameNormalizer.stripXMLQualification(formula.trimmingCharacters(in: .whitespacesAndNewlines))
            return text.hasPrefix("=") ? String(text.dropFirst()) : text
        }
        // Some files have empty formulas before the one that counts.
        let own = formulas.map(clean).filter { !$0.isEmpty }
        switch type {
        case .expression: return own.first
        case .cellIs:
            guard let cell = origin?.description, let first = own.first else { return nil }
            func compare(_ sign: String) -> String { "\(cell)\(sign)(\(first))" }
            switch self.operator ?? .equal {
            case .equal: return compare("=")
            case .notEqual: return compare("<>")
            case .lessThan: return compare("<")
            case .lessThanOrEqual: return compare("<=")
            case .greaterThan: return compare(">")
            case .greaterThanOrEqual: return compare(">=")
            case .between, .notBetween:
                guard own.count > 1 else { return nil }
                // The limits can stand in any order.
                let upwards = "AND(\(cell)>=(\(first)),\(cell)<=(\(own[1])))"
                let downwards = "AND(\(cell)>=(\(own[1])),\(cell)<=(\(first)))"
                return self.operator == .between ? "OR(\(upwards),\(downwards))" : "NOT(OR(\(upwards),\(downwards)))"
            }
        case .containsText, .notContainsText, .beginsWith, .endsWith:
            // Rules made in code can have the text to look for as a formula.
            if text == nil, let first = own.first, case .string(let needle)? = try? FormulaParser().parse(first) {
                var rule = self
                rule.text = needle
                return rule.standardFormula
            }
            return own.first ?? standardFormula
        case .blanks, .notBlanks, .containsErrors, .notContainsErrors, .timePeriod: return own.first ?? standardFormula
        case .duplicateValues, .uniqueValues, .top10, .aboveAverage, .colorScale, .dataBar, .iconSet: return nil
        }
    }
}

extension SwiftOfficeCore.XMLElement {
    /// With digits instead of references to the theme, so that a sheet keeps its colors in another workbook.
    func withResolvedColors(theme: [String]) -> Self {
        var copy = self
        if self[attribute: "theme"] != nil, let hex = SpreadsheetStyles.resolveColor(self, theme: theme)?.hexString {
            copy.attributes.removeAll { ["theme", "tint"].contains($0.name) }
            copy[attribute: "rgb"] = "FF" + hex
        }
        copy.children = children.map { child in
            if case .element(let inner) = child { .element(inner.withResolvedColors(theme: theme)) } else { child }
        }
        return copy
    }
}

extension ColorScaleStop {
    /// `cfvo`. The extension has the value in an element instead of an attribute.
    init?(_ node: SwiftOfficeCore.XMLElement) {
        guard let kind = node[attribute: "type"].flatMap(Kind.init) else { return nil }
        self.init(kind: kind, value: node[attribute: "val"] ?? node.firstChild(localName: "f")?.textContent)
    }
}

// MARK: - Rules in the Extension for Excel 2010 and Later

enum ConditionalFormatExtension {
    static let uri = "{78C0D931-6437-407d-A8EE-F0AAD7539E65}"
    private static let linkURI = "{B025F937-C7B1-47D3-B67F-A62EFF666E3E}"
    private static let namespaces = [("xmlns:x14", SparklineXMLCodec.x14Namespace), ("xmlns:xm", SparklineXMLCodec.xmNamespace)]

    struct Rule {
        let node: SwiftOfficeCore.XMLElement
        let ranges: [CellRange]
        /// The namespaces in effect inside `node`.
        let scope: [String: String]

        var id: String? { node[attribute: "id"] }
    }

    static func rules(in root: SwiftOfficeCore.XMLElement) -> [Rule] {
        var result: [Rule] = []
        for list in root.children(localName: "extLst") {
            for ext in list.children(localName: "ext") {
                for formats in ext.children(localName: "conditionalFormattings") {
                    for format in formats.children(localName: "conditionalFormatting") {
                        let ranges = SpreadsheetXML.parseSqref(format.firstChild(localName: "sqref")?.textContent)
                        let ancestors = [root, list, ext, formats, format]
                        for node in format.children(localName: "cfRule") where !ranges.isEmpty {
                            let scope = (ancestors + [node]).reduce(into: [String: String]()) { $0 = $1.scope(in: $0) }
                            result.append(Rule(node: node, ranges: ranges, scope: scope))
                        }
                    }
                }
            }
        }
        return result
    }

    /// The `id` that connects a rule of the main part with one of the extension.
    static func link(of rule: SwiftOfficeCore.XMLElement) -> String? {
        rule.firstChild(localName: "extLst")?.children(localName: "ext").lazy
            .compactMap { $0.firstChild(localName: "id")?.textContent.trimmingCharacters(in: .whitespacesAndNewlines) }.first
    }

    static func linkElement(id: String) -> SwiftOfficeCore.XMLElement {
        let link = SwiftOfficeCore.XMLElement("x14:id", text: id)
        return SwiftOfficeCore.XMLElement("extLst", elements: [
            SwiftOfficeCore.XMLElement("ext", [namespaces[0], ("uri", linkURI)], elements: [link])
        ])
    }

    /// The `ext` element with those rules that need it.
    static func element(for rules: [ConditionalFormatRule], styles: inout SpreadsheetStyles) throws -> SwiftOfficeCore.XMLElement? {
        var formats: [SwiftOfficeCore.XMLElement] = []
        for rule in rules where !rule.ranges.isEmpty {
            guard let details = rule.details, details.isExtended || details.extendedGraphic != nil else { continue }
            var attributes = [("type", rule.xmlType)]
            var children: [SwiftOfficeCore.XMLElement] = []
            if details.isExtended {
                attributes += rule.xmlAttributes
                children = rule.xmlFormulas.map { SwiftOfficeCore.XMLElement("xm:f", text: $0) }
                if rule.type == .colorScale {
                    children.append(try rule.colorScaleElement(isExtended: true))
                }
            }
            if let id = details.id { attributes.append(("id", id)) }
            if let graphic = details.extendedGraphic { children.append(graphic) }
            if details.isExtended, let style = rule.style {
                var format = try styles.dxfElement(for: style)
                format.name = "x14:dxf"
                children.append(format)
            }
            formats.append(SwiftOfficeCore.XMLElement("x14:conditionalFormatting", elements: [
                SwiftOfficeCore.XMLElement("x14:cfRule", attributes, elements: children),
                SwiftOfficeCore.XMLElement("xm:sqref", text: SpreadsheetXML.formatSqref(rule.ranges))
            ]))
        }
        guard !formats.isEmpty else { return nil }
        return SwiftOfficeCore.XMLElement("ext", namespaces + [("uri", uri)], elements: [
            SwiftOfficeCore.XMLElement("x14:conditionalFormattings", elements: formats)
        ])
    }
}
