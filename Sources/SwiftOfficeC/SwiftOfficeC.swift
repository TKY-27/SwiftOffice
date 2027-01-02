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
import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftXLSX

// MARK: - C99 entry points

@_cdecl("swiftoffice_abi_version")
public func swiftofficeABIVersion() -> UInt32 { 1 }

@_cdecl("swiftoffice_version")
public func swiftofficeVersion() -> UnsafePointer<CChar>? {
    staticCString(SwiftOfficeVersion.current)
}

@_cdecl("swiftoffice_last_error")
public func swiftofficeLastError() -> UnsafePointer<CChar>? {
    lastErrorCString()
}

@_cdecl("swiftoffice_copy_last_error")
public func swiftofficeCopyLastError() -> UnsafeMutablePointer<CChar>? {
    withCEntryPoint {
        allocateCString(lastErrorMessage())
    }
}

private extension OpenOptions {
    /// Read only complete fields in the caller's C struct, respecting the platform's alignment.
    init(cPointer ptr: UnsafeRawPointer?) throws {
        self.init()
        guard let ptr else { return }
        let size = ptr.load(as: UInt.self)
        guard let count = Int(exactly: size), count >= MemoryLayout<UInt>.size else {
            throw OfficeError.invalidArgument("Invalid open options struct_size.")
        }
        var offset = MemoryLayout<UInt>.size
        func field<T>(_ type: T.Type, default value: T) -> T {
            let alignment = MemoryLayout<T>.alignment
            let start = (offset + alignment - 1) / alignment * alignment
            offset = start + MemoryLayout<T>.size
            return offset <= count ? ptr.load(fromByteOffset: start, as: T.self) : value
        }
        let pointer = field(UnsafePointer<CChar>?.self, default: nil)
        allowMacros = field(Int32.self, default: 0) != 0
        for (_, key) in Self.fields { try set(field(Int64.self, default: 0), for: key) }
        let csvPointer = field(UnsafePointer<CChar>?.self, default: nil)
        // With 32-bit pointers, the struct ends in padding of any content.
        offset = (offset + MemoryLayout<Int64>.alignment - 1) / MemoryLayout<Int64>.alignment * MemoryLayout<Int64>.alignment
        if count > offset, UnsafeRawBufferPointer(start: ptr + offset, count: count - offset).contains(where: { $0 != 0 }) {
            throw OfficeError.invalidArgument("Unknown nonzero open options.")
        }
        password = try nullableCString(pointer, label: "password")
        csv = try nullableCString(csvPointer, label: "csv_options_json").map(TextFileOptions.init(json:))
    }
}

private func status(_ work: () throws -> Int32) -> Int32 {
    withCEntryPoint {
        do { return try work() } catch { return recordFailure(error, fallback: StatusCode.system) }
    }
}

private func box(_ doc: UnsafeRawPointer?) throws -> DocumentBox {
    guard let doc else { throw OfficeError.invalidArgument("Document handle is NULL.") }
    return Unmanaged<DocumentBox>.fromOpaque(doc).takeUnretainedValue()
}

private func locked<T>(_ doc: UnsafeRawPointer?, _ work: (DocumentBox) throws -> T) throws -> T {
    let handle = try box(doc)
    return try handle.withLock { try work(handle) }
}

private func openHandle(_ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?, _ work: () throws -> DocumentBox) -> Int32 {
    status {
        guard let out else { throw OfficeError.invalidArgument("out_doc is NULL.") }
        out.pointee = nil
        out.pointee = Unmanaged.passRetained(try work()).toOpaque()
        return StatusCode.statusOK
    }
}

private func stringResult(_ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ work: () throws -> String) -> Int32 {
    status {
        guard let out else { throw OfficeError.invalidArgument("String output is NULL.") }
        out.pointee = nil
        return writeString(try work(), into: out)
    }
}

private func bytesResult(
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?, _ work: () throws -> Data
) -> Int32 {
    status {
        out?.pointee = nil
        len?.pointee = 0
        guard let out, let len else { throw OfficeError.invalidArgument("NULL output buffer or length.") }
        return writeBuffer(try work(), outBytes: out, outLen: len)
    }
}

