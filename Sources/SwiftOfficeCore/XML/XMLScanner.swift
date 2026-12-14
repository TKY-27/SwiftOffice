import Foundation

// MARK: - Element Tree, Attribute, Entity & UTF-8 Scalar Scanning

extension XMLTreeParser.Scanner {
    mutating func parseRootTree() throws(OfficeError) -> XMLElement {
        var stack: [XMLTreeParser.ElementFrame] = []
        stack.reserveCapacity(16)

        var (firstFrame, firstSelfClosing) = try parseOpeningTag(nextDepth: 1, inheritedPreserveSpace: false)
        if firstSelfClosing {
            return firstFrame.build()
        }
        stack.append(firstFrame)

        while !stack.isEmpty {
            guard !isEOF else {
                throw .malformedXML(part: partName, reason: "Unclosed element '<\(stack[stack.count - 1].name)>'")
            }

            if buf[pos] == 0x3C {
                if let finishedRoot = try processTagOrMarkup(stack: &stack) {
                    return finishedRoot
                }
            } else {
                let (text, hadEntity) = try readCharacterData()
                stack[stack.count - 1].appendText(text, isProtected: hadEntity)
            }
        }

        throw .malformedXML(part: partName, reason: "Missing root element")
    }

    private mutating func processTagOrMarkup(
        stack: inout [XMLTreeParser.ElementFrame]
    ) throws(OfficeError) -> XMLElement? {
        if matchesASCII("<!--") {
            try skipComment()
            return nil
        }
        if matchesASCII("<?") {
            try skipProcessingInstruction()
            return nil
        }
        if matchesASCII("<![CDATA[") {
            let cdata = try readCDATA()
            stack[stack.count - 1].appendText(cdata, isProtected: true)
            return nil
        }
        if matchesASCIICaseInsensitive("<!ENTITY") {
            throw .securityLimitExceeded("XML entity declarations are prohibited")
        }
        if matchesASCII("</") {
            return try processClosingTag(stack: &stack)
        }
        if matchesASCII("<!") {
            throw .malformedXML(part: partName, reason: "Unexpected markup declaration inside element")
        }

        let parentIdx = stack.count - 1
        let inheritedPreserve = stack[parentIdx].preserveSpace
        var (childFrame, selfClosing) = try parseOpeningTag(
            nextDepth: stack.count + 1,
            inheritedPreserveSpace: inheritedPreserve
        )
        stack[parentIdx].flushText()
        stack[parentIdx].hasElementChild = true
        if selfClosing {
            stack[parentIdx].children.append(.element(childFrame.build()))
        } else {
            stack.append(childFrame)
        }
        return nil
    }

    private mutating func processClosingTag(
        stack: inout [XMLTreeParser.ElementFrame]
    ) throws(OfficeError) -> XMLElement? {
        pos += 2
        let closeRange = try readNameRange()
        skipWhitespace()
        guard !isEOF, buf[pos] == 0x3E else {
            let closingName = decodeSlice(closeRange)
            throw .malformedXML(part: partName, reason: "Expected '>' after closing tag '</\(closingName)>'")
        }
        pos += 1

        var current = stack.removeLast()
        guard sliceEqualsString(closeRange, current.name) else {
            let closingName = decodeSlice(closeRange)
            throw .malformedXML(
                part: partName,
                reason: "Mismatched closing tag '</\(closingName)>', expected '</\(current.name)>'"
            )
        }
        let built = current.build()
        if stack.isEmpty {
            return built
        }
        let parentIdx = stack.count - 1
        stack[parentIdx].flushText()
        stack[parentIdx].hasElementChild = true
        stack[parentIdx].children.append(.element(built))
        return nil
    }

