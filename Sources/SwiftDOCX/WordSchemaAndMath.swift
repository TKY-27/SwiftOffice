import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - ECMA-376 WordprocessingML Schema Ordering & Namespaces

enum WordSchema {
    static let mathNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/math"
    static let vmlNamespace = "urn:schemas-microsoft-com:vml"
    static let officeNamespace = "urn:schemas-microsoft-com:office:office"
    static let vmlWordNamespace = "urn:schemas-microsoft-com:office:word"
    static let wpgNamespace = "http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"
    static let wpcNamespace = "http://schemas.microsoft.com/office/word/2010/wordprocessingCanvas"
    static let w15Namespace = "http://schemas.microsoft.com/office/word/2012/wordml"
    static let dgmNamespace = "http://schemas.openxmlformats.org/drawingml/2006/diagram"

    static let knownPrefixURIs: [String: String] = [
        "w": WordNamespaces.w,
        "r": OPCNamespaces.relationships,
        "wp": WordNamespaces.wp,
        "a": OPCNamespaces.drawingML,
        "pic": WordNamespaces.pic,
        "c": WordNamespaces.c,
        "wps": WordNamespaces.wps,
        "w14": WordNamespaces.w14,
        "w15": w15Namespace,
        "wpg": wpgNamespace,
        "wpc": wpcNamespace,
        "m": mathNamespace,
        "v": vmlNamespace,
        "o": officeNamespace,
        "w10": vmlWordNamespace,
        "dgm": dgmNamespace,
        "mc": OPCNamespaces.markupCompatibility
    ]

    static let ignorableExtensionPrefixes: Set<String> = [
        "w14", "w15", "wps", "wpg", "wpc"
    ]

    private static let sectPrOrder: [String: Int] = [
        "headerReference": 0,
        "footerReference": 0,
        "footnotePr": 1,
        "endnotePr": 2,
        "type": 3,
        "pgSz": 4,
        "pgMar": 5,
        "paperSrc": 6,
        "pgBorders": 7,
        "lnNumType": 8,
        "pgNumType": 9,
        "cols": 10,
        "formProt": 11,
        "vAlign": 12,
        "noEndnote": 13,
        "titlePg": 14,
        "textDirection": 15,
        "bidi": 16,
        "rtlGutter": 17,
        "docGrid": 18,
        "printerSettings": 19,
        "sectPrChange": 20
    ]

    private static let settingsOrder: [String: Int] = [
        "writeProtection": 10, "view": 11, "zoom": 12,
        "removePersonalInformation": 13, "removeDateAndTime": 14,
        "doNotDisplayPageBoundaries": 15, "displayBackgroundShape": 16,
        "printPostScriptOverText": 17, "printFractionalCharacterWidth": 18,
        "printFormsData": 19, "embedTrueTypeFonts": 20, "embedSystemFonts": 21,
        "saveSubsetFonts": 22, "saveFormsData": 23, "mirrorMargins": 24,
        "alignBordersAndEdges": 25, "bordersDoNotSurroundHeader": 26,
        "bordersDoNotSurroundFooter": 27, "gutterAtTop": 28,
        "hideSpellingErrors": 29, "hideGrammaticalErrors": 30,
        "activeWritingStyle": 31, "proofState": 32, "formsDesign": 33,
        "attachedTemplate": 34, "linkStyles": 35, "stylePaneFormatFilter": 36,
        "stylePaneSortMethod": 37, "documentType": 38, "mailMerge": 39,
        "revisionView": 40, "trackRevisions": 41, "doNotTrackMoves": 42,
        "doNotTrackFormatting": 43, "documentProtection": 44,
        "autoFormatOverride": 45, "styleLockTheme": 46, "styleLockQFSet": 47,
        "defaultTabStop": 48, "autoHyphenation": 49, "consecutiveHyphenLimit": 50,
        "hyphenationZone": 51, "doNotHyphenateCaps": 52, "showEnvelope": 53,
        "summaryLength": 54, "clickAndTypeStyle": 55, "defaultTableStyle": 56,
        "evenAndOddHeaders": 60,
        "bookFoldRevPrinting": 61, "bookFoldPrinting": 62,
        "bookFoldPrintingSheets": 63, "drawingGridHorizontalSpacing": 64,
        "drawingGridVerticalSpacing": 65, "displayHorizontalDrawingGridEvery": 66,
        "displayVerticalDrawingGridEvery": 67, "doNotUseMarginsForDrawingGridOrigin": 68,
        "drawingGridHorizontalOrigin": 69, "drawingGridVerticalOrigin": 70,
        "doNotShadeFormData": 71, "noPunctuationKerning": 72,
        "characterSpacingControl": 73, "printTwoOnOne": 74,
        "strictFirstAndLastChars": 75, "noLineBreaksAfter": 76,
        "noLineBreaksBefore": 77, "savePreviewPicture": 78,
        "doNotValidateAgainstSchema": 79, "saveInvalidXml": 80,
        "ignoreMixedContent": 81, "alwaysShowPlaceholderText": 82,
        "doNotDemarcateInvalidXml": 83, "saveXmlDataOnly": 84,
        "useXSLTWhenSaving": 85, "saveThroughXslt": 86,
        "showXMLTags": 87, "alwaysMergeEmptyNamespace": 88,
        "updateFields": 89, "hdrShapeDefaults": 90,
        "footnotePr": 100,
        "endnotePr": 101,
        "compat": 110,
        "docVars": 120,
        "rsids": 130,
        "mathPr": 140,
        "attachedSchema": 150,
        "themeFontLang": 160,
        "clrSchemeMapping": 170,
        "doNotIncludeSubdocsInStats": 180,
        "doNotAutoCompressPictures": 190,
        "forceUpgrade": 200,
        "captions": 210,
        "readModeInkLockDown": 220,
        "smartTagType": 230,
        "schemaLibrary": 240,
        "shapeDefaults": 250,
        "doNotEmbedSmartTags": 260,
        "decimalSymbol": 270,
        "listSeparator": 280
    ]

