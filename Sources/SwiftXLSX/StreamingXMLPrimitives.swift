import Foundation
import SwiftOfficeCore

// MARK: - XML Byte Slice Decoder & Lexical Formula Normalizer

enum XMLByteSliceDecoder {
    static func decodeEntities(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        unescapeXString: Bool
    ) -> String {
        guard !range.isEmpty else { return "" }
        var needsSlow = false
        for pos in range {
            let b = bytes[pos]
            if b == 0x26 || b == 0x0D {
                needsSlow = true
                break
            }
        }

        let rawString: String
        if !needsSlow {
            let slice = UnsafeBufferPointer(rebasing: bytes[range])
            rawString = String(decoding: slice, as: UTF8.self)
        } else {
            rawString = decodeEntitiesSlow(bytes, range: range)
        }
        return unescapeXString ? OOXMLXStringCodec.unescape(rawString) : rawString
    }

    private static func decodeEntitiesSlow(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> String {
        var decoded: [UInt8] = []
        decoded.reserveCapacity(range.count)
        var cursor = range.lowerBound

        while cursor < range.upperBound {
            let b = bytes[cursor]
            if b == 0x0D {
                decoded.append(0x0A)
                if cursor + 1 < range.upperBound && bytes[cursor + 1] == 0x0A {
                    cursor += 2
                } else {
                    cursor += 1
                }
                continue
            }
            if b == 0x26,
               let semiPos = findSemicolon(bytes, from: cursor + 1, limit: min(range.upperBound, cursor + 12)) {
                if appendResolvedEntity(bytes, entityRange: (cursor + 1)..<semiPos, into: &decoded) {
                    cursor = semiPos + 1
                    continue
                }
            }
            decoded.append(b)
            cursor += 1
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private static func findSemicolon(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int? {
        var pos = start
        while pos < limit {
            if bytes[pos] == 0x3B { return pos }
            pos += 1
        }
        return nil
    }

    private static func appendResolvedEntity(
        _ bytes: UnsafeBufferPointer<UInt8>,
        entityRange: Range<Int>,
        into output: inout [UInt8]
    ) -> Bool {
        let len = entityRange.count
        let start = entityRange.lowerBound
        if len == 2, bytes[start] == 0x6C, bytes[start + 1] == 0x74 {
            output.append(0x3C); return true
        }
        if len == 2, bytes[start] == 0x67, bytes[start + 1] == 0x74 {
            output.append(0x3E); return true
        }
        if len == 3, bytes[start] == 0x61, bytes[start + 1] == 0x6D, bytes[start + 2] == 0x70 {
            output.append(0x26); return true
        }
        if len == 4, bytes[start] == 0x71, bytes[start + 1] == 0x75, bytes[start + 2] == 0x6F, bytes[start + 3] == 0x74 {
            output.append(0x22); return true
        }
        if len == 4, bytes[start] == 0x61, bytes[start + 1] == 0x70, bytes[start + 2] == 0x6F, bytes[start + 3] == 0x73 {
            output.append(0x27); return true
        }
        if len >= 2, bytes[start] == 0x23 {
            return appendNumericCharacterReference(bytes, range: (start + 1)..<entityRange.upperBound, into: &output)
        }
        return false
    }

    private static func appendNumericCharacterReference(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        into output: inout [UInt8]
    ) -> Bool {
        guard !range.isEmpty else { return false }
        var pos = range.lowerBound
        var codePoint: UInt32 = 0
        if bytes[pos] == 0x78 || bytes[pos] == 0x58 {
            pos += 1
            guard pos < range.upperBound else { return false }
            while pos < range.upperBound {
                let byte = bytes[pos]
                let digit: UInt32
                if byte >= 0x30, byte <= 0x39 {
                    digit = UInt32(byte - 0x30)
                } else if byte >= 0x41, byte <= 0x46 {
                    digit = UInt32(byte - 0x41 + 10)
                } else if byte >= 0x61, byte <= 0x66 {
                    digit = UInt32(byte - 0x61 + 10)
                } else {
                    return false
                }
                codePoint = (codePoint << 4) | digit
                if codePoint > 0x10FFFF { return false }
                pos += 1
            }
        } else {
            while pos < range.upperBound {
                let byte = bytes[pos]
                guard byte >= 0x30, byte <= 0x39 else { return false }
                codePoint = codePoint * 10 + UInt32(byte - 0x30)
                if codePoint > 0x10FFFF { return false }
                pos += 1
            }
        }
        guard let scalar = UnicodeScalar(codePoint) else { return false }
        for utf8Byte in String(scalar).utf8 {
            output.append(utf8Byte)
        }
        return true
    }

    static func parseNonNegativeInt(_ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> Int? {
        guard !range.isEmpty else { return nil }
        var value = 0
        for pos in range {
            let byte = bytes[pos]
            guard byte >= 0x30, byte <= 0x39 else { return nil }
            if value > 100_000_000 { return nil }
            value = value * 10 + Int(byte - 0x30)
        }
        return value
    }

    static func parsePositiveInt(_ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> Int? {
        guard let val = parseNonNegativeInt(bytes, range: range), val > 0 else { return nil }
        return val
    }

    static func parseA1Coordinates(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>
    ) -> (row: Int?, column: Int)? {
        var col = 0
        var pos = range.lowerBound
        while pos < range.upperBound {
            let byte = bytes[pos]
            if byte == 0x24 {
                pos += 1
                continue
            }
            if byte >= 0x41, byte <= 0x5A {
                col = col * 26 + Int(byte - 0x41) + 1
            } else if byte >= 0x61, byte <= 0x7A {
                col = col * 26 + Int(byte - 0x61) + 1
            } else {
                break
            }
            if col > 16_384 { return nil }
            pos += 1
        }
        guard col > 0 else { return nil }
        while pos < range.upperBound && bytes[pos] == 0x24 {
            pos += 1
        }
        if pos < range.upperBound {
            let rowVal = parsePositiveInt(bytes, range: pos..<range.upperBound)
            return (rowVal, col)
        }
        return (nil, col)
    }

    static func parseColumnFromA1Ref(_ bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>) -> Int? {
        parseA1Coordinates(bytes, range: range)?.column
    }

    /// Strips `_xlfn.`, `_xlws.`, `_xleta.`, and `_xlpm.` prefixes outside string literals,
    /// quoted sheet names, and structured references.
    static func stripExcelFormulaPrefixes(_ raw: String) -> String {
        guard raw.contains("_xl") || raw.contains("_XL") else { return raw }
        let chars = Array(raw)
        let n = chars.count
        var out = String()
        out.reserveCapacity(n)
        var i = 0
        let prefixes: [[Character]] = [
            Array("_xlfn."), Array("_xlws."), Array("_xleta."), Array("_xlpm.")
        ]

        while i < n {
            let ch = chars[i]
            if ch == "\"" {
                out.append(ch); i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "\"" {
                        if i + 1 < n && chars[i + 1] == "\"" {
                            out.append(chars[i + 1]); i += 2; continue
                        }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            if ch == "'" {
                out.append(ch); i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "'" {
                        if i + 1 < n && chars[i + 1] == "'" {
                            out.append(chars[i + 1]); i += 2; continue
                        }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            if ch == "[" {
                var depth = 0
                while i < n {
                    let c = chars[i]
                    if c == "'" && i + 1 < n {
                        out.append(c); out.append(chars[i + 1]); i += 2; continue
                    }
                    out.append(c)
                    if c == "[" { depth += 1 } else if c == "]" {
                        depth -= 1
                        if depth <= 0 { i += 1; break }
                    }
                    i += 1
                }
                continue
            }

            let prevIsIdent: Bool = {
                guard i > 0 else { return false }
                let p = chars[i - 1]
                return p.isLetter || p.isNumber || p == "_" || p == "." || p == "\\"
            }()

            if !prevIsIdent && ch == "_" {
                var strippedAny = false
                while i < n && chars[i] == "_" {
                    var matched = false
                    for pref in prefixes where i + pref.count <= n {
                        var ok = true
                        for k in 0..<pref.count where chars[i + k].lowercased() != String(pref[k]) {
                            ok = false; break
                        }
                        if ok {
                            i += pref.count
                            matched = true
                            strippedAny = true
                            break
                        }
                    }
                    if !matched { break }
                }
                if strippedAny { continue }
            }
            out.append(ch)
            i += 1
        }
        return out
    }
}

// MARK: - Low-Level UTF-8 XML Byte Slice Cursor Primitives

extension WorksheetByteScannerPrimitives {
    static func scanSimpleElementText(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        closeAscii: StaticString,
        limit: Int
    ) -> (textRange: Range<Int>, nextCursor: Int) {
        var cursor = start
        while cursor < limit {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                return (start..<limit, limit)
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                let afterClose = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                if sliceEqualsASCII(bytes, range: closeTag.range, ascii: closeAscii) {
                    return (start..<ltPos, afterClose)
                }
                cursor = afterClose
            } else {
                cursor = findTagEnd(bytes, from: ltPos + 1, limit: limit)
            }
        }
        return (start..<limit, limit)
    }

    static func skipElementSubtree(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int {
        var cursor = start
        var depth = 1
        while cursor < limit && depth > 0 {
            guard let ltPos = findByte(0x3C, in: bytes, from: cursor, limit: limit) else {
                return limit
            }
            if let skipped = skipSpecialConstruct(bytes, at: ltPos, limit: limit) {
                cursor = skipped
                continue
            }
            if ltPos + 1 < limit, bytes[ltPos + 1] == 0x2F {
                let closeTag = parseLocalTagSlice(bytes, from: ltPos + 2, limit: limit)
                cursor = findTagEnd(bytes, from: closeTag.afterName, limit: limit)
                depth -= 1
            } else {
                let openTag = parseLocalTagSlice(bytes, from: ltPos + 1, limit: limit)
                let headerEnd = scanTagHeaderEnd(bytes, from: openTag.afterName, limit: limit)
                cursor = headerEnd.afterGt
                if !headerEnd.isSelfClosing {
                    depth += 1
                }
            }
        }
        return cursor
    }

    static func findByte(
        _ target: UInt8,
        in bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int? {
        var pos = start
        while pos < limit {
            if bytes[pos] == target { return pos }
            pos += 1
        }
        return nil
    }

    static func skipSpecialConstruct(
        _ bytes: UnsafeBufferPointer<UInt8>,
        at ltPos: Int,
        limit: Int
    ) -> Int? {
        guard ltPos + 1 < limit else { return limit }
        let second = bytes[ltPos + 1]
        if second == 0x3F {
            var pos = ltPos + 2
            while pos + 1 < limit {
                if bytes[pos] == 0x3F, bytes[pos + 1] == 0x3E { return pos + 2 }
                pos += 1
            }
            return limit
        }
        guard second == 0x21 else { return nil }
        if ltPos + 3 < limit, bytes[ltPos + 2] == 0x2D, bytes[ltPos + 3] == 0x2D {
            var pos = ltPos + 4
            while pos + 2 < limit {
                if bytes[pos] == 0x2D, bytes[pos + 1] == 0x2D, bytes[pos + 2] == 0x3E {
                    return pos + 3
                }
                pos += 1
            }
            return limit
        }
        if ltPos + 8 < limit,
           bytes[ltPos + 2] == 0x5B, bytes[ltPos + 3] == 0x43, bytes[ltPos + 4] == 0x44,
           bytes[ltPos + 5] == 0x41, bytes[ltPos + 6] == 0x54, bytes[ltPos + 7] == 0x41,
           bytes[ltPos + 8] == 0x5B {
            var pos = ltPos + 9
            while pos + 2 < limit {
                if bytes[pos] == 0x5D, bytes[pos + 1] == 0x5D, bytes[pos + 2] == 0x3E {
                    return pos + 3
                }
                pos += 1
            }
            return limit
        }
        return findTagEnd(bytes, from: ltPos + 2, limit: limit)
    }

    static func parseLocalTagSlice(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> (range: Range<Int>, afterName: Int) {
        var pos = start
        var localStart = start
        while pos < limit {
            let byte = bytes[pos]
            if isXMLWhitespace(byte) || byte == 0x3E || byte == 0x2F { break }
            if byte == 0x3A { localStart = pos + 1 }
            pos += 1
        }
        return (localStart..<pos, pos)
    }

    static func scanTagHeaderEnd(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> (isSelfClosing: Bool, afterGt: Int) {
        var pos = start
        var activeQuote: UInt8 = 0
        var prevNonSpace: UInt8 = 0
        while pos < limit {
            let byte = bytes[pos]
            if activeQuote != 0 {
                if byte == activeQuote { activeQuote = 0 }
            } else if byte == 0x22 || byte == 0x27 {
                activeQuote = byte
                prevNonSpace = byte
            } else if byte == 0x3E {
                return (prevNonSpace == 0x2F, pos + 1)
            } else if !isXMLWhitespace(byte) {
                prevNonSpace = byte
            }
            pos += 1
        }
        return (false, limit)
    }

    static func findTagEnd(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int
    ) -> Int {
        scanTagHeaderEnd(bytes, from: start, limit: limit).afterGt
    }

    static func scanAttributes(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        limit: Int,
        onAttribute: (Range<Int>, Range<Int>) -> Void
    ) -> (isSelfClosing: Bool, afterGt: Int) {
        var pos = start
        var isSelfClosing = false
        while pos < limit {
            while pos < limit, isXMLWhitespace(bytes[pos]) { pos += 1 }
            guard pos < limit else { break }
            if bytes[pos] == 0x3E { return (isSelfClosing, pos + 1) }
            if bytes[pos] == 0x2F {
                isSelfClosing = true
                pos += 1
                continue
            }

            var localNameStart = pos
            while pos < limit {
                let byte = bytes[pos]
                if isXMLWhitespace(byte) || byte == 0x3D || byte == 0x3E || byte == 0x2F { break }
                if byte == 0x3A { localNameStart = pos + 1 }
                pos += 1
            }
            let nameRange = localNameStart..<pos
            while pos < limit, isXMLWhitespace(bytes[pos]) { pos += 1 }
            guard pos < limit, bytes[pos] == 0x3D else { continue }
            pos += 1
            while pos < limit, isXMLWhitespace(bytes[pos]) { pos += 1 }
            guard pos < limit else { break }
            let quote = bytes[pos]
            if quote == 0x22 || quote == 0x27 {
                pos += 1
                let valStart = pos
                while pos < limit, bytes[pos] != quote { pos += 1 }
                onAttribute(nameRange, valStart..<pos)
                if pos < limit { pos += 1 }
            }
        }
        return (isSelfClosing, limit)
    }

    static func sliceEqualsASCII(
        _ bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        ascii: StaticString
    ) -> Bool {
        guard range.count == ascii.utf8CodeUnitCount else { return false }
        return ascii.withUTF8Buffer { target in
            var offset = 0
            while offset < range.count {
                if bytes[range.lowerBound + offset] != target[offset] { return false }
                offset += 1
            }
            return true
        }
    }

    static func isXMLWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}