private func countResult(_ out: UnsafeMutablePointer<Int32>?, _ work: () throws -> Int) -> Int32 {
    status {
        guard let out else { throw OfficeError.invalidArgument("Count output is NULL.") }
        out.pointee = 0
        guard let count = Int32(exactly: try work()) else { throw OfficeError.limitExceeded("Count exceeds Int32.") }
        out.pointee = count
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_doc_open_bytes")
public func swiftofficeDocOpenBytes(
    _ bytes: UnsafePointer<UInt8>?, _ len: UInt, _ filename: UnsafePointer<CChar>?, _ options: UnsafeRawPointer?,
    _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    openHandle(out) {
        let opts = try OpenOptions(cPointer: options)
        return try opts.open(readInputSlice(bytes, len, maxBytes: opts.limits.maxArchiveSize),
                             filename: nullableCString(filename, label: "filename"))
    }
}

@_cdecl("swiftoffice_doc_open_file")
public func swiftofficeDocOpenFile(
    _ path: UnsafePointer<CChar>?, _ options: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    openHandle(out) { try OpenOptions(cPointer: options).openFile(requireCString(path, label: "path")) }
}

@_cdecl("swiftoffice_doc_close")
public func swiftofficeDocClose(_ doc: UnsafeMutableRawPointer?) {
    if let doc { withCEntryPoint { Unmanaged<DocumentBox>.fromOpaque(doc).release() } }
}

@_cdecl("swiftoffice_doc_format")
public func swiftofficeDocFormat(_ doc: UnsafeRawPointer?) -> UnsafePointer<CChar>? {
    guard let doc else { setLastError("Document handle is NULL."); return nil }
    let handle = Unmanaged<DocumentBox>.fromOpaque(doc).takeUnretainedValue()
    switch handle.withLock({ handle.document.format }) {
    case .word: return staticCString("docx")
    case .spreadsheet: return staticCString("xlsx")
    case .presentation: return staticCString("pptx")
    }
}

@_cdecl("swiftoffice_detect_format")
public func swiftofficeDetectFormat(
    _ bytes: UnsafePointer<UInt8>?, _ len: UInt, _ options: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        let opts = try OpenOptions(cPointer: options)
        return try opts.detect(readInputSlice(bytes, len, maxBytes: opts.limits.maxArchiveSize))
    }
}

@_cdecl("swiftoffice_inspect_json")
public func swiftofficeInspectJSON(
    _ bytes: UnsafePointer<UInt8>?, _ len: UInt, _ options: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        let opts = try OpenOptions(cPointer: options)
        let data = try readInputSlice(bytes, len, maxBytes: opts.limits.maxArchiveSize)
        return try SwiftOfficeCoreOps.encodeJSONString(opts.inspect(data))
    }
}

@_cdecl("swiftoffice_decrypt")
public func swiftofficeDecrypt(
    _ bytes: UnsafePointer<UInt8>?, _ len: UInt, _ password: UnsafePointer<CChar>?,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    bytesResult(out, outLen) {
        try OOXMLCrypto.decrypt(readInputSlice(bytes, len), password: requireCString(password, label: "password"))
    }
}

@_cdecl("swiftoffice_doc_info_json")
public func swiftofficeDocInfoJSON(_ doc: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    stringResult(out) {
        try locked(doc) { try SwiftOfficeCoreOps.encodeJSONString(SwiftOfficeCoreOps.InfoPayload(document: $0.document)) }
    }
}

@_cdecl("swiftoffice_doc_validate_json")
public func swiftofficeDocValidateJSON(_ doc: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    stringResult(out) { try locked(doc) { try SwiftOfficeCoreOps.validateJSON(for: $0.document, limits: $0.limits) } }
}

@_cdecl("swiftoffice_doc_conversion_issues_json")
public func swiftofficeDocConversionIssuesJSON(
    _ doc: UnsafeRawPointer?, _ target: UnsafePointer<CChar>?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        let name = try requireCString(target, label: "extension")
        return try locked(doc) { try SwiftOfficeCoreOps.encodeJSONString($0.conversionIssues(name)) }
    }
}

@_cdecl("swiftoffice_doc_diff_json")
public func swiftofficeDocDiffJSON(
    _ lhs: UnsafeRawPointer?, _ rhs: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        let a = try box(lhs), b = try box(rhs)
        let diff = DocumentBox.withLocks(a, b) { a.document.diff(against: b.document) }
        return try SwiftOfficeCoreOps.encodeJSONString(diff)
    }
}

@_cdecl("swiftoffice_doc_placeholders_json")
public func swiftofficeDocPlaceholdersJSON(
    _ doc: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) { try SwiftOfficeCoreOps.encodeJSONString(locked(doc) { $0.document.placeholders() }) }
}