    mutating func parseOpeningTag(
        nextDepth: Int,
        inheritedPreserveSpace: Bool
    ) throws(OfficeError) -> (XMLTreeParser.ElementFrame, Bool) {
        guard !isEOF, buf[pos] == 0x3C else {
            throw .malformedXML(part: partName, reason: "Expected '<' at start of element")
        }
        pos += 1

        if nextDepth > limits.maxXMLDepth {
            throw .securityLimitExceeded(
                "XML nesting depth (\(nextDepth)) exceeds maximum limit of \(limits.maxXMLDepth)"
            )
        }
        nodeCount += 1
        if nodeCount > limits.maxXMLNodeCount {
            throw .securityLimitExceeded(
                "XML node count (\(nodeCount)) exceeds maximum limit of \(limits.maxXMLNodeCount)"
            )
        }

        let elementNameRange = try readNameRange()
        let elementName = interner.intern(elementNameRange, in: buf)
        var attributes: [XMLAttribute] = []
        var seenAttrRanges = XMLTreeParser.InlineAttrRanges()

        while !isEOF {
            let hadWhitespace = skipWhitespace()
            guard !isEOF else {
                throw .malformedXML(part: partName, reason: "Unterminated opening tag '<\(elementName)>'")
            }

            if buf[pos] == 0x3E {
                pos += 1
                let frame = XMLTreeParser.ElementFrame(
                    name: elementName,
                    attributes: attributes,
                    inheritedPreserveSpace: inheritedPreserveSpace
                )
                return (frame, false)
            }
            if matchesASCII("/>") {
                pos += 2
                let frame = XMLTreeParser.ElementFrame(
                    name: elementName,
                    attributes: attributes,
                    inheritedPreserveSpace: inheritedPreserveSpace
                )
                return (frame, true)
            }

            if !hadWhitespace {
                let msg = "Expected whitespace before attribute in '<\(elementName)>'"
                throw .malformedXML(part: partName, reason: msg)
            }

            let attr = try parseSingleAttribute(
                elementName: elementName,
                currentCount: attributes.count,
                seenAttrRanges: &seenAttrRanges
            )
            attributes.append(attr)
        }

        throw .malformedXML(part: partName, reason: "Unterminated opening tag '<\(elementName)>'")
    }

    private mutating func parseSingleAttribute(
        elementName: String,
        currentCount: Int,
        seenAttrRanges: inout XMLTreeParser.InlineAttrRanges
    ) throws(OfficeError) -> XMLAttribute {
        let maxElementAttrs = min(1_024, max(1, limits.maxXMLNodeCount))
        if currentCount >= maxElementAttrs {
            let msg = "XML attribute count on '<\(elementName)>' exceeds maximum limit of \(maxElementAttrs)"
            throw .securityLimitExceeded(msg)
        }
        attributeCount += 1
        let (scaledAttrCap, attrOv) = limits.maxXMLNodeCount.multipliedReportingOverflow(by: 4)
        let maxTotalAttrs = attrOv ? Int.max : scaledAttrCap
        if attributeCount > maxTotalAttrs {
            throw .securityLimitExceeded(
                "XML attribute count (\(attributeCount)) exceeds maximum limit of \(maxTotalAttrs)"
            )
        }

        let attrNameRange = try readNameRange()
        if !seenAttrRanges.insertIfUnique(attrNameRange, in: buf) {
            let attrName = decodeSlice(attrNameRange)
            throw .malformedXML(part: partName, reason: "Duplicate attribute '\(attrName)' on '<\(elementName)>'")
        }
        let attrName = interner.intern(attrNameRange, in: buf)

        skipWhitespace()
        guard !isEOF, buf[pos] == 0x3D else {
            throw .malformedXML(part: partName, reason: "Expected '=' after attribute '\(attrName)'")
        }
        pos += 1
        skipWhitespace()
        let attrValue = try readAttributeValue()
        return XMLAttribute(attrName, attrValue)
    }

