import Foundation
import SwiftOfficeCore

/// A workbook that was opened. Elements that were read from it can go back only into itself: references to its theme and
/// palette, and extensions that this library does not know, mean something else or nothing in another one. A sheet that
/// moves to another workbook takes the parts of its shapes from `package`.
final class SpreadsheetImport: Sendable {
    let package: OPCPackage
    /// The colors that `theme` and `indexed` stand for.
    let theme: [String]
    let indexed: [String]
    /// Those with which the file was opened, for parts that are read later.
    let limits: SecurityLimits

    init(package: OPCPackage, theme: [String], indexed: [String], limits: SecurityLimits) {
        (self.package, self.theme, self.indexed, self.limits) = (package, theme, indexed, limits)
    }
}

/// What a rule was read from. Saving changes in its elements what differs between the rule and `read`, and nothing else.
final class ConditionalFormatSource: Sendable {
    let home: SpreadsheetImport
    /// Tells a rule from another one that says the same. A copy has the number of the original.
    let id: UUID
    let main: ConditionalFormatElement?
    /// `x14:cfRule`: the rule itself, or the addition to a data bar.
    let extended: ConditionalFormatElement?
    let read: ConditionalFormatRule

    init(
        home: SpreadsheetImport, id: UUID = UUID(), main: ConditionalFormatElement?, extended: ConditionalFormatElement?,
        read: ConditionalFormatRule
    ) {
        (self.home, self.id, self.main, self.extended, self.read) = (home, id, main, extended, read)
    }
}

/// A value that neither `==` nor JSON sees.
struct Untracked<Value: Sendable>: Sendable, Hashable {
    var value: Value?

    static func == (_: Self, _: Self) -> Bool { true }
    func hash(into _: inout Hasher) {}
}

extension SwiftOfficeCore.XMLElement {
    /// This element with the attributes and children changed that differ between `old` and `new`, which are generated in the
    /// same way. All others stay as they are. `nested` names the children to look into instead of replacing them, with the
    /// order inside.
    func applying(
        _ old: Self, _ new: Self, order: [String: Int], nested: [String: [String: Int]] = [:]
    ) -> Self {
        var result = self
        for name in (old.attributes + new.attributes).map(\.name) where old[attribute: name] != new[attribute: name] {
            result[attribute: name] = new[attribute: name]
        }
        for name in order.keys {
            let (before, after) = (old.children(localName: name), new.children(localName: name))
            guard before != after else { continue }
            var replacement = after
            let own = children(localName: name)
            if own.count == after.count, before.count == after.count, own.count > 1 {
                replacement = own.indices.map { before[$0] == after[$0] ? own[$0] : after[$0] }
            } else if let inner = nested[name], let own = own.first {
                let empty = Self(own.name)
                let merged = own.applying(before.first ?? empty, after.first ?? empty, order: inner)
                replacement = merged.elementChildren.isEmpty && merged.attributes.isEmpty ? [] : [merged]
            }
            result.replaceAllOrderedChildren(name, with: replacement, order: order)
        }
        return result
    }
}

extension ConditionalFormatRule {
    static let elementOrder = [
        "formula": 10, "f": 11, "colorScale": 20, "dataBar": 30, "iconSet": 40, "dxf": 50, "extLst": 60
    ]
    /// Those that only some types may have.
    private static let typeAttributes: Set<String> = [
        "operator", "text", "rank", "percent", "bottom", "aboveAverage", "stdDev", "equalAverage", "timePeriod", "activePresent"
    ]

    /// Stricter than `==`, which cannot see all that the file says about a rule.
    func isUnchanged(from original: Self) -> Bool { self == original && source.value?.id == original.source.value?.id }

