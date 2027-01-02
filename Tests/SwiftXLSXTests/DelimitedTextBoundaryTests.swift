import Foundation
import Testing
@testable import SwiftOfficeCore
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

    @Test func convertUTF8FieldEmptyTinyAndFormulaPrefixInputs() {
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
            ("0.3000000000000000400", .number(0.1 + 0.2)),
            ("0.30000000000000005", .text("0.30000000000000005")),
            ("4.9e-324", .text("4.9e-324")),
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
                DelimitedTextCodec.convertUTF8Field(buf, options: .csv)
            }
            #expect(actual == expected, "Mismatch for \(input)")
            #expect(DelimitedTextCodec.convertField(input, options: .csv) == expected)
        }
        // Leading apostrophe with unescapesProtectedFormulas must not recurse infinitely.
        let unescape = DelimitedTextOptions(unescapesProtectedFormulas: true)
        #expect(DelimitedTextCodec.convertField("'=1+1", options: unescape) == .text("=1+1"))
        #expect(DelimitedTextCodec.convertField("'abc", options: unescape) == .text("'abc"))
        #expect(DelimitedTextCodec.convertField("'", options: unescape) == .text("'"))
    }

    private static func referenceDecimalDigits(_ absValue: Double) -> (digits: [Int], exponent: Int) {
        if absValue == 0.0 || absValue.isNaN || absValue.isInfinite { return ([0], 0) }
        let formatted = String(format: "%.14e", abs(absValue))
        let parts = formatted.split(separator: "e")
        var digits = parts[0].compactMap { $0.wholeNumberValue }
        while digits.count > 1 && digits.last == 0 { digits.removeLast() }
        let exp = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        return (digits.isEmpty ? [0] : digits, exp)
    }

    private static func referenceCanonical15Bits(_ value: Double) -> UInt64 {
        guard value.isFinite, value != 0 else { return 0 }
        let formatted = String(format: "%.14e", value)
        let rounded = Double(formatted) ?? value
        return rounded == 0 ? 0 : rounded.bitPattern
    }

    private static func assertMatchesReference(_ val: Double) {
        let refDigits = referenceDecimalDigits(val)
        let actualDigits = DecimalDigits(val)
        #expect(actualDigits.digits == refDigits.digits, "DecimalDigits digits mismatch for \(val)")
        #expect(actualDigits.exponent == refDigits.exponent, "DecimalDigits exp mismatch for \(val)")
        #expect(
            SpreadsheetFormat.canonical15DigitBits(val) == referenceCanonical15Bits(val),
            "canonical15DigitBits mismatch for \(val)"
        )
    }

    @Test func canonicalAndDecimalDigitsMatchPrintfReferenceAcross100kValues() {
        let boundaryValues: [Double] = [
            0.0, -0.0, 1.0, -1.0, 0.0625, 0.125, 0.5, -0.9375,
            0.1, 0.2, 0.3, 1.0 / 3.0,
            999_999_999_999_999.0, 1_000_000_000_000_000.0,
            -999_999_999_999_999.0, -1_000_000_000_000_000.0,
            99_999_999_999.9375, 100_000_000_000.0625,
            Double.leastNonzeroMagnitude, Double.leastNormalMagnitude,
            Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude,
            1e-308, 1e308, 1e-15, 1e15, 123_456_789.0625, .nan, .infinity, -.infinity
        ]
        for val in boundaryValues { Self.assertMatchesReference(val) }

        // Deterministic xorshift64* generator covering 100,000 values across 4 distributions.
        var state: UInt64 = 0xD1B5_4A32_D192_ED03
        func nextUInt64() -> UInt64 {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            return state &* 0x2545_F491_4F6C_DD1D
        }
        // 1. 25,000 random IEEE-754 bit patterns.
        for _ in 0..<25_000 {
            let val = Double(bitPattern: nextUInt64())
            Self.assertMatchesReference(val)
        }
        // 2. 25,000 random decimals with 1..17 digits and varied exponents.
        for _ in 0..<25_000 {
            let digitCount = Int(nextUInt64() % 17) + 1
            var mantissa: UInt64 = 0
            for _ in 0..<digitCount { mantissa = mantissa * 10 + (nextUInt64() % 10) }
            let exp = Int(nextUInt64() % 40) - 20
            let sign = (nextUInt64() & 1) == 0 ? "" : "-"
            if let val = Double("\(sign)\(mantissa)e\(exp)") {
                Self.assertMatchesReference(val)
            }
        }
        // 3. 25,000 multiples of 1/16 near 1e11.
        for i in 0..<25_000 {
            let base = 100_000_000_000.0 - 12_500.0 + Double(i) * 0.0625
            Self.assertMatchesReference((i & 1) == 0 ? base : -base)
        }
        // 4. 25,000 integers near 1e15.
        for i in 0..<25_000 {
            let val = 1_000_000_000_000_000.0 - 12_500.0 + Double(i)
            Self.assertMatchesReference((i & 1) == 0 ? val : -val)
        }
    }
}
