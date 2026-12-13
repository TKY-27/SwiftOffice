import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

extension WordDocument {
    public init(
        contentsOf url: URL,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) {
        try self.init(
            data: limits.readLocalFile(url),
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    public init(
        data: Data,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) {
        self = try WordReader.read(
            data: data,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    package init(
        package: OPCPackage,
        original: Data,
        limits: SecurityLimits,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) {
        self = try WordReader.read(
            package: package,
            data: original,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }
}

// MARK: - Theme

struct WordThemeMap {
    var colors: [String: String] = [
        "dk1": "000000", "lt1": "FFFFFF", "dk2": "44546A", "lt2": "E7E6E6",
        "accent1": "4472C4", "accent2": "ED7D31", "accent3": "A5A5A5",
        "accent4": "FFC000", "accent5": "5B9BD5", "accent6": "70AD47",
        "hlink": "0563C1", "folHlink": "954F72"
    ]
    var majorLatinFont: String?
    var minorLatinFont: String?
    var majorEastAsianFont: String?
    var minorEastAsianFont: String?

    init() {}

    init(_ root: SwiftOfficeCore.XMLElement) {
        guard let themeElements = root.firstChild(localName: "themeElements") else { return }
        if let clrScheme = themeElements.firstChild(localName: "clrScheme") {
            for slot in clrScheme.elementChildren {
                if let srgb = slot.firstChild(localName: "srgbClr")?.attribute(localName: "val").flatMap(WordXML.hexColor) {
                    colors[slot.localName] = srgb
                } else if let sys = slot.firstChild(localName: "sysClr")?.attribute(localName: "lastClr").flatMap(WordXML.hexColor) {
                    colors[slot.localName] = sys
                }
            }
        }
        if let fontScheme = themeElements.firstChild(localName: "fontScheme") {
            if let major = fontScheme.firstChild(localName: "majorFont") {
                majorLatinFont = major.firstChild(localName: "latin")?.attribute(localName: "typeface")
                let ea = major.firstChild(localName: "ea")?.attribute(localName: "typeface")
                if let ea, !ea.isEmpty { majorEastAsianFont = ea }
            }
            if let minor = fontScheme.firstChild(localName: "minorFont") {
                minorLatinFont = minor.firstChild(localName: "latin")?.attribute(localName: "typeface")
                let ea = minor.firstChild(localName: "ea")?.attribute(localName: "typeface")
                if let ea, !ea.isEmpty { minorEastAsianFont = ea }
            }
        }
    }

    func resolveColor(_ element: SwiftOfficeCore.XMLElement, valAttribute: String = "val", prefix: String = "") -> String? {
        if let raw = element.attribute(localName: valAttribute), let direct = WordXML.hexColor(raw) {
            return direct
        }
        let themeAttr = prefix.isEmpty ? "themeColor" : "\(prefix)ThemeColor"
        let tintAttr = prefix.isEmpty ? "themeTint" : "\(prefix)ThemeTint"
        let shadeAttr = prefix.isEmpty ? "themeShade" : "\(prefix)ThemeShade"
        guard let rawToken = element.attribute(localName: themeAttr)
            ?? (prefix == "fill" ? element.attribute(localName: "themeFill") : nil) else {
            return nil
        }
        let slot: String
        switch rawToken {
        case "dark1", "tx1", "text1": slot = "dk1"
        case "light1", "bg1", "background1": slot = "lt1"
        case "dark2", "tx2", "text2": slot = "dk2"
        case "light2", "bg2", "background2": slot = "lt2"
        case "hyperlink": slot = "hlink"
        case "followedHyperlink": slot = "folHlink"
        default: slot = rawToken
        }
        guard let baseHex = colors[slot], let rgb = UInt32(baseHex, radix: 16) else { return nil }
        var r = Int((rgb >> 16) & 0xFF)
        var g = Int((rgb >> 8) & 0xFF)
        var b = Int(rgb & 0xFF)
        let tintHex = element.attribute(localName: tintAttr)
            ?? (prefix == "fill" ? element.attribute(localName: "themeFillTint") : nil)
        let shadeHex = element.attribute(localName: shadeAttr)
            ?? (prefix == "fill" ? element.attribute(localName: "themeFillShade") : nil)
        if let tintHex, let factor = Int(tintHex, radix: 16) {
            r = (r * factor + 255 * (255 - factor) + 127) / 255
            g = (g * factor + 255 * (255 - factor) + 127) / 255
            b = (b * factor + 255 * (255 - factor) + 127) / 255
        } else if let shadeHex, let factor = Int(shadeHex, radix: 16) {
            r = (r * factor + 127) / 255
            g = (g * factor + 127) / 255
            b = (b * factor + 127) / 255
        }
        return String(format: "%02X%02X%02X", min(255, max(0, r)), min(255, max(0, g)), min(255, max(0, b)))
    }

    func resolveThemeFont(_ themeToken: String?) -> String? {
        guard let themeToken else { return nil }
        switch themeToken {
        case "majorHAnsi", "majorAscii", "majorBidi", "+mj-lt": return majorLatinFont
        case "minorHAnsi", "minorAscii", "minorBidi", "+mn-lt": return minorLatinFont
        case "majorEastAsia", "+mj-ea": return majorEastAsianFont ?? majorLatinFont
        case "minorEastAsia", "+mn-ea": return minorEastAsianFont ?? minorLatinFont
        default: return nil
        }
    }
}

// MARK: - Styles & Numbering

/// Paragraph-style facts the reader, writer, and renderer need from `styles.xml`.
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
    var resolved = WordResolvedStyleSheet()

    init() {}

    init(_ root: SwiftOfficeCore.XMLElement, theme: WordThemeMap = WordThemeMap()) {
        if let docDefaults = root.firstChild(localName: "docDefaults") {
            if let rPr = docDefaults.firstChild(localName: "rPrDefault")?.firstChild(localName: "rPr") {
                if let fonts = rPr.firstChild(localName: "rFonts") {
                    resolved.defaultFontName = fonts.attribute(localName: "ascii")
                        ?? fonts.attribute(localName: "hAnsi")
                        ?? theme.resolveThemeFont(fonts.attribute(localName: "asciiTheme") ?? fonts.attribute(localName: "hAnsiTheme"))
                    resolved.defaultEastAsianFontName = fonts.attribute(localName: "eastAsia")
                        ?? theme.resolveThemeFont(fonts.attribute(localName: "eastAsiaTheme"))
                }
                if let sz = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), sz > 0 {
                    resolved.defaultFontSize = sz / 2
                }
            }
            if let spacing = docDefaults.firstChild(localName: "pPrDefault")?
                .firstChild(localName: "pPr")?.firstChild(localName: "spacing") {
                resolved.defaultSpacingAfter = spacing.points("after")
                let rule = spacing.attribute(localName: "lineRule") ?? "auto"
                if rule == "auto", let line = spacing.attribute(localName: "line").flatMap(Double.init), line > 0 {
                    resolved.defaultLineSpacing = line / 240
                }
            }
        }

        for style in root.children(localName: "style") {
            guard let id = style.attribute(localName: "styleId") else { continue }
            allIDs.insert(id)
            let name = style.firstChild(localName: "name")?.attribute(localName: "val")
            if let name { idByName[name.lowercased()] = idByName[name.lowercased()] ?? id }
            let basedOn = style.firstChild(localName: "basedOn")?.attribute(localName: "val")
            let pPr = style.firstChild(localName: "pPr")
            let rPr = style.firstChild(localName: "rPr")

            var res = WordResolvedStyle(styleID: id, name: name, basedOn: basedOn)
            if let rPr {
                if let fonts = rPr.firstChild(localName: "rFonts") {
                    res.fontName = fonts.attribute(localName: "ascii")
                        ?? fonts.attribute(localName: "hAnsi")
                        ?? theme.resolveThemeFont(fonts.attribute(localName: "asciiTheme") ?? fonts.attribute(localName: "hAnsiTheme"))
                    res.eastAsianFontName = fonts.attribute(localName: "eastAsia")
                        ?? theme.resolveThemeFont(fonts.attribute(localName: "eastAsiaTheme"))
                }
                if let sz = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), sz > 0 {
                    res.fontSize = sz / 2
                }
                if let bEl = rPr.firstChild(localName: "b") { res.bold = WordXML.isOn(bEl) }
                if let iEl = rPr.firstChild(localName: "i") { res.italic = WordXML.isOn(iEl) }
                if let uEl = rPr.firstChild(localName: "u") {
                    res.underline = (uEl.attribute(localName: "val") ?? "single") != "none"
                }
                if let sEl = rPr.firstChild(localName: "strike") { res.strikethrough = WordXML.isOn(sEl) }
                if let cEl = rPr.firstChild(localName: "color") {
                    res.color = theme.resolveColor(cEl)
                }
            }
            if let pPr {
                res.alignment = pPr.firstChild(localName: "jc")?.attribute(localName: "val").flatMap(WordPartReader.alignment)
                if let spacing = pPr.firstChild(localName: "spacing") {
                    res.spacingBefore = spacing.points("before")
                    res.spacingAfter = spacing.points("after")
                    let rule = spacing.attribute(localName: "lineRule") ?? "auto"
                    if rule == "auto", let line = spacing.attribute(localName: "line").flatMap(Double.init), line > 0 {
                        res.lineSpacing = line / 240
                    }
                }
                if let ind = pPr.firstChild(localName: "ind") {
                    res.indentLeft = ind.points("left") ?? ind.points("start")
                    if let hanging = ind.points("hanging") {
                        res.firstLineIndent = -hanging
                    } else {
                        res.firstLineIndent = ind.points("firstLine")
                    }
                }
            }
            resolved.stylesByID[id] = res

            guard style.attribute(localName: "type") == "paragraph" else { continue }
            let numPr = pPr?.firstChild(localName: "numPr")
            paragraphStyles[id] = Style(
                name: name,
                basedOn: basedOn,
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

    init(_ root: SwiftOfficeCore.XMLElement) {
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

    private static func levelKinds(_ levels: [SwiftOfficeCore.XMLElement]) -> [Int: WordListKind] {
        var result: [Int: WordListKind] = [:]
        for level in levels {
            guard let index = level.attribute(localName: "ilvl").flatMap(Int.init),
                  let format = level.firstChild(localName: "numFmt")?.attribute(localName: "val") else { continue }
            result[index] = format == "bullet" || format == "none" ? .bullet : .numbered
        }
        return result
    }
}

// MARK: - WordReader

enum WordReader {
    static func read(
        data: Data,
        limits: SecurityLimits,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) -> WordDocument {
        try read(
            package: OPCPackage(data: data, limits: limits),
            data: data,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    static func read(
        package: OPCPackage,
        data: Data,
        limits: SecurityLimits,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) -> WordDocument {
        let mainPath = try mainDocumentPath(in: package, allowMacroAndTemplateVariants: allowMacroAndTemplateVariants)
        guard let root = try package.xmlPart(mainPath, limits: limits)?.root,
              root.localName == "document" else {
            throw .malformedXML(part: mainPath, reason: "Expected a w:document root element")
        }
        let inScopeNS = MarkupCompatibility.collectNamespaces(on: root)
        let mainRels = package.relationships(for: mainPath)

        func relatedPath(_ type: String) -> String? {
            guard let rel = mainRels.first(where: { !$0.isExternal && $0.type.hasSuffix("/" + type) }) else {
                return nil
            }
            return OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
        }

        func relatedRoot(_ type: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement? {
            guard let path = relatedPath(type) else { return nil }
            return try package.xmlPart(path, limits: limits)?.root
        }

        let theme = try relatedRoot("theme").map(WordThemeMap.init) ?? WordThemeMap()
        let styles = try relatedRoot("styles").map { WordStyleSheet($0, theme: theme) } ?? WordStyleSheet()
        let numbering = try relatedRoot("numbering").map(WordNumberingMap.init) ?? WordNumberingMap()
        let settingsRoot = try relatedRoot("settings")
        let evenAndOdd = settingsRoot?.firstChild(localName: "evenAndOddHeaders").map { WordXML.isOn($0) } ?? false

        func reader(for part: String) -> WordPartReader {
            WordPartReader(
                package: package,
                partPath: part,
                limits: limits,
                theme: theme,
                styles: styles,
                numbering: numbering,
                inScopeNamespaces: inScopeNS
            )
        }

        func parseSection(blocks: [WordBlock], sectPr: SwiftOfficeCore.XMLElement?) throws(OfficeError) -> WordSection {
            var section = WordSection(blocks: blocks)
            guard let sectPr else { return section }
            section.pageSetup = pageSetup(from: sectPr)
            if let typeVal = sectPr.firstChild(localName: "type")?.attribute(localName: "val"),
               let breakKind = WordSectionBreakType(rawValue: typeVal) {
                section.breakType = breakKind
            }
            if let titlePg = sectPr.firstChild(localName: "titlePg") {
                section.differentFirstPage = WordXML.isOn(titlePg)
            }
            if let cols = sectPr.firstChild(localName: "cols") {
                if let num = cols.attribute(localName: "num").flatMap(Int.init), num > 1 {
                    section.columnCount = num
                }
                if let spacePt = cols.points("space") {
                    section.columnSpacing = max(0, spacePt)
                }
            }
            if let pgNum = sectPr.firstChild(localName: "pgNumType"),
               let startVal = pgNum.attribute(localName: "start").flatMap(Int.init) {
                section.pageNumberStart = startVal
            }

            func readRefBlocks(kind: String, refType: String) throws(OfficeError) -> [WordBlock]? {
                let refs = sectPr.children(localName: kind + "Reference")
                let matching: SwiftOfficeCore.XMLElement?
                if refType == "default" {
                    matching = refs.first { ($0.attribute(localName: "type") ?? "default") == "default" }
                } else {
                    matching = refs.first { $0.attribute(localName: "type") == refType }
                }
                guard let ref = matching,
                      let rId = ref.attribute(localName: "id"),
                      let rel = mainRels.first(where: { $0.id == rId && !$0.isExternal }) else {
                    return nil
                }
                let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
                guard let partRoot = try package.xmlPart(partPath, limits: limits)?.root else { return nil }
                return try reader(for: partPath).blocks(in: partRoot.elementChildren)
            }

            section.header = try readRefBlocks(kind: "header", refType: "default")
            section.firstPageHeader = try readRefBlocks(kind: "header", refType: "first")
            section.evenPageHeader = try readRefBlocks(kind: "header", refType: "even")
            section.footer = try readRefBlocks(kind: "footer", refType: "default")
            section.firstPageFooter = try readRefBlocks(kind: "footer", refType: "first")
            section.evenPageFooter = try readRefBlocks(kind: "footer", refType: "even")
            return section
        }

        let body = root.firstChild(localName: "body")
        let mainReader = reader(for: mainPath)
        var parsedSections: [WordSection] = []
        var currentBlocks: [WordBlock] = []

        let rawBodyChildren = (body?.elementChildren ?? []).flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNS)
        }

        for element in rawBodyChildren {
            if element.localName == "sectPr" {
                continue
            }
            if element.localName == "p",
               let pPr = element.firstChild(localName: "pPr"),
               let inlineSectPr = pPr.firstChild(localName: "sectPr") {
                let para = try mainReader.paragraph(element)
                let isPureBreakCarrier = para.content.isEmpty
                    && para.list == nil
                    && para.style == .normal
                    && para.borders == nil
                    && para.shadingColor == nil
                    && !para.pageBreakBefore
                if !isPureBreakCarrier {
                    if para.content == [.pageBreak] {
                        currentBlocks.append(.pageBreak)
                    } else {
                        currentBlocks.append(.paragraph(para))
                    }
                }
                parsedSections.append(try parseSection(blocks: currentBlocks, sectPr: inlineSectPr))
                currentBlocks = []
            } else {
                currentBlocks += try mainReader.blocks(in: [element])
            }
        }

        let finalSectPr = body?.firstChild(localName: "sectPr")
        parsedSections.append(try parseSection(blocks: currentBlocks, sectPr: finalSectPr))

        var footnotes: [WordNote] = []
        if let footnotesPath = relatedPath("footnotes"),
           let fnRoot = try package.xmlPart(footnotesPath, limits: limits)?.root {
            let fnReader = reader(for: footnotesPath)
            for fnEl in fnRoot.children(localName: "footnote") {
                let noteType = fnEl.attribute(localName: "type")
                if noteType == "separator" || noteType == "continuationSeparator" { continue }
                guard let id = fnEl.attribute(localName: "id").flatMap(Int.init), id > 0 else { continue }
                footnotes.append(WordNote(id: id, blocks: try fnReader.blocks(in: fnEl.elementChildren)))
            }
        }

        var endnotes: [WordNote] = []
        if let endnotesPath = relatedPath("endnotes"),
           let enRoot = try package.xmlPart(endnotesPath, limits: limits)?.root {
            let enReader = reader(for: endnotesPath)
            for enEl in enRoot.children(localName: "endnote") {
                let noteType = enEl.attribute(localName: "type")
                if noteType == "separator" || noteType == "continuationSeparator" { continue }
                guard let id = enEl.attribute(localName: "id").flatMap(Int.init), id > 0 else { continue }
                endnotes.append(WordNote(id: id, blocks: try enReader.blocks(in: enEl.elementChildren)))
            }
        }

        var comments: [WordComment] = []
        if let commentsPath = relatedPath("comments"),
           let cmRoot = try package.xmlPart(commentsPath, limits: limits)?.root {
            let cmReader = reader(for: commentsPath)
            for cmEl in cmRoot.children(localName: "comment") {
                guard let id = cmEl.attribute(localName: "id").flatMap(Int.init) else { continue }
                let author = cmEl.attribute(localName: "author") ?? ""
                let initials = cmEl.attribute(localName: "initials")
                let date = cmEl.attribute(localName: "date")
                comments.append(WordComment(
                    id: id,
                    author: author,
                    initials: initials,
                    date: date,
                    blocks: try cmReader.blocks(in: cmEl.elementChildren)
                ))
            }
        }

        let docProps = try package.readDocumentProperties(limits: limits)
        var document = WordDocument(
            sections: parsedSections,
            evenAndOddHeaders: evenAndOdd,
            footnotes: footnotes,
            endnotes: endnotes,
            comments: comments,
            properties: docProps
        )
        document.sourcePackage = data
        document.resolvedStyles = styles.resolved
        return document
    }

    static func mainDocumentPath(
        in package: OPCPackage,
        allowMacroAndTemplateVariants: Bool = false
    ) throws(OfficeError) -> String {
        guard try package.officeFormat(allowMacroAndTemplateVariants: allowMacroAndTemplateVariants) == .docx else {
            throw .invalidArchive("The package is not a Word document")
        }
        let rel = package.relationships(for: "/").first { $0.type.hasSuffix("/officeDocument") }
        return OPCPackage.resolveTarget(rel?.target ?? "", relativeTo: "/")
    }

    static func pageSetup(from sectPr: SwiftOfficeCore.XMLElement) -> WordPageSetup {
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

// MARK: - WordPartReader

struct WordPartReader {
    let package: OPCPackage
    let partPath: String
    let limits: SecurityLimits
    let theme: WordThemeMap
    let styles: WordStyleSheet
    let numbering: WordNumberingMap
    let relationships: [String: OPCRelationship]
    let inScopeNamespaces: [String: String]

    init(
        package: OPCPackage,
        partPath: String,
        limits: SecurityLimits,
        theme: WordThemeMap,
        styles: WordStyleSheet,
        numbering: WordNumberingMap,
        inScopeNamespaces: [String: String] = [:]
    ) {
        self.package = package
        self.partPath = partPath
        self.limits = limits
        self.theme = theme
        self.styles = styles
        self.numbering = numbering
        self.inScopeNamespaces = inScopeNamespaces
        var rels: [String: OPCRelationship] = [:]
        for rel in package.relationships(for: partPath) { rels[rel.id] = rels[rel.id] ?? rel }
        self.relationships = rels
    }

    func blocks(in elements: [SwiftOfficeCore.XMLElement], activeSDT: WordContentControlInfo? = nil) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        let unwrappedElements = elements.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }
        for element in unwrappedElements {
            switch element.localName {
            case "p":
                var paragraph = try self.paragraph(element)
                if let activeSDT, paragraph.contentControl == nil {
                    paragraph.contentControl = activeSDT
                }
                if paragraph.content == [.pageBreak] && paragraph.contentControl == nil {
                    blocks.append(.pageBreak)
                } else {
                    blocks.append(.paragraph(paragraph))
                }
            case "tbl":
                var tbl = try table(element)
                if let activeSDT, tbl.contentControl == nil {
                    tbl.contentControl = activeSDT
                }
                blocks.append(.table(tbl))
            case "sdt":
                let info = Self.parseSDTInfo(element.firstChild(localName: "sdtPr")) ?? activeSDT
                let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                blocks += try self.blocks(in: children, activeSDT: info)
            case "customXml", "ins", "moveTo":
                blocks += try self.blocks(in: element.elementChildren, activeSDT: activeSDT)
            default:
                continue
            }
        }
        return blocks
    }

    static func parseSDTInfo(_ sdtPr: SwiftOfficeCore.XMLElement?) -> WordContentControlInfo? {
        guard let sdtPr else { return WordContentControlInfo() }
        let id = sdtPr.firstChild(localName: "id")?.intValue ?? 0
        let alias = sdtPr.firstChild(localName: "alias")?.attribute(localName: "val")
        let tag = sdtPr.firstChild(localName: "tag")?.attribute(localName: "val")
        let kind: WordSDTKind
        if let cb = sdtPr.firstChild(localName: "checkbox") {
            let checkedEl = cb.firstChild(localName: "checked")
            let isChecked = checkedEl.map { WordXML.isOn($0) } ?? false
            kind = .checkbox(isChecked: isChecked)
        } else if let ddl = sdtPr.firstChild(localName: "dropDownList") ?? sdtPr.firstChild(localName: "comboBox") {
            let opts = ddl.children(localName: "listItem").compactMap {
                $0.attribute(localName: "value") ?? $0.attribute(localName: "displayText")
            }
            kind = .dropDownList(options: opts)
        } else if let dateEl = sdtPr.firstChild(localName: "date") {
            let fmt = dateEl.firstChild(localName: "dateFormat")?.attribute(localName: "val")
            kind = .date(format: fmt)
        } else if sdtPr.firstChild(localName: "text") != nil {
            kind = .plainText
        } else {
            kind = .richText
        }
        return WordContentControlInfo(id: id, alias: alias, tag: tag, kind: kind)
    }

    // MARK: - Paragraphs

    func paragraph(_ element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordParagraph {
        let pPr = element.firstChild(localName: "pPr")
        let styleID = pPr?.firstChild(localName: "pStyle")?.attribute(localName: "val")
        var paragraph = WordParagraph(style: styles.paragraphStyle(for: styleID))

        if let pPr {
            paragraph.alignment = pPr.firstChild(localName: "jc")?.attribute(localName: "val").flatMap(Self.alignment)
            if let spacing = pPr.firstChild(localName: "spacing") {
                paragraph.spacingBefore = spacing.points("before")
                paragraph.spacingAfter = spacing.points("after")
                let rule = spacing.attribute(localName: "lineRule") ?? "auto"
                if let line = spacing.attribute(localName: "line").flatMap(Double.init), line > 0 {
                    switch rule {
                    case "exact":
                        paragraph.lineSpacing = line / 20
                        paragraph.lineSpacingRule = .exact
                    case "atLeast":
                        paragraph.lineSpacing = line / 20
                        paragraph.lineSpacingRule = .atLeast
                    default:
                        paragraph.lineSpacing = line / 240
                        paragraph.lineSpacingRule = nil
                    }
                }
            }
            if let indent = pPr.firstChild(localName: "ind") {
                paragraph.indentLeft = indent.points("left") ?? indent.points("start")
                paragraph.indentRight = indent.points("right") ?? indent.points("end")
                if let hanging = indent.points("hanging") {
                    paragraph.firstLineIndent = -hanging
                } else {
                    paragraph.firstLineIndent = indent.points("firstLine")
                }
            }
            if let keepNext = pPr.firstChild(localName: "keepNext") {
                paragraph.keepNext = WordXML.isOn(keepNext)
            }
            if let keepLines = pPr.firstChild(localName: "keepLines") {
                paragraph.keepLines = WordXML.isOn(keepLines)
            }
            if let pbBefore = pPr.firstChild(localName: "pageBreakBefore") {
                paragraph.pageBreakBefore = WordXML.isOn(pbBefore)
            }
            if let shd = pPr.firstChild(localName: "shd") {
                paragraph.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
            }
            if let pBdr = pPr.firstChild(localName: "pBdr") {
                paragraph.borders = parseBorders(pBdr)
            }
            if let tabs = pPr.firstChild(localName: "tabs") {
                paragraph.tabStops = parseTabStops(tabs)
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

        for bm in element.children(localName: "bookmarkStart") {
            if let name = bm.attribute(localName: "name"), !name.isEmpty, name != "_GoBack" {
                paragraph.bookmarkName = name
                break
            }
        }

        var state = InlineCollectorState()
        try collectInlines(element.elementChildren, link: nil, activeSDT: nil, inDeletion: false, state: &state)
        state.finalizeUnclosedFields()
        paragraph.content = WordInline.coalescedTextRuns(state.output)
        return paragraph
    }

    private struct ActiveComplexField {
        var instruction = ""
        var inResult = false
        var cachedText = ""
        var firstFormat: WordRunFormat?
    }

    private struct InlineCollectorState {
        var output: [WordInline] = []
        var fieldStack: [ActiveComplexField] = []

        mutating func emit(_ inline: WordInline) {
            if !fieldStack.isEmpty {
                let idx = fieldStack.count - 1
                if fieldStack[idx].inResult {
                    switch inline {
                    case .text(let r):
                        if fieldStack[idx].firstFormat == nil { fieldStack[idx].firstFormat = r.format }
                        fieldStack[idx].cachedText += r.text
                    case .tab:
                        fieldStack[idx].cachedText += "\t"
                    case .lineBreak:
                        fieldStack[idx].cachedText += "\n"
                    default:
                        break
                    }
                }
            } else {
                output.append(inline)
            }
        }

        mutating func finalizeUnclosedFields() {
            while let field = fieldStack.popLast() {
                if let built = WordPartReader.makeField(
                    instruction: field.instruction,
                    cached: field.cachedText,
                    format: field.firstFormat ?? WordRunFormat()
                ) {
                    emit(.field(built))
                } else if !field.cachedText.isEmpty {
                    emit(.text(WordRun(field.cachedText, format: field.firstFormat ?? WordRunFormat())))
                }
            }
        }
    }

    private func collectInlines(
        _ elements: [SwiftOfficeCore.XMLElement],
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        let unwrapped = elements.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }
        for element in unwrapped {
            switch element.localName {
            case "r":
                try run(element, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &state)
            case "hyperlink":
                var target = link
                if let id = element.attribute(localName: "id"), let rel = relationships[id] {
                    target = rel.target
                } else if let anchor = element.attribute(localName: "anchor") {
                    target = "#" + anchor
                }
                try collectInlines(
                    element.elementChildren, link: target, activeSDT: activeSDT, inDeletion: inDeletion, state: &state
                )
            case "fldSimple":
                let instr = element.attribute(localName: "instr") ?? ""
                var subState = InlineCollectorState()
                try collectInlines(
                    element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &subState
                )
                subState.finalizeUnclosedFields()
                let cached = WordInline.plainText(of: subState.output)
                let firstFmt: WordRunFormat = {
                    for item in subState.output {
                        if case .text(let r) = item { return r.format }
                    }
                    return WordRunFormat()
                }()
                if let field = Self.makeField(instruction: instr, cached: cached, format: firstFmt) {
                    state.emit(.field(field))
                } else {
                    for item in subState.output { state.emit(item) }
                }
            case "ins":
                let revID = element.attribute(localName: "id").flatMap(Int.init) ?? 0
                let author = element.attribute(localName: "author") ?? ""
                let date = element.attribute(localName: "date")
                var subState = InlineCollectorState()
                try collectInlines(
                    element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: false, state: &subState
                )
                subState.finalizeUnclosedFields()
                let content = WordInline.coalescedTextRuns(subState.output)
                if !content.isEmpty {
                    state.emit(.revision(WordInlineRevision(
                        id: revID, type: .insertion, author: author, date: date, content: content
                    )))
                }
            case "del":
                let revID = element.attribute(localName: "id").flatMap(Int.init) ?? 0
                let author = element.attribute(localName: "author") ?? ""
                let date = element.attribute(localName: "date")
                var subState = InlineCollectorState()
                try collectInlines(
                    element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: true, state: &subState
                )
                subState.finalizeUnclosedFields()
                let content = WordInline.coalescedTextRuns(subState.output)
                if !content.isEmpty {
                    state.emit(.revision(WordInlineRevision(
                        id: revID, type: .deletion, author: author, date: date, content: content
                    )))
                }
            case "ruby":
                if let ruby = parseRuby(element) {
                    state.emit(.ruby(ruby))
                }
            case "sdt":
                let info = Self.parseSDTInfo(element.firstChild(localName: "sdtPr")) ?? activeSDT
                let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                try collectInlines(children, link: link, activeSDT: info, inDeletion: inDeletion, state: &state)
            case "smartTag", "customXml", "moveTo", "dir", "bdo":
                try collectInlines(
                    element.elementChildren, link: link, activeSDT: activeSDT, inDeletion: inDeletion, state: &state
                )
            default:
                continue
            }
        }
    }

    private func run(
        _ element: SwiftOfficeCore.XMLElement,
        link: String?,
        activeSDT: WordContentControlInfo?,
        inDeletion: Bool,
        state: inout InlineCollectorState
    ) throws(OfficeError) {
        let format = runFormat(element.firstChild(localName: "rPr"))
        func emitText(_ text: String) {
            state.emit(.text(WordRun(text, format: format, link: link, contentControl: activeSDT)))
        }

        let children = element.elementChildren.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }
        for child in children {
            switch child.localName {
            case "fldChar":
                switch child.attribute(localName: "fldCharType") {
                case "begin":
                    state.fieldStack.append(ActiveComplexField(firstFormat: format))
                case "separate":
                    if !state.fieldStack.isEmpty {
                        state.fieldStack[state.fieldStack.count - 1].inResult = true
                    }
                case "end":
                    if let finished = state.fieldStack.popLast() {
                        if let built = Self.makeField(
                            instruction: finished.instruction,
                            cached: finished.cachedText,
                            format: finished.firstFormat ?? format
                        ) {
                            state.emit(.field(built))
                        } else if !finished.cachedText.isEmpty {
                            state.emit(.text(WordRun(
                                finished.cachedText,
                                format: finished.firstFormat ?? format,
                                link: link,
                                contentControl: activeSDT
                            )))
                        }
                    }
                default:
                    break
                }
            case "instrText", "delInstrText":
                if !state.fieldStack.isEmpty && !state.fieldStack[state.fieldStack.count - 1].inResult {
                    state.fieldStack[state.fieldStack.count - 1].instruction += child.textContent
                }
            case "t":
                if !inDeletion { emitText(child.textContent) }
            case "delText":
                if inDeletion { emitText(child.textContent) }
            case "tab", "ptab":
                state.emit(.tab)
            case "br":
                state.emit(child.attribute(localName: "type") == "page" ? .pageBreak : .lineBreak)
            case "cr":
                state.emit(.lineBreak)
            case "noBreakHyphen":
                emitText("\u{2011}")
            case "footnoteReference":
                if let id = child.attribute(localName: "id").flatMap(Int.init), id > 0 {
                    state.emit(.footnoteReference(id))
                }
            case "endnoteReference":
                if let id = child.attribute(localName: "id").flatMap(Int.init), id > 0 {
                    state.emit(.endnoteReference(id))
                }
            case "commentReference":
                if let id = child.attribute(localName: "id").flatMap(Int.init) {
                    state.emit(.commentReference(id))
                }
            case "drawing":
                if let drawingInline = try parseDrawing(child) {
                    state.emit(drawingInline)
                }
            default:
                continue
            }
        }
    }

    static func makeField(instruction: String, cached: String, format: WordRunFormat) -> WordField? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        let firstToken = upper.split(whereSeparator: { $0.isWhitespace || $0 == "\\" }).first.map(String.init) ?? ""
        let cachedOpt = cached.isEmpty ? nil : cached

        switch firstToken {
        case "PAGE":
            return WordField(kind: .page, cachedResult: cachedOpt, format: format)
        case "NUMPAGES", "SECTIONPAGES":
            return WordField(kind: .numPages, cachedResult: cachedOpt, format: format)
        case "DATE", "TIME", "CREATEDATE", "SAVEDATE", "PRINTDATE":
            var dateFmt: String?
            if let atRange = trimmed.range(of: "\\@") {
                let after = trimmed[atRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if after.first == "\"", let closeIdx = after.dropFirst().firstIndex(of: "\"") {
                    dateFmt = String(after[after.index(after: after.startIndex)..<closeIdx])
                } else {
                    dateFmt = after.split(whereSeparator: \.isWhitespace).first.map(String.init)
                }
            }
            return WordField(kind: .date(format: dateFmt), cachedResult: cachedOpt, format: format)
        case "TOC":
            var maxLevel = 3
            if let oRange = trimmed.range(of: "\\o") {
                let after = trimmed[oRange.upperBound...].trimmingCharacters(in: .whitespaces)
                let cleaned = after.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let parts = cleaned.split(whereSeparator: { $0 == "-" || $0.isWhitespace || $0 == "\"" })
                if parts.count >= 2, let parsed = Int(parts[1]), (1...9).contains(parsed) {
                    maxLevel = parsed
                }
            }
            return WordField(kind: .toc(maxLevel: maxLevel), cachedResult: cachedOpt, format: format)
        case "HYPERLINK":
            return nil
        default:
            return WordField(kind: .custom(trimmed), cachedResult: cachedOpt, format: format)
        }
    }

    private func parseRuby(_ rubyElement: SwiftOfficeCore.XMLElement) -> WordRuby? {
        let rtEl = rubyElement.firstChild(localName: "rt")
        let baseEl = rubyElement.firstChild(localName: "rubyBase")
        let phonetic = (rtEl?.children(localName: "r") ?? []).flatMap { $0.children(localName: "t") }
            .map(\.textContent).joined()
        let baseRuns = baseEl?.children(localName: "r") ?? []
        let base = baseRuns.flatMap { $0.children(localName: "t") }.map(\.textContent).joined()
        guard !base.isEmpty else { return nil }
        let baseFmt = runFormat(baseRuns.first?.firstChild(localName: "rPr"))
        var rtFontSize: Double?
        if let hps = rubyElement.firstChild(localName: "rubyPr")?
            .firstChild(localName: "hps")?.attribute(localName: "val").flatMap(Double.init), hps > 0 {
            rtFontSize = hps / 2
        } else if let rtSz = rtEl?.children(localName: "r").first?.firstChild(localName: "rPr")?
            .firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), rtSz > 0 {
            rtFontSize = rtSz / 2
        }
        return WordRuby(base: base, phonetic: phonetic, format: baseFmt, phoneticFontSize: rtFontSize)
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

    func runFormat(_ rPr: SwiftOfficeCore.XMLElement?) -> WordRunFormat {
        guard let rPr else { return WordRunFormat() }
        var format = WordRunFormat()
        func on(_ name: String) -> Bool { rPr.firstChild(localName: name).map { WordXML.isOn($0) } ?? false }
        format.bold = on("b")
        format.italic = on("i")
        let singleStrike = on("strike")
        let doubleStrike = on("dstrike")
        format.strikethrough = singleStrike || doubleStrike
        format.doubleStrikethrough = doubleStrike
        format.smallCaps = on("smallCaps")
        format.allCaps = on("caps")

        if let underline = rPr.firstChild(localName: "u") {
            let rawVal = underline.attribute(localName: "val") ?? "single"
            format.underline = rawVal != "none"
            if let mapped = WordUnderlineStyle(rawValue: rawVal), mapped != .single, mapped != .none {
                format.underlineStyle = mapped
            }
            format.underlineColor = theme.resolveColor(underline, valAttribute: "color")
        }
        if let fonts = rPr.firstChild(localName: "rFonts") {
            let latin = fonts.attribute(localName: "ascii")
                ?? fonts.attribute(localName: "hAnsi")
                ?? theme.resolveThemeFont(fonts.attribute(localName: "asciiTheme") ?? fonts.attribute(localName: "hAnsiTheme"))
            let ea = fonts.attribute(localName: "eastAsia")
                ?? theme.resolveThemeFont(fonts.attribute(localName: "eastAsiaTheme"))
            let cs = fonts.attribute(localName: "cs")
            format.fontName = latin ?? ea ?? cs
            if let ea, ea != format.fontName {
                format.eastAsianFontName = ea
            }
        }
        if let size = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), size > 0 {
            format.fontSize = size / 2
        }
        if let colorEl = rPr.firstChild(localName: "color") {
            format.color = theme.resolveColor(colorEl)
        }
        if let highlight = rPr.firstChild(localName: "highlight")?.attribute(localName: "val") {
            format.highlightColor = WordXML.highlightHex[highlight]
        } else if let shd = rPr.firstChild(localName: "shd") {
            format.highlightColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
        }
        if let spacingTwips = rPr.firstChild(localName: "spacing")?.points("val"), spacingTwips != 0 {
            format.characterSpacing = spacingTwips
        }
        switch rPr.firstChild(localName: "vertAlign")?.attribute(localName: "val") {
        case "superscript": format.verticalPosition = .superscript
        case "subscript": format.verticalPosition = .subscript
        default: break
        }
        return format
    }

    // MARK: - Borders & Tab Stops

    private func parseBorder(_ element: SwiftOfficeCore.XMLElement?) -> WordBorder? {
        guard let element else { return nil }
        let rawVal = element.attribute(localName: "val") ?? "none"
        if rawVal == "none" || rawVal == "nil" {
            return WordBorder(style: .none, widthPt: 0)
        }
        let style: WordBorderStyle = switch rawVal {
        case "double": .double
        case "dotted": .dotted
        case "dashed", "dashSmallGap": .dashed
        case "thick": .thick
        case "triple": .triple
        case "wave", "wavyDouble": .wave
        default: .single
        }
        let eighths = element.attribute(localName: "sz").flatMap(Double.init) ?? 4
        let space = element.attribute(localName: "space").flatMap(Double.init) ?? 0
        let color = theme.resolveColor(element, valAttribute: "color")
        return WordBorder(style: style, widthPt: max(0.25, eighths / 8), colorHex: color, spacePt: space)
    }

    private func parseBorders(_ container: SwiftOfficeCore.XMLElement) -> WordBorders? {
        let top = parseBorder(container.firstChild(localName: "top"))
        let bottom = parseBorder(container.firstChild(localName: "bottom"))
        let left = parseBorder(container.firstChild(localName: "left") ?? container.firstChild(localName: "start"))
        let right = parseBorder(container.firstChild(localName: "right") ?? container.firstChild(localName: "end"))
        let insideH = parseBorder(container.firstChild(localName: "insideH"))
        let insideV = parseBorder(container.firstChild(localName: "insideV"))
        if top == nil && bottom == nil && left == nil && right == nil && insideH == nil && insideV == nil {
            return nil
        }
        return WordBorders(
            top: top, bottom: bottom, left: left, right: right,
            insideHorizontal: insideH, insideVertical: insideV
        )
    }

    private func isDefaultGridBorders(_ borders: WordBorders) -> Bool {
        let edges = [borders.top, borders.bottom, borders.left, borders.right, borders.insideHorizontal, borders.insideVertical]
        guard edges.allSatisfy({ $0 != nil }) else { return false }
        return edges.compactMap { $0 }.allSatisfy {
            $0.style == .single && abs($0.widthPt - 0.5) < 0.01 && $0.colorHex == nil && $0.spacePt == 0
        }
    }

    private func parseTabStops(_ tabs: SwiftOfficeCore.XMLElement) -> [WordTabStop] {
        var result: [WordTabStop] = []
        for tab in tabs.children(localName: "tab") {
            let rawAlign = tab.attribute(localName: "val") ?? "left"
            if rawAlign == "clear" { continue }
            guard let posPt = tab.points("pos") else { continue }
            let align: WordTabStopAlignment = switch rawAlign {
            case "center": .center
            case "right", "end": .right
            case "decimal": .decimal
            default: .left
            }
            let leader: WordTabLeader = switch tab.attribute(localName: "leader") ?? "none" {
            case "dot": .dot
            case "hyphen", "middleDot": .hyphen
            case "underscore", "heavy": .underscore
            default: .none
            }
            result.append(WordTabStop(positionPt: posPt, alignment: align, leader: leader))
        }
        return result
    }

    // MARK: - Drawings (Images, Charts & Shapes)

    private func parseDrawing(_ drawing: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordInline? {
        let isAnchor = drawing.firstChild(localName: "anchor") != nil
        guard let container = drawing.firstChild(localName: "inline") ?? drawing.firstChild(localName: "anchor") else {
            return nil
        }
        let extent = container.firstChild(localName: "extent")
        let widthPt = (extent?.attribute(localName: "cx").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        let heightPt = (extent?.attribute(localName: "cy").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        let docPr = container.firstChild(localName: "docPr")
        let rawAlt = docPr?.attribute(localName: "descr") ?? docPr?.attribute(localName: "title")
        let altText = (rawAlt?.isEmpty == false) ? rawAlt : nil

        if let chartEl = container.firstDescendant(localName: "chart"),
           let chartRelID = chartEl.attribute(localName: "id"),
           let rel = relationships[chartRelID], !rel.isExternal {
            let chartPath = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
            if let chartRoot = try package.xmlPart(chartPath, limits: limits)?.root {
                let valueLookup = makeEmbeddedWorkbookLookup(forChartPart: chartPath)
                if let slideChart = DrawingMLChartReader.read(chartRoot, values: valueLookup) {
                    return .chart(WordChart(
                        slideChart,
                        width: widthPt > 0 ? widthPt : 432,
                        height: heightPt > 0 ? heightPt : 252,
                        altText: altText
                    ))
                }
            }
        }

        if let blip = container.firstDescendant(localName: "blip") {
            let svgEmbed = blip.firstDescendant(localName: "svgBlip")?.attribute(localName: "embed")
            let primaryEmbed = blip.attribute(localName: "embed")
            if let id = primaryEmbed ?? svgEmbed,
               let rel = relationships[id], !rel.isExternal {
                let path = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                if let data = package.partData(path) {
                    let fileName = (path as NSString).lastPathComponent
                    let ext = (fileName as NSString).pathExtension.lowercased()
                    let format = ext == "jpg" ? .jpeg : ImageFormat.allCases.first { $0.fileExtension == ext && $0 != .unknown }
                    var placement: WordImagePlacement = .inline
                    if isAnchor {
                        let hRaw = container.firstChild(localName: "positionH")?
                            .firstChild(localName: "posOffset")?.textContent
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let hOffsetEMU = hRaw.flatMap(Double.init) ?? 0
                        let vRaw = container.firstChild(localName: "positionV")?
                            .firstChild(localName: "posOffset")?.textContent
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let vOffsetEMU = vRaw.flatMap(Double.init) ?? 0
                        let wrap: WordWrapMode
                        if container.firstChild(localName: "wrapSquare") != nil {
                            wrap = .square
                        } else if container.firstChild(localName: "wrapTight") != nil {
                            wrap = .tight
                        } else if container.firstChild(localName: "wrapThrough") != nil {
                            wrap = .through
                        } else if container.firstChild(localName: "wrapTopAndBottom") != nil {
                            wrap = .topAndBottom
                        } else if container.attribute(localName: "behindDoc") == "1" {
                            wrap = .behindText
                        } else {
                            wrap = .inFrontOfText
                        }
                        placement = .floating(
                            horizontalOffset: hOffsetEMU / WordXML.emuPerPoint,
                            verticalOffset: vOffsetEMU / WordXML.emuPerPoint,
                            wrap: wrap
                        )
                    }
                    return .image(WordImage(
                        asset: ImageAsset(data: data, formatHint: format, suggestedFileName: fileName),
                        width: widthPt,
                        height: heightPt,
                        altText: altText,
                        placement: placement
                    ))
                }
            }
        }

        if let wsp = container.firstDescendant(localName: "wsp") {
            let spPr = wsp.firstChild(localName: "spPr")
            var preset: PresetGeometry = .rectangle
            var customGeom: CustomGeometry?
            if let prstStr = spPr?.firstChild(localName: "prstGeom")?.attribute(localName: "prst") {
                preset = PresetGeometry(prstStr)
            } else if let custEl = spPr?.firstChild(localName: "custGeom") {
                customGeom = try? CustomGeometry(xmlElement: custEl)
            }

            var fillColor: String? = "4472C4"
            if spPr?.firstChild(localName: "noFill") != nil {
                fillColor = nil
            } else if let solid = spPr?.firstChild(localName: "solidFill") {
                fillColor = resolveDrawingMLColor(solid) ?? fillColor
            }

            var strokeColor: String? = "2F528F"
            var strokeWidth = 1.0
            var isDashed = false
            if let ln = spPr?.firstChild(localName: "ln") {
                if let wEmu = ln.attribute(localName: "w").flatMap(Double.init) {
                    strokeWidth = wEmu / WordXML.emuPerPoint
                }
                if ln.firstChild(localName: "noFill") != nil {
                    strokeColor = nil
                    strokeWidth = 0
                } else if let solid = ln.firstChild(localName: "solidFill") {
                    strokeColor = resolveDrawingMLColor(solid) ?? strokeColor
                }
                if let dashVal = ln.firstChild(localName: "prstDash")?.attribute(localName: "val"),
                   dashVal != "solid" {
                    isDashed = true
                }
            }

            var rotation = 0.0
            if let rotRaw = spPr?.firstChild(localName: "xfrm")?.attribute(localName: "rot").flatMap(Double.init) {
                rotation = rotRaw / 60_000.0
            }

            var vAlign: WordVerticalAlignment = .center
            var padding = WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2)
            if let bodyPr = wsp.firstChild(localName: "bodyPr") {
                switch bodyPr.attribute(localName: "anchor") {
                case "t": vAlign = .top
                case "b": vAlign = .bottom
                default: vAlign = .center
                }
                if let lIns = bodyPr.attribute(localName: "lIns").flatMap(Double.init) {
                    padding.left = lIns / WordXML.emuPerPoint
                }
                if let rIns = bodyPr.attribute(localName: "rIns").flatMap(Double.init) {
                    padding.right = rIns / WordXML.emuPerPoint
                }
                if let tIns = bodyPr.attribute(localName: "tIns").flatMap(Double.init) {
                    padding.top = tIns / WordXML.emuPerPoint
                }
                if let bIns = bodyPr.attribute(localName: "bIns").flatMap(Double.init) {
                    padding.bottom = bIns / WordXML.emuPerPoint
                }
            }

            var textBlocks: [WordBlock] = []
            if let txbxContent = wsp.firstDescendant(localName: "txbxContent") {
                textBlocks = try blocks(in: txbxContent.elementChildren)
            }

            return .shape(WordShape(
                geometry: preset,
                customGeometry: customGeom,
                width: widthPt > 0 ? widthPt : 120,
                height: heightPt > 0 ? heightPt : 60,
                fillColor: fillColor,
                strokeColor: strokeColor,
                strokeWidth: strokeWidth,
                isDashed: isDashed,
                rotationDegrees: rotation,
                verticalAlignment: vAlign,
                padding: padding,
                textBlocks: textBlocks,
                altText: altText
            ))
        }

        return nil
    }

    private func resolveDrawingMLColor(_ container: SwiftOfficeCore.XMLElement) -> String? {
        if let srgb = container.firstChild(localName: "srgbClr")?.attribute(localName: "val").flatMap(WordXML.hexColor) {
            return srgb
        }
        if let scheme = container.firstChild(localName: "schemeClr")?.attribute(localName: "val") {
            let slot: String = switch scheme {
            case "tx1": "dk1"
            case "bg1": "lt1"
            case "tx2": "dk2"
            case "bg2": "lt2"
            default: scheme
            }
            return theme.colors[slot]
        }
        return nil
    }

    private func makeEmbeddedWorkbookLookup(forChartPart chartPath: String) -> ((String) -> [String])? {
        let chartRels = package.relationships(for: chartPath)
        guard let wbRel = chartRels.first(where: { !$0.isExternal && $0.target.lowercased().hasSuffix(".xlsx") }) else {
            return nil
        }
        let wbPath = OPCPackage.resolveTarget(wbRel.target, relativeTo: chartPath)
        guard let wbData = package.partData(wbPath),
              let workbook = try? Workbook(data: wbData, limits: limits) else {
            return nil
        }
        return { formula in
            let parts = formula.split(separator: "!", maxSplits: 1)
            guard parts.count == 2 else { return [] }
            let sheetName = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            let refStr = parts[1].replacingOccurrences(of: "$", with: "")
            let matchedSheet = workbook.sheets.first { $0.name.caseInsensitiveCompare(sheetName) == .orderedSame }
            guard let sheet = matchedSheet ?? workbook.sheets.first else { return [] }
            func cellText(_ cell: Cell?) -> String {
                guard let val = cell?.value else { return "" }
                switch val {
                case .blank: return ""
                case .text(let s): return s
                case .number(let n): return n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int64(n)) : String(n)
                case .boolean(let b): return b ? "TRUE" : "FALSE"
                case .date(let d): return ISO8601DateFormatter().string(from: d)
                case .error(let e): return e
                }
            }
            if let range = try? CellRange(refStr) {
                var results: [String] = []
                for row in range.start.row...range.end.row {
                    for col in range.start.column...range.end.column {
                        results.append(cellText(sheet[row, col]))
                    }
                }
                return results
            } else if let addr = try? CellAddress(refStr) {
                return [cellText(sheet[addr])]
            }
            return []
        }
    }

    // MARK: - Tables

    private func table(_ element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordTable {
        let tblPr = element.firstChild(localName: "tblPr")
        var table = WordTable(hasBorders: Self.hasBorders(tblPr))
        table.columnWidths = element.firstChild(localName: "tblGrid")?
            .children(localName: "gridCol").map { $0.points("w") ?? 0 } ?? []

        if let tblPr {
            if let styleVal = tblPr.firstChild(localName: "tblStyle")?.attribute(localName: "val"),
               styleVal != "TableNormal", styleVal != "TableGrid" {
                table.styleID = styleVal
            }
            if let jcVal = tblPr.firstChild(localName: "jc")?.attribute(localName: "val") {
                table.alignment = Self.alignment(jcVal)
            }
            if let tblBorders = tblPr.firstChild(localName: "tblBorders"),
               let parsed = parseBorders(tblBorders),
               !isDefaultGridBorders(parsed) {
                table.borders = parsed
            }
            if let tblMar = tblPr.firstChild(localName: "tblCellMar") {
                table.cellPadding = parseCellPadding(tblMar)
            }
        }

        for row in Self.unwrapped(element.elementChildren, localName: "tr", inScopeNamespaces: inScopeNamespaces) {
            let trPr = row.firstChild(localName: "trPr")
            var tableRow = WordTableRow(
                isHeader: trPr?.firstChild(localName: "tblHeader").map { WordXML.isOn($0) } ?? false
            )
            if let trHeight = trPr?.firstChild(localName: "trHeight") {
                tableRow.height = trHeight.points("val")
                tableRow.isExactHeight = trHeight.attribute(localName: "hRule") == "exact"
            }
            if let cantSplit = trPr?.firstChild(localName: "cantSplit") {
                tableRow.cantSplit = WordXML.isOn(cantSplit)
            }
            for cell in Self.unwrapped(row.elementChildren, localName: "tc", inScopeNamespaces: inScopeNamespaces) {
                let tcPr = cell.firstChild(localName: "tcPr")
                var tableCell = WordTableCell(blocks: try blocks(in: cell.elementChildren))
                tableCell.columnSpan = max(1, tcPr?.firstChild(localName: "gridSpan")?.intValue ?? 1)
                if let merge = tcPr?.firstChild(localName: "vMerge") {
                    tableCell.verticalMerge = merge.attribute(localName: "val") == "restart" ? .restart : .continue
                }
                if let shd = tcPr?.firstChild(localName: "shd") {
                    tableCell.backgroundColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
                }
                if let tcBorders = tcPr?.firstChild(localName: "tcBorders") {
                    tableCell.borders = parseBorders(tcBorders)
                }
                if let tcMar = tcPr?.firstChild(localName: "tcMar") {
                    tableCell.padding = parseCellPadding(tcMar)
                }
                if let vAlign = tcPr?.firstChild(localName: "vAlign")?.attribute(localName: "val") {
                    switch vAlign {
                    case "center": tableCell.verticalAlignment = .center
                    case "bottom": tableCell.verticalAlignment = .bottom
                    case "top": tableCell.verticalAlignment = .top
                    default: break
                    }
                }
                tableRow.cells.append(tableCell)
            }
            table.rows.append(tableRow)
        }
        return table
    }

    private func parseCellPadding(_ container: SwiftOfficeCore.XMLElement) -> WordCellPadding? {
        let top = container.firstChild(localName: "top")?.points("w")
        let bottom = container.firstChild(localName: "bottom")?.points("w")
        let left = (container.firstChild(localName: "left") ?? container.firstChild(localName: "start"))?.points("w")
        let right = (container.firstChild(localName: "right") ?? container.firstChild(localName: "end"))?.points("w")
        guard top != nil || bottom != nil || left != nil || right != nil else { return nil }
        return WordCellPadding(top: top ?? 3, bottom: bottom ?? 3, left: left ?? 5.4, right: right ?? 5.4)
    }

    private static func unwrapped(
        _ elements: [SwiftOfficeCore.XMLElement],
        localName: String,
        inScopeNamespaces: [String: String]
    ) -> [SwiftOfficeCore.XMLElement] {
        elements.flatMap { MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces) }
            .flatMap { element -> [SwiftOfficeCore.XMLElement] in
                switch element.localName {
                case localName:
                    return [element]
                case "sdt":
                    return unwrapped(
                        element.firstChild(localName: "sdtContent")?.elementChildren ?? [],
                        localName: localName,
                        inScopeNamespaces: inScopeNamespaces
                    )
                case "customXml":
                    return unwrapped(element.elementChildren, localName: localName, inScopeNamespaces: inScopeNamespaces)
                default:
                    return []
                }
            }
    }

    private static func hasBorders(_ tblPr: SwiftOfficeCore.XMLElement?) -> Bool {
        if let borders = tblPr?.firstChild(localName: "tblBorders") {
            return borders.elementChildren.contains {
                !["none", "nil"].contains($0.attribute(localName: "val") ?? "none")
            }
        }
        let style = tblPr?.firstChild(localName: "tblStyle")?.attribute(localName: "val")
        return style != nil && style != "TableNormal"
    }
}

// MARK: - Shared WordprocessingML Helpers

enum WordXML {
    static let emuPerPoint = 12_700.0

    static func isOn(_ element: SwiftOfficeCore.XMLElement, attribute: String = "val") -> Bool {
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
        "darkGray": "808080", "lightGray": "C0C0C0", "black": "000000", "white": "FFFFFF"
    ]
}

extension SwiftOfficeCore.XMLElement {
    var intValue: Int? { attribute(localName: "val").flatMap { Int($0) } }

    /// A twips attribute converted to points.
    func points(_ attribute: String) -> Double? {
        self.attribute(localName: attribute).flatMap(Double.init).map { $0 / 20 }
    }

    func firstDescendant(localName target: String) -> SwiftOfficeCore.XMLElement? {
        for child in elementChildren {
            if child.localName == target { return child }
            if let found = child.firstDescendant(localName: target) { return found }
        }
        return nil
    }
}
