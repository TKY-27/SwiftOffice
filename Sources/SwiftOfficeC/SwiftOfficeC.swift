#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(CRT)
import CRT
#endif
import Foundation
import SwiftDOCX
import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private enum StatusCode {
    static let statusOK: Int32 = 0
    static let invalidArg: Int32 = 1
    static let ioFailure: Int32 = 2
    static let parseFailure: Int32 = 3
    static let encryptedFailure: Int32 = 4
    static let securityFailure: Int32 = 5
    static let renderFailure: Int32 = 6
}

private enum ThreadKeys {
    static let lastError = "swiftoffice.lastError"
    static let lastErrorBytes = "swiftoffice.lastErrorBytes"
}

private final class DocumentBox {
    var document: OfficeDocument

    init(_ document: OfficeDocument) {
        self.document = document
    }
}

private func staticCString(_ literal: StaticString) -> UnsafePointer<CChar> {
    UnsafeRawPointer(literal.utf8Start).assumingMemoryBound(to: CChar.self)
}

private func setLastError(_ message: String) {
    var utf8 = Array(message.utf8)
    utf8.append(0)
    let dict = Thread.current.threadDictionary
    dict[ThreadKeys.lastError] = message
    dict[ThreadKeys.lastErrorBytes] = NSData(bytes: utf8, length: utf8.count)
}

private func recordFailure(_ err: any Error, fallback: Int32) -> Int32 {
    let text = String(describing: err)
    setLastError(text)
    let lower = text.lowercased()
    if lower.contains("encrypt") || lower.contains("password") || lower.contains("cipher") {
        return StatusCode.encryptedFailure
    }
    if lower.contains("security") || lower.contains("limit") || lower.contains("bomb")
        || lower.contains("traversal") || lower.contains("xxe") || lower.contains("external") {
        return StatusCode.securityFailure
    }
    if lower.contains("render") || lower.contains("pdf") || lower.contains("png") {
        return StatusCode.renderFailure
    }
    let nsErr = err as NSError
    if nsErr.domain == NSCocoaErrorDomain || nsErr.domain == NSPOSIXErrorDomain {
        return StatusCode.ioFailure
    }
    return fallback
}

private func allocateCString(_ text: String) -> UnsafeMutablePointer<CChar>? {
    var utf8 = Array(text.utf8)
    utf8.append(0)
    guard let raw = malloc(utf8.count) else { return nil }
    utf8.withUnsafeBytes { src in
        if let base = src.baseAddress { memcpy(raw, base, utf8.count) }
    }
    return raw.assumingMemoryBound(to: CChar.self)
}

private func writeString(_ text: String, into outPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
    guard let allocated = allocateCString(text) else {
        setLastError("Out of memory allocating UTF-8 string.")
        return StatusCode.ioFailure
    }
    outPtr.pointee = allocated
    return StatusCode.statusOK
}

private func writeBuffer(
    _ data: Data,
    outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
    outLen: UnsafeMutablePointer<UInt>
) -> Int32 {
    guard let raw = malloc(max(data.count, 1)) else {
        setLastError("Out of memory allocating byte buffer.")
        return StatusCode.ioFailure
    }
    if !data.isEmpty {
        data.withUnsafeBytes { src in
            if let base = src.baseAddress { memcpy(raw, base, data.count) }
        }
    }
    outBytes.pointee = raw.assumingMemoryBound(to: UInt8.self)
    outLen.pointee = UInt(data.count)
    return StatusCode.statusOK
}

