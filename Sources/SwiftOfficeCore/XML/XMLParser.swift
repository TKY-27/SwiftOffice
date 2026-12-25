import Foundation

package enum XMLTreeParser {
    /// Readers look at the declarations in effect for each element. Office and LibreOffice write fewer than 50.
    package static let maxNamespaces = 256

    enum SourceEncoding {
        case utf8
        case utf16LE
        case utf16BE
    }

    package static func validateUTF8Declaration(_ bytes: UnsafeBufferPointer<UInt8>, limits: SecurityLimits) throws(OfficeError) {
        var scanner = Scanner(buf: bytes, partName: "xml", limits: limits, sourceEncoding: .utf8, allowInertPublicDoctype: false)
        _ = try scanner.parseOptionalDeclaration()
    }

    package static func parse(
        _ data: Data,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        try parseData(data, partName: partName, limits: limits, allowInertPublicDoctype: false)
    }

    /// Parses `data`, handing each completed `element` that is a direct child of the `parent` path to `body` instead of
    /// keeping it in the returned tree, so memory and `maxXMLNodeCount` cover the retained tree plus one such element.
    ///
    /// `parent` lists local names from the root, for example `["worksheet", "sheetData"]`.
    package static func parse(
        _ data: Data,
        partName: String,
        limits: SecurityLimits,
        streaming element: String,
        in parent: [String],
        _ body: (XMLElement) throws(OfficeError) -> Void
    ) throws(OfficeError) -> XMLDocument {
        try parseData(
            data, partName: partName, limits: limits, allowInertPublicDoctype: false,
            stream: StreamedElement(name: element, parent: parent), body
        )
    }

    package static func parseODF(
        _ data: Data,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        try parseData(data, partName: partName, limits: limits, allowInertPublicDoctype: true)
    }

    private static func parseData(
        _ data: Data,
        partName: String,
        limits: SecurityLimits,
        allowInertPublicDoctype: Bool,
        stream: StreamedElement? = nil,
        _ body: (XMLElement) throws(OfficeError) -> Void = { _ in }
    ) throws(OfficeError) -> XMLDocument {
        try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            let buf = UnsafeBufferPointer(start: ptr, count: raw.count)
            if let utf16Kind = try detectUTF16OrRejectUTF32(buf, partName: partName) {
                var transcoded = try transcodeUTF16ToUTF8String(buf, kind: utf16Kind, partName: partName)
                return try transcoded.withTypedUTF8 { (u8: UnsafeBufferPointer<UInt8>) throws(OfficeError) in
                    var scanner = Scanner(
                        buf: u8,
                        partName: partName,
                        limits: limits,
                        sourceEncoding: utf16Kind,
                        allowInertPublicDoctype: allowInertPublicDoctype
                    )
                    return try scanner.parseDocument(stream: stream, body)
                }
            }
            var scanner = Scanner(
                buf: buf,
                partName: partName,
                limits: limits,
                sourceEncoding: .utf8,
                allowInertPublicDoctype: allowInertPublicDoctype
            )
            return try scanner.parseDocument(stream: stream, body)
        }
    }

    package static func parse(
        _ string: String,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        var copy = string
        return try copy.withTypedUTF8 { (buf: UnsafeBufferPointer<UInt8>) throws(OfficeError) in
            var scanner = Scanner(
                buf: buf,
                partName: partName,
                limits: limits,
                sourceEncoding: nil,
                allowInertPublicDoctype: false
            )
            return try scanner.parseDocument()
        }
    }

    private static func detectUTF16OrRejectUTF32(
        _ buf: UnsafeBufferPointer<UInt8>,
        partName: String
    ) throws(OfficeError) -> SourceEncoding? {
        if buf.count >= 4 {
            let b0 = buf[0], b1 = buf[1], b2 = buf[2], b3 = buf[3]
            if (b0 == 0x00 && b1 == 0x00 && b2 == 0xFE && b3 == 0xFF)
                || (b0 == 0xFF && b1 == 0xFE && b2 == 0x00 && b3 == 0x00) {
                throw .damaged("Unsupported UTF-32 XML encoding", part: partName)
            }
        }
        if buf.count >= 2 {
            if buf[0] == 0xFF && buf[1] == 0xFE {
                return .utf16LE
            }
            if buf[0] == 0xFE && buf[1] == 0xFF {
                return .utf16BE
            }
        }
        if buf.count >= 4 {
            if buf[0] == 0x3C && buf[1] == 0x00 && buf[3] == 0x00 && buf[2] != 0x00 {
                return .utf16LE
            }
            if buf[0] == 0x00 && buf[1] == 0x3C && buf[2] == 0x00 && buf[3] != 0x00 {
                return .utf16BE
            }
        }
        return nil
    }

    private static func transcodeUTF16ToUTF8String(
        _ buf: UnsafeBufferPointer<UInt8>,
        kind: SourceEncoding,
        partName: String
    ) throws(OfficeError) -> String {
        let hasBOM = buf.count >= 2
            && ((kind == .utf16LE && buf[0] == 0xFF && buf[1] == 0xFE)
                || (kind == .utf16BE && buf[0] == 0xFE && buf[1] == 0xFF))
        let startOffset = hasBOM ? 2 : 0
        let remaining = buf.count - startOffset
        guard remaining % 2 == 0 else {
            throw .damaged("Truncated UTF-16 byte sequence", part: partName)
        }
        let unitCount = remaining / 2
        var result = ""
        result.reserveCapacity(unitCount)
        var idx = 0
        while idx < unitCount {
            let bytePos = startOffset + idx * 2
            let u16: UInt16 = kind == .utf16LE
                ? (UInt16(buf[bytePos]) | (UInt16(buf[bytePos + 1]) << 8))
                : ((UInt16(buf[bytePos]) << 8) | UInt16(buf[bytePos + 1]))
            idx += 1
            if (0xD800...0xDBFF).contains(u16) {
                guard idx < unitCount else {
                    throw .damaged("Unpaired high surrogate in UTF-16 XML", part: partName)
                }
                let lowPos = startOffset + idx * 2
                let low: UInt16 = kind == .utf16LE
                    ? (UInt16(buf[lowPos]) | (UInt16(buf[lowPos + 1]) << 8))
                    : ((UInt16(buf[lowPos]) << 8) | UInt16(buf[lowPos + 1]))
                guard (0xDC00...0xDFFF).contains(low) else {
                    throw .damaged("Unpaired high surrogate in UTF-16 XML", part: partName)
                }
                idx += 1
                let codePoint = 0x10000 + ((UInt32(u16 - 0xD800) << 10) | UInt32(low - 0xDC00))
                guard let scalar = UnicodeScalar(codePoint) else {
                    throw .damaged("Invalid Unicode scalar in UTF-16 XML", part: partName)
                }
                result.unicodeScalars.append(scalar)
            } else if (0xDC00...0xDFFF).contains(u16) {
                throw .damaged("Unpaired low surrogate in UTF-16 XML", part: partName)
            } else {
                guard let scalar = UnicodeScalar(UInt32(u16)) else {
                    throw .damaged("Invalid Unicode scalar in UTF-16 XML", part: partName)
                }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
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

// MARK: - Element Frame, Name Interner and Prolog Scanner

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
        /// Namespace declarations in effect here.
        let namespaceCount: Int

        init(name: String, attributes: [XMLAttribute], namespaceCount: Int, inheritedPreserveSpace: Bool) {
            self.name = name
            self.attributes = attributes
            self.namespaceCount = namespaceCount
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

        /// Drops the last child element and any whitespace before it, even under `xml:space="preserve"`.
        mutating func removeStreamedChild() {
            children.removeLast()
            guard case .text(let text)? = children.last, XMLTreeParser.isAllXMLWhitespace(text) else { return }
            children.removeLast()
            if ignorableTextIndices.last == children.count { ignorableTextIndices.removeLast() }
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
                if !hasEdgeOrMultilineIndent {
                    return XMLElement(name, attributes: attributes, children: children)
                }
                var filtered: [XMLChild] = []
                filtered.reserveCapacity(children.count)
                var dropPos = 0
                for idx in children.indices {
                    if dropPos < ignorableTextIndices.count && ignorableTextIndices[dropPos] == idx {
                        dropPos += 1
                        if isInlineInterSpanSpace(at: idx) {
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

        private func isInlineInterSpanSpace(at idx: Int) -> Bool {
            guard !hasExplicitDefaultSpace,
                idx > 0,
                idx < children.count - 1,
                case .text(let str) = children[idx],
                str == " " || str == "\t"
            else {
                return false
            }
            guard case .element(let lhs) = children[idx - 1],
                case .element(let rhs) = children[idx + 1]
            else {
                return false
            }
            return !lhs.textContent.isEmpty && !rhs.textContent.isEmpty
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

    struct StreamedElement {
        let name: String
        let parent: [String]

        func matches(_ candidate: String, in stack: [ElementFrame]) -> Bool {
            stack.count == parent.count && Self.localName(candidate) == name
                && zip(stack, parent).allSatisfy { Self.localName($0.name) == $1 }
        }

        /// Whether `candidate`, a child of the innermost frame, completes the `parent` path.
        func isParent(_ candidate: String, in stack: [ElementFrame]) -> Bool {
            guard let last = parent.last, Self.localName(candidate) == last else { return false }
            return zip(stack, parent).allSatisfy { Self.localName($0.name) == $1 }
        }

        private static func localName(_ name: String) -> Substring {
            name.utf8.firstIndex(of: 0x3A).map { name[name.utf8.index(after: $0)...] } ?? name[...]
        }
    }

    struct Scanner {
        let buf: UnsafeBufferPointer<UInt8>
        let partName: String
        let limits: SecurityLimits
        let sourceEncoding: SourceEncoding?
        let allowInertPublicDoctype: Bool
        var pos: Int = 0
        var nodeCount: Int = 0
        var attributeCount: Int = 0
        var interner = NameInterner()

        var isEOF: Bool { pos >= buf.count }

        mutating func parseDocument(
            stream: StreamedElement? = nil,
            _ body: (XMLElement) throws(OfficeError) -> Void = { _ in }
        ) throws(OfficeError) -> XMLDocument {
            if buf.count >= 3 && buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF {
                pos = 3
            }

            let standalone = try parseOptionalDeclaration()
            try scanProlog()
            guard !isEOF, buf[pos] == 0x3C else {
                throw .damaged("Missing root element", part: partName)
            }

            let root = try parseRootTree(stream: stream, body)
            try scanEpilog()
            return XMLDocument(root: root, standalone: standalone)
        }

        mutating func parseOptionalDeclaration() throws(OfficeError) -> Bool {
            guard matchesASCII("<?xml"), pos + 5 < buf.count,
                  XMLTreeParser.isXMLWhitespaceByte(buf[pos + 5]) || buf[pos + 5] == 0x3F else { return true }
            return try parseXMLDeclaration()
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
                    throw .limitExceeded("XML entity declarations are prohibited")
                } else if allowInertPublicDoctype && matchesASCII("<!DOCTYPE")
                    && (pos + 9 < buf.count && XMLTreeParser.isXMLWhitespaceByte(buf[pos + 9])) {
                    if seenDoctype {
                        throw .damaged("Duplicate DOCTYPE declaration", part: partName)
                    }
                    seenDoctype = true
                    try skipInertPublicDoctype()
                } else if matchesASCIICaseInsensitive("<!DOCTYPE") {
                    throw .limitExceeded("DOCTYPE and ENTITY declarations are forbidden in Office XML")
                } else if buf[pos] == 0x3C {
                    break
                } else {
                    throw .damaged("Unexpected characters before root element", part: partName)
                }
            }
        }

        private mutating func skipInertPublicDoctype() throws(OfficeError) {
            pos += 9 // skip "<!DOCTYPE"
            guard skipWhitespace() else {
                throw .damaged("Expected whitespace after DOCTYPE", part: partName)
            }
            _ = try readNameRange()
            guard skipWhitespace() else {
                throw .limitExceeded("DOCTYPE declarations without PUBLIC catalog ID are prohibited")
            }
            guard matchesASCII("PUBLIC")
                && pos + 6 < buf.count
                && XMLTreeParser.isXMLWhitespaceByte(buf[pos + 6]) else {
                throw .limitExceeded("External SYSTEM or subset DOCTYPE declarations are prohibited")
            }
            pos += 6
            guard skipWhitespace() else {
                throw .damaged("Expected PUBLIC literal in DOCTYPE", part: partName)
            }
            try skipQuotedDoctypeString()
            guard skipWhitespace() else {
                throw .damaged("Expected catalog literal in DOCTYPE", part: partName)
            }
            try skipQuotedDoctypeString()
            skipWhitespace()
            guard !isEOF, buf[pos] == 0x3E else {
                throw .limitExceeded("DOCTYPE internal subsets are prohibited")
            }
            pos += 1
        }

        private mutating func skipQuotedDoctypeString() throws(OfficeError) {
            guard !isEOF, buf[pos] == 0x22 || buf[pos] == 0x27 else {
                throw .damaged("Expected quoted string in DOCTYPE", part: partName)
            }
            let quote = buf[pos]
            pos += 1
            while !isEOF && buf[pos] != quote {
                try validateAndAdvanceScalar()
            }
            guard !isEOF else {
                throw .damaged("Unterminated string literal in DOCTYPE", part: partName)
            }
            pos += 1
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
                    throw .damaged("Unexpected content after root element", part: partName)
                }
            }
        }

        private mutating func parseXMLDeclaration() throws(OfficeError) -> Bool {
            pos += 5 // skip "<?xml"
            var stage = 0 // 0: start, 1: saw version, 2: saw encoding, 3: saw standalone
            var standalone = true

            while !isEOF {
                let hadWS = skipWhitespace()
                if matchesASCII("?>") {
                    guard stage >= 1 else {
                        throw .damaged("Missing required version in XML declaration", part: partName)
                    }
                    pos += 2
                    return standalone
                }
                guard hadWS else {
                    throw .damaged("Expected whitespace in XML declaration", part: partName)
                }

                let (name, value) = try readXMLDeclAttribute()
                switch name {
                case "version":
                    guard stage == 0 else {
                        throw .damaged("Unexpected version attribute in XML declaration", part: partName)
                    }
                    guard value == "1.0" else {
                        throw .damaged("Unsupported XML version '\(value)'", part: partName)
                    }
                    stage = 1
                case "encoding":
                    guard stage == 1 else {
                        throw .damaged("Out-of-order encoding attribute in XML declaration", part: partName)
                    }
                    try validateDeclaredEncoding(value)
                    stage = 2
                case "standalone":
                    guard stage == 1 || stage == 2 else {
                        throw .damaged("Out-of-order standalone in XML declaration", part: partName)
                    }
                    standalone = try parseStandaloneValue(value)
                    stage = 3
                default:
                    throw .damaged("Unknown attribute '\(name)' in XML declaration", part: partName)
                }
            }

            throw .damaged("Unterminated XML declaration", part: partName)
        }

        private mutating func readXMLDeclAttribute() throws(OfficeError) -> (String, String) {
            let nameRange = try readNameRange()
            let name = decodeSlice(nameRange)
            skipWhitespace()
            guard !isEOF, buf[pos] == 0x3D else {
                throw .damaged("Expected '=' in XML declaration", part: partName)
            }
            pos += 1
            skipWhitespace()
            guard !isEOF, buf[pos] == 0x22 || buf[pos] == 0x27 else {
                throw .damaged("Expected quoted value in XML declaration", part: partName)
            }
            let quote = buf[pos]
            pos += 1
            let start = pos
            while !isEOF && buf[pos] != quote {
                try validateAndAdvanceScalar()
            }
            guard !isEOF else {
                throw .damaged("Unterminated XML declaration", part: partName)
            }
            let value = decodeSlice(start..<pos)
            pos += 1
            return (name, value)
        }

        private func validateDeclaredEncoding(_ encoding: String) throws(OfficeError) {
            guard !encoding.isEmpty else {
                throw .damaged("Empty encoding in XML declaration", part: partName)
            }
            let upper = encoding.uppercased()
            switch sourceEncoding {
            case .utf8:
                guard upper == "UTF-8" || upper == "US-ASCII" || upper == "ASCII" else {
                    throw .damaged("Unsupported XML encoding '\(encoding)'", part: partName)
                }
            case .utf16LE:
                guard upper == "UTF-16" || upper == "UTF-16LE" else {
                    throw .damaged("Declared XML encoding '\(encoding)' mismatches UTF-16LE", part: partName)
                }
            case .utf16BE:
                guard upper == "UTF-16" || upper == "UTF-16BE" else {
                    throw .damaged("Declared XML encoding '\(encoding)' mismatches UTF-16BE", part: partName)
                }
            case nil:
                guard upper == "UTF-8" || upper == "US-ASCII" || upper == "ASCII"
                    || upper == "UTF-16" || upper == "UTF-16LE" || upper == "UTF-16BE" else {
                    throw .damaged("Unsupported XML encoding '\(encoding)'", part: partName)
                }
            }
        }

        private func parseStandaloneValue(_ value: String) throws(OfficeError) -> Bool {
            switch value {
            case "yes":
                return true
            case "no":
                return false
            default:
                let msg = "Invalid standalone value '\(value)' in XML declaration"
                throw .damaged(msg, part: partName)
            }
        }

        mutating func skipComment() throws(OfficeError) {
            pos += 4 // skip "<!--"
            while pos + 2 < buf.count {
                if buf[pos] == 0x2D && buf[pos + 1] == 0x2D {
                    if buf[pos + 2] == 0x3E {
                        pos += 3
                        return
                    }
                    throw .damaged("'--' is not permitted inside an XML comment", part: partName)
                }
                try validateAndAdvanceScalar()
            }
            throw .damaged("Unterminated XML comment", part: partName)
        }

        mutating func skipProcessingInstruction() throws(OfficeError) {
            pos += 2 // skip "<?"
            let targetRange = try readNameRange()
            if sliceEqualsASCIICaseInsensitive(targetRange, "xml") {
                let msg = "XML declaration is only allowed at the start of the document"
                throw .damaged(msg, part: partName)
            }
            if matchesASCII("?>") {
                pos += 2
                return
            }
            guard skipWhitespace() else {
                throw .damaged("Expected whitespace after processing instruction target", part: partName)
            }
            while pos + 1 < buf.count {
                if buf[pos] == 0x3F && buf[pos + 1] == 0x3E {
                    pos += 2
                    return
                }
                try validateAndAdvanceScalar()
            }
            throw .damaged("Unterminated processing instruction", part: partName)
        }
    }
}

// MARK: - Slice and Prefix Primitives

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
