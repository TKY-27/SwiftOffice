import Foundation

package enum XMLWriter {
    package static func serialize(_ document: XMLDocument) throws(OfficeError) -> Data {
        let bytes = try serializeDocumentBytes(document)
        return Data(bytes)
    }

    package static func serializeToString(_ document: XMLDocument) throws(OfficeError) -> String {
        let bytes = try serializeDocumentBytes(document)
        return String(decoding: bytes, as: UTF8.self)
    }

    package static func serializeElement(_ element: XMLElement) throws(OfficeError) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(256)
        try writeElementIterative(element, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    package static func containsInvalidXMLCharacters(_ text: String) -> Unicode.Scalar? {
        for scalar in text.unicodeScalars where !isValidXMLScalar(scalar.value) {
            return scalar
        }
        return nil
    }

    package static func isValidXMLScalar(_ value: UInt32) -> Bool {
        switch value {
        case 0x09, 0x0A, 0x0D,
             0x20...0xD7FF,
             0xE000...0xFFFD,
             0x10000...0x10FFFF:
            return true
        default:
            return false
        }
    }

    package static func isValidXMLNameStartScalar(_ value: UInt32) -> Bool {
        switch value {
        case 0x3A,
             0x41...0x5A,
             0x5F,
             0x61...0x7A,
             0xC0...0xD6,
             0xD8...0xF6,
             0xF8...0x2FF,
             0x370...0x37D,
             0x37F...0x1FFF,
             0x200C...0x200D,
             0x2070...0x218F,
             0x2C00...0x2FEF,
             0x3001...0xD7FF,
             0xF900...0xFDCF,
             0xFDF0...0xFFFD,
             0x10000...0xEFFFF:
            return true
        default:
            return false
        }
    }

    package static func isValidXMLNameScalar(_ value: UInt32) -> Bool {
        if isValidXMLNameStartScalar(value) { return true }
        switch value {
        case 0x2D,
             0x2E,
             0x30...0x39,
             0xB7,
             0x0300...0x036F,
             0x203F...0x2040:
            return true
        default:
            return false
        }
    }

    // MARK: - Single-Buffer Iterative Byte Writer

    private static let declYesBytes = Array("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n".utf8)
    private static let declNoBytes = Array("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"no\"?>\n".utf8)
    private static let ampBytes: [UInt8] = [0x26, 0x61, 0x6D, 0x70, 0x3B]       // &amp;
    private static let ltBytes: [UInt8] = [0x26, 0x6C, 0x74, 0x3B]              // &lt;
    private static let gtBytes: [UInt8] = [0x26, 0x67, 0x74, 0x3B]              // &gt;
    private static let quotBytes: [UInt8] = [0x26, 0x71, 0x75, 0x6F, 0x74, 0x3B] // &quot;
    private static let tabBytes: [UInt8] = [0x26, 0x23, 0x39, 0x3B]             // &#9;
    private static let lfBytes: [UInt8] = [0x26, 0x23, 0x31, 0x30, 0x3B]        // &#10;
    private static let crBytes: [UInt8] = [0x26, 0x23, 0x31, 0x33, 0x3B]        // &#13;

    private static func serializeDocumentBytes(_ document: XMLDocument) throws(OfficeError) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(4096)
        out.append(contentsOf: document.standalone ? declYesBytes : declNoBytes)
        try writeElementIterative(document.root, into: &out)
        return out
    }

    private enum WriteStep {
        case open(XMLElement, XMLAttributeScope)
        case children(XMLElement, XMLAttributeScope, index: Int)
    }

    private static func writeElementIterative(_ root: XMLElement, into out: inout [UInt8]) throws(OfficeError) {
        var stack: [WriteStep] = [.open(root, XMLAttributeScope())]
        stack.reserveCapacity(16)

        while !stack.isEmpty {
            let top = stack.count - 1
            switch stack[top] {
            case .open(let element, let parent):
                stack.removeLast()
                let errPart = element.name.isEmpty ? "xml" : element.name
                try validateXMLName(element.name, part: errPart, label: "element name")
                let scope = try parent.applying(element.attributes, part: errPart)

                out.append(0x3C) // '<'
                appendRawUTF8(element.name, into: &out)

                for attr in element.attributes {
                    try validateXMLName(attr.name, part: element.name, label: "attribute name")
                    out.append(0x20) // ' '
                    appendRawUTF8(attr.name, into: &out)
                    out.append(0x3D) // '='
                    out.append(0x22) // '"'
                    try appendEscapedUTF8(
                        attr.value,
                        isAttribute: true,
                        part: element.name,
                        contextLabel: "attribute '\(attr.name)'",
                        into: &out
                    )
                    out.append(0x22) // '"'
                }

                if element.children.isEmpty {
                    out.append(0x2F) // '/'
                    out.append(0x3E) // '>'
                } else {
                    out.append(0x3E) // '>'
                    stack.append(.children(element, scope, index: 0))
                }

            case .children(let element, let scope, let idx):
                let list = element.children
                let name = element.name
                if idx >= list.count {
                    stack.removeLast()
                    out.append(0x3C) // '<'
                    out.append(0x2F) // '/'
                    appendRawUTF8(name, into: &out)
                    out.append(0x3E) // '>'
                    continue
                }
                stack[top] = .children(element, scope, index: idx + 1)
                switch list[idx] {
                case .text(let text):
                    try appendEscapedUTF8(
                        text,
                        isAttribute: false,
                        protectWhitespace: !scope.preserveSpace && (list.count > 1 || scope.explicitDefaultSpace),
                        part: name,
                        contextLabel: "text content",
                        into: &out
                    )
                case .element(let childEl):
                    stack.append(.open(childEl, scope))
                }
            }
        }
    }

    private static func classifyASCIIName(_ buf: UnsafeBufferPointer<UInt8>) -> Int {
        guard !buf.isEmpty else { return -1 }
        let first = buf[0]
        if first >= 0x80 { return 0 }
        guard isASCIINameStart(first) else { return -1 }
        for idx in 1..<buf.count {
            let byte = buf[idx]
            if byte >= 0x80 { return 0 }
            guard isASCIINameChar(byte) else { return -1 }
        }
        return 1
    }

    @inline(__always)
    private static func isASCIINameStart(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41...0x5A, 0x61...0x7A, 0x5F, 0x3A: return true
        default: return false
        }
    }

    @inline(__always)
    private static func isASCIINameChar(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x5F, 0x3A, 0x2D, 0x2E: return true
        default: return false
        }
    }

    private static func validateXMLName(_ name: String, part: String, label: String) throws(OfficeError) {
        if name.isEmpty {
            throw .damaged("XML \(label) cannot be empty", part: part)
        }
        var copy = name
        let asciiResult = copy.withUTF8 { classifyASCIIName($0) }

        if asciiResult == 1 {
            return
        }
        if asciiResult < 0 {
            if let invalid = containsInvalidXMLCharacters(name) {
                throw .damaged("Illegal XML character \(formatScalar(invalid)) in \(label)", part: part)
            }
            throw .damaged("Invalid XML \(label) '\(name)'", part: part)
        }

        var isFirst = true
        for scalar in name.unicodeScalars {
            if !isValidXMLScalar(scalar.value) {
                throw .damaged("Illegal XML character \(formatScalar(scalar)) in \(label)", part: part)
            }
            let valid = isFirst ? isValidXMLNameStartScalar(scalar.value) : isValidXMLNameScalar(scalar.value)
            if !valid {
                throw .damaged("Invalid XML \(label) '\(name)'", part: part)
            }
            isFirst = false
        }
    }

    @inline(__always)
    private static func appendRawUTF8(_ str: String, into out: inout [UInt8]) {
        var copy = str
        copy.withUTF8 { buf in
            out.append(contentsOf: buf)
        }
    }

    private static func appendEscapedUTF8(
        _ str: String,
        isAttribute: Bool,
        protectWhitespace: Bool = false,
        part: String,
        contextLabel: @autoclosure () -> String,
        into out: inout [UInt8]
    ) throws(OfficeError) {
        if str.isEmpty { return }
        var copy = str
        try copy.withTypedUTF8 { (buf: UnsafeBufferPointer<UInt8>) throws(OfficeError) in
            guard let base = buf.baseAddress else { return }
            let total = buf.count
            var pos = 0
            var chunkStart = 0

            // A reference keeps a whitespace-only node from becoming indentation when parsed again.
            if protectWhitespace, XMLTreeParser.isAllXMLWhitespace(str) {
                switch buf[0] {
                case 0x09: out.append(contentsOf: tabBytes)
                case 0x0A: out.append(contentsOf: lfBytes)
                case 0x0D: out.append(contentsOf: crBytes)
                default: out.append(contentsOf: "&#x20;".utf8)
                }
                pos = 1
                chunkStart = 1
            }

            while pos < total {
                pos = advanceEscapingSIMD(
                    base: base,
                    pos: pos,
                    total: total,
                    isAttribute: isAttribute
                )
                guard pos < total else { break }

                let byte = base[pos]
                if byte < 0x80 {
                    try processASCIIEscapedByte(
                        byte: byte,
                        base: base,
                        pos: &pos,
                        chunkStart: &chunkStart,
                        isAttribute: isAttribute,
                        part: part,
                        contextLabel: contextLabel(),
                        into: &out
                    )
                } else {
                    try advanceMultibyteEscapedScalar(
                        byte: byte,
                        base: base,
                        pos: &pos,
                        total: total,
                        part: part,
                        contextLabel: contextLabel()
                    )
                }
            }

            if chunkStart < total {
                out.append(contentsOf: UnsafeBufferPointer(start: base + chunkStart, count: total - chunkStart))
            }
        }
    }

    @inline(__always)
    private static func advanceEscapingSIMD(
        base: UnsafePointer<UInt8>,
        pos: Int,
        total: Int,
        isAttribute: Bool
    ) -> Int {
        let vSpace = SIMD16<UInt8>(repeating: 0x20)
        let vDel = SIMD16<UInt8>(repeating: 0x7F)
        let vAmp = SIMD16<UInt8>(repeating: 0x26)
        let vLt = SIMD16<UInt8>(repeating: 0x3C)
        let vGt = SIMD16<UInt8>(repeating: 0x3E)
        let vQuot = SIMD16<UInt8>(repeating: isAttribute ? 0x22 : 0x26)

        var cursor = pos
        while cursor + 16 <= total {
            let vec = UnsafeRawPointer(base + cursor).loadUnaligned(as: SIMD16<UInt8>.self)
            let stop = (vec .< vSpace)
                .| (vec .>= vDel)
                .| (vec .== vAmp)
                .| (vec .== vLt)
                .| (vec .== vGt)
                .| (vec .== vQuot)
            if !any(stop) {
                cursor += 16
            } else {
                break
            }
        }
        return cursor
    }

    @inline(__always)
    private static func flushUnescapedChunk(
        base: UnsafePointer<UInt8>,
        chunkStart: inout Int,
        upTo pos: Int,
        replacement: [UInt8],
        into out: inout [UInt8]
    ) {
        if chunkStart < pos {
            out.append(contentsOf: UnsafeBufferPointer(start: base + chunkStart, count: pos - chunkStart))
        }
        out.append(contentsOf: replacement)
        chunkStart = pos + 1
    }

    private static func processASCIIEscapedByte(
        byte: UInt8,
        base: UnsafePointer<UInt8>,
        pos: inout Int,
        chunkStart: inout Int,
        isAttribute: Bool,
        part: String,
        contextLabel: @autoclosure () -> String,
        into out: inout [UInt8]
    ) throws(OfficeError) {
        switch byte {
        case 0x26:
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: ampBytes, into: &out)
        case 0x3C:
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: ltBytes, into: &out)
        case 0x3E:
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: gtBytes, into: &out)
        case 0x22 where isAttribute:
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: quotBytes, into: &out)
        case 0x0D:
            // \r -> &#13; in both attributes and text (preserves \r across XML 1.0 §2.11 normalization)
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: crBytes, into: &out)
        case 0x09 where isAttribute:
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: tabBytes, into: &out)
        case 0x0A where isAttribute:
            flushUnescapedChunk(base: base, chunkStart: &chunkStart, upTo: pos, replacement: lfBytes, into: &out)
        case 0x09, 0x0A, 0x20...0x7F:
            break
        default:
            let scalar = Unicode.Scalar(byte)
            throw .damaged("Illegal XML character \(formatScalar(scalar)) in \(contextLabel())", part: part)
        }
        pos += 1
    }

    private static func advanceMultibyteEscapedScalar(
        byte: UInt8,
        base: UnsafePointer<UInt8>,
        pos: inout Int,
        total: Int,
        part: String,
        contextLabel: @autoclosure () -> String
    ) throws(OfficeError) {
        // Check U+FFFE (EF BF BE) and U+FFFF (EF BF BF); all other valid String scalars >= 0x80 are legal XML 1.0.
        if byte == 0xEF && pos + 2 < total && base[pos + 1] == 0xBF {
            let b2 = base[pos + 2]
            if b2 == 0xBE || b2 == 0xBF {
                let code: UInt32 = b2 == 0xBE ? 0xFFFE : 0xFFFF
                if let scalar = Unicode.Scalar(code) {
                    throw .damaged("Illegal XML character \(formatScalar(scalar)) in \(contextLabel())", part: part)
                }
            }
        }

        if byte < 0xE0 {
            pos += min(2, total - pos)
        } else if byte < 0xF0 {
            pos += min(3, total - pos)
        } else {
            pos += min(4, total - pos)
        }
    }

    private static func formatScalar(_ scalar: Unicode.Scalar) -> String {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        let padded = hex.count < 4 ? String(repeating: "0", count: 4 - hex.count) + hex : hex
        return "0x\(padded)"
    }
}
