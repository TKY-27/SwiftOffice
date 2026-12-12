import Foundation
import struct SwiftOfficeCore.XMLElement
import struct SwiftOfficeCore.XMLDocument
import struct SwiftOfficeCore.XMLAttribute
import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    /// Serializes the document as a .docx package. An imported, unedited document is returned
    /// byte-for-byte; an edited one keeps every part except the regenerated body, headers and footers.
    public func data(limits: SecurityLimits = .standard) throws(OfficeError) -> Data {
        if let sourcePackage {
            let source = try OPCPackage(data: sourcePackage, limits: limits)
            let original = try WordReader.read(package: source, data: sourcePackage, limits: limits)
            if sameContent(as: original) { return sourcePackage }
            if let patched = try patchedSource(source, limits: limits) { return patched }
        }
        var writer = try WordWriter(document: self, limits: limits)
        return try writer.serialize()
    }

    public func write(to url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        guard url.isFileURL else { throw .ioError("A local file URL is required") }
        let bytes = try data(limits: limits)
        do {
            try bytes.write(to: url, options: .atomic)
        } catch {
            throw .ioError("Failed to write \(url.path): \(error.localizedDescription)")
        }
    }
}

enum WordContentTypes {
    static let document = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
    static let styles = "application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"
    static let numbering = "application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"
    static let header = "application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"
    static let footer = "application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"
}

enum WordRelationshipTypes {
    static let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    static let styles = base + "styles"
    static let numbering = base + "numbering"
    static let header = base + "header"
    static let footer = base + "footer"
}

enum WordNamespaces {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let wp = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    static let pic = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    static let declarations: [(String, String)] = [
        ("xmlns:w", w), ("xmlns:r", OPCNamespaces.relationships), ("xmlns:wp", wp),
        ("xmlns:a", OPCNamespaces.drawingML), ("xmlns:pic", pic),
    ]
}

struct WordWriter {
    private let document: WordDocument
    private let limits: SecurityLimits
    private var package: OPCPackage
    private let mainPath: String
    private let sourceDocumentRoot: XMLElement?

    private var styles: WordStyleIDs
    private var numbering: WordNumberingBuilder
    private var mediaPathByData: [Data: String] = [:]
    private var drawingID = 1
    /// Parts whose relationships were dropped; removed at the end if nothing else references them.
    private var orphanCandidates: Set<String> = []

    init(document: WordDocument, limits: SecurityLimits) throws(OfficeError) {
        self.document = document
        self.limits = limits
        if let source = document.sourcePackage {
            package = try OPCPackage(data: source, limits: limits)
            mainPath = try WordReader.mainDocumentPath(in: package)
            sourceDocumentRoot = try package.xmlPart(mainPath, limits: limits)?.root
        } else {
            package = OPCPackage()
            mainPath = "/word/document.xml"
            package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "word/document.xml")
            sourceDocumentRoot = nil
        }
        package.overrideContentTypes[mainPath] = WordContentTypes.document

