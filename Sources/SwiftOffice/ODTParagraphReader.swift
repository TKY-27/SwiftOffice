import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

struct ODTListIndent: Sendable {
    var left: Double
    var first: Double
    var tab: Double?
    var legacy: Bool

    init(_ props: SwiftOfficeCore.XMLElement) {
        legacy = props.attribute(localName: "list-level-position-and-space-mode") != "label-alignment"
        if !legacy, let label = props.firstChild(localName: "list-level-label-alignment") {
            left = label.length("margin-left") ?? 0
            first = label.length("text-indent") ?? 0
            if label.attribute(localName: "label-followed-by") == "listtab" { tab = label.length("list-tab-stop-position") }
        } else {
            let width = max(0, props.length("min-label-width") ?? 0)
            left = (props.length("space-before") ?? 0) + width
            first = -width
        }
    }

    func apply(to p: inout WordParagraph, inherited: WordParagraph) {
        // Old labels add to the paragraph margin. Modern labels supply both indents only
        // when the paragraph has neither. Word's list would otherwise override the paragraph style.
        let margin = inherited.indentLeft
        let indent = inherited.firstLineIndent
        if legacy {
            p.indentLeft = left + max(0, margin ?? 0)
            p.firstLineIndent = first
        } else if margin == nil && indent == nil {
            p.indentLeft = left
            p.firstLineIndent = first
        } else {
            p.indentLeft = margin ?? 0
            p.firstLineIndent = indent ?? 0
        }
        // Unlabelled headers and continuations start at the text, not in the space reserved for the marker.
        guard p.list != nil else {
            p.firstLineIndent = max(0, indent ?? 0)
            return
        }
        if let tab, tab != p.indentLeft, !inherited.tabStops.contains(where: { $0.position == tab }) {
            p.tabStops.append(WordTabStop(position: tab))
        }
    }
}

extension SwiftOfficeCore.XMLElement {
    func length(_ name: String, relativeTo parent: Double? = nil) -> Double? {
        let raw = attribute(localName: name)
        if let ratio = ODTParagraphFormat.percent(raw) { return min(1e9, max(-1e9, (parent ?? 0) * ratio)) }
        guard let value = ODFXML.parseLengthPoints(raw), value.isFinite else { return nil }
        return min(1e9, max(-1e9, value))
    }

    var tabStop: WordTabStop? {
        guard let position = length("position") else { return nil }
        let type = attribute(localName: "type") ?? "left"
        let alignment = type == "char" ? .decimal : WordTabStopAlignment(rawValue: type) ?? .left
        let leader: WordTabLeader = switch attribute(localName: "leader-text") ?? attribute(localName: "leader-style") {
        case ".", "dotted": .dot
        case "-", "dash", "long-dash": .hyphen
        case "_", "solid": .underscore
        default: .none
        }
        return WordTabStop(position: position, alignment: alignment, leader: leader)
    }

    func border(_ side: String, over parent: WordBorder?) -> WordBorder? {
        let padding = length("padding-" + side) ?? length("padding")
        guard let raw = attribute(localName: "border-" + side) ?? attribute(localName: "border") else {
            guard let padding, var inherited = parent else { return nil }
            inherited.space = padding
            return inherited
        }
        var border = WordBorder(space: padding ?? parent?.space ?? 0)
        for token in raw.split(whereSeparator: \.isWhitespace) {
            switch token {
            case "none", "hidden": border.style = .none
            case "double", "double-thin": border.style = .double
            case "dashed", "dash-dot", "dash-dot-dot": border.style = .dashed
            case "dotted": border.style = .dotted
            case "thin": border.width = 0.5
            case "medium": border.width = 1
            case "thick": border.width = 2
            default:
                if let hex = ODFXML.normalizeHexColor(String(token)) {
                    border.color = .hex(hex)
                } else if let width = ODFXML.parseLengthPoints(String(token)), width.isFinite {
                    border.width = max(0, min(12, width))
                }
            }
        }
        return border
    }
}

struct ODTParagraphFormat: Sendable {
    var name: String?
    var listStyle: String?
    var effective = WordParagraph()
    var own = WordParagraph()
    var text = WordRunFormat()
    private var widows: Int?
    private var orphans: Int?
    private var relativeStops: [WordTabStop]?

