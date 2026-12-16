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

// MARK: - C99 ABI Entry Points (Lifecycle, Inspection, Validation, Text & Export)

@_cdecl("swiftoffice_version")
public func swiftofficeVersion() -> UnsafePointer<CChar>? {
    staticCString("1.0.0")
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

@_cdecl("swiftoffice_doc_open_bytes_ex")
public func swiftofficeDocOpenBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    withCEntryPoint {
        guard let outDoc else {
            setLastError("out_doc is NULL.")
            return StatusCode.invalidArg
        }
        outDoc.pointee = nil
        do {
            let rawData = try readInputSlice(bytes, len)
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            outDoc.pointee = Unmanaged.passRetained(DocumentBox(doc, byteSize: rawData.count)).toOpaque()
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

@_cdecl("swiftoffice_doc_open_file_ex")
public func swiftofficeDocOpenFileEx(
    _ path: UnsafePointer<CChar>?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    withCEntryPoint {
        guard let outDoc else {
            setLastError("out_doc is NULL.")
            return StatusCode.invalidArg
        }
        outDoc.pointee = nil
        do {
            let filePath = try requireCString(path, label: "path")
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let url = URL(fileURLWithPath: filePath)
            let rawData = try SecurityLimits.standard.readLocalFile(url)
            let doc = try OfficeDocument(
                data: rawData,
                sourceURL: url,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            outDoc.pointee = Unmanaged.passRetained(DocumentBox(doc, byteSize: rawData.count)).toOpaque()
            return StatusCode.statusOK
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_doc_open_file")
public func swiftofficeDocOpenFile(
    _ path: UnsafePointer<CChar>?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outDoc: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32 {
    swiftofficeDocOpenFileEx(path, passwordOrNull, 0, outDoc)
}

@_cdecl("swiftoffice_doc_close")
public func swiftofficeDocClose(_ doc: UnsafeMutableRawPointer?) {
    withCEntryPoint {
        guard let doc else { return }
        Unmanaged<DocumentBox>.fromOpaque(doc).release()
    }
}

@_cdecl("swiftoffice_doc_format")
public func swiftofficeDocFormat(_ doc: UnsafeRawPointer?) -> UnsafePointer<CChar>? {
    withCEntryPoint {
        guard let box = unwrapBox(doc) else { return nil }
        switch box.document.format {
        case .docx: return staticCString("docx")
        case .xlsx: return staticCString("xlsx")
        case .pptx: return staticCString("pptx")
        }
    }
}

@_cdecl("swiftoffice_detect_format_bytes_ex")
public func swiftofficeDetectFormatBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outFormatUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outFormatUtf8 else {
            setLastError("out_format_utf8 is NULL.")
            return StatusCode.invalidArg
        }
        outFormatUtf8.pointee = nil
        do {
            let rawData = try readInputSlice(bytes, len)
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let detected = try SwiftOfficeCoreOps.detectFormat(
                data: rawData,
                password: pwd,
                allowMacros: allowMacros != 0
            )
            return writeString(detected, into: outFormatUtf8)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_detect_format_bytes")
public func swiftofficeDetectFormatBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outFormatUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeDetectFormatBytesEx(bytes, len, passwordOrNull, 1, outFormatUtf8)
}

@_cdecl("swiftoffice_inspect_bytes_json_ex")
public func swiftofficeInspectBytesJSONEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        _ = allowMacros
        guard let outReportJSON else {
            setLastError("out_report_json is NULL.")
            return StatusCode.invalidArg
        }
        outReportJSON.pointee = nil
        do {
            let rawData = try readInputSlice(bytes, len)
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let report = try OfficeDocument.inspect(data: rawData, password: pwd)
            return writeJSON(report, into: outReportJSON)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_inspect_bytes_json")
public func swiftofficeInspectBytesJSON(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeInspectBytesJSONEx(bytes, len, nil, 0, outReportJSON)
}

@_cdecl("swiftoffice_inspect_file_json_ex")
public func swiftofficeInspectFileJSONEx(
    _ path: UnsafePointer<CChar>?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        _ = allowMacros
        guard let outReportJSON else {
            setLastError("out_report_json is NULL.")
            return StatusCode.invalidArg
        }
        outReportJSON.pointee = nil
        do {
            let filePath = try requireCString(path, label: "path")
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let rawData = try SecurityLimits.standard.readLocalFile(URL(fileURLWithPath: filePath))
            let report = try OfficeDocument.inspect(data: rawData, password: pwd)
            return writeJSON(report, into: outReportJSON)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_inspect_file_json")
public func swiftofficeInspectFileJSON(
    _ path: UnsafePointer<CChar>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeInspectFileJSONEx(path, nil, 0, outReportJSON)
}

@_cdecl("swiftoffice_doc_summary_json")
public func swiftofficeDocSummaryJSON(
    _ doc: UnsafeRawPointer?,
    _ outSummaryJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outSummaryJSON else {
            setLastError("out_summary_json is NULL.")
            return StatusCode.invalidArg
        }
        outSummaryJSON.pointee = nil
        guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
        do {
            return writeString(
                try SwiftOfficeCoreOps.summaryJSON(for: box.document, byteSize: box.byteSize),
                into: outSummaryJSON
            )
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_doc_validate_json")
public func swiftofficeDocValidateJSON(
    _ doc: UnsafeRawPointer?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outReportJSON else {
            setLastError("out_report_json is NULL.")
            return StatusCode.invalidArg
        }
        outReportJSON.pointee = nil
        guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
        do {
            return writeString(try SwiftOfficeCoreOps.validateJSON(for: box.document), into: outReportJSON)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_validate_bytes_json_ex")
public func swiftofficeValidateBytesJSONEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outReportJSON else {
            setLastError("out_report_json is NULL.")
            return StatusCode.invalidArg
        }
        outReportJSON.pointee = nil
        do {
            let rawData = try readInputSlice(bytes, len)
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            return writeString(try SwiftOfficeCoreOps.validateJSON(for: doc), into: outReportJSON)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_validate_bytes_json")
public func swiftofficeValidateBytesJSON(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeValidateBytesJSONEx(bytes, len, passwordOrNull, 0, outReportJSON)
}

@_cdecl("swiftoffice_doc_extract_text")
public func swiftofficeDocExtractText(
    _ doc: UnsafeRawPointer?,
    _ outUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outUtf8 else {
            setLastError("out_utf8 is NULL.")
            return StatusCode.invalidArg
        }
        outUtf8.pointee = nil
        guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
        return writeString(box.document.plainText(includeNotes: true), into: outUtf8)
    }
}

@_cdecl("swiftoffice_extract_text_bytes_ex")
public func swiftofficeExtractTextBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ markdown: Int32,
    _ includeNotes: Int32,
    _ allowMacros: Int32,
    _ outUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outUtf8 else {
            setLastError("out_utf8 is NULL.")
            return StatusCode.invalidArg
        }
        outUtf8.pointee = nil
        do {
            let rawData = try readInputSlice(bytes, len)
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            let notes = includeNotes != 0
            let text = markdown != 0 ? doc.markdown(includeNotes: notes) : doc.plainText(includeNotes: notes)
            return writeString(text, into: outUtf8)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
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
    swiftofficeExtractTextBytesEx(bytes, len, passwordOrNull, markdown, includeNotes, 0, outUtf8)
}

@_cdecl("swiftoffice_doc_replace_text_json")
public func swiftofficeDocReplaceTextJSON(
    _ doc: UnsafeMutableRawPointer?,
    _ replacementsJSONUtf8: UnsafePointer<CChar>?,
    _ outCount: UnsafeMutablePointer<Int32>?
) -> Int32 {
    withCEntryPoint {
        if let outCount { outCount.pointee = 0 }
        guard let box = unwrapMutableBox(doc) else { return StatusCode.invalidArg }
        do {
            let jsonText = try requireCString(replacementsJSONUtf8, label: "replacements_json_utf8")
            let map = try SwiftOfficeCoreOps.parseReplacementsJSON(jsonText)
            let replaced = box.document.replaceText(map)
            box.document.recalculate()
            if let outCount { outCount.pointee = Int32(clamping: replaced) }
            return StatusCode.statusOK
        } catch {
            return recordFailure(error, fallback: StatusCode.invalidArg)
        }
    }
}

@_cdecl("swiftoffice_replace_text_bytes_ex")
public func swiftofficeReplaceTextBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ replacementsJSONUtf8: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?,
    _ outCount: UnsafeMutablePointer<Int32>?
) -> Int32 {
    withCEntryPoint {
        guard let outBytes, let outLen else {
            setLastError("NULL output pointer.")
            return StatusCode.invalidArg
        }
        outBytes.pointee = nil
        outLen.pointee = 0
        if let outCount { outCount.pointee = 0 }
        do {
            let rawData = try readInputSlice(bytes, len)
            let jsonText = try requireCString(replacementsJSONUtf8, label: "replacements_json_utf8")
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let map = try SwiftOfficeCoreOps.parseReplacementsJSON(jsonText)
            var doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            let replaced = doc.replaceText(map)
            doc.recalculate()
            if let outCount { outCount.pointee = Int32(clamping: replaced) }
            return writeBuffer(try doc.data(), outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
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
    swiftofficeReplaceTextBytesEx(
        bytes, len, passwordOrNull, replacementsJSONUtf8, 0, outBytes, outLen, outCount
    )
}

@_cdecl("swiftoffice_doc_page_count")
public func swiftofficeDocPageCount(_ doc: UnsafeRawPointer?) -> Int32 {
    withCEntryPoint {
        guard let box = unwrapBox(doc) else { return -1 }
        do {
            return Int32(try box.document.pages().count)
        } catch {
            _ = recordFailure(error, fallback: StatusCode.renderFailure)
            return -1
        }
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
    guard pageIndex >= 0 else {
        setLastError("Page index must be non-negative.")
        return StatusCode.invalidArg
    }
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
    guard pageIndex >= 0 else {
        setLastError("Page index must be non-negative.")
        return StatusCode.invalidArg
    }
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
    withCEntryPoint {
        guard let outBytes, let outLen else {
            setLastError("NULL output pointer.")
            return StatusCode.invalidArg
        }
        outBytes.pointee = nil
        outLen.pointee = 0
        guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
        do {
            let fmt = try requireCString(formatUtf8, label: "format_utf8")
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
}

@_cdecl("swiftoffice_export_bytes_ex")
public func swiftofficeExportBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ formatUtf8: UnsafePointer<CChar>?,
    _ pageIndex: Int32,
    _ scale: Double,
    _ allowMacros: Int32,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    withCEntryPoint {
        guard let outBytes, let outLen else {
            setLastError("NULL output pointer.")
            return StatusCode.invalidArg
        }
        outBytes.pointee = nil
        outLen.pointee = 0
        do {
            let rawData = try readInputSlice(bytes, len)
            let fmt = try requireCString(formatUtf8, label: "format_utf8")
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            let exported = try SwiftOfficeCoreOps.exportDocument(
                doc,
                formatRaw: fmt,
                pageIndex: Int(pageIndex),
                scale: scale
            )
            return writeBuffer(exported, outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.renderFailure)
        }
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
    swiftofficeExportBytesEx(bytes, len, passwordOrNull, formatUtf8, pageIndex, scale, 0, outBytes, outLen)
}

@_cdecl("swiftoffice_doc_convert")
public func swiftofficeDocConvert(
    _ doc: UnsafeRawPointer?,
    _ targetFormatUtf8: UnsafePointer<CChar>?,
    _ outputPasswordOrNull: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    withCEntryPoint {
        guard let outBytes, let outLen else {
            setLastError("NULL output pointer.")
            return StatusCode.invalidArg
        }
        outBytes.pointee = nil
        outLen.pointee = 0
        guard let box = unwrapBox(doc) else { return StatusCode.invalidArg }
        do {
            let targetFmt = try requireCString(targetFormatUtf8, label: "target_format_utf8")
            let outPwd = try optionalCString(outputPasswordOrNull, label: "output_password")
            let converted = try box.document.convertData(to: targetFmt, password: outPwd)
            return writeBuffer(converted, outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_convert_bytes_ex")
public func swiftofficeConvertBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ targetFormatUtf8: UnsafePointer<CChar>?,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outputPasswordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    withCEntryPoint {
        guard let outBytes, let outLen else {
            setLastError("NULL output pointer.")
            return StatusCode.invalidArg
        }
        outBytes.pointee = nil
        outLen.pointee = 0
        do {
            let rawData = try readInputSlice(bytes, len)
            let targetFmt = try requireCString(targetFormatUtf8, label: "target_format_utf8")
            let inPwd = try optionalCString(passwordOrNull, label: "password")
            let outPwd = try optionalCString(outputPasswordOrNull, label: "output_password")
            let doc = try OfficeDocument(
                data: rawData,
                password: inPwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            let converted = try doc.convertData(to: targetFmt, password: outPwd)
            return writeBuffer(converted, outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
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
    swiftofficeConvertBytesEx(
        bytes, len, targetFormatUtf8, passwordOrNull, outputPasswordOrNull, 0, outBytes, outLen
    )
}
