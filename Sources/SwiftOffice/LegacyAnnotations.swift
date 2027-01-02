import Foundation
import SwiftOfficeCore

struct LegacyAnnotations {
    struct Entry {
        let position: Int
        let range: Range<Int>
        let author: String
        let initials: String?
    }
    var entries: [Entry] = []

    init(
        marks: Data, positions: [Int], owners: Data, story: Range<Int>, limits: SecurityLimits, report: ConversionIssues
    ) throws(OfficeError) {
        // [MS-DOC] PlcfandRef has n+1 character positions followed by n 30-byte ATRDPre10 records.
        let count = max(0, marks.count - 4) / 34
        guard count > 0, count < positions.count else { report.dropped("Comments"); return }
        guard count <= limits.maxXMLNodeCount else { throw .limitExceeded("Too many DOC comments") }
        var names: [String] = []
        var reader = BinaryCursor(owners)
        // GrpXstAtnOwners is a sequence of length-prefixed UTF-16 names.
        while reader.hasBytes(2) {
            guard names.count < limits.maxXMLNodeCount else { throw .limitExceeded("Too many DOC comment authors") }
            guard let length = try? reader.readUInt16LE(), let name = try? reader.readSlice(Int(length) * 2) else {
                report.dropped("Comment authors")
                break
            }
            names.append(LegacyTextCodec.decodeUTF16LE(name))
        }
        let base = (count + 1) * 4
        for index in 0..<count {
            let start = positions[index], end = positions[index + 1]
            guard start >= 0, start <= end, end <= story.count else { report.dropped("Comments"); continue }
            let offset = base + index * 30
            let length = min(9, Int(try BinaryCursor.uint16LE(marks, at: offset)))
            let initials = LegacyTextCodec.decodeUTF16LE(try BinaryCursor.slice(marks, at: offset + 2, length: 2 * length))
            let owner = Int(try BinaryCursor.uint16LE(marks, at: offset + 20))
            if !names.indices.contains(owner) { report.dropped("Comment authors") }
            entries.append(Entry(
                position: Int(try BinaryCursor.int32LE(marks, at: index * 4)),
                range: (story.lowerBound + start)..<(story.lowerBound + end),
                author: names.indices.contains(owner) ? names[owner] : "", initials: initials.isEmpty ? nil : initials
            ))
        }
    }
}