    static func sortSectPrChildren(_ children: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        children.enumerated()
            .sorted { lhs, rhs in
                let lRank = sectPrOrder[lhs.element.localName] ?? 18
                let rRank = sectPrOrder[rhs.element.localName] ?? 18
                if lRank != rRank { return lRank < rRank }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func insertSettingElement(
        _ element: SwiftOfficeCore.XMLElement,
        into root: inout SwiftOfficeCore.XMLElement
    ) {
        let targetName = element.localName
        root.children.removeAll {
            if case .element(let existing) = $0 { return existing.localName == targetName }
            return false
        }
        let targetRank = settingsOrder[targetName] ?? 105
        let insertIndex = root.children.firstIndex { child in
            guard case .element(let existing) = child else { return false }
            let existingRank = settingsOrder[existing.localName] ?? 105
            return existingRank > targetRank
        } ?? root.children.count
        root.children.insert(.element(element), at: insertIndex)
    }

    static func insertNumberingElements(
        abstractNums: [SwiftOfficeCore.XMLElement],
        nums: [SwiftOfficeCore.XMLElement],
        into root: inout SwiftOfficeCore.XMLElement
    ) {
        if !abstractNums.isEmpty {
            let afterPicOrAbstract = root.children.lastIndex { child in
                guard case .element(let el) = child else { return false }
                return el.localName == "abstractNum" || el.localName == "numPicBullet"
            }.map { $0 + 1 }
            let beforeFirstNum = root.children.firstIndex { child in
                guard case .element(let el) = child else { return false }
                return el.localName == "num" || el.localName == "numIdMacAtCleanup"
            }
            let idx = afterPicOrAbstract ?? beforeFirstNum ?? root.children.count
            root.children.insert(contentsOf: abstractNums.map { .element($0) }, at: idx)
        }
        if !nums.isEmpty {
            let beforeCleanup = root.children.firstIndex { child in
                guard case .element(let el) = child else { return false }
                return el.localName == "numIdMacAtCleanup"
            } ?? root.children.count
            root.children.insert(contentsOf: nums.map { .element($0) }, at: beforeCleanup)
        }
    }

    static func finalizeRootNamespaces(
        on root: inout SwiftOfficeCore.XMLElement,
        preserving sourceRoot: SwiftOfficeCore.XMLElement? = nil
    ) {
        var usedPrefixes = Set<String>()
        collectUsedPrefixes(in: root, into: &usedPrefixes)

        var attrs = WordNamespaces.declarations.map { SwiftOfficeCore.XMLAttribute($0.0, $0.1) }
        for preservedAttr in sourceRoot?.attributes ?? []
        where preservedAttr.name != "mc:Ignorable" && !attrs.contains(where: { $0.name == preservedAttr.name }) {
            attrs.append(preservedAttr)
        }

        for prefix in usedPrefixes.sorted() where prefix != "xml" && prefix != "xmlns" {
            let declName = "xmlns:\(prefix)"
            if !attrs.contains(where: { $0.name == declName }), let uri = knownPrefixURIs[prefix] {
                attrs.append(SwiftOfficeCore.XMLAttribute(declName, uri))
            }
        }

        let declaredPrefixes = Set(attrs.compactMap { attr -> String? in
            attr.prefix == "xmlns" ? attr.localName : nil
        })

        var ignorableOrder: [String] = []
        if let existingIgnorable = sourceRoot?.attribute(localName: "Ignorable") {
            for token in existingIgnorable.split(whereSeparator: \.isWhitespace).map(String.init)
            where declaredPrefixes.contains(token) && !ignorableOrder.contains(token) {
                ignorableOrder.append(token)
            }
        }
        for extPrefix in ["w14", "w15", "wps", "wpg", "wpc"]
        where usedPrefixes.contains(extPrefix) && declaredPrefixes.contains(extPrefix) && !ignorableOrder.contains(extPrefix) {
            ignorableOrder.append(extPrefix)
        }

        if !ignorableOrder.isEmpty {
            if !attrs.contains(where: { $0.name == "xmlns:mc" }) {
                attrs.append(SwiftOfficeCore.XMLAttribute("xmlns:mc", OPCNamespaces.markupCompatibility))
            }
            attrs.append(SwiftOfficeCore.XMLAttribute("mc:Ignorable", ignorableOrder.joined(separator: " ")))
        }

        root.attributes = attrs
    }

    private static func collectUsedPrefixes(in element: SwiftOfficeCore.XMLElement, into set: inout Set<String>) {
        if let p = element.prefix { set.insert(p) }
        for attr in element.attributes {
            if let p = attr.prefix, p != "xmlns" { set.insert(p) }
        }
        for child in element.elementChildren {
            collectUsedPrefixes(in: child, into: &set)
        }
    }
}

// MARK: - Office Math (OMML) Extraction & Serialization

enum WordMathCodec {
    private static let ignoredMathProperties: Set<String> = [
        "oMathParaPr", "rPr", "ctrlPr", "argPr", "fPr", "sSupPr", "sSubPr",
        "sSubSupPr", "sPrePr", "radPr", "naryPr", "dPr", "mPr", "eqArrPr",
        "funcPr", "accPr", "barPr", "boxPr", "borderBoxPr", "limLowPr",
        "limUppPr", "groupChrPr", "phantPr"
    ]

    static func extractText(from element: SwiftOfficeCore.XMLElement) -> String {
        switch element.localName {
        case "oMathPara":
            let exprs = element.children(localName: "oMath").map(extractText)
                .filter { !$0.isEmpty }
            if !exprs.isEmpty { return exprs.joined(separator: "\n") }
            return extractChildren(element)
        case "oMath", "e", "num", "den", "fName", "deg", "sub", "sup", "lim":
            return extractChildren(element)
        case "r":
            let texts = element.children(localName: "t").map(\.textContent)
            return texts.isEmpty ? extractChildren(element) : texts.joined()
        case "t":
            return element.textContent
        case "f":
            let num = element.firstChild(localName: "num").map(extractText) ?? ""
            let den = element.firstChild(localName: "den").map(extractText) ?? ""
            let lhs = needsParens(num) ? "(\(num))" : num
            let rhs = needsParens(den) ? "(\(den))" : den
            return "\(lhs)/\(rhs)"
        case "sSup":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            let sup = element.firstChild(localName: "sup").map(extractText) ?? ""
            let rhs = sup.count > 1 ? "(\(sup))" : sup
            return "\(base)^\(rhs)"
        case "sSub":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            let sub = element.firstChild(localName: "sub").map(extractText) ?? ""
            let rhs = sub.count > 1 ? "(\(sub))" : sub
            return "\(base)_\(rhs)"
        case "sSubSup":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            let sub = element.firstChild(localName: "sub").map(extractText) ?? ""
            let sup = element.firstChild(localName: "sup").map(extractText) ?? ""
            let subPart = sub.count > 1 ? "(\(sub))" : sub
            let supPart = sup.count > 1 ? "(\(sup))" : sup
            return "\(base)_\(subPart)^\(supPart)"
        case "sPre":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            let sub = element.firstChild(localName: "sub").map(extractText) ?? ""
            let sup = element.firstChild(localName: "sup").map(extractText) ?? ""
            return "_\(sub)^\(sup)\(base)"
        case "rad":
            let deg = element.firstChild(localName: "deg").map(extractText) ?? ""
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            return deg.isEmpty ? "√(\(base))" : "√[\(deg)](\(base))"
        case "nary":
            let sym = element.firstChild(localName: "naryPr")?
                .firstChild(localName: "chr")?.attribute(localName: "val") ?? "∫"
            let sub = element.firstChild(localName: "sub").map(extractText) ?? ""
            let sup = element.firstChild(localName: "sup").map(extractText) ?? ""
            let body = element.firstChild(localName: "e").map(extractText) ?? ""
            var prefix = sym
            if !sub.isEmpty { prefix += "_(\(sub))" }
            if !sup.isEmpty { prefix += "^(\(sup))" }
            return body.isEmpty ? prefix : "\(prefix) \(body)"
        case "d":
            let dPr = element.firstChild(localName: "dPr")
            let beg = dPr?.firstChild(localName: "begChr")?.attribute(localName: "val") ?? "("
            let end = dPr?.firstChild(localName: "endChr")?.attribute(localName: "val") ?? ")"
            let sep = dPr?.firstChild(localName: "sepChr")?.attribute(localName: "val") ?? ", "
            let items = element.children(localName: "e").map(extractText)
            return "\(beg)\(items.joined(separator: sep))\(end)"
        case "m":
            let rows = element.children(localName: "mr").map { row in
                row.children(localName: "e").map(extractText).joined(separator: ", ")
            }
            return "[\(rows.joined(separator: "; "))]"
        case "eqArr":
            return element.children(localName: "e").map(extractText).joined(separator: "\n")
        case "func":
            let fn = element.firstChild(localName: "fName").map(extractText) ?? ""
            let arg = element.firstChild(localName: "e").map(extractText) ?? ""
            return "\(fn)(\(arg))"
        case "limLow":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            let lim = element.firstChild(localName: "lim").map(extractText) ?? ""
            return lim.isEmpty ? base : "\(base)_(\(lim))"
        case "limUpp":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            let lim = element.firstChild(localName: "lim").map(extractText) ?? ""
            return lim.isEmpty ? base : "\(base)^(\(lim))"
        case "acc":
            let chr = element.firstChild(localName: "accPr")?
                .firstChild(localName: "chr")?.attribute(localName: "val") ?? "^"
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            return "\(base)\(chr)"
        case "bar":
            let base = element.firstChild(localName: "e").map(extractText) ?? ""
            return "‾(\(base))"
        default:
            if ignoredMathProperties.contains(element.localName) { return "" }
            return extractChildren(element)
        }
    }

    private static func extractChildren(_ element: SwiftOfficeCore.XMLElement) -> String {
        element.elementChildren
            .filter { !ignoredMathProperties.contains($0.localName) }
            .map(extractText)
            .joined()
    }

    private static func needsParens(_ expr: String) -> Bool {
        guard expr.count > 1 else { return false }
        return expr.contains { "+- */=".contains($0) }
    }

    static func buildOMMLElement(for math: WordMath) -> SwiftOfficeCore.XMLElement {
        let lines = math.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let oMaths = (lines.isEmpty ? [""] : lines).map { line in
            SwiftOfficeCore.XMLElement("m:oMath", elements: [
                SwiftOfficeCore.XMLElement("m:r", elements: [
                    SwiftOfficeCore.XMLElement("m:t", [("xml:space", "preserve")], text: line)
                ])
            ])
        }
        if math.isDisplay {
            return SwiftOfficeCore.XMLElement("m:oMathPara", elements: oMaths)
        }
        if oMaths.count == 1 { return oMaths[0] }
        return SwiftOfficeCore.XMLElement("m:oMathPara", elements: oMaths)
    }

    static func toLaTeX(from element: SwiftOfficeCore.XMLElement) -> String {
        switch element.localName {
        case "oMathPara":
            return element.children(localName: "oMath").map(toLaTeX).joined(separator: " \\\\ ")
        case "oMath", "e", "num", "den", "fName", "deg", "sub", "sup", "lim":
            return element.elementChildren
                .filter { !ignoredMathProperties.contains($0.localName) }
                .map(toLaTeX).joined()
        case "r":
            let t = element.children(localName: "t").map(\.textContent).joined()
            return t.isEmpty ? element.elementChildren.map(toLaTeX).joined() : t
        case "t":
            return element.textContent
        case "f":
            let num = element.firstChild(localName: "num").map(toLaTeX) ?? ""
            let den = element.firstChild(localName: "den").map(toLaTeX) ?? ""
            return "\\frac{\(num)}{\(den)}"
        case "sSup":
            let base = element.firstChild(localName: "e").map(toLaTeX) ?? ""
            let sup = element.firstChild(localName: "sup").map(toLaTeX) ?? ""
            return "{\(base)}^{\(sup)}"
        case "sSub":
            let base = element.firstChild(localName: "e").map(toLaTeX) ?? ""
            let sub = element.firstChild(localName: "sub").map(toLaTeX) ?? ""
            return "{\(base)}_{\(sub)}"
        case "sSubSup":
            let base = element.firstChild(localName: "e").map(toLaTeX) ?? ""
            let sub = element.firstChild(localName: "sub").map(toLaTeX) ?? ""
            let sup = element.firstChild(localName: "sup").map(toLaTeX) ?? ""
            return "{\(base)}_{\(sub)}^{\(sup)}"
        case "rad":
            let deg = element.firstChild(localName: "deg").map(toLaTeX) ?? ""
            let base = element.firstChild(localName: "e").map(toLaTeX) ?? ""
            return deg.isEmpty ? "\\sqrt{\(base)}" : "\\sqrt[\(deg)]{\(base)}"
        case "nary":
            let sym = element.firstChild(localName: "naryPr")?.firstChild(localName: "chr")?.attribute(localName: "val") ?? "∫"
            let cmd = sym == "∑" ? "\\sum" : (sym == "∏" ? "\\prod" : "\\int")
            let sub = element.firstChild(localName: "sub").map(toLaTeX) ?? ""
            let sup = element.firstChild(localName: "sup").map(toLaTeX) ?? ""
            let body = element.firstChild(localName: "e").map(toLaTeX) ?? ""
            var out = cmd
            if !sub.isEmpty { out += "_{\(sub)}" }
            if !sup.isEmpty { out += "^{\(sup)}" }
            return body.isEmpty ? out : "\(out) \(body)"
        case "d":
            let dPr = element.firstChild(localName: "dPr")
            let beg = dPr?.firstChild(localName: "begChr")?.attribute(localName: "val") ?? "("
            let end = dPr?.firstChild(localName: "endChr")?.attribute(localName: "val") ?? ")"
            let sep = dPr?.firstChild(localName: "sepChr")?.attribute(localName: "val") ?? ", "
            let items = element.children(localName: "e").map(toLaTeX)
            return "\\left\(beg)\(items.joined(separator: sep))\\right\(end)"
        case "m":
            let rows = element.children(localName: "mr").map { row in
                row.children(localName: "e").map(toLaTeX).joined(separator: " & ")
            }
            return "\\begin{matrix} \(rows.joined(separator: " \\\\ ")) \\end{matrix}"
        case "func":
            let fn = element.firstChild(localName: "fName").map(toLaTeX) ?? ""
            let arg = element.firstChild(localName: "e").map(toLaTeX) ?? ""
            return "\\operatorname{\(fn)}(\(arg))"
        default:
            if ignoredMathProperties.contains(element.localName) { return "" }
            return element.elementChildren.map(toLaTeX).joined()
        }
    }

    static func toMathML(from element: SwiftOfficeCore.XMLElement, display: Bool) -> String {
        let mode = display ? "block" : "inline"
        return "<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"\(mode)\">\(toMathMLBody(element))</math>"
    }

    private static func toMathMLBody(_ element: SwiftOfficeCore.XMLElement) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        switch element.localName {
        case "oMathPara", "oMath", "e", "num", "den", "fName", "deg", "sub", "sup", "lim":
            let inner = element.elementChildren
                .filter { !ignoredMathProperties.contains($0.localName) }
                .map(toMathMLBody).joined()
            return "<mrow>\(inner)</mrow>"
        case "r", "t":
            let raw = element.localName == "t"
                ? element.textContent
                : element.children(localName: "t").map(\.textContent).joined()
            if raw.allSatisfy(\.isNumber) && !raw.isEmpty { return "<mn>\(esc(raw))</mn>" }
            return "<mi>\(esc(raw))</mi>"
        case "f":
            let num = element.firstChild(localName: "num").map(toMathMLBody) ?? "<mrow/>"
            let den = element.firstChild(localName: "den").map(toMathMLBody) ?? "<mrow/>"
            return "<mfrac>\(num)\(den)</mfrac>"
        case "sSup":
            let b = element.firstChild(localName: "e").map(toMathMLBody) ?? "<mrow/>"
            let p = element.firstChild(localName: "sup").map(toMathMLBody) ?? "<mrow/>"
            return "<msup>\(b)\(p)</msup>"
        case "sSub":
            let b = element.firstChild(localName: "e").map(toMathMLBody) ?? "<mrow/>"
            let s = element.firstChild(localName: "sub").map(toMathMLBody) ?? "<mrow/>"
            return "<msub>\(b)\(s)</msub>"
        case "sSubSup":
            let b = element.firstChild(localName: "e").map(toMathMLBody) ?? "<mrow/>"
            let s = element.firstChild(localName: "sub").map(toMathMLBody) ?? "<mrow/>"
            let p = element.firstChild(localName: "sup").map(toMathMLBody) ?? "<mrow/>"
            return "<msubsup>\(b)\(s)\(p)</msubsup>"
        case "rad":
            let deg = element.firstChild(localName: "deg")
            let base = element.firstChild(localName: "e").map(toMathMLBody) ?? "<mrow/>"
            if let deg, !extractText(from: deg).isEmpty {
                return "<mroot>\(base)\(toMathMLBody(deg))</mroot>"
            }
            return "<msqrt>\(base)</msqrt>"
        default:
            if ignoredMathProperties.contains(element.localName) { return "" }
            return element.elementChildren.map(toMathMLBody).joined()
        }
    }
}

extension WordMath {
    /// Converts this OMML math expression into LaTeX notation.
    public func toLaTeX() -> String {
        if let preserved = preservedElement {
            return WordMathCodec.toLaTeX(from: preserved.xml)
        }
        return text
    }