    private mutating func readAttributeValue() throws(OfficeError) -> String {
        guard !isEOF, buf[pos] == 0x22 || buf[pos] == 0x27 else {
            throw .malformedXML(part: partName, reason: "Expected quoted attribute value")
        }
        let quote = buf[pos]
        pos += 1

        guard let base = buf.baseAddress else {
            throw .malformedXML(part: partName, reason: "Unterminated attribute value")
        }
        let total = buf.count

        let vSpace = SIMD16<UInt8>(repeating: 0x20)
        let vDel = SIMD16<UInt8>(repeating: 0x7F)
        let vQuote = SIMD16<UInt8>(repeating: quote)
        let vLt = SIMD16<UInt8>(repeating: 0x3C)
        let vAmp = SIMD16<UInt8>(repeating: 0x26)

        var result = ""
        var hasFlushed = false
        var chunkStart = pos

        while pos < total {
            while pos + 16 <= total {
                let vec = UnsafeRawPointer(base + pos).loadUnaligned(as: SIMD16<UInt8>.self)
                let stop = (vec .< vSpace)
                    .| (vec .>= vDel)
                    .| (vec .== vQuote)
                    .| (vec .== vLt)
                    .| (vec .== vAmp)
                if !any(stop) {
                    pos += 16
                } else {
                    break
                }
            }

            guard pos < total else { break }
            let byte = base[pos]

            if byte == quote {
                if !hasFlushed {
                    let slice = UnsafeBufferPointer(start: base + chunkStart, count: pos - chunkStart)
                    pos += 1
                    return String(decoding: slice, as: UTF8.self)
                }
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                pos += 1
                return result
            }
            if byte == 0x3C {
                throw .malformedXML(part: partName, reason: "Unescaped '<' in attribute value")
            }
            if byte == 0x26 {
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                hasFlushed = true
                let decoded = try readEntityReference()
                result.unicodeScalars.append(decoded)
                chunkStart = pos
                continue
            }
            if byte == 0x09 || byte == 0x0A || byte == 0x0D {
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                hasFlushed = true
                if byte == 0x0D && pos + 1 < total && base[pos + 1] == 0x0A {
                    pos += 2
                } else {
                    pos += 1
                }
                result.append(" ")
                chunkStart = pos
                continue
            }
            try validateAndAdvanceScalar()
        }

        throw .malformedXML(part: partName, reason: "Unterminated attribute value")
    }

    private mutating func readCharacterData() throws(OfficeError) -> (text: String, hadEntity: Bool) {
        guard let base = buf.baseAddress else { return ("", false) }
        let total = buf.count

        let vSpace = SIMD16<UInt8>(repeating: 0x20)
        let vDel = SIMD16<UInt8>(repeating: 0x7F)
        let vLt = SIMD16<UInt8>(repeating: 0x3C)
        let vAmp = SIMD16<UInt8>(repeating: 0x26)
        let vBracket = SIMD16<UInt8>(repeating: 0x5D)

        var result = ""
        var hasFlushed = false
        var hadEntity = false
        var chunkStart = pos

        while pos < total {
            while pos + 16 <= total {
                let vec = UnsafeRawPointer(base + pos).loadUnaligned(as: SIMD16<UInt8>.self)
                let stop = (vec .< vSpace)
                    .| (vec .>= vDel)
                    .| (vec .== vLt)
                    .| (vec .== vAmp)
                    .| (vec .== vBracket)
                if !any(stop) {
                    pos += 16
                } else {
                    break
                }
            }

            guard pos < total else { break }
            let byte = base[pos]

            if byte == 0x3C {
                break
            }
            if byte == 0x5D && pos + 2 < total && base[pos + 1] == 0x5D && base[pos + 2] == 0x3E {
                throw .malformedXML(part: partName, reason: "Unescaped ']]>' is not permitted in character data")
            }
            if byte == 0x26 {
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                hasFlushed = true
                hadEntity = true
                let decoded = try readEntityReference()
                result.unicodeScalars.append(decoded)
                chunkStart = pos
                continue
            }
            if byte == 0x0D {
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                hasFlushed = true
                if pos + 1 < total && base[pos + 1] == 0x0A {
                    pos += 2
                } else {
                    pos += 1
                }
                result.append("\n")
                chunkStart = pos
                continue
            }
            try validateAndAdvanceScalar()
        }

        if !hasFlushed {
            let slice = UnsafeBufferPointer(start: base + chunkStart, count: pos - chunkStart)
            return (String(decoding: slice, as: UTF8.self), false)
        }
        if chunkStart < pos {
            result.append(decodeSlice(chunkStart..<pos))
        }
        return (result, hadEntity)
    }

    private mutating func readCDATA() throws(OfficeError) -> String {
        pos += 9 // skip "<![CDATA["
        var result = ""
        var hasFlushed = false
        var chunkStart = pos

        while pos + 2 < buf.count {
            if buf[pos] == 0x5D && buf[pos + 1] == 0x5D && buf[pos + 2] == 0x3E {
                if !hasFlushed {
                    let out = decodeSlice(chunkStart..<pos)
                    pos += 3
                    return out
                }
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                pos += 3
                return result
            }
            if buf[pos] == 0x0D {
                if chunkStart < pos {
                    result.append(decodeSlice(chunkStart..<pos))
                }
                hasFlushed = true
                if buf[pos + 1] == 0x0A {
                    pos += 2
                } else {
                    pos += 1
                }
                result.append("\n")
                chunkStart = pos
                continue
            }
            try validateAndAdvanceScalar()
        }

        throw .malformedXML(part: partName, reason: "Unterminated CDATA section")
    }

