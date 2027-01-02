import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Style Sheet Preservation and Built-In Style Injection

struct WordStyleIDs {
    private let path: String
    private var root: SwiftOfficeCore.XMLElement
    private var existingIDs: Set<String> = []
    private var tableStyleVisibleBorders: [String: Bool] = [:]
    private var idByName: [String: String] = [:]
    /// The styles of other documents by ID, and the IDs that they have here.
    private var foreignStyles: [ObjectIdentifier: [String: SwiftOfficeCore.XMLElement]] = [:]
    private var adoptedIDs: [ObjectIdentifier: [String: String]] = [:]
    let isNewPart: Bool
    private var isDirty: Bool

    init(package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        let rel = package.relationships(for: mainPath).first { WordPartRole($0) == .styles }
        let path: String
        if let rel {
            path = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
        } else {
            path = WordPartRole.styles.unusedPath(in: package)
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.styles,
                target: OPCPackage.relativeTarget(to: path, from: mainPath)
            )
        }

        if let existing = try WordSchema.editableRoot(of: path, in: package, limits: limits) {
            self = WordStyleIDs(path: path, root: existing, isNewPart: false)
            for style in existing.children(localName: "style") {
                guard let id = style.attribute(localName: "styleId") else { continue }
                existingIDs.insert(id)
                if let name = style.firstChild(localName: "name")?.attribute(localName: "val")?.lowercased() {
                    idByName[name] = id
                }
                if (style.attribute(localName: "type") ?? "paragraph") == "table" {
                    tableStyleVisibleBorders[id] = Self.styleElementHasVisibleBorders(style)
                }
            }
        } else {
            self = WordStyleIDs(newPartAt: path)
        }
    }

    private init(path: String, root: SwiftOfficeCore.XMLElement, isNewPart: Bool) {
        self.path = path
        self.root = root
        self.isNewPart = isNewPart
        isDirty = isNewPart
    }

    mutating func install(_ elements: [SwiftOfficeCore.XMLElement]) {
        root = SwiftOfficeCore.XMLElement("w:styles", [("xmlns:w", WordNamespaces.w)], elements: elements)
        existingIDs.removeAll()
        idByName.removeAll()
        for element in elements {
            guard let id = element.attribute(localName: "styleId") else { continue }
            existingIDs.insert(id)
            if let name = element.firstChild(localName: "name")?.attribute(localName: "val") { idByName[name.lowercased()] = id }
        }
        _ = ensureNormal()
    }

    /// The style sheet of a document that has none.
    private init(newPartAt path: String) {
        self.init(path: path, root: SwiftOfficeCore.XMLElement("w:styles", [("xmlns:w", WordNamespaces.w)], elements: [
            SwiftOfficeCore.XMLElement("w:docDefaults", elements: [
                SwiftOfficeCore.XMLElement("w:rPrDefault", elements: [
                    SwiftOfficeCore.XMLElement("w:rPr", elements: [
                        SwiftOfficeCore.XMLElement("w:rFonts", [
                            ("w:ascii", "Calibri"), ("w:hAnsi", "Calibri"), ("w:cs", "Calibri")
                        ]),
                        SwiftOfficeCore.XMLElement("w:sz", [("w:val", "22")]),
                        SwiftOfficeCore.XMLElement("w:szCs", [("w:val", "22")])
                    ])
                ]),
                SwiftOfficeCore.XMLElement("w:pPrDefault", elements: [
                    SwiftOfficeCore.XMLElement("w:pPr", elements: [
                        SwiftOfficeCore.XMLElement("w:spacing", [
                            ("w:after", "160"), ("w:line", "259"), ("w:lineRule", "auto")
                        ])
                    ])
                ])
            ])
        ]), isNewPart: true)
        _ = ensureNormal()
    }

    /// Every style that saving can add, as a document has them after it was saved and opened again. Pages of documents
    /// built in code use them too, so they look the same before and after saving.
    static let builtIn: WordResolvedStyleSheet = {
        var styles = WordStyleIDs(newPartAt: "")
        _ = styles.id(for: .title)
        for level in 1...9 { _ = styles.id(for: .heading(level)) }
        _ = styles.tableGridID()
        return WordStyleSheet(styles.root).resolved
    }()

    private static func styleElementHasVisibleBorders(_ style: SwiftOfficeCore.XMLElement) -> Bool {
        func bordersVisible(_ container: SwiftOfficeCore.XMLElement?) -> Bool {
            guard let container else { return false }
            return container.elementChildren.contains {
                !["none", "nil"].contains(($0.attribute(localName: "val") ?? "none").lowercased())
            }
        }
        if bordersVisible(style.firstChild(localName: "tblPr")?.firstChild(localName: "tblBorders")) {
            return true
        }
        if bordersVisible(style.firstChild(localName: "tcPr")?.firstChild(localName: "tcBorders")) {
            return true
        }
        for cond in style.children(localName: "tblStylePr") {
            if bordersVisible(cond.firstChild(localName: "tblPr")?.firstChild(localName: "tblBorders"))
                || bordersVisible(cond.firstChild(localName: "tcPr")?.firstChild(localName: "tcBorders")) {
                return true
            }
        }
        return false
    }

    func hasStyle(id: String) -> Bool {
        existingIDs.contains(id)
    }

    func hasTableStyle(id: String) -> Bool {
        tableStyleVisibleBorders[id] != nil
    }

    func tableStyleHasVisibleBorders(id: String) -> Bool {
        tableStyleVisibleBorders[id] ?? false
    }

    mutating func id(for style: WordParagraphStyle) -> String? {
        switch style {
        case .normal:
            return nil
        case .title:
            if let existing = idByName["title"] ?? (existingIDs.contains("Title") ? "Title" : nil) {
                return existing
            }
            addStyle(
                id: "Title",
                name: "Title",
                type: "paragraph",
                basedOn: ensureNormal(),
                pPr: [SwiftOfficeCore.XMLElement("w:spacing", [("w:after", "80")])],
                rPr: [
                    SwiftOfficeCore.XMLElement("w:sz", [("w:val", "56")]),
                    SwiftOfficeCore.XMLElement("w:szCs", [("w:val", "56")])
                ]
            )
            return "Title"
        case .heading(let rawLevel):
            let level = min(max(rawLevel, 1), 9)
            let key = "heading \(level)"
            let fallbackID = "Heading\(level)"
            if let existing = idByName[key] ?? (existingIDs.contains(fallbackID) ? fallbackID : nil) {
                return existing
            }
            let halfPoints = ["32", "26", "24", "22", "22", "22", "22", "22", "22"][level - 1]
            let before = level == 1 ? "240" : "80"
            addStyle(
                id: fallbackID,
                name: key,
                type: "paragraph",
                basedOn: ensureNormal(),
                pPr: [
                    SwiftOfficeCore.XMLElement("w:keepNext"),
                    SwiftOfficeCore.XMLElement("w:keepLines"),
                    SwiftOfficeCore.XMLElement("w:spacing", [("w:before", before), ("w:after", "0")]),
                    SwiftOfficeCore.XMLElement("w:outlineLvl", [("w:val", String(level - 1))])
                ],
                rPr: [
                    SwiftOfficeCore.XMLElement("w:b"),
                    SwiftOfficeCore.XMLElement("w:bCs"),
                    SwiftOfficeCore.XMLElement("w:color", [("w:val", "2F5496")]),
                    SwiftOfficeCore.XMLElement("w:sz", [("w:val", halfPoints)]),
                    SwiftOfficeCore.XMLElement("w:szCs", [("w:val", halfPoints)])
                ]
            )
            return fallbackID
        case .custom(let customID):
            return existingIDs.contains(customID) ? customID : nil
        }
    }

    mutating func hyperlinkID() -> String {
        if let existing = idByName["hyperlink"] ?? (existingIDs.contains("Hyperlink") ? "Hyperlink" : nil) {
            return existing
        }
        addStyle(
            id: "Hyperlink",
            name: "Hyperlink",
            type: "character",
            rPr: [
                SwiftOfficeCore.XMLElement("w:color", [("w:val", "0563C1")]),
                SwiftOfficeCore.XMLElement("w:u", [("w:val", "single")])
            ]
        )
        return "Hyperlink"
    }

    mutating func noteReferenceID(kind: String) -> String {
        let nameKey = "\(kind) reference"
        let defaultID = kind == "footnote" ? "FootnoteReference" : "EndnoteReference"
        let displayName = kind == "footnote" ? "footnote reference" : "endnote reference"
        if let existing = idByName[nameKey] ?? (existingIDs.contains(defaultID) ? defaultID : nil) {
            return existing
        }
        addStyle(
            id: defaultID,
            name: displayName,
            type: "character",
            rPr: [SwiftOfficeCore.XMLElement("w:vertAlign", [("w:val", "superscript")])]
        )
        return defaultID
    }

    mutating func tableGridID() -> String {
        if let existing = idByName["table grid"] ?? (existingIDs.contains("TableGrid") ? "TableGrid" : nil) {
            return existing
        }
        let single = [("w:val", "single"), ("w:sz", "4"), ("w:space", "0"), ("w:color", "auto")]
        let borders = SwiftOfficeCore.XMLElement("w:tblBorders", elements: [
            "w:top", "w:left", "w:bottom", "w:right", "w:insideH", "w:insideV"
        ].map { SwiftOfficeCore.XMLElement($0, single) })
        let style = SwiftOfficeCore.XMLElement(
            "w:style",
            [("w:type", "table"), ("w:styleId", "TableGrid")],
            elements: [
                SwiftOfficeCore.XMLElement("w:name", [("w:val", "Table Grid")]),
                // As in Word: the distance between paragraphs of the text is not for cells.
                SwiftOfficeCore.XMLElement("w:pPr", elements: [
                    SwiftOfficeCore.XMLElement("w:spacing", [("w:after", "0"), ("w:line", "240"), ("w:lineRule", "auto")])
                ]),
                SwiftOfficeCore.XMLElement("w:tblPr", elements: [borders])
            ]
        )
        root.append(style)
        isDirty = true
        existingIDs.insert("TableGrid")
        tableStyleVisibleBorders["TableGrid"] = true
        idByName["table grid"] = "TableGrid"
        return "TableGrid"
    }

    @discardableResult
    private mutating func ensureNormal() -> String {
        if let existing = idByName["normal"] ?? (existingIDs.contains("Normal") ? "Normal" : nil) {
            return existing
        }
        let style = SwiftOfficeCore.XMLElement(
            "w:style",
            [("w:type", "paragraph"), ("w:default", "1"), ("w:styleId", "Normal")],
            elements: [SwiftOfficeCore.XMLElement("w:name", [("w:val", "Normal")])]
        )
        root.append(style)
        isDirty = true
        existingIDs.insert("Normal")
        idByName["normal"] = "Normal"
        return "Normal"
    }

    private mutating func addStyle(
        id: String,
        name: String,
        type: String,
        basedOn: String? = nil,
        pPr: [SwiftOfficeCore.XMLElement] = [],
        rPr: [SwiftOfficeCore.XMLElement] = []
    ) {
        var children = [SwiftOfficeCore.XMLElement("w:name", [("w:val", name)])]
        if let basedOn {
            children.append(SwiftOfficeCore.XMLElement("w:basedOn", [("w:val", basedOn)]))
        }
        if !pPr.isEmpty { children.append(SwiftOfficeCore.XMLElement("w:pPr", elements: pPr)) }
        if !rPr.isEmpty { children.append(SwiftOfficeCore.XMLElement("w:rPr", elements: rPr)) }
        let style = SwiftOfficeCore.XMLElement("w:style", [("w:type", type), ("w:styleId", id)], elements: children)
        root.append(style)
        isDirty = true
        existingIDs.insert(id)
        idByName[name.lowercased()] = id
    }

    /// The ID that a style of another document has here. A style that is missing here comes along, with the styles that
    /// it refers to. As in Word, a style of the same name here takes its place.
    mutating func adopt(_ id: String, from token: WordImportToken) -> String? {
        var added: [AddedStyle] = []
        let result = place(id, from: token, added: &added)
        while let (style, id, name) = added.popLast() {
            var copy = style
            // The document has its own default styles.
            copy.attributes.removeAll { ["styleId", "default"].contains($0.localName) }
            copy.attributes.append(SwiftOfficeCore.XMLAttribute("w:styleId", id))
            copy.children = style.elementChildren.compactMap { child -> SwiftOfficeCore.XMLChild? in
                switch child.localName {
                case "name":
                    return .element(SwiftOfficeCore.XMLElement(child.name, [("w:val", name)]))
                case "basedOn", "next", "link":
                    let target = child.attribute(localName: "val").flatMap { place($0, from: token, added: &added) }
                    guard let target else { return nil }
                    return .element(SwiftOfficeCore.XMLElement(child.name, [("w:val", target)]))
                case "pPr":
                    // Paragraphs name their lists themselves.
                    let properties = child.elementChildren.filter { $0.localName != "numPr" }
                    return .element(SwiftOfficeCore.XMLElement(child.name, elements: properties))
                default:
                    return .element(child)
                }
            }
            root.append(copy)
            isDirty = true
            if Self.type(of: copy) == "table" {
                tableStyleVisibleBorders[id] = Self.styleElementHasVisibleBorders(copy)
            }
        }
        return result
    }

    private typealias AddedStyle = (style: SwiftOfficeCore.XMLElement, id: String, name: String)

    private mutating func place(_ id: String, from token: WordImportToken, added: inout [AddedStyle]) -> String? {
        let key = ObjectIdentifier(token)
        if let known = adoptedIDs[key]?[id] { return known }
        if foreignStyles[key] == nil {
            let all = token.styles?.children(localName: "style") ?? []
            let named = all.compactMap { style in style.attribute(localName: "styleId").map { ($0, style) } }
            foreignStyles[key] = Dictionary(named, uniquingKeysWith: { first, _ in first })
        }
        guard let style = foreignStyles[key]?[id] else { return nil }
        let ownName = style.firstChild(localName: "name")?.attribute(localName: "val") ?? id
        var (result, name) = (id, ownName)
        if let own = idByName[name.lowercased()], type(ofStyle: own) == Self.type(of: style) {
            result = own
        } else {
            var number = 1
            while existingIDs.contains(result) || idByName[name.lowercased()] != nil {
                number += 1
                if existingIDs.contains(result) { result = "\(id)\(number)" }
                if idByName[name.lowercased()] != nil { name = "\(ownName) \(number)" }
            }
            existingIDs.insert(result)
            idByName[name.lowercased()] = result
            added.append((style, result, name))
        }
        adoptedIDs[key, default: [:]][id] = result
        return result
    }

    private func type(ofStyle id: String) -> String? {
        root.children(localName: "style").first { $0.attribute(localName: "styleId") == id }.map(Self.type)
    }

    private static func type(of style: SwiftOfficeCore.XMLElement) -> String {
        style.attribute(localName: "type") ?? "paragraph"
    }

    func write(into package: inout OPCPackage) throws(OfficeError) {
        guard isDirty else { return }
        var outRoot = root
        if isNewPart || !adoptedIDs.isEmpty {
            WordSchema.finalizeRootNamespaces(on: &outRoot, preserving: root)
        }
        try package.setXMLPart(
            path,
            contentType: WordContentTypes.styles,
            document: SwiftOfficeCore.XMLDocument(root: outRoot)
        )
    }
}

