#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif
import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

/// Formats that `OfficeDocument.convertData(to:password:)` can write.
///
/// Office and OpenDocument formats need a document of the same family: a workbook cannot become `docx`. The others are
/// made from any document, except `csv` and `tsv`, which need a workbook.
public enum OfficeSaveFormat: String, CaseIterable, Sendable, Codable {
    case docx, dotx, docm, dotm, xlsx, xltx, xlsm, xltm, pptx, potx, ppsx, pptm, potm, ppsm
    case odt, ods, odp, csv, tsv
}

/// A few facts about a document.
public struct DocumentSummary: Sendable, Hashable, Codable {
    public var format: OfficeFormat
    public var variant: OfficePackageVariant
    public var title: String?
    public var author: String?
    /// Number of sections (Word), worksheets (Excel) or slides (PowerPoint).
    public var unitCount: Int
    /// Number of tables. On slides, tables inside groups do not count.
    public var tableCount: Int
    /// Number of cells with a formula. 0 for Word and PowerPoint.
    public var formulaCount: Int

    init(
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

/// One occurrence of the text that `search(_:caseSensitive:)` was asked for.
public struct DocumentTextMatch: Sendable, Hashable, Codable {
    /// The slide, worksheet and cell, or section of a Word document. Notes and comments of Word are in parts of their own.
    public let location: DocumentLocation
    /// The place for people: `paragraph 3`, `table 1, row 2, column 1`, `footer of section 2`, `Sheet1!B2` or `slide 2`.
    /// Everything counts from 1; paragraphs and tables of a Word document through all its sections.
    public let place: String
    /// The occurrence as it is written in the document.
    public let match: String
    /// Up to 200 characters in front of the occurrence, from the same paragraph, cell, slide, note or comment.
    public let before: String
    /// Up to 200 characters behind the occurrence.
    public let after: String

    /// The occurrence with the text around it.
    public var text: String { before + match + after }
}

/// The result of replacing template tokens in a document.
public struct TemplateApplicationReport: Sendable, Equatable {
    /// Number of occurrences replaced, including repeated tokens.
    public let replacements: Int
    /// Distinct tokens still present after replacement, in reading order.
    public let unresolvedTokens: [String]
    /// Keys that matched no token, in sorted order.
    public let unusedKeys: [String]
}

/// A Word document, workbook or presentation of any supported format.
///
/// Use it when the format is known only at run time. Switch over the document to reach the model. New cases can appear
/// in minor versions, so write a `default` branch.
///
/// `==` compares the models. It ignores content that is only kept for saving.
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

    /// Opens a file. The content decides the format, not the file name; only `.csv` and `.tsv` need their extension.
    ///
    /// Reads Word, Excel and PowerPoint files including `.xlsb`, the older `.doc`, `.xls` and `.ppt`, and `.odt`,
    /// `.ods` and `.odp`. Documents of older and OpenDocument formats become the current Office format when they are
    /// saved.
    ///
    /// Throws `OfficeError`: `.wrongFileType` when the content is not an Office document, `.passwordRequired`
    /// or `.wrongPassword` for an encrypted file, `.macrosNotAllowed` for files with macros unless `allowMacros` is `true`,
    /// `.limitExceeded` when the file goes over `limits`, and `.fileAccess` when it cannot be read.
    /// Macros are never run. A `password` that is not needed is ignored.
    public init(
        contentsOf url: URL,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        let raw = try limits.readLocalFile(url)
        try self.init(
            data: raw,
            sourceURL: url,
            password: password,
            limits: limits,
            allowMacros: allowMacros
        )
    }

    package init(
        data raw: Data,
        sourceURL url: URL?,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false,
        csv: TextFileOptions? = nil
    ) throws {
        let ext = url?.pathExtension.lowercased() ?? ""
        if csv != nil || ext == "csv" || ext == "tsv" {
            if !CFBContainer.hasCFBSignature(raw) && !Self.hasZIPSignature(raw) {
                let options = csv ?? TextFileOptions()
                guard options.sheetIndex == nil, options.sheetName == nil else {
                    throw OfficeError.invalidArgument("CSV and TSV have no worksheets to choose from.")
                }
                var sheet = try Worksheet(csv: raw, options: options.delimitedText(for: ext))
                sheet.name = Worksheet.delimitedSheetName(url?.deletingPathExtension().lastPathComponent ?? "")
                self = .spreadsheet(Workbook(sheets: [sheet]))
                return
            }
            guard csv == nil else { throw OfficeError.wrongFileType("CSV options were given, but this is not a text file.") }
        }
        try self.init(
            data: raw,
            password: password,
            limits: limits,
            allowMacros: allowMacros
        )
        if let url, case .spreadsheet(var workbook) = self {
            workbook.fileName = url.lastPathComponent
            self = .spreadsheet(workbook)
        }
    }

    /// Opens the content of a file. Text in CSV or TSV format is not recognized: use `Workbook.init(csv:options:)`.
    ///
    /// See `init(contentsOf:password:limits:allowMacros:)` for formats and errors.
    public init(
        data: Data,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        // 1. [MS-OFFCRYPTO] Encrypted OOXML (Agile v4.4 or Standard v2.2-v4.2)
        if OOXMLCrypto.isEncryptedOOXML(data, limits: limits) {
            guard let pwd = password, !pwd.isEmpty else {
                throw OfficeError.passwordRequired
            }
            let decrypted = try OOXMLCrypto.decrypt(data, password: pwd, limits: limits)
            try self.init(
                data: decrypted,
                password: nil,
                limits: limits,
                allowMacros: allowMacros
            )
            return
        }

        // 2. Legacy OLE2/CFB Binary Office ([MS-DOC] .doc, [MS-XLS] BIFF8 .xls, [MS-PPT] .ppt)
        if CFBContainer.hasCFBSignature(data) {
            self = try Self.openLegacyCFB(
                data: data,
                password: password,
                limits: limits,
                allowMacros: allowMacros
            )
            return
        }

        let archive = try Self.recognizingOfficeInput(data) { try ZIPArchive(data: data, limits: limits) }
        let odf = try OpenDocumentCodec(archive: archive, limits: limits, password: password)
        if let format = odf.format {
            let document = try odf.read(format: format, allowMacros: allowMacros)
            guard case .spreadsheet(var workbook) = document else {
                self = document
                return
            }
            workbook.finishSpreadsheetImport()
            self = .spreadsheet(workbook)
            return
        }
        try odf.refuseOpenOffice1()

        let package = try Self.recognizingOfficeInput(data) { try OPCPackage(archive: archive, limits: limits) }
        if package.hasPart("/xl/workbook.bin") {
            if !allowMacros && package.containsMacroPayloadPartsOrRelationships() {
                throw OfficeError.macrosNotAllowed(
                    "Macro-enabled [MS-XLSB] workbook blocked (set allowMacros: true to allow)"
                )
            }
            var workbook = try LegacyBinaryImporter.importXLSB(from: package, limits: limits, allowMacros: allowMacros)
            workbook.finishSpreadsheetImport()
            self = .spreadsheet(workbook)
            return
        }
        switch try package.officeFormat(allowMacros: allowMacros) {
        case .word:
            self = .word(try WordDocument(
                package: package,
                original: data,
                limits: limits,
                allowMacros: allowMacros
            ))
        case .spreadsheet:
            self = .spreadsheet(try Workbook(
                package: package,
                limits: limits,
                allowMacros: allowMacros
            ))
        case .presentation:
            self = .presentation(try Presentation(
                package: package,
                limits: limits,
                allowMacros: allowMacros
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
        case .word:
            self = .word(try container.decode(WordDocument.self, forKey: .document))
        case .spreadsheet:
            self = .spreadsheet(try container.decode(Workbook.self, forKey: .document))
        case .presentation:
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

    /// The family of the document. A template or an opened `.xls` file has the format of its family.
    public var format: OfficeFormat {
        switch self {
        case .word: .word
        case .spreadsheet: .spreadsheet
        case .presentation: .presentation
        }
    }

    /// The file type that `data(password:)` and `write(to:password:)` produce, such as `dotx`.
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

    /// Title, author and other metadata.
    public var properties: DocumentProperties {
        get {
            switch self {
            case .word(let doc): doc.properties
            case .spreadsheet(let book): book.properties
            case .presentation(let deck): deck.properties
            }
        }
        set {
            mutatePayload(
                word: { $0.properties = newValue },
                spreadsheet: { $0.properties = newValue },
                presentation: { $0.properties = newValue }
            )
        }
    }

    /// The distinct `{{name}}` tokens in reading order, with their braces, ready to use as keys for `replaceText(_:)`.
    public func placeholders() -> [String] { templateTokens() }

    /// Distinct replaceable tokens, including their braces. Cached formula results are excluded.
    public func templateTokens() -> [String] {
        var tokens: [String] = []
        var seen = Set<String>()
        func scan(_ text: String) {
            tokens += WordPlaceholders.tokens(in: text).filter { seen.insert($0).inserted }
        }
        switch self {
        case .word(let document):
            return document.placeholders()
        case .spreadsheet(let book):
            for sheet in book.sheets {
                for address in sheet.cells.keys.sorted() {
                    if let cell = sheet.cells[address], let text = sheet.editableText(in: cell, at: address) { scan(text) }
                }
                for address in sheet.comments.keys.sorted() {
                    if let note = sheet.comments[address] { scan(note.text) }
                }
            }
        case .presentation(let deck):
            if let title = deck.properties.title { scan(title) }
            if let subject = deck.properties.subject { scan(subject) }
            for slide in deck.slides {
                slide.scanTemplateText(scan)
                for comment in slide.comments.map(\.text) + deck.modernComments(on: slide) { scan(comment) }
            }
        }
        return tokens
    }

    /// Replaces the exact keys returned by `templateTokens()` in one pass, including their braces.
    /// If `strict` is true, any remaining token throws `OfficeError.invalidArgument` and leaves the document unchanged.
    @discardableResult
    public mutating func applyTemplate(_ values: [String: String], strict: Bool = false) throws -> TemplateApplicationReport {
        let tokens = Set(templateTokens())
        let replacements = values.filter { tokens.contains($0.key) }
        var updated = self
        let count = updated.replaceText(replacements)
        let unresolved = updated.templateTokens()
        if strict && !unresolved.isEmpty {
            throw OfficeError.invalidArgument("Unresolved template tokens: \(unresolved.joined(separator: ", "))")
        }
        self = updated
        return TemplateApplicationReport(
            replacements: count, unresolvedTokens: unresolved, unusedKeys: values.keys.filter { !tokens.contains($0) }.sorted()
        )
    }

    /// Replaces a text everywhere in the document and gives the number of matches. Upper and lower case must match.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        mutatePayload(
            word: { $0.replaceText(target, with: replacement) },
            spreadsheet: { $0.replaceText(target, with: replacement) },
            presentation: { $0.replaceText(target, with: replacement) }
        )
    }

    /// Replaces several texts at once and gives the number of matches. Replaced text is not searched again.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        mutatePayload(
            word: { $0.replaceText(replacements) },
            spreadsheet: { $0.replaceText(replacements) },
            presentation: { $0.replaceText(replacements) }
        )
    }

    /// Calculates all formulas of a workbook. Does nothing for Word and PowerPoint. See
    /// `Workbook.recalculate(options:)`.
    public mutating func recalculate(options: FormulaEvaluationOptions = .init()) {
        guard case .spreadsheet = self else { return }
        mutatePayload(word: { _ in }, spreadsheet: { $0.recalculate(options: options) }, presentation: { _ in })
    }

    /// Shared, already-built value swapped into `self` while a payload is moved out for mutation.
    private static let movedOutPlaceholder = OfficeDocument.word(WordDocument())

    /// Mutates the associated value in place. `case .spreadsheet(var book)` alone leaves `self` holding a
    /// second reference to `book`'s storage, so the first write would copy every touched sheet and cell
    /// dictionary. Parking `self` on a shared placeholder first keeps the payload uniquely referenced,
    /// and `defer` writes the mutated payload back once the closure returns.
    @discardableResult
    mutating func mutatePayload<Result>(
        word: (inout WordDocument) -> Result,
        spreadsheet: (inout Workbook) -> Result,
        presentation: (inout Presentation) -> Result
    ) -> Result {
        switch self {
        case .word(var doc):
            self = Self.movedOutPlaceholder
            defer { self = .word(doc) }
            return word(&doc)
        case .spreadsheet(var book):
            self = Self.movedOutPlaceholder
            defer { self = .spreadsheet(book) }
            return spreadsheet(&book)
        case .presentation(var deck):
            self = Self.movedOutPlaceholder
            defer { self = .presentation(deck) }
            return presentation(&deck)
        }
    }

    /// Checks structure, limits, formulas, links and accessibility.
    ///
    /// A report without errors does not guarantee that saving works. Saving checks more values and can still throw.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        switch self {
        case .word(let doc): doc.validate(limits: limits)
        case .spreadsheet(let book): book.validate(limits: limits)
        case .presentation(let deck): deck.validate(limits: limits)
        }
    }

    /// The text of the document. `options` adds notes, comments, headers and footers.
    public func plainText(options: PlainTextOptions = PlainTextOptions()) -> String {
        switch self {
        case .word(let doc):
            return doc.plainText(options: options)
        case .spreadsheet(let book):
            return book.plainText(options: options)
        case .presentation(let deck):
            return deck.plainText(options: options)
        }
    }

    /// The document as Markdown. Only a presentation has speaker notes.
    public func markdown(includesSpeakerNotes: Bool = false) -> String {
        switch self {
        case .word(let doc): doc.markdown()
        case .spreadsheet(let book): book.markdown()
        case .presentation(let deck): deck.markdown(includesSpeakerNotes: includesSpeakerNotes)
        }
    }

    /// A web page: workbooks become tables, Word documents text, and presentations drawings. Throws
    /// `OfficeError.unsupportedConversion` for a presentation without slides.
    public func html() throws -> String {
        switch self {
        case .word(let doc): try doc.html()
        case .spreadsheet(let book): try book.html()
        case .presentation(let deck): try deck.html()
        }
    }

    /// Counts and metadata of the document.
    public func summary() -> DocumentSummary {
        switch self {
        case .word(let doc):
            return DocumentSummary(
                format: .word,
                variant: doc.variant,
                title: doc.properties.title,
                author: doc.properties.author,
                unitCount: doc.sections.count,
                tableCount: doc.tables.count,
                formulaCount: 0
            )
        case .spreadsheet(let book):
            let formulas = book.sheets.reduce(0) { acc, sheet in
                acc + sheet.cells.values.reduce(0) { $0 + ($1.formula == nil ? 0 : 1) }
            }
            let tables = book.sheets.reduce(0) { $0 + $1.tables.count }
            return DocumentSummary(
                format: .spreadsheet,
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
                format: .presentation,
                variant: deck.variant,
                title: deck.properties.title,
                author: deck.properties.author,
                unitCount: deck.slides.count,
                tableCount: tables,
                formulaCount: 0
            )
        }
    }

    /// Returns each non-overlapping occurrence in reading order, ignoring case by default. An empty query finds nothing.
    ///
    /// Searches Word text including headers, footers, notes and comments, displayed cell values (including formula results)
    /// notes and comments, and presentation titles, subjects, slides, speaker notes and comments. Symbol fonts use the stored letters.
    public func search(_ query: String, caseSensitive: Bool = false) -> [DocumentTextMatch] {
        SymbolFont.$keepsLetters.withValue(true) { matches(of: query, caseSensitive: caseSensitive) }
    }

    private func matches(of query: String, caseSensitive: Bool) -> [DocumentTextMatch] {
        guard !query.isEmpty else { return [] }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var matches: [DocumentTextMatch] = []
        func add(_ text: String?, at location: DocumentLocation, _ place: String) {
            guard let text else { return }
            var rest = text.startIndex..<text.endIndex
            while let range = text.range(of: query, options: options, range: rest), !range.isEmpty {
                matches.append(DocumentTextMatch(
                    location: location, place: place, match: String(text[range]),
                    before: String(text[..<range.lowerBound].suffix(200)), after: String(text[range.upperBound...].prefix(200))
                ))
                rest = range.upperBound..<text.endIndex
            }
        }
        switch self {
        case .word(let doc):
            for found in doc.searchText({ $0.range(of: query, options: options) != nil }) {
                add(found.text, at: found.location, found.place)
            }
        case .spreadsheet(let book):
            for (index, sheet) in book.withMissingResults().sheets.enumerated() {
                func location(_ address: CellAddress) -> DocumentLocation { .sheet(index, name: sheet.name, cell: address.description) }
                for addr in sheet.cells.keys.sorted() {
                    let text = sheet.displayText(at: addr, uses1904DateSystem: book.uses1904DateSystem)
                    add(text, at: location(addr), "\(sheet.name)!\(addr)")
                }
                let threads = sheet.threadedComments, threadCells = Set(threads.map(\.cellAddress))
                for addr in sheet.comments.keys.sorted() where !(threadCells.contains(addr) && sheet.isCopyOfThread(at: addr)) {
                    add(sheet.comments[addr]?.text, at: location(addr), "note on \(sheet.name)!\(addr)")
                }
                for comment in threads {
                    add(comment.text, at: location(comment.cellAddress), "comment on \(sheet.name)!\(comment.cellAddress)")
                }
            }
        case .presentation(let deck):
            add(deck.properties.title, at: .part("/docProps/core.xml"), "document title")
            add(deck.properties.subject, at: .part("/docProps/core.xml"), "document subject")
            for (idx, slide) in deck.slides.enumerated() {
                add(slide.searchText, at: .slide(idx), "slide \(idx + 1)")
                for (number, comment) in (slide.comments.map(\.text) + deck.modernComments(on: slide)).enumerated() {
                    add(comment, at: .slide(idx), "slide \(idx + 1), comment \(number + 1)")
                }
            }
        }
        return matches
    }

    /// The document as a file of the type in `variant`. A password encrypts it with AES-256; an empty one throws
    /// `OfficeError.invalidArgument`.
    ///
    /// Content that the model does not cover, such as macros, is kept. Digital signatures usually no longer match
    /// after a change. Throws `OfficeError.invalidContent` for content that the format cannot hold.
    public func data(password: String? = nil) throws -> Data {
        switch self {
        case .word(let doc): try doc.data(password: password)
        case .spreadsheet(let book): try book.data(password: password)
        case .presentation(let deck): try deck.data(password: password)
        }
    }

    public func data(password: String? = nil, conformance: OOXMLConformance) throws -> Data {
        switch self {
        case .word(let doc): try doc.data(password: password, conformance: conformance)
        case .spreadsheet(let book): try book.data(password: password, conformance: conformance)
        case .presentation(let deck): try deck.data(password: password, conformance: conformance)
        }
    }

    /// Saves the document to a local file. Use `convert(to:format:password:)` for another format.
    ///
    /// The extension of `url` decides the type: a template opened from `.dotx` becomes a
    /// document in a `.docx` file, and types without macros leave them out. An extension that is unknown or missing keeps
    /// `variant`, and one of another format throws `OfficeError.unsupportedConversion`.
    ///
    /// The folder must exist. A failure leaves an existing file as it was. Throws the errors of `data(password:)`, and
    /// `OfficeError.fileAccess` when the file cannot be written.
    public func write(to url: URL, password: String? = nil) throws {
        guard url.isFileURL else { throw OfficeError.invalidArgument("A local file URL is required") }
        switch self {
        case .word(let document): try document.write(to: url, password: password)
        case .spreadsheet(let workbook): try workbook.write(to: url, password: password)
        case .presentation(let deck): try deck.write(to: url, password: password)
        }
    }

    private var model: any OfficeDocumentModel {
        switch self {
        case .word(let doc): doc
        case .spreadsheet(let book): book
        case .presentation(let deck): deck
        }
    }

    /// The document as it would be printed, one page for each slide. Hidden slides are included, hidden worksheets are
    /// not.
    public func pages() throws -> OfficePages { try model.pages() }
    /// The number of pages that `pages()` gives. Word documents are laid out for this, which takes time.
    public func pageCount() throws -> Int { try model.pageCount() }
    /// Writes the whole document in another format. SVG, PNG and JPEG throw `OfficeError.invalidArgument` when
    /// there are several pages; use `exportPages(_:to:)` or `page(at:)` for them.
    public func export(_ format: OfficeExportFormat) throws -> Data { try model.export(format) }
}