        // Body-owned relationships are regenerated; everything else (styles, theme, settings,
        // comments, footnotes, fonts, custom XML) is kept untouched.
        let regenerated = ["/image", "/hyperlink", "/header", "/footer"]
        var kept: [OPCRelationship] = []
        for rel in package.relationships(for: mainPath) {
            if regenerated.contains(where: rel.type.hasSuffix) {
                if !rel.isExternal { orphanCandidates.insert(OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)) }
            } else {
                kept.append(rel)
            }
        }
        package.relationshipsByPart[OPCPackage.normalizePartPath(mainPath)] = kept

        styles = try WordStyleIDs(package: &package, mainPath: mainPath, limits: limits)
        numbering = try WordNumberingBuilder(package: package, mainPath: mainPath, limits: limits)
    }

    mutating func serialize() throws(OfficeError) -> Data {
        var body = try blocks(document.blocks, part: mainPath)
        if body.last?.localName != "p" { body.append(XMLElement("w:p")) }
        body.append(try sectionProperties())

        var rootAttributes = WordNamespaces.declarations.map { XMLAttribute($0.0, $0.1) }
        for attribute in sourceDocumentRoot?.attributes ?? [] where !rootAttributes.contains(where: { $0.name == attribute.name }) {
            rootAttributes.append(attribute)
        }
        let root = XMLElement("w:document", attributes: rootAttributes, children: [.element(XMLElement("w:body", elements: body))])
        try package.setXMLPart(mainPath, contentType: WordContentTypes.document, document: XMLDocument(root: root))

        try styles.write(into: &package)
        try numbering.write(into: &package, mainPath: mainPath)
        removeOrphans()
        return try package.serialize(limits: limits)
    }

    // MARK: Section, header and footer

    private mutating func sectionProperties() throws(OfficeError) -> XMLElement {
        let replaced: Set<String> = ["headerReference", "footerReference", "pgSz", "pgMar", "titlePg"]
        let preserved = (sourceDocumentRoot?.firstChild(localName: "body")?.firstChild(localName: "sectPr")?
            .elementChildren ?? []).filter { !replaced.contains($0.localName) }

        var references: [XMLElement] = []
        for (kind, blocks) in [("header", document.header), ("footer", document.footer)] {
            guard let blocks else { continue }
            let id = try headerFooterPart(kind: kind, blocks: blocks)
            references.append(XMLElement("w:\(kind)Reference", [("w:type", "default"), ("r:id", id)]))
        }

        let page = document.pageSetup
        let margins = page.margins
        var geometry = [XMLElement("w:pgSz", [("w:w", WordXML.twips(page.width)), ("w:h", WordXML.twips(page.height))]
            + (page.isLandscape ? [("w:orient", "landscape")] : [])),
            XMLElement("w:pgMar", [
                ("w:top", WordXML.twips(margins.top)), ("w:right", WordXML.twips(margins.right)),
                ("w:bottom", WordXML.twips(margins.bottom)), ("w:left", WordXML.twips(margins.left)),
                ("w:header", WordXML.twips(margins.header)), ("w:footer", WordXML.twips(margins.footer)),
                ("w:gutter", "0"),
            ])]
        // pgSz/pgMar follow footnotePr, endnotePr and type in the schema sequence.
        let leading = preserved.prefix { ["footnotePr", "endnotePr", "type"].contains($0.localName) }
        if preserved.isEmpty { geometry.append(XMLElement("w:cols", [("w:space", "720")])) }
        let children = references + leading + geometry + preserved.dropFirst(leading.count)
        return XMLElement("w:sectPr", elements: children)
    }

    private mutating func headerFooterPart(kind: String, blocks: [WordBlock]) throws(OfficeError) -> String {
        var index = 1
        while package.partData("/word/\(kind)\(index).xml") != nil { index += 1 }
        let path = "/word/\(kind)\(index).xml"
        var children = try self.blocks(blocks, part: path)
        if children.last?.localName != "p" { children.append(XMLElement("w:p")) }
        let root = XMLElement(kind == "header" ? "w:hdr" : "w:ftr",
                              attributes: WordNamespaces.declarations.map { XMLAttribute($0.0, $0.1) },
                              children: children.map { .element($0) })
        try package.setXMLPart(path, contentType: kind == "header" ? WordContentTypes.header : WordContentTypes.footer,
                               document: XMLDocument(root: root))
        return package.addRelationship(from: mainPath, type: kind == "header" ? WordRelationshipTypes.header : WordRelationshipTypes.footer,
                                       target: OPCPackage.relativeTarget(to: path, from: mainPath))
    }

    // MARK: Blocks

    private mutating func blocks(_ blocks: [WordBlock], part: String) throws(OfficeError) -> [XMLElement] {
        var elements: [XMLElement] = []
        numbering.beginSequence()
        for block in blocks {
            switch block {
            case .paragraph(let paragraph):
                elements.append(try self.paragraph(paragraph, part: part))
            case .table(let table):
                numbering.beginSequence()
                elements.append(try self.table(table, part: part))
            case .pageBreak:
                numbering.beginSequence()
                elements.append(XMLElement("w:p", elements: [XMLElement("w:r", elements: [XMLElement("w:br", [("w:type", "page")])])]))
            }
        }
        return elements
    }

    private mutating func paragraph(_ paragraph: WordParagraph, part: String) throws(OfficeError) -> XMLElement {
        var properties: [XMLElement] = []
        if let styleID = styles.id(for: paragraph.style) {
            properties.append(XMLElement("w:pStyle", [("w:val", styleID)]))
        }
        if let list = paragraph.list {
            let level = min(max(list.level, 0), 8)
            let numID = numbering.numID(for: list)
            properties.append(XMLElement("w:numPr", elements: [
                XMLElement("w:ilvl", [("w:val", String(level))]),
                XMLElement("w:numId", [("w:val", String(numID))]),
            ]))
        } else {
            numbering.beginSequence()
        }
        var spacing: [(String, String)] = []
        if let before = paragraph.spacingBefore { spacing.append(("w:before", WordXML.twips(before))) }
        if let after = paragraph.spacingAfter { spacing.append(("w:after", WordXML.twips(after))) }
        if let line = paragraph.lineSpacing, line > 0 {
            spacing += [("w:line", String(Int((line * 240).rounded()))), ("w:lineRule", "auto")]
        }
        if !spacing.isEmpty { properties.append(XMLElement("w:spacing", spacing)) }
        var indent: [(String, String)] = []
        if let left = paragraph.indentLeft { indent.append(("w:left", WordXML.twips(left))) }
        if let first = paragraph.firstLineIndent {
            indent.append(first < 0 ? ("w:hanging", WordXML.twips(-first)) : ("w:firstLine", WordXML.twips(first)))
        }
        if !indent.isEmpty { properties.append(XMLElement("w:ind", indent)) }
        if let alignment = paragraph.alignment {
            let value = switch alignment {
            case .left: "left"
            case .center: "center"
            case .right: "right"
            case .justify: "both"
            }
            properties.append(XMLElement("w:jc", [("w:val", value)]))
        }

        var children: [XMLElement] = properties.isEmpty ? [] : [XMLElement("w:pPr", elements: properties)]
        var index = paragraph.content.startIndex
        while index < paragraph.content.endIndex {
            // Consecutive runs sharing a link become one w:hyperlink.
            if case .text(let run) = paragraph.content[index], let link = run.link {
                var runs: [XMLElement] = []
                while index < paragraph.content.endIndex, case .text(let linked) = paragraph.content[index], linked.link == link {
                    runs += textRuns(linked, hyperlink: true)
                    index += 1
                }
                children.append(hyperlink(link, runs: runs, part: part))
                continue
            }
            switch paragraph.content[index] {
            case .text(let run): children += textRuns(run, hyperlink: false)
            case .tab: children.append(XMLElement("w:r", elements: [XMLElement("w:tab")]))
            case .lineBreak: children.append(XMLElement("w:r", elements: [XMLElement("w:br")]))
            case .pageBreak: children.append(XMLElement("w:r", elements: [XMLElement("w:br", [("w:type", "page")])]))
            case .image(let image): children.append(XMLElement("w:r", elements: [try drawing(image, part: part)]))
            }
            index += 1
        }
        return XMLElement("w:p", elements: children)
    }

    private mutating func hyperlink(_ link: String, runs: [XMLElement], part: String) -> XMLElement {
        if link.hasPrefix("#") {
            return XMLElement("w:hyperlink", [("w:anchor", String(link.dropFirst())), ("w:history", "1")], elements: runs)
        }
        let id = package.addRelationship(from: part, type: OPCRelationshipTypes.hyperlink, target: link, isExternal: true)
        return XMLElement("w:hyperlink", [("r:id", id), ("w:history", "1")], elements: runs)
    }

    /// One w:r per text segment; "\t" and "\n" in run text become w:tab and w:br.
    private mutating func textRuns(_ run: WordRun, hyperlink: Bool) -> [XMLElement] {
        let properties = runProperties(run.format, hyperlink: hyperlink)
        var content: [XMLElement] = []
        var segment = ""
        func flush() {
            guard !segment.isEmpty else { return }
            content.append(XMLElement("w:t", [("xml:space", "preserve")], text: segment))
            segment = ""
        }
        for character in run.text {
            switch character {
            case "\t": flush(); content.append(XMLElement("w:tab"))
            case "\n", "\r\n", "\r": flush(); content.append(XMLElement("w:br"))
            default: segment.append(character)
            }
        }
        flush()
        guard !content.isEmpty else { return [] }
        return [XMLElement("w:r", elements: (properties.map { [$0] } ?? []) + content)]
    }

    private mutating func runProperties(_ format: WordRunFormat, hyperlink: Bool) -> XMLElement? {
        var properties: [XMLElement] = []
        if hyperlink { properties.append(XMLElement("w:rStyle", [("w:val", styles.hyperlinkID())])) }
        if let font = format.fontName {
            properties.append(XMLElement("w:rFonts", [("w:ascii", font), ("w:hAnsi", font), ("w:eastAsia", font), ("w:cs", font)]))
        }
        if format.bold { properties.append(XMLElement("w:b")) }
        if format.italic { properties.append(XMLElement("w:i")) }
        if format.strikethrough { properties.append(XMLElement("w:strike")) }
        if let color = format.color.flatMap(WordXML.hexColor) { properties.append(XMLElement("w:color", [("w:val", color)])) }
        if let size = format.fontSize, size > 0 {
            let halfPoints = String(Int((size * 2).rounded()))
            properties += [XMLElement("w:sz", [("w:val", halfPoints)]), XMLElement("w:szCs", [("w:val", halfPoints)])]
        }
        let highlight = format.highlightColor.flatMap(WordXML.hexColor)
        let namedHighlight = highlight.flatMap { hex in WordXML.highlightHex.first { $0.value == hex }?.key }
        if let namedHighlight { properties.append(XMLElement("w:highlight", [("w:val", namedHighlight)])) }
        if format.underline { properties.append(XMLElement("w:u", [("w:val", "single")])) }
        if let highlight, namedHighlight == nil {
            properties.append(XMLElement("w:shd", [("w:val", "clear"), ("w:color", "auto"), ("w:fill", highlight)]))
        }
        if format.verticalPosition != .baseline {
            properties.append(XMLElement("w:vertAlign", [("w:val", format.verticalPosition.rawValue)]))
        }
        return properties.isEmpty ? nil : XMLElement("w:rPr", elements: properties)
    }

    // MARK: Images

    private mutating func drawing(_ image: WordImage, part: String) throws(OfficeError) -> XMLElement {
        let mediaPath = try mediaPart(for: image.asset)
        let relID = package.addRelationship(from: part, type: OPCRelationshipTypes.image,
                                            target: OPCPackage.relativeTarget(to: mediaPath, from: part))
        let id = String(drawingID)
        drawingID += 1
        let cx = String(Int((max(image.width, 0) * WordXML.emuPerPoint).rounded()))
        let cy = String(Int((max(image.height, 0) * WordXML.emuPerPoint).rounded()))
        let name = "Picture \(id)"
        let picture = XMLElement("pic:pic", elements: [
            XMLElement("pic:nvPicPr", elements: [
                XMLElement("pic:cNvPr", [("id", id), ("name", name)]),
                XMLElement("pic:cNvPicPr"),
            ]),
            XMLElement("pic:blipFill", elements: [
                XMLElement("a:blip", [("r:embed", relID)]),
                XMLElement("a:stretch", elements: [XMLElement("a:fillRect")]),
            ]),
            XMLElement("pic:spPr", elements: [
                XMLElement("a:xfrm", elements: [XMLElement("a:off", [("x", "0"), ("y", "0")]), XMLElement("a:ext", [("cx", cx), ("cy", cy)])]),
                XMLElement("a:prstGeom", [("prst", "rect")], elements: [XMLElement("a:avLst")]),
            ]),
        ])
        return XMLElement("w:drawing", elements: [
            XMLElement("wp:inline", [("distT", "0"), ("distB", "0"), ("distL", "0"), ("distR", "0")], elements: [
                XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                XMLElement("wp:docPr", [("id", id), ("name", name)] + (image.altText.map { [("descr", $0)] } ?? [])),
                XMLElement("wp:cNvGraphicFramePr", elements: [XMLElement("a:graphicFrameLocks", [("noChangeAspect", "1")])]),
                XMLElement("a:graphic", elements: [
                    XMLElement("a:graphicData", [("uri", WordNamespaces.pic)], elements: [picture]),
                ]),
            ]),
        ])
    }

    /// Stores each distinct image once, converting formats Word cannot display to PNG/JPEG.
    private mutating func mediaPart(for asset: ImageAsset) throws(OfficeError) -> String {
        if let existing = mediaPathByData[asset.data] { return existing }
        var embedded = asset
        var metadata = try asset.inspectMetadata(limits: limits)
        if !metadata.format.isNativelyEmbeddable {
            (embedded, metadata) = try asset.normalizedForEmbedding(limits: limits)
        }
        let ext = metadata.format.fileExtension
        var index = 1
        while package.partData("/word/media/image\(index).\(ext)") != nil { index += 1 }
        let path = "/word/media/image\(index).\(ext)"
        package.setBinaryPart(path, defaultExtensionType: (ext, metadata.format.mimeType), data: embedded.data)
        mediaPathByData[asset.data] = path
        return path
    }

    // MARK: Tables

    private mutating func table(_ table: WordTable, part: String) throws(OfficeError) -> XMLElement {
        let columns = max(table.columnCount, table.columnWidths.count, 1)
        var widths = table.columnWidths.map { max($0, 0) }
        if widths.count < columns {
            let used = widths.reduce(0, +)
            let fill = max(document.pageSetup.textWidth - used, 36 * Double(columns - widths.count)) / Double(columns - widths.count)
            widths += Array(repeating: fill, count: columns - widths.count)
        }

        var tableProperties = [XMLElement("w:tblW", [("w:w", "0"), ("w:type", "auto")])]
        if table.hasBorders {
            let edges = ["top", "left", "bottom", "right", "insideH", "insideV"].map {
                XMLElement("w:\($0)", [("w:val", "single"), ("w:sz", "4"), ("w:space", "0"), ("w:color", "auto")])
            }
            tableProperties.append(XMLElement("w:tblBorders", elements: edges))
        }
        tableProperties.append(XMLElement("w:tblLayout", [("w:type", "fixed")]))
        tableProperties.append(XMLElement("w:tblLook", [("w:val", "04A0"), ("w:firstRow", "1"), ("w:lastRow", "0"),
                                                        ("w:firstColumn", "1"), ("w:lastColumn", "0"), ("w:noHBand", "0"), ("w:noVBand", "1")]))

        var children = [
            XMLElement("w:tblPr", elements: tableProperties),
            XMLElement("w:tblGrid", elements: widths.map { XMLElement("w:gridCol", [("w:w", WordXML.twips($0))]) }),
        ]
        for row in table.rows {
            var rowChildren: [XMLElement] = row.isHeader ? [XMLElement("w:trPr", elements: [XMLElement("w:tblHeader")])] : []
            var column = 0
            for cell in row.cells.isEmpty ? [WordTableCell()] : row.cells {
                let span = max(1, cell.columnSpan)
                let width = widths[min(column, widths.count - 1)..<min(column + span, widths.count)].reduce(0, +)
                column += span
                var cellProperties = [XMLElement("w:tcW", [("w:w", WordXML.twips(width)), ("w:type", "dxa")])]
                if span > 1 { cellProperties.append(XMLElement("w:gridSpan", [("w:val", String(span))])) }
                if let merge = cell.verticalMerge {
                    cellProperties.append(XMLElement("w:vMerge", merge == .restart ? [("w:val", "restart")] : []))
                }
                if let fill = cell.backgroundColor.flatMap(WordXML.hexColor) {
                    cellProperties.append(XMLElement("w:shd", [("w:val", "clear"), ("w:color", "auto"), ("w:fill", fill)]))
                }
                var content = try blocks(cell.blocks, part: part)
                if content.last?.localName != "p" { content.append(XMLElement("w:p")) }
                rowChildren.append(XMLElement("w:tc", elements: [XMLElement("w:tcPr", elements: cellProperties)] + content))
            }
            children.append(XMLElement("w:tr", elements: rowChildren))
        }
        return XMLElement("w:tbl", elements: children)
    }

    // MARK: Cleanup

    /// Drops parts that only the regenerated body referenced (old headers, footers and images).
    private mutating func removeOrphans() {
        var candidates = orphanCandidates
        while let candidate = candidates.popFirst() {
            let referenced = package.relationshipsByPart.contains { source, rels in
                rels.contains { !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: source) == candidate }
            }
            guard !referenced, package.parts[candidate] != nil else { continue }
            for rel in package.relationships(for: candidate) where !rel.isExternal {
                candidates.insert(OPCPackage.resolveTarget(rel.target, relativeTo: candidate))
            }
            package.parts[candidate] = nil
            package.overrideContentTypes[candidate] = nil
            package.relationshipsByPart[candidate] = nil
        }
    }
}