@_cdecl("swiftoffice_doc_search_json")
public func swiftofficeDocSearchJSON(
    _ doc: UnsafeRawPointer?, _ text: UnsafePointer<CChar>?, _ caseSensitive: Int32,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        let query = try requireCString(text, label: "text")
        return try SwiftOfficeCoreOps.encodeJSONString(locked(doc) { $0.document.search(query, caseSensitive: caseSensitive != 0) })
    }
}

@_cdecl("swiftoffice_doc_extract_text")
public func swiftofficeDocExtractText(
    _ doc: UnsafeRawPointer?, _ markdown: Int32, _ notes: Int32, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) { try locked(doc) { $0.extractText(markdown: markdown != 0, notes: notes != 0) } }
}

@_cdecl("swiftoffice_doc_replace_text_json")
public func swiftofficeDocReplaceTextJSON(
    _ doc: UnsafeRawPointer?, _ json: UnsafePointer<CChar>?, _ out: UnsafeMutablePointer<Int32>?
) -> Int32 {
    countResult(out) { try locked(doc) { try $0.replace(requireCString(json, label: "replacements")) } }
}

@_cdecl("swiftoffice_doc_page_count")
public func swiftofficeDocPageCount(_ doc: UnsafeRawPointer?, _ out: UnsafeMutablePointer<Int32>?) -> Int32 {
    countResult(out) { try locked(doc) { try $0.document.pageCount() } }
}

@_cdecl("swiftoffice_doc_export")
public func swiftofficeDocExport(
    _ doc: UnsafeRawPointer?, _ format: UnsafePointer<CChar>?, _ page: Int32, _ scale: Double, _ quality: Double,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?
) -> Int32 {
    bytesResult(out, len) {
        let name = try requireCString(format, label: "format")
        return try locked(doc) { try $0.export(name, page: Int(page), scale: scale, quality: quality) }
    }
}

@_cdecl("swiftoffice_doc_convert")
public func swiftofficeDocConvert(
    _ doc: UnsafeRawPointer?, _ target: UnsafePointer<CChar>?, _ password: UnsafePointer<CChar>?,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?
) -> Int32 {
    bytesResult(out, len) {
        let name = try requireCString(target, label: "extension")
        return try locked(doc) { try $0.document.convertData(to: name, password: nullableCString(password, label: "password")) }
    }
}

/// The older name of `swiftoffice_doc_convert_with_issues`.
@_cdecl("swiftoffice_document_convert_with_issues")
public func swiftofficeDocumentConvertWithIssues(
    _ doc: UnsafeRawPointer?, _ target: UnsafePointer<CChar>?, _ password: UnsafePointer<CChar>?,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?,
    _ issues: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeDocConvertWithIssues(doc, target, password, out, len, issues)
}

@_cdecl("swiftoffice_doc_convert_with_issues")
public func swiftofficeDocConvertWithIssues(
    _ doc: UnsafeRawPointer?, _ target: UnsafePointer<CChar>?, _ password: UnsafePointer<CChar>?,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?,
    _ issues: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard issues != nil else {
        return bytesResult(out, len) { throw OfficeError.invalidArgument("NULL conversion output.") }
    }
    return swiftofficeDocConvertEx(doc, target, password, nil, out, len, issues)
}

@_cdecl("swiftoffice_doc_convert_ex")
public func swiftofficeDocConvertEx(
    _ doc: UnsafeRawPointer?, _ target: UnsafePointer<CChar>?, _ password: UnsafePointer<CChar>?,
    _ options: UnsafePointer<CChar>?,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?,
    _ issues: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    status {
        out?.pointee = nil
        len?.pointee = 0
        issues?.pointee = nil
        guard let out, let len else { throw OfficeError.invalidArgument("NULL conversion output.") }
        let name = try requireCString(target, label: "extension")
        let secret = try nullableCString(password, label: "password")
        let choices = try nullableCString(options, label: "options").map(TextFileOptions.init(json:)) ?? TextFileOptions()
        guard let issues else {
            let data = try locked(doc) { try $0.document.convertData(to: name, password: secret, options: choices) }
            return writeBuffer(data, outBytes: out, outLen: len)
        }
        let result = try locked(doc) { try $0.document.conversion(to: name, password: secret, options: choices) }
        let code = writeString(try SwiftOfficeCoreOps.encodeJSONString(result.issues), into: issues)
        guard code == StatusCode.statusOK else { return code }
        let bufferCode = writeBuffer(result.data, outBytes: out, outLen: len)
        if bufferCode != StatusCode.statusOK {
            swiftofficeStringFree(issues.pointee)
            issues.pointee = nil
        }
        return bufferCode
    }
}