extension OfficeDocument {
    private static func hasZIPSignature(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || data.starts(with: [0x50, 0x4B, 0x05, 0x06])
            || data.starts(with: [0x50, 0x4B, 0x07, 0x08])
    }

    private static func recognizingOfficeInput<T>(_ data: Data, _ read: () throws -> T) throws -> T {
        do {
            return try read()
        } catch OfficeError.damaged where !data.starts(with: [0x50, 0x4B]) && !CFBContainer.hasCFBSignature(data) {
            throw OfficeError.wrongFileType("The data is not an Office document or a supported OpenDocument file.")
        }
    }

    private static func openLegacyCFB(
        data: Data,
        password: String?,
        limits: SecurityLimits,
        allowMacros: Bool
    ) throws -> OfficeDocument {
        let cfb: CFBContainer
        do {
            cfb = try CFBContainer(data: data, limits: limits)
        } catch {
            if case OfficeError.damaged = error, let classification = ZIPArchive.uninitializedCFBError(data) {
                throw classification
            }
            throw error
        }
        let names = Set(cfb.rootEntryNames.map { $0.lowercased() })
        if names.contains("encryptedpackage")
            || names.contains("encryptioninfo")
            || names.contains("encryptedsummary") {
            throw OfficeError.unsupportedEncryption("Encrypted OLE2/CFB Office document")
        }
        if !allowMacros && cfbHasVBAMacros(cfb, rootLower: names) {
            throw OfficeError.macrosNotAllowed(
                "Macro-enabled legacy OLE2/CFB document blocked (set allowMacros: true to allow)"
            )
        }
        if names.contains("workbook") || names.contains("book") {
            var workbook = try LegacyBinaryImporter.importXLS(
                from: cfb,
                password: password,
                limits: limits,
                allowMacros: allowMacros
            )
            workbook.finishSpreadsheetImport()
            return .spreadsheet(workbook)
        }
        if names.contains("worddocument") {
            return .word(try LegacyBinaryImporter.importDOC(
                from: cfb,
                limits: limits,
                allowMacros: allowMacros
            ))
        }
        if names.contains("powerpoint document") {
            return .presentation(try LegacyBinaryImporter.importPPT(
                from: cfb,
                limits: limits,
                allowMacros: allowMacros
            ))
        }
        throw OfficeError.wrongFileType("Unrecognized OLE2/CFB container streams: \(cfb.rootEntryNames)")
    }

