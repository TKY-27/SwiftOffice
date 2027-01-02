import Foundation
import SwiftDOCX
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement

extension ODTContentWriter {
    func fieldNodes(_ field: WordField, report: ConversionIssues?) -> [SwiftOfficeCore.XMLElement] {
        let value = field.cachedResult ?? field.evaluatedText()
        let instruction = field.originalInstruction ?? field.instructionText
        let parts = instruction.split(whereSeparator: { $0.isWhitespace || $0 == "\\" })
        var key = parts.first?.uppercased() ?? ""
        if key == "DOCPROPERTY", parts.count > 1 {
            key = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")).uppercased()
        }
        let name: String
        switch key {
        case "PAGE" where !field.isLocked: name = "page-number"
        case "NUMPAGES" where !field.isLocked: name = "page-count"
        case "DATE" where !field.isLocked: name = "date"
        case "TIME" where !field.isLocked: name = "time"
        case "TITLE": name = "title"
        case "AUTHOR": name = "initial-creator"
        case "SUBJECT": name = "subject"
        case "KEYWORDS": name = "keywords"
        case "COMMENTS": name = "description"
        case "CREATEDATE": name = "creation-date"
        case "SAVEDATE": name = "modification-date"
        case "PRINTDATE": name = "print-date"
        default:
            // A locked field must not update when the recipient opens the file.
            report?.warn("ODF_FIELD_AS_TEXT", "Fields without an equivalent keep only their displayed text.")
            return ODFXML.encodeTextSegments(value, spanStyleName: nil)
        }
        return [.odfText("text:" + name, field.isLocked ? ["text:fixed": "true"] : [:], value)]
    }

    func appendRevision(
        _ change: WordInlineRevision, notes: NoteMaps, registry: inout ODFWriterRegistry,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) {
        // ODF requires a date, and change markers cannot refer across package parts.
        guard let date = change.date, !registry.inMaster else {
            registry.report?.warn("ODF_REVISION_FLATTENED", "Only the final text of undated or header and footer changes is kept.")
            if change.type == .insertion {
                for item in change.content {
                    appendInline(item, notes: notes, registry: &registry, into: &children)
                }
            }
            return
        }
        var nodes: [XMLElement] = []
        for item in change.content {
            appendInline(item, notes: notes, registry: &registry, into: &nodes)
        }
        let id = "ct\(registry.changes.count + 1)"
        let marker = ["text:change-id": id]
        let info = XMLElement(odfName: "office:change-info", [:], elements: [
            .odfText("dc:creator", [:], change.author), .odfText("dc:date", [:], OPCPackage.formatW3CDTF(date))
        ])
        let region: XMLElement
        if change.type == .insertion {
            region = XMLElement(odfName: "text:insertion", [:], elements: [info])
            children.append(XMLElement(odfName: "text:change-start", marker))
            children += nodes
            children.append(XMLElement(odfName: "text:change-end", marker))
        } else {
            region = XMLElement(odfName: "text:deletion", [:], elements: [info, XMLElement(odfName: "text:p", [:], elements: nodes)])
            children.append(XMLElement(odfName: "text:change", marker))
        }
        registry.changes.append(XMLElement(odfName: "text:changed-region", ["xml:id": id, "text:id": id], elements: [region]))
    }

