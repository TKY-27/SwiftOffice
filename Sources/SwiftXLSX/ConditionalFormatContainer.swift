import SwiftOfficeCore

/// `conditionalFormatting` of a file, in the main part or in the extension. Rules that still cover the same cells go back into
/// it together, so that a long list of cells is written once.
final class ConditionalFormatContainer: Sendable {
    /// The form of `selfContained`, with the branches of `mc:AlternateContent` that apply.
    let element: SwiftOfficeCore.XMLElement
    /// Each of them can stand in another container.
    let rules: [SwiftOfficeCore.XMLElement]
    /// With all branches. `nil` if there are none.
    private let original: SwiftOfficeCore.XMLElement?
    /// Without what may only make sense for all rules together.
    private let plain: SwiftOfficeCore.XMLElement

    init(_ node: SwiftOfficeCore.XMLElement, in scope: [String: String], isExtended: Bool) {
        let own = node.selfContained(in: scope, isExtended: isExtended)
        let known = MarkupCompatibility.defaultSupportedNamespaces.union(SwiftOfficeCore.XMLElement.extensionNamespaces.values)
        let element = MarkupCompatibility.unwrap(own, inScopeNamespaces: scope, supportedNamespaces: known).first ?? own
        self.element = element
        let hadAlternatives = element != own
        original = hadAlternatives ? node.declaring(node.scope(in: scope)) : nil
        let inside = element.scope(in: SwiftOfficeCore.XMLElement.writerNamespaces(isExtended: isExtended))
        rules = element.children(localName: "cfRule").map { rule in
            var copy = rule
            if hadAlternatives {
                // Unwrapping promotes the wrapper's namespace. Declare it again only where the rule uses it.
                copy.attributes.removeAll { $0.isNamespaceDeclaration && $0.value == OPCNamespaces.markupCompatibility }
            }
            return copy.selfContained(in: rule.scope(in: inside), isExtended: isExtended)
        }
        var plain = element
        plain.attributes.removeAll { !$0.isNamespaceDeclaration && !["sqref", "pivot"].contains($0.name) }
        plain.children.removeAll { child in
            guard case .element(let inner) = child else { return false }
            return !["cfRule", "sqref"].contains(inner.localName)
        }
        self.plain = plain
    }

    var hasMoreThanRules: Bool { original != nil || plain != element }

    /// The container with rules that came from these `positions` in it, and whether it still says everything else.
    fileprivate func filled(
        with rules: [SwiftOfficeCore.XMLElement], from positions: [Int]
    ) -> (element: SwiftOfficeCore.XMLElement, isComplete: Bool) {
        if let original, rules == self.rules { return (original, true) }
        let isIntact = positions.count == self.rules.count && Set(positions).count == positions.count
        var result = isIntact ? element : plain
        result.replaceAllOrderedChildren("cfRule", with: rules, order: ["cfRule": 10, "sqref": 20, "extLst": 30])
        return (result, isIntact ? original == nil : !hasMoreThanRules)
    }
}

/// `cfRule` as `selfContained` gives it, with its place.
struct ConditionalFormatElement: Sendable {
    var rule: SwiftOfficeCore.XMLElement
    let container: ConditionalFormatContainer
    let position: Int
}

/// Puts rules back into the elements that they came from.
struct ConditionalFormatContainers {
    private let isExtended: Bool
    private var finished: [SwiftOfficeCore.XMLElement] = []
    private var container: ConditionalFormatContainer?
    private var rules: [SwiftOfficeCore.XMLElement] = []
    private var positions: [Int] = []
    /// `false` if an extension or an unused branch has no place any more.
    private var isComplete = true

    init(isExtended: Bool) { self.isExtended = isExtended }

    mutating func add(
        _ element: SwiftOfficeCore.XMLElement, of rule: ConditionalFormatRule, from source: ConditionalFormatElement?
    ) {
        if let source, rule.hasItsPlace {
            if container !== source.container { finish() }
            container = source.container
            rules.append(element)
            positions.append(source.position)
            return
        }
        finish()
        if source?.container.hasMoreThanRules == true { isComplete = false }
        let area = SpreadsheetXML.formatSqref(rule.ranges)
        let owner = rule.details?.isForPivotTable == true ? [("pivot", "1")] : []
        if isExtended {
            let cells = SwiftOfficeCore.XMLElement("xm:sqref", text: area)
            finished.append(SwiftOfficeCore.XMLElement("x14:conditionalFormatting", owner, elements: [element, cells]))
        } else {
            finished.append(SwiftOfficeCore.XMLElement("conditionalFormatting", owner + [("sqref", area)], elements: [element]))
        }
    }

    private mutating func finish() {
        guard let container else { return }
        let filled = container.filled(with: rules, from: positions)
        finished.append(filled.element)
        isComplete = isComplete && filled.isComplete
        (self.container, rules, positions) = (nil, [], [])
    }

    mutating func result() -> (elements: [SwiftOfficeCore.XMLElement], isComplete: Bool) {
        finish()
        return (finished, isComplete)
    }
}

extension ConditionalFormatRule {
    /// Whether the element around the rule still fits.
    fileprivate var hasItsPlace: Bool {
        guard let read = source.value?.read else { return false }
        return ranges == read.ranges && (details?.isForPivotTable ?? false) == (read.details?.isForPivotTable ?? false)
    }
}

extension Worksheet {
    func hasSameConditionalFormats(as original: Worksheet?) -> Bool {
        let old = original?.conditionalFormats ?? []
        return old.count == conditionalFormats.count && zip(conditionalFormats, old).allSatisfy { $0.isUnchanged(from: $1) }
    }

    /// Whether saving drops something that belonged to several rules, because they were changed or separated.
    func losesConditionalFormatExtensions(in home: SpreadsheetImport) -> Bool {
        var main = ConditionalFormatContainers(isExtended: false), extended = ConditionalFormatContainers(isExtended: true)
        for rule in conditionalFormats where !rule.ranges.isEmpty {
            let source = rule.source.value.flatMap { $0.home === home ? $0 : nil }
            func element(_ own: ConditionalFormatElement?) -> SwiftOfficeCore.XMLElement {
                guard let own, rule == source?.read else { return SwiftOfficeCore.XMLElement("cfRule") }
                return own.rule
            }
            if rule.details?.isExtended != true { main.add(element(source?.main), of: rule, from: source?.main) }
            if rule.details?.isExtended == true || rule.details?.extendedGraphic != nil {
                extended.add(element(source?.extended), of: rule, from: source?.extended)
            }
        }
        return !main.result().isComplete || !extended.result().isComplete
    }
}
