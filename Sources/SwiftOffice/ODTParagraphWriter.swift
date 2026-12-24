import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

extension ODFWriterRegistry {
    mutating func registerParagraphStyles(_ document: WordDocument) throws(OfficeError) {
        let styles = WordParagraphStyles(document)
        wordStyles = styles
        theme = styles.theme
        let definitions = styles.definitions
        var used: Set<String> = ["Standard"]
        paragraphNames[styles.defaultID] = "Standard"
        for def in definitions where def.id != styles.defaultID {
            var name = def.id
            if name.hasPrefix("Heading"), let level = Int(name.dropFirst(7)), (1...9).contains(level) {
                name = "Heading_20_\(level)"
            }
            // Word IDs may start with digits or contain spaces. ODF requires an XML NCName.
            if name.first?.isLetter != true || !name.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) })
                || name.hasPrefix("StartSection") || name.hasPrefix("AutoP") || name.hasPrefix("WordStyle_") || used.contains(name) {
                name = "WordStyle_\(used.count)"
            }
            used.insert(name)
            paragraphNames[def.id] = name
        }
        if let base = styles.defaults {
            namedParagraphStyles.append(namedStyle(base, defaults: true))
        }
        for def in definitions {
            namedParagraphStyles.append(namedStyle(def, defaults: false))
        }

        // Writer adds adjacent margins by default and measures tabs from the indent. Its compatibility
        // settings let us keep Word's actual values, including the larger-of-two spacing rule.
        let settings = XMLElement(odfName: "office:document-settings", [
            "xmlns:office": ODFNamespaces.office, "office:version": "1.3",
            "xmlns:config": "urn:oasis:names:tc:opendocument:xmlns:config:1.0"
        ], elements: [XMLElement(odfName: "office:settings", [:], elements: [
            XMLElement(odfName: "config:config-item-set", ["config:name": "ooo:configuration-settings"], elements: [
                .odfText("config:config-item", ["config:name": "TabsRelativeToIndent", "config:type": "boolean"], "false"),
                .odfText("config:config-item", ["config:name": "AddParaTableSpacing", "config:type": "boolean"], String(styles.addsSpacing))
            ])
        ])])
        let data = try XMLWriter.serialize(SwiftOfficeCore.XMLDocument(root: settings))
        mediaEntries.append(ODFMediaEntry(path: "settings.xml", mediaType: "text/xml", data: data))
    }

    private mutating func namedStyle(_ def: WordParagraphDefinition, defaults: Bool) -> XMLElement {
        var attrs = ["style:family": "paragraph"]
        if !defaults {
            attrs["style:name"] = paragraphNames[def.id]
            attrs["style:display-name"] = def.name
            attrs["style:parent-style-name"] = def.parent.flatMap { paragraphNames[$0] }
            if let level = def.outline, (0...8).contains(level) { attrs["style:default-outline-level"] = String(level + 1) }
        }
        var p = def.paragraph
        if !defaults && (!p.tabStops.isEmpty || !p.clearedTabStops.isEmpty) {
            p.tabStops = wordStyles?.tabs(WordParagraph(style: .custom(def.id))) ?? p.tabStops
        }
        var children = [paragraphProperties(p, before: .auto, interval: defaults ? wordStyles?.tabInterval : nil)]
        let run = def.text
        var text: [String: String] = [:]
        if let font = run.fontName, !font.isEmpty {
            fontNames.insert(font)
            text["style:font-name"] = font
        }
        text["fo:font-size"] = run.fontSize.map(ODFXML.formatPoints)
        text["fo:font-weight"] = run.isBold.map { $0 ? "bold" : "normal" }
        text["fo:font-style"] = run.isItalic.map { $0 ? "italic" : "normal" }
        text["style:text-underline-style"] = run.isUnderlined.map { $0 ? "solid" : "none" }
        if let color = run.color?.resolved(in: theme).hexString { text["fo:color"] = "#" + color }
        if !text.isEmpty { children.append(XMLElement(odfName: "style:text-properties", text)) }
        return XMLElement(odfName: defaults ? "style:default-style" : "style:style", attrs, elements: children)
    }

    mutating func internParagraphStyle(_ paragraph: WordParagraph, before: ODFBreak) -> String {
        let parent = wordStyles.flatMap { paragraphNames[$0.styleID(paragraph)] } ?? "Standard"
        var p = paragraph
        if !p.tabStops.isEmpty || !p.clearedTabStops.isEmpty {
            p.tabStops = wordStyles?.tabs(p) ?? p.tabStops
        }
        if p.list != nil, let indents = wordStyles?.listIndents(p) {
            p.indentLeft = indents.left
            p.firstLineIndent = indents.first
        }
        let properties = paragraphProperties(p, before: before)
        if properties.attributes.isEmpty && properties.children.isEmpty { return parent }
        var style = XMLElement(odfName: "style:style", [
            "style:family": "paragraph", "style:parent-style-name": parent
        ], elements: [properties])
        if let existing = paragraphKeys[style] { return existing }
        let name = "AutoP\(paragraphKeys.count + 1)"
        paragraphKeys[style] = name
        style[attribute: "style:name"] = name
        autoStyles.append(style)
        return name
    }

    private func paragraphProperties(_ p: WordParagraph, before: ODFBreak, interval: Double? = nil) -> XMLElement {
        var props: [String: String] = [:]
        if before != .auto {
            props["fo:break-before"] = before.rawValue
        } else if let page = p.startsNewPage {
            props["fo:break-before"] = page ? "page" : "auto"
        }
        props["fo:text-align"] = p.alignment?.rawValue
        props["fo:margin-top"] = p.spacingBefore.map(ODFXML.formatPoints)
        props["fo:margin-bottom"] = p.spacingAfter.map(ODFXML.formatPoints)
        props["fo:margin-left"] = p.indentLeft.map(ODFXML.formatOffset)
        props["fo:margin-right"] = p.indentRight.map(ODFXML.formatOffset)
        props["fo:text-indent"] = p.firstLineIndent.map(ODFXML.formatOffset)
        props["fo:keep-with-next"] = p.keepsWithNext.map { $0 ? "always" : "auto" }
        props["fo:keep-together"] = p.keepsLinesTogether.map { $0 ? "always" : "auto" }
        props["fo:widows"] = p.hasWidowControl.map { $0 ? "2" : "0" }
        props["fo:orphans"] = props["fo:widows"]
        // Both use the common style as identity. ODF requires both neighbours to opt in, Word each side separately.
        props["style:contextual-spacing"] = p.hasContextualSpacing.map { String($0) }
        if let value = p.lineSpacing, value.isFinite, value > 0 {
            switch p.lineSpacingRule ?? .multiple {
            case .exact: props["fo:line-height"] = ODFXML.formatPoints(value)
            case .atLeast: props["style:line-height-at-least"] = ODFXML.formatPoints(value)
            case .multiple:
                let percent = ODFXML.formatPoints(value * 100).dropLast(2)
                props["fo:line-height"] = percent + "%"
            }
        }
        if let color = p.shadingColor?.resolved(in: theme).hexString {
            props["fo:background-color"] = "#" + color
        } else if p.clearsShading {
            props["fo:background-color"] = "transparent"
        }
        if let borders = p.borders {
            for (side, border) in [("top", borders.top), ("bottom", borders.bottom), ("left", borders.left), ("right", borders.right)] {
                guard let border else { continue }
                let color = border.color?.resolved(in: theme).hexString ?? "000000"
                let style: String = switch border.style {
                case .double, .triple: "double"
                case .dotted: "dotted"
                case .dashed: "dashed"
                default: "solid"
                }
                props["fo:border-" + side] = border.style == .none || border.width <= 0
                    ? "none" : "\(ODFXML.formatPoints(border.width)) \(style) #\(color)"
                props["fo:padding-" + side] = ODFXML.formatPoints(border.space)
            }
        }
        props["style:tab-stop-distance"] = interval.map(ODFXML.formatPoints)
        var children: [XMLElement] = []
        if !p.tabStops.isEmpty || !p.clearedTabStops.isEmpty {
            children.append(XMLElement(odfName: "style:tab-stops", [:], elements: p.tabStops.map { $0.odtElement }))
        }
        return XMLElement(odfName: "style:paragraph-properties", props, elements: children)
    }
}

private extension WordTabStop {
    var odtElement: XMLElement {
        var attrs = ["style:position": ODFXML.formatOffset(position), "style:type": alignment.rawValue]
        if alignment == .decimal {
            attrs["style:type"] = "char"
            attrs["style:char"] = "."
        }
        if leader != .none {
            attrs["style:leader-style"] = "solid"
            attrs["style:leader-text"] = leader == .dot ? "." : leader == .hyphen ? "-" : "_"
        }
        return XMLElement(odfName: "style:tab-stop", attrs)
    }
}
