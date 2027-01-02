#if os(WASI)
import WASILibc
#elseif canImport(WinSDK)
import WinSDK
#if canImport(CRT)
import CRT
#elseif canImport(ucrt)
import ucrt
#endif
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import SwiftDOCX
import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

/// The values of `swiftoffice.h`. They follow the cases of `OfficeError`.
enum StatusCode {
    static let statusOK: Int32 = 0
    static let invalidArg: Int32 = 1
    static let fileAccess: Int32 = 2
    static let fileType: Int32 = 3
    static let damaged: Int32 = 4
    static let passwordRequired: Int32 = 5
    static let wrongPassword: Int32 = 6
    static let macros: Int32 = 7
    static let limit: Int32 = 8
    static let unsupported: Int32 = 9
    static let content: Int32 = 10
    static let system: Int32 = 11
    static let unsupportedEncryption: Int32 = 12
    static let unsupportedPicture: Int32 = 13
}

@inline(__always)
func withCEntryPoint<T>(_ body: () -> T) -> T {
    #if canImport(ObjectiveC)
    return autoreleasepool(invoking: body)
    #else
    return body()
    #endif
}

/// Heap state behind a `swiftoffice_doc_t`. Every C ABI operation on a handle runs inside ``withLock(_:)``,
/// so C and Python callers can safely share it. A Node wrapper belongs to one JS environment.
final class DocumentBox {
    var document: OfficeDocument
    let limits: SecurityLimits
    private let lock = NSLock()

    init(_ document: OfficeDocument, limits: SecurityLimits) {
        self.limits = limits
        self.document = document
    }

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Locks two handles in a global (address) order to avoid lock-order deadlocks; locks once when they alias.
    static func withLocks<T>(_ lhs: DocumentBox, _ rhs: DocumentBox, _ body: () throws -> T) rethrows -> T {
        if lhs === rhs {
            return try lhs.withLock(body)
        }
        let (first, second) = ObjectIdentifier(lhs) < ObjectIdentifier(rhs) ? (lhs, rhs) : (rhs, lhs)
        return try first.withLock { try second.withLock(body) }
    }
}

struct CStatusError: Error, CustomStringConvertible {
    let code: Int32
    let message: String

    var description: String { message }
}

func staticCString(_ literal: StaticString) -> UnsafePointer<CChar> {
    UnsafeRawPointer(literal.utf8Start).assumingMemoryBound(to: CChar.self)
}

#if canImport(WinSDK) && !os(WASI)
private let flsErrorDestructor: @convention(c) (UnsafeMutableRawPointer?) -> Void = { ptr in
    if let ptr { free(ptr) }
}
#endif

private enum ThreadErrorStorage {
    #if os(WASI)
    nonisolated(unsafe) private static var buffer: UnsafeMutablePointer<CChar>?

    static func set(_ message: String) {
        if let prev = buffer {
            buffer = nil
            free(prev)
        }
        buffer = allocateCString(message)
    }

    static func currentCString() -> UnsafePointer<CChar> {
        if let ptr = buffer {
            return UnsafePointer(ptr)
        }
        return staticCString("")
    }

    static func currentMessage() -> String {
        if let ptr = buffer {
            return String(cString: ptr)
        }
        return ""
    }
    #elseif canImport(WinSDK)
    private static let flsKey: DWORD = FlsAlloc(flsErrorDestructor)

    static func set(_ message: String) {
        guard flsKey != FLS_OUT_OF_INDEXES else { return }
        if let prev = FlsGetValue(flsKey) {
            _ = FlsSetValue(flsKey, nil)
            free(prev)
        }
        if let buf = allocateCString(message) {
            if !FlsSetValue(flsKey, UnsafeMutableRawPointer(buf)) {
                free(buf)
            }
        }
    }

    static func currentCString() -> UnsafePointer<CChar> {
        guard flsKey != FLS_OUT_OF_INDEXES, let raw = FlsGetValue(flsKey) else {
            return staticCString("")
        }
        return UnsafePointer(raw.assumingMemoryBound(to: CChar.self))
    }

