import Foundation

// MARK: - CP932 / Shift-JIS East Asian DBCS Byte Engine and East Asian / Thai Text Tables

enum DBCSStringEngine {
    private static let doubleByteSymbols: Set<UInt32> = [
        0x00A2, 0x00A3, 0x00A7, 0x00A8, 0x00AC, 0x00B0,
        0x00B1, 0x00B4, 0x00B6, 0x00D7, 0x00F7
    ]

    /// Returns the Excel DBCS (CP932 / CP936 / CP949 / CP950) byte width (`1` or `2`) of a Unicode scalar.
    @inline(__always)
    static func scalarByteWidth(_ scalar: UnicodeScalar) -> Int {
        let v = scalar.value
        if v <= 0x007F || (v >= 0xFF61 && v <= 0xFF9F) || (v >= 0xF8F0 && v <= 0xF8F3) {
            return 1
        }
        if isCJKOrFullwidthDoubleByte(v) || isExtendedSymbolDoubleByte(v) || doubleByteSymbols.contains(v) {
            return 2
        }
        return 1
    }

    @inline(__always)
    private static func isCJKOrFullwidthDoubleByte(_ v: UInt32) -> Bool {
        if v >= 0x2E80 && v <= 0x9FFF { return true }
        if v >= 0xAC00 && v <= 0xD7FF { return true }
        if v >= 0xFF01 && v <= 0xFF60 { return true }
        if v >= 0x1100 && v <= 0x11FF { return true }
        return (v >= 0xA960 && v <= 0xA97F) ||
            (v >= 0xF900 && v <= 0xFAFF) ||
            (v >= 0xFE10 && v <= 0xFE6F) ||
            (v >= 0xFFE0 && v <= 0xFFE6) ||
            (v >= 0x20000 && v <= 0x3FFFF)
    }

    @inline(__always)
    private static func isExtendedSymbolDoubleByte(_ v: UInt32) -> Bool {
        (v >= 0x0391 && v <= 0x03C9) ||
            (v >= 0x0401 && v <= 0x0451) ||
            (v >= 0x2010 && v <= 0x27FF)
    }

    static func byteLength(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + scalarByteWidth($1) }
    }

    /// Extracts `[startZero, startZero + byteLength)` in DBCS bytes, padding split 2-byte characters with `" "`.
    static func sliceBytes(_ text: String, startZero: Int, byteLength: Int) -> String {
        guard byteLength > 0 else { return "" }
        let scalars = Array(text.unicodeScalars)
        var total = 0
        var spans: [(scalar: UnicodeScalar, start: Int, width: Int)] = []
        spans.reserveCapacity(scalars.count)
        for s in scalars {
            let w = scalarByteWidth(s)
            spans.append((s, total, w))
            total += w
        }
        let lo = max(0, min(total, startZero))
        let hi = max(lo, min(total, startZero + byteLength))
        guard hi > lo else { return "" }

        var out = String.UnicodeScalarView()
        let space = Unicode.Scalar(UInt8(0x20))
        for item in spans {
            let itemEnd = item.start + item.width
            if itemEnd <= lo { continue }
            if item.start >= hi { break }
            let ovStart = max(item.start, lo)
            let ovEnd = min(itemEnd, hi)
            if ovEnd - ovStart == item.width {
                out.append(item.scalar)
            } else {
                out.append(space)
            }
        }
        return String(out)
    }

    static func replaceBytes(_ oldText: String, startOneBased: Int, numBytes: Int, newText: String) -> String {
        let total = byteLength(oldText)
        let lo = max(0, startOneBased - 1)
        let hi = lo + max(0, numBytes)
        let prefix = sliceBytes(oldText, startZero: 0, byteLength: min(lo, total))
        let suffix = hi < total ? sliceBytes(oldText, startZero: hi, byteLength: total - hi) : ""
        return prefix + newText + suffix
    }

    static func findBytePosition(needle: String, haystack: String, startByteOneBased: Int) -> Int? {
        guard startByteOneBased >= 1 else { return nil }
        let total = byteLength(haystack)
        if needle.isEmpty {
            return startByteOneBased <= total + 1 ? startByteOneBased : nil
        }
        guard startByteOneBased <= total else { return nil }

        let hChars = Array(haystack.unicodeScalars)
        let nChars = Array(needle.unicodeScalars)
        guard nChars.count <= hChars.count else { return nil }

        var byteOffset = 0
        for idx in 0...(hChars.count - nChars.count) {
            if byteOffset + 1 >= startByteOneBased {
                var matched = true
                for k in 0..<nChars.count where hChars[idx + k] != nChars[k] {
                    matched = false; break
                }
                if matched { return byteOffset + 1 }
            }
            byteOffset += scalarByteWidth(hChars[idx])
        }
        return nil
    }

    static func searchBytePosition(pattern: String, haystack: String, startByteOneBased: Int) -> Int? {
        guard startByteOneBased >= 1 else { return nil }
        let total = byteLength(haystack)
        if pattern.isEmpty {
            return startByteOneBased <= total + 1 ? startByteOneBased : nil
        }
        guard startByteOneBased <= total else { return nil }

        let hChars = Array(haystack.unicodeScalars)
        var charByteStarts: [Int] = []
        charByteStarts.reserveCapacity(hChars.count + 1)
        var acc = 1
        for ch in hChars {
            charByteStarts.append(acc)
            acc += scalarByteWidth(ch)
        }
        charByteStarts.append(acc)

        guard let firstCharIdx = charByteStarts.firstIndex(where: { $0 >= startByteOneBased }),
              firstCharIdx < hChars.count else {
            return nil
        }
        guard let charOneBased = CriteriaMatcher.wildcardSearchSubstring(
            findPattern: pattern,
            withinText: haystack,
            startOneBased: firstCharIdx + 1
        ) else {
            return nil
        }
        return charByteStarts[charOneBased - 1]
    }
}