    static func cfbHasVBAMacros(_ cfb: CFBContainer, rootLower: Set<String>) -> Bool {
        if rootLower.contains("vba")
            || rootLower.contains("_vba_project_cur")
            || rootLower.contains("macros") {
            return true
        }
        if cfb.allStreamPaths.contains(where: { path in
            let lower = path.lowercased()
            return lower.hasPrefix("vba/")
                || lower.contains("/vba/")
                || lower.hasPrefix("_vba_project_cur/")
                || lower.hasPrefix("macros/")
                || lower.hasSuffix("_vba_project")
        }) {
            return true
        }
        return PPTBinaryImporter.streamContainsVBAMacros(cfb)
    }

    /// The document in another format that can be edited. `csv` and `tsv` contain only the first worksheet. Use
    /// `export(_:)` for PDF, pictures, HTML and Markdown.
    ///
    /// A password encrypts Office and OpenDocument formats. Throws `OfficeError.unsupportedConversion` when the format does not suit the
    /// document, and for a password with any other format.
    public func convertData(to format: OfficeSaveFormat, password: String? = nil) throws -> Data {
        try convertData(to: format.rawValue, password: password)
    }

    /// Converts the document and saves it to a local file. Without a `format`, the extension of `url` decides. It can
    /// also be `pdf`, `html`, `md` or `txt`, or `svg`, `png` or `jpeg` for the first page. Markdown and text files then have
    /// everything, such as notes and comments, which `markdown()` and `plainText()` leave out unless you ask for it. See
    /// `convertData(to:password:)` for passwords and errors.
    ///
    /// The folder must exist. A failure leaves an existing file as it was.
    public func convert(to url: URL, format: OfficeSaveFormat? = nil, password: String? = nil) throws {
        guard url.isFileURL else { throw OfficeError.invalidArgument("A local file URL is required") }
        let target = format?.rawValue ?? url.pathExtension
        guard !target.isEmpty else {
            throw OfficeError.invalidArgument("The file name '\(url.lastPathComponent)' has no extension that names the format")
        }
        guard (try? FormatName.canonical(target)) != nil else {
            throw OfficeError.unsupportedConversion("Unsupported conversion target '\(target)'")
        }
        try SharedAtomicFileWriter.write(convertData(to: target, password: password), to: url)
    }

