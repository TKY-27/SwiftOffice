import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension WordDocument {
    /// Opens a Word file. Files with macros throw `OfficeError.macrosNotAllowed` unless you allow them.
    public init(
        contentsOf url: URL,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        try self.init(
            data: limits.readLocalFile(url),
            password: password,
            limits: limits,
            allowMacros: allowMacros
        )
    }

    /// Opens a Word file from memory. Files with macros throw `OfficeError.macrosNotAllowed` unless you allow them.
    public init(
        data: Data,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        self = try WordReader.read(
            data: OOXMLCrypto.open(data, password: password, limits: limits),
            limits: limits,
            allowMacros: allowMacros
        )
    }

    package init(
        package: OPCPackage,
        original: Data,
        limits: SecurityLimits,
        allowMacros: Bool = false
    ) throws(OfficeError) {
        self = try WordReader.read(
            package: package,
            data: original,
            limits: limits,
            allowMacros: allowMacros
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
    var majorComplexScriptFont: String?
    var minorComplexScriptFont: String?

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
                let cs = major.firstChild(localName: "cs")?.attribute(localName: "typeface")
                if let cs, !cs.isEmpty { majorComplexScriptFont = cs }
            }
            if let minor = fontScheme.firstChild(localName: "minorFont") {
                minorLatinFont = minor.firstChild(localName: "latin")?.attribute(localName: "typeface")
                let ea = minor.firstChild(localName: "ea")?.attribute(localName: "typeface")
                if let ea, !ea.isEmpty { minorEastAsianFont = ea }
                let cs = minor.firstChild(localName: "cs")?.attribute(localName: "typeface")
                if let cs, !cs.isEmpty { minorComplexScriptFont = cs }
            }
        }
    }

    /// The colours for drawings, which can also change them.
    var drawingTheme: Theme {
        func color(_ slot: String) -> OfficeColor { .hex(colors[slot] ?? "000000") }
        var theme = Theme(palette: ThemePalette(
            dark1: color("dk1"), light1: color("lt1"), dark2: color("dk2"), light2: color("lt2"),
            accent1: color("accent1"), accent2: color("accent2"), accent3: color("accent3"), accent4: color("accent4"),
            accent5: color("accent5"), accent6: color("accent6"), hyperlink: color("hlink"), followedHyperlink: color("folHlink")
        ))
        if let majorLatinFont { theme.fonts.major.latin = majorLatinFont }
        if let minorLatinFont { theme.fonts.minor.latin = minorLatinFont }
        return theme
    }

    func resolveColor(
        _ element: SwiftOfficeCore.XMLElement,
        valAttribute: String = "val",
        prefix: String = ""
    ) -> OfficeColor? {
        resolveHex(element, valAttribute: valAttribute, prefix: prefix).map(OfficeColor.hex)
    }

    private func resolveHex(_ element: SwiftOfficeCore.XMLElement, valAttribute: String, prefix: String) -> String? {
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
        let slot: String = switch rawToken {
        case "dark1", "tx1", "text1": "dk1"
        case "light1", "bg1", "background1": "lt1"
        case "dark2", "tx2", "text2": "dk2"
        case "light2", "bg2", "background2": "lt2"
        case "hyperlink": "hlink"
        case "followedHyperlink": "folHlink"
        default: rawToken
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
        case "majorHAnsi", "majorAscii", "+mj-lt": return majorLatinFont
        case "minorHAnsi", "minorAscii", "+mn-lt": return minorLatinFont
        case "majorEastAsia", "+mj-ea": return majorEastAsianFont ?? majorLatinFont
        case "minorEastAsia", "+mn-ea": return minorEastAsianFont ?? minorLatinFont
        case "majorBidi": return majorComplexScriptFont ?? majorLatinFont
        case "minorBidi": return minorComplexScriptFont ?? minorLatinFont
        default: return nil
        }
    }
}

