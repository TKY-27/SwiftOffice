import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

typealias CoreXMLElement = SwiftOfficeCore.XMLElement

/// Visibility state of a worksheet tab, including legacy BIFF8 / OOXML `veryHidden`.
public enum WorksheetVisibility: String, Sendable, Hashable, Codable, CaseIterable {
    case visible
    case hidden
    case veryHidden
}

extension Worksheet {
    /// Tab visibility state (`visible`, `hidden`, or `veryHidden`), backed directly by value-type `Worksheet` storage.
    public var visibility: WorksheetVisibility {
        get {
            switch rawVisibilityState {
            case "veryHidden": return .veryHidden
            case "hidden": return .hidden
            default: return isHidden ? .hidden : .visible
            }
        }
        set {
            switch newValue {
            case .visible: rawVisibilityState = nil
            case .hidden: rawVisibilityState = "hidden"
            case .veryHidden: rawVisibilityState = "veryHidden"
            }
        }
    }
}

/// Configuration profile for document sanitization and Content Disarm & Reconstruction (CDR).
public struct SanitizeOptions: Sendable, Hashable, Codable {
    public var stripMetadata: Bool
    public var stripComments: Bool
    public var stripSpeakerNotes: Bool
    public var stripExternalLinks: Bool
    public var stripHiddenContent: Bool
    /// Reconstructs the output package 100% from the validated semantic model, discarding all
    /// preserved source archives, unmodeled OPC parts, macros, ActiveX/OLE, RSIDs, and signatures,
    /// and converting macro/template variants (`.docm`/`.xlsm`/`.pptm`) to standard OOXML.
    public var cleanRoomRebuild: Bool
    /// CDR hidden-content disarmament flag (`true` on `.government`, `false` on `.standard`/`.strict`).
    public var removeHiddenContent: Bool
    /// Strips unmodeled preserved XML subtrees (`.preserved`) across Word and PowerPoint models.
    public var stripUnmodeledParts: Bool

    private enum CodingKeys: String, CodingKey {
        case stripMetadata
        case stripComments
        case stripSpeakerNotes
        case stripExternalLinks
        case stripHiddenContent
        case cleanRoomRebuild
        case removeHiddenContent
        case stripUnmodeledParts
    }

    public init(
        stripMetadata: Bool = true,
        stripComments: Bool = true,
        stripSpeakerNotes: Bool = true,
        stripExternalLinks: Bool = false,
        stripHiddenContent: Bool = false,
        cleanRoomRebuild: Bool = false,
        removeHiddenContent: Bool = false,
        stripUnmodeledParts: Bool = false
    ) {
        self.stripMetadata = stripMetadata
        self.stripComments = stripComments
        self.stripSpeakerNotes = stripSpeakerNotes
        self.stripExternalLinks = stripExternalLinks
        self.stripHiddenContent = stripHiddenContent
        self.cleanRoomRebuild = cleanRoomRebuild
        self.removeHiddenContent = removeHiddenContent
        self.stripUnmodeledParts = stripUnmodeledParts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.stripMetadata = try container.decodeIfPresent(Bool.self, forKey: .stripMetadata) ?? true
        self.stripComments = try container.decodeIfPresent(Bool.self, forKey: .stripComments) ?? true
        self.stripSpeakerNotes = try container.decodeIfPresent(Bool.self, forKey: .stripSpeakerNotes) ?? true
        self.stripExternalLinks = try container.decodeIfPresent(Bool.self, forKey: .stripExternalLinks) ?? false
        self.stripHiddenContent = try container.decodeIfPresent(Bool.self, forKey: .stripHiddenContent) ?? false
        self.cleanRoomRebuild = try container.decodeIfPresent(Bool.self, forKey: .cleanRoomRebuild) ?? false
        self.removeHiddenContent = try container.decodeIfPresent(Bool.self, forKey: .removeHiddenContent) ?? false
        self.stripUnmodeledParts = try container.decodeIfPresent(Bool.self, forKey: .stripUnmodeledParts) ?? false
    }

