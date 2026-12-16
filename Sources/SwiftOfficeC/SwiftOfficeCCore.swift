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

enum StatusCode {
    static let statusOK: Int32 = 0
    static let invalidArg: Int32 = 1
    static let ioFailure: Int32 = 2
    static let parseFailure: Int32 = 3
    static let encryptedFailure: Int32 = 4
    static let securityFailure: Int32 = 5
    static let renderFailure: Int32 = 6
    static let validationFailure: Int32 = 7
}

@inline(__always)
func withCEntryPoint<T>(_ body: () -> T) -> T {
    #if canImport(ObjectiveC)
    return autoreleasepool(invoking: body)
    #else
    return body()
    #endif
}

final class DocumentBox {
    var document: OfficeDocument
    var byteSize: Int

    init(_ document: OfficeDocument, byteSize: Int) {
        self.document = document
        self.byteSize = byteSize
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

    if let officeErr = err as? OfficeError {
        switch officeErr {
        case .invalidArchive, .malformedXML, .missingRequiredPart, .legacyBinaryFormat:
            return StatusCode.parseFailure
        case .encryptedDocument:
            return StatusCode.encryptedFailure
        case .securityLimitExceeded:
            return StatusCode.securityFailure
        case .unsupportedMediaFormat:
            return StatusCode.renderFailure
        case .validationFailed:
            return StatusCode.validationFailure
        case .ioError:
            return StatusCode.ioFailure
        }
    }
    if err is OfficeExportError {
        return StatusCode.renderFailure
    }
    if let sheetErr = err as? SpreadsheetError {
        switch sheetErr {
        case .invalidAddress, .invalidSheetName, .sheetOutOfRange:
            return StatusCode.invalidArg
        case .invalidWorkbook, .invalidCell, .invalidCSV:
            return StatusCode.parseFailure
        case .outputTooLarge:
            return StatusCode.securityFailure
        }
    }
    let nsErr = err as NSError
    if nsErr.domain == NSCocoaErrorDomain || nsErr.domain == NSPOSIXErrorDomain {
        return StatusCode.ioFailure
    }
    return fallback
}

// MARK: - Shared Native Operations for C99 & N-API

enum SwiftOfficeCoreOps {
    struct SummaryPayload: Codable {
        var byteSize: Int
        var summary: DocumentSummary
        var pageCount: Int
        var properties: DocumentProperties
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
        guard let raw = profile, !raw.isEmpty else { return .government }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "standard": return .standard
        case "strict": return .strict
        case "government": return .government
        default:
            throw CStatusError(
                code: StatusCode.invalidArg,
                message: "Unknown sanitize profile '\(raw)' (expected standard, strict, or government)."
            )
        }
    }

    static func detectFormat(data: Data, password: String?, allowMacros: Bool = true) throws -> String {
        if OOXMLCrypto.isEncryptedOOXML(data) {
            if let pwd = password, !pwd.isEmpty {
                let decrypted = try OOXMLCrypto.decrypt(data, password: pwd)
                return try detectFormat(data: decrypted, password: nil, allowMacros: allowMacros)
            }
            return "encrypted-ooxml"
        }
        let report = try OfficeDocument.inspect(data: data)
        if let detected = report.detectedFormat, !detected.isEmpty {
            return detected
        }
        let doc = try OfficeDocument(data: data, password: password, allowMacroAndTemplateVariants: allowMacros)
        return doc.variant.rawValue
    }

    static func summaryJSON(for doc: OfficeDocument, byteSize: Int) throws -> String {
        let pageCount = (try? doc.pages().count) ?? 0
        let payload = SummaryPayload(
            byteSize: byteSize,
            summary: doc.summary(),
            pageCount: pageCount,
            properties: doc.properties
        )
        return try encodeJSONString(payload)
    }

    static func validateJSON(for doc: OfficeDocument) throws -> String {
        let report = doc.validate()
        let errors = report.errors.count
        let warnings = report.warnings.count
        return try encodeJSONString(ValidationPayload(
            valid: errors == 0,
            errorCount: errors,
            warningCount: warnings,
            issues: report.issues
        ))
    }