    /// The same as for `OfficeSaveFormat`, with a name that `FormatName` knows. `options` are only for `csv`
    /// and `tsv`.
    package func convertData(
        to name: String, password: String? = nil, options: TextFileOptions = TextFileOptions()
    ) throws -> Data {
        try convertData(to: name, password: password, options: options, report: nil)
    }

    func convertData(
        to name: String, password: String?, options: TextFileOptions = TextFileOptions(), report: ConversionIssues?
    ) throws -> Data {
        let normalizedTarget = try FormatName.canonical(name)
        guard options == TextFileOptions() || normalizedTarget == "csv" || normalizedTarget == "tsv" else {
            throw OfficeError.invalidArgument("A worksheet and CSV options can only be chosen for csv and tsv.")
        }
        report?.include(importIssues)
        if let report, case .spreadsheet(let book) = self { report.legacyFormulas(in: book) }
        if variant.isMacroEnabled, OfficePackageVariant(rawValue: normalizedTarget)?.isMacroEnabled != true {
            report?.warn("MACROS_DROPPED", "The target format cannot keep macros from the macro-enabled source.")
        }
        if let requested = OfficePackageVariant(rawValue: normalizedTarget) {
            guard requested.baseFormat == format else {
                throw OfficeError.unsupportedConversion("A .\(format.rawValue) document cannot become .\(normalizedTarget)")
            }
            switch self {
            case .word(var document):
                document.variant = requested
                return try document.data(password: password)
            case .spreadsheet(var book):
                book.variant = requested
                return try book.data(password: password)
            case .presentation(var deck):
                deck.variant = requested
                return try deck.data(password: password)
            }
        }
        if password != nil, OpenDocumentCodec.ODFFormat(rawValue: normalizedTarget) == nil {
            throw OfficeError.unsupportedConversion(
                "Password encryption is only supported for OOXML and OpenDocument formats; "
                    + "cannot encrypt '.\(normalizedTarget)'"
            )
        }
        if normalizedTarget == "csv" || normalizedTarget == "tsv" {
            return try delimitedText(normalizedTarget, options: options, report: report)
        }
        return try convertInterchangeData(to: normalizedTarget, report: report, password: password)
    }