    public static let standard = SanitizeOptions()

    public static let strict = SanitizeOptions(
        stripMetadata: true,
        stripComments: true,
        stripSpeakerNotes: true,
        stripExternalLinks: true,
        stripHiddenContent: true,
        cleanRoomRebuild: false,
        removeHiddenContent: false,
        stripUnmodeledParts: false
    )

    public static let government = SanitizeOptions(
        stripMetadata: true,
        stripComments: true,
        stripSpeakerNotes: true,
        stripExternalLinks: true,
        stripHiddenContent: true,
        cleanRoomRebuild: true,
        removeHiddenContent: true,
        stripUnmodeledParts: true
    )
}

/// Audit summary returned by `OfficeDocument.sanitize(options:)`.
public struct SanitizeReport: Sendable, Hashable, Codable {
    public var clearedMetadataFields: Int
    public var removedComments: Int
    public var removedSpeakerNotes: Int
    public var removedExternalLinks: Int
    public var removedHiddenItems: Int
    public var removedUnmodeledItems: Int
    public var removedRevisions: Int
    public var performedCleanRoomRebuild: Bool

    private enum CodingKeys: String, CodingKey {
        case clearedMetadataFields
        case removedComments
        case removedSpeakerNotes
        case removedExternalLinks
        case removedHiddenItems
        case removedUnmodeledItems
        case removedRevisions
        case performedCleanRoomRebuild
    }

    public init(
        clearedMetadataFields: Int = 0,
        removedComments: Int = 0,
        removedSpeakerNotes: Int = 0,
        removedExternalLinks: Int = 0,
        removedHiddenItems: Int = 0,
        removedUnmodeledItems: Int = 0,
        removedRevisions: Int = 0,
        performedCleanRoomRebuild: Bool = false
    ) {
        self.clearedMetadataFields = clearedMetadataFields
        self.removedComments = removedComments
        self.removedSpeakerNotes = removedSpeakerNotes
        self.removedExternalLinks = removedExternalLinks
        self.removedHiddenItems = removedHiddenItems
        self.removedUnmodeledItems = removedUnmodeledItems
        self.removedRevisions = removedRevisions
        self.performedCleanRoomRebuild = performedCleanRoomRebuild
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.clearedMetadataFields = try container.decodeIfPresent(Int.self, forKey: .clearedMetadataFields) ?? 0
        self.removedComments = try container.decodeIfPresent(Int.self, forKey: .removedComments) ?? 0
        self.removedSpeakerNotes = try container.decodeIfPresent(Int.self, forKey: .removedSpeakerNotes) ?? 0
        self.removedExternalLinks = try container.decodeIfPresent(Int.self, forKey: .removedExternalLinks) ?? 0
        self.removedHiddenItems = try container.decodeIfPresent(Int.self, forKey: .removedHiddenItems) ?? 0
        self.removedUnmodeledItems = try container.decodeIfPresent(Int.self, forKey: .removedUnmodeledItems) ?? 0
        self.removedRevisions = try container.decodeIfPresent(Int.self, forKey: .removedRevisions) ?? 0
        self.performedCleanRoomRebuild = try container.decodeIfPresent(
            Bool.self,
            forKey: .performedCleanRoomRebuild
        ) ?? false
    }
}

extension OfficeDocument {
    @discardableResult
    public mutating func sanitize(options: SanitizeOptions = .standard) -> SanitizeReport {
        switch self {
        case .word(var doc):
            let report = DocumentSanitizer.sanitizeWord(&doc, options: options)
            self = .word(doc)
            return report
        case .spreadsheet(var workbook):
            let report = DocumentSanitizer.sanitizeWorkbook(&workbook, options: options)
            self = .spreadsheet(workbook)
            return report
        case .presentation(var presentation):
            let report = DocumentSanitizer.sanitizePresentation(&presentation, options: options)
            self = .presentation(presentation)
            return report
        }
    }