extension WordXML {
    static func twips(_ points: Double) -> String {
        guard points.isFinite else { return "0" }
        return String(Int((points * 20).rounded()))
    }
}

// MARK: - Styles

/// Resolves the style IDs the writer references and appends missing definitions to `styles.xml`.
struct WordStyleIDs {
    private var root: XMLElement
    private var sheet: WordStyleSheet
    private var path: String
    private var changed: Bool

    init(package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        if let rel = package.relationships(for: mainPath).first(where: { !$0.isExternal && $0.type.hasSuffix("/styles") }) {
            path = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            if let existing = try package.xmlPart(path, limits: limits)?.root {
                root = existing
                changed = false
            } else {
                root = Self.baseStyles
                changed = true
            }
        } else {
            path = "/word/styles.xml"
            root = Self.baseStyles
            changed = true
            package.addRelationship(from: mainPath, type: WordRelationshipTypes.styles,
                                    target: OPCPackage.relativeTarget(to: path, from: mainPath))
        }
        sheet = WordStyleSheet(root)
    }

    mutating func id(for style: WordParagraphStyle) -> String? {
        switch style {
        case .normal: return nil
        case .custom(let id): return id
        case .title:
            return ensure(name: "Title", preferredID: "Title", size: 56, spacingAfterTwips: 80, outline: nil)
        case .heading(let rawLevel):
            let level = min(max(rawLevel, 1), 9)
            let sizes = [32, 26, 24, 22, 22, 22, 22, 22, 22]
            return ensure(name: "heading \(level)", preferredID: "Heading\(level)", size: sizes[level - 1], spacingAfterTwips: 0, outline: level - 1)
        }
    }

