import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftDOCX
import SwiftXLSX
import SwiftPPTX

/// Open, inspect, edit, recalculate, validate, and render OOXML documents (DOCX, XLSX, PPTX)
/// without relying on a filename extension or an installed Office suite.
public enum OfficeDocument: OfficeDocumentModel, Sendable {
    case word(WordDocument)
    case spreadsheet(Workbook)
    case presentation(Presentation)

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
            self = .spreadsheet(try Workbook(package: package, limits: limits))
        case .pptx:
            self = .presentation(try Presentation(package: package, limits: limits))
        }
    }

    public var format: OfficeFormat {
        switch self {
        case .word: .docx
        case .spreadsheet: .xlsx
        case .presentation: .pptx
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

    /// Replaces a dictionary of placeholder tokens across the document and returns the total match count.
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
    public mutating func recalculate() {
        if case .spreadsheet(var book) = self {
            book.recalculate()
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