    static func currentMessage() -> String {
        guard flsKey != FLS_OUT_OF_INDEXES, let raw = FlsGetValue(flsKey) else {
            return ""
        }
        return String(cString: raw.assumingMemoryBound(to: CChar.self))
    }
    #elseif canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    private static let tlsState: (key: pthread_key_t, valid: Bool) = {
        var key = pthread_key_t()
        let rc = pthread_key_create(&key, { ptr in free(ptr) })
        return (key, rc == 0)
    }()

    static func set(_ message: String) {
        guard tlsState.valid else { return }
        if let prev = pthread_getspecific(tlsState.key) {
            _ = pthread_setspecific(tlsState.key, nil)
            free(prev)
        }
        if let buf = allocateCString(message) {
            if pthread_setspecific(tlsState.key, buf) != 0 {
                free(buf)
            }
        }
    }

    static func currentCString() -> UnsafePointer<CChar> {
        guard tlsState.valid, let raw = pthread_getspecific(tlsState.key) else {
            return staticCString("")
        }
        return UnsafePointer(raw.assumingMemoryBound(to: CChar.self))
    }

    static func currentMessage() -> String {
        guard tlsState.valid, let raw = pthread_getspecific(tlsState.key) else {
            return ""
        }
        return String(cString: raw.assumingMemoryBound(to: CChar.self))
    }
    #endif
}

func setLastError(_ message: String) {
    ThreadErrorStorage.set(message)
}

func lastErrorCString() -> UnsafePointer<CChar> {
    ThreadErrorStorage.currentCString()
}

func lastErrorMessage() -> String {
    ThreadErrorStorage.currentMessage()
}

func recordFailure(_ err: any Error, fallback: Int32) -> Int32 {
    if let statusErr = err as? CStatusError {
        setLastError(statusErr.message)
        return statusErr.code
    }
    let message = (err as? LocalizedError)?.errorDescription ?? String(describing: err)
    setLastError(message)

    if let officeError = err as? OfficeError {
        return switch officeError {
        case .invalidArgument: StatusCode.invalidArg
        case .fileAccess: StatusCode.fileAccess
        case .wrongFileType: StatusCode.fileType
        case .damaged: StatusCode.damaged
        case .passwordRequired: StatusCode.passwordRequired
        case .wrongPassword: StatusCode.wrongPassword
        case .macrosNotAllowed: StatusCode.macros
        case .limitExceeded: StatusCode.limit
        case .unsupportedConversion: StatusCode.unsupported
        case .unsupportedEncryption: StatusCode.unsupportedEncryption
        case .unsupportedPicture: StatusCode.unsupportedPicture
        case .invalidContent: StatusCode.content
        case .systemFailure: StatusCode.system
        }
    }
    let nsErr = err as NSError
    if nsErr.domain == NSCocoaErrorDomain || nsErr.domain == NSPOSIXErrorDomain {
        return StatusCode.system
    }
    return fallback
}

// MARK: - Shared Operations for C99 and N-API

enum SwiftOfficeCoreOps {
    struct InfoPayload: Encodable {
        let document: OfficeDocument

        private enum CodingKeys: String, CodingKey {
            case summary, pageCount, properties
        }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(document.summary(), forKey: .summary)
            // Explicit null distinguishes an unavailable count from an omitted field.
            try fields.encode(try? document.pageCount(), forKey: .pageCount)
            try fields.encode(document.properties, forKey: .properties)
        }
    }

    struct ValidationPayload: Codable {
        var valid: Bool
        var errorCount: Int
        var warningCount: Int
        var issues: [ValidationIssue]
    }

    static func encodeJSONString<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode(value)
        return String(decoding: bytes, as: UTF8.self)
    }

    static func parseSanitizeOptions(_ profile: String?) throws -> SanitizeOptions {
        guard let raw = profile else { return .standard }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "standard": return .standard
        case "strict": return .strict
        case "maximum": return .maximum
        default:
            throw CStatusError(
                code: StatusCode.invalidArg,
                message: "Unknown sanitize profile '\(raw)' (expected standard, strict, or maximum)."
            )
        }
    }

    static func validateJSON(for doc: OfficeDocument, limits: SecurityLimits) throws -> String {
        let report = doc.validate(limits: limits)
        let errors = report.errors.count
        let warnings = report.warnings.count
        return try encodeJSONString(ValidationPayload(
            valid: errors == 0,
            errorCount: errors,
            warningCount: warnings,
            issues: report.issues
        ))
    }

    static func parseReplacementsJSON(_ jsonText: String) throws -> [String: String] {
        do {
            return try JSONDecoder().decode([String: String].self, from: Data(jsonText.utf8))
        } catch {
            throw CStatusError(code: StatusCode.invalidArg, message: "Invalid replacements JSON object: \(error)")
        }
    }
}