// MARK: - Numbering Part Preservation and List Serialization

struct WordNumberingBuilder {
    private let path: String?
    private var root: SwiftOfficeCore.XMLElement?
    private var existingNumIDs: Set<Int> = []
    private var abstractNumByNumID: [Int: Int] = [:]
    private var nextAbstractID = 1
    private var nextNumID = 1
    private var activeKind: WordListKind?
    private var activeNumID: Int?
    private var activeAbstractID: Int?
    /// Added definitions, inserted once in `write`: the source part can be large.
    private var newAbstractNums: [SwiftOfficeCore.XMLElement] = []
    private var newNums: [SwiftOfficeCore.XMLElement] = []

    private let map: WordNumberingMap

    init(package: OPCPackage, mainPath: String, limits: SecurityLimits, map: WordNumberingMap) throws(OfficeError) {
        self.map = map
        let rel = package.relationships(for: mainPath).first { WordPartRole($0) == .numbering }
        if let rel {
            let resolved = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            path = resolved
            if let existing = try WordSchema.editableRoot(of: resolved, in: package, limits: limits) {
                root = existing
                nextAbstractID = nextNumber(after: existing.children(localName: "abstractNum").compactMap {
                    $0.attribute(localName: "abstractNumId").flatMap(Int.init)
                })
                for numEl in existing.children(localName: "num") {
                    guard let nid = numEl.attribute(localName: "numId").flatMap(Int.init) else { continue }
                    existingNumIDs.insert(nid)
                    if let aid = numEl.firstChild(localName: "abstractNumId")?.intValue {
                        abstractNumByNumID[nid] = aid
                    }
                }
                let cleanupID = existing.firstChild(localName: "numIdMacAtCleanup")?.intValue
                nextNumID = nextNumber(after: existingNumIDs.union(cleanupID.map { [$0] } ?? []))
            }
        } else {
            path = nil
        }
    }