enum EastAsianTextTables {
    private static let fullToHalfKatakana: [UInt32: [UInt32]] = [
        0x3002: [0xFF61], 0x300C: [0xFF62], 0x300D: [0xFF63], 0x3001: [0xFF64],
        0x30FB: [0xFF65], 0x30F2: [0xFF66], 0x30A1: [0xFF67], 0x30A3: [0xFF68],
        0x30A5: [0xFF69], 0x30A7: [0xFF6A], 0x30A9: [0xFF6B], 0x30E3: [0xFF6C],
        0x30E5: [0xFF6D], 0x30E7: [0xFF6E], 0x30C3: [0xFF6F], 0x30FC: [0xFF70],
        0x30A2: [0xFF71], 0x30A4: [0xFF72], 0x30A6: [0xFF73], 0x30A8: [0xFF74],
        0x30AA: [0xFF75], 0x30AB: [0xFF76], 0x30AD: [0xFF77], 0x30AF: [0xFF78],
        0x30B1: [0xFF79], 0x30B3: [0xFF7A], 0x30B5: [0xFF7B], 0x30B7: [0xFF7C],
        0x30B9: [0xFF7D], 0x30BB: [0xFF7E], 0x30BD: [0xFF7F], 0x30BF: [0xFF80],
        0x30C1: [0xFF81], 0x30C4: [0xFF82], 0x30C6: [0xFF83], 0x30C8: [0xFF84],
        0x30CA: [0xFF85], 0x30CB: [0xFF86], 0x30CC: [0xFF87], 0x30CD: [0xFF88],
        0x30CE: [0xFF89], 0x30CF: [0xFF8A], 0x30D2: [0xFF8B], 0x30D5: [0xFF8C],
        0x30D8: [0xFF8D], 0x30DB: [0xFF8E], 0x30DE: [0xFF8F], 0x30DF: [0xFF90],
        0x30E0: [0xFF91], 0x30E1: [0xFF92], 0x30E2: [0xFF93], 0x30E4: [0xFF94],
        0x30E6: [0xFF95], 0x30E8: [0xFF96], 0x30E9: [0xFF97], 0x30EA: [0xFF98],
        0x30EB: [0xFF99], 0x30EC: [0xFF9A], 0x30ED: [0xFF9B], 0x30EF: [0xFF9C],
        0x30F3: [0xFF9D], 0x309B: [0xFF9E], 0x3099: [0xFF9E], 0x309C: [0xFF9F], 0x309A: [0xFF9F],
        0x30AC: [0xFF76, 0xFF9E], 0x30AE: [0xFF77, 0xFF9E], 0x30B0: [0xFF78, 0xFF9E],
        0x30B2: [0xFF79, 0xFF9E], 0x30B4: [0xFF7A, 0xFF9E], 0x30B6: [0xFF7B, 0xFF9E],
        0x30B8: [0xFF7C, 0xFF9E], 0x30BA: [0xFF7D, 0xFF9E], 0x30BC: [0xFF7E, 0xFF9E],
        0x30BE: [0xFF7F, 0xFF9E], 0x30C0: [0xFF80, 0xFF9E], 0x30C2: [0xFF81, 0xFF9E],
        0x30C5: [0xFF82, 0xFF9E], 0x30C7: [0xFF83, 0xFF9E], 0x30C9: [0xFF84, 0xFF9E],
        0x30D0: [0xFF8A, 0xFF9E], 0x30D3: [0xFF8B, 0xFF9E], 0x30D6: [0xFF8C, 0xFF9E],
        0x30D9: [0xFF8D, 0xFF9E], 0x30DC: [0xFF8E, 0xFF9E], 0x30F4: [0xFF73, 0xFF9E],
        0x30F7: [0xFF9C, 0xFF9E], 0x30FA: [0xFF66, 0xFF9E],
        0x30D1: [0xFF8A, 0xFF9F], 0x30D4: [0xFF8B, 0xFF9F], 0x30D7: [0xFF8C, 0xFF9F],
        0x30DA: [0xFF8D, 0xFF9F], 0x30DD: [0xFF8E, 0xFF9F]
    ]