    static func exportDocument(
        _ doc: OfficeDocument,
        formatRaw: String,
        pageIndex: Int,
        scale: Double
    ) throws -> Data {
        let fmt = formatRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard scale.isFinite && scale > 0 else {
            throw CStatusError(code: StatusCode.invalidArg, message: "Scale must be positive and finite.")
        }

        switch fmt {
        case "csv", "tsv":
            return try exportSpreadsheetTable(doc, isTSV: fmt == "tsv", sheetIndex: pageIndex)
        case "pdf":
            if pageIndex < -1 {
                throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) must be >= -1.")
            }
            if pageIndex >= 0 {
                return try exportSinglePage(doc, pageIndex: pageIndex, format: .pdf)
            }
            return try doc.export(.pdf)
        case "svg":
            return try exportSinglePage(doc, pageIndex: pageIndex, format: .svg)
        case "png":
            return try exportSinglePage(doc, pageIndex: pageIndex, format: .png(scale: scale))
        case "jpg", "jpeg":
            return try exportSinglePage(doc, pageIndex: pageIndex, format: .jpeg(scale: scale))
        case "html":
            if pageIndex < -1 {
                throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) must be >= -1.")
            }
            if pageIndex >= 0 {
                return try exportSinglePage(doc, pageIndex: pageIndex, format: .html)
            }
            return try doc.export(.html)
        case "md", "markdown":
            if pageIndex < -1 {
                throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) must be >= -1.")
            }
            return try doc.export(.markdown(includeNotes: true))
        case "txt", "text":
            if pageIndex < -1 {
                throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) must be >= -1.")
            }
            return try doc.export(.plainText(includeNotes: true))
        case "json":
            if pageIndex < -1 {
                throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) must be >= -1.")
            }
            return try doc.export(.json)
        default:
            throw CStatusError(code: StatusCode.invalidArg, message: "Unsupported export format '\(formatRaw)'.")
        }
    }

    private static func exportSpreadsheetTable(
        _ doc: OfficeDocument,
        isTSV: Bool,
        sheetIndex: Int
    ) throws -> Data {
        guard sheetIndex >= 0 else {
            throw CStatusError(code: StatusCode.invalidArg, message: "Sheet index \(sheetIndex) must be non-negative.")
        }
        guard case .spreadsheet(let book) = doc else {
            let label = isTSV ? "TSV" : "CSV"
            throw CStatusError(code: StatusCode.invalidArg, message: "\(label) export requires a spreadsheet.")
        }
        guard book.sheets.indices.contains(sheetIndex) else {
            throw CStatusError(code: StatusCode.invalidArg, message: "Sheet index \(sheetIndex) out of range.")
        }
        let text = isTSV
            ? try book.sheets[sheetIndex].tsv(epoch1904: book.uses1904DateSystem)
            : try book.sheets[sheetIndex].csv(epoch1904: book.uses1904DateSystem)
        return Data(text.utf8)
    }

    private static func exportSinglePage(
        _ doc: OfficeDocument,
        pageIndex: Int,
        format: OfficeExportFormat
    ) throws -> Data {
        guard pageIndex >= 0 else {
            throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) must be non-negative.")
        }
        let pages = try doc.pages()
        guard pageIndex < pages.count else {
            throw CStatusError(code: StatusCode.invalidArg, message: "Page index \(pageIndex) out of range.")
        }
        return try pages.page(at: pageIndex).export(format)
    }

    static func parseReplacementsJSON(_ jsonText: String) throws -> [String: String] {
        guard let jsonData = jsonText.data(using: .utf8) else {
            throw CStatusError(code: StatusCode.invalidArg, message: "Replacements JSON is not valid UTF-8.")
        }
        do {
            return try JSONDecoder().decode([String: String].self, from: jsonData)
        } catch {
            throw CStatusError(code: StatusCode.invalidArg, message: "Invalid replacements JSON object: \(error)")
        }
    }
}

// MARK: - Pointer & Buffer Marshaling Helpers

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
    guard let allocated = allocateCString(text) else {
        setLastError("Out of memory allocating UTF-8 string.")
        return StatusCode.ioFailure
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
        return StatusCode.ioFailure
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

func writeJSON<Value: Encodable>(
    _ val: Value,
    into outPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32 {
    do {
        return writeString(try SwiftOfficeCoreOps.encodeJSONString(val), into: outPtr)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

func readInputSlice(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    label: String = "bytes"
) throws(CStatusError) -> Data {
    if len == 0 {
        return Data()
    }
    guard let intLen = Int(exactly: len), intLen >= 0 else {
        let msg = "Input \(label) length (\(len)) exceeds addressable integer range."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    guard let bytes else {
        let msg = "NULL pointer passed for non-empty \(label) (len=\(len))."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    let maxBytes = SecurityLimits.standard.maxArchiveSize
    guard intLen <= maxBytes else {
        let msg = "Input \(label) (\(intLen) bytes) exceeds maximum archive size (\(maxBytes) bytes)."
        setLastError(msg)
        throw CStatusError(code: StatusCode.securityFailure, message: msg)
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

func optionalCString(_ ptr: UnsafePointer<CChar>?, label: String) throws(CStatusError) -> String? {
    guard let ptr else { return nil }
    guard let text = String(validatingCString: ptr) else {
        let msg = "Invalid UTF-8 in \(label)."
        setLastError(msg)
        throw CStatusError(code: StatusCode.invalidArg, message: msg)
    }
    return text.isEmpty ? nil : text
}

func decodeCString(_ ptr: UnsafePointer<CChar>?, label: String) -> String? {
    try? requireCString(ptr, label: label)
}

func unwrapBox(_ doc: UnsafeRawPointer?) -> DocumentBox? {
    guard let doc else {
        setLastError("Document handle is NULL.")
        return nil
    }
    return Unmanaged<DocumentBox>.fromOpaque(doc).takeUnretainedValue()
}

func unwrapMutableBox(_ doc: UnsafeMutableRawPointer?) -> DocumentBox? {
    guard let doc else {
        setLastError("Document handle is NULL.")
        return nil
    }
    return Unmanaged<DocumentBox>.fromOpaque(doc).takeUnretainedValue()
}

func updateWorksheetCell(
    doc: UnsafeMutableRawPointer?,
    sheetIndex: Int32,
    cellA1: UnsafePointer<CChar>?,
    cell: Cell
) -> Int32 {
    guard let box = unwrapMutableBox(doc), let a1Text = decodeCString(cellA1, label: "cell_a1") else {
        return StatusCode.invalidArg
    }
    guard case .spreadsheet(var workbook) = box.document else {
        setLastError("Document is not an XLSX spreadsheet.")
        return StatusCode.invalidArg
    }
    let idx = Int(sheetIndex)
    guard idx >= 0, idx < workbook.sheets.count else {
        setLastError("Sheet index \(sheetIndex) out of range.")
        return StatusCode.invalidArg
    }
    do {
        let addr = try CellAddress(a1Text)
        workbook.sheets[idx][addr] = cell
        box.document = .spreadsheet(workbook)
        return StatusCode.statusOK
    } catch {
        return recordFailure(error, fallback: StatusCode.invalidArg)
    }
}
