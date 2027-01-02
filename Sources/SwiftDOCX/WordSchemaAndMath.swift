import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - ECMA-376 WordprocessingML Schema Ordering and Namespaces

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
        "mc": OPCNamespaces.markupCompatibility,
        "wp14": "http://schemas.microsoft.com/office/word/2010/wordprocessingDrawing",
        "wpi": "http://schemas.microsoft.com/office/word/2010/wordprocessingInk",
        "wne": "http://schemas.microsoft.com/office/word/2006/wordml",
        "w16": "http://schemas.microsoft.com/office/word/2018/wordml",
        "w16cex": "http://schemas.microsoft.com/office/word/2018/wordml/cex",
        "w16cid": "http://schemas.microsoft.com/office/word/2016/wordml/cid",
        "w16du": "http://schemas.microsoft.com/office/word/2023/wordml/word16du",
        "w16sdtdh": "http://schemas.microsoft.com/office/word/2020/wordml/sdtdatahash",
        "w16sdtfl": "http://schemas.microsoft.com/office/word/2024/wordml/sdtformatlock",
        "w16se": "http://schemas.microsoft.com/office/word/2015/wordml/symex",
        "a14": "http://schemas.microsoft.com/office/drawing/2010/main",
        "sl": "http://schemas.openxmlformats.org/schemaLibrary/2006/main",
        "lc": "http://schemas.openxmlformats.org/drawingml/2006/lockedCanvas"
    ]

    /// Prefixes the writer's own markup depends on. A source may bind others, such as `w14`, to the URIs of a
    /// pre-release Office and keeps those.
    static let writtenPrefixURIs = knownPrefixURIs.filter { prefix, _ in
        ["w", "r", "wp", "a", "pic", "c", "wps", "m", "mc"].contains(prefix)
    }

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
        "uiCompat97To2003": 145,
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

    static func isWordElement(_ element: SwiftOfficeCore.XMLElement, named name: String, in scope: [String: String]) -> Bool {
        guard element.localName == name else { return false }
        let uri = MarkupCompatibility.collectNamespaces(on: element, inheriting: scope)[element.prefix ?? ""]
        return uri.map(OPCPackage.transitionalAddress) == WordNamespaces.w
    }

    static func wordChild(
        _ name: String, of root: SwiftOfficeCore.XMLElement?, inheriting scope: [String: String] = [:]
    ) -> SwiftOfficeCore.XMLElement? {
        guard let root else { return nil }
        let namespaces = MarkupCompatibility.collectNamespaces(on: root, inheriting: scope)
        return root.elementChildren.first { isWordElement($0, named: name, in: namespaces) }
    }

    static func insertSettingElement(
        _ element: SwiftOfficeCore.XMLElement,
        into root: inout SwiftOfficeCore.XMLElement
    ) {
        let targetName = element.localName
        let scope = MarkupCompatibility.collectNamespaces(on: root)
        root.children.removeAll {
            if case .element(let existing) = $0 { return isWordElement(existing, named: targetName, in: scope) }
            return false
        }
        let targetRank = settingsOrder[targetName] ?? 105
        let insertIndex = root.children.firstIndex { child in
            guard case .element(let existing) = child else { return false }
            let existingRank = settingsRank(for: existing)
            return existingRank > targetRank
        } ?? root.children.count
        root.children.insert(.element(element), at: insertIndex)
    }

    private static func settingsRank(for element: SwiftOfficeCore.XMLElement) -> Int {
        if let prefix = element.prefix, prefix != "w" && prefix != "m" && prefix != "sl" {
            return 300
        }
        return settingsOrder[element.localName] ?? 290
    }

    static func normalizeSettingsRoot(_ root: inout SwiftOfficeCore.XMLElement) {
        let scope = MarkupCompatibility.collectNamespaces(on: root)
        let elements = root.elementChildren.map { child -> SwiftOfficeCore.XMLElement in
            var el = child
            let namespaces = MarkupCompatibility.collectNamespaces(on: child, inheriting: scope)
            if el.localName == "zoom", namespaces[el.prefix ?? ""].map(OPCPackage.transitionalAddress) == WordNamespaces.w,
               el.attribute(localName: "percent") == nil {
                var prefix = el.prefix ?? "w"
                if namespaces[prefix].map(OPCPackage.transitionalAddress) != WordNamespaces.w {
                    while namespaces[prefix] != nil { prefix += "w" }
                    el[attribute: "xmlns:" + prefix] = WordNamespaces.w
                }
                el.attributes.append(SwiftOfficeCore.XMLAttribute(prefix + ":percent", "100"))
            }
            return el
        }
        root.children = elements.enumerated()
            .sorted { lhs, rhs in
                let lRank = settingsRank(for: lhs.element)
                let rRank = settingsRank(for: rhs.element)
                return lRank != rRank ? lRank < rRank : lhs.offset < rhs.offset
            }
            .map { .element($0.element) }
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

    /// The root of a part, with `w:` for the main namespace. Some programs write another prefix, which no other document
    /// declares, and the content may move there.
    static func root(
        of path: String, in package: OPCPackage, limits: SecurityLimits
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement? {
        guard let root = try package.xmlPart(path, limits: limits)?.root else { return nil }
        return normalizedRoot(root)
    }

    static func isWordRoot(_ root: SwiftOfficeCore.XMLElement) -> Bool {
        let uri = MarkupCompatibility.collectNamespaces(on: root)[root.prefix ?? ""]
        return uri.map(OPCPackage.transitionalAddress) == WordNamespaces.w
    }

    static func normalizedRoot(_ root: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        let declared = MarkupCompatibility.collectNamespaces(on: root)
        let prefixes = declared.filter { OPCPackage.transitionalAddress($0.value) == WordNamespaces.w }
        let others = Set(prefixes.keys).subtracting(["w"])
        guard !others.isEmpty, prefixes["w"] != nil || declared["w"] == nil else { return root }
        var result = renaming(others.union(["w"]), in: root)
        result[attribute: "xmlns:w"] = prefixes[root.prefix ?? ""] ?? WordNamespaces.w
        return result
    }

    /// Bind the prefix used by generated attributes as well as elements, even with a default namespace.
    static func editableRoot(
        of path: String, in package: OPCPackage, limits: SecurityLimits
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement? {
        guard var root = try root(of: path, in: package, limits: limits) else { return nil }
        if let binding = root[attribute: "xmlns:w"], OPCPackage.transitionalAddress(binding) != WordNamespaces.w {
            throw .damaged("The w prefix is bound to a different namespace", part: path)
        }
        root[attribute: "xmlns:w"] = WordNamespaces.w
        return root
    }

    /// An empty prefix stands for elements without one.
    private static func renaming(_ prefixes: Set<String>, in element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        var copy = element
        // A child may bind w to an extension. Leave other Word prefixes intact until w is in scope again.
        if prefixes.contains("w") {
            if prefixes.contains(element.prefix ?? "") { copy.name = "w:" + element.localName }
            for index in copy.attributes.indices {
                guard let prefix = copy.attributes[index].prefix, prefixes.contains(prefix) else { continue }
                copy.attributes[index].name = "w:" + copy.attributes[index].localName
            }
        }
        copy.children = element.children.map { child in
            guard case .element(let inner) = child else { return child }
            var inherited = prefixes
            for (prefix, uri) in MarkupCompatibility.collectNamespaces(on: inner) {
                if OPCPackage.transitionalAddress(uri) == WordNamespaces.w {
                    inherited.insert(prefix)
                } else {
                    inherited.remove(prefix)
                }
            }
            return .element(renaming(inherited, in: inner))
        }
        return copy
    }

    static func finalizeRootNamespaces(
        on root: inout SwiftOfficeCore.XMLElement,
        preserving sourceRoot: SwiftOfficeCore.XMLElement? = nil
    ) {
        var usedPrefixes = Set<String>()
        collectUsedPrefixes(in: root, into: &usedPrefixes)

        var attrs = WordNamespaces.declarations.map { name, uri in
            let source = name == "xmlns:w14" ? sourceRoot?.attributes.first { $0.name == name } : nil
            return source ?? SwiftOfficeCore.XMLAttribute(name, uri)
        }
        for preservedAttr in sourceRoot?.attributes ?? []
        where !preservedAttr.hasLocalName("Ignorable") && !attrs.contains(where: { $0.name == preservedAttr.name }) {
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
        // Content of another document can use extensions that nobody knows here. With them, no program could read the part.
        if !usedPrefixes.subtracting(declaredPrefixes).subtracting(["xml", "xmlns"]).isEmpty {
            root = withoutUndeclaredPrefixes(root, declared: declaredPrefixes.union(["xml", "xmlns"])) ?? root
        }

        var ignorableOrder: [String] = []
        if let existingIgnorable = sourceRoot?.attribute(localName: "Ignorable") {
            for token in existingIgnorable.split(whereSeparator: \.isWhitespace).map(String.init)
            where declaredPrefixes.contains(token) && !ignorableOrder.contains(token) {
                ignorableOrder.append(token)
            }
        }
        // Producers declare shape prefixes without making them ignorable, because they matter to the content.
        let extensions: Set<String> = ["w14", "w15", "wp14", "wps", "wpg", "wpc"]
        for extPrefix in usedPrefixes.sorted() where extensions.contains(extPrefix) || extPrefix.hasPrefix("w16") {
            guard !(extPrefix.hasPrefix("wp") && sourceRoot?.attributes.contains { $0.name == "xmlns:\(extPrefix)" } == true)
                && declaredPrefixes.contains(extPrefix) && !ignorableOrder.contains(extPrefix) else { continue }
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

    /// `mc:Choice` names the extensions that a program must know.
    private static func requiredPrefixes(of element: SwiftOfficeCore.XMLElement) -> [String] {
        guard element.localName == "Choice" else { return [] }
        return element.attribute(localName: "Requires")?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
    }

    private static func withoutUndeclaredPrefixes(
        _ element: SwiftOfficeCore.XMLElement,
        declared: Set<String>
    ) -> SwiftOfficeCore.XMLElement? {
        let declared = declared.union(element.attributes.compactMap { $0.prefix == "xmlns" ? $0.localName : nil })
        func isKnown(_ prefix: String?) -> Bool { prefix.map(declared.contains) ?? true }
        guard isKnown(element.prefix) else { return nil }
        var copy = element
        copy.attributes.removeAll { !isKnown($0.prefix) }
        copy.children = element.children.compactMap { child in
            guard case .element(let inner) = child else { return child }
            return withoutUndeclaredPrefixes(inner, declared: declared).map { .element($0) }
        }
        return copy
    }

    static func collectUsedPrefixes(in element: SwiftOfficeCore.XMLElement, into set: inout Set<String>) {
        if let p = element.prefix { set.insert(p) }
        for attr in element.attributes {
            if let p = attr.prefix, p != "xmlns" { set.insert(p) }
        }
        set.formUnion(requiredPrefixes(of: element))
        for child in element.elementChildren {
            collectUsedPrefixes(in: child, into: &set)
        }
    }
}

// MARK: - Office Math (OMML) Codec Facade

enum WordMathCodec {
    static func extractText(from element: SwiftOfficeCore.XMLElement) -> String {
        OMMLSerializer.plainText(OMMLSerializer.parse(element))
    }

    static func buildOMMLElement(for math: WordMath) -> SwiftOfficeCore.XMLElement {
        if !math.nodes.isEmpty && (OMMLMathRenderer.hasStructuredConstructs(math.nodes) || math.nodes != [.run(math.text)]) {
            return OMMLSerializer.serialize(math.nodes, isDisplay: math.isDisplay)
        }
        let lines = math.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let oMaths = (lines.isEmpty ? [""] : lines).map { line in
            SwiftOfficeCore.XMLElement("m:oMath", elements: [
                SwiftOfficeCore.XMLElement("m:r", elements: [
                    SwiftOfficeCore.XMLElement("m:t", [("xml:space", "preserve")], text: line)
                ])
            ])
        }
        if math.isDisplay || oMaths.count > 1 {
            return SwiftOfficeCore.XMLElement("m:oMathPara", elements: oMaths)
        }
        return oMaths[0]
    }

    static func latex(from element: SwiftOfficeCore.XMLElement) -> String {
        OMMLFormatter.latex(OMMLSerializer.parse(element))
    }

    static func mathML(from element: SwiftOfficeCore.XMLElement, display: Bool) -> String {
        OMMLFormatter.mathML(OMMLSerializer.parse(element), display: display)
    }
}

extension WordMath {
    /// Converts this OMML math expression into LaTeX notation.
    public func latex() -> String {
        if let preserved = reusableElement {
            return WordMathCodec.latex(from: preserved.xml)
        }
        if !nodes.isEmpty {
            return OMMLFormatter.latex(nodes)
        }
        return text
    }

    /// Converts this OMML math expression into W3C Presentation MathML.
    public func mathML() -> String {
        if let preserved = reusableElement {
            return WordMathCodec.mathML(from: preserved.xml, display: isDisplay)
        }
        if !nodes.isEmpty {
            return OMMLFormatter.mathML(nodes, display: isDisplay)
        }
        let xml = WordMathCodec.buildOMMLElement(for: self)
        return WordMathCodec.mathML(from: xml, display: isDisplay)
    }
}

// MARK: - Multi-Level Numbering Map and Formatter

struct WordNumberingLevel: Sendable, Hashable {
    var kind: WordListKind
    var numFmt: String
    var levelText: String
    var start: Int
    var hasStartOverride: Bool
    var indentLeft: Double?
    var firstLineIndent: Double?
    var fontName: String?
    /// `w:lvlRestart`: number of leading levels that restart this one; `nil` means all of them, 0 none.
    var restartAfterLevel: Int?
    /// `w:isLgl`: every referenced level shows in decimal.
    var isLegal = false
    /// `w:suff` other than the default tab.
    var suffix: String?
    var justification: String?
    /// `w:rPr` of the marker itself.
    var markerStyle: WordResolvedStyle?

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
    /// The list definition an instance counts in; instances of one definition share their count.
    var abstractIDByNumID: [Int: Int] = [:]

    init() {}

    init(
        _ root: SwiftOfficeCore.XMLElement,
        stylesRoot: SwiftOfficeCore.XMLElement? = nil,
        theme: WordThemeMap = WordThemeMap()
    ) {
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
        var linkedAbstract: [Int: Int] = [:]
        for (id, abstract) in abstractElements {
            if let linkedStyle = abstract.firstChild(localName: "numStyleLink")?.attribute(localName: "val"),
               let targetNumID = styleNumIDByStyleID[linkedStyle],
               let targetAbsID = numToAbstract[targetNumID],
               let targetAbs = abstractElements[targetAbsID] {
                abstractLevels[id] = Self.parseLevels(targetAbs.children(localName: "lvl"), theme: theme)
                linkedAbstract[id] = targetAbsID
            } else {
                abstractLevels[id] = Self.parseLevels(abstract.children(localName: "lvl"), theme: theme)
            }
        }

        for num in root.children(localName: "num") {
            guard let id = num.attribute(localName: "numId").flatMap(Int.init),
                  let abstractID = num.firstChild(localName: "abstractNumId")?.intValue else { continue }
            var levels = abstractLevels[abstractID] ?? [:]
            for overrideEl in num.children(localName: "lvlOverride") {
                guard let ilvl = Self.levelIndex(of: overrideEl) else { continue }
                if let lvlEl = overrideEl.firstChild(localName: "lvl"),
                   let parsed = Self.parseLevel(lvlEl, theme: theme) {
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
            abstractIDByNumID[id] = linkedAbstract[abstractID] ?? abstractID
        }
    }

    /// Word has nine list levels.
    private static func levelIndex(of element: SwiftOfficeCore.XMLElement) -> Int? {
        element.attribute(localName: "ilvl").flatMap(Int.init).flatMap { (0...8).contains($0) ? $0 : nil }
    }

    private static func parseLevels(
        _ elements: [SwiftOfficeCore.XMLElement],
        theme: WordThemeMap
    ) -> [Int: WordNumberingLevel] {
        var result: [Int: WordNumberingLevel] = [:]
        for el in elements {
            guard let ilvl = levelIndex(of: el),
                  let parsed = parseLevel(el, theme: theme) else { continue }
            result[ilvl] = parsed
        }
        return result
    }

    private static func parseLevel(
        _ element: SwiftOfficeCore.XMLElement,
        theme: WordThemeMap
    ) -> WordNumberingLevel? {
        guard let ilvl = levelIndex(of: element) else { return nil }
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

        var level = WordNumberingLevel(
            kind: kind,
            numFmt: fmt,
            levelText: rawText ?? defaultText,
            start: start,
            indentLeft: indentLeft,
            firstLineIndent: firstLine,
            fontName: font
        )
        level.restartAfterLevel = element.firstChild(localName: "lvlRestart")?.intValue
        level.isLegal = element.firstChild(localName: "isLgl").map { WordXML.isOn($0) } ?? false
        level.suffix = element.firstChild(localName: "suff")?.attribute(localName: "val")
        level.justification = element.firstChild(localName: "lvlJc")?.attribute(localName: "val")
        if let rPr = element.firstChild(localName: "rPr") {
            var style = WordResolvedStyle(styleID: "")
            WordStyleSheet.applyRunProperties(rPr, to: &style, theme: theme)
            level.markerStyle = style
        }
        return level
    }
}

/// Running counts of every list in a story.
struct WordListCounters: Sendable {
    /// Lists without a numbering instance end at the first paragraph that is not in one.
    private static let anonymousList = Int.min

    private var valuesByList: [Int: [Int: Int]] = [:]
    /// Instances whose `w:startOverride` has taken effect, per level.
    private var startedOverrides: Set<[Int]> = []

    mutating func endAnonymousLists() {
        valuesByList[Self.anonymousList] = nil
    }

    /// Counts `list` and returns the values of all levels.
    mutating func advance(_ list: WordListItem, level: Int, numbering: WordNumberingMap) -> [Int: Int] {
        let levels = list.numberingID.flatMap { numbering.levelsByNumID[$0] }
        // Unresolvable instances count on their own; negative keys cannot meet a definition's ID.
        let key = list.numberingID.map { numbering.abstractIDByNumID[$0] ?? -1 - $0 } ?? Self.anonymousList
        var values = valuesByList[key] ?? [:]
        for deeper in values.keys where deeper > level {
            if let limit = levels?[deeper]?.restartAfterLevel, level >= limit { continue }
            values[deeper] = nil
        }
        let start = list.startAt ?? levels?[level]?.start ?? 1
        let overridesStart = levels?[level]?.hasStartOverride == true
            && startedOverrides.insert([list.numberingID ?? 0, level]).inserted
        if list.restartsNumbering || overridesStart {
            values[level] = start
        } else {
            values[level] = values[level].map { $0 == .max ? $0 : $0 + 1 } ?? start
        }
        valuesByList[key] = values
        return values
    }
}

/// The numbers that Word shows for the items of numbered lists, in reading order.
package struct WordListNumbers {
    private let numbering: WordNumberingMap
    private var counters = WordListCounters()

    /// For lists without definitions from a file.
    package init() { numbering = WordNumberingMap() }

    package init(_ document: WordDocument) { numbering = document.numberingMap }

    package mutating func next(for item: WordListItem) -> Int {
        let level = min(8, max(0, item.level))
        return counters.advance(item, level: level, numbering: numbering)[level] ?? 1
    }

    package mutating func endAnonymousLists() { counters.endAnonymousLists() }

    package mutating func startStory() { counters = WordListCounters() }
}

enum WordNumberingFormatter {
    private static let defaultBullets = ["•", "◦", "▪"]

    /// `number` is `nil` for bullets.
    static func formatMarker(
        for list: WordListItem,
        numbering: WordNumberingMap,
        counters: inout WordListCounters
    ) -> (marker: String, levelDef: WordNumberingLevel?, number: Int?) {
        let level = min(8, max(0, list.level))
        let numID = list.numberingID ?? 0
        let numLevels = numID != 0 ? numbering.levelsByNumID[numID] : nil
        let levelDef = (numLevels?[level]).flatMap { $0.kind == list.kind ? $0 : nil }

        if list.kind == .bullet {
            if let levelDef {
                if levelDef.numFmt == "none" { return ("", levelDef, nil) }
                let glyph = bullet(levelDef.levelText, font: levelDef.fontName ?? levelDef.markerStyle?.fontName)
                return (glyph.isEmpty ? defaultBullets[level % 3] : glyph, levelDef, nil)
            }
            return (defaultBullets[level % 3], nil, nil)
        }

        let active = counters.advance(list, level: level, numbering: numbering)
        let number = active[level] ?? 1
        guard let levelDef else {
            let formats = ["decimal", "lowerLetter", "lowerRoman"]
            let formatted = formatNumber(number, format: formats[level % 3])
            return ("\(formatted).", nil, number)
        }

        if levelDef.numFmt == "none" { return ("", levelDef, number) }
        var text = levelDef.levelText
        if text.isEmpty {
            return ("\(formatNumber(number, format: levelDef.numFmt)).", levelDef, number)
        }
        for idx in 0...8 {
            let token = "%\(idx + 1)"
            guard text.contains(token) else { continue }
            let lvlFmt = levelDef.isLegal ? "decimal" : numLevels?[idx]?.numFmt ?? levelDef.numFmt
            let val = active[idx] ?? (numLevels?[idx]?.start ?? 1)
            text = text.replacingOccurrences(of: token, with: formatNumber(val, format: lvlFmt))
        }
        return (text, levelDef, number)
    }

    /// `font` is that of the level, if the file names one.
    static func bullet(_ raw: String, font: String?) -> String {
        // "o" is Courier New's hollow bullet.
        if raw == "o", !SymbolFont.isPictureFont(font) { return "◦" }
        return raw.unicodeScalars.map { scalar in
            if let sign = SymbolFont.unicode(scalar, font: font) { return String(sign) }
            guard (0xF000...0xF0FF).contains(scalar.value) else { return String(scalar) }
            // Files without a font mean one of these two. Signs of other fonts show as a plain bullet.
            let usual = scalar.value == 0xF0B7 ? "Symbol" : "Wingdings"
            return font == nil ? SymbolFont.unicode(scalar, font: usual).map(String.init) ?? "•" : "•"
        }.joined()
    }
}
