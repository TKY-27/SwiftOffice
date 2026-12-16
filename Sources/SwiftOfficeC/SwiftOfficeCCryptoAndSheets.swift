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

// MARK: - C99 ABI Entry Points (Crypto, Sanitize CDR, Diff, Spreadsheet & Free)

@_cdecl("swiftoffice_doc_save_bytes")
public func swiftofficeDocSaveBytes(
    _ doc: UnsafeRawPointer?,
    _ passwordOrNull: UnsafePointer<CChar>?,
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
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let saved = try box.document.data(password: pwd)
            box.byteSize = saved.count
            return writeBuffer(saved, outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
}

@_cdecl("swiftoffice_encrypt_bytes_ex")
public func swiftofficeEncryptBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordUtf8: UnsafePointer<CChar>?,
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
            let pwd = try requireCString(passwordUtf8, label: "password_utf8")
            guard !pwd.isEmpty else {
                setLastError("Encryption password must not be empty.")
                return StatusCode.invalidArg
            }
            let doc = try OfficeDocument(
                data: rawData,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            return writeBuffer(try doc.data(password: pwd), outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.encryptedFailure)
        }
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
    swiftofficeEncryptBytesEx(bytes, len, passwordUtf8, 0, outBytes, outLen)
}

@_cdecl("swiftoffice_decrypt_bytes_ex")
public func swiftofficeDecryptBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordUtf8: UnsafePointer<CChar>?,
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
            let pwd = try requireCString(passwordUtf8, label: "password_utf8")
            let decrypted = try OOXMLCrypto.decrypt(rawData, password: pwd)
            _ = try OfficeDocument(
                data: decrypted,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
            return writeBuffer(decrypted, outBytes: outBytes, outLen: outLen)
        } catch {
            return recordFailure(error, fallback: StatusCode.encryptedFailure)
        }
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
    swiftofficeDecryptBytesEx(bytes, len, passwordUtf8, 0, outBytes, outLen)
}

@_cdecl("swiftoffice_doc_sanitize_profile")
public func swiftofficeDocSanitizeProfile(
    _ doc: UnsafeMutableRawPointer?,
    _ profileUtf8: UnsafePointer<CChar>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outReportJSON else {
            setLastError("out_report_json is NULL.")
            return StatusCode.invalidArg
        }
        outReportJSON.pointee = nil
        guard let box = unwrapMutableBox(doc) else { return StatusCode.invalidArg }
        do {
            let profStr = try optionalCString(profileUtf8, label: "profile_utf8")
            let opts = try SwiftOfficeCoreOps.parseSanitizeOptions(profStr)
            let report = box.document.sanitize(options: opts)
            return writeJSON(report, into: outReportJSON)
        } catch {
            return recordFailure(error, fallback: StatusCode.invalidArg)
        }
    }
}

@_cdecl("swiftoffice_doc_sanitize")
public func swiftofficeDocSanitize(
    _ doc: UnsafeMutableRawPointer?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    swiftofficeDocSanitizeProfile(doc, staticCString("government"), outReportJSON)
}

@_cdecl("swiftoffice_sanitize_bytes_ex")
public func swiftofficeSanitizeBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ profileUtf8: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?,
    _ outReportJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outBytes, let outLen, let outReportJSON else {
            setLastError("NULL output pointer.")
            return StatusCode.invalidArg
        }
        outBytes.pointee = nil
        outLen.pointee = 0
        outReportJSON.pointee = nil
        do {
            let rawData = try readInputSlice(bytes, len)
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let profStr = try optionalCString(profileUtf8, label: "profile_utf8")
            let opts = try SwiftOfficeCoreOps.parseSanitizeOptions(profStr)
            var doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: (allowMacros != 0) || opts.cleanRoomRebuild
            )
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
    swiftofficeSanitizeBytesEx(
        bytes, len, passwordOrNull, profileUtf8, 0, outBytes, outLen, outReportJSON
    )
}

@_cdecl("swiftoffice_doc_diff_json")
public func swiftofficeDocDiffJSON(
    _ lhs: UnsafeRawPointer?,
    _ rhs: UnsafeRawPointer?,
    _ outDiffJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outDiffJSON else {
            setLastError("out_diff_json is NULL.")
            return StatusCode.invalidArg
        }
        outDiffJSON.pointee = nil
        guard let lhsBox = unwrapBox(lhs), let rhsBox = unwrapBox(rhs) else {
            return StatusCode.invalidArg
        }
        return writeJSON(lhsBox.document.diff(against: rhsBox.document), into: outDiffJSON)
    }
}