// MARK: - Styles (`paragraph`, `character` and `table`)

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
    var resolved = WordResolvedStyleSheet()

    init() {}

    init(_ root: SwiftOfficeCore.XMLElement, theme: WordThemeMap = WordThemeMap()) {
        let docDefaults = root.firstChild(localName: "docDefaults")
        var defaults = WordResolvedStyle(styleID: "")
        Self.applyRunProperties(
            docDefaults?.firstChild(localName: "rPrDefault")?.firstChild(localName: "rPr"), to: &defaults, theme: theme
        )
        Self.applyParagraphProperties(
            docDefaults?.firstChild(localName: "pPrDefault")?.firstChild(localName: "pPr"), to: &defaults, theme: theme
        )
        resolved.defaults = defaults
        resolved.languages.value = docDefaults?.firstChild(localName: "rPrDefault")?.firstChild(localName: "rPr")?
            .firstChild(localName: "lang").map { WordBoxed(($0.attribute(localName: "val"), $0.attribute(localName: "eastAsia"))) }

        for style in root.children(localName: "style") {
            guard let id = style.attribute(localName: "styleId") else { continue }
            let styleType = style.attribute(localName: "type") ?? "paragraph"
            let name = style.firstChild(localName: "name")?.attribute(localName: "val")
            if let name { idByName[name.lowercased()] = idByName[name.lowercased()] ?? id }
            let basedOn = style.firstChild(localName: "basedOn")?.attribute(localName: "val")

            if styleType == "table" {
                resolved.tableStylesByID[id] = Self.parseTableStyle(
                    style, id: id, name: name, basedOn: basedOn, theme: theme
                )
                continue
            }

            let pPr = style.firstChild(localName: "pPr")
            let rPr = style.firstChild(localName: "rPr")
            var res = WordResolvedStyle(styleID: id, styleType: styleType, name: name, basedOn: basedOn)
            Self.applyRunProperties(rPr, to: &res, theme: theme)
            Self.applyParagraphProperties(pPr, to: &res, theme: theme)
            res.frame = pPr?.firstChild(localName: "framePr")
            resolved.stylesByID[id] = res

            guard styleType == "paragraph" else { continue }
            paragraphStyles[id] = Style(
                name: name,
                basedOn: basedOn,
                outlineLevel: res.outlineLevel,
                numbering: res.numbering.map { ($0.numID, $0.level) }
            )
            if let key = name?.lowercased(), resolved.paragraphStyleIDByName[key] == nil {
                resolved.paragraphStyleIDByName[key] = id
            }
            if WordXML.isOn(style, attribute: "default") {
                defaultParagraphStyleID = id
                resolved.defaultParagraphStyleID = id
            }
        }
        for id in resolved.shortenChains() { paragraphStyles[id]?.basedOn = nil }
    }

    /// The factor of `w:w`, in percent with or without a sign.
    static func characterScale(_ element: SwiftOfficeCore.XMLElement?) -> Double? {
        let value = element?.attribute(localName: "val").flatMap { Double($0.hasSuffix("%") ? $0.dropLast() : $0[...]) }
        return value.flatMap { (1...600).contains($0) ? $0 / 100 : nil }
    }

    static func applyRunProperties(
        _ rPr: SwiftOfficeCore.XMLElement?,
        to res: inout WordResolvedStyle,
        theme: WordThemeMap
    ) {
        guard let rPr else { return }
        if let fonts = rPr.firstChild(localName: "rFonts") {
            let parsed = WordPartReader.parseFonts(fonts, theme: theme)
            res.fontName = parsed.latin
            res.eastAsianFontName = parsed.eastAsian
            res.complexScriptFontName = parsed.complexScript
        }
        if let sz = rPr.firstChild(localName: "sz")?.attribute(localName: "val").flatMap(Double.init), sz > 0 {
            res.fontSize = sz / 2
        }
        if let bEl = rPr.firstChild(localName: "b") { res.isBold = WordXML.isOn(bEl) }
        if let iEl = rPr.firstChild(localName: "i") { res.isItalic = WordXML.isOn(iEl) }
        if let size = rPr.firstChild(localName: "szCs")?.attribute(localName: "val").flatMap(Double.init), size > 0 {
            res.complexFontSize = size / 2
        }
        if let bold = rPr.firstChild(localName: "bCs") { res.complexBold = WordXML.isOn(bold) }
        if let italic = rPr.firstChild(localName: "iCs") { res.complexItalic = WordXML.isOn(italic) }
        if let capsEl = rPr.firstChild(localName: "caps") { res.isAllCaps = WordXML.isOn(capsEl) }
        if let scEl = rPr.firstChild(localName: "smallCaps") { res.isSmallCaps = WordXML.isOn(scEl) }
        if let uEl = rPr.firstChild(localName: "u") {
            let rawVal = uEl.attribute(localName: "val") ?? "single"
            res.isUnderlined = rawVal != "none"
            if let mapped = WordUnderlineStyle(rawValue: rawVal), mapped != .single, mapped != .none {
                res.underlineStyle = mapped
            }
            res.underlineColor = theme.resolveColor(uEl, valAttribute: "color")
        }
        if let dsEl = rPr.firstChild(localName: "dstrike") {
            let isDouble = WordXML.isOn(dsEl)
            res.isDoubleStrikethrough = isDouble
            if isDouble { res.isStrikethrough = true }
        } else if let sEl = rPr.firstChild(localName: "strike") {
            res.isStrikethrough = WordXML.isOn(sEl)
        }
        if let cEl = rPr.firstChild(localName: "color") {
            res.color = theme.resolveColor(cEl)
        }
        if let hl = rPr.firstChild(localName: "highlight")?.attribute(localName: "val") {
            res.highlightColor = WordXML.highlightHex[hl].map(OfficeColor.hex)
        } else if let shd = rPr.firstChild(localName: "shd") {
            res.highlightColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
        }
        if let sp = rPr.firstChild(localName: "spacing")?.points("val"), sp != 0 {
            res.characterSpacing = sp
        }
        res.characterScale = characterScale(rPr.firstChild(localName: "w")) ?? res.characterScale
        let language = rPr.firstChild(localName: "lang")
        res.language = language?.attribute(localName: "val") ?? res.language
        res.complexLanguage = language?.attribute(localName: "bidi") ?? res.complexLanguage
        switch rPr.firstChild(localName: "vertAlign")?.attribute(localName: "val") {
        case "superscript": res.verticalPosition = .superscript
        case "subscript": res.verticalPosition = .subscript
        case "baseline": res.verticalPosition = .baseline
        default: break
        }
        if let vanish = rPr.firstChild(localName: "vanish") { res.isHidden = WordXML.isOn(vanish) }
        if let rtlEl = rPr.firstChild(localName: "rtl") {
            res.isRightToLeft = WordXML.isOn(rtlEl)
        }
    }

    private static func applyParagraphProperties(
        _ pPr: SwiftOfficeCore.XMLElement?,
        to res: inout WordResolvedStyle,
        theme: WordThemeMap
    ) {
        guard let pPr else { return }
        res.outlineLevel = pPr.firstChild(localName: "outlineLvl")?.intValue
        res.alignment = pPr.firstChild(localName: "jc")?
            .attribute(localName: "val").flatMap(WordPartReader.alignment)
        if let spacing = pPr.firstChild(localName: "spacing") {
            res.spacingBefore = spacing.points("before")
            res.linesBefore = spacing.attribute(localName: "beforeLines").flatMap(Double.init).map { $0 / 100 }
            res.linesAfter = spacing.attribute(localName: "afterLines").flatMap(Double.init).map { $0 / 100 }
            res.hasAutomaticSpaceBefore = spacing.attribute(localName: "beforeAutospacing").map(WordXML.isOn)
            res.hasAutomaticSpaceAfter = spacing.attribute(localName: "afterAutospacing").map(WordXML.isOn)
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
        if let kn = pPr.firstChild(localName: "keepNext") { res.keepsWithNext = WordXML.isOn(kn) }
        if let kl = pPr.firstChild(localName: "keepLines") { res.keepsLinesTogether = WordXML.isOn(kl) }
        if let pb = pPr.firstChild(localName: "pageBreakBefore") { res.startsNewPage = WordXML.isOn(pb) }
        if let shd = pPr.firstChild(localName: "shd") {
            res.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
            res.clearsShading = res.shadingColor == nil && shd.attribute(localName: "fill") == "auto"
        }
        if let pBdr = pPr.firstChild(localName: "pBdr") {
            res.borders = WordPartReader.parseBordersStatic(pBdr, theme: theme)
        }
        if let bidiEl = pPr.firstChild(localName: "bidi") {
            res.isRightToLeftParagraph = WordXML.isOn(bidiEl)
        }
        res.contextualSpacing = pPr.firstChild(localName: "contextualSpacing").map { WordXML.isOn($0) }
        res.widowControl = pPr.firstChild(localName: "widowControl").map { WordXML.isOn($0) }
        res.snapToGrid = pPr.firstChild(localName: "snapToGrid").map { WordXML.isOn($0) }
        res.hangsPunctuation = pPr.firstChild(localName: "overflowPunct").map { WordXML.isOn($0) }
        if let numPr = pPr.firstChild(localName: "numPr"), let numID = numPr.firstChild(localName: "numId")?.intValue {
            res.numbering = WordStyleNumbering(numID: numID, level: numPr.firstChild(localName: "ilvl")?.intValue ?? 0)
        }
        if let tabs = pPr.firstChild(localName: "tabs") {
            res.tabStops = WordPartReader.parseTabStops(tabs)
            res.clearedTabStops = WordPartReader.parseClearedTabStops(tabs)
        }
    }

    private static func parseTableStyle(
        _ style: SwiftOfficeCore.XMLElement,
        id: String,
        name: String?,
        basedOn: String?,
        theme: WordThemeMap
    ) -> WordResolvedTableStyle {
        var res = WordResolvedTableStyle(styleID: id, name: name, basedOn: basedOn)
        if let tblPr = style.firstChild(localName: "tblPr") {
            if let bdrs = tblPr.firstChild(localName: "tblBorders") {
                res.borders = WordPartReader.parseBordersStatic(bdrs, theme: theme)
            }
            if let mar = tblPr.firstChild(localName: "tblCellMar") {
                res.cellPadding = WordPartReader.parseCellPaddingStatic(mar)
            }
            if let shd = tblPr.firstChild(localName: "shd") {
                res.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
            }
            if let rBand = tblPr.firstChild(localName: "tblStyleRowBandSize")?.intValue, rBand > 0 {
                res.rowBandSize = rBand
            }
            if let cBand = tblPr.firstChild(localName: "tblStyleColBandSize")?.intValue, cBand > 0 {
                res.colBandSize = cBand
            }
        }
        res.baseCondition = parseTableCondition(
            tcPr: style.firstChild(localName: "tcPr"),
            rPr: style.firstChild(localName: "rPr"),
            pPr: style.firstChild(localName: "pPr"),
            theme: theme
        )
        for condEl in style.children(localName: "tblStylePr") {
            guard let rawType = condEl.attribute(localName: "type"),
                  let condType = WordTableStyleConditionType(rawValue: rawType) else { continue }
            res.conditions[condType] = parseTableCondition(
                tcPr: condEl.firstChild(localName: "tcPr"),
                rPr: condEl.firstChild(localName: "rPr"),
                pPr: condEl.firstChild(localName: "pPr"),
                theme: theme
            )
        }
        return res
    }

    private static func parseTableCondition(
        tcPr: SwiftOfficeCore.XMLElement?,
        rPr: SwiftOfficeCore.XMLElement?,
        pPr: SwiftOfficeCore.XMLElement?,
        theme: WordThemeMap
    ) -> WordResolvedTableCondition {
        var cond = WordResolvedTableCondition()
        if let tcPr {
            if let shd = tcPr.firstChild(localName: "shd") {
                cond.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
            }
            if let bdrs = tcPr.firstChild(localName: "tcBorders") {
                cond.borders = WordPartReader.parseBordersStatic(bdrs, theme: theme)
            }
            if let mar = tcPr.firstChild(localName: "tcMar") {
                cond.padding = WordPartReader.parseCellPaddingStatic(mar)
            }
            if let vAlign = tcPr.firstChild(localName: "vAlign")?.attribute(localName: "val") {
                switch vAlign {
                case "center": cond.verticalAlignment = .center
                case "bottom": cond.verticalAlignment = .bottom
                case "top": cond.verticalAlignment = .top
                default: break
                }
            }
        }
        if rPr != nil || pPr != nil {
            var text = WordResolvedStyle(styleID: "")
            applyRunProperties(rPr, to: &text, theme: theme)
            applyParagraphProperties(pPr, to: &text, theme: theme)
            cond.text = [text]
        }
        return cond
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
        allowMacros: Bool = false
    ) throws(OfficeError) -> WordDocument {
        try read(
            package: OPCPackage(data: data, limits: limits),
            data: data,
            limits: limits,
            allowMacros: allowMacros
        )
    }

    static func read(
        package: OPCPackage,
        data: Data,
        limits: SecurityLimits,
        allowMacros: Bool = false
    ) throws(OfficeError) -> WordDocument {
        let meter = ReadMeter(limits: limits)
        defer { withExtendedLifetime(meter) {} }
        var package = package.metered(by: meter)
        let mainPath = try mainDocumentPath(in: package, allowMacros: allowMacros)
        try WordPartRole.separate(in: &package, mainPath: mainPath, limits: limits)
        let detectedVariant = (try? package.officeVariant()) ?? .docx
        guard let root = try WordSchema.root(of: mainPath, in: package, limits: limits),
              root.localName == "document" else {
            throw .damaged("Expected a w:document root element", part: mainPath)
        }
        let inScopeNS = MarkupCompatibility.collectNamespaces(on: root)
        let mainRels = package.relationships(for: mainPath)

        func relatedPath(_ type: String) -> String? {
            mainRels.first { WordPartRole($0)?.rawValue == type }.map { OPCPackage.resolveTarget($0.target, relativeTo: mainPath) }
        }

        func relatedRoot(_ type: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement? {
            guard let path = relatedPath(type) else { return nil }
            return try WordSchema.root(of: path, in: package, limits: limits)
        }

        let themeRoot = try relatedRoot("theme")
        let theme = themeRoot.map(WordThemeMap.init) ?? WordThemeMap()
        let stylesRoot = try relatedRoot("styles")
        let styles = stylesRoot.map { WordStyleSheet($0, theme: theme) } ?? WordStyleSheet()
        let numbering = try relatedRoot("numbering").map { WordNumberingMap($0, stylesRoot: stylesRoot, theme: theme) }
            ?? WordNumberingMap()
        let settingsRoot = try relatedRoot("settings")
        let evenAndOdd = WordSchema.wordChild("evenAndOddHeaders", of: settingsRoot).map { WordXML.isOn($0) } ?? false

        let origins = WordOriginCounter(token: WordImportToken(
            styles: stylesRoot, sheet: styles.resolved, package: package, mainPath: mainPath
        ))
        func reader(for part: String, namespaces: [String: String]) -> WordPartReader {
            WordPartReader(
                package: package,
                partPath: part,
                limits: limits,
                theme: theme,
                styles: styles,
                numbering: numbering,
                inScopeNamespaces: namespaces,
                origins: origins
            )
        }

        let parsedSections = try parseDocumentSections(
            body: root.firstChild(localName: "body"),
            package: package,
            mainPath: mainPath,
            limits: limits,
            theme: theme,
            inScopeNS: inScopeNS,
            readerFactory: reader
        )

        let footnotes = try readNotes(
            path: relatedPath("footnotes"),
            tag: "footnote",
            package: package,
            limits: limits,
            readerFactory: reader
        )
        let endnotes = try readNotes(
            path: relatedPath("endnotes"),
            tag: "endnote",
            package: package,
            limits: limits,
            readerFactory: reader
        )
        let comments = try readComments(
            path: relatedPath("comments"),
            package: package,
            limits: limits,
            readerFactory: reader
        )

        let docProps = try package.readDocumentProperties(limits: limits)
        var document = WordDocument(
            sections: parsedSections,
            hasDifferentEvenPages: evenAndOdd,
            footnotes: footnotes,
            endnotes: endnotes,
            comments: comments,
            properties: docProps,
            variant: detectedVariant
        )
        document.sourcePackage = data.isEmpty ? nil : data
        document.importToken = origins.token
        document.home = origins.token
        document.importedCommentIDs = Set(comments.map(\.id))
        document.resolvedStyles = styles.resolved
        document.resolvedStyles.defaults = styles.resolved.defaults ?? WordResolvedStyle(styleID: "")
        document.resolvedStyles.layout = WordLayoutSettings(settingsRoot)
        if themeRoot != nil { document.resolvedStyles.theme = theme.drawingTheme }
        document.numberingMap = numbering
        document.importIssues = importedFileIssues(in: package)
        if !data.isEmpty {
            document.importedSnapshot = WordSnapshotBox(WordContentSnapshot(from: document))
        }
        return document
    }

    private static func importedFileIssues(in package: OPCPackage) -> [ValidationIssue] {
        let hasFile = package.relationshipsByPart.contains { _, links in links.contains { $0.type.hasSuffix("/aFChunk") } }
        return hasFile ? [ValidationIssue(
            severity: .warning, code: "IMPORT_CONTENT_DROPPED",
            message: "Word shows another file inside the text (w:altChunk). It is not read, so pages, exports and searches "
                + "leave it out. Saving keeps it."
        )] : []
    }

    private static func parseDocumentSections(
        body: SwiftOfficeCore.XMLElement?,
        package: OPCPackage,
        mainPath: String,
        limits: SecurityLimits,
        theme: WordThemeMap,
        inScopeNS: [String: String],
        readerFactory: (String, [String: String]) -> WordPartReader
    ) throws(OfficeError) -> [WordSection] {
        let mainReader = readerFactory(mainPath, inScopeNS)
        var parsedSections: [WordSection] = []
        let rawBodyChildren = WordFieldMarkup.numberingPairs(in: body?.elementChildren ?? []).flatMap {
            WordPartReader.unwrappedShallowly($0, inScopeNamespaces: inScopeNS)
        }
        var activeComments: [Int] = []
        var seenOverrideNums: Set<Int> = []

        var slice: [SwiftOfficeCore.XMLElement] = []
        var blocks: [WordBlock] = []
        func readSlice(in control: WordContentControlInfo?) throws(OfficeError) {
            blocks += try mainReader.blocks(
                in: slice, activeSDT: control, activeComments: &activeComments, seenOverrideNums: &seenOverrideNums
            )
            slice.removeAll(keepingCapacity: true)
        }
        func readSections(_ elements: [SwiftOfficeCore.XMLElement], in control: WordContentControlInfo?) throws(OfficeError) {
            for element in elements where element.localName != "sectPr" {
                if element.localName == "sdt", control != nil || WordPartReader.holdsSectionBreak(element) {
                    // Cover pages, for example, end their section inside a content control, which can go on in the next one.
                    try readSlice(in: control)
                    let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                    try readSections(
                        children.flatMap { WordPartReader.unwrappedShallowly($0, inScopeNamespaces: inScopeNS) },
                        in: mainReader.parseSDTInfo(element, parent: control)
                    )
                    continue
                }
                guard element.localName == "p",
                      let sectPr = element.firstChild(localName: "pPr")?.firstChild(localName: "sectPr") else {
                    slice.append(element)
                    continue
                }
                let paragraph = WordPartReader.withoutSectionBreak(element)
                let isOnlyBreak = paragraph.elementChildren.isEmpty
                if !isOnlyBreak { slice.append(paragraph) }
                try readSlice(in: control)
                parsedSections.append(try parseSection(
                    blocks: blocks,
                    breakParagraph: isOnlyBreak ? paragraph : nil,
                    breakControl: control,
                    sectPr: sectPr,
                    package: package,
                    mainPath: mainPath,
                    mainReader: mainReader,
                    limits: limits,
                    theme: theme,
                    readerFactory: readerFactory
                ))
                blocks.removeAll(keepingCapacity: true)
            }
            try readSlice(in: control)
        }
        try readSections(rawBodyChildren, in: nil)
        let finalSectPr = body?.firstChild(localName: "sectPr")
        parsedSections.append(try parseSection(
            blocks: blocks,
            sectPr: finalSectPr,
            package: package,
            mainPath: mainPath,
            mainReader: mainReader,
            limits: limits,
            theme: theme,
            readerFactory: readerFactory
        ))
        return parsedSections
    }

    private static func parseSection(
        blocks: [WordBlock],
        breakParagraph: SwiftOfficeCore.XMLElement? = nil,
        breakControl: WordContentControlInfo? = nil,
        sectPr: SwiftOfficeCore.XMLElement?,
        package: OPCPackage,
        mainPath: String,
        mainReader: WordPartReader,
        limits: SecurityLimits,
        theme: WordThemeMap,
        readerFactory: (String, [String: String]) -> WordPartReader
    ) throws(OfficeError) -> WordSection {
        // Word takes Letter where a file names no paper size.
        var section = WordSection(blocks: blocks, pageSetup: .letter)
        guard let sectPr else { return section }
        section.preservedSectPr = sectPr
        applySectionProperties(sectPr, to: &section, theme: theme)
        var original = section
        original.blocks = []
        let previous = sectPr.firstChild(localName: "sectPrChange").map { change in
            var previous = WordSection(pageSetup: .letter)
            applySectionProperties(change.firstChild(localName: "sectPr") ?? change, to: &previous, theme: theme)
            return previous
        }
        section.source.value = WordSectionSource(
            original: original, breakParagraph: breakParagraph, breakControl: breakControl, previous: previous, token: mainReader.token
        )

        func readRefBlocks(kind: String, refType: String) throws(OfficeError) -> [WordBlock]? {
            let refs = sectPr.children(localName: kind + "Reference")
            let matching = refType == "default"
                ? refs.first { ($0.attribute(localName: "type") ?? "default") == "default" }
                : refs.first { $0.attribute(localName: "type") == refType }
            guard let ref = matching,
                  let rId = ref.attribute(localName: "id"),
                  let rel = mainReader.relationships[rId], WordPartRole(rel)?.rawValue == kind else {
                return nil
            }
            let partPath = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            guard let partRoot = try WordSchema.root(of: partPath, in: package, limits: limits) else { return nil }
            let reader = readerFactory(partPath, MarkupCompatibility.collectNamespaces(on: partRoot))
            let parsedBlocks = try reader.blocks(in: partRoot.elementChildren)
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

    private static func applySectionProperties(
        _ sectPr: SwiftOfficeCore.XMLElement,
        to section: inout WordSection,
        theme: WordThemeMap
    ) {
        section.pageSetup = pageSetup(from: sectPr)
        if let typeVal = sectPr.firstChild(localName: "type")?.attribute(localName: "val"),
           let breakKind = WordSectionBreakType(rawValue: typeVal) {
            section.breakType = breakKind
        }
        if let titlePg = sectPr.firstChild(localName: "titlePg") {
            section.hasDifferentFirstPage = WordXML.isOn(titlePg)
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
    }

    private static func readNotes(
        path: String?,
        tag: String,
        package: OPCPackage,
        limits: SecurityLimits,
        readerFactory: (String, [String: String]) -> WordPartReader
    ) throws(OfficeError) -> [WordNote] {
        guard let path, let root = try WordSchema.root(of: path, in: package, limits: limits) else { return [] }
        let partReader = readerFactory(path, MarkupCompatibility.collectNamespaces(on: root))
        var notes: [WordNote] = []
        for el in root.children(localName: tag) {
            let noteType = el.attribute(localName: "type")
            if noteType == "separator" || noteType == "continuationSeparator" || noteType == "continuationNotice" {
                continue
            }
            guard let id = el.attribute(localName: "id").flatMap(Int.init), id >= 0 else { continue }
            var note = WordNote(id: id, blocks: try partReader.blocks(in: el.elementChildren))
            note.origin.value = WordNumberedOrigin(token: partReader.token, id: id)
            notes.append(note)
        }
        return notes
    }

    private static func readComments(
        path: String?,
        package: OPCPackage,
        limits: SecurityLimits,
        readerFactory: (String, [String: String]) -> WordPartReader
    ) throws(OfficeError) -> [WordComment] {
        guard let path, let root = try WordSchema.root(of: path, in: package, limits: limits) else { return [] }
        let partReader = readerFactory(path, MarkupCompatibility.collectNamespaces(on: root))
        var comments: [WordComment] = []
        for cmEl in root.children(localName: "comment") {
            guard let id = cmEl.attribute(localName: "id").flatMap(Int.init) else { continue }
            var comment = WordComment(
                id: id,
                author: cmEl.attribute(localName: "author") ?? "",
                initials: cmEl.attribute(localName: "initials"),
                blocks: try partReader.blocks(in: cmEl.elementChildren)
            )
            comment.timestamp = WordTimestamp(cmEl.attribute(localName: "date"))
            comment.origin.value = WordNumberedOrigin(token: partReader.token, id: id)
            comments.append(comment)
        }
        return comments
    }

    static func mainDocumentPath(
        in package: OPCPackage,
        allowMacros: Bool = false
    ) throws(OfficeError) -> String {
        guard try package.officeFormat(allowMacros: allowMacros) == .word else {
            throw .wrongFileType("The package is not a Word document")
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

// MARK: - Section Breaks

extension WordPartReader {
    /// Whether a section ends in a content control, but not in a table in it, where Word allows none.
    fileprivate static func holdsSectionBreak(_ control: SwiftOfficeCore.XMLElement) -> Bool {
        (control.firstChild(localName: "sdtContent")?.elementChildren ?? []).contains { element in
            switch element.localName {
            case "p": element.firstChild(localName: "pPr")?.firstChild(localName: "sectPr") != nil
            case "sdt": holdsSectionBreak(element)
            default: false
            }
        }
    }

    /// The paragraph without `w:sectPr`, and without `w:pPr` if there is nothing else in it.
    fileprivate static func withoutSectionBreak(_ paragraph: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        var result = paragraph
        for index in result.children.indices.reversed() {
            guard case .element(var properties) = result.children[index], properties.localName == "pPr" else { continue }
            properties.children.removeAll { if case .element(let child) = $0 { child.localName == "sectPr" } else { false } }
            if properties.elementChildren.isEmpty && properties.attributes.isEmpty {
                result.children.remove(at: index)
            } else {
                result.children[index] = .element(properties)
            }
        }
        return result
    }
}