    func body(_ document: WordDocument, notes: NoteMaps, registry: inout ODFWriterRegistry) -> [SwiftOfficeCore.XMLElement] {
        var result: [XMLElement] = []
        var inherited: [String: XMLElement] = [:]
        // Writer ignores break-before on its first paragraph. A leading Word run break leaves a blank page.
        let leadingBreak = switch document.sections.first?.blocks.first {
        case .pageBreak: true
        case .paragraph(let para): para.startsNewPage != true && para.content.first == .pageBreak
        default: false
        }
        if leadingBreak { result.append(XMLElement(odfName: "text:p", [:])) }
        for (index, section) in document.sections.enumerated() {
            registry.report?.location = .section(index)
            let master = index == 0 ? "Standard" : "Section\(index + 1)"
            registry.inMaster = true
            let stories = [
                ("header", section.header), ("header-left", section.evenPageHeader), ("header-first", section.firstPageHeader),
                ("footer", section.footer), ("footer-left", section.evenPageFooter), ("footer-first", section.firstPageFooter)
            ]
            for (kind, blocks) in stories {
                guard let blocks else { continue }
                let elements = serializeStory(blocks, notes: notes, registry: &registry)
                inherited[kind] = XMLElement(odfName: "style:" + kind, [:], elements: elements)
            }
            registry.inMaster = false
            var headers: [XMLElement] = []
            for kind in ["header", "footer"] {
                let left = document.hasDifferentEvenPages ? inherited[kind + "-left"] : nil
                let first = section.hasDifferentFirstPage ? inherited[kind + "-first"] : nil
                if inherited[kind] != nil || left != nil || first != nil {
                    headers.append(inherited[kind] ?? XMLElement(odfName: "style:" + kind, [:]))
                    if let left { headers.append(left) }
                    if let first { headers.append(first) }
                }
            }
            let setup = section.pageSetup
            let layout = "PM\(index + 1)"
            let dims = ODFPageDimensions(widthPt: setup.width, heightPt: setup.height, margins: setup.margins)
            registry.pageLayouts.append(registry.pageLayout(dims, name: layout, margin: 54))
            registry.masterPages.append(XMLElement(odfName: "style:master-page", [
                "style:name": master, "style:page-layout-name": layout
            ], elements: headers))
            if index > 0, case .paragraph = section.blocks.first {
                registry.nextParagraphMaster = master
            } else if index > 0 {
                let style = "Start" + master
                registry.autoStyles.append(XMLElement(odfName: "style:style", [
                    "style:name": style, "style:family": "paragraph", "style:master-page-name": master
                ], elements: [XMLElement(odfName: "style:paragraph-properties", ["fo:break-before": "page"])]))
                result.append(XMLElement(odfName: "text:p", ["text:style-name": style]))
            }
            result += serializeBlocks(section.blocks, notes: notes, registry: &registry)
        }
        if !registry.changes.isEmpty {
            result.insert(XMLElement(odfName: "text:tracked-changes", [:], elements: registry.changes), at: 0)
        }
        return result
    }
}

extension ODFWriterRegistry {
    func flattenControl() {
        report?.warn("ODF_CONTROL_AS_TEXT", "Content controls lose their editable controls and data bindings.")
    }

    func preservedText(_ element: WordPreservedElement) -> [SwiftOfficeCore.XMLElement] {
        if element.plainText.isEmpty {
            dropped("Unsupported Word object")
        } else {
            report?.warn("ODF_OBJECT_AS_TEXT", "Unsupported Word objects keep only their text.")
        }
        return ODFXML.encodeTextSegments(element.plainText, spanStyleName: nil)
    }
}

extension ODTContentWriter {
    // ODF places hard breaks on paragraph styles. All fragments stay in the original list item.
    func serializeParagraph(
        _ para: WordParagraph, notes: NoteMaps, registry: inout ODFWriterRegistry
    ) -> [SwiftOfficeCore.XMLElement] {
        if para.contentControl != nil { registry.flattenControl() }
        var tag = "text:p"
        var attrs: [String: String] = [:]
        if case .heading(let level) = para.style {
            let clamped = max(1, min(9, level))
            tag = "text:h"
            attrs["text:outline-level"] = "\(clamped)"
        }

        var result: [XMLElement] = []
        var before: ODFBreak = para.startsNewPage == true ? .page : .auto
        let parts = fragments(para.content, depth: 0, registry: &registry)
        for (index, part) in parts.enumerated() {
            if index == 0, part.content.isEmpty, parts.count > 1, before == .auto { continue }
            if part.before != .auto { before = part.before }
            attrs["text:style-name"] = registry.internParagraphStyle(para, before: before)
            var children: [XMLElement] = []
            if result.isEmpty {
                for name in para.bookmarks where !name.isEmpty {
                    children.append(XMLElement(odfName: "text:bookmark-start", ["text:name": name]))
                }
                startComments(para.commentIDs, notes: notes, registry: &registry, into: &children)
            }
            for item in part.content {
                appendInline(item, notes: notes, registry: &registry, into: &children)
            }
            if index == parts.count - 1 {
                for name in para.bookmarks.reversed() where !name.isEmpty {
                    children.append(XMLElement(odfName: "text:bookmark-end", ["text:name": name]))
                }
            }
            result.append(XMLElement(odfName: tag, attrs, elements: children))
        }
        return result
    }

    private struct Fragment {
        var before: ODFBreak = .auto
        var content: [WordInline] = []
    }

    private func fragments(_ content: [WordInline], depth: Int, registry: inout ODFWriterRegistry) -> [Fragment] {
        guard depth < 64 else { registry.tooDeep = true; return [] }
        var result = [Fragment()]
        for item in content {
            switch item {
            case .pageBreak: result.append(Fragment(before: .page))
            case .columnBreak: result.append(Fragment(before: .column))
            case .revision(var change) where change.type == .insertion:
                for part in fragments(change.content, depth: depth + 1, registry: &registry) {
                    if part.before != .auto { result.append(Fragment(before: part.before)) }
                    if !part.content.isEmpty {
                        change.content = part.content
                        result[result.count - 1].content.append(.revision(change))
                    }
                }
            default: result[result.count - 1].content.append(item)
            }
        }
        return result
    }
}
