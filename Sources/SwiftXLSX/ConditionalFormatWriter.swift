import Foundation
import SwiftOfficeCore

/// The colors that `theme` and `indexed` mean in the workbook that an element comes from.
struct ImportedColors: Sendable, Hashable {
    let theme: [String]
    let indexed: [String]
}

/// The XML that a rule was read from. Saving changes in it what differs between the rule and `read`, and nothing else.
final class ConditionalFormatSource: Sendable {
    struct Place: Sendable {
        let rule: SwiftOfficeCore.XMLElement
        /// The `conditionalFormatting` element without its rules, and its number on the sheet.
        let container: SwiftOfficeCore.XMLElement
        let number: Int
        /// The namespaces in effect around the container.
        let scope: [String: String]
    }

    let main: Place?
    /// In the extension for Excel 2010 and later.
    let extended: Place?
    let colors: ImportedColors
    let read: ConditionalFormatRule

    init(main: Place?, extended: Place?, colors: ImportedColors, read: ConditionalFormatRule) {
        (self.main, self.extended, self.colors, self.read) = (main, extended, colors, read)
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
        for name in Set((old.attributes + new.attributes).map(\.name)) where old[attribute: name] != new[attribute: name] {
            result[attribute: name] = new[attribute: name]
        }
        for name in Set((old.elementChildren + new.elementChildren).map(\.localName)) {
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

    func withoutChildren(_ name: String) -> Self {
        var copy = self
        copy.children.removeAll { if case .element(let child) = $0 { child.localName == name } else { false } }
        return copy
    }

    /// Whether this element or one inside has the prefix.
    func uses(_ prefix: String) -> Bool {
        self.prefix == prefix || elementChildren.contains { $0.uses(prefix) }
    }
}

extension ConditionalFormatRule {
    static let elementOrder = [
        "formula": 10, "f": 10, "colorScale": 20, "dataBar": 30, "iconSet": 40, "dxf": 50, "extLst": 60
    ]

    /// The element that a rule was read from, with what changed since.
    fileprivate static func updated(
        _ element: SwiftOfficeCore.XMLElement, from old: SwiftOfficeCore.XMLElement, to new: SwiftOfficeCore.XMLElement
    ) -> SwiftOfficeCore.XMLElement {
        element.applying(old, new, order: elementOrder, nested: ["colorScale": ["cfvo": 10, "color": 20]])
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
        let list = root.firstChild(localName: "extLst")
        let oldExtension = list?.children(localName: "ext").first { ConditionalFormatExtension.isOwn($0) }
        let oldFormats = oldExtension?.firstChild(localName: "conditionalFormattings")
        let mainScope = root.scope(in: [:])
        let newExtension = SwiftOfficeCore.XMLElement(
            "ext", ConditionalFormatExtension.namespaces + [("uri", ConditionalFormatExtension.uri)]
        )
        let around = oldFormats == nil ? [root, newExtension] : [root, list, oldExtension, oldFormats].compactMap(\.self)
        let extendedScope = around.reduce(into: [String: String]()) { $0 = $1.scope(in: $0) }

        var main = ConditionalFormatContainers(), extended = ConditionalFormatContainers()
        var links = ConditionalFormatLinks(taken: conditionalFormats.compactMap { $0.details?.id })
        for rule in conditionalFormats where !rule.ranges.isEmpty {
            let source = rule.source.value.flatMap { styles.owns($0.colors) ? $0 : nil }
            let keepsLook = source.map { $0.read.style == rule.style && $0.read.format == rule.format } ?? false
            let isMoved = source.map { $0.read.ranges != rule.ranges } ?? true
            var link: String?

            if rule.details?.isExtended == true || rule.details?.extendedGraphic != nil {
                var element = try rule.extendedElement()
                if let old = source?.extended, let read = source?.read {
                    element = ConditionalFormatRule.updated(old.element(in: extendedScope), from: try read.extendedElement(), to: element)
                }
                if rule.details?.isExtended == true, !keepsLook {
                    var look = try rule.style.map { try styles.dxfElement(for: $0, format: rule.format) }
                    look?.name = "x14:dxf"
                    element.replaceAllOrderedChildren("dxf", with: look.map { [$0] } ?? [], order: ConditionalFormatRule.elementOrder)
                }
                var isWritten = false
                if rule.details?.isExtended != true, let id = rule.details?.id {
                    let result = links.link(id, to: element, ranges: rule.ranges)
                    (link, isWritten) = (result.id, result.isWritten)
                    if result.id != id { element[attribute: "id"] = result.id }
                }
                if !isWritten {
                    extended.append(element, of: rule, from: source?.extended, isMoved: isMoved, scope: extendedScope)
                }
            }
            guard rule.details?.isExtended != true else { continue }
            var element = try rule.mainElement()
            let old = source?.main
            if let old, let read = source?.read {
                element = ConditionalFormatRule.updated(old.element(in: mainScope), from: try read.mainElement(), to: element)
            }
            if let style = rule.style {
                element[attribute: "dxfId"] = String(try styles.dxfID(for: style, format: rule.format))
            } else if !keepsLook {
                element[attribute: "dxfId"] = nil
            }
            if let link, old == nil || link != rule.details?.id { element = ConditionalFormatExtension.linking(element, to: link) }
            main.append(element, of: rule, from: old, isMoved: isMoved, scope: mainScope)
        }

        root.replaceAllOrderedChildren(
            "conditionalFormatting", with: main.elements, order: SpreadsheetSchemaOrder.worksheet
        )
        var formats = oldFormats ?? SwiftOfficeCore.XMLElement("x14:conditionalFormattings")
        formats.children = extended.elementsInOldOrder.map { .element($0) }
        var ext = oldExtension ?? newExtension
        ext.replaceOrderedChild("conditionalFormattings", with: formats, order: [:])
        Self.replaceExtension(ConditionalFormatExtension.uri, with: formats.children.isEmpty ? nil : ext, in: &root)
    }
}

extension ConditionalFormatSource.Place {
    /// The rule, ready for a place with other namespaces around it.
    fileprivate func element(in scope: [String: String]) -> SwiftOfficeCore.XMLElement {
        fits(scope) ? rule : rule.detached(from: container.scope(in: self.scope))
    }

    /// Prefixes mean the same in `scope`, which can have more of them.
    fileprivate func fits(_ scope: [String: String]) -> Bool { self.scope.allSatisfy { scope[$0.key] == $0.value } }
}

/// The `conditionalFormatting` elements of one place. Neighbors from the same element stay together.
private struct ConditionalFormatContainers {
    private var items: [(number: Int?, element: SwiftOfficeCore.XMLElement)] = []

    var elements: [SwiftOfficeCore.XMLElement] { items.map(\.element) }

    /// Rules of the main part and independent ones can alternate in the extension.
    var elementsInOldOrder: [SwiftOfficeCore.XMLElement] {
        let sorted = items.enumerated().sorted {
            ($0.element.number ?? .max, $0.offset) < ($1.element.number ?? .max, $1.offset)
        }
        return sorted.map(\.element.element)
    }

    mutating func append(
        _ rule: SwiftOfficeCore.XMLElement, of model: ConditionalFormatRule, from old: ConditionalFormatSource.Place?, isMoved: Bool,
        scope: [String: String]
    ) {
        let isExtended = rule.localName != rule.name || old.map { $0.container.firstChild(localName: "sqref") != nil } ?? false
        var container = old.map { $0.fits(scope) ? $0.container : $0.container.detached(from: $0.scope) }
            ?? SwiftOfficeCore.XMLElement(
                isExtended ? "x14:conditionalFormatting" : "conditionalFormatting",
                model.details?.isForPivotTable == true ? [("pivot", "1")] : []
            )
        if isMoved {
            let area = SpreadsheetXML.formatSqref(model.ranges)
            if isExtended {
                let element = SwiftOfficeCore.XMLElement(container.firstChild(localName: "sqref")?.name ?? "xm:sqref", text: area)
                container.replaceAllOrderedChildren("sqref", with: [element], order: ["sqref": 10, "extLst": 20])
            } else {
                container[attribute: "sqref"] = area
            }
        }
        let number = isMoved ? nil : old?.number
        if let number, let last = items.indices.last, items[last].number == number,
           items[last].element.withoutChildren("cfRule") == container {
            let end = items[last].element.children.lastIndex {
                if case .element(let child) = $0 { child.localName == "cfRule" } else { false }
            }
            items[last].element.children.insert(.element(rule), at: (end ?? -1) + 1)
            return
        }
        container.children.insert(.element(rule), at: 0)
        let inside = container.scope(in: scope)
        for (declaration, namespace) in ConditionalFormatExtension.namespaces {
            let prefix = String(declaration.dropFirst("xmlns:".count))
            if inside[prefix] != namespace, container.uses(prefix) { container[attribute: declaration] = namespace }
        }
        items.append((old?.number, container))
    }
}

/// Gives every pair of a data bar and its addition an `id` of its own.
private struct ConditionalFormatLinks {
    private var taken: Set<String>
    private var used: [String: (element: SwiftOfficeCore.XMLElement, ranges: [CellRange])] = [:]

    init(taken: [String]) { self.taken = Set(taken.map { $0.lowercased() }) }

    /// `isWritten`: the same addition already stands in the extension.
    mutating func link(
        _ id: String, to element: SwiftOfficeCore.XMLElement, ranges: [CellRange]
    ) -> (id: String, isWritten: Bool) {
        guard let other = used[id.lowercased()] else {
            used[id.lowercased()] = (element, ranges)
            return (id, false)
        }
        if other.element == element, other.ranges == ranges { return (id, true) }
        // Counting on from the old one gives the same file every time.
        let head = UUID(uuidString: id.trimmingCharacters(in: ["{", "}"]))?.uuidString.prefix(24) ?? "5F0FF1CE-0000-4000-8000-"
        var number = UInt64(id.trimmingCharacters(in: ["{", "}"]).suffix(12), radix: 16) ?? 0
        var next: String
        repeat {
            number = (number + 1) & 0xFFFF_FFFF_FFFF
            let digits = String(number, radix: 16, uppercase: true)
            next = "{" + head + String(repeating: "0", count: 12 - digits.count) + digits + "}"
        } while !taken.insert(next.lowercased()).inserted
        used[next.lowercased()] = (element, ranges)
        return (next, false)
    }
}
