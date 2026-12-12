import Foundation
import struct SwiftOfficeCore.XMLElement
import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    public init(contentsOf url: URL, limits: SecurityLimits = .standard) throws(OfficeError) {
        try self.init(data: limits.readLocalFile(url), limits: limits)
    }

    public init(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) {
        self = try WordReader.read(data: data, limits: limits)
    }

    package init(package: OPCPackage, original: Data, limits: SecurityLimits) throws(OfficeError) {
        self = try WordReader.read(package: package, data: original, limits: limits)
    }
}

/// Paragraph-style facts the reader and writer both need from `styles.xml`.
struct WordStyleSheet {
    struct Style {
        var name: String?
        var basedOn: String?
        var outlineLevel: Int?
        var numbering: (id: Int, level: Int)?
    }

    var paragraphStyles: [String: Style] = [:]
    var defaultParagraphStyleID: String?
    /// Lowercased style name to style ID, for every style type.
    var idByName: [String: String] = [:]
    var allIDs: Set<String> = []

    init() {}

    init(_ root: XMLElement) {
        for style in root.children(localName: "style") {
            guard let id = style.attribute(localName: "styleId") else { continue }
            allIDs.insert(id)
            let name = style.firstChild(localName: "name")?.attribute(localName: "val")
            if let name { idByName[name.lowercased()] = idByName[name.lowercased()] ?? id }
            guard style.attribute(localName: "type") == "paragraph" else { continue }
            let pPr = style.firstChild(localName: "pPr")
            let numPr = pPr?.firstChild(localName: "numPr")
            paragraphStyles[id] = Style(
                name: name,
                basedOn: style.firstChild(localName: "basedOn")?.attribute(localName: "val"),
                outlineLevel: pPr?.firstChild(localName: "outlineLvl")?.intValue,
                numbering: numPr?.firstChild(localName: "numId")?.intValue.map {
                    ($0, numPr?.firstChild(localName: "ilvl")?.intValue ?? 0)
                }
            )
            if WordXML.isOn(style, attribute: "default") { defaultParagraphStyleID = id }
        }
    }

    func paragraphStyle(for id: String?) -> WordParagraphStyle {
        guard let id, id != defaultParagraphStyleID else { return .normal }
        var current: String? = id
        var visited: Set<String> = []
        while let styleID = current, visited.insert(styleID).inserted, let style = paragraphStyles[styleID] {
            let name = style.name?.lowercased() ?? ""
            if name == "title" { return styleID == id ? .title : .custom(id) }
            if name.hasPrefix("heading "), let level = Int(name.dropFirst(8)), (1...9).contains(level) {
                return .heading(level)
            }
            if let outline = style.outlineLevel, (0...8).contains(outline) { return .heading(outline + 1) }
            current = style.basedOn
        }
        return paragraphStyles[id] == nil ? .normal : .custom(id)
    }

    func numbering(for id: String?) -> (id: Int, level: Int)? {
        var current = id
        var visited: Set<String> = []
        while let styleID = current, visited.insert(styleID).inserted, let style = paragraphStyles[styleID] {
            if let numbering = style.numbering { return numbering }
            current = style.basedOn
        }
        return nil
    }
}

/// `numId` to per-level list kind from `numbering.xml`.
struct WordNumberingMap {
    var kinds: [Int: [Int: WordListKind]] = [:]

    init() {}

    init(_ root: XMLElement) {
        var abstractKinds: [Int: [Int: WordListKind]] = [:]
        for abstract in root.children(localName: "abstractNum") {
            guard let id = abstract.attribute(localName: "abstractNumId").flatMap(Int.init) else { continue }
            abstractKinds[id] = Self.levelKinds(abstract.children(localName: "lvl"))
        }
        for num in root.children(localName: "num") {
            guard let id = num.attribute(localName: "numId").flatMap(Int.init),
                  let abstractID = num.firstChild(localName: "abstractNumId")?.intValue else { continue }
            var levels = abstractKinds[abstractID] ?? [:]
            let overrides = num.children(localName: "lvlOverride").compactMap { $0.firstChild(localName: "lvl") }
            levels.merge(Self.levelKinds(overrides)) { $1 }
            kinds[id] = levels
        }
    }