    /// Converts this OMML math expression into W3C Presentation MathML.
    public func toMathML() -> String {
        let xml = preservedElement?.xml ?? WordMathCodec.buildOMMLElement(for: self)
        return WordMathCodec.toMathML(from: xml, display: isDisplay)
    }
}

// MARK: - Rich Multi-Level Numbering Map & Formatter

struct WordNumberingLevel: Sendable, Hashable {
    var kind: WordListKind
    var numFmt: String
    var levelText: String
    var start: Int
    var hasStartOverride: Bool
    var indentLeft: Double?
    var firstLineIndent: Double?
    var fontName: String?

    init(
        kind: WordListKind = .bullet,
        numFmt: String = "bullet",
        levelText: String = "•",
        start: Int = 1,
        hasStartOverride: Bool = false,
        indentLeft: Double? = nil,
        firstLineIndent: Double? = nil,
        fontName: String? = nil
    ) {
        self.kind = kind
        self.numFmt = numFmt
        self.levelText = levelText
        self.start = start
        self.hasStartOverride = hasStartOverride
        self.indentLeft = indentLeft
        self.firstLineIndent = firstLineIndent
        self.fontName = fontName
    }
}

struct WordNumberingMap: Sendable, Hashable {
    var levelsByNumID: [Int: [Int: WordNumberingLevel]] = [:]

