#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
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

// MARK: - C99 ABI Entry Points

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
    allocateCString(lastErrorMessage())
}

@_cdecl("swiftoffice_doc_open_bytes_ex")
public func swiftofficeDocOpenBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    guard let outDoc else { setLastError("out_doc is NULL."); return StatusCode.invalidArg }
    outDoc.pointee = nil
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    switch decodeOptionalCString(passwordOrNull, label: "password") {
    case .failure(let err):
        setLastError(err.message)
        return err.code
    case .success(let pwd):
        do {
            let doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            outDoc.pointee = Unmanaged.passRetained(DocumentBox(doc)).toOpaque()
            return StatusCode.statusOK
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_doc_open_bytes")
public func swiftofficeDocOpenBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    swiftofficeDocOpenBytesEx(bytes, len, passwordOrNull, 0, outDoc)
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
    switch decodeOptionalCString(passwordOrNull, label: "password") {
    case .failure(let err):
        setLastError(err.message)
        return err.code
    case .success(let pwd):
        do {
            let doc = try OfficeDocument(contentsOf: URL(fileURLWithPath: filePath), password: pwd)
            outDoc.pointee = Unmanaged.passRetained(DocumentBox(doc)).toOpaque()
            return StatusCode.statusOK
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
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

@_cdecl("swiftoffice_detect_format_bytes")
public func swiftofficeDetectFormatBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outFormatUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outFormatUtf8 else { setLastError("out_format_utf8 is NULL."); return StatusCode.invalidArg }
    outFormatUtf8.pointee = nil
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        return writeString(try SwiftOfficeCoreOps.detectFormat(data: rawData, password: pwd), into: outFormatUtf8)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_inspect_bytes_json")
public func swiftofficeInspectBytesJSON(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    do {
        return try writeJSON(OfficeDocument.inspect(data: rawData), into: outReportJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_inspect_file_json")
public func swiftofficeInspectFileJSON(
    _ path: UnsafePointer<CChar>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let filePath = decodeCString(path, label: "path") else { return StatusCode.invalidArg }
    do {
        let rawData = try SecurityLimits.standard.readLocalFile(URL(fileURLWithPath: filePath))
        return try writeJSON(OfficeDocument.inspect(data: rawData), into: outReportJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_doc_summary_json")
public func swiftofficeDocSummaryJSON(
    _ doc: UnsafeRawPointer?,
    _ outSummaryJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outSummaryJSON else { setLastError("out_summary_json is NULL."); return StatusCode.invalidArg }
    outSummaryJSON.pointee = nil
    guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
    do {
        return writeString(try SwiftOfficeCoreOps.summaryJSON(for: box.document, byteSize: 0), into: outSummaryJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_doc_validate_json")
public func swiftofficeDocValidateJSON(
    _ doc: UnsafeRawPointer?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
    do {
        return writeString(try SwiftOfficeCoreOps.validateJSON(for: box.document), into: outReportJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_validate_bytes_json")
public func swiftofficeValidateBytesJSON(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        let doc = try OfficeDocument(data: rawData, password: pwd)
        return writeString(try SwiftOfficeCoreOps.validateJSON(for: doc), into: outReportJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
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

@_cdecl("swiftoffice_extract_text_bytes")
public func swiftofficeExtractTextBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ markdown: Int32,
    _ includeNotes: Int32,
    _ outUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outUtf8 else { setLastError("out_utf8 is NULL."); return StatusCode.invalidArg }
    outUtf8.pointee = nil
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        let doc = try OfficeDocument(data: rawData, password: pwd)
        let notes = includeNotes != 0
        let text = markdown != 0 ? doc.markdown(includeNotes: notes) : doc.plainText(includeNotes: notes)
        return writeString(text, into: outUtf8)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_doc_replace_text_json")
public func swiftofficeDocReplaceTextJSON(
    _ doc: UnsafeMutableRawPointer?,
    _ replacementsJSONUtf8: UnsafePointer<CChar>?,
    _ outCount: UnsafeMutablePointer<Int32>?
) -> Int32 {
    if let outCount { outCount.pointee = 0 }
    guard let box = unwrapMutableBox(doc),
          let jsonText = decodeCString(replacementsJSONUtf8, label: "replacements_json_utf8") else {
        return StatusCode.invalidArg
    }
    do {
        let map = try SwiftOfficeCoreOps.parseReplacementsJSON(jsonText)
        let replaced = box.document.replaceText(map)
        box.document.recalculate()
        if let outCount { outCount.pointee = Int32(clamping: replaced) }
        return StatusCode.statusOK
    } catch {
        return recordFailure(error, fallback: StatusCode.invalidArg)
    }
}

@_cdecl("swiftoffice_replace_text_bytes")
public func swiftofficeReplaceTextBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ replacementsJSONUtf8: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?,
    _ outCount: UnsafeMutablePointer<Int32>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    if let outCount { outCount.pointee = 0 }
    guard let rawData = readInputSlice(bytes, len),
          let jsonText = decodeCString(replacementsJSONUtf8, label: "replacements_json_utf8") else {
        return StatusCode.invalidArg
    }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        let map = try SwiftOfficeCoreOps.parseReplacementsJSON(jsonText)
        var doc = try OfficeDocument(data: rawData, password: pwd)
        let replaced = doc.replaceText(map)
        doc.recalculate()
        if let outCount { outCount.pointee = Int32(clamping: replaced) }
        return writeBuffer(try doc.data(), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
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
    swiftofficeDocExport(doc, staticCString("pdf"), -1, 2.0, outBytes, outLen)
}

@_cdecl("swiftoffice_doc_export_svg")
public func swiftofficeDocExportSVG(
    _ doc: UnsafeRawPointer?,
    _ pageIndex: Int32,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard pageIndex >= 0 else { setLastError("Page index must be non-negative."); return StatusCode.invalidArg }
    return swiftofficeDocExport(doc, staticCString("svg"), pageIndex, 2.0, outBytes, outLen)
}

@_cdecl("swiftoffice_doc_export_png")
public func swiftofficeDocExportPNG(
    _ doc: UnsafeRawPointer?,
    _ pageIndex: Int32,
    _ scale: Double,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard pageIndex >= 0 else { setLastError("Page index must be non-negative."); return StatusCode.invalidArg }
    return swiftofficeDocExport(doc, staticCString("png"), pageIndex, scale, outBytes, outLen)
}

@_cdecl("swiftoffice_doc_export")
public func swiftofficeDocExport(
    _ doc: UnsafeRawPointer?,
    _ formatUtf8: UnsafePointer<CChar>?,
    _ pageIndex: Int32,
    _ scale: Double,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let box = unwrapBox(doc), let fmt = decodeCString(formatUtf8, label: "format_utf8") else {
        return StatusCode.invalidArg
    }
    do {
        let exported = try SwiftOfficeCoreOps.exportDocument(
            box.document,
            formatRaw: fmt,
            pageIndex: Int(pageIndex),
            scale: scale
        )
        return writeBuffer(exported, outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.renderFailure)
    }
}

@_cdecl("swiftoffice_export_bytes")
public func swiftofficeExportBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ formatUtf8: UnsafePointer<CChar>?,
    _ pageIndex: Int32,
    _ scale: Double,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let rawData = readInputSlice(bytes, len),
          let fmt = decodeCString(formatUtf8, label: "format_utf8") else {
        return StatusCode.invalidArg
    }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        let doc = try OfficeDocument(data: rawData, password: pwd)
        let exported = try SwiftOfficeCoreOps.exportDocument(doc, formatRaw: fmt, pageIndex: Int(pageIndex), scale: scale)
        return writeBuffer(exported, outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.renderFailure)
    }
}

@_cdecl("swiftoffice_doc_convert")
public func swiftofficeDocConvert(
    _ doc: UnsafeRawPointer?,
    _ targetFormatUtf8: UnsafePointer<CChar>?,
    _ outputPasswordOrNull: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let box = unwrapBox(doc),
          let targetFmt = decodeCString(targetFormatUtf8, label: "target_format_utf8") else {
        return StatusCode.invalidArg
    }
    guard case .success(let outPwd) = decodeOptionalCString(outputPasswordOrNull, label: "output_password") else {
        setLastError("Invalid UTF-8 in output_password.")
        return StatusCode.invalidArg
    }
    do {
        let converted = try box.document.convertData(to: targetFmt, password: outPwd)
        return writeBuffer(converted, outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_convert_bytes")
public func swiftofficeConvertBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ targetFormatUtf8: UnsafePointer<CChar>?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outputPasswordOrNull: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let rawData = readInputSlice(bytes, len),
          let targetFmt = decodeCString(targetFormatUtf8, label: "target_format_utf8") else {
        return StatusCode.invalidArg
    }
    guard case .success(let inPwd) = decodeOptionalCString(passwordOrNull, label: "password"),
          case .success(let outPwd) = decodeOptionalCString(outputPasswordOrNull, label: "output_password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        let doc = try OfficeDocument(data: rawData, password: inPwd)
        let converted = try doc.convertData(to: targetFmt, password: outPwd)
        return writeBuffer(converted, outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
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
    guard let box = unwrapBox(doc),
          case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        return StatusCode.invalidArg
    }
    do {
        return writeBuffer(try box.document.data(password: pwd), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
}

@_cdecl("swiftoffice_encrypt_bytes")
public func swiftofficeEncryptBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordUtf8: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let rawData = readInputSlice(bytes, len),
          let pwd = decodeCString(passwordUtf8, label: "password_utf8") else {
        return StatusCode.invalidArg
    }
    guard !pwd.isEmpty else {
        setLastError("Encryption password must not be empty.")
        return StatusCode.invalidArg
    }
    do {
        let doc = try OfficeDocument(data: rawData)
        return writeBuffer(try doc.data(password: pwd), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.encryptedFailure)
    }
}

@_cdecl("swiftoffice_decrypt_bytes")
public func swiftofficeDecryptBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordUtf8: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let rawData = readInputSlice(bytes, len),
          let pwd = decodeCString(passwordUtf8, label: "password_utf8") else {
        return StatusCode.invalidArg
    }
    do {
        let decrypted = try OOXMLCrypto.decrypt(rawData, password: pwd)
        _ = try OfficeDocument(data: decrypted)
        return writeBuffer(decrypted, outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.encryptedFailure)
    }
}

@_cdecl("swiftoffice_doc_sanitize_profile")
public func swiftofficeDocSanitizeProfile(
    _ doc: UnsafeMutableRawPointer?,
    _ profileUtf8: UnsafePointer<CChar>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outReportJSON else { setLastError("out_report_json is NULL."); return StatusCode.invalidArg }
    outReportJSON.pointee = nil
    guard let box = unwrapMutableBox(doc) else { return StatusCode.invalidArg }
    guard case .success(let profStr) = decodeOptionalCString(profileUtf8, label: "profile_utf8") else {
        setLastError("Invalid UTF-8 in profile_utf8.")
        return StatusCode.invalidArg
    }
    do {
        let opts = try SwiftOfficeCoreOps.parseSanitizeOptions(profStr)
        let report = box.document.sanitize(options: opts)
        return writeJSON(report, into: outReportJSON)
    } catch {
        return recordFailure(error, fallback: StatusCode.invalidArg)
    }
}

@_cdecl("swiftoffice_doc_sanitize")
public func swiftofficeDocSanitize(
    _ doc: UnsafeMutableRawPointer?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeDocSanitizeProfile(doc, staticCString("government"), outReportJSON)
}

@_cdecl("swiftoffice_sanitize_bytes")
public func swiftofficeSanitizeBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ profileUtf8: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outBytes, let outLen, let outReportJSON else {
        setLastError("NULL output pointer.")
        return StatusCode.invalidArg
    }
    outBytes.pointee = nil
    outLen.pointee = 0
    outReportJSON.pointee = nil
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password"),
          case .success(let profStr) = decodeOptionalCString(profileUtf8, label: "profile_utf8") else {
        setLastError("Invalid UTF-8 in string argument.")
        return StatusCode.invalidArg
    }
    do {
        let opts = try SwiftOfficeCoreOps.parseSanitizeOptions(profStr)
        var doc = try OfficeDocument(data: rawData, password: pwd, allowMacroAndTemplateVariants: opts.cleanRoomRebuild)
        let report = doc.sanitize(options: opts)
        let cleanBytes = try doc.data()
        let bufStatus = writeBuffer(cleanBytes, outBytes: outBytes, outLen: outLen)
        guard bufStatus == StatusCode.statusOK else { return bufStatus }
        let jsonStatus = writeJSON(report, into: outReportJSON)
        if jsonStatus != StatusCode.statusOK {
            if let allocated = outBytes.pointee { free(allocated) }
            outBytes.pointee = nil
            outLen.pointee = 0
        }
        return jsonStatus
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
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

@_cdecl("swiftoffice_diff_bytes_json")
public func swiftofficeDiffBytesJSON(
    _ lhsBytes: UnsafePointer<UInt8>?,
    _ lhsLen: UInt,
    _ rhsBytes: UnsafePointer<UInt8>?,
    _ rhsLen: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outDiffJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    guard let outDiffJSON else { setLastError("out_diff_json is NULL."); return StatusCode.invalidArg }
    outDiffJSON.pointee = nil
    guard let rawLHS = readInputSlice(lhsBytes, lhsLen, label: "lhs_bytes"),
          let rawRHS = readInputSlice(rhsBytes, rhsLen, label: "rhs_bytes") else {
        return StatusCode.invalidArg
    }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        let lhsDoc = try OfficeDocument(data: rawLHS, password: pwd)
        let rhsDoc = try OfficeDocument(data: rawRHS, password: pwd)
        return writeJSON(lhsDoc.diff(against: rhsDoc), into: outDiffJSON)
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

@_cdecl("swiftoffice_recalculate_bytes")
public func swiftofficeRecalculateBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    guard let outBytes, let outLen else { setLastError("NULL output pointer."); return StatusCode.invalidArg }
    outBytes.pointee = nil
    outLen.pointee = 0
    guard let rawData = readInputSlice(bytes, len) else { return StatusCode.invalidArg }
    guard case .success(let pwd) = decodeOptionalCString(passwordOrNull, label: "password") else {
        setLastError("Invalid UTF-8 in password.")
        return StatusCode.invalidArg
    }
    do {
        var doc = try OfficeDocument(data: rawData, password: pwd)
        guard case .spreadsheet = doc else {
            setLastError("Document is not an XLSX spreadsheet.")
            return StatusCode.invalidArg
        }
        doc.recalculate()
        return writeBuffer(try doc.data(), outBytes: outBytes, outLen: outLen)
    } catch {
        return recordFailure(error, fallback: StatusCode.parseFailure)
    }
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