    private static func levelKinds(_ levels: [XMLElement]) -> [Int: WordListKind] {
        var result: [Int: WordListKind] = [:]
        for level in levels {
            guard let index = level.attribute(localName: "ilvl").flatMap(Int.init),
                  let format = level.firstChild(localName: "numFmt")?.attribute(localName: "val") else { continue }
            result[index] = format == "bullet" || format == "none" ? .bullet : .numbered
        }
        return result
    }
}

enum WordReader {
    static func read(data: Data, limits: SecurityLimits) throws(OfficeError) -> WordDocument {
        try read(package: OPCPackage(data: data, limits: limits), data: data, limits: limits)
    }

    static func read(package: OPCPackage, data: Data, limits: SecurityLimits) throws(OfficeError) -> WordDocument {
        let mainPath = try mainDocumentPath(in: package)
        guard let root = try package.xmlPart(mainPath, limits: limits)?.root,
              root.localName == "document" else {
            throw .malformedXML(part: mainPath, reason: "Expected a w:document root element")
        }
        let mainRels = package.relationships(for: mainPath)
        func relatedRoot(_ type: String) throws(OfficeError) -> XMLElement? {
            guard let rel = mainRels.first(where: { !$0.isExternal && $0.type.hasSuffix("/" + type) }) else {
                return nil
            }
            return try package.xmlPart(OPCPackage.resolveTarget(rel.target, relativeTo: mainPath), limits: limits)?.root
        }
        let styles = try relatedRoot("styles").map(WordStyleSheet.init) ?? WordStyleSheet()
        let numbering = try relatedRoot("numbering").map(WordNumberingMap.init) ?? WordNumberingMap()

        func reader(for part: String) -> WordPartReader {
            WordPartReader(package: package, partPath: part, limits: limits, styles: styles, numbering: numbering)
        }

        let body = root.firstChild(localName: "body")
        var document = WordDocument(blocks: try reader(for: mainPath).blocks(in: body?.elementChildren ?? []))
        document.sourcePackage = data

        guard let sectPr = body?.firstChild(localName: "sectPr") else { return document }
        document.pageSetup = pageSetup(from: sectPr)
        for kind in ["header", "footer"] {
            let references = sectPr.children(localName: kind + "Reference")
            guard let reference = references.first(where: { $0.attribute(localName: "type") == "default" })
                    ?? references.first(where: { $0.attribute(localName: "type") == nil }),
                  let id = reference.attribute(localName: "id"),
                  let rel = mainRels.first(where: { $0.id == id && !$0.isExternal }) else { continue }
            let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            guard let partRoot = try package.xmlPart(partPath, limits: limits)?.root else { continue }
            let blocks = try reader(for: partPath).blocks(in: partRoot.elementChildren)
            if kind == "header" { document.header = blocks } else { document.footer = blocks }
        }
        return document
    }

    static func mainDocumentPath(in package: OPCPackage) throws(OfficeError) -> String {
        guard try package.officeFormat() == .docx else {
            throw .invalidArchive("The package is not a Word document")
        }
        let rel = package.relationships(for: "/").first { $0.type.hasSuffix("/officeDocument") }
        return OPCPackage.resolveTarget(rel?.target ?? "", relativeTo: "/")
    }

    static func pageSetup(from sectPr: XMLElement) -> WordPageSetup {
        var setup = WordPageSetup.letter
        if let size = sectPr.firstChild(localName: "pgSz") {
            setup.width = size.points("w") ?? setup.width
            setup.height = size.points("h") ?? setup.height
        }
        if let margins = sectPr.firstChild(localName: "pgMar") {
            setup.margins = WordMargins(
                top: abs(margins.points("top") ?? 72),
                left: margins.points("left") ?? margins.points("start") ?? 72,
                bottom: abs(margins.points("bottom") ?? 72),
                right: margins.points("right") ?? margins.points("end") ?? 72,
                header: margins.points("header") ?? 36,
                footer: margins.points("footer") ?? 36
            )
        }
        return setup
    }
}

