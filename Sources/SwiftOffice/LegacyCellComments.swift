import Foundation
import SwiftOfficeCore
import SwiftXLSX

// [MS-XLS] Note links a cell to an Obj by id. The TxO immediately following that Obj holds its text.
struct BIFFCellComments {
    var currentID: UInt16?
    var texts: [UInt16: String] = [:]
    var notes: [(CellAddress, UInt16, String)] = []

    mutating func read(
        _ type: UInt16, _ payload: Data, cursor: inout BinaryCursor, limits: SecurityLimits, report: ConversionIssues
    ) throws(OfficeError) {
        do {
            try decode(type, payload, cursor: &cursor, limits: limits, report: report)
        } catch {
            if case .limitExceeded = error { throw error }
            report.dropped("Cell notes")
        }
    }

    private mutating func decode(
        _ type: UInt16, _ payload: Data, cursor: inout BinaryCursor, limits: SecurityLimits, report: ConversionIssues
    ) throws(OfficeError) {
        var reader = BinaryCursor(payload)
        switch type {
        case 0x005D:
            currentID = nil
            guard payload.count >= 8, try reader.readUInt16LE() == 0x15 else { return }
            try reader.skip(2)
            // [MS-XLS] FtCmo.ot distinguishes a note from a picture, chart or control.
            switch try reader.readUInt16LE() {
            case 0x19: currentID = try reader.readUInt16LE()
            case 0x08: report.dropped("Pictures or embedded objects")
            case 0x05: report.dropped("Charts")
            case 0x00, 0x01, 0x02, 0x03, 0x04, 0x06, 0x09: report.dropped("Drawing shapes")
            default: report.dropped("Worksheet controls")
            }
        case 0x01B6:
            guard let id = currentID else { return }
            currentID = nil
            guard payload.count >= 12 else { report.dropped("Cell notes"); return }
            try reader.skip(10)
            let count = Int(try reader.readUInt16LE())
            guard texts.count < limits.maxXMLNodeCount else { throw .limitExceeded("Too many XLS note texts") }
            if count == 0 { texts[id] = ""; return }
            // TxO characters start in Continue, with a new compression flag in each segment.
            var records = cursor
            let segments = try BIFFSpec.collectContinueSegments(first: Data(), cursor: &records, limits: limits)
            cursor = records
            var text = BIFFSegmentedReader(segments: segments, codePage: 1200)
            var wide = false
            texts[id] = try text.decodeSplitCharacters(charCount: count, isUTF16: &wide)
        case 0x001C:
            guard payload.count >= 11 else { report.dropped("Cell notes"); return }
            guard notes.count < limits.maxXMLNodeCount else { throw .limitExceeded("Too many XLS notes") }
            let row = Int(try reader.readUInt16LE()) + 1
            let column = Int(try reader.readUInt16LE()) + 1
            try reader.skip(2)
            let id = try reader.readUInt16LE()
            let author = try reader.readSlice(reader.remaining)
            var name = BIFFSegmentedReader(segments: [author], codePage: 1200)
            guard let address = try? CellAddress(row: row, column: column) else { throw .damaged("Invalid XLS note address") }
            notes.append((address, id, try name.readXLUnicodeRichExtendedString()))
        default: break
        }
    }

    func apply(to sheet: inout Worksheet, report: ConversionIssues) {
        for (address, id, author) in notes {
            guard let text = texts[id] else { report.dropped("Cell notes"); continue }
            sheet.comments[address] = CellComment(author: author, text: text)
        }
    }
}

extension XLSBWorkbookImporter {
    func readObjects(_ path: String, into sheet: inout Worksheet, report: ConversionIssues) throws(OfficeError) {
        for rel in package.relationships(for: path) {
            switch rel.type.split(separator: "/").last {
            case "comments":
                do {
                    guard let target = OPCPackage.resolveInternalTarget(of: rel, relativeTo: path),
                          let data = try package.partData(target, limits: limits) else {
                        report.dropped("Cell notes")
                        continue
                    }
                    try readComments(data, into: &sheet, report: report)
                } catch {
                    // A broken record header leaves no reliable boundary for the rest of this optional part.
                    if case .limitExceeded = error { throw error }
                    report.dropped("Cell notes")
                }
            case "drawing": report.dropped("Worksheet drawings")
            case "pivotTable": report.dropped("Pivot tables")
            case "oleObject", "package": report.dropped("Embedded objects")
            case "table": report.dropped("Table definitions")
            case "threadedComment": report.dropped("Threaded comments")
            default: break
            }
        }
    }

    private func readComments(_ data: Data, into sheet: inout Worksheet, report: ConversionIssues) throws(OfficeError) {
        var stream = XLSBStreamReader(data)
        var authors: [String] = []
        var pending: (CellAddress, String)?
        while let record = try stream.nextRecord() {
            do throws(OfficeError) {
                var reader = BinaryCursor(record.payload)
                switch record.recordID {
                case 632: // [MS-XLSB] BrtCommentAuthor
                    guard authors.count < limits.maxXMLNodeCount else { throw .limitExceeded("Too many XLSB note authors") }
                    authors.append(try XLSBStreamReader.readWideString(&reader))
                case 635: // BrtBeginComment contains an author index followed by an UncheckedRfX.
                    let index = Int(try reader.readInt32LE())
                    let row = try BIFFSpec.validatedRow(Int(try reader.readInt32LE()), label: "BrtBeginComment")
                    try reader.skip(4)
                    let col = try BIFFSpec.validatedColumn(Int(try reader.readInt32LE()), label: "BrtBeginComment")
                    if !authors.indices.contains(index) { report.dropped("Cell note authors") }
                    guard let address = try? CellAddress(row: row, column: col) else { throw .damaged("Invalid XLSB note address") }
                    guard sheet.comments.count < limits.maxXMLNodeCount else { throw .limitExceeded("Too many XLSB notes") }
                    pending = (address, authors.indices.contains(index) ? authors[index] : "")
                case 637: // BrtCommentText is a RichStr, with the plain text before the formatting runs.
                    guard let (address, author) = pending else { report.dropped("Cell notes"); continue }
                    try reader.skip(1)
                    sheet.comments[address] = CellComment(author: author, text: try XLSBStreamReader.readWideString(&reader))
                    pending = nil
                case 636:
                    if let (address, author) = pending { sheet.comments[address] = CellComment(author: author, text: "") }
                    pending = nil
                default: break
                }
            } catch {
                if case .limitExceeded = error { throw error }
                if record.recordID == 632 {
                    // The following author indices must not shift when an author name is damaged.
                    authors.append("")
                    report.dropped("Cell note authors")
                } else {
                    pending = nil
                    report.dropped("Cell notes")
                }
            }
        }
    }
}