/// C passes the fields in declaration order. Node uses the same limits by name.
struct OpenOptions {
    var password: String?
    var allowMacros = false
    var limits = SecurityLimits.standard
    /// Reads the data as CSV or TSV, whatever its name is.
    var csv: TextFileOptions?

    static var fields: [(String, WritableKeyPath<SecurityLimits, Int>)] {
        [
            ("maxArchiveSize", \.maxArchiveSize),
            ("maxEntryUncompressedSize", \.maxEntryUncompressedSize),
            ("maxTotalUncompressedSize", \.maxTotalUncompressedSize),
            ("maxEntryCount", \.maxEntryCount),
            ("maxCompressionRatio", \.maxCompressionRatio),
            ("maxXMLDepth", \.maxXMLDepth),
            ("maxXMLNodeCount", \.maxXMLNodeCount),
            ("maxImageDimension", \.maxImageDimension),
            ("maxImagePixels", \.maxImagePixels),
            ("maxSlideCount", \.maxSlideCount),
            ("maxElementsPerSlide", \.maxElementsPerSlide)
        ]
    }

    mutating func set(_ value: Int64, for field: WritableKeyPath<SecurityLimits, Int>) throws {
        guard let number = Int(exactly: value), number >= 0 else {
            throw OfficeError.invalidArgument("A security limit must be a non-negative integer that fits this platform.")
        }
        if number != 0 { limits[keyPath: field] = number }
    }

    func open(_ data: Data, filename: String?) throws -> DocumentBox {
        let url = filename.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: false) }
        let doc = try OfficeDocument(data: data, sourceURL: url, password: password, limits: limits, allowMacros: allowMacros, csv: csv)
        return DocumentBox(doc, limits: limits)
    }

    func openFile(_ path: String) throws -> DocumentBox {
        let data = try limits.readLocalFile(URL(fileURLWithPath: path))
        return try open(data, filename: path)
    }

    func inspect(_ data: Data) throws -> PackageInspectionReport {
        try OfficeDocument.inspect(data: data, password: password, limits: limits)
    }

    func detect(_ data: Data) throws -> String {
        let report = try inspect(data)
        if report.isEncryptedOOXML { return "encrypted-ooxml" }
        if let format = report.detectedFormat { return format.rawValue }
        return try open(data, filename: nil).document.variant.rawValue
    }
}

extension DocumentBox {
    func extractText(markdown: Bool, notes: Bool) -> String {
        if markdown { return document.markdown(includesSpeakerNotes: notes) }
        return document.plainText(options: notes ? .everything : PlainTextOptions())
    }

    func conversionIssues(_ target: String) throws -> [ValidationIssue] {
        try document.conversionIssues(toNamed: target)
    }

    func replace(_ json: String) throws -> Int {
        document.replaceText(try SwiftOfficeCoreOps.parseReplacementsJSON(json))
    }

    func export(_ name: String, page: Int, scale: Double, quality: Double) throws -> Data {
        guard scale.isFinite, scale > 0, (0...1).contains(quality) else {
            throw OfficeError.invalidArgument("Scale must be positive and finite and quality must be between 0 and 1.")
        }
        let canonical = try FormatName.canonical(name)
        let format: OfficeExportFormat
        switch canonical {
        case _ where FormatName.pdfOptions(canonical) != nil: format = .pdf(FormatName.pdfOptions(canonical) ?? PDFExportOptions())
        case "html": format = .html
        case "svg": format = .svg
        case "png": format = .png(scale: scale)
        case "jpeg": format = .jpeg(scale: scale, quality: quality)
        default: throw OfficeError.unsupportedConversion("Pages export to pdf, html, svg, png and jpeg. Convert the document to '\(name)'.")
        }
        if page == -1, format.fileExtension == "pdf" || format == .html { return try document.export(format) }
        guard page >= 0 else { throw OfficeError.invalidArgument("Expected a zero-based page index.") }
        let pages = try document.pages()
        guard page < pages.count else { throw OfficeError.invalidArgument("Page index out of range.") }
        return try pages.page(at: page).export(format)
    }

