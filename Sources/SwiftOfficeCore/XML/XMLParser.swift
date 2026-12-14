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
    static func isXMLWhitespaceByte(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
}

// MARK: - Element Frame, Name Interner & Prolog Scanner

extension XMLTreeParser {
    struct ElementFrame {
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
            let canFilterWhitespace = (hasElementChild || hasExplicitDefaultSpace)
                && !hasNonWhitespaceTextChild
                && !preserveSpace
                && !ignorableTextIndices.isEmpty
            if canFilterWhitespace {
                let hasEdgeOrMultilineIndent = hasExplicitDefaultSpace || ignorableTextIndices.contains { idx in
                    if idx == 0 || idx == children.count - 1 { return true }
                    if case .text(let str) = children[idx] {
                        return str.utf8.contains(0x0A) || str.utf8.contains(0x0D) || str.utf8.count > 1
                    }
                    return true
                }
                var filtered: [XMLChild] = []
                filtered.reserveCapacity(children.count)
                var dropPos = 0
                for idx in children.indices {
                    if dropPos < ignorableTextIndices.count && ignorableTextIndices[dropPos] == idx {
                        dropPos += 1
                        if !hasEdgeOrMultilineIndent {
                            filtered.append(children[idx])
                        }
                    } else {
                        filtered.append(children[idx])
                    }
                }
                return XMLElement(name, attributes: attributes, children: filtered)
            }
            return XMLElement(name, attributes: attributes, children: children)
        }
    }

    struct NameInterner {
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

    struct InlineAttrRanges {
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

    struct Scanner {
        let buf: UnsafeBufferPointer<UInt8>
        let partName: String
        let limits: SecurityLimits
        var pos: Int = 0
        var nodeCount: Int = 0
        var attributeCount: Int = 0
        var interner = NameInterner()

        var isEOF: Bool { pos >= buf.count }

        mutating func parseDocument() throws(OfficeError) -> XMLDocument {
            if buf.count >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF {
                pos = 3
            }

            var standalone = true
            if matchesASCII("<?xml")
                && (pos + 5 < buf.count && XMLTreeParser.isXMLWhitespaceByte(buf[pos + 5])) {
                standalone = try parseXMLDeclaration()
            }

            try scanProlog()
            guard !isEOF, buf[pos] == 0x3C else {
                throw .malformedXML(part: partName, reason: "Missing root element")
            }

            let root = try parseRootTree()
            try scanEpilog()
            return XMLDocument(root: root, standalone: standalone)
        }

        private mutating func scanProlog() throws(OfficeError) {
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
                } else if matchesASCII("<!DOCTYPE")
                    && (pos + 9 < buf.count && XMLTreeParser.isXMLWhitespaceByte(buf[pos + 9])) {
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
        }

        private mutating func scanEpilog() throws(OfficeError) {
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
                        let msg = "Invalid standalone value '\(value)' in XML declaration"
                        throw .malformedXML(part: partName, reason: msg)
                    }
                }
            }

            throw .malformedXML(part: partName, reason: "Unterminated XML declaration")
        }

        mutating func skipComment() throws(OfficeError) {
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

        mutating func skipProcessingInstruction() throws(OfficeError) {
            pos += 2 // skip "<?"
            let targetRange = try readNameRange()
            if sliceEqualsASCIICaseInsensitive(targetRange, "xml") {
                let msg = "XML declaration is only allowed at the start of the document"
                throw .malformedXML(part: partName, reason: msg)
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
                    try skipQuotedDoctypeLiteral(quote: byte)
                } else if byte == 0x5B {
                    guard bracketDepth == 0 else {
                        throw .malformedXML(part: partName, reason: "Nested '[' in DOCTYPE internal subset")
                    }
                    bracketDepth = 1
                    pos += 1
                } else if byte == 0x5D {
                    guard bracketDepth == 1 else {
                        throw .malformedXML(part: partName, reason: "Unmatched ']' in DOCTYPE")
                    }
                    bracketDepth = 0
                    pos += 1
                } else if byte == 0x3E && bracketDepth == 0 {
                    pos += 1
                    return
                } else if matchesASCII("<!") && bracketDepth == 1 {
                    try skipDoctypeSubsetDeclaration()
                } else {
                    try validateAndAdvanceScalar()
                }
            }

            throw .malformedXML(part: partName, reason: "Unterminated DOCTYPE declaration")
        }

        private mutating func skipQuotedDoctypeLiteral(quote: UInt8) throws(OfficeError) {
            pos += 1
            while !isEOF && buf[pos] != quote {
                try validateAndAdvanceScalar()
            }
            guard !isEOF else {
                throw .malformedXML(part: partName, reason: "Unterminated string literal in DOCTYPE")
            }
            pos += 1
        }

        private mutating func skipDoctypeSubsetDeclaration() throws(OfficeError) {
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
        }
    }
}

// MARK: - Low-Level Slice & Prefix Primitives

extension XMLTreeParser.Scanner {
    @inline(__always)
    func decodeSlice(_ range: Range<Int>) -> String {
        guard let base = buf.baseAddress, !range.isEmpty else { return "" }
        let slice = UnsafeBufferPointer(start: base + range.lowerBound, count: range.count)
        return String(decoding: slice, as: UTF8.self)
    }

    @inline(__always)
    func sliceEqualsASCII(_ range: Range<Int>, _ literal: StaticString) -> Bool {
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
    func sliceEqualsASCIICaseInsensitive(_ range: Range<Int>, _ literal: StaticString) -> Bool {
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
    func sliceEqualsString(_ range: Range<Int>, _ target: String) -> Bool {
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
    mutating func skipWhitespace() -> Bool {
        let start = pos
        while !isEOF && XMLTreeParser.isXMLWhitespaceByte(buf[pos]) {
            pos += 1
        }
        return pos > start
    }

    func matchesASCII(_ literal: StaticString) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard pos + count <= buf.count, let base = buf.baseAddress else { return false }
        return literal.withUTF8Buffer { litBuf in
            for idx in 0..<count where base[pos + idx] != litBuf[idx] {
                return false
            }
            return true
        }
    }

    func matchesASCIICaseInsensitive(_ literal: StaticString) -> Bool {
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