    private func delimitedText(_ target: String, options: TextFileOptions, report: ConversionIssues?) throws -> Data {
        guard case .spreadsheet(let source) = self, !source.sheets.isEmpty else {
            throw OfficeError.unsupportedConversion("\(target.uppercased()) conversion requires a spreadsheet")
        }
        let chosen = try options.chosenSheet(in: source)
        let format = try options.delimitedText(for: target)
        let book = source.withMissingResults()
        let sheet = book.sheets[chosen ?? 0]
        guard let report else { return Data(try sheet.csv(options: format).utf8) }
        let (text, losses) = try sheet.csvWithLosses(options: format)
        report.delimited(book, chosen: chosen, losses: losses)
        return Data(text.utf8)
    }

    private func convertInterchangeData(to normalizedTarget: String, report: ConversionIssues?, password: String?) throws -> Data {
        let pdfOptions = FormatName.pdfOptions(normalizedTarget)
        if let report, case .spreadsheet(let book) = self,
           pdfOptions != nil || ["svg", "png", "jpeg", "html"].contains(normalizedTarget) {
            report.include(book.incompleteFormatIssues())
        }
        if let pdfOptions { return try export(.pdf(pdfOptions)) }
        switch normalizedTarget {
        case "odt":
            guard case .word(let doc) = self else {
                throw OfficeError.unsupportedConversion("Cannot convert \(format.rawValue) to .odt")
            }
            return try ODTContentWriter().write(doc, report: report, password: password)
        case "ods":
            guard case .spreadsheet(let book) = self else {
                throw OfficeError.unsupportedConversion("Cannot convert \(format.rawValue) to .ods")
            }
            return try ODSContentWriter().write(book, report: report, password: password)
        case "odp":
            guard case .presentation(let deck) = self else {
                throw OfficeError.unsupportedConversion("Cannot convert \(format.rawValue) to .odp")
            }
            return try ODPContentWriter().write(deck, report: report, password: password)
        case "svg":
            return try pages().page(at: 0).export(.svg)
        case "png":
            return try pages().page(at: 0).export(.png())
        case "jpeg":
            return try pages().page(at: 0).export(.jpeg())
        case "html":
            return try export(.html)
        case "md":
            return Data(markdown(includesSpeakerNotes: true).utf8)
        case "txt":
            return Data(plainText(options: .everything).utf8)
        default:
            throw OfficeError.unsupportedConversion("Unsupported conversion target '\(normalizedTarget)'")
        }
    }

