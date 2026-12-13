import Foundation

public enum XMLTreeParser {
    public static func parse(
        _ data: Data,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            let buf = UnsafeBufferPointer(start: ptr, count: raw.count)
            var scanner = Scanner(buf: buf, partName: partName, limits: limits)
            return try scanner.parseDocument()
        }
    }

    public static func parse(
        _ string: String,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        var copy = string
        return try copy.withTypedUTF8 { (buf: UnsafeBufferPointer<UInt8>) throws(OfficeError) in
            var scanner = Scanner(buf: buf, partName: partName, limits: limits)
            return try scanner.parseDocument()
        }
    }

    static func isAllXMLWhitespace(_ text: String) -> Bool {
        for byte in text.utf8 where !isXMLWhitespaceByte(byte) {
            return false
        }
        return true
    }

    @inline(__always)
    private static func isXMLWhitespaceByte(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    // MARK: - Element Frame & Name Interner

    private struct ElementFrame {
        var name: String
        var attributes: [XMLAttribute]
        var preserveSpace: Bool
        var hasExplicitDefaultSpace: Bool
        var children: [XMLChild] = []
        var ignorableTextIndices: [Int] = []
        var pendingText: String = ""
        var pendingTextProtected: Bool = false
        var hasElementChild: Bool = false
        var hasNonWhitespaceTextChild: Bool = false

        init(name: String, attributes: [XMLAttribute], inheritedPreserveSpace: Bool) {
            self.name = name
            self.attributes = attributes
            var preserve = inheritedPreserveSpace
            var explicitDefault = false
            for attr in attributes where attr.name == "xml:space" {
                if attr.value == "preserve" {
                    preserve = true
                    explicitDefault = false
                } else if attr.value == "default" {
                    preserve = false
                    explicitDefault = true
                }
            }
            self.preserveSpace = preserve
            self.hasExplicitDefaultSpace = explicitDefault
        }

        mutating func appendText(_ chunk: String, isProtected: Bool) {
            guard !chunk.isEmpty else { return }
            pendingText.append(chunk)
            if isProtected {
                pendingTextProtected = true
            }
        }

        mutating func flushText() {
            guard !pendingText.isEmpty else { return }
            let isIgnorableCandidate = !pendingTextProtected && XMLTreeParser.isAllXMLWhitespace(pendingText)
            if !isIgnorableCandidate {
                hasNonWhitespaceTextChild = true
            } else if !preserveSpace {
                ignorableTextIndices.append(children.count)
            }
            children.append(.text(pendingText))
            pendingText = ""
            pendingTextProtected = false
        }

        mutating func build() -> XMLElement {
            flushText()
            if (hasElementChild || hasExplicitDefaultSpace) && !hasNonWhitespaceTextChild && !preserveSpace && !ignorableTextIndices.isEmpty {
                var filtered: [XMLChild] = []
                filtered.reserveCapacity(children.count - ignorableTextIndices.count)
                var dropPos = 0
                for idx in children.indices {
                    if dropPos < ignorableTextIndices.count && ignorableTextIndices[dropPos] == idx {
                        dropPos += 1
                    } else {
                        filtered.append(children[idx])
                    }
                }
                return XMLElement(name, attributes: attributes, children: filtered)
            }
            return XMLElement(name, attributes: attributes, children: children)
        }
    }

    private struct NameInterner {
        struct Entry {
            var hash: UInt64 = 0
            var start: Int = 0
            var count: Int = -1
            var value: String = ""
        }

        private var slots: [Entry] = Array(repeating: Entry(), count: 256)

        mutating func intern(_ range: Range<Int>, in buf: UnsafeBufferPointer<UInt8>) -> String {
            let len = range.count
            guard let base = buf.baseAddress else { return "" }
            let start = range.lowerBound

            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            for idx in start..<(start + len) {
                hash ^= UInt64(base[idx])
                hash &*= 0x0000_0100_0000_01B3
            }

            let slotIdx = Int(hash & 255)
            let existing = slots[slotIdx]
            if existing.count == len && existing.hash == hash {
                var matches = true
                for offset in 0..<len where base[existing.start + offset] != base[start + offset] {
                    matches = false
                    break
                }
                if matches {
                    return existing.value
                }
            }

            let slice = UnsafeBufferPointer(start: base + start, count: len)
            let decoded = String(decoding: slice, as: UTF8.self)
            slots[slotIdx] = Entry(hash: hash, start: start, count: len, value: decoded)
            return decoded
        }
    }

    private struct InlineAttrRanges {
        var r0: Range<Int> = 0..<0
        var r1: Range<Int> = 0..<0
        var r2: Range<Int> = 0..<0
        var r3: Range<Int> = 0..<0
        var r4: Range<Int> = 0..<0
        var r5: Range<Int> = 0..<0
        var r6: Range<Int> = 0..<0
        var r7: Range<Int> = 0..<0
        var count: Int = 0
        var overflow: [Range<Int>] = []

        mutating func insertIfUnique(_ range: Range<Int>, in buf: UnsafeBufferPointer<UInt8>) -> Bool {
            let checkCount = min(count, 8)
            for idx in 0..<checkCount where Self.rangesEqual(subscriptAt(idx), range, in: buf) {
                return false
            }
            for existing in overflow where Self.rangesEqual(existing, range, in: buf) {
                return false
            }
            switch count {
            case 0: r0 = range
            case 1: r1 = range
            case 2: r2 = range
            case 3: r3 = range
            case 4: r4 = range
            case 5: r5 = range
            case 6: r6 = range
            case 7: r7 = range
            default: overflow.append(range)
            }
            count += 1
            return true
        }

        @inline(__always)
        private func subscriptAt(_ idx: Int) -> Range<Int> {
            switch idx {
            case 0: return r0
            case 1: return r1
            case 2: return r2
            case 3: return r3
            case 4: return r4
            case 5: return r5
            case 6: return r6
            default: return r7
            }
        }

        @inline(__always)
        private static func rangesEqual(
            _ lhs: Range<Int>,
            _ rhs: Range<Int>,
            in buf: UnsafeBufferPointer<UInt8>
        ) -> Bool {
            let len = lhs.count
            guard len == rhs.count, let base = buf.baseAddress else { return false }
            let a = lhs.lowerBound
            let b = rhs.lowerBound
            for offset in 0..<len where base[a + offset] != base[b + offset] {
                return false
            }
            return true
        }
    }

    // MARK: - Zero-Copy Single-Pass UTF-8 Scanner

    private struct Scanner {
        let buf: UnsafeBufferPointer<UInt8>
        let partName: String
        let limits: SecurityLimits
        var pos: Int = 0
        var nodeCount: Int = 0
        var attributeCount: Int = 0
        var interner = NameInterner()

        var isEOF: Bool { pos >= buf.count }

        mutating func parseDocument() throws(OfficeError) -> XMLDocument {
            // Skip optional UTF-8 BOM (EF BB BF)
            if buf.count >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF {
                pos = 3
            }

            var standalone = true

            // XML 1.0 declaration is valid only at the very start of the document (after optional BOM)
            if matchesASCII("<?xml") && (pos + 5 < buf.count && isXMLWhitespaceByte(buf[pos + 5])) {
                standalone = try parseXMLDeclaration()
            }

            // Prolog: whitespace, comments, PIs, DOCTYPE
            var seenDoctype = false
            while !isEOF {
                skipWhitespace()
                if isEOF { break }

                if matchesASCII("<!--") {
                    try skipComment()
                } else if matchesASCII("<?") {
                    try skipProcessingInstruction()
                } else if matchesASCIICaseInsensitive("<!ENTITY") {
                    throw .securityLimitExceeded("XML entity declarations are prohibited")
                } else if matchesASCII("<!DOCTYPE") && (pos + 9 < buf.count && isXMLWhitespaceByte(buf[pos + 9])) {
                    if seenDoctype {
                        throw .malformedXML(part: partName, reason: "Duplicate DOCTYPE declaration")
                    }
                    seenDoctype = true
                    try skipDoctype()
                } else if matchesASCIICaseInsensitive("<!DOCTYPE") {
                    throw .malformedXML(part: partName, reason: "DOCTYPE keyword must be uppercase")
                } else if buf[pos] == 0x3C {
                    break
                } else {
                    throw .malformedXML(part: partName, reason: "Unexpected characters before root element")
                }
            }

            guard !isEOF, buf[pos] == 0x3C else {
                throw .malformedXML(part: partName, reason: "Missing root element")
            }

            let root = try parseRootTree()

            // Epilog: only whitespace, comments, and PIs allowed
            while !isEOF {
                skipWhitespace()
                if isEOF { break }
                if matchesASCII("<!--") {
                    try skipComment()
                } else if matchesASCII("<?") {
                    try skipProcessingInstruction()
                } else {
                    throw .malformedXML(part: partName, reason: "Unexpected content after root element")
                }
            }

            return XMLDocument(root: root, standalone: standalone)
        }

        private mutating func parseXMLDeclaration() throws(OfficeError) -> Bool {
            pos += 5 // skip "<?xml"
            var standalone = true

            while !isEOF {
                skipWhitespace()
                if matchesASCII("?>") {
                    pos += 2
                    return standalone
                }

                let nameRange = try readNameRange()
                let name = decodeSlice(nameRange)
                skipWhitespace()
                guard !isEOF, buf[pos] == 0x3D else {
                    throw .malformedXML(part: partName, reason: "Expected '=' in XML declaration")
                }
                pos += 1
                skipWhitespace()
                guard !isEOF, buf[pos] == 0x22 || buf[pos] == 0x27 else {
                    throw .malformedXML(part: partName, reason: "Expected quoted value in XML declaration")
                }
                let quote = buf[pos]
                pos += 1
                let start = pos
                while !isEOF && buf[pos] != quote {
                    try validateAndAdvanceScalar()
                }
                guard !isEOF else {
                    throw .malformedXML(part: partName, reason: "Unterminated XML declaration")
                }
                let value = decodeSlice(start..<pos)
                pos += 1

                if name == "standalone" {
                    switch value {
                    case "yes":
                        standalone = true
                    case "no":
                        standalone = false
                    default:
                        throw .malformedXML(part: partName, reason: "Invalid standalone value '\(value)' in XML declaration")
                    }
                }
            }

            throw .malformedXML(part: partName, reason: "Unterminated XML declaration")
        }

        private mutating func skipComment() throws(OfficeError) {
            pos += 4 // skip "<!--"
            while pos + 2 < buf.count {
                if buf[pos] == 0x2D && buf[pos + 1] == 0x2D {
                    if buf[pos + 2] == 0x3E {
                        pos += 3
                        return
                    }
                    throw .malformedXML(part: partName, reason: "'--' is not permitted inside an XML comment")
                }
                try validateAndAdvanceScalar()
            }
            throw .malformedXML(part: partName, reason: "Unterminated XML comment")
        }

        private mutating func skipProcessingInstruction() throws(OfficeError) {
            pos += 2 // skip "<?"
            let targetRange = try readNameRange()
            if sliceEqualsASCIICaseInsensitive(targetRange, "xml") {
                throw .malformedXML(part: partName, reason: "XML declaration is only allowed at the start of the document")
            }
            if matchesASCII("?>") {
                pos += 2
                return
            }
            guard skipWhitespace() else {
                throw .malformedXML(part: partName, reason: "Expected whitespace after processing instruction target")
            }
            while pos + 1 < buf.count {
                if buf[pos] == 0x3F && buf[pos + 1] == 0x3E {
                    pos += 2
                    return
                }
                try validateAndAdvanceScalar()
            }
            throw .malformedXML(part: partName, reason: "Unterminated processing instruction")
        }

        private mutating func skipDoctype() throws(OfficeError) {
            pos += 9 // skip "<!DOCTYPE"
            var bracketDepth = 0

            while !isEOF {
                if matchesASCII("<!--") {
                    try skipComment()
                    continue
                }
                if matchesASCII("<?") {
                    try skipProcessingInstruction()
                    continue
                }
                if matchesASCIICaseInsensitive("<!ENTITY") {
                    throw .securityLimitExceeded("XML entity declarations are prohibited")
                }

                let byte = buf[pos]
                if byte == 0x22 || byte == 0x27 {
                    let quote = byte
                    pos += 1
                    while !isEOF && buf[pos] != quote {
                        try validateAndAdvanceScalar()
                    }
                    guard !isEOF else {
                        throw .malformedXML(part: partName, reason: "Unterminated string literal in DOCTYPE")
                    }
                    pos += 1
                } else if byte == 0x5B { // '['
                    guard bracketDepth == 0 else {
                        throw .malformedXML(part: partName, reason: "Nested '[' in DOCTYPE internal subset")
                    }
                    bracketDepth = 1
                    pos += 1
                } else if byte == 0x5D { // ']'
                    guard bracketDepth == 1 else {
                        throw .malformedXML(part: partName, reason: "Unmatched ']' in DOCTYPE")
                    }
                    bracketDepth = 0
                    pos += 1
                } else if byte == 0x3E && bracketDepth == 0 {
                    pos += 1
                    return
                } else if matchesASCII("<!") && bracketDepth == 1 {
                    pos += 2
                    while !isEOF && buf[pos] != 0x3E {
                        if matchesASCII("<!--") {
                            try skipComment()
                            continue
                        }
                        if matchesASCIICaseInsensitive("<!ENTITY") {
                            throw .securityLimitExceeded("XML entity declarations are prohibited")
                        }
                        if buf[pos] == 0x22 || buf[pos] == 0x27 {
                            let quote = buf[pos]
                            pos += 1
                            while !isEOF && buf[pos] != quote {
                                try validateAndAdvanceScalar()
                            }
                            guard !isEOF else {
                                throw .malformedXML(part: partName, reason: "Unterminated declaration inside DOCTYPE")
                            }
                            pos += 1
                            continue
                        }
                        try validateAndAdvanceScalar()
                    }
                    guard !isEOF else {
                        throw .malformedXML(part: partName, reason: "Unterminated declaration inside DOCTYPE")
                    }
                    pos += 1
                } else {
                    try validateAndAdvanceScalar()
                }
            }

            throw .malformedXML(part: partName, reason: "Unterminated DOCTYPE declaration")
        }

        private mutating func parseRootTree() throws(OfficeError) -> XMLElement {
            var stack: [ElementFrame] = []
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
                    if matchesASCII("<!--") {
                        try skipComment()
                    } else if matchesASCII("<?") {
                        try skipProcessingInstruction()
                    } else if matchesASCII("<![CDATA[") {
                        let cdata = try readCDATA()
                        stack[stack.count - 1].appendText(cdata, isProtected: true)
                    } else if matchesASCIICaseInsensitive("<!ENTITY") {
                        throw .securityLimitExceeded("XML entity declarations are prohibited")
                    } else if matchesASCII("</") {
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
                    } else if matchesASCII("<!") {
                        throw .malformedXML(part: partName, reason: "Unexpected markup declaration inside element")
                    } else {
                        let parentIdx = stack.count - 1
                        let inheritedPreserve = stack[parentIdx].preserveSpace
                        let nextDepth = stack.count + 1
                        var (childFrame, selfClosing) = try parseOpeningTag(
                            nextDepth: nextDepth,
                            inheritedPreserveSpace: inheritedPreserve
                        )
                        stack[parentIdx].flushText()
                        stack[parentIdx].hasElementChild = true
                        if selfClosing {
                            stack[parentIdx].children.append(.element(childFrame.build()))
                        } else {
                            stack.append(childFrame)
                        }
                    }
                } else {
                    let (text, hadEntity) = try readCharacterData()
                    stack[stack.count - 1].appendText(text, isProtected: hadEntity)
                }
            }

            throw .malformedXML(part: partName, reason: "Missing root element")
        }

        private mutating func parseOpeningTag(
            nextDepth: Int,
            inheritedPreserveSpace: Bool
        ) throws(OfficeError) -> (ElementFrame, Bool) {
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
            var seenAttrRanges = InlineAttrRanges()

            while !isEOF {
                let hadWhitespace = skipWhitespace()
                guard !isEOF else {
                    throw .malformedXML(part: partName, reason: "Unterminated opening tag '<\(elementName)>'")
                }

                if buf[pos] == 0x3E {
                    pos += 1
                    return (
                        ElementFrame(
                            name: elementName,
                            attributes: attributes,
                            inheritedPreserveSpace: inheritedPreserveSpace
                        ),
                        false
                    )
                }
                if matchesASCII("/>") {
                    pos += 2
                    return (
                        ElementFrame(
                            name: elementName,
                            attributes: attributes,
                            inheritedPreserveSpace: inheritedPreserveSpace
                        ),
                        true
                    )
                }

                if !hadWhitespace {
                    throw .malformedXML(part: partName, reason: "Expected whitespace before attribute in '<\(elementName)>'")
                }

                let maxElementAttrs = min(1_024, max(1, limits.maxXMLNodeCount))
                if attributes.count >= maxElementAttrs {
                    throw .securityLimitExceeded(
                        "XML attribute count on '<\(elementName)>' exceeds maximum limit of \(maxElementAttrs)"
                    )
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
                attributes.append(XMLAttribute(attrName, attrValue))
            }

            throw .malformedXML(part: partName, reason: "Unterminated opening tag '<\(elementName)>'")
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
            let vBracket = SIMD16<UInt8>(repeating: 0x5D) // ']'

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

            // Numeric character reference: &#...; or &#x...;
            if buf[pos] == 0x23 { // '#'
                let start = pos
                pos += 1
                guard !isEOF else {
                    throw .malformedXML(part: partName, reason: "Unterminated character reference")
                }

                if buf[pos] == 0x78 { // 'x' (strict lowercase per XML 1.0 [66])
                    pos += 1
                    let digitStart = pos
                    var acc: UInt64 = 0
                    var overflowed = false
                    var scanned = 0
                    while !isEOF && buf[pos] != 0x3B {
                        scanned += 1
                        if scanned > 64 {
                            throw .malformedXML(part: partName, reason: "Character reference exceeds maximum length")
                        }
                        guard let hex = hexDigit(buf[pos]) else {
                            throw .malformedXML(part: partName, reason: "Invalid hex character reference")
                        }
                        if !overflowed {
                            acc = (acc << 4) | UInt64(hex)
                            if acc > 0x10_FFFF {
                                overflowed = true
                            }
                        }
                        pos += 1
                    }
                    guard !isEOF, pos > digitStart else {
                        throw .malformedXML(part: partName, reason: "Empty or unterminated hex character reference")
                    }
                    pos += 1 // skip ';'
                    guard !overflowed,
                          let code = UInt32(exactly: acc),
                          XMLWriter.isValidXMLScalar(code),
                          let scalar = Unicode.Scalar(code) else {
                        let raw = decodeSlice(start..<(pos - 1))
                        throw .malformedXML(part: partName, reason: "Invalid hex character reference '&\(raw);'")
                    }
                    return scalar
                } else {
                    let digitStart = pos
                    var acc: UInt64 = 0
                    var overflowed = false
                    var scanned = 0
                    while !isEOF && buf[pos] != 0x3B {
                        scanned += 1
                        if scanned > 64 {
                            throw .malformedXML(part: partName, reason: "Character reference exceeds maximum length")
                        }
                        let byte = buf[pos]
                        guard byte >= 0x30 && byte <= 0x39 else {
                            throw .malformedXML(part: partName, reason: "Invalid decimal character reference")
                        }
                        if !overflowed {
                            acc = acc * 10 + UInt64(byte - 0x30)
                            if acc > 0x10_FFFF {
                                overflowed = true
                            }
                        }
                        pos += 1
                    }
                    guard !isEOF, pos > digitStart else {
                        throw .malformedXML(part: partName, reason: "Empty or unterminated decimal character reference")
                    }
                    pos += 1 // skip ';'
                    guard !overflowed,
                          let code = UInt32(exactly: acc),
                          XMLWriter.isValidXMLScalar(code),
                          let scalar = Unicode.Scalar(code) else {
                        let raw = decodeSlice(start..<(pos - 1))
                        throw .malformedXML(part: partName, reason: "Invalid decimal character reference '&\(raw);'")
                    }
                    return scalar
                }
            }

            // Predefined named entity reference (amp, lt, gt, quot, apos) — bounded to <= 16 bytes
            let start = pos
            var scanned = 0
            while !isEOF && buf[pos] != 0x3B {
                let byte = buf[pos]
                if isXMLWhitespaceByte(byte) || byte == 0x3C || byte == 0x26 {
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

        private mutating func readNameRange() throws(OfficeError) -> Range<Int> {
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
        private mutating func validateAndAdvanceScalar() throws(OfficeError) {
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
            let rem = buf.count - pos
            let scalar: UInt32

            if b0 >= 0xC2 && b0 <= 0xDF {
                guard rem >= 2 else {
                    throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
                }
                let b1 = buf[pos + 1]
                guard (b1 & 0xC0) == 0x80 else {
                    throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
                }
                scalar = (UInt32(b0 & 0x1F) << 6) | UInt32(b1 & 0x3F)
                pos += 2
            } else if b0 >= 0xE0 && b0 <= 0xEF {
                guard rem >= 3 else {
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
                scalar = (UInt32(b0 & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
                if scalar == 0xFFFE || scalar == 0xFFFF {
                    let hex = String(scalar, radix: 16, uppercase: true)
                    throw .malformedXML(part: partName, reason: "Illegal XML character 0x\(hex)")
                }
                pos += 3
            } else if b0 >= 0xF0 && b0 <= 0xF4 {
                guard rem >= 4 else {
                    throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
                }
                let b1 = buf[pos + 1]
                let b2 = buf[pos + 2]
                let b3 = buf[pos + 3]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else {
                    throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
                }
                if b0 == 0xF0 && b1 < 0x90 {
                    throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
                }
                if b0 == 0xF4 && b1 >= 0x90 {
                    throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
                }
                scalar = (UInt32(b0 & 0x07) << 18)
                    | (UInt32(b1 & 0x3F) << 12)
                    | (UInt32(b2 & 0x3F) << 6)
                    | UInt32(b3 & 0x3F)
                pos += 4
            } else {
                throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
            }

            return scalar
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

        @inline(__always)
        private func decodeSlice(_ range: Range<Int>) -> String {
            guard let base = buf.baseAddress, !range.isEmpty else { return "" }
            let slice = UnsafeBufferPointer(start: base + range.lowerBound, count: range.count)
            return String(decoding: slice, as: UTF8.self)
        }

        @inline(__always)
        private func sliceEqualsASCII(_ range: Range<Int>, _ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard range.count == count, let base = buf.baseAddress else { return false }
            let start = range.lowerBound
            return literal.withUTF8Buffer { litBuf in
                for idx in 0..<count where base[start + idx] != litBuf[idx] {
                    return false
                }
                return true
            }
        }

        @inline(__always)
        private func sliceEqualsASCIICaseInsensitive(_ range: Range<Int>, _ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard range.count == count, let base = buf.baseAddress else { return false }
            let start = range.lowerBound
            return literal.withUTF8Buffer { litBuf in
                for idx in 0..<count {
                    let a = base[start + idx]
                    let b = litBuf[idx]
                    let upperA = (a >= 0x61 && a <= 0x7A) ? (a - 32) : a
                    let upperB = (b >= 0x61 && b <= 0x7A) ? (b - 32) : b
                    if upperA != upperB {
                        return false
                    }
                }
                return true
            }
        }

        @inline(__always)
        private func sliceEqualsString(_ range: Range<Int>, _ target: String) -> Bool {
            guard let base = buf.baseAddress else { return false }
            let len = range.count
            let start = range.lowerBound
            var copy = target
            return copy.withUTF8 { targetBuf in
                guard len == targetBuf.count else { return false }
                for offset in 0..<len where base[start + offset] != targetBuf[offset] {
                    return false
                }
                return true
            }
        }

        @discardableResult
        private mutating func skipWhitespace() -> Bool {
            let start = pos
            while !isEOF && isXMLWhitespaceByte(buf[pos]) {
                pos += 1
            }
            return pos > start
        }

        private func matchesASCII(_ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard pos + count <= buf.count, let base = buf.baseAddress else { return false }
            return literal.withUTF8Buffer { litBuf in
                for idx in 0..<count where base[pos + idx] != litBuf[idx] {
                    return false
                }
                return true
            }
        }

        private func matchesASCIICaseInsensitive(_ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard pos + count <= buf.count, let base = buf.baseAddress else { return false }
            return literal.withUTF8Buffer { litBuf in
                for idx in 0..<count {
                    let a = base[pos + idx]
                    let b = litBuf[idx]
                    let upperA = (a >= 0x61 && a <= 0x7A) ? (a - 32) : a
                    let upperB = (b >= 0x61 && b <= 0x7A) ? (b - 32) : b
                    if upperA != upperB {
                        return false
                    }
                }
                return true
            }
        }
    }
}