@_cdecl("swiftoffice_doc_save_bytes")
public func swiftofficeDocSaveBytes(
    _ doc: UnsafeRawPointer?, _ password: UnsafePointer<CChar>?,
    _ out: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, _ len: UnsafeMutablePointer<UInt>?
) -> Int32 {
    bytesResult(out, len) { try locked(doc) { try $0.document.data(password: nullableCString(password, label: "password")) } }
}

@_cdecl("swiftoffice_doc_sanitize")
public func swiftofficeDocSanitize(
    _ doc: UnsafeRawPointer?, _ profile: UnsafePointer<CChar>?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        let options = try SwiftOfficeCoreOps.parseSanitizeOptions(nullableCString(profile, label: "profile"))
        return try SwiftOfficeCoreOps.encodeJSONString(locked(doc) { try $0.document.sanitize(options: options, limits: $0.limits) })
    }
}

@_cdecl("swiftoffice_xlsx_sheet_names_json")
public func swiftofficeXLSXSheetNamesJSON(_ doc: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    stringResult(out) { try SwiftOfficeCoreOps.encodeJSONString(locked(doc) { try $0.sheetNames() }) }
}

@_cdecl("swiftoffice_xlsx_recalculate")
public func swiftofficeXLSXRecalculate(_ doc: UnsafeRawPointer?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    status {
        out?.pointee = nil
        let errors = try locked(doc) { try $0.recalculate(report: out != nil) }
        guard let out else { return StatusCode.statusOK }
        return writeString(try SwiftOfficeCoreOps.encodeJSONString(errors), into: out)
    }
}

@_cdecl("swiftoffice_xlsx_get_cell_text")
public func swiftofficeXLSXGetCellText(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) { try locked(doc) { try $0.cellText(requireCString(cell, label: "cell"), sheet: Int(sheet)) } }
}

@_cdecl("swiftoffice_xlsx_read_cell_json")
public func swiftofficeXLSXReadCellJSON(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    stringResult(out) {
        try SwiftOfficeCoreOps.encodeJSONString(locked(doc) { try $0.readCell(requireCString(cell, label: "cell"), sheet: Int(sheet)) })
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_text")
public func swiftofficeXLSXSetCellText(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ value: UnsafePointer<CChar>?
) -> Int32 {
    status {
        let text = try requireCString(value, label: "value")
        try locked(doc) { try $0.setCell(requireCString(cell, label: "cell"), sheet: Int(sheet), value: .text(text)) }
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_number")
public func swiftofficeXLSXSetCellNumber(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ value: Double
) -> Int32 {
    status {
        guard value.isFinite else { throw OfficeError.invalidArgument("Number must be finite.") }
        try locked(doc) { try $0.setCell(requireCString(cell, label: "cell"), sheet: Int(sheet), value: .number(value)) }
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_bool")
public func swiftofficeXLSXSetCellBool(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ value: Int32
) -> Int32 {
    status {
        try locked(doc) { try $0.setCell(requireCString(cell, label: "cell"), sheet: Int(sheet), value: .boolean(value != 0)) }
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_date")
public func swiftofficeXLSXSetCellDate(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ value: UnsafePointer<CChar>?
) -> Int32 {
    status {
        let text = try requireCString(value, label: "date")
        try locked(doc) { try $0.setCellDate(requireCString(cell, label: "cell"), sheet: Int(sheet), iso8601: text) }
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_blank")
public func swiftofficeXLSXSetCellBlank(_ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?) -> Int32 {
    status {
        try locked(doc) { try $0.setCell(requireCString(cell, label: "cell"), sheet: Int(sheet)) }
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_formula")
public func swiftofficeXLSXSetCellFormula(
    _ doc: UnsafeRawPointer?, _ sheet: Int32, _ cell: UnsafePointer<CChar>?, _ formula: UnsafePointer<CChar>?
) -> Int32 {
    status {
        let expression = try requireCString(formula, label: "formula")
        try locked(doc) { try $0.setCell(requireCString(cell, label: "cell"), sheet: Int(sheet), formula: expression) }
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_buffer_free")
public func swiftofficeBufferFree(_ ptr: UnsafeMutablePointer<UInt8>?) {
    if let ptr { free(ptr) }
}

@_cdecl("swiftoffice_string_free")
public func swiftofficeStringFree(_ str: UnsafeMutablePointer<CChar>?) {
    if let str { free(str) }
}