    mutating func hyperlinkID() -> String {
        if let id = sheet.idByName["hyperlink"] { return id }
        let id = uniqueID("Hyperlink")
        root.append(XMLElement("w:style", [("w:type", "character"), ("w:styleId", id)], elements: [
            XMLElement("w:name", [("w:val", "Hyperlink")]),
            XMLElement("w:uiPriority", [("w:val", "99")]),
            XMLElement("w:unhideWhenUsed"),
            XMLElement("w:rPr", elements: [XMLElement("w:color", [("w:val", "0563C1")]), XMLElement("w:u", [("w:val", "single")])]),
        ]))
        register(id: id, name: "Hyperlink")
        return id
    }

    func write(into package: inout OPCPackage) throws(OfficeError) {
        guard changed else { return }
        try package.setXMLPart(path, contentType: WordContentTypes.styles, document: XMLDocument(root: root))
    }

    private mutating func ensure(name: String, preferredID: String, size: Int, spacingAfterTwips: Int, outline: Int?) -> String {
        if let id = sheet.idByName[name.lowercased()] { return id }
        let id = uniqueID(preferredID)
        var paragraphProperties = [XMLElement("w:keepNext"), XMLElement("w:keepLines"),
                                   XMLElement("w:spacing", [("w:before", outline == nil ? "0" : "240"), ("w:after", String(spacingAfterTwips))])]
        if let outline { paragraphProperties.append(XMLElement("w:outlineLvl", [("w:val", String(outline))])) }
        let normalID = sheet.defaultParagraphStyleID
        root.append(XMLElement("w:style", [("w:type", "paragraph"), ("w:styleId", id)], elements:
            [XMLElement("w:name", [("w:val", name)])]
            + (normalID.map { [XMLElement("w:basedOn", [("w:val", $0)]), XMLElement("w:next", [("w:val", $0)])] } ?? [])
            + [XMLElement("w:uiPriority", [("w:val", outline == nil ? "10" : "9")]),
               XMLElement("w:qFormat"),
               XMLElement("w:pPr", elements: paragraphProperties),
               XMLElement("w:rPr", elements: [XMLElement("w:b"), XMLElement("w:sz", [("w:val", String(size))]),
                                              XMLElement("w:szCs", [("w:val", String(size))])])]))
        register(id: id, name: name)
        return id
    }

