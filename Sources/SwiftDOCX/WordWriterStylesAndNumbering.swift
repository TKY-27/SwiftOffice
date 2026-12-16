import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Style Sheet Preservation & Built-In Style Injection

struct WordStyleIDs {
    private let path: String
    private var root: SwiftOfficeCore.XMLElement
    private var existingIDs: Set<String> = []
    private var tableStyleVisibleBorders: [String: Bool] = [:]
    private var idByName: [String: String] = [:]
    let isNewPart: Bool
    private var isDirty: Bool

    init(package: inout OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        let rel = package.relationships(for: mainPath).first { !$0.isExternal && $0.type.hasSuffix("/styles") }
        if let rel {
            path = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
        } else {
            path = "/word/styles.xml"
            _ = package.addRelationship(
                from: mainPath,
                type: WordRelationshipTypes.styles,
                target: OPCPackage.relativeTarget(to: path, from: mainPath)
            )
        }

        if let existing = try package.xmlPart(path, limits: limits)?.root {
            root = existing
            isNewPart = false
            isDirty = false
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
            isNewPart = true
            isDirty = true
            root = SwiftOfficeCore.XMLElement("w:styles", [("xmlns:w", WordNamespaces.w)], elements: [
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
            ])
            _ = ensureNormal()
        }
    }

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

    func write(into package: inout OPCPackage) throws(OfficeError) {
        guard isDirty else { return }
        var outRoot = root
        if isNewPart {
            WordSchema.finalizeRootNamespaces(on: &outRoot)
        }
        try package.setXMLPart(
            path,
            contentType: WordContentTypes.styles,
            document: SwiftOfficeCore.XMLDocument(root: outRoot)
        )
    }
}

// MARK: - Numbering Part Preservation & Continuation-Safe List Serialization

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
    private var didMutate = false

    init(package: OPCPackage, mainPath: String, limits: SecurityLimits) throws(OfficeError) {
        let rel = package.relationships(for: mainPath).first { !$0.isExternal && $0.type.hasSuffix("/numbering") }
        if let rel {
            let resolved = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
            path = resolved
            if let existing = try package.xmlPart(resolved, limits: limits)?.root {
                root = existing
                for absEl in existing.children(localName: "abstractNum") {
                    if let aid = absEl.attribute(localName: "abstractNumId").flatMap(Int.init) {
                        nextAbstractID = max(nextAbstractID, aid + 1)
                    }
                }
                for numEl in existing.children(localName: "num") {
                    guard let nid = numEl.attribute(localName: "numId").flatMap(Int.init) else { continue }
                    existingNumIDs.insert(nid)
                    nextNumID = max(nextNumID, nid + 1)
                    if let aid = numEl.firstChild(localName: "abstractNumId")?.intValue {
                        abstractNumByNumID[nid] = aid
                    }
                }
                if let cleanupID = existing.firstChild(localName: "numIdMacAtCleanup")?.intValue {
                    nextNumID = max(nextNumID, cleanupID + 1)
                }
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

    mutating func numID(for item: WordListItem) -> Int {
        let clampedLevel = min(max(item.level, 0), 8)
        ensureRoot()

        // 1. Explicit restart: emit `<w:lvlOverride><w:startOverride>` ONLY when `item.restart == true`.
        if item.restart {
            let baseAbstract: Int
            if let explicitNum = item.numberingID, let mappedAbs = abstractNumByNumID[explicitNum] {
                baseAbstract = mappedAbs
            } else if activeKind == item.kind, let curAbs = activeAbstractID {
                baseAbstract = curAbs
            } else {
                baseAbstract = allocateAbstractDefinition(kind: item.kind)
            }
            let startVal = max(1, item.startAt ?? 1)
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
        if let explicitNum = item.numberingID, existingNumIDs.contains(explicitNum) {
            activeKind = item.kind
            activeNumID = explicitNum
            activeAbstractID = abstractNumByNumID[explicitNum]
            return explicitNum
        }

        // 3. Continue active sequence of the same list kind without emitting `<w:lvlOverride>`.
        if activeKind == item.kind, let currentNum = activeNumID {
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

    private mutating func ensureRoot() {
        if root == nil {
            root = SwiftOfficeCore.XMLElement("w:numbering", [("xmlns:w", WordNamespaces.w)])
        }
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
        if var updatedRoot = root {
            WordSchema.insertNumberingElements(abstractNums: [absEl], nums: [], into: &updatedRoot)
            root = updatedRoot
        }
        didMutate = true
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
        if var updatedRoot = root {
            WordSchema.insertNumberingElements(abstractNums: [], nums: [numEl], into: &updatedRoot)
            root = updatedRoot
        }
        existingNumIDs.insert(nid)
        abstractNumByNumID[nid] = abstractID
        didMutate = true
        return nid
    }

    func write(into package: inout OPCPackage, mainPath: String) throws(OfficeError) {
        guard didMutate, var outRoot = root else { return }
        let targetPath: String
        if let existingPath = path {
            targetPath = existingPath
        } else {
            targetPath = "/word/numbering.xml"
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