    public func sanitized(
        options: SanitizeOptions = .standard
    ) -> (document: OfficeDocument, report: SanitizeReport) {
        var copy = self
        let report = copy.sanitize(options: options)
        return (copy, report)
    }
}

// MARK: - Hardened External & Unsafe Protocol / UNC Link Classifier

enum UnsafeLinkDetector {
    private static let blockedSchemes: Set<String> = [
        "http", "https", "ftp", "ftps", "file", "smb", "cifs", "dav", "davs",
        "javascript", "vbscript", "data", "mailto", "tel", "mhtml", "ms-msdt",
        "ms-officecmd", "ms-word", "ms-excel", "ms-powerpoint", "search-ms",
        "ldap", "ldaps", "jar", "mk", "its", "ms-its", "res", "hcp", "shell",
        "about", "ws", "wss", "sftp", "ssh", "gopher", "news", "nntp",
        "onenote", "outlook", "teams", "ppaction"
    ]

    private static let safeSlideJumpActions: Set<String> = [
        "ppaction://hlinkshowjump?jump=nextslide",
        "ppaction://hlinkshowjump?jump=previousslide",
        "ppaction://hlinkshowjump?jump=firstslide",
        "ppaction://hlinkshowjump?jump=lastslide",
        "ppaction://hlinkshowjump?jump=endshow",
        "ppaction://hlinkshowjump?jump=lastslideviewed"
    ]

    private static let unconditionalUnsafeFieldVerbs: Set<String> = [
        "DDE", "DDEAUTO", "INCLUDEPICTURE", "INCLUDETEXT", "LINK",
        "IMPORT", "DATABASE", "RD", "AUTOTEXT", "AUTOTEXTLIST", "GLOSSARY"
    ]