    var kinds: [Int: [Int: WordListKind]] {
        levelsByNumID.mapValues { $0.mapValues(\.kind) }
    }

    init() {}

    init(_ root: SwiftOfficeCore.XMLElement, stylesRoot: SwiftOfficeCore.XMLElement? = nil) {
        var styleNumIDByStyleID: [String: Int] = [:]
        if let stylesRoot {
            for style in stylesRoot.children(localName: "style") {
                guard let sID = style.attribute(localName: "styleId"),
                      let nID = style.firstChild(localName: "pPr")?
                          .firstChild(localName: "numPr")?
                          .firstChild(localName: "numId")?.intValue else { continue }
                styleNumIDByStyleID[sID] = nID
            }
        }

        var abstractElements: [Int: SwiftOfficeCore.XMLElement] = [:]
        for abstract in root.children(localName: "abstractNum") {
            guard let id = abstract.attribute(localName: "abstractNumId").flatMap(Int.init) else { continue }
            abstractElements[id] = abstract
        }

        var numToAbstract: [Int: Int] = [:]
        for num in root.children(localName: "num") {
            guard let id = num.attribute(localName: "numId").flatMap(Int.init),
                  let absID = num.firstChild(localName: "abstractNumId")?.intValue else { continue }
            numToAbstract[id] = absID
        }

        var abstractLevels: [Int: [Int: WordNumberingLevel]] = [:]
        for (id, abstract) in abstractElements {
            if let linkedStyle = abstract.firstChild(localName: "numStyleLink")?.attribute(localName: "val"),
               let targetNumID = styleNumIDByStyleID[linkedStyle],
               let targetAbsID = numToAbstract[targetNumID],
               let targetAbs = abstractElements[targetAbsID] {
                abstractLevels[id] = Self.parseLevels(targetAbs.children(localName: "lvl"))
            } else {
                abstractLevels[id] = Self.parseLevels(abstract.children(localName: "lvl"))
            }
        }

        for num in root.children(localName: "num") {
            guard let id = num.attribute(localName: "numId").flatMap(Int.init),
                  let abstractID = num.firstChild(localName: "abstractNumId")?.intValue else { continue }
            var levels = abstractLevels[abstractID] ?? [:]
            for overrideEl in num.children(localName: "lvlOverride") {
                guard let ilvl = overrideEl.attribute(localName: "ilvl").flatMap(Int.init) else { continue }
                if let lvlEl = overrideEl.firstChild(localName: "lvl"),
                   let parsed = Self.parseLevel(lvlEl) {
                    var updated = parsed
                    if let startOvr = overrideEl.firstChild(localName: "startOverride")?.intValue {
                        updated.start = startOvr
                        updated.hasStartOverride = true
                    }
                    levels[ilvl] = updated
                } else if let startOvr = overrideEl.firstChild(localName: "startOverride")?.intValue {
                    var existing = levels[ilvl] ?? WordNumberingLevel(
                        kind: .numbered, numFmt: "decimal", levelText: "%\(ilvl + 1).", start: startOvr
                    )
                    existing.start = startOvr
                    existing.hasStartOverride = true
                    levels[ilvl] = existing
                }
            }
            levelsByNumID[id] = levels
        }
    }

