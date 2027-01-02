import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

typealias CoreXMLElement = SwiftOfficeCore.XMLElement

/// What `OfficeDocument.sanitize(options:limits:)` removes. Start with `standard`, `strict` or `maximum`.
public struct SanitizeOptions: Sendable, Hashable, Codable {
    /// Title, author, dates and other document properties.
    public var removesMetadata: Bool
    /// Comments and notes. In Word documents, tracked changes are accepted as well.
    public var removesComments: Bool
    /// Notes of slides.
    public var removesSpeakerNotes: Bool
    /// Links that lead out of the document, such as web addresses.
    public var removesExternalLinks: Bool
    /// Hidden slides, worksheets, rows and columns, and hidden text in Word.
    public var removesHiddenContent: Bool
    /// Builds a new file from the content that SwiftOffice understands. Everything else is lost, including macros,
    /// embedded objects and digital signatures. Templates and macro files become plain documents.
    public var rebuildsFile: Bool
    /// Objects that SwiftOffice cannot edit, such as SmartArt and embedded objects.
    public var removesUnsupportedObjects: Bool
    /// Remove metadata from JPEG, PNG and SVG pictures. Missing end markers are repaired. Unreadable raster
    /// containers are replaced by a one-pixel blank of the same format, retaining their placement.
    public var removesImageMetadata: Bool

    public init(
        removesMetadata: Bool = true,
        removesComments: Bool = true,
        removesSpeakerNotes: Bool = true,
        removesExternalLinks: Bool = false,
        removesHiddenContent: Bool = false,
        rebuildsFile: Bool = false,
        removesUnsupportedObjects: Bool = false,
        removesImageMetadata: Bool = false
    ) {
        self.removesMetadata = removesMetadata
        self.removesComments = removesComments
        self.removesSpeakerNotes = removesSpeakerNotes
        self.removesExternalLinks = removesExternalLinks
        self.removesHiddenContent = removesHiddenContent
        self.rebuildsFile = rebuildsFile
        self.removesUnsupportedObjects = removesUnsupportedObjects
        self.removesImageMetadata = removesImageMetadata
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.removesMetadata = try container.decodeIfPresent(Bool.self, forKey: .removesMetadata) ?? true
        self.removesComments = try container.decodeIfPresent(Bool.self, forKey: .removesComments) ?? true
        self.removesSpeakerNotes = try container.decodeIfPresent(Bool.self, forKey: .removesSpeakerNotes) ?? true
        self.removesExternalLinks = try container.decodeIfPresent(Bool.self, forKey: .removesExternalLinks) ?? false
        self.removesHiddenContent = try container.decodeIfPresent(Bool.self, forKey: .removesHiddenContent) ?? false
        self.rebuildsFile = try container.decodeIfPresent(Bool.self, forKey: .rebuildsFile) ?? false
        removesImageMetadata = try container.decodeIfPresent(Bool.self, forKey: .removesImageMetadata) ?? false
        self.removesUnsupportedObjects = try container.decodeIfPresent(Bool.self, forKey: .removesUnsupportedObjects) ?? false
    }

    /// Removes metadata, comments and speaker notes. Links, hidden content and macros stay.
    public static let standard = SanitizeOptions()

    /// Like `standard`, and removes external links, hidden content and picture metadata. Macros stay.
    public static let strict = SanitizeOptions(
        removesMetadata: true,
        removesComments: true,
        removesSpeakerNotes: true,
        removesExternalLinks: true,
        removesHiddenContent: true,
        rebuildsFile: false,
        removesUnsupportedObjects: false,
        removesImageMetadata: true
    )

    /// Everything that these options can remove, with a rebuild of the file.
    public static let maximum = SanitizeOptions(
        removesMetadata: true,
        removesComments: true,
        removesSpeakerNotes: true,
        removesExternalLinks: true,
        removesHiddenContent: true,
        rebuildsFile: true,
        removesUnsupportedObjects: true,
        removesImageMetadata: true
    )
}

/// How much `OfficeDocument.sanitize(options:limits:)` removed.
public struct SanitizeReport: Sendable, Hashable, Codable {
    public var clearedMetadataFields: Int
    public var removedComments: Int
    public var removedSpeakerNotes: Int
    public var removedExternalLinks: Int
    public var removedHiddenItems: Int
    /// Objects and parts that SwiftOffice cannot edit.
    public var removedUnsupportedItems: Int
    /// Tracked changes in Word.
    public var removedRevisions: Int
    /// Number of pictures whose metadata was removed.
    public var removedImageMetadata = 0
    public var removedHiddenShapes = 0
    public var removedMaskedCells = 0
    public var scrubbedDerivedCaches = 0
    /// Whether the file was built anew.
    public var rebuiltFile: Bool

    private enum CodingKeys: String, CodingKey {
        case clearedMetadataFields
        case removedComments
        case removedSpeakerNotes
        case removedExternalLinks
        case removedHiddenItems
        case removedUnsupportedItems
        case removedRevisions
        case removedImageMetadata, removedHiddenShapes, removedMaskedCells, scrubbedDerivedCaches
        case rebuiltFile
    }