    /// The element that the rule was read from with what changed since, or a new one.
    fileprivate func updated(
        _ element: SwiftOfficeCore.XMLElement?, from read: Self?, by generate: (Self) throws -> SwiftOfficeCore.XMLElement
    ) throws -> SwiftOfficeCore.XMLElement {
        let new = try generate(self)
        guard var element, let read else { return new }
        var old = try generate(read)
        if type != read.type {
            // Nothing of the old type stays, also if it was no use there.
            element.attributes.removeAll { Self.typeAttributes.contains($0.name) }
            element.children = element.children(localName: "extLst").map { .element($0) }
            old = SwiftOfficeCore.XMLElement(element.name)
        }
        return element.applying(old, new, order: Self.elementOrder, nested: ["colorScale": ["cfvo": 10, "color": 20]])
    }

    /// `cfRule` without the number of its style and the link to the extension.
    fileprivate func mainElement() throws -> SwiftOfficeCore.XMLElement {
        var children = xmlFormulas.map { SwiftOfficeCore.XMLElement("formula", text: $0) }
        switch type {
        case .colorScale where colorScaleColors.count >= 2: children.append(try colorScaleElement(isExtended: false))
        case .dataBar: children.append(try details?.graphic ?? DataBarStyle.standardElement())
        case .iconSet: children.append(details?.graphic ?? IconSetFormat.standardElement)
        default: break
        }
        return SwiftOfficeCore.XMLElement("cfRule", [("type", xmlType)] + xmlAttributes(isExtended: false), elements: children)
    }

    /// `x14:cfRule` without its look.
    fileprivate func extendedElement() throws -> SwiftOfficeCore.XMLElement {
        let isIndependent = details?.isExtended == true
        var attributes = [("type", xmlType)] + (isIndependent ? xmlAttributes(isExtended: true) : [])
        var children: [SwiftOfficeCore.XMLElement] = []
        if let formula = details?.activeFormula {
            attributes.append(("activePresent", "1"))
            children = [SwiftOfficeCore.XMLElement("xm:f", text: ExcelNameNormalizer.qualifyFormulaForXML(formula))]
        } else if isIndependent {
            children = xmlFormulas.map { SwiftOfficeCore.XMLElement("xm:f", text: $0) }
        }
        if isIndependent, type == .colorScale { children.append(try colorScaleElement(isExtended: true)) }
        if let graphic = details?.extendedGraphic { children.append(graphic) }
        if let id = details?.id { attributes.append(("id", id)) }
        return SwiftOfficeCore.XMLElement("x14:cfRule", attributes, elements: children)
    }
}

extension Worksheet {
    /// Puts all rules into the main part and the extension of the sheet.
    func writeConditionalFormats(into root: inout SwiftOfficeCore.XMLElement, styles: inout SpreadsheetStyles) throws {
        var main = ConditionalFormatContainers(isExtended: false), extended = ConditionalFormatContainers(isExtended: true)
        var links = ConditionalFormatLinks(taken: conditionalFormats.compactMap { $0.details?.id })
        let order = ConditionalFormatRule.elementOrder
        for rule in conditionalFormats where !rule.ranges.isEmpty {
            let source = rule.source.value.flatMap { styles.owns($0.home) ? $0 : nil }
            let keepsLook = source.map { $0.read.style == rule.style && $0.read.format == rule.format } ?? false
            if rule.details?.isExtended == true {
                var element = try rule.updated(source?.extended?.rule, from: source?.read) { try $0.extendedElement() }
                var look = keepsLook ? source?.extended?.rule.firstChild(localName: "dxf")
                    : try rule.style.map { try styles.dxfElement(for: $0, format: rule.format) }
                look?.name = "x14:dxf"
                element.replaceAllOrderedChildren("dxf", with: look.map { [$0] } ?? [], order: order)
                extended.add(element, of: rule, from: source?.extended)
                continue
            }
            var element = try rule.updated(source?.main?.rule, from: source?.read) { try $0.mainElement() }
            if let style = rule.style {
                element[attribute: "dxfId"] = String(try styles.dxfID(for: style, format: rule.format))
            } else if !keepsLook {
                element[attribute: "dxfId"] = nil
            }
            let link = rule.details?.id.map { links.unique($0) }
            if let link, rule.details?.extendedGraphic != nil {
                var addition = try rule.updated(source?.extended?.rule, from: source?.read) { try $0.extendedElement() }
                if link != rule.details?.id { addition[attribute: "id"] = link }
                extended.add(addition, of: rule, from: source?.extended)
            }
            if ConditionalFormatExtension.link(of: element) != link { element = ConditionalFormatExtension.linking(element, to: link) }
            main.add(element, of: rule, from: source?.main)
        }

        root.replaceAllOrderedChildren("conditionalFormatting", with: main.result().elements, order: SpreadsheetSchemaOrder.worksheet)
        let additions = extended.result().elements
        let ext = additions.isEmpty ? nil : SwiftOfficeCore.XMLElement(
            "ext", ConditionalFormatExtension.namespaces + [("uri", ConditionalFormatExtension.uri)],
            elements: [SwiftOfficeCore.XMLElement("x14:conditionalFormattings", elements: additions)]
        )
        Self.replaceExtension(ConditionalFormatExtension.uri, with: ext, in: &root)
    }