    private static func stripControlsAndWhitespace(_ rawTarget: String) -> String {
        let scalars = rawTarget.unicodeScalars.filter { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func isUnsafeActionURI(_ rawAction: String) -> Bool {
        let cleaned = stripControlsAndWhitespace(rawAction).lowercased()
        guard !cleaned.isEmpty else { return false }
        if cleaned.hasPrefix("ppaction://") {
            return !safeSlideJumpActions.contains(cleaned)
        }
        return true
    }

    static func isUnsafeOrExternal(_ rawTarget: String) -> Bool {
        let cleaned = stripControlsAndWhitespace(rawTarget)
        guard !cleaned.isEmpty else { return false }
        if cleaned.hasPrefix("#") {
            return false
        }
        if cleaned.lowercased().hasPrefix("ppaction://") {
            return isUnsafeActionURI(cleaned)
        }
        return true
    }

    static func isUnsafeFormulaLiteral(_ rawTarget: String) -> Bool {
        let cleaned = stripControlsAndWhitespace(rawTarget)
        guard !cleaned.isEmpty, !cleaned.hasPrefix("#") else { return false }
        if cleaned.hasPrefix("\\\\") || cleaned.hasPrefix("//") || cleaned.hasPrefix("\\/") || cleaned.hasPrefix("/\\") {
            return true
        }
        let utf8 = Array(cleaned.utf8)
        if utf8.count >= 3,
           (utf8[0] >= 0x41 && utf8[0] <= 0x5A) || (utf8[0] >= 0x61 && utf8[0] <= 0x7A),
           utf8[1] == 0x3A,
           utf8[2] == 0x5C || utf8[2] == 0x2F {
            return true
        }
        if cleaned.contains("://") {
            return true
        }
        if let colonIndex = cleaned.firstIndex(of: ":") {
            let prefix = cleaned[..<colonIndex].lowercased()
            if !prefix.isEmpty,
               prefix.unicodeScalars.allSatisfy({
                   ($0.value >= 0x61 && $0.value <= 0x7A)
                       || ($0.value >= 0x30 && $0.value <= 0x39)
                       || $0 == "+" || $0 == "-" || $0 == "."
               }) {
                if blockedSchemes.contains(prefix) || prefix.hasPrefix("ms-") {
                    return true
                }
            }
        }
        return false
    }

    static func wordFieldIsUnsafe(_ instruction: String) -> Bool {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let chars = Array(trimmed)
        var verbEnd = 0
        while verbEnd < chars.count && (chars[verbEnd].isLetter || chars[verbEnd].isNumber || chars[verbEnd] == ".") {
            verbEnd += 1
        }
        guard verbEnd > 0 else { return false }
        if verbEnd < chars.count {
            let delim = chars[verbEnd]
            guard delim.isWhitespace || delim == "\"" || delim == "'" || delim == "\\" else {
                return false
            }
        }
        let verb = String(chars[0 ..< verbEnd]).uppercased()
        if unconditionalUnsafeFieldVerbs.contains(verb) {
            return true
        }
        guard verb == "HYPERLINK" else { return false }
        let rest = String(chars[verbEnd...])
        return hyperlinkFieldHasExternalTarget(rest)
    }

    private static func hyperlinkFieldHasExternalTarget(_ argsText: String) -> Bool {
        let tokens = tokenizeField(argsText)
        var idx = 0
        while idx < tokens.count {
            let tok = tokens[idx]
            let lower = tok.lowercased()
            if lower == "\\l" || lower == "\\o" || lower == "\\t" || lower == "\\*" {
                idx += 2
                continue
            }
            if (lower.hasPrefix("\\l") || lower.hasPrefix("\\o") || lower.hasPrefix("\\t")) && !lower.hasPrefix("\\\\") {
                idx += 1
                continue
            }
            if lower.hasPrefix("\\") && !lower.hasPrefix("\\\\") {
                idx += 1
                continue
            }
            if isUnsafeOrExternal(tok) {
                return true
            }
            idx += 1
        }
        return false
    }

    private static func tokenizeField(_ trimmed: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoteChar: Character?
        for ch in trimmed {
            if let activeQuote = quoteChar {
                if ch == activeQuote {
                    quoteChar = nil
                    if !current.isEmpty {
                        tokens.append(current)
                        current = ""
                    }
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                quoteChar = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if ch == "\\" && !current.isEmpty && current != "\\" {
                tokens.append(current)
                current = "\\"
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}

// MARK: - WordprocessingML `<w:vanish/>` & `<w:webHidden/>` XML Stripper

enum WordXMLVanishStripper {
    struct ResolvedVanishStyles {
        var baseParagraphHidden: Bool = false
        var styleStates: [String: Bool] = [:]
        var stylesModified: Bool = false
    }

    private struct RawStyleRecord {
        var basedOn: String?
        var explicitVanish: Bool?
        var isDefaultParagraph: Bool
    }

    private static let vanishMarker = Data("vanish".utf8)
    private static let webHiddenMarker = Data("webHidden".utf8)

    static func stripVanishedRunsIfPresent(_ doc: inout WordDocument) -> Int {
        guard let rawData = try? doc.data(),
              var package = try? OPCPackage(data: rawData) else {
            return 0
        }

        let targetPaths = package.partPaths.filter { path in
            let lower = path.lowercased()
            return lower.hasPrefix("/word/") && lower.hasSuffix(".xml") && lower != "/word/styles.xml"
        }
        let hasAnyVanishMarker = (package.partData("/word/styles.xml").map {
            $0.range(of: vanishMarker) != nil || $0.range(of: webHiddenMarker) != nil
        } ?? false) || targetPaths.contains { path in
            guard let bytes = package.partData(path) else { return false }
            return bytes.range(of: vanishMarker) != nil || bytes.range(of: webHiddenMarker) != nil
        }
        guard hasAnyVanishMarker else { return 0 }

        let resolved = resolveAndScrubStyles(in: &package)
        var totalRemoved = 0

        for path in targetPaths {
            guard var xmlDoc = try? package.xmlPart(path) else { continue }
            let removed = stripVanishedNodes(
                in: &xmlDoc.root,
                styles: resolved,
                paragraphDefaultHidden: resolved.baseParagraphHidden
            )
            if removed > 0 || resolved.baseParagraphHidden {
                totalRemoved += removed
                let contentType = package.overrideContentTypes[OPCPackage.normalizePartPath(path)]
                try? package.setXMLPart(path, contentType: contentType, document: xmlDoc)
            }
        }

        guard totalRemoved > 0 || resolved.stylesModified,
              let repacked = try? package.serialize(),
              let reparsed = try? WordDocument(data: repacked, allowMacroAndTemplateVariants: true) else {
            return 0
        }
        doc = reparsed
        return totalRemoved
    }

    private static func resolveAndScrubStyles(in package: inout OPCPackage) -> ResolvedVanishStyles {
        guard var stylesDoc = try? package.xmlPart("/word/styles.xml") else {
            return ResolvedVanishStyles()
        }
        var docDefaultHidden = false
        var modified = scrubDocDefaults(in: &stylesDoc.root, docDefaultHidden: &docDefaultHidden)
        var rawStyles: [String: RawStyleRecord] = [:]
        var defaultParaID: String?

        for idx in stylesDoc.root.children.indices {
            guard case .element(var styleEl) = stylesDoc.root.children[idx],
                  styleEl.localName == "style",
                  let styleID = styleEl.attribute(localName: "styleId") else { continue }
            let styleType = styleEl.attribute(localName: "type")?.lowercased()
            let defAttr = styleEl.attribute(localName: "default")?.lowercased() ?? ""
            let isDefPara = (styleType == "paragraph") && ["1", "true", "on"].contains(defAttr)
            if isDefPara { defaultParaID = styleID }
            let basedOn = styleEl.firstChild(localName: "basedOn")?.attribute(localName: "val")
            var explicit: Bool?
            if var rPr = styleEl.firstChild(localName: "rPr") {
                explicit = explicitVanishState(rPr)
                if explicit != nil {
                    removeVanishTags(from: &rPr)
                    replaceFirstChild(in: &styleEl, localName: "rPr", with: rPr)
                    stylesDoc.root.children[idx] = .element(styleEl)
                    modified = true
                }
            }
            rawStyles[styleID] = RawStyleRecord(
                basedOn: basedOn,
                explicitVanish: explicit,
                isDefaultParagraph: isDefPara
            )
        }

        var resolvedStates: [String: Bool] = [:]
        for styleID in rawStyles.keys {
            if let state = resolveTransitiveState(for: styleID, in: rawStyles) {
                resolvedStates[styleID] = state
            }
        }
        if modified {
            let ct = package.overrideContentTypes["/word/styles.xml"]
                ?? "application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"
            try? package.setXMLPart("/word/styles.xml", contentType: ct, document: stylesDoc)
        }
        let basePara = defaultParaID.flatMap { resolvedStates[$0] } ?? docDefaultHidden
        return ResolvedVanishStyles(
            baseParagraphHidden: basePara,
            styleStates: resolvedStates,
            stylesModified: modified
        )
    }

    private static func scrubDocDefaults(
        in stylesRoot: inout CoreXMLElement,
        docDefaultHidden: inout Bool
    ) -> Bool {
        guard var docDefs = stylesRoot.firstChild(localName: "docDefaults"),
              var rPrDef = docDefs.firstChild(localName: "rPrDefault"),
              var rPr = rPrDef.firstChild(localName: "rPr"),
              let explicit = explicitVanishState(rPr) else {
            return false
        }
        docDefaultHidden = explicit
        removeVanishTags(from: &rPr)
        replaceFirstChild(in: &rPrDef, localName: "rPr", with: rPr)
        replaceFirstChild(in: &docDefs, localName: "rPrDefault", with: rPrDef)
        replaceFirstChild(in: &stylesRoot, localName: "docDefaults", with: docDefs)
        return true
    }

    private static func resolveTransitiveState(
        for startID: String,
        in rawStyles: [String: RawStyleRecord]
    ) -> Bool? {
        var visited = Set<String>()
        var currentID: String? = startID
        while let id = currentID, visited.count < 64, visited.insert(id).inserted {
            guard let record = rawStyles[id] else { return nil }
            if let explicit = record.explicitVanish {
                return explicit
            }
            currentID = record.basedOn
        }
        return nil
    }

    static func stripVanishedNodes(
        in element: inout CoreXMLElement,
        styles: ResolvedVanishStyles,
        paragraphDefaultHidden: Bool = false
    ) -> Int {
        var currentParaHidden = paragraphDefaultHidden
        if element.localName == "p", var pPr = element.firstChild(localName: "pPr") {
            if let pStyle = pPr.firstChild(localName: "pStyle")?.attribute(localName: "val"),
               let styleState = styles.styleStates[pStyle] {
                currentParaHidden = styleState
            }
            if var pRPr = pPr.firstChild(localName: "rPr"), let explicit = explicitVanishState(pRPr) {
                currentParaHidden = explicit
                removeVanishTags(from: &pRPr)
                replaceFirstChild(in: &pPr, localName: "rPr", with: pRPr)
                replaceFirstChild(in: &element, localName: "pPr", with: pPr)
            }
        }

        var removed = 0
        var keptChildren: [SwiftOfficeCore.XMLChild] = []
        keptChildren.reserveCapacity(element.children.count)

        for node in element.children {
            guard case .element(var child) = node else {
                keptChildren.append(node)
                continue
            }
            if child.localName == "r" {
                if isRunHidden(&child, styles: styles, paragraphDefaultHidden: currentParaHidden) {
                    removed += 1
                    continue
                }
                keptChildren.append(.element(child))
                continue
            }
            removed += stripVanishedNodes(
                in: &child,
                styles: styles,
                paragraphDefaultHidden: currentParaHidden
            )
            keptChildren.append(.element(child))
        }
        element.children = keptChildren
        return removed
    }

    private static func isRunHidden(
        _ runElement: inout CoreXMLElement,
        styles: ResolvedVanishStyles,
        paragraphDefaultHidden: Bool
    ) -> Bool {
        guard var rPr = runElement.firstChild(localName: "rPr") else {
            return paragraphDefaultHidden
        }
        if let explicit = explicitVanishState(rPr) {
            if !explicit {
                removeVanishTags(from: &rPr)
                replaceFirstChild(in: &runElement, localName: "rPr", with: rPr)
            }
            return explicit
        }
        if let rStyle = rPr.firstChild(localName: "rStyle")?.attribute(localName: "val"),
           let styleState = styles.styleStates[rStyle] {
            return styleState
        }
        return paragraphDefaultHidden
    }

    private static func explicitVanishState(_ rPr: CoreXMLElement) -> Bool? {
        var sawExplicitFalse = false
        for tag in ["vanish", "webHidden"] {
            if let el = rPr.firstChild(localName: tag) {
                guard let val = el.attribute(localName: "val")?.lowercased() else {
                    return true
                }
                if !["0", "false", "off"].contains(val) {
                    return true
                }
                sawExplicitFalse = true
            }
        }
        return sawExplicitFalse ? false : nil
    }

    private static func removeVanishTags(from rPr: inout CoreXMLElement) {
        rPr.children.removeAll { node in
            guard case .element(let el) = node else { return false }
            return el.localName == "vanish" || el.localName == "webHidden"
        }
    }

    private static func replaceFirstChild(
        in parent: inout CoreXMLElement,
        localName: String,
        with replacement: CoreXMLElement
    ) {
        for idx in parent.children.indices {
            if case .element(let child) = parent.children[idx], child.localName == localName {
                parent.children[idx] = .element(replacement)
                return
            }
        }
    }
}
