import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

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
                if let srgb = slot.firstChild(localName: "srgbClr")?
                    .attribute(localName: "val").flatMap(WordXML.hexColor) {
                    colors[slot.localName] = srgb
                } else if let sys = slot.firstChild(localName: "sysClr")?
                    .attribute(localName: "lastClr").flatMap(WordXML.hexColor) {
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

    func resolveColor(
        _ element: SwiftOfficeCore.XMLElement,
        valAttribute: String = "val",
        prefix: String = ""
    ) -> String? {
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

// MARK: - Styles

/// Paragraph and character style facts the reader, writer, and renderer need from `styles.xml`.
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
                    let parsedFonts = WordPartReader.parseFonts(fonts, theme: theme)
                    resolved.defaultFontName = parsedFonts.latin
                    resolved.defaultEastAsianFontName = parsedFonts.eastAsian
                }
                if let sz = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), sz > 0 {
                    resolved.defaultFontSize = sz / 2
                }
            }
            if let spacing = docDefaults.firstChild(localName: "pPrDefault")?
                .firstChild(localName: "pPr")?.firstChild(localName: "spacing") {
                resolved.defaultSpacingAfter = spacing.points("after")
                let parsedLine = WordPartReader.parseLineSpacing(spacing)
                resolved.defaultLineSpacing = parsedLine.spacing
                resolved.defaultLineSpacingRule = parsedLine.rule
            }
        }

        for style in root.children(localName: "style") {
            guard let id = style.attribute(localName: "styleId") else { continue }
            allIDs.insert(id)
            let styleType = style.attribute(localName: "type") ?? "paragraph"
            let name = style.firstChild(localName: "name")?.attribute(localName: "val")
            if let name { idByName[name.lowercased()] = idByName[name.lowercased()] ?? id }
            let basedOn = style.firstChild(localName: "basedOn")?.attribute(localName: "val")
            let pPr = style.firstChild(localName: "pPr")
            let rPr = style.firstChild(localName: "rPr")

            var res = WordResolvedStyle(styleID: id, styleType: styleType, name: name, basedOn: basedOn)
            if let rPr {
                if let fonts = rPr.firstChild(localName: "rFonts") {
                    let parsedFonts = WordPartReader.parseFonts(fonts, theme: theme)
                    res.fontName = parsedFonts.latin
                    res.eastAsianFontName = parsedFonts.eastAsian
                }
                if let sz = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), sz > 0 {
                    res.fontSize = sz / 2
                }
                if let bEl = rPr.firstChild(localName: "b") { res.bold = WordXML.isOn(bEl) }
                if let iEl = rPr.firstChild(localName: "i") { res.italic = WordXML.isOn(iEl) }
                if let capsEl = rPr.firstChild(localName: "caps") { res.allCaps = WordXML.isOn(capsEl) }
                if let scEl = rPr.firstChild(localName: "smallCaps") { res.smallCaps = WordXML.isOn(scEl) }
                if let uEl = rPr.firstChild(localName: "u") {
                    let rawVal = uEl.attribute(localName: "val") ?? "single"
                    res.underline = rawVal != "none"
                    if let mapped = WordUnderlineStyle(rawValue: rawVal), mapped != .single, mapped != .none {
                        res.underlineStyle = mapped
                    }
                    res.underlineColor = theme.resolveColor(uEl, valAttribute: "color")
                }
                if let dsEl = rPr.firstChild(localName: "dstrike") {
                    let isDouble = WordXML.isOn(dsEl)
                    res.doubleStrikethrough = isDouble
                    if isDouble { res.strikethrough = true }
                } else if let sEl = rPr.firstChild(localName: "strike") {
                    res.strikethrough = WordXML.isOn(sEl)
                }
                if let cEl = rPr.firstChild(localName: "color") {
                    res.color = theme.resolveColor(cEl)
                }
                if let hl = rPr.firstChild(localName: "highlight")?.attribute(localName: "val") {
                    res.highlightColor = WordXML.highlightHex[hl]
                } else if let shd = rPr.firstChild(localName: "shd") {
                    res.highlightColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
                }
                if let sp = rPr.firstChild(localName: "spacing")?.points("val"), sp != 0 {
                    res.characterSpacing = sp
                }
                switch rPr.firstChild(localName: "vertAlign")?.attribute(localName: "val") {
                case "superscript": res.verticalPosition = .superscript
                case "subscript": res.verticalPosition = .subscript
                default: break
                }
                if let rtlEl = rPr.firstChild(localName: "rtl") {
                    res.isRightToLeft = WordXML.isOn(rtlEl)
                }
            }

            if let pPr {
                res.outlineLevel = pPr.firstChild(localName: "outlineLvl")?.intValue
                res.alignment = pPr.firstChild(localName: "jc")?
                    .attribute(localName: "val").flatMap(WordPartReader.alignment)
                if let spacing = pPr.firstChild(localName: "spacing") {
                    res.spacingBefore = spacing.points("before")
                    res.spacingAfter = spacing.points("after")
                    let parsedLine = WordPartReader.parseLineSpacing(spacing)
                    res.lineSpacing = parsedLine.spacing
                    res.lineSpacingRule = parsedLine.rule
                }
                if let ind = pPr.firstChild(localName: "ind") {
                    res.indentLeft = ind.points("left") ?? ind.points("start")
                    res.indentRight = ind.points("right") ?? ind.points("end")
                    if let hanging = ind.points("hanging") {
                        res.firstLineIndent = -hanging
                    } else {
                        res.firstLineIndent = ind.points("firstLine")
                    }
                }
                if let kn = pPr.firstChild(localName: "keepNext") { res.keepNext = WordXML.isOn(kn) }
                if let kl = pPr.firstChild(localName: "keepLines") { res.keepLines = WordXML.isOn(kl) }
                if let pb = pPr.firstChild(localName: "pageBreakBefore") { res.pageBreakBefore = WordXML.isOn(pb) }
                if let shd = pPr.firstChild(localName: "shd") {
                    res.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
                }
                if let pBdr = pPr.firstChild(localName: "pBdr") {
                    res.borders = WordPartReader.parseBordersStatic(pBdr, theme: theme)
                }
                if let bidiEl = pPr.firstChild(localName: "bidi") {
                    res.isRightToLeft = WordXML.isOn(bidiEl)
                }
            }
            resolved.stylesByID[id] = res

            guard styleType == "paragraph" else { continue }
            let numPr = pPr?.firstChild(localName: "numPr")
            paragraphStyles[id] = Style(
                name: name,
                basedOn: basedOn,
                outlineLevel: res.outlineLevel,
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
        let detectedVariant = (try? package.officeVariant()) ?? .docx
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
        let stylesRoot = try relatedRoot("styles")
        let styles = stylesRoot.map { WordStyleSheet($0, theme: theme) } ?? WordStyleSheet()
        let numbering = try relatedRoot("numbering").map { WordNumberingMap($0, stylesRoot: stylesRoot) }
            ?? WordNumberingMap()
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
            section.preservedSectPr = sectPr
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
            if let pgBorders = sectPr.firstChild(localName: "pgBorders") {
                section.pageBorders = WordPartReader.parseBordersStatic(pgBorders, theme: theme)
            }
            if let textDir = sectPr.firstChild(localName: "textDirection")?.attribute(localName: "val") {
                section.textDirection = WordPartReader.parseTextDirection(textDir)
            }
            if let bidiEl = sectPr.firstChild(localName: "bidi") {
                section.isRightToLeft = WordXML.isOn(bidiEl)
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
                let parsedBlocks = try reader(for: partPath).blocks(in: partRoot.elementChildren)
                section.preservedHeaderFooters["\(kind):\(refType)"] = WordPreservedPartSnapshot(
                    partPath: partPath,
                    blocks: parsedBlocks
                )
                return parsedBlocks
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

        let rawBodyChildren = (body?.elementChildren ?? []).flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNS)
        }

        var currentSlice: [SwiftOfficeCore.XMLElement] = []
        for element in rawBodyChildren {
            if element.localName == "sectPr" {
                continue
            }
            if element.localName == "p",
               let pPr = element.firstChild(localName: "pPr"),
               let inlineSectPr = pPr.firstChild(localName: "sectPr") {
                var strippedElement = element
                if let pPrIdx = strippedElement.children.firstIndex(where: {
                    if case .element(let child) = $0 { return child.localName == "pPr" }
                    return false
                }), case .element(var pPrCopy) = strippedElement.children[pPrIdx] {
                    pPrCopy.children.removeAll {
                        if case .element(let sub) = $0 { return sub.localName == "sectPr" }
                        return false
                    }
                    strippedElement.children[pPrIdx] = .element(pPrCopy)
                }

                let carrierBlocks = try mainReader.blocks(in: [strippedElement])
                let isPureBreakCarrier: Bool
                if carrierBlocks.count == 1, case .paragraph(let para) = carrierBlocks[0] {
                    isPureBreakCarrier = para.content.isEmpty
                        && para.list == nil
                        && para.style == .normal
                        && para.borders == nil
                        && para.shadingColor == nil
                        && para.bookmarks.isEmpty
                        && !para.pageBreakBefore
                } else {
                    isPureBreakCarrier = false
                }
                if !isPureBreakCarrier {
                    currentSlice.append(strippedElement)
                }
                let sectionBlocks = try mainReader.blocks(in: currentSlice)
                parsedSections.append(try parseSection(blocks: sectionBlocks, sectPr: inlineSectPr))
                currentSlice.removeAll(keepingCapacity: true)
            } else {
                currentSlice.append(element)
            }
        }

        let finalBlocks = try mainReader.blocks(in: currentSlice)
        let finalSectPr = body?.firstChild(localName: "sectPr")
        parsedSections.append(try parseSection(blocks: finalBlocks, sectPr: finalSectPr))

        var footnotes: [WordNote] = []
        if let footnotesPath = relatedPath("footnotes"),
           let fnRoot = try package.xmlPart(footnotesPath, limits: limits)?.root {
            let fnReader = reader(for: footnotesPath)
            for fnEl in fnRoot.children(localName: "footnote") {
                let noteType = fnEl.attribute(localName: "type")
                if noteType == "separator" || noteType == "continuationSeparator" || noteType == "continuationNotice" {
                    continue
                }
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
                if noteType == "separator" || noteType == "continuationSeparator" || noteType == "continuationNotice" {
                    continue
                }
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
            properties: docProps,
            variant: detectedVariant
        )
        document.sourcePackage = data.isEmpty ? nil : data
        document.resolvedStyles = styles.resolved
        document.numberingMap = numbering
        if !data.isEmpty {
            document.importedSnapshot = WordSnapshotBox(WordContentSnapshot(from: document))
        }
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
                footer: margins.points("footer") ?? 36,
                gutter: max(0, margins.points("gutter") ?? 0)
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

    private struct MultiParagraphTOCTracker {
        var blockIndex: Int
        var maxLevel: Int
        var format: WordRunFormat
        var depth: Int
        var cachedLines: [String]
    }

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

    func blocks(
        in elements: [SwiftOfficeCore.XMLElement],
        activeSDT: WordContentControlInfo? = nil
    ) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        var tocTracker: MultiParagraphTOCTracker?
        let unwrappedElements = elements.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }

        for element in unwrappedElements {
            if var tracker = tocTracker, element.localName == "p" {
                let (newDepth, closed, trailingParagraph) = try consumeMultiParagraphTOC(
                    paragraphElement: element,
                    currentDepth: tracker.depth,
                    activeSDT: activeSDT
                )
                let lineText = Self.visibleTextBeforeTOCClose(element).trimmingCharacters(in: .whitespacesAndNewlines)
                if !lineText.isEmpty {
                    tracker.cachedLines.append(lineText)
                }
                if closed {
                    updateTOCCachedResult(in: &blocks, tracker: tracker)
                    tocTracker = nil
                    if let trailingParagraph {
                        blocks.append(.paragraph(trailingParagraph))
                    }
                } else {
                    tracker.depth = newDepth
                    tocTracker = tracker
                }
                continue
            }

            switch element.localName {
            case "p":
                var openedTOC: (maxLevel: Int, format: WordRunFormat, depth: Int, firstLine: String)?
                var paragraph = try self.paragraph(element, unclosedTOC: &openedTOC)
                if let activeSDT, paragraph.contentControl == nil {
                    paragraph.contentControl = activeSDT
                }
                if let opened = openedTOC {
                    blocks.append(.paragraph(paragraph))
                    tocTracker = MultiParagraphTOCTracker(
                        blockIndex: blocks.count - 1,
                        maxLevel: opened.maxLevel,
                        format: opened.format,
                        depth: opened.depth,
                        cachedLines: opened.firstLine.isEmpty ? [] : [opened.firstLine]
                    )
                } else if paragraph.content == [.pageBreak]
                            && paragraph.contentControl == nil
                            && paragraph.bookmarks.isEmpty {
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
            case "oMathPara", "oMath":
                let math = makeMath(from: element)
                blocks.append(.paragraph(WordParagraph(content: [.math(math)])))
            case "altChunk":
                blocks.append(.preserved(makePreservedElement(from: element)))
            case "customXml", "ins", "moveTo":
                blocks += try self.blocks(in: element.elementChildren, activeSDT: activeSDT)
            default:
                continue
            }
        }

        if let remaining = tocTracker {
            updateTOCCachedResult(in: &blocks, tracker: remaining)
        }
        return blocks
    }

    private func consumeMultiParagraphTOC(
        paragraphElement: SwiftOfficeCore.XMLElement,
        currentDepth: Int,
        activeSDT: WordContentControlInfo?
    ) throws(OfficeError) -> (newDepth: Int, closed: Bool, trailing: WordParagraph?) {
        var depth = currentDepth
        var closed = false
        var elementsAfterClose: [SwiftOfficeCore.XMLElement] = []

        func scan(_ el: SwiftOfficeCore.XMLElement) {
            for child in el.elementChildren {
                if closed {
                    continue
                }
                if child.localName == "fldChar" {
                    switch child.attribute(localName: "fldCharType") {
                    case "begin":
                        depth += 1
                    case "end":
                        depth -= 1
                        if depth <= 0 {
                            closed = true
                        }
                    default:
                        break
                    }
                } else {
                    scan(child)
                }
            }
        }

        for topChild in paragraphElement.elementChildren where topChild.localName != "pPr" {
            if closed {
                elementsAfterClose.append(topChild)
            } else {
                scan(topChild)
            }
        }

        if closed, !elementsAfterClose.isEmpty {
            var state = InlineCollectorState()
            try collectInlines(elementsAfterClose, link: nil, activeSDT: activeSDT, inDeletion: false, state: &state)
            state.finalizeUnclosedFields()
            let inlines = WordInline.coalescedTextRuns(state.output)
            if !inlines.isEmpty {
                var trailing = WordParagraph(content: inlines)
                trailing.contentControl = activeSDT
                return (0, true, trailing)
            }
        }
        return (depth, closed, nil)
    }

    private static func visibleTextBeforeTOCClose(_ element: SwiftOfficeCore.XMLElement) -> String {
        var result = ""
        var inInstruction = false
        var stopped = false
        var localDepth = 0

        func walk(_ el: SwiftOfficeCore.XMLElement) {
            guard !stopped else { return }
            switch el.localName {
            case "pPr", "rPr", "del", "moveFrom", "instrText", "delInstrText":
                return
            case "fldChar":
                switch el.attribute(localName: "fldCharType") {
                case "begin":
                    localDepth += 1
                    inInstruction = true
                case "separate":
                    inInstruction = false
                case "end":
                    if localDepth > 0 {
                        localDepth -= 1
                        inInstruction = false
                    } else {
                        stopped = true
                    }
                default:
                    break
                }
            case "t":
                if !inInstruction { result += el.textContent }
            case "tab", "ptab":
                if !inInstruction { result += "\t" }
            default:
                el.elementChildren.forEach(walk)
            }
        }
        walk(element)
        return result
    }

    private func updateTOCCachedResult(in blocks: inout [WordBlock], tracker: MultiParagraphTOCTracker) {
        guard blocks.indices.contains(tracker.blockIndex),
              case .paragraph(var para) = blocks[tracker.blockIndex] else { return }
        let cached = tracker.cachedLines.joined(separator: "\n")
        guard !cached.isEmpty else { return }
        for idx in para.content.indices {
            if case .field(var field) = para.content[idx], case .toc = field.kind {
                field.cachedResult = cached
                para.content[idx] = .field(field)
                blocks[tracker.blockIndex] = .paragraph(para)
                return
            }
        }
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
        var ignored: (maxLevel: Int, format: WordRunFormat, depth: Int, firstLine: String)?
        return try paragraph(element, unclosedTOC: &ignored)
    }

    private func paragraph(
        _ element: SwiftOfficeCore.XMLElement,
        unclosedTOC: inout (maxLevel: Int, format: WordRunFormat, depth: Int, firstLine: String)?
    ) throws(OfficeError) -> WordParagraph {
        let pPr = element.firstChild(localName: "pPr")
        let styleID = pPr?.firstChild(localName: "pStyle")?.attribute(localName: "val")
        var paragraph = WordParagraph(style: styles.paragraphStyle(for: styleID))

        if let pPr {
            paragraph.alignment = pPr.firstChild(localName: "jc")?.attribute(localName: "val").flatMap(Self.alignment)
            if let spacing = pPr.firstChild(localName: "spacing") {
                paragraph.spacingBefore = spacing.points("before")
                paragraph.spacingAfter = spacing.points("after")
                let parsedLine = Self.parseLineSpacing(spacing)
                paragraph.lineSpacing = parsedLine.spacing
                paragraph.lineSpacingRule = parsedLine.rule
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
                paragraph.borders = Self.parseBordersStatic(pBdr, theme: theme)
            }
            if let tabs = pPr.firstChild(localName: "tabs") {
                paragraph.tabStops = parseTabStops(tabs)
            }
            if let bidi = pPr.firstChild(localName: "bidi") {
                paragraph.isRightToLeft = WordXML.isOn(bidi)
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

        var foundBookmarks: [String] = []
        Self.collectBookmarkNames(in: element, into: &foundBookmarks)
        paragraph.bookmarks = foundBookmarks

        var state = InlineCollectorState()
        try collectInlines(element.elementChildren, link: nil, activeSDT: nil, inDeletion: false, state: &state)

        if !state.fieldStack.isEmpty,
           let outer = state.fieldStack.first,
           let tocField = Self.makeField(
               instruction: outer.instruction,
               cached: "",
               format: outer.firstFormat ?? WordRunFormat()
           ),
           case .toc(let maxLvl) = tocField.kind {
            let firstLine = outer.cachedText.trimmingCharacters(in: .whitespacesAndNewlines)
            unclosedTOC = (maxLvl, tocField.format, state.fieldStack.count, firstLine)
            state.fieldStack.removeAll()
            state.output.append(.field(tocField))
        } else {
            state.finalizeUnclosedFields()
        }

        paragraph.content = WordInline.coalescedTextRuns(state.output)
        return paragraph
    }

    private static func collectBookmarkNames(in element: SwiftOfficeCore.XMLElement, into list: inout [String]) {
        for child in element.elementChildren {
            if child.localName == "bookmarkStart",
               let name = child.attribute(localName: "name"),
               !name.isEmpty,
               name != "_GoBack",
               !list.contains(name) {
                list.append(name)
            } else if child.localName != "tbl" && child.localName != "txbxContent" {
                collectBookmarkNames(in: child, into: &list)
            }
        }
    }

    private struct ActiveComplexField {
        var instruction = ""
        var inResult = false
        var cachedText = ""
        var resultInlines: [WordInline] = []
        var firstFormat: WordRunFormat?
    }

    private struct InlineCollectorState {
        var output: [WordInline] = []
        var fieldStack: [ActiveComplexField] = []

        mutating func emit(_ inline: WordInline) {
            if !fieldStack.isEmpty {
                let idx = fieldStack.count - 1
                if fieldStack[idx].inResult {
                    fieldStack[idx].resultInlines.append(inline)
                    switch inline {
                    case .text(let r):
                        if fieldStack[idx].firstFormat == nil { fieldStack[idx].firstFormat = r.format }
                        fieldStack[idx].cachedText += r.text
                    case .tab:
                        fieldStack[idx].cachedText += "\t"
                    case .lineBreak, .columnBreak:
                        fieldStack[idx].cachedText += "\n"
                    default:
                        break
                    }
                }
            } else {
                output.append(inline)
            }
        }

        mutating func finalizeField(_ finished: ActiveComplexField, fallbackFormat: WordRunFormat) {
            if let hlinkTarget = WordPartReader.parseHyperlinkFieldTarget(finished.instruction) {
                for item in finished.resultInlines {
                    if case .text(var run) = item {
                        if run.link == nil { run.link = hlinkTarget }
                        emit(.text(run))
                    } else {
                        emit(item)
                    }
                }
                return
            }
            if let built = WordPartReader.makeField(
                instruction: finished.instruction,
                cached: finished.cachedText,
                format: finished.firstFormat ?? fallbackFormat
            ) {
                emit(.field(built))
            } else {
                for item in finished.resultInlines {
                    emit(item)
                }
            }
        }

        mutating func finalizeUnclosedFields() {
            while let field = fieldStack.popLast() {
                finalizeField(field, fallbackFormat: field.firstFormat ?? WordRunFormat())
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
                if let hlinkTarget = Self.parseHyperlinkFieldTarget(instr) {
                    for item in subState.output {
                        if case .text(var r) = item {
                            if r.link == nil { r.link = hlinkTarget }
                            state.emit(.text(r))
                        } else {
                            state.emit(item)
                        }
                    }
                } else {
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
            case "oMathPara", "oMath":
                state.emit(.math(makeMath(from: element)))
            case "sdt":
                let info = Self.parseSDTInfo(element.firstChild(localName: "sdtPr")) ?? activeSDT
                let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                try collectInlines(children, link: link, activeSDT: info, inDeletion: inDeletion, state: &state)
            case "pict", "object":
                state.emit(.preserved(makePreservedElement(from: element)))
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
        let format = runFormat(element.firstChild(localName: "rPr"), isHyperlink: link != nil)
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
                        state.finalizeField(finished, fallbackFormat: format)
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
                switch child.attribute(localName: "type") {
                case "page": state.emit(.pageBreak)
                case "column": state.emit(.columnBreak)
                default: state.emit(.lineBreak)
                }
            case "cr":
                state.emit(.lineBreak)
            case "noBreakHyphen":
                emitText("\u{2011}")
            case "softHyphen":
                emitText("\u{00AD}")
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
            case "ruby":
                if let ruby = parseRuby(child) {
                    state.emit(.ruby(ruby))
                }
            case "pict", "object":
                state.emit(.preserved(makePreservedElement(from: child)))
            case "oMathPara", "oMath":
                state.emit(.math(makeMath(from: child)))
            default:
                continue
            }
        }
    }

    // MARK: - Preserved Subtrees & Math Builders

    private func makeMath(from element: SwiftOfficeCore.XMLElement) -> WordMath {
        let text = WordMathCodec.extractText(from: element)
        let preserved = WordPreservedElement(
            elementName: element.localName,
            plainText: text,
            xml: element,
            relationships: captureRelationships(in: element)
        )
        return WordMath(text, isDisplay: element.localName == "oMathPara", preservedElement: preserved)
    }

    private func makePreservedElement(from element: SwiftOfficeCore.XMLElement) -> WordPreservedElement {
        let text = WordPlainText.extractXMLText(element)
        return WordPreservedElement(
            elementName: element.localName,
            plainText: text,
            xml: element,
            relationships: captureRelationships(in: element)
        )
    }

    private static let relationshipAttributeLocalNames: Set<String> = [
        "id", "embed", "link", "dm", "lo", "qs", "cs", "pict", "relid", "href"
    ]

    private func captureRelationships(in element: SwiftOfficeCore.XMLElement) -> [PreservedRelationship] {
        var captured: [PreservedRelationship] = []
        var seen = Set<String>()

        func walk(_ el: SwiftOfficeCore.XMLElement) {
            for attr in el.attributes {
                let isRelAttr = attr.prefix == "r" || attr.prefix == "o" || attr.prefix == "v"
                    || Self.relationshipAttributeLocalNames.contains(attr.localName)
                guard isRelAttr,
                      let rel = relationships[attr.value],
                      seen.insert(rel.id).inserted else { continue }
                let normalizedTarget = rel.isExternal
                    ? rel.target
                    : OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                captured.append(PreservedRelationship(
                    oldId: rel.id,
                    type: rel.type,
                    target: normalizedTarget,
                    isExternal: rel.isExternal
                ))
            }
            el.elementChildren.forEach(walk)
        }
        walk(element)
        return captured
    }

    // MARK: - Field Parsing

    static func parseHyperlinkFieldTarget(_ instruction: String) -> String? {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let tokens = tokenizeFieldInstruction(trimmed)
        guard let first = tokens.first, first.uppercased() == "HYPERLINK" else { return nil }

        var url: String?
        var anchor: String?
        var idx = 1
        while idx < tokens.count {
            let tok = tokens[idx]
            if tok.lowercased() == "\\l", idx + 1 < tokens.count {
                anchor = tokens[idx + 1]
                idx += 2
            } else if tok.hasPrefix("\\") {
                idx += (idx + 1 < tokens.count && !tokens[idx + 1].hasPrefix("\\")) ? 2 : 1
            } else if url == nil {
                url = tok
                idx += 1
            } else {
                idx += 1
            }
        }

        if let url, !url.isEmpty, let anchor, !anchor.isEmpty {
            return "\(url)#\(anchor)"
        }
        if let url, !url.isEmpty { return url }
        if let anchor, !anchor.isEmpty { return "#\(anchor)" }
        return nil
    }

    private static func tokenizeFieldInstruction(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                if !inQuotes && !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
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

    // MARK: - Formatting Helpers

    static func alignment(_ value: String) -> WordAlignment? {
        switch value {
        case "left", "start": .left
        case "center": .center
        case "right", "end": .right
        case "both", "distribute", "lowKashida", "mediumKashida", "highKashida", "thaiDistribute": .justify
        default: nil
        }
    }

    static func parseTextDirection(_ raw: String) -> WordTextDirection? {
        if let exact = WordTextDirection(rawValue: raw) { return exact }
        switch raw {
        case "tb-rl", "tbRl": return .topToBottomRightToLeft
        case "bt-lr", "btLr": return .bottomToTopLeftToRight
        case "lr-tb", "lrTb": return .leftToRightTopToBottom
        case "lr-bt", "lrBt": return .leftToRightBottomToTop
        case "lr-tb-v": return .leftToRightTopToBottomRotated
        case "tb-rl-v": return .topToBottomRightToLeftRotated
        case "tb-lr-v": return .topToBottomLeftToRightRotated
        default: return nil
        }
    }

    static func parseFonts(
        _ fonts: SwiftOfficeCore.XMLElement,
        theme: WordThemeMap
    ) -> (latin: String?, eastAsian: String?, complexScript: String?) {
        let latin = fonts.attribute(localName: "ascii")
            ?? fonts.attribute(localName: "hAnsi")
            ?? theme.resolveThemeFont(
                fonts.attribute(localName: "asciiTheme") ?? fonts.attribute(localName: "hAnsiTheme")
            )
        let ea = fonts.attribute(localName: "eastAsia")
            ?? theme.resolveThemeFont(fonts.attribute(localName: "eastAsiaTheme"))
        let cs = fonts.attribute(localName: "cs")
        return (latin, ea, cs)
    }

    static func parseLineSpacing(
        _ spacing: SwiftOfficeCore.XMLElement
    ) -> (spacing: Double?, rule: WordLineSpacingRule?) {
        let rule = spacing.attribute(localName: "lineRule") ?? "auto"
        guard let line = spacing.attribute(localName: "line").flatMap(Double.init), line > 0 else {
            return (nil, nil)
        }
        switch rule {
        case "exact":
            return (line / 20, .exact)
        case "atLeast":
            return (line / 20, .atLeast)
        default:
            return (line / 240, nil)
        }
    }

    func runFormat(_ rPr: SwiftOfficeCore.XMLElement?, isHyperlink: Bool = false) -> WordRunFormat {
        guard let rPr else { return WordRunFormat() }
        var format = WordRunFormat()
        if let rStyle = rPr.firstChild(localName: "rStyle")?.attribute(localName: "val"), !rStyle.isEmpty {
            let isDefaultHlink = isHyperlink && (rStyle == "Hyperlink" || rStyle == styles.idByName["hyperlink"])
            if !isDefaultHlink {
                format.styleID = rStyle
            }
        }
        func on(_ name: String) -> Bool { rPr.firstChild(localName: name).map { WordXML.isOn($0) } ?? false }
        format.bold = on("b")
        format.italic = on("i")
        let singleStrike = on("strike")
        let doubleStrike = on("dstrike")
        format.strikethrough = singleStrike || doubleStrike
        format.doubleStrikethrough = doubleStrike
        format.smallCaps = on("smallCaps")
        format.allCaps = on("caps")
        format.isRightToLeft = on("rtl")

        if let underline = rPr.firstChild(localName: "u") {
            let rawVal = underline.attribute(localName: "val") ?? "single"
            format.underline = rawVal != "none"
            if let mapped = WordUnderlineStyle(rawValue: rawVal), mapped != .single, mapped != .none {
                format.underlineStyle = mapped
            }
            format.underlineColor = theme.resolveColor(underline, valAttribute: "color")
        }
        if let fonts = rPr.firstChild(localName: "rFonts") {
            let parsed = Self.parseFonts(fonts, theme: theme)
            format.fontName = parsed.latin ?? parsed.eastAsian ?? parsed.complexScript
            if let ea = parsed.eastAsian, ea != format.fontName {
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

    private static func parseBorder(
        _ element: SwiftOfficeCore.XMLElement?,
        theme: WordThemeMap
    ) -> WordBorder? {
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

    static func parseBordersStatic(
        _ container: SwiftOfficeCore.XMLElement,
        theme: WordThemeMap
    ) -> WordBorders? {
        let top = parseBorder(container.firstChild(localName: "top"), theme: theme)
        let bottom = parseBorder(container.firstChild(localName: "bottom"), theme: theme)
        let left = parseBorder(
            container.firstChild(localName: "left") ?? container.firstChild(localName: "start"),
            theme: theme
        )
        let right = parseBorder(
            container.firstChild(localName: "right") ?? container.firstChild(localName: "end"),
            theme: theme
        )
        let insideH = parseBorder(container.firstChild(localName: "insideH"), theme: theme)
        let insideV = parseBorder(container.firstChild(localName: "insideV"), theme: theme)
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

    // MARK: - Drawings (Images, Charts, Shapes & Preserved Diagrams)

    private func parseDrawing(_ drawing: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordInline? {
        let isAnchor = drawing.firstChild(localName: "anchor") != nil
        guard let container = drawing.firstChild(localName: "inline") ?? drawing.firstChild(localName: "anchor") else {
            return .preserved(makePreservedElement(from: drawing))
        }
        let extent = container.firstChild(localName: "extent")
        let widthPt = (extent?.attribute(localName: "cx").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        let heightPt = (extent?.attribute(localName: "cy").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        let docPr = container.firstChild(localName: "docPr")
        let rawAlt = docPr?.attribute(localName: "descr") ?? docPr?.attribute(localName: "title")
        let altText = (rawAlt?.isEmpty == false) ? rawAlt : nil

        // 1. ChartML
        if let chartEl = container.firstDescendant(localName: "chart"),
           let chartRelID = chartEl.attribute(localName: "id"),
           let rel = relationships[chartRelID], !rel.isExternal {
            let chartPath = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
            if let chartRoot = try package.xmlPart(chartPath, limits: limits)?.root {
                let valueLookup = makeEmbeddedWorkbookLookup(forChartPart: chartPath)
                if let slideChart = DrawingMLChartReader.read(
                    chartRoot,
                    values: valueLookup,
                    preferReferencedValues: false
                ) {
                    var wordChart = WordChart(
                        slideChart,
                        width: widthPt > 0 ? widthPt : 432,
                        height: heightPt > 0 ? heightPt : 252,
                        altText: altText
                    )
                    wordChart.preservedChartPart = WordPreservedChartSnapshot(
                        chartPath: chartPath,
                        chart: slideChart
                    )
                    return .chart(wordChart)
                }
            }
        }

        // 2. Group shapes (`wpg:wgp`), SmartArt (`dgm:relIds`), or Canvases (`wpc:wpc`) -> preserve losslessly
        if container.firstDescendant(localName: "relIds") != nil
            || container.firstDescendant(localName: "wgp") != nil
            || container.firstDescendant(localName: "wpc") != nil {
            return .preserved(makePreservedElement(from: drawing))
        }

        // 3. Raster / Vector Picture (`a:blip`)
        if let blip = container.firstDescendant(localName: "blip") {
            let svgEmbed = blip.firstDescendant(localName: "svgBlip")?.attribute(localName: "embed")
            let primaryEmbed = blip.attribute(localName: "embed")
            if let id = primaryEmbed ?? svgEmbed,
               let rel = relationships[id], !rel.isExternal {
                let path = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                if let data = package.partData(path) {
                    let fileName = (path as NSString).lastPathComponent
                    let ext = (fileName as NSString).pathExtension.lowercased()
                    let format = ext == "jpg"
                        ? .jpeg
                        : ImageFormat.allCases.first { $0.fileExtension == ext && $0 != .unknown }
                    var placement: WordImagePlacement = .inline
                    var hAnchor: WordHorizontalAnchor = .column
                    var vAnchor: WordVerticalAnchor = .paragraph
                    var preservedPoly: SwiftOfficeCore.XMLElement?

                    if isAnchor {
                        let posH = container.firstChild(localName: "positionH")
                        let posV = container.firstChild(localName: "positionV")
                        if let rawHRel = posH?.attribute(localName: "relativeFrom"),
                           let parsedH = WordHorizontalAnchor(rawValue: rawHRel) {
                            hAnchor = parsedH
                        }
                        if let rawVRel = posV?.attribute(localName: "relativeFrom"),
                           let parsedV = WordVerticalAnchor(rawValue: rawVRel) {
                            vAnchor = parsedV
                        }
                        let hRaw = posH?.firstChild(localName: "posOffset")?.textContent
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let hOffsetEMU = hRaw.flatMap(Double.init) ?? 0
                        let vRaw = posV?.firstChild(localName: "posOffset")?.textContent
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let vOffsetEMU = vRaw.flatMap(Double.init) ?? 0

                        let wrap: WordWrapMode
                        if container.firstChild(localName: "wrapSquare") != nil {
                            wrap = .square
                        } else if let tight = container.firstChild(localName: "wrapTight") {
                            wrap = .tight
                            preservedPoly = tight.firstChild(localName: "wrapPolygon")
                        } else if let through = container.firstChild(localName: "wrapThrough") {
                            wrap = .through
                            preservedPoly = through.firstChild(localName: "wrapPolygon")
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
                    var img = WordImage(
                        asset: ImageAsset(data: data, formatHint: format, suggestedFileName: fileName),
                        width: widthPt,
                        height: heightPt,
                        altText: altText,
                        placement: placement,
                        horizontalAnchor: hAnchor,
                        verticalAnchor: vAnchor
                    )
                    img.preservedWrapPolygon = preservedPoly
                    return .image(img)
                }
            }
        }

        // 4. WordprocessingShape (`wps:wsp`)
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

        return .preserved(makePreservedElement(from: drawing))
    }

    private func resolveDrawingMLColor(_ container: SwiftOfficeCore.XMLElement) -> String? {
        if let srgb = container.firstChild(localName: "srgbClr")?
            .attribute(localName: "val").flatMap(WordXML.hexColor) {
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

    private func makeEmbeddedWorkbookLookup(forChartPart chartPath: String) -> (@Sendable (String) -> [String])? {
        let chartRels = package.relationships(for: chartPath)
        guard let wbRel = chartRels.first(where: { !$0.isExternal && $0.target.lowercased().hasSuffix(".xlsx") }) else {
            return nil
        }
        let wbPath = OPCPackage.resolveTarget(wbRel.target, relativeTo: chartPath)
        guard let wbData = package.partData(wbPath) else {
            return nil
        }
        return DrawingMLChartWorkbookCodec.makeLookup(workbookData: wbData, limits: limits)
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
            if let bidiVis = tblPr.firstChild(localName: "bidiVisual") {
                table.isRightToLeft = WordXML.isOn(bidiVis)
            }
            if let tblBorders = tblPr.firstChild(localName: "tblBorders"),
               let parsed = Self.parseBordersStatic(tblBorders, theme: theme),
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
                    tableCell.borders = Self.parseBordersStatic(tcBorders, theme: theme)
                }
                if let tcMar = tcPr?.firstChild(localName: "tcMar") {
                    tableCell.padding = parseCellPadding(tcMar)
                }
                if let textDir = tcPr?.firstChild(localName: "textDirection")?.attribute(localName: "val") {
                    tableCell.textDirection = Self.parseTextDirection(textDir)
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
        "blue": "0000FF", "red": "FF0000", "darkBlue": "000080", "darkCyan": "008080", "darkGreen": "008000",
        "darkMagenta": "800080", "darkRed": "800000", "darkYellow": "808000",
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