    private func uniqueID(_ preferred: String) -> String {
        var id = preferred
        var suffix = 2
        while sheet.allIDs.contains(id) { id = preferred + String(suffix); suffix += 1 }
        return id
    }

    private mutating func register(id: String, name: String) {
        sheet.allIDs.insert(id)
        sheet.idByName[name.lowercased()] = id
        changed = true
    }

    private static let baseStyles: XMLElement = {
        let font = [("w:ascii", "Calibri"), ("w:hAnsi", "Calibri"), ("w:eastAsia", "Calibri"), ("w:cs", "Calibri")]
        return XMLElement("w:styles", [("xmlns:w", WordNamespaces.w)], elements: [
            XMLElement("w:docDefaults", elements: [
                XMLElement("w:rPrDefault", elements: [XMLElement("w:rPr", elements: [
                    XMLElement("w:rFonts", font), XMLElement("w:sz", [("w:val", "22")]),
                    XMLElement("w:szCs", [("w:val", "22")]), XMLElement("w:lang", [("w:val", "en-US")]),
                ])]),
                XMLElement("w:pPrDefault", elements: [XMLElement("w:pPr", elements: [
                    XMLElement("w:spacing", [("w:after", "160"), ("w:line", "259"), ("w:lineRule", "auto")]),
                ])]),
            ]),
            XMLElement("w:style", [("w:type", "paragraph"), ("w:default", "1"), ("w:styleId", "Normal")], elements: [
                XMLElement("w:name", [("w:val", "Normal")]), XMLElement("w:qFormat"),
            ]),
            XMLElement("w:style", [("w:type", "character"), ("w:default", "1"), ("w:styleId", "DefaultParagraphFont")], elements: [
                XMLElement("w:name", [("w:val", "Default Paragraph Font")]), XMLElement("w:uiPriority", [("w:val", "1")]),
                XMLElement("w:semiHidden"), XMLElement("w:unhideWhenUsed"),
            ]),
            XMLElement("w:style", [("w:type", "table"), ("w:default", "1"), ("w:styleId", "TableNormal")], elements: [
                XMLElement("w:name", [("w:val", "Normal Table")]), XMLElement("w:uiPriority", [("w:val", "99")]),
                XMLElement("w:semiHidden"), XMLElement("w:unhideWhenUsed"),
                XMLElement("w:tblPr", elements: [
                    XMLElement("w:tblInd", [("w:w", "0"), ("w:type", "dxa")]),
                    XMLElement("w:tblCellMar", elements: [
                        XMLElement("w:top", [("w:w", "0"), ("w:type", "dxa")]),
                        XMLElement("w:left", [("w:w", "108"), ("w:type", "dxa")]),
                        XMLElement("w:bottom", [("w:w", "0"), ("w:type", "dxa")]),
                        XMLElement("w:right", [("w:w", "108"), ("w:type", "dxa")]),
                    ]),
                ]),
            ]),
        ])
    }()
}