    init(
        clearedMetadataFields: Int = 0,
        removedComments: Int = 0,
        removedSpeakerNotes: Int = 0,
        removedExternalLinks: Int = 0,
        removedHiddenItems: Int = 0,
        removedUnsupportedItems: Int = 0,
        removedRevisions: Int = 0,
        rebuiltFile: Bool = false
    ) {
        self.clearedMetadataFields = clearedMetadataFields
        self.removedComments = removedComments
        self.removedSpeakerNotes = removedSpeakerNotes
        self.removedExternalLinks = removedExternalLinks
        self.removedHiddenItems = removedHiddenItems
        self.removedUnsupportedItems = removedUnsupportedItems
        self.removedRevisions = removedRevisions
        self.rebuiltFile = rebuiltFile
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.clearedMetadataFields = try container.decodeIfPresent(Int.self, forKey: .clearedMetadataFields) ?? 0
        self.removedComments = try container.decodeIfPresent(Int.self, forKey: .removedComments) ?? 0
        self.removedSpeakerNotes = try container.decodeIfPresent(Int.self, forKey: .removedSpeakerNotes) ?? 0
        self.removedExternalLinks = try container.decodeIfPresent(Int.self, forKey: .removedExternalLinks) ?? 0
        self.removedHiddenItems = try container.decodeIfPresent(Int.self, forKey: .removedHiddenItems) ?? 0
        self.removedUnsupportedItems = try container.decodeIfPresent(Int.self, forKey: .removedUnsupportedItems) ?? 0
        self.removedRevisions = try container.decodeIfPresent(Int.self, forKey: .removedRevisions) ?? 0
        removedImageMetadata = try container.decodeIfPresent(Int.self, forKey: .removedImageMetadata) ?? 0
        removedHiddenShapes = try container.decodeIfPresent(Int.self, forKey: .removedHiddenShapes) ?? 0
        removedMaskedCells = try container.decodeIfPresent(Int.self, forKey: .removedMaskedCells) ?? 0
        scrubbedDerivedCaches = try container.decodeIfPresent(Int.self, forKey: .scrubbedDerivedCaches) ?? 0
        self.rebuiltFile = try container.decodeIfPresent(
            Bool.self,
            forKey: .rebuiltFile
        ) ?? false
    }
}

extension OfficeDocument {
    /// Exports a PDF, checking the dimensions and decoded size of PNG pictures against the supplied limits.
    public func exportPDF(limits: SecurityLimits, options: PDFExportOptions = PDFExportOptions()) throws -> Data {
        try pages().pdfData(options) { try PNGCodec.checkLimits(in: $0.elements, limits: limits) }
    }

    /// Removes private or risky content. When a step fails, the call throws and the document stays as it was.
    ///
    /// Pass the limits with which you opened the document, if they were not the default. Throws `OfficeError`
    /// when a step fails.
    @discardableResult
    public mutating func sanitize(
        options: SanitizeOptions = .standard,
        limits: SecurityLimits = .standard
    ) throws -> SanitizeReport {
        try sanitize(options: options, limits: limits, depth: 0)
    }

    /// `depth` counts the documents that this one is embedded in.
    mutating func sanitize(options: SanitizeOptions, limits: SecurityLimits, depth: Int) throws -> SanitizeReport {
        let report: SanitizeReport
        switch self {
        case .word(var doc):
            report = try DocumentSanitizer.sanitizeWord(&doc, options: options, limits: limits, depth: depth)
            self = .word(doc)
        case .spreadsheet(var book):
            var removed = options.removesHiddenContent ? WorkbookRedactions(book) : WorkbookRedactions()
            report = try DocumentSanitizer.sanitizeWorkbook(&book, options: options, limits: limits, depth: depth, redactions: &removed)
            self = .spreadsheet(book)
        case .presentation(var pres):
            report = try DocumentSanitizer.sanitizePresentation(&pres, options: options, limits: limits, depth: depth)
            self = .presentation(pres)
        }
        return report
    }

    /// A cleaned copy and the report. See `sanitize(options:limits:)`.
    public func sanitized(
        options: SanitizeOptions = .standard,
        limits: SecurityLimits = .standard
    ) throws -> (document: OfficeDocument, report: SanitizeReport) {
        var copy = self
        let report = try copy.sanitize(options: options, limits: limits)
        return (copy, report)
    }
}

// MARK: - External and Unsafe Links

enum UnsafeLinkDetector {
    /// Beside the unsafe ones of `LinkSafety`, and all that are followed by `//`.
    private static let externalSchemes: Set<String> = [
        "http", "https", "ftp", "ftps", "dav", "davs", "mailto", "tel", "ldap", "ldaps", "about", "ws", "wss", "sftp", "ssh",
        "gopher", "news", "nntp", "onenote", "outlook", "teams", "ppaction"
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
        "IMPORT", "INCLUDE", "DATABASE", "DATA", "RD", "AUTOTEXT", "AUTOTEXTLIST", "GLOSSARY",
        "MACROBUTTON", "PRINT"
    ]

    static func isUnsafeActionURI(_ rawAction: String) -> Bool {
        let cleaned = LinkSafety.withoutSpaces(rawAction).lowercased()
        guard !cleaned.isEmpty else { return false }
        if cleaned.hasPrefix("ppaction://") {
            return !safeSlideJumpActions.contains(cleaned)
        }
        return true
    }

    static func isUnsafeOrExternal(_ rawTarget: String) -> Bool {
        let cleaned = LinkSafety.withoutSpaces(rawTarget)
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
        let cleaned = LinkSafety.withoutSpaces(rawTarget)
        guard !cleaned.isEmpty, !cleaned.hasPrefix("#") else { return false }
        if LinkSafety.isUnsafe(cleaned) || cleaned.contains("://") { return true }
        return LinkSafety.scheme(of: cleaned).map(externalSchemes.contains) ?? false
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
