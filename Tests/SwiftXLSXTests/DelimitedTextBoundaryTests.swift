import Foundation
import Testing
@testable import SwiftXLSX

@Suite struct DelimitedTextBoundaryTests {
    @Test func decodeAutoDetectedTextEmptyTinyAndHostileInputs() {
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data()).isEmpty)
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0x41])) == "A")
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xEF, 0xBB])) == "ï»")
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xEF, 0xBB, 0xBF])).isEmpty)
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xEF, 0xBB, 0xBF, 0x80])) == "€")
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xFF, 0xFE])).isEmpty)
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xFE, 0xFF])).isEmpty)
        // Odd-length UTF-16 trailing byte must not trap.
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xFF, 0xFE, 0x41, 0x00, 0x42])) == "A")
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xFE, 0xFF, 0x00, 0x41, 0x42])) == "A")
        // BOM-less UTF-16LE/BE boundary (4 bytes) and invalid surrogate pair.
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0x41, 0x00, 0x42, 0x00])) == "AB")
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0x00, 0x41, 0x00, 0x42])) == "AB")
        #expect(DelimitedTextCodec.decodeAutoDetectedText(Data([0xFF, 0xFE, 0x00, 0xD8])) == "\u{FFFD}")
    }

    @Test func convertUTF8FieldEmptyTinyAndHostileRanges() throws {
        let samples: [(String, CellValue)] = [
            ("", .blank),
            ("0", .number(0)),
            ("-0", .number(0)),
            ("007", .text("007")),
            ("true", .boolean(true)),
            ("TRUE", .boolean(true)),
            ("false", .boolean(false)),
            ("FALSE", .boolean(false)),
            ("123456789012345", .number(123_456_789_012_345)),
            ("1234567890123456", .text("1234567890123456")),
            ("1e309", .text("1e309")),
            ("+", .text("+")),
            ("-", .text("-")),
            (".", .text(".")),
            ("1e", .text("1e")),
            ("#DIV/0!", .error(.div0))
        ]
        for (input, expected) in samples {
            var copy = input
            let actual = copy.withUTF8 { buf in
                DelimitedTextCodec.convertUTF8Field(buf, range: 0..<buf.count, options: .csv)
            }
            #expect(actual == expected, "Mismatch for \(input)")
        }
        // Out-of-bounds range must return blank rather than trapping.
        var tiny = "a"
        let oob = tiny.withUTF8 { buf in
            DelimitedTextCodec.convertUTF8Field(buf, range: 0..<5, options: .csv)
        }
        #expect(oob == .blank)
    }

    @Test func canonicalAndDecimalDigitsBoundaryValues() {
        let values: [Double] = [
            0.0, -0.0, 1.0, -1.0, 0.0625, 0.125, 0.5, -0.9375,
            0.1, 0.2, 0.3, 1.0 / 3.0,
            999_999_999_999_999.0, 1_000_000_000_000_000.0,
            -999_999_999_999_999.0, -1_000_000_000_000_000.0,
            Double.leastNonzeroMagnitude, Double.leastNormalMagnitude,
            Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude,
            1e-308, 1e308, 1e-15, 1e15, 123_456_789.0625
        ]
        for val in values {
            let digits = DecimalDigits(val)
            #expect(!digits.digits.isEmpty)
            let bits = SpreadsheetFormat.canonical15DigitBits(val)
            #expect(bits == SpreadsheetFormat.canonical15DigitBits(val))
        }
        #expect(SpreadsheetFormat.canonical15DigitBits(0.0) == SpreadsheetFormat.canonical15DigitBits(-0.0))
        #expect(SpreadsheetFormat.canonical15DigitBits(.nan) == 0)
        #expect(SpreadsheetFormat.canonical15DigitBits(.infinity) == 0)
    }
}