// MARK: - Numbering

/// Reuses imported numbering instances and appends bullet/decimal definitions for new lists.
/// Each separate run of numbered paragraphs gets its own instance so numbering restarts at 1.
struct WordNumberingBuilder {
    private var root: XMLElement?
    private var path: String?
    private var existingNumIDs: Set<Int> = []
    private var nextAbstractID = 0
    private var nextNumID = 1
    private var abstractIDs: [WordListKind: Int] = [:]
    private var bulletNumID: Int?
    private var sequenceNumID: Int?
    private var added: [XMLElement] = []
    private var addedAbstracts: [XMLElement] = []

    init(package: OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        guard let rel = package.relationships(for: mainPath).first(where: { !$0.isExternal && $0.type.hasSuffix("/numbering") }) else { return }
        let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
        guard let existing = try package.xmlPart(partPath, limits: limits)?.root else { return }
        root = existing
        path = partPath
        existingNumIDs = Set(existing.children(localName: "num").compactMap { $0.attribute(localName: "numId").flatMap(Int.init) })
        let abstractIDs = existing.children(localName: "abstractNum").compactMap { $0.attribute(localName: "abstractNumId").flatMap(Int.init) }
        nextAbstractID = (abstractIDs.max() ?? -1) + 1
        nextNumID = (existingNumIDs.max() ?? 0) + 1
    }

