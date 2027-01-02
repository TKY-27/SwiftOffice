import Foundation

/// The declarations on a start tag apply to all its attributes, including those written before them.
struct XMLAttributeScope {
    private struct ExpandedName: Hashable {
        let namespace: ExactText
        let localName: ExactText
    }

    private var prefixes: [ExactText: ExactText] = [ExactText("xml"): ExactText("http://www.w3.org/XML/1998/namespace")]
    private var namespaceCount = 0
    private(set) var preserveSpace = false
    private(set) var explicitDefaultSpace = false

    func applying(_ attributes: [XMLAttribute], part: String) throws(OfficeError) -> Self {
        var scope = self
        scope.explicitDefaultSpace = false
        var names: Set<ExactText> = []
        var qualifiedCount = 0
        for (index, attribute) in attributes.enumerated() {
            let name = attribute.name
            let duplicate = attributes.count <= 4
                ? attributes[..<index].contains { $0.name.isExactly(name) }
                : !names.insert(ExactText(name)).inserted
            if duplicate { throw .damaged("Duplicate attribute '\(name)'", part: part) }

            if attribute.isNamespaceDeclaration {
                scope.namespaceCount += 1
                guard scope.namespaceCount <= XMLTreeParser.maxNamespaces else {
                    throw .limitExceeded("More than \(XMLTreeParser.maxNamespaces) XML namespaces are in effect in \(part)")
                }
                if name != "xmlns" { scope.prefixes[ExactText(attribute.localName)] = ExactText(attribute.value) }
            } else if name.utf8.contains(0x3A) {
                qualifiedCount += 1
                if name == "xml:space" {
                    scope.explicitDefaultSpace = attribute.value == "default"
                    if scope.explicitDefaultSpace { scope.preserveSpace = false }
                    if attribute.value == "preserve" { scope.preserveSpace = true }
                }
            }
        }
        guard qualifiedCount > 1 else { return scope }
        var expanded: Set<ExpandedName> = []
        for attribute in attributes where !attribute.isNamespaceDeclaration {
            guard let prefix = attribute.prefix, let uri = scope.prefixes[ExactText(prefix)] else { continue }
            let name = ExpandedName(namespace: uri, localName: ExactText(attribute.localName))
            guard expanded.insert(name).inserted else {
                throw .damaged("Duplicate attribute '\(attribute.name)' after namespace resolution", part: part)
            }
        }
        return scope
    }
}

// MARK: - Element Tree, Attribute, Entity and UTF-8 Scalar Scanning

extension XMLTreeParser.Scanner {
    mutating func parseRootTree(
        stream requestedStream: XMLTreeParser.StreamedElement?,
        _ body: (XMLElement) throws(OfficeError) -> Void
    ) throws(OfficeError) -> XMLElement {
        var stream = requestedStream
        var stack: [XMLTreeParser.ElementFrame] = []
        stack.reserveCapacity(16)

        var (firstFrame, firstSelfClosing) = try parseOpeningTag(nextDepth: 1, inheriting: XMLAttributeScope())
        if firstSelfClosing {
            return firstFrame.build()
        }
        stack.append(firstFrame)
        var retainedCounts = (nodes: nodeCount, attributes: attributeCount)

        while !stack.isEmpty {
            guard !isEOF else {
                throw .damaged("Unclosed element '<\(stack[stack.count - 1].name)>'", part: partName)
            }

            if buf[pos] == 0x3C {
                if let stream, stack.count == stream.parent.count {
                    retainedCounts = (nodeCount, attributeCount)
                }
                if let finishedRoot = try processTagOrMarkup(stack: &stack, streamParentDepth: stream?.parent.count ?? 0) {
                    return finishedRoot
                }
                if let stream, stack.count == stream.parent.count,
                   case .element(let completed)? = stack[stack.count - 1].children.last,
                   nodeCount != retainedCounts.nodes, stream.matches(completed.name, in: stack) {
                    stack[stack.count - 1].removeStreamedChild()
                    (nodeCount, attributeCount) = retainedCounts
                    try body(completed)
                } else if let active = stream, stack.count == active.parent.count - 1,
                          case .element(let closed)? = stack[stack.count - 1].children.last,
                          active.isParent(closed.name, in: stack) {
                    // Only the first parent is streamed, matching readers that look up the first one in a tree.
                    stream = nil
                }
            } else {
                let (text, hadEntity) = try readCharacterData()
                stack[stack.count - 1].appendText(text, isProtected: hadEntity)
            }
        }

        throw .damaged("Missing root element", part: partName)
    }

