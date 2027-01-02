import Foundation
import SwiftOfficeCore

/// Writes the property containers of imported elements: children whose modeled value the caller did
/// not change keep their source XML, in `wml.xsd` sequence order.
enum WordPropertyPreservation {
    /// `EG_RPrBase` sequence followed by `rPrChange` (`CT_RPr`); the marks in front are those of `CT_ParaRPr`.
    static let runOrder: [String: Int] = rank([
        "ins", "del", "moveFrom", "moveTo", "rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike", "dstrike",
        "outline", "shadow", "emboss", "imprint", "noProof", "snapToGrid", "vanish", "webHidden",
        "color", "spacing", "w", "kern", "position", "sz", "szCs", "highlight", "u", "effect",
        "bdr", "shd", "fitText", "vertAlign", "rtl", "cs", "em", "lang", "eastAsianLayout",
        "specVanish", "oMath", "rPrChange"
    ])

    /// `CT_PPrBase` sequence followed by the `CT_PPr` tail (`rPr`, `sectPr`, `pPrChange`).
    static let paragraphOrder: [String: Int] = rank([
        "pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr", "widowControl", "numPr",
        "suppressLineNumbers", "pBdr", "shd", "tabs", "suppressAutoHyphens", "kinsoku", "wordWrap",
        "overflowPunct", "topLinePunct", "autoSpaceDE", "autoSpaceDN", "bidi", "adjustRightInd",
        "snapToGrid", "spacing", "ind", "contextualSpacing", "mirrorIndents", "suppressOverlap", "jc",
        "textDirection", "textAlignment", "textboxTightWrap", "outlineLvl", "divId", "cnfStyle",
        "rPr", "sectPr", "pPrChange"
    ])

    static let tableOrder: [String: Int] = rank([
        "tblStyle", "tblpPr", "tblOverlap", "bidiVisual", "tblStyleRowBandSize", "tblStyleColBandSize",
        "tblW", "jc", "tblCellSpacing", "tblInd", "tblBorders", "shd", "tblLayout", "tblCellMar",
        "tblLook", "tblCaption", "tblDescription", "tblPrChange"
    ])

    /// `CT_TrPrBase` is an unordered choice; only the revision marks have a fixed place after it.
    static let rowOrder: [String: Int] = [
        "cnfStyle": 0, "divId": 0, "gridBefore": 0, "gridAfter": 0, "wBefore": 0, "wAfter": 0,
        "cantSplit": 0, "trHeight": 0, "tblHeader": 0, "tblCellSpacing": 0, "jc": 0, "hidden": 0,
        "ins": 1, "del": 2, "trPrChange": 3
    ]

    static let cellOrder: [String: Int] = rank([
        "cnfStyle", "tcW", "gridSpan", "hMerge", "vMerge", "tcBorders", "shd", "noWrap", "tcMar",
        "textDirection", "tcFitText", "vAlign", "hideMark", "headers", "cellIns", "cellDel",
        "cellMerge", "tcPrChange"
    ])

    static let contentControlOrder: [String: Int] = rank([
        "rPr", "alias", "tag", "id", "lock", "placeholder", "temporary", "showingPlcHdr", "dataBinding",
        "label", "tabIndex", "equation", "comboBox", "date", "docPartObj", "docPartList",
        "dropDownList", "picture", "richText", "text", "citation", "group", "bibliography"
    ])

    /// Combines `original` properties with what the model says now. `current` and `baseline` are the
    /// writer's own output for the value as it is and for the value as read: a property that differs
    /// between them was edited and takes the current form, every other one keeps its source XML.
    static func merged(
        original: [SwiftOfficeCore.XMLElement],
        current: [SwiftOfficeCore.XMLElement],
        baseline: [SwiftOfficeCore.XMLElement],
        order: [String: Int]
    ) -> [SwiftOfficeCore.XMLElement] {
        func key(_ element: SwiftOfficeCore.XMLElement) -> String {
            isWordElement(element) ? element.localName : element.name
        }
        let now = Dictionary(grouping: current, by: key)
        let before = Dictionary(grouping: baseline, by: key)
        let edited = Set(now.keys).union(before.keys).filter { now[$0] != before[$0] }
        let kept = original.filter { !edited.contains(key($0)) }
        return sorted(kept + current.filter { edited.contains(key($0)) }, order: order)
    }