    /// Ends the current numbered list; the next numbered paragraph starts again at 1.
    mutating func beginSequence() { sequenceNumID = nil }

    mutating func numID(for item: WordListItem) -> Int {
        if let id = item.numberingID, existingNumIDs.contains(id) { return id }
        switch item.kind {
        case .bullet:
            if let bulletNumID { return bulletNumID }
            let id = addNum(kind: .bullet, restart: false)
            bulletNumID = id
            return id
        case .numbered:
            if let sequenceNumID { return sequenceNumID }
            let id = addNum(kind: .numbered, restart: true)
            sequenceNumID = id
            return id
        }
    }

    private mutating func addNum(kind: WordListKind, restart: Bool) -> Int {
        let abstractID = abstractIDs[kind] ?? {
            let id = nextAbstractID
            nextAbstractID += 1
            addedAbstracts.append(Self.abstractNum(id: id, kind: kind))
            return id
        }()
        abstractIDs[kind] = abstractID
        let id = nextNumID
        nextNumID += 1
        var num = XMLElement("w:num", [("w:numId", String(id))], elements: [XMLElement("w:abstractNumId", [("w:val", String(abstractID))])])
        if restart {
            num.append(XMLElement("w:lvlOverride", [("w:ilvl", "0")], elements: [XMLElement("w:startOverride", [("w:val", "1")])]))
        }
        added.append(num)
        return id
    }