    /// Inspects a local file under the same size limits as opening it.
    public static func inspect(contentsOf url: URL, limits: SecurityLimits = .standard) throws -> PackageInspectionReport {
        try inspect(data: limits.readLocalFile(url), limits: limits)
    }

    /// Looks into a file for its type, macros, embedded objects, links and signatures.
    ///
    /// Also accepts files that cannot be opened as a document, such as those with macros. Without its password, the report
    /// on a protected file covers only the protection. Throws `OfficeError.wrongPassword`, and `.wrongFileType` for data
    /// that is not an Office file.
    public static func inspect(
        data rawInput: Data,
        password: String? = nil,
        limits: SecurityLimits = .standard
    ) throws -> PackageInspectionReport {
        var raw = rawInput
        let encryptedOOXML = OOXMLCrypto.isEncryptedOOXML(raw, limits: limits)
        if encryptedOOXML, let pwd = password, !pwd.isEmpty {
            raw = try OOXMLCrypto.decrypt(raw, password: pwd, limits: limits)
        }
        var report = try recognizingOfficeInput(raw) {
            try PackageInspector.inspect(data: raw, limits: limits, password: password)
        }
        if encryptedOOXML { report.isPasswordProtected = true }
        if report.isCFBContainer, !report.isEncryptedOOXML,
           let biffMeta = inspectBIFF8FilePassMetadata(in: raw, limits: limits) {
            report.encryptionMetadata = biffMeta
            report.isPasswordProtected = true
            if let pwd = password, !pwd.isEmpty {
                do {
                    _ = try OfficeDocument(data: raw, password: pwd, limits: limits, allowMacros: false)
                } catch OfficeError.macrosNotAllowed {
                    report.hasVBAMacros = true
                } catch let error as OfficeError where error == .wrongPassword {
                    throw error
                } catch {
                    // The password is right. This report is not about what else is wrong with the content.
                }
            }
        }
        return report
    }