    func recalculate(report: Bool) throws -> [FormulaError] {
        guard case .spreadsheet = document else { throw OfficeError.wrongFileType("Expected a workbook.") }
        document.recalculate()
        guard report, case .spreadsheet(let book) = document else { return [] }
        return book.formulaErrors()
    }

    func sheetNames() throws -> [String] {
        guard case .spreadsheet(let book) = document else { throw OfficeError.wrongFileType("Expected a workbook.") }
        return book.sheets.map(\.name)
    }

    private func address(_ ref: String, sheet: Int) throws -> CellAddress {
        guard case .spreadsheet(let book) = document else { throw OfficeError.wrongFileType("Expected a workbook.") }
        guard book.sheets.indices.contains(sheet) else { throw OfficeError.invalidArgument("Sheet index out of range.") }
        return try CellAddress(ref)
    }

    func cellText(_ ref: String, sheet: Int) throws -> String {
        let addr = try address(ref, sheet: sheet)
        guard case .spreadsheet(let book) = document, let cell = book.sheets[sheet].cells[addr] else { return "" }
        return SpreadsheetFormat.format(cell, epoch1904: book.uses1904DateSystem).text
    }

    struct CellReading: Encodable {
        var type: String
        var value: Value?
        var text: String
        var formula: String?

        enum Value: Encodable {
            case text(String), number(Double), boolean(Bool), date(Date)

            func encode(to encoder: any Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .text(let text): try container.encode(text)
                case .number(let number): try container.encode(number)
                case .boolean(let flag): try container.encode(flag)
                case .date(let date):
                    // Milliseconds are the finest that Excel shows. The style for dates cuts them off instead of rounding, so it
                    // gets whole seconds only.
                    let milliseconds = (date.timeIntervalSince1970 * 1_000).rounded()
                    let seconds = (milliseconds / 1_000).rounded(.down)
                    let fraction = Int(milliseconds - seconds * 1_000)
                    var text = Date(timeIntervalSince1970: seconds).formatted(Date.ISO8601FormatStyle())
                    if fraction != 0 { text = text.dropLast() + "." + String(1_000 + fraction).dropFirst() + "Z" }
                    try container.encode(text)
                }
            }
        }

        private enum CodingKeys: String, CodingKey {
            case type, value, text, formula
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(value, forKey: .value)
            try container.encode(text, forKey: .text)
            try container.encode(formula, forKey: .formula)
        }
    }

    func readCell(_ ref: String, sheet: Int) throws -> CellReading {
        let text = try cellText(ref, sheet: sheet)
        guard case .spreadsheet(let book) = document, let cell = try book.sheets[sheet].cells[address(ref, sheet: sheet)] else {
            return CellReading(type: "blank", text: "")
        }
        let (type, value): (String, CellReading.Value?) = switch cell.value {
        case .blank: ("blank", nil)
        case .text(let text): ("text", .text(text))
        case .number(let number): ("number", number.isFinite ? .number(number) : nil)
        case .boolean(let flag): ("boolean", .boolean(flag))
        case .date(let date): ("date", .date(date))
        case .error(let error): ("error", .text(error.rawValue))
        }
        return CellReading(type: type, value: value, text: text, formula: cell.formula)
    }

    /// The time of day and date in UTC, or as written when `text` has no time zone.
    func setCellDate(_ ref: String, sheet: Int, iso8601 text: String) throws {
        guard let date = ExcelDateEngine.parseISO8601Date(text) else {
            throw OfficeError.invalidArgument("Expected an ISO 8601 date such as 2026-02-15 or 2026-02-15T13:14:15Z.")
        }
        guard case .spreadsheet(let book) = document else { throw OfficeError.wrongFileType("Expected a workbook.") }
        guard SpreadsheetFormat.validDateSerial(date, epoch1904: book.uses1904DateSystem) != nil else {
            throw OfficeError.invalidArgument("The date in UTC is outside the years that Excel knows.")
        }
        try setCell(ref, sheet: sheet, value: .date(date))
    }

    func setCell(_ ref: String, sheet: Int, value: CellValue = .blank, formula: String? = nil) throws {
        let addr = try address(ref, sheet: sheet)
        guard case .spreadsheet(var book) = document else { throw OfficeError.wrongFileType("Expected a workbook.") }
        // Release the enum's copy before mutating the sheet's cell dictionary.
        document = .word(WordDocument())
        let old = book.sheets[sheet].cells[addr]
        let expression = formula.map { $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }
        let cell = Cell(value, style: old?.style ?? CellStyle(), formula: expression, hyperlink: old?.hyperlink)
        // An empty cell without a look would only make the sheet larger.
        book.sheets[sheet][addr] = cell == Cell() ? nil : cell
        document = .spreadsheet(book)
    }
}

