import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing

/// Sizes, offsets and counters that do not fit a 32-bit `Int`, or whose sum does not. They must give an error or be
/// ignored. A crash ends the test run, so most tests need no other expectation. WebAssembly runs them with 32 bits.
@Suite("Huge numbers in files")
struct HugeNumberTests {
    private static let huge: [UInt32] = [0xFFFF_FFFF, 0x8000_0000, 0x7FFF_FFFF, 0x7FFF_FFF0]

    /// Calls `body` with copies of `data` in which one number after another is huge.
    private static func eachHuge(in data: Data, from start: Int = 0, step: Int, bigEndian: Bool = false, _ body: (Data) -> Void) {
        for (index, position) in stride(from: start, to: data.count - 3, by: step).enumerated() {
            // Every number meets every value in small data, and one of them in larger data.
            for value in data.count < 1_024 ? huge : [huge[index % huge.count]] {
                var copy = [UInt8](data)
                let bytes = bigEndian ? value.bigEndian : value.littleEndian
                withUnsafeBytes(of: bytes) { copy.replaceSubrange(position..<(position + 4), with: $0) }
                body(Data(copy))
            }
        }
    }

    private static func little(_ words: [UInt32]) -> Data {
        words.reduce(into: Data()) { data, word in withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
    }

    // MARK: - Pictures

    /// A bitmap of 2 × 2 pixels with 24 bits each: header and pixels.
    private static let bitmap: [UInt32] = [40, 2, 2, 24 << 16 | 1, 0, 16, 0, 0, 0, 0, 1, 2, 3, 4]

    @Test func enhancedMetafile() throws {
        func record(_ type: UInt32, _ words: [UInt32]) -> [UInt32] { [type, UInt32(words.count * 4 + 8)] + words }
        let bounds: [UInt32] = [0, 0, 9, 9]
        var records = record(8, bounds + [1, 3, 3, 0, 0, 9, 0, 9, 9])
        records += record(95, [1, 0, 0, 0, 0, 7, 1, 0, 0, 0, 1, 5])
        records += record(84, bounds + [1, 0, 0, 5, 5, 2, 76, 0] + bounds + [80, 0x0042_0041, 5, 5])
        records += record(81, bounds + [0, 0, 0, 0, 2, 2, 80, 40, 120, 16, 0, 0x00CC_0020, 9, 9] + Self.bitmap)
        records += record(76, bounds + [0, 0, 9, 9, 0x00CC_0020, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 100, 40, 140, 16] + Self.bitmap)
        records += record(14, [0, 0, 20])
        let picture = try fixtureData("Interop/vector_sample.emf").prefix(88) + Self.little(records)
        #expect(try MetafileDecoder.decode(picture, targetWidthPt: 90, targetHeightPt: 90).count == 4)
        Self.eachHuge(in: picture, step: 4) { _ = try? MetafileDecoder.decode($0, targetWidthPt: 90, targetHeightPt: 90) }
    }

    @Test func windowsMetafile() throws {
        let fields: [UInt16] = [0x0020, 0x00CC, 0, 2, 2, 0, 0, 9, 9, 0, 0]
        var record = Self.little([UInt32(3 + fields.count + Self.bitmap.count * 2)]) + Data([0x43, 0x0F])
        for field in fields { record.append(contentsOf: [UInt8(field & 0xFF), UInt8(field >> 8)]) }
        let picture = try fixtureData("Interop/vector_sample.wmf").prefix(40) + record + Self.little(Self.bitmap)
        #expect(try MetafileDecoder.decode(picture, targetWidthPt: 90, targetHeightPt: 90).count == 1)
        Self.eachHuge(in: picture, step: 2) { _ = try? MetafileDecoder.decode($0, targetWidthPt: 90, targetHeightPt: 90) }
    }

    @Test func bitmap() throws {
        let picture = Data([0x42, 0x4D]) + Self.little([70, 0, 54] + Self.bitmap)
        #expect(try BMPDecoderEngine.decode([UInt8](picture), limits: .standard).width == 2)
        Self.eachHuge(in: picture, step: 2) { _ = try? BMPDecoderEngine.decode([UInt8]($0), limits: .standard) }
    }

    // MARK: - Fonts

    @Test func font() throws {
        typealias Font = ShapingTestFont
        // One character with its variants: subtables of the formats 12 and 14.
        var map = Font.u16([0, 2, 0, 5]) + Font.u32([48]) + Font.u16([3, 10]) + Font.u32([20])
        map += Font.u16([12, 0]) + Font.u32([28, 0, 1, 0x41, 0x41, Font.letterA])
        map += Font.u16([14]) + Font.u32([36, 1]) + [0, 0xFE, 0] + Font.u32([21, 29])
        map += Font.u32([1]) + [0, 0, 0x41, 0] + Font.u32([1]) + [0, 0, 0x42] + Font.u16([Font.beh])
        func use(_ data: Data) -> [UInt16?] {
            SFNTFontFace.parseFaces(from: data).flatMap { face -> [UInt16?] in
                _ = face.outlineSegments(for: UInt16(Font.letterA))
                _ = TextShaper.shape(["A"], face: face, script: .arabic, language: nil, before: nil, after: nil)
                return [face.glyphID(for: 0x41, variationSelector: 0xFE00), face.glyphID(for: 0x42, variationSelector: 0xFE00)]
            }
        }
        let font = Font.data(replacing: ["cmap": Data(map)])
        #expect(use(font) == [UInt16(Font.letterA), UInt16(Font.beh)])
        Self.eachHuge(in: font, step: 2, bigEndian: true) { _ = use($0) }
        for offset in Self.huge.map(Int.init(truncatingIfNeeded:)) {
            #expect(use(Data(Font.u32([0x7474_6366, 0x10000, 1, offset]))).isEmpty)
        }
    }

    // MARK: - Older formats and signatures

    @Test(arguments: [("sample.xls", 4), ("sample.ppt", 4), ("sample.doc", 20)])
    func binaryDocument(name: String, step: Int) throws {
        let file = try fixtureData("Interop/\(name)")
        #expect(throws: Never.self) { try OfficeDocument(data: file) }
        Self.eachHuge(in: file, step: step) { _ = try? OfficeDocument(data: $0) }
    }

    @Test func lengthInACertificate() {
        for first: UInt8 in [0x7F, 0x80, 0xFF] {
            var cursor = 0
            #expect(ASN1DER.readNode([0x30, 0x84, first, 0xFF, 0xFF, 0xFF, 0], at: &cursor, end: 7) == nil)
        }
    }

    // MARK: - Counters and formulas

    @Test(arguments: ["2147483647", "4294967295", "9223372036854775807"])
    func countersContinue(number: String) throws {
        var deck = Presentation(slides: [Slide(title: "One"), Slide(title: "Two")])
        deck.properties.customProperties["Old"] = .integer(1)
        var package = try OPCPackage(data: deck.data())
        func edit(_ part: String, _ change: (String) -> String) throws {
            let text = String(decoding: try #require(package.partData(part)), as: UTF8.self)
            #expect(change(text) != text, "\(part)")
            package.setBinaryPart(part, data: Data(change(text).utf8))
        }
        try edit("/docProps/custom.xml") { $0.replacingOccurrences(of: "pid=\"2\"", with: "pid=\"\(number)\"") }
        try edit("/docProps/app.xml") {
            $0.replacingOccurrences(of: "<Slides>2</Slides>", with: "<Slides>\(number)</Slides>")
        }
        var reopened = try Presentation(data: package.serialize())
        reopened.properties.customProperties["New"] = .integer(2)
        reopened.slides.append(Slide(title: "Three"))
        let saved = try Presentation(data: reopened.data())
        #expect(saved.properties.customProperties["New"] == .integer(2) && saved.slides.count == 3)
    }

    @Test func pageNumbers() throws {
        var document = WordDocument(blocks: [.paragraph("one"), .pageBreak, .paragraph("two")])
        document.sections[0].pageNumberStart = .max
        #expect(try document.pages().count == 2)
    }

    @Test func mergedSheet() throws {
        var sheet = Worksheet(name: "S", rows: [[1]])
        sheet.mergedRanges = [try CellRange("A1:XFD1048576")]
        #expect(throws: OfficeError.self) { try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods) }
    }

    @Test func formulas() throws {
        let sheet = Worksheet(name: "S", rows: [[1, 2]])
        let book = Workbook(sheets: [sheet])
        for number in ["2147483647", "4.6E18", "-4.6E18"] {
            for formula in ["OFFSET(A1,\(number),0,\(number),1)", "OFFSET(A1,0,\(number),1,\(number))"] {
                #expect(book.evaluate(formula) == .error(.ref) || book.evaluate(formula) == .error(.num), "\(formula)")
            }
        }
        #expect(try book.evaluate("INDIRECT(\"R[9223372036854775807]C1\",FALSE)", at: CellAddress("B2")) == .error(.ref))
        #expect(book.evaluate("BESSELJ(4E9,100000)") == .error(.num))
        // A whole sheet has 2^34 cells.
        #expect(book.evaluate("ISFORMULA(A1:XFD1048576)") == .error(.num))
        for formula in ["COUNTBLANK(A1:XFD1048576)", "COUNTIF(A1:XFD1048576,\"\")", "COUNTIFS(A1:XFD1048576,\"\",A1:XFD1048576,\"\")"] {
            #expect(book.evaluate(formula) == .number(17_179_869_182), "\(formula)")
        }
        for formula in ["SUM(A1:XFD1048576)", "SUBTOTAL(9,A1:XFD1048576)", "AGGREGATE(9,0,A1:XFD1048576)"] {
            #expect(book.evaluate(formula) == .number(3), "\(formula)")
        }
        for number in ["2147483647", "1E12"] {
            #expect(book.evaluate("LEN(TEXT(\(number),\"yyyy-mm-dd\"))") != .blank)
        }
    }
}