    private mutating func readEntityReference() throws(OfficeError) -> Unicode.Scalar {
        pos += 1 // skip '&'
        guard !isEOF else {
            throw .malformedXML(part: partName, reason: "Empty or unterminated entity reference")
        }

        if buf[pos] == 0x23 {
            return try readNumericCharacterReference()
        }
        return try readNamedEntityReference()
    }

    private mutating func readNumericCharacterReference() throws(OfficeError) -> Unicode.Scalar {
        let start = pos
        pos += 1
        guard !isEOF else {
            throw .malformedXML(part: partName, reason: "Unterminated character reference")
        }

        // 'x' (strict lowercase per XML 1.0 [66])
        if buf[pos] == 0x78 {
            pos += 1
            return try scanNumericReferenceDigits(start: start, isHex: true)
        }
        return try scanNumericReferenceDigits(start: start, isHex: false)
    }

    private mutating func scanNumericReferenceDigits(start: Int, isHex: Bool) throws(OfficeError) -> Unicode.Scalar {
        let digitStart = pos
        var acc: UInt64 = 0
        var overflowed = false
        var scanned = 0
        let kindLabel = isHex ? "hex" : "decimal"

        while !isEOF && buf[pos] != 0x3B {
            scanned += 1
            if scanned > 64 {
                throw .malformedXML(part: partName, reason: "Character reference exceeds maximum length")
            }
            let digitVal: UInt64
            if isHex {
                guard let hex = hexDigit(buf[pos]) else {
                    throw .malformedXML(part: partName, reason: "Invalid hex character reference")
                }
                digitVal = UInt64(hex)
                if !overflowed {
                    acc = (acc << 4) | digitVal
                }
            } else {
                let byte = buf[pos]
                guard byte >= 0x30 && byte <= 0x39 else {
                    throw .malformedXML(part: partName, reason: "Invalid decimal character reference")
                }
                digitVal = UInt64(byte - 0x30)
                if !overflowed {
                    acc = acc * 10 + digitVal
                }
            }
            if acc > 0x10_FFFF {
                overflowed = true
            }
            pos += 1
        }

        guard !isEOF, pos > digitStart else {
            throw .malformedXML(part: partName, reason: "Empty or unterminated \(kindLabel) character reference")
        }
        pos += 1 // skip ';'
        guard !overflowed,
              let code = UInt32(exactly: acc),
              XMLWriter.isValidXMLScalar(code),
              let scalar = Unicode.Scalar(code) else {
            let raw = decodeSlice(start..<(pos - 1))
            throw .malformedXML(part: partName, reason: "Invalid \(kindLabel) character reference '&\(raw);'")
        }
        return scalar
    }

    private mutating func readNamedEntityReference() throws(OfficeError) -> Unicode.Scalar {
        let start = pos
        var scanned = 0
        while !isEOF && buf[pos] != 0x3B {
            let byte = buf[pos]
            if XMLTreeParser.isXMLWhitespaceByte(byte) || byte == 0x3C || byte == 0x26 {
                throw .malformedXML(part: partName, reason: "Unterminated entity reference")
            }
            scanned += 1
            if scanned > 16 {
                throw .malformedXML(part: partName, reason: "Unknown or oversized entity reference")
            }
            pos += 1
        }
        guard !isEOF, pos > start else {
            throw .malformedXML(part: partName, reason: "Empty or unterminated entity reference")
        }
        let nameRange = start..<pos
        pos += 1 // skip ';'

        if sliceEqualsASCII(nameRange, "amp") { return "&" }
        if sliceEqualsASCII(nameRange, "lt") { return "<" }
        if sliceEqualsASCII(nameRange, "gt") { return ">" }
        if sliceEqualsASCII(nameRange, "quot") { return "\"" }
        if sliceEqualsASCII(nameRange, "apos") { return "'" }

        let token = decodeSlice(nameRange)
        throw .malformedXML(part: partName, reason: "Unknown entity reference '&\(token);'")
    }