    mutating func beginSequence() {
        activeKind = nil
        activeNumID = nil
        activeAbstractID = nil
    }

    /// Continues the sequence of an item written back with its own numbering markup.
    mutating func adopt(_ item: WordListItem?) {
        guard let item, let numID = item.numberingID, existingNumIDs.contains(numID) else {
            beginSequence()
            return
        }
        activeKind = item.kind
        activeNumID = numID
        activeAbstractID = abstractNumByNumID[numID]
    }

    private func matches(_ id: Int, item: WordListItem) -> Bool {
        let level = min(max(item.level, 0), 8)
        guard existingNumIDs.contains(id) else { return false }
        guard let levels = map.levelsByNumID[id] else { return id == activeNumID && activeKind == item.kind }
        return levels[level]?.kind == item.kind
    }

    mutating func numID(for item: WordListItem) -> Int {
        let clampedLevel = min(max(item.level, 0), 8)

        // 1. Explicit restart: emit `<w:lvlOverride><w:startOverride>` ONLY when `item.restartsNumbering == true`.
        if item.restartsNumbering {
            let baseAbstract: Int
            if let explicitNum = item.numberingID, matches(explicitNum, item: item), let mappedAbs = abstractNumByNumID[explicitNum] {
                baseAbstract = mappedAbs
            } else if activeKind == item.kind, let activeNumID, matches(activeNumID, item: item), let curAbs = activeAbstractID {
                baseAbstract = curAbs
            } else {
                baseAbstract = allocateAbstractDefinition(kind: item.kind)
            }
            let startVal = min(max(0, item.startAt ?? 1), Int(Int32.max))
            let overrideEl = SwiftOfficeCore.XMLElement(
                "w:lvlOverride",
                [("w:ilvl", String(clampedLevel))],
                elements: [SwiftOfficeCore.XMLElement("w:startOverride", [("w:val", String(startVal))])]
            )
            let allocatedNum = allocateNumInstance(abstractID: baseAbstract, overrides: [overrideEl])
            activeKind = item.kind
            activeAbstractID = baseAbstract
            activeNumID = allocatedNum
            return allocatedNum
        }

        // 2. Preserve existing imported `w:numId` when not restarting.
        if let explicitNum = item.numberingID, matches(explicitNum, item: item) {
            activeKind = item.kind
            activeNumID = explicitNum
            activeAbstractID = abstractNumByNumID[explicitNum]
            return explicitNum
        }

        // 3. Continue active sequence of the same list kind without emitting `<w:lvlOverride>`.
        if activeKind == item.kind, let currentNum = activeNumID, matches(currentNum, item: item) {
            return currentNum
        }

        // 4. Start a new sequence with a fresh `w:abstractNum` + `w:num` (no `<w:lvlOverride>`).
        let absID = allocateAbstractDefinition(kind: item.kind)
        let numID = allocateNumInstance(abstractID: absID, overrides: [])
        activeKind = item.kind
        activeAbstractID = absID
        activeNumID = numID
        return numID
    }