    private static func parseLevels(_ elements: [SwiftOfficeCore.XMLElement]) -> [Int: WordNumberingLevel] {
        var result: [Int: WordNumberingLevel] = [:]
        for el in elements {
            guard let ilvl = el.attribute(localName: "ilvl").flatMap(Int.init),
                  let parsed = parseLevel(el) else { continue }
            result[ilvl] = parsed
        }
        return result
    }

    private static func parseLevel(_ element: SwiftOfficeCore.XMLElement) -> WordNumberingLevel? {
        guard let ilvl = element.attribute(localName: "ilvl").flatMap(Int.init) else { return nil }
        let fmt = element.firstChild(localName: "numFmt")?.attribute(localName: "val") ?? "decimal"
        let isBullet = fmt == "bullet" || fmt == "none"
        let kind: WordListKind = isBullet ? .bullet : .numbered
        let rawText = element.firstChild(localName: "lvlText")?.attribute(localName: "val")
        let defaultText = fmt == "none" ? "" : (isBullet ? "•" : "%\(ilvl + 1).")
        let start = element.firstChild(localName: "start")?.intValue ?? 1

        var indentLeft: Double?
        var firstLine: Double?
        if let ind = element.firstChild(localName: "pPr")?.firstChild(localName: "ind") {
            indentLeft = ind.points("left") ?? ind.points("start")
            if let hanging = ind.points("hanging") {
                firstLine = -hanging
            } else {
                firstLine = ind.points("firstLine")
            }
        }
        let rFonts = element.firstChild(localName: "rPr")?.firstChild(localName: "rFonts")
        let font = rFonts?.attribute(localName: "ascii") ?? rFonts?.attribute(localName: "hAnsi")

        return WordNumberingLevel(
            kind: kind,
            numFmt: fmt,
            levelText: rawText ?? defaultText,
            start: start,
            indentLeft: indentLeft,
            firstLineIndent: firstLine,
            fontName: font
        )
    }
}

enum WordNumberingFormatter {
    private static let aiueoChars: [Character] = Array(
        "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲン"
    )
    private static let irohaChars: [Character] = Array(
        "イロハニホヘトチリヌルヲワカヨタレソツネナラムウヰノオクヤマケフコエテアサキユメミシヱヒモセス"
    )
    private static let kanjiDigits: [Character] = Array("〇一二三四五六七八九")
    private static let defaultBullets = ["•", "◦", "▪"]