    func write(into package: inout OPCPackage, mainPath: String) throws(OfficeError) {
        guard !added.isEmpty else { return }
        var numbering = root ?? XMLElement("w:numbering", [("xmlns:w", WordNamespaces.w)])
        // Schema order: every w:abstractNum precedes every w:num.
        let insertAt = numbering.children.lastIndex {
            if case .element(let element) = $0 { return element.localName == "abstractNum" }
            return false
        }.map { $0 + 1 } ?? 0
        numbering.children.insert(contentsOf: addedAbstracts.map { .element($0) }, at: insertAt)
        numbering.children += added.map { .element($0) }
        let partPath = path ?? "/word/numbering.xml"
        if path == nil {
            package.addRelationship(from: mainPath, type: WordRelationshipTypes.numbering,
                                    target: OPCPackage.relativeTarget(to: partPath, from: mainPath))
        }
        try package.setXMLPart(partPath, contentType: WordContentTypes.numbering, document: XMLDocument(root: numbering))
    }

    private static func abstractNum(id: Int, kind: WordListKind) -> XMLElement {
        let bullets = ["\u{2022}", "o", "\u{25AA}"]
        let formats = ["decimal", "lowerLetter", "lowerRoman"]
        let levels = (0..<9).map { level in
            let isBullet = kind == .bullet
            return XMLElement("w:lvl", [("w:ilvl", String(level))], elements: [
                XMLElement("w:start", [("w:val", "1")]),
                XMLElement("w:numFmt", [("w:val", isBullet ? "bullet" : formats[level % 3])]),
                XMLElement("w:lvlText", [("w:val", isBullet ? bullets[level % 3] : "%\(level + 1).")]),
                XMLElement("w:lvlJc", [("w:val", "left")]),
                XMLElement("w:pPr", elements: [XMLElement("w:ind", [("w:left", String(720 * (level + 1))), ("w:hanging", "360")])]),
            ] + (isBullet && level % 3 == 1 ? [XMLElement("w:rPr", elements: [XMLElement("w:rFonts", [("w:ascii", "Courier New"), ("w:hAnsi", "Courier New")])])] : []))
        }
        return XMLElement("w:abstractNum", [("w:abstractNumId", String(id))], elements:
            [XMLElement("w:multiLevelType", [("w:val", "hybridMultilevel")])] + levels)
    }
}