    private mutating func allocateAbstractDefinition(kind: WordListKind) -> Int {
        let absID = nextAbstractID
        nextAbstractID += 1
        var levels: [SwiftOfficeCore.XMLElement] = []
        let bullets = ["•", "◦", "▪"]
        let numFmts = ["decimal", "lowerLetter", "lowerRoman"]
        for lvl in 0...8 {
            let fmt = kind == .bullet ? "bullet" : numFmts[lvl % numFmts.count]
            let lvlText = kind == .bullet ? bullets[lvl % bullets.count] : "%\(lvl + 1)."
            let leftTwips = String(720 * (lvl + 1))
            var lvlChildren: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("w:start", [("w:val", "1")]),
                SwiftOfficeCore.XMLElement("w:numFmt", [("w:val", fmt)]),
                SwiftOfficeCore.XMLElement("w:lvlText", [("w:val", lvlText)]),
                SwiftOfficeCore.XMLElement("w:lvlJc", [("w:val", "left")]),
                SwiftOfficeCore.XMLElement("w:pPr", elements: [
                    SwiftOfficeCore.XMLElement("w:ind", [("w:left", leftTwips), ("w:hanging", "360")])
                ])
            ]
            if kind == .bullet {
                lvlChildren.append(SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rFonts", [
                        ("w:ascii", "Symbol"), ("w:hAnsi", "Symbol"), ("w:hint", "default")
                    ])
                ]))
            }
            levels.append(SwiftOfficeCore.XMLElement("w:lvl", [("w:ilvl", String(lvl))], elements: lvlChildren))
        }
        let absEl = SwiftOfficeCore.XMLElement(
            "w:abstractNum",
            [("w:abstractNumId", String(absID))],
            elements: [SwiftOfficeCore.XMLElement("w:multiLevelType", [("w:val", "hybridMultilevel")])] + levels
        )
        newAbstractNums.append(absEl)
        return absID
    }

    private mutating func allocateNumInstance(
        abstractID: Int,
        overrides: [SwiftOfficeCore.XMLElement]
    ) -> Int {
        let nid = nextNumID
        nextNumID += 1
        let numEl = SwiftOfficeCore.XMLElement(
            "w:num",
            [("w:numId", String(nid))],
            elements: [SwiftOfficeCore.XMLElement("w:abstractNumId", [("w:val", String(abstractID))])] + overrides
        )
        newNums.append(numEl)
        existingNumIDs.insert(nid)
        abstractNumByNumID[nid] = abstractID
        return nid
    }

    func write(into package: inout OPCPackage, mainPath: String) throws(OfficeError) {
        guard !newNums.isEmpty else { return }
        var outRoot = root ?? SwiftOfficeCore.XMLElement("w:numbering", [("xmlns:w", WordNamespaces.w)])
        WordSchema.insertNumberingElements(abstractNums: newAbstractNums, nums: newNums, into: &outRoot)
        let targetPath: String
        if let existingPath = path {
            targetPath = existingPath
        } else {
            targetPath = WordPartRole.numbering.unusedPath(in: package)
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.numbering,
                target: OPCPackage.relativeTarget(to: targetPath, from: mainPath)
            )
        }
        if path == nil {
            WordSchema.finalizeRootNamespaces(on: &outRoot)
        }
        try package.setXMLPart(
            targetPath,
            contentType: WordContentTypes.numbering,
            document: SwiftOfficeCore.XMLDocument(root: outRoot)
        )
    }
}