// MARK: - Pointer and Buffer Marshaling Helpers

func allocateCString(_ text: String) -> UnsafeMutablePointer<CChar>? {
    var utf8 = Array(text.utf8)
    utf8.append(0)
    guard let raw = malloc(utf8.count) else { return nil }
    utf8.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
        if let base = src.baseAddress { memcpy(raw, base, utf8.count) }
    }
    return raw.assumingMemoryBound(to: CChar.self)
}

func writeString(_ text: String, into outPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
    // Cells of old files can hold a NUL, which would end the C string and hide what follows.
    let visible = text.utf8.contains(0) ? text.replacingOccurrences(of: "\0", with: "\u{FFFD}") : text
    guard let allocated = allocateCString(visible) else {
        setLastError("Out of memory allocating UTF-8 string.")
        return StatusCode.system
    }
    outPtr.pointee = allocated
    return StatusCode.statusOK
}

func writeBuffer(
    _ data: Data,
    outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
    outLen: UnsafeMutablePointer<UInt>
) -> Int32 {
    guard let raw = malloc(max(data.count, 1)) else {
        setLastError("Out of memory allocating byte buffer.")
        return StatusCode.system
    }
    if !data.isEmpty {
        data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            if let base = src.baseAddress { memcpy(raw, base, data.count) }
        }
    }
    outBytes.pointee = raw.assumingMemoryBound(to: UInt8.self)
    outLen.pointee = UInt(data.count)
    return StatusCode.statusOK
}

func readInputSlice(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    maxBytes: Int = SecurityLimits.standard.maxArchiveSize
) throws(CStatusError) -> Data {
    if len == 0 {
        return Data()
    }
    guard let intLen = Int(exactly: len), intLen >= 0 else {
        let msg = "Input bytes length (\(len)) exceeds addressable integer range."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    guard let bytes else {
        let msg = "NULL pointer passed for non-empty bytes (len=\(len))."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    guard intLen <= maxBytes else {
        let msg = "Input bytes (\(intLen) bytes) exceeds maximum archive size (\(maxBytes) bytes)."
        setLastError(msg)
        throw CStatusError(code: StatusCode.limit, message: msg)
    }
    return Data(bytes: bytes, count: intLen)
}

func requireCString(_ ptr: UnsafePointer<CChar>?, label: String) throws(CStatusError) -> String {
    guard let ptr else {
        let msg = "NULL pointer passed for \(label)."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    guard let text = String(validatingCString: ptr) else {
        let msg = "Invalid UTF-8 string passed for \(label)."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    return text
}

/// Keeps an empty string. A password for output needs that: saving refuses it instead of writing an open file.
func nullableCString(_ ptr: UnsafePointer<CChar>?, label: String) throws(CStatusError) -> String? {
    guard let ptr else { return nil }
    guard let text = String(validatingCString: ptr) else {
        let msg = "Invalid UTF-8 in \(label)."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    return text
}