/// Reads the block content of one part (document, header or footer); relationship IDs resolve
/// against that part's own relationships.
struct WordPartReader {
    let package: OPCPackage
    let partPath: String
    let limits: SecurityLimits
    let styles: WordStyleSheet
    let numbering: WordNumberingMap
    let relationships: [String: OPCRelationship]

    init(package: OPCPackage, partPath: String, limits: SecurityLimits, styles: WordStyleSheet, numbering: WordNumberingMap) {
        self.package = package
        self.partPath = partPath
        self.limits = limits
        self.styles = styles
        self.numbering = numbering
        var rels: [String: OPCRelationship] = [:]
        for rel in package.relationships(for: partPath) { rels[rel.id] = rels[rel.id] ?? rel }
        self.relationships = rels
    }

    func blocks(in elements: [XMLElement]) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        for element in elements {
            switch element.localName {
            case "p":
                let paragraph = try self.paragraph(element)
                if paragraph.content == [.pageBreak] {
                    blocks.append(.pageBreak)
                } else {
                    blocks.append(.paragraph(paragraph))
                }
            case "tbl":
                blocks.append(.table(try table(element)))
            case "sdt":
                blocks += try self.blocks(in: element.firstChild(localName: "sdtContent")?.elementChildren ?? [])
            case "customXml", "ins", "moveTo":
                blocks += try self.blocks(in: element.elementChildren)
            default:
                continue
            }
        }
        return blocks
    }

    // MARK: Paragraphs

    func paragraph(_ element: XMLElement) throws(OfficeError) -> WordParagraph {
        let pPr = element.firstChild(localName: "pPr")
        let styleID = pPr?.firstChild(localName: "pStyle")?.attribute(localName: "val")
        var paragraph = WordParagraph(style: styles.paragraphStyle(for: styleID))

        if let pPr {
            paragraph.alignment = pPr.firstChild(localName: "jc")?.attribute(localName: "val").flatMap(Self.alignment)
            if let spacing = pPr.firstChild(localName: "spacing") {
                paragraph.spacingBefore = spacing.points("before")
                paragraph.spacingAfter = spacing.points("after")
                let rule = spacing.attribute(localName: "lineRule") ?? "auto"
                if rule == "auto", let line = spacing.attribute(localName: "line").flatMap(Double.init), line > 0 {
                    paragraph.lineSpacing = line / 240
                }
            }
            if let indent = pPr.firstChild(localName: "ind") {
                paragraph.indentLeft = indent.points("left") ?? indent.points("start")
                if let hanging = indent.points("hanging") {
                    paragraph.firstLineIndent = -hanging
                } else {
                    paragraph.firstLineIndent = indent.points("firstLine")
                }
            }
        }

        let numPr = pPr?.firstChild(localName: "numPr")
        let direct = numPr?.firstChild(localName: "numId")?.intValue.map {
            ($0, numPr?.firstChild(localName: "ilvl")?.intValue ?? 0)
        }
        if let (numID, styleLevel) = direct ?? styles.numbering(for: styleID), numID != 0 {
            let level = min(max(numPr?.firstChild(localName: "ilvl")?.intValue ?? styleLevel, 0), 8)
            let kind = numbering.kinds[numID]?[level] ?? .bullet
            paragraph.list = WordListItem(kind: kind, level: level, numberingID: numID)
        }

        var content: [WordInline] = []
        try collectInlines(element.elementChildren, link: nil, into: &content)
        paragraph.content = Self.coalesced(content)
        return paragraph
    }

    private func collectInlines(_ elements: [XMLElement], link: String?, into content: inout [WordInline]) throws(OfficeError) {
        for element in elements {
            switch element.localName {
            case "r":
                try run(element, link: link, into: &content)
            case "hyperlink":
                var target = link
                if let id = element.attribute(localName: "id"), let rel = relationships[id] {
                    target = rel.target
                } else if let anchor = element.attribute(localName: "anchor") {
                    target = "#" + anchor
                }
                try collectInlines(element.elementChildren, link: target, into: &content)
            case "ins", "smartTag", "customXml", "fldSimple", "moveTo", "dir", "bdo":
                try collectInlines(element.elementChildren, link: link, into: &content)
            case "sdt":
                try collectInlines(element.firstChild(localName: "sdtContent")?.elementChildren ?? [], link: link, into: &content)
            default:
                continue // pPr, del, moveFrom, bookmarks, proofing and comment markers carry no visible text
            }
        }
    }

    private func run(_ element: XMLElement, link: String?, into content: inout [WordInline]) throws(OfficeError) {
        let format = Self.runFormat(element.firstChild(localName: "rPr"))
        func append(_ text: String) {
            content.append(.text(WordRun(text, format: format, link: link)))
        }
        for child in element.elementChildren {
            switch child.localName {
            case "t":
                append(child.textContent)
            case "tab", "ptab":
                content.append(.tab)
            case "br":
                content.append(child.attribute(localName: "type") == "page" ? .pageBreak : .lineBreak)
            case "cr":
                content.append(.lineBreak)
            case "noBreakHyphen":
                append("\u{2011}")
            case "drawing":
                if let image = try image(child) { content.append(.image(image)) }
            default:
                continue // field codes (instrText), deleted text, footnote references, ...
            }
        }
    }

    /// Merges adjacent runs with identical formatting so proofing and revision splits disappear.
    static func coalesced(_ content: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        for inline in content {
            if case .text(let next) = inline, case .text(var previous)? = result.last,
               previous.format == next.format, previous.link == next.link {
                previous.text += next.text
                result[result.count - 1] = .text(previous)
            } else if case .text(let run) = inline, run.text.isEmpty {
                continue
            } else {
                result.append(inline)
            }
        }
        return result
    }

    static func alignment(_ value: String) -> WordAlignment? {
        switch value {
        case "left", "start": .left
        case "center": .center
        case "right", "end": .right
        case "both", "distribute", "lowKashida", "mediumKashida", "highKashida", "thaiDistribute": .justify
        default: nil
        }
    }

    static func runFormat(_ rPr: XMLElement?) -> WordRunFormat {
        guard let rPr else { return WordRunFormat() }
        var format = WordRunFormat()
        func on(_ name: String) -> Bool { rPr.firstChild(localName: name).map { WordXML.isOn($0) } ?? false }
        format.bold = on("b")
        format.italic = on("i")
        format.strikethrough = on("strike") || on("dstrike")
        if let underline = rPr.firstChild(localName: "u") {
            format.underline = (underline.attribute(localName: "val") ?? "single") != "none"
        }
        if let fonts = rPr.firstChild(localName: "rFonts") {
            format.fontName = ["ascii", "hAnsi", "eastAsia", "cs"].lazy.compactMap { fonts.attribute(localName: $0) }.first
        }
        if let size = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), size > 0 {
            format.fontSize = size / 2
        }
        format.color = rPr.firstChild(localName: "color")?.attribute(localName: "val").flatMap(WordXML.hexColor)
        if let highlight = rPr.firstChild(localName: "highlight")?.attribute(localName: "val") {
            format.highlightColor = WordXML.highlightHex[highlight]
        } else {
            format.highlightColor = rPr.firstChild(localName: "shd")?.attribute(localName: "fill").flatMap(WordXML.hexColor)
        }
        switch rPr.firstChild(localName: "vertAlign")?.attribute(localName: "val") {
        case "superscript": format.verticalPosition = .superscript
        case "subscript": format.verticalPosition = .subscript
        default: break
        }
        return format
    }

    // MARK: Images

    private func image(_ drawing: XMLElement) throws(OfficeError) -> WordImage? {
        guard let container = drawing.firstChild(localName: "inline") ?? drawing.firstChild(localName: "anchor"),
              let extent = container.firstChild(localName: "extent"),
              let blip = container.firstDescendant(localName: "blip"),
              let id = blip.attribute(localName: "embed"),
              let rel = relationships[id], !rel.isExternal else { return nil }
        let path = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
        guard let data = package.partData(path) else { return nil }
        let fileName = (path as NSString).lastPathComponent
        let ext = (fileName as NSString).pathExtension.lowercased()
        let format = ext == "jpg" ? .jpeg : ImageFormat.allCases.first { $0.fileExtension == ext && $0 != .unknown }
        let docPr = container.firstChild(localName: "docPr")
        let alt = docPr?.attribute(localName: "descr") ?? docPr?.attribute(localName: "title")
        return WordImage(
            asset: ImageAsset(data: data, formatHint: format, suggestedFileName: fileName),
            width: (extent.attribute(localName: "cx").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint,
            height: (extent.attribute(localName: "cy").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint,
            altText: alt?.isEmpty == false ? alt : nil
        )
    }

    // MARK: Tables

    private func table(_ element: XMLElement) throws(OfficeError) -> WordTable {
        let tblPr = element.firstChild(localName: "tblPr")
        var table = WordTable(hasBorders: Self.hasBorders(tblPr))
        table.columnWidths = element.firstChild(localName: "tblGrid")?
            .children(localName: "gridCol").map { $0.points("w") ?? 0 } ?? []
        for row in Self.unwrapped(element.elementChildren, localName: "tr") {
            var tableRow = WordTableRow(isHeader: row.firstChild(localName: "trPr")?
                .firstChild(localName: "tblHeader").map { WordXML.isOn($0) } ?? false)
            for cell in Self.unwrapped(row.elementChildren, localName: "tc") {
                let tcPr = cell.firstChild(localName: "tcPr")
                var tableCell = WordTableCell(blocks: try blocks(in: cell.elementChildren))
                tableCell.columnSpan = max(1, tcPr?.firstChild(localName: "gridSpan")?.intValue ?? 1)
                if let merge = tcPr?.firstChild(localName: "vMerge") {
                    tableCell.verticalMerge = merge.attribute(localName: "val") == "restart" ? .restart : .continue
                }
                tableCell.backgroundColor = tcPr?.firstChild(localName: "shd")?
                    .attribute(localName: "fill").flatMap(WordXML.hexColor)
                tableRow.cells.append(tableCell)
            }
            table.rows.append(tableRow)
        }
        return table
    }

    /// Rows and cells may be wrapped in content controls or custom XML.
    private static func unwrapped(_ elements: [XMLElement], localName: String) -> [XMLElement] {
        elements.flatMap { element -> [XMLElement] in
            switch element.localName {
            case localName: [element]
            case "sdt": unwrapped(element.firstChild(localName: "sdtContent")?.elementChildren ?? [], localName: localName)
            case "customXml": unwrapped(element.elementChildren, localName: localName)
            default: []
            }
        }
    }

    private static func hasBorders(_ tblPr: XMLElement?) -> Bool {
        if let borders = tblPr?.firstChild(localName: "tblBorders") {
            return borders.elementChildren.contains {
                !["none", "nil"].contains($0.attribute(localName: "val") ?? "none")
            }
        }
        let style = tblPr?.firstChild(localName: "tblStyle")?.attribute(localName: "val")
        return style != nil && style != "TableNormal"
    }
}

/// Shared WordprocessingML value helpers.
enum WordXML {
    static let emuPerPoint = 12_700.0

    static func isOn(_ element: XMLElement, attribute: String = "val") -> Bool {
        guard let value = element.attribute(localName: attribute) else { return attribute == "val" }
        return !["0", "false", "off"].contains(value)
    }

    static func hexColor(_ value: String) -> String? {
        let hex = value.uppercased()
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
    }

    static let highlightHex: [String: String] = [
        "yellow": "FFFF00", "green": "00FF00", "cyan": "00FFFF", "magenta": "FF00FF",
        "blue": "0000FF", "red": "FF0000", "darkBlue": "000080", "darkCyan": "008080",
        "darkGreen": "008000", "darkMagenta": "800080", "darkRed": "800000", "darkYellow": "808000",
        "darkGray": "808080", "lightGray": "C0C0C0", "black": "000000", "white": "FFFFFF",
    ]
}

extension XMLElement {
    var intValue: Int? { attribute(localName: "val").flatMap { Int($0) } }

    /// A twips attribute converted to points.
    func points(_ attribute: String) -> Double? {
        self.attribute(localName: attribute).flatMap(Double.init).map { $0 / 20 }
    }

    func firstDescendant(localName target: String) -> XMLElement? {
        for child in elementChildren {
            if child.localName == target { return child }
            if let found = child.firstDescendant(localName: target) { return found }
        }
        return nil
    }
}