    static func percent(_ raw: String?) -> Double? {
        guard let raw, raw.last == "%", let n = Double(raw.dropLast()), n.isFinite else { return nil }
        return n / 100
    }

    mutating func apply(_ item: ODFStyleDefinition, fontSize: Double?, relativeTabs: Bool) {
        if item.isCommon { name = item.name }
        if let list = item.listStyle { listStyle = list }
        text = WordRunFormat(
            isBold: item.isBold, isItalic: item.isItalic, isUnderlined: item.isUnderline, fontName: item.fontName,
            fontSize: item.fontPercent == nil ? item.fontSize : fontSize, color: item.fontColor.map(OfficeColor.hex),
            isHidden: item.isHidden
        )
        item.extra.applyRun(to: &text, inherited: WordRunFormat())
        own = WordParagraph(alignment: item.alignment)
        guard let props = item.paragraph else { return }
        func length(_ key: String, _ parent: Double?) -> Double? {
            props.length("margin-" + key, relativeTo: parent) ?? props.length("margin", relativeTo: parent)
        }
        own.spacingBefore = length("top", effective.spacingBefore)
        own.spacingAfter = length("bottom", effective.spacingAfter)
        own.indentLeft = length("left", effective.indentLeft)
        own.indentRight = length("right", effective.indentRight)
        own.firstLineIndent = props.length("text-indent", relativeTo: effective.firstLineIndent)
        if props.attribute(localName: "auto-text-indent") == "true" { own.firstLineIndent = fontSize ?? 12 }
        effective.spacingBefore = own.spacingBefore ?? effective.spacingBefore
        effective.spacingAfter = own.spacingAfter ?? effective.spacingAfter
        effective.indentLeft = own.indentLeft ?? effective.indentLeft
        effective.indentRight = own.indentRight ?? effective.indentRight
        effective.firstLineIndent = own.firstLineIndent ?? effective.firstLineIndent
        own.keepsWithNext = props.attribute(localName: "keep-with-next").map { $0 == "always" }
        own.keepsLinesTogether = props.attribute(localName: "keep-together").map { $0 == "always" }
        own.hasContextualSpacing = props.attribute(localName: "contextual-spacing").map { $0 == "true" || $0 == "1" }
        let w = props.attribute(localName: "widows").flatMap(Int.init)
        let o = props.attribute(localName: "orphans").flatMap(Int.init)
        if w != nil || o != nil {
            widows = w ?? widows
            orphans = o ?? orphans
            own.hasWidowControl = max(widows ?? 0, orphans ?? 0) > 1
        }
        if let color = props.attribute(localName: "background-color") {
            own.shadingColor = ODFXML.normalizeHexColor(color).map(OfficeColor.hex)
            own.clearsShading = color == "transparent"
        }
        applyLineHeight(props, fontSize: fontSize ?? 12)
        applyBorders(props)
        let stops = props.firstChild(localName: "tab-stops")
        if let stops { relativeStops = stops.children(localName: "tab-stop").compactMap(\.tabStop) }
        if let relativeStops, stops != nil || (relativeTabs && own.indentLeft != nil) {
            let offset = relativeTabs ? effective.indentLeft ?? 0 : 0
            own.tabStops = relativeStops.map { WordTabStop(position: $0.position + offset, alignment: $0.alignment, leader: $0.leader) }
            let positions = Set(own.tabStops.map(\.position))
            own.clearedTabStops = effective.tabStops.map(\.position).filter { !positions.contains($0) }
            effective.tabStops = own.tabStops
        }
    }

    private mutating func applyLineHeight(_ props: XMLElement, fontSize: Double) {
        let height = props.attribute(localName: "line-height")
        if height == "normal" {
            own.lineSpacing = 1
            own.lineSpacingRule = .multiple
        } else if let minimum = props.length("line-height-at-least") {
            own.lineSpacing = minimum
            own.lineSpacingRule = .atLeast
        } else if let ratio = Self.percent(height) {
            // Like Writer, scale the natural line box so 100% stays single even with mixed font heights.
            own.lineSpacing = min(1e6, max(0, ratio))
            own.lineSpacingRule = .multiple
        } else if let exact = props.length("line-height") {
            own.lineSpacing = exact
            own.lineSpacingRule = .exact
        } else if let extra = props.length("line-spacing") {
            // Word has no additive leading. Keep a minimum so a taller run can still enlarge the line.
            own.lineSpacing = max(0, fontSize * 1.2 + extra)
            own.lineSpacingRule = .atLeast
        }
    }