    static func formatMarker(
        for list: WordListItem,
        numbering: WordNumberingMap,
        counters: inout [Int: [Int: Int]]
    ) -> (marker: String, levelDef: WordNumberingLevel?) {
        let level = min(8, max(0, list.level))
        let numID = list.numberingID ?? 0
        let numLevels = numID != 0 ? numbering.levelsByNumID[numID] : nil
        let levelDef = numLevels?[level]

        if list.kind == .bullet {
            if let levelDef {
                if levelDef.numFmt == "none" { return ("", levelDef) }
                let glyph = normalizeBulletGlyph(levelDef.levelText)
                return (glyph.isEmpty ? defaultBullets[level % 3] : glyph, levelDef)
            }
            return (defaultBullets[level % 3], nil)
        }

        var active = (counters[numID] ?? [:]).filter { $0.key <= level }
        if let current = active[level] {
            active[level] = current + 1
        } else {
            active[level] = levelDef?.start ?? 1
        }
        counters[numID] = active

        guard let levelDef else {
            let formats = ["decimal", "lowerLetter", "lowerRoman"]
            let formatted = formatNumber(active[level] ?? 1, format: formats[level % 3])
            return ("\(formatted).", nil)
        }

        if levelDef.numFmt == "none" { return ("", levelDef) }
        var text = levelDef.levelText
        if text.isEmpty {
            return ("\(formatNumber(active[level] ?? 1, format: levelDef.numFmt)).", levelDef)
        }
        for idx in 0...8 {
            let token = "%\(idx + 1)"
            guard text.contains(token) else { continue }
            let lvlFmt = numLevels?[idx]?.numFmt ?? levelDef.numFmt
            let val = active[idx] ?? (numLevels?[idx]?.start ?? 1)
            text = text.replacingOccurrences(of: token, with: formatNumber(val, format: lvlFmt))
        }
        return (text, levelDef)
    }