    mutating func readNameRange() throws(OfficeError) -> Range<Int> {
        guard !isEOF else {
            throw .malformedXML(part: partName, reason: "Unexpected end of XML while expecting name")
        }
        let start = pos
        let first = buf[pos]
        if isASCIINameStartByte(first) {
            pos += 1
        } else if first >= 0x80 {
            let scalar = try decodeAndAdvanceMultibyteScalar()
            guard XMLWriter.isValidXMLNameStartScalar(scalar) else {
                throw .malformedXML(part: partName, reason: "Invalid XML name start character")
            }
        } else {
            throw .malformedXML(part: partName, reason: "Invalid XML name start character")
        }

        while !isEOF {
            let byte = buf[pos]
            if isASCIINameCharByte(byte) {
                pos += 1
            } else if byte >= 0x80 {
                let saved = pos
                let scalar = try decodeAndAdvanceMultibyteScalar()
                if !XMLWriter.isValidXMLNameScalar(scalar) {
                    pos = saved
                    break
                }
            } else {
                break
            }
        }
        return start..<pos
    }

    @inline(__always)
    private func isASCIINameStartByte(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x5F
            || byte == 0x3A
    }

    @inline(__always)
    private func isASCIINameCharByte(_ byte: UInt8) -> Bool {
        isASCIINameStartByte(byte)
            || (byte >= 0x30 && byte <= 0x39)
            || byte == 0x2D
            || byte == 0x2E
    }

    @inline(__always)
    mutating func validateAndAdvanceScalar() throws(OfficeError) {
        let byte = buf[pos]
        if byte < 0x80 {
            if byte >= 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                pos += 1
                return
            }
            let hex = String(byte, radix: 16, uppercase: true)
            throw .malformedXML(part: partName, reason: "Illegal XML character 0x\(hex)")
        }
        _ = try decodeAndAdvanceMultibyteScalar()
    }

    private mutating func decodeAndAdvanceMultibyteScalar() throws(OfficeError) -> UInt32 {
        let b0 = buf[pos]
        if b0 >= 0xC2 && b0 <= 0xDF {
            return try decode2ByteUTF8(b0: b0)
        }
        if b0 >= 0xE0 && b0 <= 0xEF {
            return try decode3ByteUTF8(b0: b0)
        }
        if b0 >= 0xF0 && b0 <= 0xF4 {
            return try decode4ByteUTF8(b0: b0)
        }
        throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
    }

    private mutating func decode2ByteUTF8(b0: UInt8) throws(OfficeError) -> UInt32 {
        guard buf.count - pos >= 2 else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        let b1 = buf[pos + 1]
        guard (b1 & 0xC0) == 0x80 else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        pos += 2
        return (UInt32(b0 & 0x1F) << 6) | UInt32(b1 & 0x3F)
    }

    private mutating func decode3ByteUTF8(b0: UInt8) throws(OfficeError) -> UInt32 {
        guard buf.count - pos >= 3 else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        let b1 = buf[pos + 1]
        let b2 = buf[pos + 2]
        guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        if b0 == 0xE0 && b1 < 0xA0 {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        if b0 == 0xED && b1 >= 0xA0 {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 surrogate sequence")
        }
        let scalar = (UInt32(b0 & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
        if scalar == 0xFFFE || scalar == 0xFFFF {
            let hex = String(scalar, radix: 16, uppercase: true)
            throw .malformedXML(part: partName, reason: "Illegal XML character 0x\(hex)")
        }
        pos += 3
        return scalar
    }

    private mutating func decode4ByteUTF8(b0: UInt8) throws(OfficeError) -> UInt32 {
        guard buf.count - pos >= 4 else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        let b1 = buf[pos + 1]
        let b2 = buf[pos + 2]
        let b3 = buf[pos + 3]
        guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 >= 0x90) {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        pos += 4
        return (UInt32(b0 & 0x07) << 18)
            | (UInt32(b1 & 0x3F) << 12)
            | (UInt32(b2 & 0x3F) << 6)
            | UInt32(b3 & 0x3F)
    }

    @inline(__always)
    private func hexDigit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}
