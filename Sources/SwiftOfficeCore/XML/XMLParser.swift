import Foundation

public enum XMLTreeParser {
    public static func parse(
        _ data: Data,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        let slice: Data
        if data.count >= 3 {
            let i0 = data.startIndex
            let i1 = data.index(after: i0)
            let i2 = data.index(after: i1)
            if data[i0] == 0xEF && data[i1] == 0xBB && data[i2] == 0xBF {
                slice = data[data.index(after: i2)...]
            } else {
                slice = data
            }
        } else {
            slice = data
        }

        guard let string = String(data: slice, encoding: .utf8) else {
            throw .malformedXML(part: partName, reason: "Invalid UTF-8 byte sequence")
        }
        return try parse(string, partName: partName, limits: limits)
    }

    public static func parse(
        _ string: String,
        partName: String = "xml",
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> XMLDocument {
        let cleaned: String
        if string.hasPrefix("\u{FEFF}") {
            cleaned = String(string.dropFirst())
        } else {
            cleaned = string
        }

        if let invalid = XMLWriter.containsInvalidXMLCharacters(cleaned) {
            let hex = String(invalid.value, radix: 16, uppercase: true)
            throw .malformedXML(part: partName, reason: "Illegal XML character 0x\(hex)")
        }

        var scanner = Scanner(bytes: Array(cleaned.utf8), partName: partName, limits: limits)
        return try scanner.parseDocument()
    }

    static func isAllXMLWhitespace(_ text: String) -> Bool {
        for b in text.utf8 where !isXMLWhitespaceByte(b) {
            return false
        }
        return true
    }

    private static func isXMLWhitespaceByte(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }

    private struct ElementFrame {
        var name: String
        var attributes: [XMLAttribute]
        var children: [XMLChild] = []
        var pendingText: String = ""
        var hasElementChild: Bool = false

        mutating func flushText() {
            if !pendingText.isEmpty {
                children.append(.text(pendingText))
                pendingText = ""
            }
        }

        func build() -> XMLElement {
            var finalChildren = children
            if !pendingText.isEmpty {
                finalChildren.append(.text(pendingText))
            }
            if hasElementChild {
                let preserve = attributes.first(where: { $0.name == "xml:space" })?.value == "preserve"
                if !preserve {
                    finalChildren.removeAll { child in
                        if case .text(let t) = child {
                            return XMLTreeParser.isAllXMLWhitespace(t)
                        }
                        return false
                    }
                }
            }
            return XMLElement(name, attributes: attributes, children: finalChildren)
        }
    }

    private struct Scanner {
        let bytes: [UInt8]
        let partName: String
        let limits: SecurityLimits
        var pos: Int = 0
        var nodeCount: Int = 0

        var isEOF: Bool { pos >= bytes.count }

        mutating func parseDocument() throws(OfficeError) -> XMLDocument {
            var standalone = true

            // XML 1.0 declaration is valid only at the very start of the document (after optional BOM)
            if matchesASCII("<?xml") && (pos + 5 < bytes.count && isXMLWhitespaceByte(bytes[pos + 5])) {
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
                } else if matchesASCIICaseInsensitive("<!DOCTYPE") && (pos + 9 < bytes.count && isXMLWhitespaceByte(bytes[pos + 9])) {
                    if seenDoctype {
                        throw .malformedXML(part: partName, reason: "Duplicate DOCTYPE declaration")
                    }
                    seenDoctype = true
                    try skipDoctype()
                } else if bytes[pos] == 0x3C { // '<'
                    break
                } else {
                    throw .malformedXML(part: partName, reason: "Unexpected characters before root element")
                }
            }

            guard !isEOF, bytes[pos] == 0x3C else {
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

                let name = try readName()
                skipWhitespace()
                guard !isEOF, bytes[pos] == 0x3D else { // '='
                    throw .malformedXML(part: partName, reason: "Expected '=' in XML declaration")
                }
                pos += 1
                skipWhitespace()
                guard !isEOF, bytes[pos] == 0x22 || bytes[pos] == 0x27 else {
                    throw .malformedXML(part: partName, reason: "Expected quoted value in XML declaration")
                }
                let quote = bytes[pos]
                pos += 1
                let start = pos
                while !isEOF && bytes[pos] != quote {
                    pos += 1
                }
                guard !isEOF else {
                    throw .malformedXML(part: partName, reason: "Unterminated XML declaration")
                }
                let value = String(decoding: bytes[start..<pos], as: UTF8.self)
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
            while pos + 2 < bytes.count {
                if bytes[pos] == 0x2D && bytes[pos + 1] == 0x2D { // "--"
                    if bytes[pos + 2] == 0x3E { // ">"
                        pos += 3
                        return
                    }
                    throw .malformedXML(part: partName, reason: "'--' is not permitted inside an XML comment")
                }
                pos += 1
            }
            throw .malformedXML(part: partName, reason: "Unterminated XML comment")
        }

        private mutating func skipProcessingInstruction() throws(OfficeError) {
            pos += 2 // skip "<?"
            let target = try readName()
            if ZIPArchive.asciiEqualsIgnoreCase(target, "xml") {
                throw .malformedXML(part: partName, reason: "XML declaration is only allowed at the start of the document")
            }
            while pos + 1 < bytes.count {
                if bytes[pos] == 0x3F && bytes[pos + 1] == 0x3E { // "?>"
                    pos += 2
                    return
                }
                pos += 1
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

                let b = bytes[pos]
                if b == 0x22 || b == 0x27 { // quoted literal
                    let quote = b
                    pos += 1
                    while !isEOF && bytes[pos] != quote {
                        pos += 1
                    }
                    guard !isEOF else {
                        throw .malformedXML(part: partName, reason: "Unterminated string literal in DOCTYPE")
                    }
                    pos += 1
                } else if b == 0x5B { // '['
                    bracketDepth += 1
                    pos += 1
                } else if b == 0x5D { // ']'
                    guard bracketDepth > 0 else {
                        throw .malformedXML(part: partName, reason: "Unmatched ']' in DOCTYPE")
                    }
                    bracketDepth -= 1
                    pos += 1
                } else if b == 0x3E && bracketDepth == 0 { // '>'
                    pos += 1
                    return
                } else if matchesASCII("<!") && bracketDepth > 0 {
                    // Markup declaration inside internal subset (e.g. <!ELEMENT, <!ATTLIST)
                    pos += 2
                    while !isEOF && bytes[pos] != 0x3E {
                        if bytes[pos] == 0x22 || bytes[pos] == 0x27 {
                            let quote = bytes[pos]
                            pos += 1
                            while !isEOF && bytes[pos] != quote {
                                pos += 1
                            }
                            guard !isEOF else {
                                throw .malformedXML(part: partName, reason: "Unterminated declaration inside DOCTYPE")
                            }
                        }
                        pos += 1
                    }
                    guard !isEOF else {
                        throw .malformedXML(part: partName, reason: "Unterminated declaration inside DOCTYPE")
                    }
                    pos += 1
                } else {
                    pos += 1
                }
            }

            throw .malformedXML(part: partName, reason: "Unterminated DOCTYPE declaration")
        }

        private mutating func parseRootTree() throws(OfficeError) -> XMLElement {
            var stack: [ElementFrame] = []
            let (firstFrame, firstSelfClosing) = try parseOpeningTag(nextDepth: 1)
            if firstSelfClosing {
                return firstFrame.build()
            }
            stack.append(firstFrame)

            while !stack.isEmpty {
                guard !isEOF else {
                    throw .malformedXML(part: partName, reason: "Unclosed element '<\(stack[stack.count - 1].name)>'")
                }

                if bytes[pos] == 0x3C { // '<'
                    if matchesASCII("<!--") {
                        try skipComment()
                    } else if matchesASCII("<?") {
                        try skipProcessingInstruction()
                    } else if matchesASCII("<![CDATA[") {
                        let cdata = try readCDATA()
                        stack[stack.count - 1].pendingText.append(cdata)
                    } else if matchesASCIICaseInsensitive("<!ENTITY") {
                        throw .securityLimitExceeded("XML entity declarations are prohibited")
                    } else if matchesASCII("</") {
                        pos += 2
                        let closingName = try readName()
                        skipWhitespace()
                        guard !isEOF, bytes[pos] == 0x3E else { // '>'
                            throw .malformedXML(part: partName, reason: "Expected '>' after closing tag '</\(closingName)>'")
                        }
                        pos += 1

                        let current = stack.removeLast()
                        guard current.name == closingName else {
                            throw .malformedXML(
                                part: partName,
                                reason: "Mismatched closing tag '</\(closingName)>', expected '</\(current.name)>'"
                            )
                        }
                        let built = current.build()
                        if stack.isEmpty {
                            return built
                        }
                        stack[stack.count - 1].flushText()
                        stack[stack.count - 1].hasElementChild = true
                        stack[stack.count - 1].children.append(.element(built))
                    } else if matchesASCII("<!") {
                        throw .malformedXML(part: partName, reason: "Unexpected markup declaration inside element")
                    } else {
                        let nextDepth = stack.count + 1
                        let (childFrame, selfClosing) = try parseOpeningTag(nextDepth: nextDepth)
                        stack[stack.count - 1].flushText()
                        stack[stack.count - 1].hasElementChild = true
                        if selfClosing {
                            stack[stack.count - 1].children.append(.element(childFrame.build()))
                        } else {
                            stack.append(childFrame)
                        }
                    }
                } else {
                    let text = try readCharacterData()
                    stack[stack.count - 1].pendingText.append(text)
                }
            }

            throw .malformedXML(part: partName, reason: "Missing root element")
        }

        private mutating func parseOpeningTag(nextDepth: Int) throws(OfficeError) -> (ElementFrame, Bool) {
            guard !isEOF, bytes[pos] == 0x3C else {
                throw .malformedXML(part: partName, reason: "Expected '<' at start of element")
            }
            pos += 1 // skip '<'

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

            let elementName = try readName()
            var attributes: [XMLAttribute] = []
            var seenAttrNames = Set<String>()

            while !isEOF {
                let hadWhitespace = skipWhitespace()
                guard !isEOF else {
                    throw .malformedXML(part: partName, reason: "Unterminated opening tag '<\(elementName)>'")
                }

                if bytes[pos] == 0x3E { // '>'
                    pos += 1
                    return (ElementFrame(name: elementName, attributes: attributes), false)
                }
                if matchesASCII("/>") {
                    pos += 2
                    return (ElementFrame(name: elementName, attributes: attributes), true)
                }

                if !hadWhitespace {
                    throw .malformedXML(part: partName, reason: "Expected whitespace before attribute in '<\(elementName)>'")
                }

                let attrName = try readName()
                if !seenAttrNames.insert(attrName).inserted {
                    throw .malformedXML(part: partName, reason: "Duplicate attribute '\(attrName)' on '<\(elementName)>'")
                }

                skipWhitespace()
                guard !isEOF, bytes[pos] == 0x3D else { // '='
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
            guard !isEOF, bytes[pos] == 0x22 || bytes[pos] == 0x27 else {
                throw .malformedXML(part: partName, reason: "Expected quoted attribute value")
            }
            let quote = bytes[pos]
            pos += 1

            var result = ""
            var chunkStart = pos

            while !isEOF {
                let b = bytes[pos]
                if b == quote {
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    pos += 1
                    return result
                }
                if b == 0x3C { // '<' is forbidden literally in attribute values
                    throw .malformedXML(part: partName, reason: "Unescaped '<' in attribute value")
                }
                if b == 0x26 { // '&'
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    let decoded = try readEntityReference()
                    result.unicodeScalars.append(decoded)
                    chunkStart = pos
                    continue
                }
                if b == 0x09 || b == 0x0A || b == 0x0D { // XML 1.0 §3.3.3 whitespace normalization
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    if b == 0x0D && pos + 1 < bytes.count && bytes[pos + 1] == 0x0A {
                        pos += 2
                    } else {
                        pos += 1
                    }
                    result.append(" ")
                    chunkStart = pos
                    continue
                }
                pos += 1
            }

            throw .malformedXML(part: partName, reason: "Unterminated attribute value")
        }

        private mutating func readCharacterData() throws(OfficeError) -> String {
            var result = ""
            var chunkStart = pos

            while !isEOF {
                let b = bytes[pos]
                if b == 0x3C { // '<'
                    break
                }
                if b == 0x5D && pos + 2 < bytes.count && bytes[pos + 1] == 0x5D && bytes[pos + 2] == 0x3E { // "]]>"
                    throw .malformedXML(part: partName, reason: "Unescaped ']]>' is not permitted in character data")
                }
                if b == 0x26 { // '&'
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    let decoded = try readEntityReference()
                    result.unicodeScalars.append(decoded)
                    chunkStart = pos
                    continue
                }
                if b == 0x0D { // XML 1.0 §2.11 line-ending normalization
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    if pos + 1 < bytes.count && bytes[pos + 1] == 0x0A {
                        pos += 2
                    } else {
                        pos += 1
                    }
                    result.append("\n")
                    chunkStart = pos
                    continue
                }
                pos += 1
            }

            if chunkStart < pos {
                result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
            }
            return result
        }

        private mutating func readCDATA() throws(OfficeError) -> String {
            pos += 9 // skip "<![CDATA["
            var result = ""
            var chunkStart = pos

            while pos + 2 < bytes.count {
                if bytes[pos] == 0x5D && bytes[pos + 1] == 0x5D && bytes[pos + 2] == 0x3E { // "]]>"
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    pos += 3
                    return result
                }
                if bytes[pos] == 0x0D { // XML 1.0 §2.11 line-ending normalization
                    if chunkStart < pos {
                        result.append(String(decoding: bytes[chunkStart..<pos], as: UTF8.self))
                    }
                    if bytes[pos + 1] == 0x0A {
                        pos += 2
                    } else {
                        pos += 1
                    }
                    result.append("\n")
                    chunkStart = pos
                    continue
                }
                pos += 1
            }

            throw .malformedXML(part: partName, reason: "Unterminated CDATA section")
        }

        private mutating func readEntityReference() throws(OfficeError) -> Unicode.Scalar {
            pos += 1 // skip '&'
            let start = pos
            while !isEOF && bytes[pos] != 0x3B { // ';'
                let b = bytes[pos]
                if isXMLWhitespaceByte(b) || b == 0x3C || b == 0x26 {
                    throw .malformedXML(part: partName, reason: "Unterminated entity reference")
                }
                pos += 1
            }
            guard !isEOF, pos > start else {
                throw .malformedXML(part: partName, reason: "Empty or unterminated entity reference")
            }
            let token = String(decoding: bytes[start..<pos], as: UTF8.self)
            pos += 1 // skip ';'

            switch token {
            case "amp": return "&"
            case "lt": return "<"
            case "gt": return ">"
            case "quot": return "\""
            case "apos": return "'"
            default:
                if token.hasPrefix("#x") {
                    let hexDigits = token.dropFirst(2)
                    guard !hexDigits.isEmpty,
                          hexDigits.allSatisfy({ $0.isHexDigit }),
                          let code = UInt32(hexDigits, radix: 16),
                          XMLWriter.isValidXMLScalar(code),
                          let scalar = Unicode.Scalar(code) else {
                        throw .malformedXML(part: partName, reason: "Invalid hex character reference '&\(token);'")
                    }
                    return scalar
                } else if token.hasPrefix("#") {
                    let decDigits = token.dropFirst(1)
                    guard !decDigits.isEmpty,
                          decDigits.allSatisfy({ $0.isASCII && $0.isNumber }),
                          let code = UInt32(decDigits, radix: 10),
                          XMLWriter.isValidXMLScalar(code),
                          let scalar = Unicode.Scalar(code) else {
                        throw .malformedXML(part: partName, reason: "Invalid decimal character reference '&\(token);'")
                    }
                    return scalar
                }
                throw .malformedXML(part: partName, reason: "Unknown entity reference '&\(token);'")
            }
        }

        private mutating func readName() throws(OfficeError) -> String {
            guard !isEOF else {
                throw .malformedXML(part: partName, reason: "Unexpected end of XML while expecting name")
            }
            let first = bytes[pos]
            guard isValidNameStartByte(first) else {
                throw .malformedXML(part: partName, reason: "Invalid XML name start character")
            }
            let start = pos
            pos += 1
            while !isEOF && isValidNameCharByte(bytes[pos]) {
                pos += 1
            }
            return String(decoding: bytes[start..<pos], as: UTF8.self)
        }

        private func isValidNameStartByte(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) // A-Z
                || (b >= 0x61 && b <= 0x7A) // a-z
                || b == 0x5F // _
                || b == 0x3A // :
                || b >= 0x80 // UTF-8 multibyte scalar
        }

        private func isValidNameCharByte(_ b: UInt8) -> Bool {
            isValidNameStartByte(b)
                || (b >= 0x30 && b <= 0x39) // 0-9
                || b == 0x2D // -
                || b == 0x2E // .
        }

        @discardableResult
        private mutating func skipWhitespace() -> Bool {
            let start = pos
            while !isEOF && isXMLWhitespaceByte(bytes[pos]) {
                pos += 1
            }
            return pos > start
        }

        private func matchesASCII(_ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard pos + count <= bytes.count else { return false }
            return literal.withUTF8Buffer { litBuf in
                for i in 0..<count where bytes[pos + i] != litBuf[i] {
                    return false
                }
                return true
            }
        }

        private func matchesASCIICaseInsensitive(_ literal: StaticString) -> Bool {
            let count = literal.utf8CodeUnitCount
            guard pos + count <= bytes.count else { return false }
            return literal.withUTF8Buffer { litBuf in
                for i in 0..<count {
                    let a = bytes[pos + i]
                    let b = litBuf[i]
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
