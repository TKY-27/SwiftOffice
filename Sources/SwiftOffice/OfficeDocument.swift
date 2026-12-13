import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftDOCX
import SwiftXLSX
import SwiftPPTX

/// Structural overview of an `OfficeDocument`.
public struct DocumentSummary: Sendable, Hashable, Codable {
    public var format: OfficeFormat
    public var variant: OfficePackageVariant
    public var title: String?
    public var author: String?
    public var unitCount: Int
    public var tableCount: Int
    public var formulaCount: Int

    public init(
        format: OfficeFormat,
        variant: OfficePackageVariant,
        title: String? = nil,
        author: String? = nil,
        unitCount: Int,
        tableCount: Int = 0,
        formulaCount: Int = 0
    ) {
        self.format = format
        self.variant = variant
        self.title = title
        self.author = author
        self.unitCount = unitCount
        self.tableCount = tableCount
        self.formulaCount = formulaCount
    }
}

/// Location and snippet for a text match inside an `OfficeDocument`.
public struct DocumentTextMatch: Sendable, Hashable, Codable {
    public var location: String
    public var snippet: String

    public init(location: String, snippet: String) {
        self.location = location
        self.snippet = snippet
    }
}

/// Open, inspect, edit, recalculate, validate, and render OOXML documents (DOCX, XLSX, PPTX)
/// without relying on a filename extension or an installed Office suite.
public enum OfficeDocument: OfficeDocumentModel, Sendable, Hashable, Codable, CustomStringConvertible {
    case word(WordDocument)
    case spreadsheet(Workbook)
    case presentation(Presentation)

    public init(_ document: WordDocument) {
        self = .word(document)
    }

    public init(_ workbook: Workbook) {
        self = .spreadsheet(workbook)
    }

    public init(_ presentation: Presentation) {
        self = .presentation(presentation)
    }

    public init(
        contentsOf url: URL,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws {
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
    ) throws {
        let package = try OPCPackage(data: data, limits: limits)
        switch try package.officeFormat(allowMacroAndTemplateVariants: allowMacroAndTemplateVariants) {
        case .docx:
            self = .word(try WordDocument(
                package: package,
                original: data,
                limits: limits,
                allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
            ))
        case .xlsx:
            self = .spreadsheet(try Workbook(
                package: package,
                limits: limits,
                allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
            ))
        case .pptx:
            self = .presentation(try Presentation(
                package: package,
                limits: limits,
                allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
            ))
        }
    }

    private enum CodingKeys: String, CodingKey {
        case format
        case document
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fmt = try container.decode(OfficeFormat.self, forKey: .format)
        switch fmt {
        case .docx:
            self = .word(try container.decode(WordDocument.self, forKey: .document))
        case .xlsx:
            self = .spreadsheet(try container.decode(Workbook.self, forKey: .document))
        case .pptx:
            self = .presentation(try container.decode(Presentation.self, forKey: .document))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        switch self {
        case .word(let doc):
            try container.encode(doc, forKey: .document)
        case .spreadsheet(let book):
            try container.encode(book, forKey: .document)
        case .presentation(let deck):
            try container.encode(deck, forKey: .document)
        }
    }

    public var format: OfficeFormat {
        switch self {
        case .word: .docx
        case .spreadsheet: .xlsx
        case .presentation: .pptx
        }
    }

    public var variant: OfficePackageVariant {
        switch self {
        case .word(let doc): doc.variant
        case .spreadsheet(let book): book.variant
        case .presentation(let deck): deck.variant
        }
    }

    public var description: String {
        switch self {
        case .word(let doc): "OfficeDocument.word(\(doc.description))"
        case .spreadsheet(let book): "OfficeDocument.spreadsheet(\(book.description))"
        case .presentation(let deck): "OfficeDocument.presentation(\(deck.description))"
        }
    }

    /// Unified Core, Extended, and Custom document properties (`docProps/core.xml`, `app.xml`, `custom.xml`).
    public var properties: DocumentProperties {
        get {
            switch self {
            case .word(let doc): doc.properties
            case .spreadsheet(let book): book.properties
            case .presentation(let deck): deck.properties
            }
        }
        set {
            switch self {
            case .word(var doc):
                doc.properties = newValue
                self = .word(doc)
            case .spreadsheet(var book):
                book.properties = newValue
                self = .spreadsheet(book)
            case .presentation(var deck):
                deck.properties = newValue
                self = .presentation(deck)
            }
        }
    }

    /// Replaces every occurrence of `target` with `replacement` across the document and returns the match count.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        switch self {
        case .word(var doc):
            let count = doc.replaceText(target, with: replacement)
            self = .word(doc)
            return count
        case .spreadsheet(var book):
            let count = book.replaceText(target, with: replacement)
            self = .spreadsheet(book)
            return count
        case .presentation(var deck):
            let count = deck.replaceText(target, with: replacement)
            self = .presentation(deck)
            return count
        }
    }