    private mutating func applyBorders(_ props: XMLElement) {
        var borders = effective.borders ?? WordBorders()
        var changed = false
        for (side, key) in [("top", \WordBorders.top), ("left", \.left), ("bottom", \.bottom), ("right", \.right)] {
            if let value = props.border(side, over: borders[keyPath: key]) {
                borders[keyPath: key] = value
                changed = true
            }
        }
        if changed { own.borders = borders; effective.borders = borders }
    }
}

extension ODFStyleCatalog {
    mutating func readParagraphSettings(_ root: SwiftOfficeCore.XMLElement) {
        var nodes = [root]
        while let node = nodes.popLast() {
            if node.localName == "config-item" {
                let enabled = node.textContent == "true"
                switch node.attribute(localName: "name") {
                case "AddParaTableSpacing": addsSpacing = enabled
                case "TabsRelativeToIndent": relativeTabs = enabled
                default: break
                }
            } else {
                nodes.append(contentsOf: node.elementChildren)
            }
        }
    }

    func wordID(_ name: String) -> String {
        if name == "Standard" { return "Normal" }
        let display = name.replacingOccurrences(of: "_20_", with: " ")
        if display.hasPrefix("Heading "), let level = Int(display.dropFirst(8)), (1...9).contains(level) {
            return "Heading\(level)"
        }
        if name == "Normal" || name.hasPrefix("ODT_") || (name.hasPrefix("Heading") && Int(name.dropFirst(7)) != nil) {
            return "ODT_" + name
        }
        return name
    }

    func installStyles(in document: inout WordDocument) {
        let base = resolve(styleName: nil, family: "paragraph").paragraph
        let defaults = WordParagraphDefinition(id: "", name: "", paragraph: base.own, text: base.text)
        let interval = stylesByKey["paragraph|__default_paragraph"]?.paragraph?.length("tab-stop-distance")
        var styles: [WordParagraphDefinition] = []
        // Word finds a style by its name, so "Normal", which "Standard" becomes, must not be there twice.
        var taken: Set<String> = ["normal"]
        var copies: [String: Int] = [:]
        for item in stylesByKey.values.sorted(by: { $0.name < $1.name }) where item.family == "paragraph" && item.isCommon {
            let resolved = resolve(styleName: item.name, family: "paragraph")
            var display = item.displayName ?? item.name.replacingOccurrences(of: "_20_", with: " ")
            let parent = item.parentName.flatMap { stylesByKey["paragraph|" + $0]?.isCommon == true ? wordID($0) : nil }
            let id = wordID(item.name)
            if id != "Normal" {
                let wanted = display
                while !taken.insert(display.lowercased()).inserted {
                    copies[wanted, default: 0] += 1
                    let number = copies[wanted, default: 1]
                    display = wanted + (number == 1 ? " (ODF)" : " (ODF \(number))")
                }
            }
            let outline = item.defaultOutlineLevel ?? (id.hasPrefix("Heading") ? Int(id.dropFirst(7)) : nil)
            styles.append(WordParagraphDefinition(
                id: id, name: id == "Normal" ? "Normal" : display, parent: parent,
                outline: outline.flatMap { (1...9).contains($0) ? $0 - 1 : nil },
                paragraph: resolved.paragraph.own, text: resolved.paragraph.text
            ))
        }
        // Writer normally adds adjacent margins. Word normally takes their maximum.
        document.setParagraphStyles(defaults: defaults, styles: styles, addsSpacing: addsSpacing, tabInterval: interval)
    }

    func paragraphStyle(_ resolved: ODFResolvedStyle, heading: Int?) -> WordParagraphStyle {
        if let name = resolved.paragraph.name {
            let id = wordID(name)
            if id == "Title" { return .title }
            if id.hasPrefix("Heading"), let level = Int(id.dropFirst(7)), (1...9).contains(level) { return .heading(level) }
            if id != "Normal" { return .custom(id) }
        }
        if resolved.isTitle { return .title }
        if let level = heading ?? resolved.outlineLevel { return .heading(min(9, max(1, level))) }
        return .normal
    }
}