    static func normalizeBulletGlyph(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var out = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0xF0B7, 0xF06C: out.append("•")
            case 0xF06F, 0x006F: out.append("◦")
            case 0xF0A7, 0xF06E: out.append("▪")
            case 0xF076: out.append("❖")
            case 0xF0D8, 0xF0E8: out.append("➢")
            case 0xF0FC: out.append("✓")
            case 0xF0A8: out.append("☐")
            default:
                if (0xF000...0xF0FF).contains(scalar.value) {
                    out.append("•")
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    static func formatNumber(_ value: Int, format: String) -> String {
        let n = max(1, value)
        switch format {
        case "decimalZero":
            return n < 10 ? "0\(n)" : String(n)
        case "lowerLetter":
            return formatAlphabetic(n, uppercase: false)
        case "upperLetter":
            return formatAlphabetic(n, uppercase: true)
        case "lowerRoman":
            return formatRoman(n).lowercased()
        case "upperRoman":
            return formatRoman(n)
        case "ordinal":
            return formatOrdinal(n)
        case "aiueo", "aiueoFullWidth":
            return String(aiueoChars[(n - 1) % aiueoChars.count])
        case "iroha", "irohaFullWidth":
            return String(irohaChars[(n - 1) % irohaChars.count])
        case "decimalFullWidth":
            return String(n).map { ch -> Character in
                guard let ascii = ch.asciiValue, (48...57).contains(ascii) else { return ch }
                return Character(UnicodeScalar(0xFF10 + UInt32(ascii - 48))!)
            }.reduce(into: "") { $0.append($1) }
        case "decimalEnclosedCircle", "ideographEnclosedCircle":
            if (1...20).contains(n), let scalar = UnicodeScalar(0x2460 + UInt32(n - 1)) {
                return String(scalar)
            }
            return "(\(n))"
        case "japaneseLegal":
            return formatDaiji(n)
        case "japaneseCounting", "japaneseDigitalTenThousand", "ideographDigital", "taiwaneseCounting":
            return formatKanji(n)
        default:
            return String(n)
        }
    }

    private static let daijiDigits: [Character] = Array("〇壱弐参四五六七八九")

    private static func formatDaiji(_ value: Int) -> String {
        guard value > 0 else { return "〇" }
        var rem = value
        var out = ""
        if rem >= 10_000 {
            out += formatDaiji(rem / 10_000) + "萬"
            rem %= 10_000
        }
        for (unitVal, unitChar) in [(1_000, "阡"), (100, "百"), (10, "拾")] where rem >= unitVal {
            out += String(daijiDigits[rem / unitVal]) + unitChar
            rem %= unitVal
        }
        if rem > 0 {
            out += String(daijiDigits[rem])
        }
        return out
    }

    private static func formatAlphabetic(_ value: Int, uppercase: Bool) -> String {
        var n = max(1, value)
        var chars: [Character] = []
        let base: UInt32 = uppercase ? 65 : 97
        while n > 0 {
            let rem = (n - 1) % 26
            chars.append(Character(UnicodeScalar(base + UInt32(rem))!))
            n = (n - 1) / 26
        }
        return String(chars.reversed())
    }

    private static func formatRoman(_ value: Int) -> String {
        let clamped = min(max(value, 1), 3999)
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var rem = clamped
        var out = ""
        for (unit, sym) in table {
            while rem >= unit {
                out += sym
                rem -= unit
            }
        }
        return out
    }

    private static func formatOrdinal(_ n: Int) -> String {
        let mod100 = n % 100
        if (11...13).contains(mod100) { return "\(n)th" }
        switch n % 10 {
        case 1: return "\(n)st"
        case 2: return "\(n)nd"
        case 3: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    private static func formatKanji(_ value: Int) -> String {
        guard value > 0 else { return "〇" }
        if value < 10 { return String(kanjiDigits[value]) }
        if value < 100 {
            let tens = value / 10
            let ones = value % 10
            let tenPart = (tens == 1 ? "" : String(kanjiDigits[tens])) + "十"
            let onePart = ones == 0 ? "" : String(kanjiDigits[ones])
            return tenPart + onePart
        }
        if value < 1000 {
            let hundreds = value / 100
            let rest = value % 100
            let hPart = (hundreds == 1 ? "" : String(kanjiDigits[hundreds])) + "百"
            return rest == 0 ? hPart : hPart + formatKanji(rest)
        }
        return String(value).map { ch -> Character in
            guard let d = ch.wholeNumberValue, d < 10 else { return ch }
            return kanjiDigits[d]
        }.reduce(into: "") { $0.append($1) }
    }
}