    private mutating func processTagOrMarkup(
        stack: inout [XMLTreeParser.ElementFrame], streamParentDepth: Int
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
            throw .limitExceeded("XML entity declarations are prohibited")
        }
        if matchesASCII("</") {
            return try processClosingTag(stack: &stack)
        }
        if matchesASCII("<!") {
            throw .damaged("Unexpected markup declaration inside element", part: partName)
        }

        let parentIdx = stack.count - 1
        var (childFrame, selfClosing) = try parseOpeningTag(nextDepth: stack.count + 1, inheriting: stack[parentIdx].scope)
        stack[parentIdx].flushText()
        stack[parentIdx].hasElementChild = true
        if selfClosing {
            stack[parentIdx].children.append(.element(childFrame.build()))
        } else if childFrame.name == "c", stack[parentIdx].name == "row", stack.count >= streamParentDepth,
                  let cell = try simpleCell(depth: stack.count + 1, attributes: childFrame.attributes) {
            stack[parentIdx].children.append(.element(cell))
        } else {
            stack.append(childFrame)
        }
        return nil
    }

    /// The common SpreadsheetML cell has only literal tags around one or two text nodes.
    /// Consume it without intermediate frames, retaining the normal character and entity checks.
    private mutating func simpleCell(depth: Int, attributes: [XMLAttribute]) throws(OfficeError) -> XMLElement? {
        let start = pos
        let inline = matchesASCII("<is><t>")
        let formula = !inline && matchesASCII("<f>")
        let extra = inline || formula ? 2 : 1
        guard limits.maxXMLDepth - depth >= extra, limits.maxXMLNodeCount - nodeCount >= extra else { return nil }
        var children: [XMLChild] = []
        if inline {
            pos += 7
            let text = try readCharacterData().text
            guard matchesASCII("</t></is></c>") else { pos = start; return nil }
            pos += 13
            let t = XMLElement("t", children: text.isEmpty ? [] : [.text(text)])
            children = [.element(XMLElement("is", children: [.element(t)]))]
        } else {
            if formula {
                pos += 3
                let text = try readCharacterData().text
                guard matchesASCII("</f>") else { pos = start; return nil }
                pos += 4
                children.append(.element(XMLElement("f", children: text.isEmpty ? [] : [.text(text)])))
            }
            guard matchesASCII("<v>") else { pos = start; return nil }
            pos += 3
            let text = try readCharacterData().text
            guard matchesASCII("</v></c>") else { pos = start; return nil }
            pos += 8
            children.append(.element(XMLElement("v", children: text.isEmpty ? [] : [.text(text)])))
        }
        nodeCount += extra
        return XMLElement("c", attributes: attributes, children: children)
    }

    private mutating func processClosingTag(
        stack: inout [XMLTreeParser.ElementFrame]
    ) throws(OfficeError) -> XMLElement? {
        pos += 2
        let closeRange = try readNameRange()
        skipWhitespace()
        guard !isEOF, buf[pos] == 0x3E else {
            let closingName = decodeSlice(closeRange)
            throw .damaged("Expected '>' after closing tag '</\(closingName)>'", part: partName)
        }
        pos += 1

        var current = stack.removeLast()
        guard sliceEqualsString(closeRange, current.name) else {
            let closingName = decodeSlice(closeRange)
            throw .damaged("Mismatched closing tag '</\(closingName)>', expected '</\(current.name)>'", part: partName)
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
        inheriting parent: XMLAttributeScope
    ) throws(OfficeError) -> (XMLTreeParser.ElementFrame, Bool) {
        guard !isEOF, buf[pos] == 0x3C else {
            throw .damaged("Expected '<' at start of element", part: partName)
        }
        pos += 1

        if nextDepth > limits.maxXMLDepth {
            throw .limitExceeded(
                "XML nesting depth (\(nextDepth)) exceeds maximum limit of \(limits.maxXMLDepth)"
            )
        }
        nodeCount += 1
        if nodeCount > limits.maxXMLNodeCount {
            throw .limitExceeded(
                "XML node count (\(nodeCount)) exceeds maximum limit of \(limits.maxXMLNodeCount)"
            )
        }

        let elementNameRange = try readNameRange()
        let elementName = interner.intern(elementNameRange, in: buf)
        var attributes: [XMLAttribute] = []

        while !isEOF {
            let hadWhitespace = skipWhitespace()
            guard !isEOF else {
                throw .damaged("Unterminated opening tag '<\(elementName)>'", part: partName)
            }

            let selfClosing = matchesASCII("/>")
            if buf[pos] == 0x3E || selfClosing {
                pos += selfClosing ? 2 : 1
                let scope = try parent.applying(attributes, part: partName)
                return (XMLTreeParser.ElementFrame(name: elementName, attributes: attributes, scope: scope), selfClosing)
            }

            if !hadWhitespace {
                let msg = "Expected whitespace before attribute in '<\(elementName)>'"
                throw .damaged(msg, part: partName)
            }

            attributes.append(try parseSingleAttribute(elementName: elementName, currentCount: attributes.count))
        }

        throw .damaged("Unterminated opening tag '<\(elementName)>'", part: partName)
    }

    private mutating func parseSingleAttribute(
        elementName: String,
        currentCount: Int
    ) throws(OfficeError) -> XMLAttribute {
        let maxElementAttrs = min(1_024, max(1, limits.maxXMLNodeCount))
        if currentCount >= maxElementAttrs {
            let msg = "XML attribute count on '<\(elementName)>' exceeds maximum limit of \(maxElementAttrs)"
            throw .limitExceeded(msg)
        }
        attributeCount += 1
        let (scaledAttrCap, attrOv) = limits.maxXMLNodeCount.multipliedReportingOverflow(by: 4)
        let maxTotalAttrs = attrOv ? Int.max : scaledAttrCap
        if attributeCount > maxTotalAttrs {
            throw .limitExceeded(
                "XML attribute count (\(attributeCount)) exceeds maximum limit of \(maxTotalAttrs)"
            )
        }

        let attrNameRange = try readNameRange()
        let attrName = interner.intern(attrNameRange, in: buf)

        skipWhitespace()
        guard !isEOF, buf[pos] == 0x3D else {
            throw .damaged("Expected '=' after attribute '\(attrName)'", part: partName)
        }
        pos += 1
        skipWhitespace()
        let attrValue = try readAttributeValue()
        return XMLAttribute(attrName, attrValue)
    }

    private mutating func readAttributeValue() throws(OfficeError) -> String {
        guard !isEOF, buf[pos] == 0x22 || buf[pos] == 0x27 else {
            throw .damaged("Expected quoted attribute value", part: partName)
        }
        let quote = buf[pos]
        pos += 1

        guard let base = buf.baseAddress else {
            throw .damaged("Unterminated attribute value", part: partName)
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
                throw .damaged("Unescaped '<' in attribute value", part: partName)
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

        throw .damaged("Unterminated attribute value", part: partName)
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
                throw .damaged("Unescaped ']]>' is not permitted in character data", part: partName)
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

        throw .damaged("Unterminated CDATA section", part: partName)
    }

    private mutating func readEntityReference() throws(OfficeError) -> Unicode.Scalar {
        pos += 1 // skip '&'
        guard !isEOF else {
            throw .damaged("Empty or unterminated entity reference", part: partName)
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
            throw .damaged("Unterminated character reference", part: partName)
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
                throw .damaged("Character reference exceeds maximum length", part: partName)
            }
            let digitVal: UInt64
            if isHex {
                guard let hex = hexDigit(buf[pos]) else {
                    throw .damaged("Invalid hex character reference", part: partName)
                }
                digitVal = UInt64(hex)
                if !overflowed {
                    acc = (acc << 4) | digitVal
                }
            } else {
                let byte = buf[pos]
                guard byte >= 0x30 && byte <= 0x39 else {
                    throw .damaged("Invalid decimal character reference", part: partName)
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
            throw .damaged("Empty or unterminated \(kindLabel) character reference", part: partName)
        }
        pos += 1 // skip ';'
        guard !overflowed,
              let code = UInt32(exactly: acc),
              XMLWriter.isValidXMLScalar(code),
              let scalar = Unicode.Scalar(code) else {
            let raw = decodeSlice(start..<(pos - 1))
            throw .damaged("Invalid \(kindLabel) character reference '&\(raw);'", part: partName)
        }
        return scalar
    }

    private mutating func readNamedEntityReference() throws(OfficeError) -> Unicode.Scalar {
        let start = pos
        var scanned = 0
        while !isEOF && buf[pos] != 0x3B {
            let byte = buf[pos]
            if XMLTreeParser.isXMLWhitespaceByte(byte) || byte == 0x3C || byte == 0x26 {
                throw .damaged("Unterminated entity reference", part: partName)
            }
            scanned += 1
            if scanned > 16 {
                throw .damaged("Unknown or oversized entity reference", part: partName)
            }
            pos += 1
        }
        guard !isEOF, pos > start else {
            throw .damaged("Empty or unterminated entity reference", part: partName)
        }
        let nameRange = start..<pos
        pos += 1 // skip ';'

        if sliceEqualsASCII(nameRange, "amp") { return "&" }
        if sliceEqualsASCII(nameRange, "lt") { return "<" }
        if sliceEqualsASCII(nameRange, "gt") { return ">" }
        if sliceEqualsASCII(nameRange, "quot") { return "\"" }
        if sliceEqualsASCII(nameRange, "apos") { return "'" }

        let token = decodeSlice(nameRange)
        throw .damaged("Unknown entity reference '&\(token);'", part: partName)
    }

    mutating func readNameRange() throws(OfficeError) -> Range<Int> {
        guard !isEOF else {
            throw .damaged("Unexpected end of XML while expecting name", part: partName)
        }
        let start = pos
        let first = buf[pos]
        if isASCIINameStartByte(first) {
            pos += 1
        } else if first >= 0x80 {
            let scalar = try decodeAndAdvanceMultibyteScalar()
            guard XMLWriter.isValidXMLNameStartScalar(scalar) else {
                throw .damaged("Invalid XML name start character", part: partName)
            }
        } else {
            throw .damaged("Invalid XML name start character", part: partName)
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
            throw .damaged("Illegal XML character 0x\(hex)", part: partName)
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
        throw .damaged("Invalid UTF-8 byte sequence", part: partName)
    }

    private mutating func decode2ByteUTF8(b0: UInt8) throws(OfficeError) -> UInt32 {
        guard buf.count - pos >= 2 else {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        let b1 = buf[pos + 1]
        guard (b1 & 0xC0) == 0x80 else {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        pos += 2
        return (UInt32(b0 & 0x1F) << 6) | UInt32(b1 & 0x3F)
    }

    private mutating func decode3ByteUTF8(b0: UInt8) throws(OfficeError) -> UInt32 {
        guard buf.count - pos >= 3 else {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        let b1 = buf[pos + 1]
        let b2 = buf[pos + 2]
        guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        if b0 == 0xE0 && b1 < 0xA0 {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        if b0 == 0xED && b1 >= 0xA0 {
            throw .damaged("Invalid UTF-8 surrogate sequence", part: partName)
        }
        let scalar = (UInt32(b0 & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
        if scalar == 0xFFFE || scalar == 0xFFFF {
            let hex = String(scalar, radix: 16, uppercase: true)
            throw .damaged("Illegal XML character 0x\(hex)", part: partName)
        }
        pos += 3
        return scalar
    }

    private mutating func decode4ByteUTF8(b0: UInt8) throws(OfficeError) -> UInt32 {
        guard buf.count - pos >= 4 else {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        let b1 = buf[pos + 1]
        let b2 = buf[pos + 2]
        let b3 = buf[pos + 3]
        guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
        }
        if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 >= 0x90) {
            throw .damaged("Invalid UTF-8 byte sequence", part: partName)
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