private func writeJSON<Value: Encodable>(
    _ val: Value,
    into outPtr: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32 {
    do {
        let encoded = try JSONEncoder().encode(val)
        return writeString(String(decoding: encoded, as: UTF8.self), into: outPtr)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

private func decodeCString(_ ptr: UnsafePointer<CChar>?, label: String) -> String? {
    guard let ptr else {
        setLastError("NULL pointer passed for \(label).")
        return nil
    }
    guard let text = String(validatingCString: ptr) else {
        setLastError("Invalid UTF-8 string passed for \(label).")
        return nil
    }
    return text
}

private struct CStatusError: Error {
    let code: Int32
}

private func decodePassword(_ ptr: UnsafePointer<CChar>?) -> Result<String?, CStatusError> {
    guard let ptr else { return .success(nil) }
    guard let pwd = String(validatingCString: ptr) else {
        setLastError("Invalid UTF-8 in password.")
        return .failure(CStatusError(code: StatusCode.invalidArg))
    }
    return .success(pwd)
}

private func unwrapBox(_ doc: UnsafeRawPointer?) -> DocumentBox? {
    guard let doc else {
        setLastError("Document handle is NULL.")
        return nil
    }
    return Unmanaged<DocumentBox>.fromOpaque(doc).takeUnretainedValue()
}

private func unwrapMutableBox(_ doc: UnsafeMutableRawPointer?) -> DocumentBox? {
    guard let doc else {
        setLastError("Document handle is NULL.")
        return nil
    }
    return Unmanaged<DocumentBox>.fromOpaque(doc).takeUnretainedValue()
}

private func updateWorksheetCell(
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

@_cdecl("swiftoffice_version")
public func swiftofficeVersion() -> UnsafePointer<CChar>? { staticCString("1.0.0") }

@_cdecl("swiftoffice_last_error")
public func swiftofficeLastError() -> UnsafePointer<CChar>? {
    if let buf = Thread.current.threadDictionary[ThreadKeys.lastErrorBytes] as? NSData {
        return buf.bytes.assumingMemoryBound(to: CChar.self)
    }
    return staticCString("")
}

@_cdecl("swiftoffice_copy_last_error")
public func swiftofficeCopyLastError() -> UnsafeMutablePointer<CChar>? {
    let msg = (Thread.current.threadDictionary[ThreadKeys.lastError] as? String) ?? ""
    return allocateCString(msg)
}

@_cdecl("swiftoffice_doc_open_bytes")
public func swiftofficeDocOpenBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let outDoc else { setLastError("out_doc is NULL."); return StatusCode.invalidArg }
    outDoc.pointee = nil
    guard let bytes else { setLastError("bytes is NULL."); return StatusCode.invalidArg }
    guard case .success(let pwd) = decodePassword(passwordOrNull) else { return StatusCode.invalidArg }
    do {
        let rawData = len == 0 ? Data() : Data(bytes: bytes, count: Int(len))
        let doc = try OfficeDocument(data: rawData, password: pwd)
        outDoc.pointee = Unmanaged.passRetained(DocumentBox(doc)).toOpaque()
        return StatusCode.statusOK
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_doc_open_file")
public func swiftofficeDocOpenFile(
    _ path: UnsafePointer<CChar>?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let outDoc else { setLastError("out_doc is NULL."); return StatusCode.invalidArg }
    outDoc.pointee = nil
    guard let filePath = decodeCString(path, label: "path") else { return StatusCode.invalidArg }
    guard case .success(let pwd) = decodePassword(passwordOrNull) else { return StatusCode.invalidArg }
    do {
        let rawData = try Data(contentsOf: URL(fileURLWithPath: filePath))
        let doc = try OfficeDocument(data: rawData, password: pwd)
        outDoc.pointee = Unmanaged.passRetained(DocumentBox(doc)).toOpaque()
        return StatusCode.statusOK
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_doc_close")
public func swiftofficeDocClose(_ doc: UnsafeMutableRawPointer?) {
    guard let doc else { return }
    Unmanaged<DocumentBox>.fromOpaque(doc).release()
}

@_cdecl("swiftoffice_doc_format")
public func swiftofficeDocFormat(_ doc: UnsafeRawPointer?) -> UnsafePointer<CChar>? {
    guard let box = unwrapBox(doc) else { return nil }
    switch box.document.format {
    case .docx: return staticCString("docx")
    case .xlsx: return staticCString("xlsx")
    case .pptx: return staticCString("pptx")
    }
}

@_cdecl("swiftoffice_doc_extract_text")
public func swiftofficeDocExtractText(
    _ doc: UnsafeRawPointer?,
    _ outUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outUtf8 else { setLastError("out_utf8 is NULL."); return StatusCode.invalidArg }
    outUtf8.pointee = nil
    guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
    return writeString(box.document.plainText(includeNotes: true), into: outUtf8)
}

@_cdecl("swiftoffice_doc_page_count")
public func swiftofficeDocPageCount(_ doc: UnsafeRawPointer?) -> Int32 {
    guard let box = unwrapBox(doc) else { return -1 }
    do {
        return Int32(try box.document.pages().count)
    } catch {
        _ = recordFailure(error, fallback: StatusCode.renderFailure)
        return -1
    }
}

@_cdecl("swiftoffice_doc_export_pdf")
public func swiftofficeDocExportPDF(
    _ doc: UnsafeRawPointer?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
    do {
        return writeBuffer(try box.document.export(.pdf), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.renderFailure)
    }
}

@_cdecl("swiftoffice_doc_export_svg")
public func swiftofficeDocExportSVG(
    _ doc: UnsafeRawPointer?,
    _ pageIndex: Int32,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
    do {
        let pages = try box.document.pages()
        let idx = Int(pageIndex)
        guard idx >= 0, idx < pages.count else {
            setLastError("Page index \(pageIndex) out of range.")
            return StatusCode.invalidArg
        }
        return writeBuffer(try pages.page(at: idx).export(.svg), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.renderFailure)
    }
}

@_cdecl("swiftoffice_doc_export_png")
public func swiftofficeDocExportPNG(
    _ doc: UnsafeRawPointer?,
    _ pageIndex: Int32,
    _ scale: Double,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard scale.isFinite, scale > 0, let box = unwrapBox(doc) else {
        if !scale.isFinite || scale <= 0 { setLastError("Scale must be positive and finite.") }
        return StatusCode.invalidArg
    }
    do {
        let pages = try box.document.pages()
        let idx = Int(pageIndex)
        guard idx >= 0, idx < pages.count else {
            setLastError("Page index \(pageIndex) out of range.")
            return StatusCode.invalidArg
        }
        return writeBuffer(try pages.page(at: idx).export(.png(scale: scale)), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.renderFailure)
    }
}

@_cdecl("swiftoffice_doc_save_bytes")
public func swiftofficeDocSaveBytes(
    _ doc: UnsafeRawPointer?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let box = unwrapBox(doc), case .success(let pwd) = decodePassword(passwordOrNull) else {
        return StatusCode.invalidArg
    }
    do {
        return try writeBuffer(box.document.data(password: pwd), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_doc_sanitize")
public func swiftofficeDocSanitize(
    _ doc: UnsafeMutableRawPointer?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let box = unwrapMutableBox(doc) else { return StatusCode.invalidArg }
    let report = box.document.sanitize(options: .government)
    return writeJSON(report, into: outReportJSON)
}

@_cdecl("swiftoffice_doc_diff_json")
public func swiftofficeDocDiffJSON(
    _ lhs: UnsafeRawPointer?,
    _ rhs: UnsafeRawPointer?,
    _ outDiffJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outDiffJSON else { setLastError("out_diff_json is NULL."); return StatusCode.invalidArg }
    outDiffJSON.pointee = nil
    guard let lhsBox = unwrapBox(lhs), let rhsBox = unwrapBox(rhs) else { return StatusCode.invalidArg }
    return writeJSON(lhsBox.document.diff(against: rhsBox.document), into: outDiffJSON)
}

@_cdecl("swiftoffice_inspect_bytes_json")
public func swiftofficeInspectBytesJSON(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let bytes else { setLastError("bytes is NULL."); return StatusCode.invalidArg }
    do {
        let rawData = len == 0 ? Data() : Data(bytes: bytes, count: Int(len))
        return try writeJSON(OfficeDocument.inspect(data: rawData), into: outReportJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_xlsx_recalculate")
public func swiftofficeXLSXRecalculate(_ doc: UnsafeMutableRawPointer?) -> Int32 {
    guard let box = unwrapMutableBox(doc) else { return StatusCode.invalidArg }
    guard case .spreadsheet(var workbook) = box.document else {
        setLastError("Document is not an XLSX spreadsheet.")
        return StatusCode.invalidArg
    }
    workbook.recalculate()
    box.document = .spreadsheet(workbook)
    return StatusCode.statusOK
}

@_cdecl("swiftoffice_xlsx_get_cell_text")
public func swiftofficeXLSXGetCellText(
    _ doc: UnsafeRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ outUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outUtf8 else { setLastError("out_utf8 is NULL."); return StatusCode.invalidArg }
    outUtf8.pointee = nil
    guard let box = unwrapBox(doc), let a1Text = decodeCString(cellA1, label: "cell_a1") else {
        return StatusCode.invalidArg
    }
    guard case .spreadsheet(let workbook) = box.document else {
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
        guard let cell = workbook.sheets[idx].cells[addr] else { return writeString("", into: outUtf8) }
        let formatted = SpreadsheetFormat.format(cell, epoch1904: workbook.uses1904DateSystem).text
        return writeString(formatted, into: outUtf8)
    } catch {
        return recordFailure(error, fallback: StatusCode.invalidArg)
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_text")
public func swiftofficeXLSXSetCellText(
    _ doc: UnsafeMutableRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ utf8Value: UnsafePointer<CChar>?
) -> Int32 {
    guard let val = decodeCString(utf8Value, label: "utf8_value") else { return StatusCode.invalidArg }
    return updateWorksheetCell(doc: doc, sheetIndex: sheetIndex, cellA1: cellA1, cell: Cell(.text(val)))
}

@_cdecl("swiftoffice_xlsx_set_cell_number")
public func swiftofficeXLSXSetCellNumber(
    _ doc: UnsafeMutableRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ value: Double
) -> Int32 {
    guard value.isFinite else { setLastError("Number must be finite."); return StatusCode.invalidArg }
    return updateWorksheetCell(doc: doc, sheetIndex: sheetIndex, cellA1: cellA1, cell: Cell(.number(value)))
}

@_cdecl("swiftoffice_xlsx_set_cell_formula")
public func swiftofficeXLSXSetCellFormula(
    _ doc: UnsafeMutableRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ formula: UnsafePointer<CChar>?
) -> Int32 {
    guard let raw = decodeCString(formula, label: "formula") else { return StatusCode.invalidArg }
    let expr = raw.hasPrefix("=") ? String(raw.dropFirst()) : raw
    return updateWorksheetCell(doc: doc, sheetIndex: sheetIndex, cellA1: cellA1, cell: Cell(.blank, formula: expr))
}

@_cdecl("swiftoffice_buffer_free")
public func swiftofficeBufferFree(_ ptr: UnsafeMutablePointer<UInt8>?) {
    if let ptr { free(ptr) }
}

@_cdecl("swiftoffice_string_free")
public func swiftofficeStringFree(_ str: UnsafeMutablePointer<CChar>?) {
    if let str { free(str) }
}
