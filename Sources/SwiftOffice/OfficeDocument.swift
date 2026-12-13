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
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws {
        let raw = try limits.readLocalFile(url)
        let ext = url.pathExtension.lowercased()
        if (ext == "csv" || ext == "tsv") && !CFBContainer.hasCFBSignature(raw) && !raw.starts(with: [0x50, 0x4B]) {
            guard let text = String(data: raw, encoding: .utf8) else {
                throw OfficeError.invalidArchive("CSV/TSV input is not valid UTF-8")
            }
            let sheetName = url.deletingPathExtension().lastPathComponent
            let cleanName = sheetName.isEmpty ? "Sheet1" : String(sheetName.prefix(31))
            let ws = ext == "tsv" ? try Worksheet(tsv: text, name: cleanName) : try Worksheet(csv: text, name: cleanName)
            self = .spreadsheet(Workbook(sheets: [ws]))
            return
        }
        try self.init(
            data: raw,
            password: password,
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    public init(
        data: Data,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws {
        // 1. [MS-OFFCRYPTO] Encrypted OOXML (Agile v4.4 or Standard v2.2-v4.2)
        if OOXMLCrypto.isEncryptedOOXML(data, limits: limits) {
            guard let pwd = password else {
                throw OfficeError.encryptedDocument("Password required to open encrypted Office document")
            }
            let decrypted = try OOXMLCrypto.decrypt(data, password: pwd, limits: limits)
            try self.init(
                data: decrypted,
                password: nil,
                limits: limits,
                allowMacroAndTemplateVariants: true
            )
            return
        }

        // 2. Legacy OLE2/CFB Binary Office ([MS-DOC] .doc, [MS-XLS] BIFF8 .xls, [MS-PPT] .ppt)
        if CFBContainer.hasCFBSignature(data) {
            let cfb: CFBContainer
            do {
                cfb = try CFBContainer(data: data, limits: limits)
            } catch {
                if case .securityLimitExceeded = error {
                    throw error
                }
                _ = try ZIPArchive(data: data, limits: limits)
                throw error
            }
            let names = Set(cfb.rootEntryNames.map { $0.lowercased() })
            if names.contains("encryptedpackage") || names.contains("encryptioninfo") {
                throw OfficeError.encryptedDocument("Encrypted OLE2/CFB Office document")
            }
            if names.contains("workbook") || names.contains("book") {
                self = .spreadsheet(try LegacyBinaryImporter.importXLS(from: cfb, limits: limits))
                return
            }
            if names.contains("worddocument") {
                self = .word(try LegacyBinaryImporter.importDOC(from: cfb, limits: limits))
                return
            }
            if names.contains("powerpoint document") {
                self = .presentation(try LegacyBinaryImporter.importPPT(from: cfb, limits: limits))
                return
            }
            throw OfficeError.legacyBinaryFormat("Unrecognized OLE2/CFB container streams: \(cfb.rootEntryNames)")
        }

        // 3. OASIS OpenDocument 1.2/1.3 (.odt, .ods, .odp) & [MS-XLSB] Binary Workbook (.xlsb)
        if data.starts(with: [0x50, 0x4B]) {
            let archive = try ZIPArchive(data: data, limits: limits)
            if let odfFormat = OpenDocumentCodec.detect(in: archive, limits: limits) {
                self = try OpenDocumentCodec.read(from: archive, format: odfFormat, limits: limits)
                return
            }
            if let pkg = try? OPCPackage(data: data, limits: limits), pkg.hasPart("/xl/workbook.bin") {
                self = .spreadsheet(try LegacyBinaryImporter.importXLSB(from: pkg, limits: limits))
                return
            }
        }

        // 4. Standard ECMA-376 OOXML (.docx/.docm/.dotx/.dotm, .xlsx/.xlsm/.xltx/.xltm, .pptx/.pptm/.potx/.potm/.ppsx/.ppsm)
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

    /// Serialize to the original Office format, optionally encrypting with `[MS-OFFCRYPTO]` Agile AES-256-CBC/SHA-512.
    public func data(password: String? = nil) throws -> Data {
        let plain: Data = switch self {
        case .word(let doc): try doc.data()
        case .spreadsheet(let book): try book.data()
        case .presentation(let deck): try deck.data()
        }
        if let pwd = password, !pwd.isEmpty {
            return try OOXMLCrypto.encrypt(plain, password: pwd)
        }
        return plain
    }

    public func write(to url: URL, password: String? = nil) throws {
        guard url.isFileURL else { throw OfficeError.ioError("A local file URL is required") }
        let ext = url.pathExtension.lowercased()
        if password == nil || (password?.isEmpty ?? true) {
            switch ext {
            case "odt":
                guard case .word(let doc) = self else {
                    throw OfficeError.ioError("Cannot write \(format.rawValue) document as .odt")
                }
                try OpenDocumentCodec.writeWordDocument(doc).write(to: url, options: .atomic)
                return
            case "ods":
                guard case .spreadsheet(let book) = self else {
                    throw OfficeError.ioError("Cannot write \(format.rawValue) document as .ods")
                }
                try OpenDocumentCodec.writeWorkbook(book).write(to: url, options: .atomic)
                return
            case "odp":
                guard case .presentation(let deck) = self else {
                    throw OfficeError.ioError("Cannot write \(format.rawValue) document as .odp")
                }
                try OpenDocumentCodec.writePresentation(deck).write(to: url, options: .atomic)
                return
            case "csv":
                guard case .spreadsheet(let book) = self, let first = book.sheets.first else {
                    throw OfficeError.ioError("CSV output requires a spreadsheet document")
                }
                try Data(first.csv(epoch1904: book.uses1904DateSystem).utf8).write(to: url, options: .atomic)
                return
            case "tsv":
                guard case .spreadsheet(let book) = self, let first = book.sheets.first else {
                    throw OfficeError.ioError("TSV output requires a spreadsheet document")
                }
                try Data(first.tsv(epoch1904: book.uses1904DateSystem).utf8).write(to: url, options: .atomic)
                return
            default:
                break
            }
        }
        try data(password: password).write(to: url, options: .atomic)
    }

    /// Serializes this document to an explicit container or interchange format
    /// (`docx`, `xlsx`, `pptx`, `odt`, `ods`, `odp`, `csv`, `tsv`, `pdf`, `html`, `md`, `txt`).
    public func convertData(to targetExtension: String, password: String? = nil) throws -> Data {
        switch targetExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) {
        case "docx", "docm", "dotx", "dotm":
            guard case .word = self else { throw OfficeError.ioError("Document is not a Word document") }
            return try data(password: password)
        case "xlsx", "xlsm", "xltx", "xltm":
            guard case .spreadsheet = self else { throw OfficeError.ioError("Document is not a spreadsheet") }
            return try data(password: password)
        case "pptx", "pptm", "potx", "potm", "ppsx", "ppsm":
            guard case .presentation = self else { throw OfficeError.ioError("Document is not a presentation") }
            return try data(password: password)
        case "odt":
            guard case .word(let doc) = self else { throw OfficeError.ioError("Cannot convert \(format.rawValue) to .odt") }
            return try OpenDocumentCodec.writeWordDocument(doc)
        case "ods":
            guard case .spreadsheet(let book) = self else { throw OfficeError.ioError("Cannot convert \(format.rawValue) to .ods") }
            return try OpenDocumentCodec.writeWorkbook(book)
        case "odp":
            guard case .presentation(let deck) = self else { throw OfficeError.ioError("Cannot convert \(format.rawValue) to .odp") }
            return try OpenDocumentCodec.writePresentation(deck)
        case "csv":
            guard case .spreadsheet(let book) = self, let first = book.sheets.first else {
                throw OfficeError.ioError("CSV conversion requires a spreadsheet")
            }
            return Data(try first.csv(epoch1904: book.uses1904DateSystem).utf8)
        case "tsv":
            guard case .spreadsheet(let book) = self, let first = book.sheets.first else {
                throw OfficeError.ioError("TSV conversion requires a spreadsheet")
            }
            return Data(try first.tsv(epoch1904: book.uses1904DateSystem).utf8)
        case "pdf":
            return try export(.pdf)
        case "svg":
            return try pages().page(at: 0).export(.svg)
        case "png":
            return try pages().page(at: 0).export(.png())
        case "jpg", "jpeg":
            return try pages().page(at: 0).export(.jpeg())
        case "html":
            return try export(.html)
        case "md", "markdown":
            return Data(markdown(includeNotes: true).utf8)
        case "txt", "text":
            return Data(plainText(includeNotes: true).utf8)
        default:
            throw OfficeError.ioError("Unsupported conversion target '\(targetExtension)'")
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