    /// Replaces a dictionary of placeholder tokens simultaneously across the document and returns the total match count.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        switch self {
        case .word(var doc):
            let count = doc.replaceText(replacements)
            self = .word(doc)
            return count
        case .spreadsheet(var book):
            let count = book.replaceText(replacements)
            self = .spreadsheet(book)
            return count
        case .presentation(var deck):
            let count = deck.replaceText(replacements)
            self = .presentation(deck)
            return count
        }
    }

    /// Evaluates formulas and dynamic arrays when the document is a spreadsheet.
    public mutating func recalculate(options: FormulaEvaluationOptions = .init()) {
        if case .spreadsheet(var book) = self {
            book.recalculate(options: options)
            self = .spreadsheet(book)
        }
    }

    /// Runs structural, security, formula, link, and accessibility diagnostics on the document.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        switch self {
        case .word(let doc): doc.validate(limits: limits)
        case .spreadsheet(let book): book.validate(limits: limits)
        case .presentation(let deck): deck.validate(limits: limits)
        }
    }

    /// Extracts UTF-8 plain text directly as a `String`.
    public func plainText(includeNotes: Bool = false) -> String {
        switch self {
        case .word(let doc):
            var opts = WordTextOptions()
            opts.includeFootnotesAndEndnotes = includeNotes
            opts.includeComments = includeNotes
            return doc.extractPlainText(options: opts)
        case .spreadsheet(let book):
            return book.extractPlainText()
        case .presentation(let deck):
            return deck.extractPlainText(includeNotes: includeNotes)
        }
    }

    /// Extracts GitHub-flavored Markdown directly as a `String`.
    public func markdown(includeNotes: Bool = false) -> String {
        switch self {
        case .word(let doc): doc.extractMarkdown()
        case .spreadsheet(let book): book.extractMarkdown()
        case .presentation(let deck): deck.extractMarkdown(includeNotes: includeNotes)
        }
    }

    /// Renders HTML5 or inline-SVG HTML directly as a `String`.
    public func html() throws -> String {
        switch self {
        case .word(let doc): doc.html()
        case .spreadsheet(let book): book.html()
        case .presentation(let deck): String(decoding: try deck.export(.html), as: UTF8.self)
        }
    }

    /// Produces a structural summary of the document.
    public func summary() -> DocumentSummary {
        switch self {
        case .word(let doc):
            return DocumentSummary(
                format: .docx,
                variant: doc.variant,
                title: doc.properties.title,
                author: doc.properties.author,
                unitCount: 1 + doc.additionalSections.count,
                tableCount: doc.tables.count,
                formulaCount: 0
            )
        case .spreadsheet(let book):
            let formulas = book.sheets.reduce(0) { acc, sheet in
                acc + sheet.cells.values.reduce(0) { $0 + ($1.formula == nil ? 0 : 1) }
            }
            let tables = book.sheets.reduce(0) { $0 + $1.tables.count }
            return DocumentSummary(
                format: .xlsx,
                variant: book.variant,
                title: book.properties.title,
                author: book.properties.author,
                unitCount: book.sheets.count,
                tableCount: tables,
                formulaCount: formulas
            )
        case .presentation(let deck):
            let tables = deck.slides.reduce(0) { acc, slide in
                acc + slide.elements.reduce(0) { count, el in
                    if case .table = el { return count + 1 }
                    return count
                }
            }
            return DocumentSummary(
                format: .pptx,
                variant: deck.variant,
                title: deck.properties.title,
                author: deck.properties.author,
                unitCount: deck.slides.count,
                tableCount: tables,
                formulaCount: 0
            )
        }
    }

    /// Searches document text content and returns matching locations and snippets.
    public func search(_ query: String, caseSensitive: Bool = false) -> [DocumentTextMatch] {
        guard !query.isEmpty else { return [] }
        let compareOpts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var matches: [DocumentTextMatch] = []
        switch self {
        case .word(let doc):
            for (idx, p) in doc.paragraphs.enumerated() {
                let text = p.plainText
                if text.range(of: query, options: compareOpts) != nil {
                    matches.append(DocumentTextMatch(location: "paragraph \(idx + 1)", snippet: text))
                }
            }
        case .spreadsheet(let book):
            for sheet in book.sheets {
                for addr in sheet.cells.keys.sorted(by: {
                    ($0.row, $0.column) < ($1.row, $1.column)
                }) {
                    let rendered = sheet.displayText(at: addr, epoch1904: book.uses1904DateSystem)
                    if rendered.range(of: query, options: compareOpts) != nil {
                        matches.append(DocumentTextMatch(location: "\(sheet.name)!\(addr)", snippet: rendered))
                    }
                }
            }
        case .presentation(let deck):
            for (idx, slide) in deck.slides.enumerated() {
                let text = Presentation(slides: [slide]).extractPlainText(includeNotes: true)
                if text.range(of: query, options: compareOpts) != nil {
                    matches.append(DocumentTextMatch(location: "slide \(idx + 1)", snippet: text))
                }
            }
        }
        return matches
    }

    /// Serialize to the original Office format.
    public func data() throws -> Data {
        switch self {
        case .word(let doc): try doc.data()
        case .spreadsheet(let book): try book.data()
        case .presentation(let deck): try deck.data()
        }
    }

    public func write(to url: URL) throws {
        guard url.isFileURL else { throw OfficeError.ioError("A local file URL is required") }
        switch self {
        case .word(let doc): try doc.write(to: url)
        case .spreadsheet(let book): try book.write(to: url)
        case .presentation(let deck): try deck.write(to: url)
        }
    }

    private var model: any OfficeDocumentModel {
        switch self {
        case .word(let doc): doc
        case .spreadsheet(let book): book
        case .presentation(let deck): deck
        }
    }

    public func pages() throws -> OfficePages { try model.pages() }
    public func export(_ format: OfficeExportFormat) throws -> Data { try model.export(format) }
}