    private static func inspectBIFF8FilePassMetadata(
        in raw: Data,
        limits: SecurityLimits
    ) -> EncryptionMetadata? {
        guard CFBContainer.hasCFBSignature(raw),
              let cfb = try? CFBContainer(data: raw, limits: limits) else {
            return nil
        }
        let wbName = cfb.rootEntryNames.first {
            let lower = $0.lowercased()
            return lower == "workbook" || lower == "book"
        }
        guard let streamName = wbName, let stream = cfb.streamData(atPath: streamName) else {
            return nil
        }
        var offset = 0
        let bytes = Array(stream)
        while offset + 4 <= bytes.count {
            let recType = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            let recLen = Int(UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8))
            offset += 4
            guard offset + recLen <= bytes.count else { break }
            if recType == 0x002F, recLen >= 2 {
                return decodeBIFF8FilePassRecord(bytes, offset: offset, recLen: recLen)
            }
            if recType == 0x000A { break }
            offset += recLen
        }
        return nil
    }

    private static func decodeBIFF8FilePassRecord(_ bytes: [UInt8], offset: Int, recLen: Int) -> EncryptionMetadata? {
        let encType = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        if encType == 0x0000 {
            return EncryptionMetadata(
                scheme: .standard, cipherAlgorithm: "BIFF8-XOR", keyBits: 16, hashAlgorithm: "XOR-Verifier", spinCount: 0
            )
        }
        guard encType == 0x0001 else { return nil }
        let subType: UInt16 = recLen >= 4 ? (UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8)) : 0x0001
        if subType == 0x0001 {
            return EncryptionMetadata(
                scheme: .standard, cipherAlgorithm: "RC4", keyBits: 40, hashAlgorithm: "MD5", spinCount: 0
            )
        }
        // The header starts at 14, and its fifth number is the size. As when decrypting, 0 means 40 bits, and more than
        // 128 are not used.
        let sizeOffset = offset + 14 + 16
        guard recLen >= 34 else { return nil }
        let rawBits = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[sizeOffset + $1]) << UInt32(8 * $1) }
        let keyBits = Int(min(max(rawBits, 40), 128))
        return EncryptionMetadata(
            scheme: .standard, cipherAlgorithm: "RC4-CryptoAPI", keyBits: keyBits, hashAlgorithm: "SHA-1", spinCount: 0
        )
    }
}