    /// Pivot tables name their rules by priority.
    func updateRulesOfPivotTables(on part: String, original: Worksheet, package: inout OPCPackage) throws {
        let rules = Dictionary(conditionalFormats.map { ($0.source.value?.id, $0) }, uniquingKeysWith: { first, _ in first })
        var priorities: [String: Int?] = [:]
        for old in original.conditionalFormats where old.details?.isForPivotTable == true {
            let rule = old.source.value.flatMap { rules[$0.id] }
            priorities[String(old.priority)] = .some(rule?.details?.isForPivotTable == true ? rule?.priority : nil)
        }
        for link in package.relationships(for: part) where !link.isExternal && link.type.hasSuffix("/pivotTable") {
            let path = OPCPackage.resolveTarget(link.target, relativeTo: part)
            guard let old = try package.xmlPart(path)?.root, let new = old.withPriorities(priorities), new != old else { continue }
            try package.setXMLPart(
                path, contentType: package.contentType(forPart: path), document: SwiftOfficeCore.XMLDocument(root: new)
            )
        }
    }
}

extension SwiftOfficeCore.XMLElement {
    /// A part of a pivot table with new numbers for its conditional formats. `nil` if none of them is left in it.
    fileprivate func withPriorities(_ priorities: [String: Int?]) -> Self? {
        var copy = self
        if localName == "conditionalFormat", let old = self[attribute: "priority"], let new = priorities[old] {
            guard let new else { return nil }
            copy[attribute: "priority"] = String(new)
        }
        copy.children = children.compactMap { child in
            guard case .element(let inner) = child else { return child }
            return inner.withPriorities(priorities).map { .element($0) }
        }
        let count = copy.elementChildren.count
        guard localName == "conditionalFormats", count != elementChildren.count else { return copy }
        copy[attribute: "count"] = String(count)
        return count == 0 ? nil : copy
    }
}

/// Gives every data bar an `id` of its own, also one whose addition is missing. It must not get that of another bar.
private struct ConditionalFormatLinks {
    private let taken: Set<String>
    private var used: Set<String> = []
    private var number = 0

    init(taken: [String]) { self.taken = Set(taken.map { $0.lowercased() }) }

    /// `id`, or for a copy a new one. Counting gives the same file every time.
    mutating func unique(_ id: String) -> String {
        if used.insert(id.lowercased()).inserted { return id }
        var next: String
        repeat {
            number += 1
            let digits = String(number, radix: 16, uppercase: true)
            next = "{5F0FF1CE-0000-4000-8000-" + String(repeating: "0", count: 12 - digits.count) + digits + "}"
        } while taken.contains(next.lowercased())
        return next
    }
}