    /// Fixed margins use signed twips. Only replace the individual measurements that changed.
    static func mergedSectionProperties(
        original: [SwiftOfficeCore.XMLElement],
        current: [SwiftOfficeCore.XMLElement],
        baseline: [SwiftOfficeCore.XMLElement]
    ) -> [SwiftOfficeCore.XMLElement] {
        let result = merged(original: original, current: current, baseline: baseline, order: [:])
        return result.map { element in
            guard isWordElement(element), ["pgMar", "cols"].contains(element.localName),
                  var source = original.first(where: { $0.name == element.name }), source != element,
                  let old = baseline.first(where: { $0.name == element.name }) else { return element }
            let names = Set(old.attributes.map(\.name) + element.attributes.map(\.name))
            for name in names.sorted() where old[attribute: name] != element[attribute: name] {
                source[attribute: name] = element[attribute: name]
                if name == "w:left" { source[attribute: "w:start"] = nil }
                if name == "w:right" { source[attribute: "w:end"] = nil }
                if name == "w:num" {
                    source[attribute: "w:equalWidth"] = nil
                    source.children.removeAll { if case .element(let child) = $0 { child.name == "w:col" } else { false } }
                }
            }
            return source
        }
    }

    static func mergedParagraphProperties(
        current: [SwiftOfficeCore.XMLElement],
        baseline: [SwiftOfficeCore.XMLElement],
        paragraph: WordParagraph
    ) -> [SwiftOfficeCore.XMLElement] {
        let original = paragraph.preservedParagraphProperties
        var result = merged(original: original, current: current, baseline: baseline, order: paragraphOrder)
        // `w:ind` and `w:spacing` hold several modeled values each: keep the attributes of unedited ones.
        for source in original where isWordElement(source) && ["ind", "spacing"].contains(source.localName) {
            let index = result.firstIndex { isWordElement($0) && $0.localName == source.localName }
            if let index, result[index] == source { continue }
            guard let combined = mergeNonConflictingAttributes(
                original: source, modeled: index.map { result[$0] }, paragraph: paragraph
            ) else { continue }
            if let index { result[index] = combined } else { result.append(combined) }
        }
        return sorted(result, order: paragraphOrder)
    }

    /// Inserts `sectPr` into an existing `w:pPr` in schema position (before `w:pPrChange`).
    static func insertSectionProperties(
        _ sectPr: SwiftOfficeCore.XMLElement,
        into pPr: inout SwiftOfficeCore.XMLElement
    ) {
        let index = pPr.children.firstIndex { child in
            guard case .element(let el) = child else { return false }
            return el.localName == "pPrChange"
        } ?? pPr.children.count
        pPr.children.insert(.element(sectPr), at: index)
    }

    /// Drops tracked formatting changes and the insertion and deletion marks of paragraph ends, rows and cells.
    static func withoutRevisions(_ properties: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        let marks: Set<String> = ["ins", "del", "moveFrom", "moveTo", "cellIns", "cellDel", "cellMerge"]
        return properties.compactMap { property in
            guard !property.localName.hasSuffix("PrChange"), !marks.contains(property.localName) else { return nil }
            guard property.localName == "rPr" else { return property }
            let kept = withoutRevisions(property.elementChildren)
            return kept.isEmpty ? nil : SwiftOfficeCore.XMLElement(property.name, elements: kept)
        }
    }