extension OfficeDocument {
    /// The page at a zero-based index. Every call lays out the document, so keep `pages()` when you need several.
    public func page(at index: Int) throws -> OfficePage {
        try pages().page(at: index)
    }

    /// Writes one file for each page and gives their URLs. See `OfficePages.exportPages(_:to:)`.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try pages().exportPages(format, to: directory)
    }

    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    /// Draws the page at a zero-based index. `scale` is in pixels for each point: 1 gives 72 dpi, 2 gives 144 dpi.
    public func renderPage(at index: Int, scale: Double = 2) throws -> CGImage {
        try page(at: index).render(scale: scale)
    }

    /// Draws the page at a zero-based index with `maxPixelSize` pixels on its longer side.
    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        try page(at: index).thumbnail(maxPixelSize: maxPixelSize)
    }
    #endif
}

private extension Slide {
    /// Replacement can span adjacent text runs, but never a field, a break, a paragraph or a cell.
    func scanTemplateText(_ scan: (String) -> Void) {
        func scanBody(_ body: TextBody) {
            for paragraph in body.paragraphs {
                var text = ""
                for run in paragraph.runs {
                    if case .text(let part) = run.content {
                        text += part
                    } else {
                        if !text.isEmpty { scan(text); text = "" }
                        if case .field(_, _, let display) = run.content { scan(display) }
                    }
                }
                if !text.isEmpty { scan(text) }
            }
        }
        func scanElement(_ element: PageElement) {
            switch element {
            case .textBox(let box): scanBody(box.text)
            case .shape(let shape): if let body = shape.text { scanBody(body) }
            case .table(let table):
                for row in table.table.rows {
                    for cell in row.cells { scanBody(cell.text) }
                }
            case .group(let group): group.elements.forEach(scanElement)
            case .chart(let item):
                if let title = item.chart.title { scan(title) }
                item.chart.categories.forEach(scan)
                for series in item.chart.series { scan(series.name) }
            case .preserved(var item):
                // Use the original SmartArt or XML text when present, then fall back to the individual shapes.
                let fallback = item.fallbackElements
                item.fallbackElements = []
                let text = Slide(elements: [.preserved(item)]).searchText
                if text.isEmpty { fallback.forEach(scanElement) } else { scan(text) }
            case .picture, .connector: break
            }
        }
        let heading = elementIndex(of: .title)
        if let heading { scanElement(elements[heading]) } else if let title { scan(title) }
        // A body placeholder can supply the subtitle property but keeps its own position in reading order.
        var subheading = elementIndex(of: .subtitle)
        if let index = subheading {
            switch elements[index] {
            case .textBox(let box) where box.placeholder?.kind == .subtitle: scanBody(box.text)
            case .shape(let shape) where shape.placeholder?.kind == .subtitle: scanElement(elements[index])
            default: subheading = nil
            }
        } else if let subtitle { scan(subtitle) }
        for (index, element) in elements.enumerated() where index != heading && index != subheading { scanElement(element) }
        if let notes { scanBody(notes.body) }
    }
}

private extension Workbook {
    mutating func finishSpreadsheetImport() {
        recordArrayResults()
        if dropUnsupportedRuleFormulas() > 0 {
            importIssues.append(ValidationIssue(
                severity: .warning, code: "XLSX_LEGACY_FORMULA_LOST",
                message: "Defined names or rules with formulas that Excel cannot read were omitted."
            ))
        }
    }
}
