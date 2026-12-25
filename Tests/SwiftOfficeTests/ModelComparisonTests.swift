import Foundation
import Testing
import SwiftOfficeRender
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftXLSX

private struct Vectors: Decodable {
    struct Replacement: Decodable {
        let mapping: [String: String]
        let text, result: String
        let count: Int
    }

    struct Difference: Decodable {
        let a, b: String
        let common: Int
    }

    struct Directory: Decodable {
        let bytes, count: Int
        let slots: [[Int]]
    }

    let templates: [Replacement]
    let zip_cases: [[UInt64]]
    let ordering: [[String]]
    let difat_cases: [Directory]
    let diffs: [Difference]
    let shifts, days, coupons, emu: [[Int]]
}

@Suite struct ModelComparisonTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTOFFICE_VECTORS"] != nil))
    func compareModels() throws {
        let path = try #require(ProcessInfo.processInfo.environment["SWIFTOFFICE_VECTORS"])
        let url = URL(fileURLWithPath: path)
        let cases = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        for item in cases.templates {
            let actual = TemplateReplacementPlan(item.mapping).apply(to: item.text)
            try #require(actual.result == item.result && actual.count == item.count, "\(item)")
        }
        for item in cases.zip_cases { try checkZIP(item) }
        for pair in cases.ordering {
            var container = CFBContainer()
            for name in pair.prefix(2) { container.setStream(Data(), atPath: name) }
            let names = container.rootEntryNames
            let order = names.count == 1 ? "=" : names.first == pair[0] ? "<" : ">"
            try #require(order == pair[2], "\(pair)")
        }
        for item in cases.difat_cases { try checkDIFAT(item) }
        for item in cases.diffs { try checkDiff(Array(item.a), Array(item.b), common: item.common) }
        // Force the two paths beyond the 512-edit trace budget, with and without a unique anchor.
        for marker in ["", "X"] {
            let a = String(repeating: "a", count: 350)
            let b = String(repeating: "b", count: 350)
            try checkDiff(Array(a + marker + a), Array(b + marker + b), common: nil)
        }
        for row in cases.shifts { try checkShift(row) }
        for row in cases.days { try checkDays(row) }
        for row in cases.coupons { try checkCoupons(row) }
        for row in cases.emu {
            let length = Length(emu: Int64(row[0])) * row[1]
            try #require(length.emu == Int64(row[2]), "\(row)")
        }
        try checkCalendarAndColumns()
        try Data().write(to: url.deletingPathExtension().appendingPathExtension("checked"))
    }

    private func checkZIP(_ row: [UInt64]) throws {
        var field: [UInt8] = [1, 0, UInt8((row.count - 6) * 8), 0]
        for value in row.dropFirst(6) {
            withUnsafeBytes(of: value.littleEndian) { field.append(contentsOf: $0) }
        }
        let result = try field.withUnsafeBytes { raw in
            try ZIPArchive.resolveZIP64ExtraField(
                raw, offset: 0, length: raw.count, uncompSize32: UInt32(row[3]),
                compSize32: UInt32(row[4]), localOffset32: UInt32(row[5]), diskStart16: 0
            )
        }
        try #require([result.uncompSize, result.compSize, result.localOffset] == Array(row.prefix(3)), "\(row)")
    }

    private func checkDIFAT(_ item: Vectors.Directory) throws {
        var container = CFBContainer()
        container.setStream(Data(repeating: 7, count: item.bytes), atPath: "payload")
        let data = try container.serialize()
        func word(_ offset: Int) -> Int64 {
            data.withUnsafeBytes { Int64(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
        }
        try #require(word(44) == item.slots.count)
        try #require(word(72) == item.count)
        let fat = 1 + item.bytes / 512
        let first = fat + item.slots.count
        try #require(word(68) == (item.count == 0 ? 0xFFFF_FFFE : Int64(first)))
        for (index, slot) in item.slots.enumerated() {
            let base = slot[0] < 0 ? 76 : (first + slot[0] + 1) * 512
            try #require(word(base + slot[1] * 4) == fat + index)
        }
        for sector in 0..<item.count {
            let next = sector + 1 == item.count ? 0xFFFF_FFFE : Int64(first + sector + 1)
            try #require(word((first + sector + 1) * 512 + 508) == next)
        }
    }

    private func checkDiff(_ a: [Character], _ b: [Character], common: Int?) throws {
        var i = 0, j = 0, matches = 0
        for step in MyersLCS.align(a, b) {
            switch step {
            case .equal(let x, let y):
                try #require(x == i && y == j && a.indices.contains(i) && b.indices.contains(j))
                try #require(a[i] == b[j])
                i += 1
                j += 1
                matches += 1
            case .insert(let y):
                try #require(y == j && b.indices.contains(j))
                j += 1
            case .delete(let x):
                try #require(x == i && a.indices.contains(i))
                i += 1
            }
        }
        try #require(i == a.count && j == b.count)
        if let common { try #require(matches == common, "\(a) -> \(b)") }
    }

    private func checkShift(_ v: [Int]) throws {
        let anchor = try CellAddress(row: v[1], column: v[0])
        let target = try CellAddress(row: v[3], column: v[2])
        func cell(_ column: Int, _ row: Int) -> String {
            if column == 0 || row == 0 { return "#REF!" }
            return (v[6] == 1 ? "$" : "") + CellAddress.columnName(for: column) + (v[7] == 1 ? "$" : "") + String(row)
        }
        let shifted = SpreadsheetXML.shiftSharedFormula(cell(v[4], v[5]), from: anchor, to: target)
        try #require(shifted == cell(v[8], v[9]), "\(v)")
    }

    private func checkDays(_ v: [Int]) throws {
        let nasd = try FixedIncomeDayCount.days360NASD(startSerial: v[1], endSerial: v[2], uses1904: v[0] == 1)
        let euro = try FixedIncomeDayCount.days360(startSerial: v[1], endSerial: v[2], european: true, uses1904: v[0] == 1)
        try #require(nasd == v[3] && euro == v[5], "\(v)")
        for basis in [2, 3] {
            let fraction = try FixedIncomeDayCount.yearFrac(startSerial: v[1], endSerial: v[2], basis: basis, uses1904: v[0] == 1)
            try #require(fraction == Double(v[4]) / (basis == 2 ? 360.0 : 365.0), "\(v), basis \(basis)")
        }
    }

    private func checkCoupons(_ v: [Int]) throws {
        let freq = Double(v[3])
        for basis in 0...4 {
            let c = try FixedIncomeDayCount.couponSchedule(
                settlement: v[1], maturity: v[2], frequency: v[3], basis: basis, uses1904: v[0] == 1
            )
            try #require([c.count, c.pcdSerial, c.ncdSerial] == Array(v[4...6]), "\(v)")
            let before = Double(basis == 0 ? v[7] : basis == 4 ? v[9] : v[8])
            let period = basis == 1 ? Double(v[6] - v[5]) : (basis == 3 ? 365.0 : 360.0) / freq
            let remaining = basis == 0 || basis == 4 ? period - before : Double(v[6] - v[1])
            try #require([c.daysBS, c.daysNC, c.daysInPeriod] == [before, remaining, period], "\(v), basis \(basis)")
        }
    }

    private func checkCalendarAndColumns() throws {
        for n in 1...16_384 {
            let name = CellAddress.columnName(for: n)
            let index = name.utf8.reduce(0) { $0 * 26 + Int($1) - 64 }
            try #require(index == n && CellAddress.columnIndex(from: name[...]) == n)
        }
        for epoch in [false, true] {
            var serial = 0
            for year in (epoch ? 1904 : 1900)...9999 {
                let leap = year == 1900 || (year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)))
                let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
                for month in 1...12 {
                    let first = year == 1900 && month == 1 ? 0 : 1
                    for day in first...lengths[month - 1] {
                        let got = try FixedIncomeDayCount.civilFromSerial(serial, uses1904: epoch)
                        let back = try FixedIncomeDayCount.serialFromCivil(year: year, month: month, day: day, uses1904: epoch)
                        if got.year != year || got.month != month || got.day != day || back != serial {
                            Issue.record("Epoch 1904=\(epoch), serial \(serial) expected \(year)-\(month)-\(day), got \(got), back \(back)")
                            return
                        }
                        serial += 1
                    }
                }
            }
            try #require(serial == (epoch ? 2_957_004 : 2_958_466))
        }
    }
}
