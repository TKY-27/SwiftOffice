import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

extension PPTBinaryImporter {
    var currentUserStream: Data? {
        if cfb.streamData(atPath: "PP97_DUALSTORAGE/PowerPoint Document") != nil {
            return cfb.streamData(atPath: "PP97_DUALSTORAGE/Current User")
        }
        return cfb.streamData(atPath: "Current User")
    }

    // HeadersFootersAtom flags enable the user date, header and footer CStrings respectively.
    func headersAndFooters(_ payload: Data) -> [String] {
        var pos = payload.startIndex
        var flags: UInt16 = 0
        var result: [String] = []
        while let record = Self.readRecordHeader(in: payload, pos: &pos) {
            if record.recType == 0x0FDA {
                flags = (try? BinaryCursor.uint16LE(record.body, at: 2)) ?? 0
            } else if record.recType == 0x0FBA {
                let slot = Int(record.verAndInst >> 4)
                let masks: [UInt16] = [0x05, 0x10, 0x20]
                if masks.indices.contains(slot), flags & masks[slot] == masks[slot] {
                    result.append(LegacyTextCodec.decodeUTF16LE(record.body))
                }
            }
        }
        return result
    }

    func readDocumentHeaders(_ header: RecordHeader, into collector: inout StreamCollector) {
        switch header.verAndInst >> 4 {
        case 3: collector.slideHeaders = headersAndFooters(header.body)
        case 4: collector.notesHeaders = headersAndFooters(header.body)
        default: break
        }
    }

    // OfficeArt groups marked fIsTable contain rectangular cells followed by zero-area border lines.
    // Irregular grids fall back to normal shape extraction so merged cells never lose text.
    func readTable(_ payload: Data, depth: Int) throws(OfficeError) -> TextBlock? {
        var pos = payload.startIndex
        guard let first = Self.readRecordHeader(in: payload, pos: &pos), first.recType == 0xF004 else { return nil }
        var cursor = first.body.startIndex
        var frame: OfficeFrame?
        var table = false
        while let record = Self.readRecordHeader(in: first.body, pos: &cursor) {
            if record.recType == 0xF010 { frame = decodeClientAnchor(record.body) }
            if record.recType == 0xF122 {
                var props = BinaryCursor(record.body)
                for _ in 0..<Int(record.verAndInst >> 4) {
                    guard let key = try? props.readUInt16LE(), let value = try? props.readUInt32LE() else { return nil }
                    if key & 0x3FFF == 0x039F, value & 1 != 0 { table = true }
                }
            }
        }
        guard table else { return nil }
        var cells: [Int32: [Int32: String]] = [:]
        var columns: Set<Int32> = []
        while let shape = Self.readRecordHeader(in: payload, pos: &pos) {
            guard shape.recType == 0xF004 else { return nil }
            cursor = shape.body.startIndex
            var anchor: Data?
            while let child = Self.readRecordHeader(in: shape.body, pos: &cursor) {
                if child.recType == 0xF00F { anchor = child.body }
            }
            guard let anchor, let x = try? BinaryCursor.int32LE(anchor, at: 0),
                  let y = try? BinaryCursor.int32LE(anchor, at: 4),
                  let right = try? BinaryCursor.int32LE(anchor, at: 8),
                  let bottom = try? BinaryCursor.int32LE(anchor, at: 12) else { return nil }
            var texts: [TextBlock] = []
            try extractDrawingTexts(in: shape.body, depth: depth + 1, frame: nil, inCell: true, into: &texts)
            guard !texts.contains(where: { $0.outlineIndex != nil }) else { return nil }
            if right <= x || bottom <= y {
                if !texts.isEmpty { return nil }
                continue
            }
            guard cells[y]?[x] == nil else { return nil }
            columns.insert(x)
            cells[y, default: [:]][x] = texts.map { cleanPPTText($0.text) }.joined(separator: "\n")
        }
        guard !cells.isEmpty, cells.values.allSatisfy({ $0.count == columns.count }) else { return nil }
        let xs = columns.sorted()
        let rows = cells.keys.sorted().map { y in xs.map { cells[y]?[$0] ?? "" } }
        let text = rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        return TextBlock(textType: 4, text: text, frame: frame, tableRows: rows)
    }
}