    /// `element` with the children of its property containers in schema order, which Word insists on for
    /// some of them and other producers do not always keep. Conforming XML comes back unchanged.
    static func inSchemaOrder(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        var copy = element
        let order: [String: Int]? = switch element.localName {
        case "rPr": runOrder
        case "pPr": paragraphOrder
        case "tblPr": tableOrder
        case "tcPr": cellOrder
        default: nil
        }
        if let order, isWordElement(element) {
            let children = element.elementChildren
            let ordered = sorted(children, order: order)
            if ordered != children { copy.children = ordered.map { .element($0) } }
        }
        for index in copy.children.indices {
            guard case .element(let child) = copy.children[index], !child.children.isEmpty else { continue }
            copy.children[index] = .element(inSchemaOrder(child))
        }
        return copy
    }

    // MARK: Helpers

    private static func mergeNonConflictingAttributes(
        original: SwiftOfficeCore.XMLElement,
        modeled: SwiftOfficeCore.XMLElement?,
        paragraph: WordParagraph
    ) -> SwiftOfficeCore.XMLElement? {
        var extraAttrs: [SwiftOfficeCore.XMLAttribute] = []
        if original.localName == "ind" {
            let leftMatch = (original.points("left") ?? original.points("start")) == paragraph.indentLeft
            let rightMatch = (original.points("right") ?? original.points("end")) == paragraph.indentRight
            let firstLineOrig = original.points("hanging").map { -$0 } ?? original.points("firstLine")
            let firstMatch = firstLineOrig == paragraph.firstLineIndent
            for attr in original.attributes {
                switch attr.localName {
                case "leftChars", "startChars":
                    if leftMatch { extraAttrs.append(attr) }
                case "rightChars", "endChars":
                    if rightMatch { extraAttrs.append(attr) }
                case "firstLineChars", "hangingChars":
                    if firstMatch { extraAttrs.append(attr) }
                case "left", "start", "right", "end", "firstLine", "hanging":
                    break
                default:
                    extraAttrs.append(attr)
                }
            }
        } else {
            let beforeMatch = original.points("before") == paragraph.spacingBefore
            let afterMatch = original.points("after") == paragraph.spacingAfter
            let line = WordPartReader.parseLineSpacing(original)
            let lineMatch = line.spacing == paragraph.lineSpacing && line.rule == paragraph.lineSpacingRule
            for attr in original.attributes {
                switch attr.localName {
                case "beforeLines", "beforeAutospacing":
                    if beforeMatch { extraAttrs.append(attr) }
                case "afterLines", "afterAutospacing":
                    if afterMatch { extraAttrs.append(attr) }
                case "before", "after":
                    break
                case "line", "lineRule":
                    if lineMatch, modeled?.attribute(localName: attr.localName) == nil {
                        extraAttrs.append(attr)
                    }
                default:
                    extraAttrs.append(attr)
                }
            }
        }
        guard !extraAttrs.isEmpty else { return modeled }
        var base = modeled ?? SwiftOfficeCore.XMLElement(original.name)
        for attr in extraAttrs where !base.attributes.contains(where: { $0.localName == attr.localName }) {
            base.attributes.append(attr)
        }
        return base.attributes.isEmpty ? nil : base
    }

    private static func isWordElement(_ element: SwiftOfficeCore.XMLElement) -> Bool {
        element.prefix == nil || element.prefix == "w"
    }

    private static func rank(_ names: [String]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, $0.offset) })
    }

    /// Stable sort by schema rank; non-`w:` extensions (`w14:*`) and unknown names go last.
    static func sorted(
        _ elements: [SwiftOfficeCore.XMLElement],
        order: [String: Int] = paragraphOrder
    ) -> [SwiftOfficeCore.XMLElement] {
        elements.enumerated()
            .sorted { lhs, rhs in
                let lRank = isWordElement(lhs.element) ? order[lhs.element.localName] ?? Int.max : Int.max
                let rRank = isWordElement(rhs.element) ? order[rhs.element.localName] ?? Int.max : Int.max
                return lRank != rRank ? lRank < rRank : lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