    private static let halfToFullKatakana: [UInt32: UInt32] = [
        0xFF61: 0x3002, 0xFF62: 0x300C, 0xFF63: 0x300D, 0xFF64: 0x3001,
        0xFF65: 0x30FB, 0xFF66: 0x30F2, 0xFF67: 0x30A1, 0xFF68: 0x30A3,
        0xFF69: 0x30A5, 0xFF6A: 0x30A7, 0xFF6B: 0x30A9, 0xFF6C: 0x30E3,
        0xFF6D: 0x30E5, 0xFF6E: 0x30E7, 0xFF6F: 0x30C3, 0xFF70: 0x30FC,
        0xFF71: 0x30A2, 0xFF72: 0x30A4, 0xFF73: 0x30A6, 0xFF74: 0x30A8,
        0xFF75: 0x30AA, 0xFF76: 0x30AB, 0xFF77: 0x30AD, 0xFF78: 0x30AF,
        0xFF79: 0x30B1, 0xFF7A: 0x30B3, 0xFF7B: 0x30B5, 0xFF7C: 0x30B7,
        0xFF7D: 0x30B9, 0xFF7E: 0x30BB, 0xFF7F: 0x30BD, 0xFF80: 0x30BF,
        0xFF81: 0x30C1, 0xFF82: 0x30C4, 0xFF83: 0x30C6, 0xFF84: 0x30C8,
        0xFF85: 0x30CA, 0xFF86: 0x30CB, 0xFF87: 0x30CC, 0xFF88: 0x30CD,
        0xFF89: 0x30CE, 0xFF8A: 0x30CF, 0xFF8B: 0x30D2, 0xFF8C: 0x30D5,
        0xFF8D: 0x30D8, 0xFF8E: 0x30DB, 0xFF8F: 0x30DE, 0xFF90: 0x30DF,
        0xFF91: 0x30E0, 0xFF92: 0x30E1, 0xFF93: 0x30E2, 0xFF94: 0x30E4,
        0xFF95: 0x30E6, 0xFF96: 0x30E8, 0xFF97: 0x30E9, 0xFF98: 0x30EA,
        0xFF99: 0x30EB, 0xFF9A: 0x30EC, 0xFF9B: 0x30ED, 0xFF9C: 0x30EF,
        0xFF9D: 0x30F3, 0xFF9E: 0x309B, 0xFF9F: 0x309C
    ]

    private static let dakutenCompose: [UInt32: UInt32] = [
        0xFF76: 0x30AC, 0xFF77: 0x30AE, 0xFF78: 0x30B0, 0xFF79: 0x30B2, 0xFF7A: 0x30B4,
        0xFF7B: 0x30B6, 0xFF7C: 0x30B8, 0xFF7D: 0x30BA, 0xFF7E: 0x30BC, 0xFF7F: 0x30BE,
        0xFF80: 0x30C0, 0xFF81: 0x30C2, 0xFF82: 0x30C5, 0xFF83: 0x30C7, 0xFF84: 0x30C9,
        0xFF8A: 0x30D0, 0xFF8B: 0x30D3, 0xFF8C: 0x30D6, 0xFF8D: 0x30D9, 0xFF8E: 0x30DC,
        0xFF73: 0x30F4, 0xFF9C: 0x30F7, 0xFF66: 0x30FA
    ]