@_cdecl("swiftoffice_diff_bytes_json_ex")
public func swiftofficeDiffBytesJSONEx(
    _ lhsBytes: UnsafePointer<UInt8>?,
    _ lhsLen: UInt,
    _ rhsBytes: UnsafePointer<UInt8>?,
    _ rhsLen: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ allowMacros: Int32,
    _ outDiffJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outDiffJSON else {
            setLastError("out_diff_json is NULL.")
            return StatusCode.invalidArg
        }
        outDiffJSON.pointee = nil
        do {
            let rawLHS = try readInputSlice(lhsBytes, lhsLen, label: "lhs_bytes")
            let rawRHS = try readInputSlice(rhsBytes, rhsLen, label: "rhs_bytes")
            let pwd = try optionalCString(passwordOrNull, label: "password")
            let permitMacros = allowMacros != 0
            let lhsDoc = try OfficeDocument(data: rawLHS, password: pwd, allowMacroAndTemplateVariants: permitMacros)
            let rhsDoc = try OfficeDocument(data: rawRHS, password: pwd, allowMacroAndTemplateVariants: permitMacros)
            return writeJSON(lhsDoc.diff(against: rhsDoc), into: outDiffJSON)
        } catch {
            return recordFailure(error, fallback: StatusCode.parseFailure)
        }
    }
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
    swiftofficeDiffBytesJSONEx(lhsBytes, lhsLen, rhsBytes, rhsLen, passwordOrNull, 0, outDiffJSON)
}

@_cdecl("swiftoffice_xlsx_recalculate")
public func swiftofficeXLSXRecalculate(_ doc: UnsafeMutableRawPointer?) -> Int32 {
    withCEntryPoint {
        guard let box = unwrapMutableBox(doc) else { return StatusCode.invalidArg }
        guard case .spreadsheet(var workbook) = box.document else {
            setLastError("Document is not an XLSX spreadsheet.")
            return StatusCode.invalidArg
        }
        workbook.recalculate()
        box.document = .spreadsheet(workbook)
        return StatusCode.statusOK
    }
}

@_cdecl("swiftoffice_recalculate_bytes_ex")
public func swiftofficeRecalculateBytesEx(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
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
            let pwd = try optionalCString(passwordOrNull, label: "password")
            var doc = try OfficeDocument(
                data: rawData,
                password: pwd,
                allowMacroAndTemplateVariants: allowMacros != 0
            )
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
}

@_cdecl("swiftoffice_recalculate_bytes")
public func swiftofficeRecalculateBytes(
    _ bytes: UnsafePointer<UInt8>?,
    _ len: UInt,
    _ passwordOrNull: UnsafePointer<CChar>?,
    _ outBytes: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    _ outLen: UnsafeMutablePointer<UInt>?
) -> Int32 {
    swiftofficeRecalculateBytesEx(bytes, len, passwordOrNull, 0, outBytes, outLen)
}

@_cdecl("swiftoffice_xlsx_get_cell_text")
public func swiftofficeXLSXGetCellText(
    _ doc: UnsafeRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ outUtf8: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int32 {
    withCEntryPoint {
        guard let outUtf8 else {
            setLastError("out_utf8 is NULL.")
            return StatusCode.invalidArg
        }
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
            guard let cell = workbook.sheets[idx].cells[addr] else {
                return writeString("", into: outUtf8)
            }
            let formatted = SpreadsheetFormat.format(cell, epoch1904: workbook.uses1904DateSystem).text
            return writeString(formatted, into: outUtf8)
        } catch {
            return recordFailure(error, fallback: StatusCode.invalidArg)
        }
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_text")
public func swiftofficeXLSXSetCellText(
    _ doc: UnsafeMutableRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ utf8Value: UnsafePointer<CChar>?
) -> Int32 {
    withCEntryPoint {
        guard let val = decodeCString(utf8Value, label: "utf8_value") else { return StatusCode.invalidArg }
        return updateWorksheetCell(doc: doc, sheetIndex: sheetIndex, cellA1: cellA1, cell: Cell(.text(val)))
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_number")
public func swiftofficeXLSXSetCellNumber(
    _ doc: UnsafeMutableRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ value: Double
) -> Int32 {
    withCEntryPoint {
        guard value.isFinite else {
            setLastError("Number must be finite.")
            return StatusCode.invalidArg
        }
        return updateWorksheetCell(doc: doc, sheetIndex: sheetIndex, cellA1: cellA1, cell: Cell(.number(value)))
    }
}

@_cdecl("swiftoffice_xlsx_set_cell_formula")
public func swiftofficeXLSXSetCellFormula(
    _ doc: UnsafeMutableRawPointer?,
    _ sheetIndex: Int32,
    _ cellA1: UnsafePointer<CChar>?,
    _ formula: UnsafePointer<CChar>?
) -> Int32 {
    withCEntryPoint {
        guard let raw = decodeCString(formula, label: "formula") else { return StatusCode.invalidArg }
        let expr = raw.hasPrefix("=") ? String(raw.dropFirst()) : raw
        return updateWorksheetCell(doc: doc, sheetIndex: sheetIndex, cellA1: cellA1, cell: Cell(.blank, formula: expr))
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