    private static let handakutenCompose: [UInt32: UInt32] = [
        0xFF8A: 0x30D1, 0xFF8B: 0x30D4, 0xFF8C: 0x30D7, 0xFF8D: 0x30DA, 0xFF8E: 0x30DD
    ]

    private static let thaiDigits = ["ศูนย์", "หนึ่ง", "สอง", "สาม", "สี่", "ห้า", "หก", "เจ็ด", "แปด", "เก้า"]
    private static let thaiPositions = ["", "สิบ", "ร้อย", "พัน", "หมื่น", "แสน"]

    static func convertToASC(_ input: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in input.unicodeScalars {
            let code = scalar.value
            if code == 0x3000, let spc = UnicodeScalar(0x0020) {
                result.append(spc)
            } else if code >= 0xFF01 && code <= 0xFF5E, let ascii = UnicodeScalar(code - 0xFEE0) {
                result.append(ascii)
            } else if code == 0xFFE5, let yen = UnicodeScalar(0x00A5) {
                result.append(yen)
            } else if let mapped = fullToHalfKatakana[code] {
                for subCode in mapped {
                    if let subScalar = UnicodeScalar(subCode) { result.append(subScalar) }
                }
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    static func convertToJIS(_ input: String) -> String {
        let scalars = Array(input.unicodeScalars)
        var result = String.UnicodeScalarView()
        var idx = 0
        while idx < scalars.count {
            let code = scalars[idx].value
            let nextCode: UInt32? = (idx + 1 < scalars.count) ? scalars[idx + 1].value : nil
            if nextCode == 0xFF9E, let composed = dakutenCompose[code], let out = UnicodeScalar(composed) {
                result.append(out); idx += 2; continue
            }
            if nextCode == 0xFF9F, let composed = handakutenCompose[code], let out = UnicodeScalar(composed) {
                result.append(out); idx += 2; continue
            }
            result.append(mapSingleHalfwidthToJIS(scalars[idx]))
            idx += 1
        }
        return String(result)
    }

    private static func mapSingleHalfwidthToJIS(_ scalar: UnicodeScalar) -> UnicodeScalar {
        let code = scalar.value
        if code == 0x0020, let fullSpace = UnicodeScalar(0x3000) { return fullSpace }
        if code >= 0x0021 && code <= 0x007E, let fullAscii = UnicodeScalar(code + 0xFEE0) { return fullAscii }
        if code == 0x00A5, let fullYen = UnicodeScalar(0xFFE5) { return fullYen }
        if let fullKata = halfToFullKatakana[code], let out = UnicodeScalar(fullKata) { return out }
        return scalar
    }

    static func formatBahtText(_ number: Double) throws(ExcelError) -> String {
        guard number.isFinite else { throw .value }
        let isNeg = number < 0.0, absVal = abs(number)
        guard absVal < 1.0e21 else { throw .num }
        let formatted = String(format: "%.2f", absVal)
        let parts = formatted.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw .value }
        let intDigitsStr = String(parts[0]).drop { $0 == "0" }
        let bahtStr = intDigitsStr.isEmpty ? "0" : String(intDigitsStr)
        let satangVal = Int(parts[1]) ?? 0

        if bahtStr == "0" && satangVal == 0 { return "ศูนย์บาทถ้วน" }
        let prefix = isNeg ? "ลบ" : ""
        let satangDigits = String(format: "%d", satangVal)
        if bahtStr == "0" { return prefix + spellThaiIntegerDigits(satangDigits) + "สตางค์" }
        let bahtWords = spellThaiIntegerDigits(bahtStr)
        if satangVal == 0 { return prefix + bahtWords + "บาทถ้วน" }
        return prefix + bahtWords + "บาท" + spellThaiIntegerDigits(satangDigits) + "สตางค์"
    }

    private static func spellThaiIntegerDigits(_ digitStr: String) -> String {
        let chars = Array(digitStr), totalLen = chars.count
        if totalLen == 1 && chars[0] == "0" { return thaiDigits[0] }
        let numGroups = (totalLen + 5) / 6
        var output = ""
        for grp in 0..<numGroups {
            let endIdx = totalLen - (numGroups - 1 - grp) * 6
            let startIdx = max(0, endIdx - 6)
            let slice = Array(chars[startIdx..<endIdx])
            let groupVal = slice.reduce(0) { $0 * 10 + (Int(String($1)) ?? 0) }
            if groupVal > 0 { output += spellThaiSixDigitGroup(slice, hasHigherDigits: grp > 0 || groupVal > 1) }
            if grp < numGroups - 1 { output += "ล้าน" }
        }
        return output
    }

    private static func spellThaiSixDigitGroup(_ slice: [Character], hasHigherDigits: Bool) -> String {
        var text = ""
        let len = slice.count
        for idx in 0..<len {
            let digit = Int(String(slice[idx])) ?? 0
            if digit == 0 { continue }
            let pos = len - 1 - idx
            if pos == 1 {
                text += digit == 1 ? "สิบ" : (digit == 2 ? "ยี่สิบ" : thaiDigits[digit] + "สิบ")
            } else if pos == 0 {
                text += (digit == 1 && hasHigherDigits) ? "เอ็ด" : thaiDigits[digit]
            } else {
                text += thaiDigits[digit] + thaiPositions[pos]
            }
        }
        return text
    }
}

// MARK: - DBCS `*B`, East Asian, Encoding and Formatting Text Functions

extension FormulaEvaluationEngine {
    mutating func evaluateDBCSOrEastAsianTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "LENB":
            return try liftUnaryString(arguments, context: context) {
                .number(Double(DBCSStringEngine.byteLength($0)))
            }
        case "ASC":
            return try liftUnaryString(arguments, context: context) {
                .text(EastAsianTextTables.convertToASC($0))
            }
        case "JIS", "DBCS", "WIDECHAR":
            return try liftUnaryString(arguments, context: context) {
                .text(EastAsianTextTables.convertToJIS($0))
            }
        case "BAHTTEXT":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                .text(try EastAsianTextTables.formatBahtText(try a.num(0)))
            }
        case "PHONETIC":
            return try evalPhoneticFunction(arguments: arguments, context: context)
        case "LEFTB", "RIGHTB":
            return try evalLeftOrRightBytes(isLeft: name == "LEFTB", arguments: arguments, context: context)
        case "MIDB":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let s = try a.str(0), start = try a.int(1), numBytes = try a.int(2)
                guard start >= 1, numBytes >= 0 else { throw .value }
                return .text(DBCSStringEngine.sliceBytes(s, startZero: start - 1, byteLength: numBytes))
            }
        case "FINDB", "SEARCHB":
            return try evalFindOrSearchBytes(isSearch: name == "SEARCHB", arguments: arguments, context: context)
        case "REPLACEB":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let oldText = try a.str(0), start = try a.int(1), count = try a.int(2), newText = try a.str(3)
                guard start >= 1, count >= 0 else { throw .value }
                return .text(DBCSStringEngine.replaceBytes(
                    oldText,
                    startOneBased: start,
                    numBytes: count,
                    newText: newText
                ))
            }
        default:
            return nil
        }
    }

    private mutating func evalPhoneticFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1)
        let target = evaluateAST(arguments[0], context: context)
        if case .scalar(.error(let e)) = target { throw e }
        guard case .reference(let ref) = target else { throw .value }
        guard let area = singleArea(of: ref) else { throw .na }
        let clamped = effectiveRange(for: area, onSheetAt: area.startSheetIndex, clampToUsedBounds: true)
        ensureFormulasEvaluated(onSheetAt: area.startSheetIndex, in: clamped)
        let sheetCells = workbook.sheets[area.startSheetIndex].cells
        var result = ""
        for r in clamped.start.row...clamped.end.row {
            for c in clamped.start.column...clamped.end.column {
                guard let cell = sheetCells[CellAddress(uncheckedRow: r, column: c)] else { continue }
                switch cell.value {
                case .error(let code):
                    throw code
                case .text(let s) where !s.isEmpty:
                    if let ph = cell.phoneticText, !ph.isEmpty { result += ph } else { result += s }
                default:
                    break
                }
            }
        }
        return .scalar(.text(result))
    }

    private mutating func evalLeftOrRightBytes(
        isLeft: Bool,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(arguments, arity: 1...2, defaults: [1: .number(1)], context: context) { a throws(ExcelError) in
            let s = try a.str(0), n = try a.int(1)
            guard n >= 0 else { throw .value }
            if isLeft {
                return .text(DBCSStringEngine.sliceBytes(s, startZero: 0, byteLength: n))
            }
            let total = DBCSStringEngine.byteLength(s)
            return .text(DBCSStringEngine.sliceBytes(s, startZero: max(0, total - n), byteLength: min(n, total)))
        }
    }

    private mutating func evalFindOrSearchBytes(
        isSearch: Bool,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(arguments, arity: 2...3, defaults: [2: .number(1)], context: context) { a throws(ExcelError) in
            let needle = try a.str(0), hay = try a.str(1), start = try a.int(2)
            let hit = isSearch
                ? DBCSStringEngine.searchBytePosition(pattern: needle, haystack: hay, startByteOneBased: start)
                : DBCSStringEngine.findBytePosition(needle: needle, haystack: hay, startByteOneBased: start)
            guard let pos = hit else { throw .value }
            return .number(Double(pos))
        }
    }

    // MARK: - Character Code, Numeric Parsing and Text Formatting Functions

    mutating func evaluateTextEncodingAndFormatFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "CHAR", "UNICHAR":
            let maxCode = (name == "CHAR") ? 255 : 0x10FFFF
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                let n = try a.int(0)
                guard n >= 1 && n <= maxCode else { throw .value }
                guard let scalar = UnicodeScalar(n) else { throw .na }
                return .text(String(scalar))
            }
        case "CODE", "UNICODE":
            return try liftUnaryString(arguments, context: context) { s throws(ExcelError) in
                guard let first = s.unicodeScalars.first else { throw .value }
                return .number(Double(first.value))
            }
        case "VALUE":
            return try evalValueFunction(arguments: arguments, context: context)
        case "NUMBERVALUE":
            return try evalNumberValueFunction(arguments: arguments, context: context)
        case "FIXED", "DOLLAR", "YEN":
            return try evalNumberTextFunction(name: name, arguments: arguments, context: context)
        case "TEXT":
            let uses1904 = workbook.uses1904DateSystem
            let formatter = options.textFormatter
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                if case .error(let e) = a.value(0) { throw e }
                let fmt = try a.str(1)
                guard !SpreadsheetFormat.isDirectiveOnly(fmt) else { throw .value }
                var valToFormat = a.value(0)
                if case .text = valToFormat, !SpreadsheetFormat.isPureTextFormat(fmt),
                   case .success(let n) = Self.staticCoerceNumber(valToFormat, uses1904: uses1904) {
                    valToFormat = .number(n)
                }
                if fmt.isEmpty, case .text = valToFormat { return valToFormat }
                if let formatted = formatter?(valToFormat, fmt, uses1904) { return .text(formatted) }
                return .text(try a.str(0))
            }
        case "VALUETOTEXT":
            return try evalValueToTextFunction(arguments: arguments, context: context)
        case "ARRAYTOTEXT":
            return try evalArrayToTextFunction(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalValueFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let uses1904 = workbook.uses1904DateSystem
        let now = options.nowProvider
        return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
            switch a.value(0) {
            case .error(let e): throw e
            case .number(let n): return .number(n)
            case .date(let d): return .number(ExcelDateConverter.dateToSerial(d, uses1904: uses1904))
            case .blank: return .number(0.0)
            case .boolean: throw .value
            case .text(let text):
                switch Self.staticCoerceNumber(a.value(0), uses1904: uses1904) {
                case .success(let n): return .number(n)
                case .failure:
                    let year = Calendar(identifier: .gregorian).component(.year, from: now())
                    guard let date = ExcelDateEngine.parseDateString(text, uses1904: uses1904, defaultYear: year)
                    else { throw .value }
                    return .number(date)
                }
            }
        }
    }

    private mutating func evalNumberValueFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let defs: [Int: ScalarValue] = [1: .text("."), 2: .text(",")]
        return try liftArgs(arguments, arity: 1...3, defaults: defs, context: context) { a throws(ExcelError) in
            var raw = try a.str(0).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return .number(0.0) }
            let decSepStr = try a.str(1), grpSepStr = try a.str(2)
            guard let decCh = decSepStr.first, grpSepStr.isEmpty || decCh != grpSepStr.first else {
                throw .value
            }
            var pctCount = 0
            while raw.last == "%" {
                pctCount += 1
                raw.removeLast()
                raw = raw.trimmingCharacters(in: .whitespaces)
            }
            let cleaned = try Self.cleanNumberValueSeparators(raw, decCh: decCh, grpCh: grpSepStr.first)
            guard let val = Self.parseFormattedNumber(cleaned) ?? Double(cleaned), val.isFinite else {
                throw .value
            }
            return .number(pctCount == 0 ? val : (val / pow(100.0, Double(pctCount))))
        }
    }

    private static func cleanNumberValueSeparators(
        _ raw: String,
        decCh: Character,
        grpCh: Character?
    ) throws(ExcelError) -> String {
        var cleaned = "", seenDec = false
        for ch in raw where ch != " " {
            if ch == decCh {
                if seenDec { throw .value }
                seenDec = true
                cleaned.append(".")
            } else if let g = grpCh, ch == g {
                if seenDec { throw .value }
            } else {
                cleaned.append(ch)
            }
        }
        return cleaned
    }

    /// `YEN` is what Japanese versions of Excel call `DOLLAR`. Measured in Excel 16.112 on a Mac with the region Japan, where
    /// `DOLLAR(-1234.567)` is `¥-1,235`: no decimals unless the formula asks for them, and a minus behind the sign.
    private mutating func evalNumberTextFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let isFixed = name == "FIXED"
        let defs: [Int: ScalarValue] = [1: .number(name == "YEN" ? 0 : 2), 2: .boolean(false)]
        let arity = 1...(isFixed ? 3 : 2)
        return try liftArgs(arguments, arity: arity, defaults: defs, context: context) { a throws(ExcelError) in
            let x = try a.num(0), decimals = try a.int(1), noCommas = isFixed ? try a.bool(2) : false
            guard decimals <= 127 else { throw .value }
            let rounded = ExcelMathHelpers.roundHalfAwayFromZero(x, digits: decimals)
            guard rounded.isFinite else { throw .value }
            let fracDigits = max(0, decimals)
            let raw = String(format: "%.\(fracDigits)f", abs(rounded))
            let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
            var intStr = String(parts[0])
            if !noCommas && intStr.count > 3 {
                var grouped = ""
                for (i, ch) in intStr.reversed().enumerated() {
                    if i > 0 && i % 3 == 0 { grouped.append(",") }
                    grouped.append(ch)
                }
                intStr = String(grouped.reversed())
            }
            let body = parts.count == 2 && fracDigits > 0 ? "\(intStr).\(parts[1])" : intStr
            // Excel 16.112 gives this error for longer texts, and for numbers that are too large after rounding.
            guard body.utf8.count <= 255 else { throw .value }
            if name == "YEN" { return .text((x < 0 ? "¥-" : "¥") + body) }
            if !isFixed {
                return .text(rounded < 0 ? "($\(body))" : "$\(body)")
            }
            return .text(rounded < 0 ? "-\(body)" : body)
        }
    }

    private mutating func evalValueToTextFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(arguments, arity: 1...2, defaults: [1: .number(0)], context: context) { a throws(ExcelError) in
            let mode = try a.int(1)
            guard mode == 0 || mode == 1 else { throw .value }
            switch a.value(0) {
            case .error(let e):
                return .text(e.rawValue)
            case .text(let s):
                let quoted = "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\""
                return .text(mode == 1 ? quoted : s)
            case .blank:
                return .text("")
            default:
                return .text(try a.str(0))
            }
        }
    }

    private mutating func evalArrayToTextFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...2)
        let mat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let mode = try argInt(arguments, 1, default: 0, context: context)
        guard mode == 0 || mode == 1 else { throw .value }
        let uses1904 = workbook.uses1904DateSystem
        let fmtCell: (ScalarValue) -> String = { v in
            switch v {
            case .error(let e):
                return e.rawValue
            case .text(let s):
                return mode == 1 ? "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" : s
            case .blank:
                return ""
            case .boolean(let b):
                return b ? "TRUE" : "FALSE"
            case .number(let n):
                return SpreadsheetFormat.canonicalNumberString(n)
            case .date(let d):
                let serial = ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                return SpreadsheetFormat.canonicalNumberString(serial)
            }
        }
        if mode == 0 {
            return .scalar(.text(mat.flatMap { $0 }.map(fmtCell).joined(separator: ", ")))
        }
        let rowsJoined = mat.map { $0.map(fmtCell).joined(separator: ",") }.joined(separator: ";")
        return .scalar(.text("{\(rowsJoined)}"))
    }
}
