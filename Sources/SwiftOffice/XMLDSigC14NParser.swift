import Foundation
import SwiftOfficeCore

// MARK: - W3C XML 1.0 faithful input model

/// A document as W3C Canonical XML 1.0 sees it: the document element plus the processing instructions
/// before and after it. Comments are dropped (only the `#WithComments`-less algorithms are supported).
struct C14NDocument: Sendable {
    var prolog: [SwiftOfficeCore.XMLElement]
    var root: SwiftOfficeCore.XMLElement
    var epilog: [SwiftOfficeCore.XMLElement]
}

/// Processing instructions ride inside `SwiftOfficeCore.XMLElement` trees as childless sentinel elements
/// named `"?"`. That name can never come from real markup (`?` is not a NameStartChar), so the sentinel
/// is invisible to `firstChild(localName:)` / `textContent` navigation and is rendered only by the
/// canonicalizer.
enum C14NProcessingInstruction {
    static let sentinelName = "?"

    static func make(target: String, data: String) -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement(
            sentinelName,
            attributes: [XMLAttribute("target", target), XMLAttribute("data", data)],
            children: []
        )
    }

    static func decode(_ element: SwiftOfficeCore.XMLElement) -> (target: String, data: String)? {
        guard element.name == sentinelName,
              let target = element.attributes.first(where: { $0.name == "target" })?.value else {
            return nil
        }
        return (target, element.attributes.first { $0.name == "data" }?.value ?? "")
    }
}

/// Parser for XML that will be canonicalized (XML-DSig `SignedInfo`, C14N-transformed parts).
///
/// Unlike `XMLTreeParser`, which serves document models, it keeps every text node including
/// indentation, keeps processing instructions, applies XML 1.0 §2.11 line-end normalization to the
/// raw source only (so `&#xD;` survives as U+000D), and applies §3.3.3 attribute-value normalization.
/// DTDs are rejected, so no external or custom entity can be expanded; depth and node count follow
/// `SecurityLimits`.
struct C14NXMLParser {
    private let bytes: [UInt8]
    private let limits: SecurityLimits
    private var pos = 0
    private var nodeCount = 0
    private var attributeCount = 0

    private struct OpenElement {
        var name: String
        var attributes: [XMLAttribute]
        var children: [XMLChild] = []
        var namespaceCount = 0
    }

    static func parse(_ data: Data, limits: SecurityLimits) throws(OfficeError) -> C14NDocument {
        var parser = C14NXMLParser(bytes: try normalizedUTF8(data), limits: limits)
        return try parser.parseDocument()
    }

    private init(bytes: [UInt8], limits: SecurityLimits) {
        self.bytes = bytes
        self.limits = limits
    }

    /// Decodes to UTF-8 and performs §2.11 line-end normalization on the raw (unescaped) source.
    private static func normalizedUTF8(_ data: Data) throws(OfficeError) -> [UInt8] {
        let text: String?
        if data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data.dropFirst(2), encoding: .utf16BigEndian)
        } else if data.starts(with: [0xFF, 0xFE]) {
            text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
        } else {
            text = String(data: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, encoding: .utf8)
        }
        guard let text else { throw .damaged("C14N input is not valid UTF-8 or BOM-marked UTF-16") }
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        var previousWasCR = false
        for byte in text.utf8 {
            if byte == 0x0D {
                out.append(0x0A)
                previousWasCR = true
                continue
            }
            if byte == 0x0A && previousWasCR {
                previousWasCR = false
                continue
            }
            previousWasCR = false
            out.append(byte)
        }
        return out
    }

    // MARK: Document level

    private mutating func parseDocument() throws(OfficeError) -> C14NDocument {
        var prolog: [SwiftOfficeCore.XMLElement] = []
        var epilog: [SwiftOfficeCore.XMLElement] = []
        var root: SwiftOfficeCore.XMLElement?
        while pos < bytes.count {
            if bytes[pos] != 0x3C {
                guard isXMLWhitespace(bytes[pos]) else {
                    throw .damaged("C14N input has character data outside the document element")
                }
                pos += 1
                continue
            }
            if hasPrefix("<?") {
                if let instruction = try parseProcessingInstruction() {
                    try countNode()
                    if root == nil { prolog.append(instruction) } else { epilog.append(instruction) }
                }
            } else if hasPrefix("<!--") {
                try skipComment()
            } else if hasPrefix("<!") {
                throw .limitExceeded("DTD declarations are not allowed in canonicalized XML")
            } else {
                guard root == nil else { throw .damaged("C14N input has more than one document element") }
                root = try parseElementTree()
            }
        }
        guard let root else { throw .damaged("C14N input has no document element") }
        return C14NDocument(prolog: prolog, root: root, epilog: epilog)
    }

    // MARK: Element content

    /// Iterative so hostile nesting is bounded by `maxXMLDepth` rather than the call stack.
    private mutating func parseElementTree() throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        var stack: [OpenElement] = []
        var pendingText: [UInt8] = []
        repeat {
            if pos >= bytes.count { throw .damaged("Unterminated element in C14N input") }
            if bytes[pos] != 0x3C {
                if bytes[pos] == 0x26 {
                    try appendReference(into: &pendingText)
                } else {
                    pendingText.append(bytes[pos])
                    pos += 1
                }
                continue
            }
            if hasPrefix("<![CDATA[") {
                try appendCDATA(into: &pendingText)
                continue
            }
            flushText(&pendingText, into: &stack)
            if hasPrefix("</") {
                let closed = try parseEndTag(matching: stack.popLast())
                if stack.isEmpty { return closed }
                stack[stack.count - 1].children.append(.element(closed))
            } else if hasPrefix("<?") {
                if let instruction = try parseProcessingInstruction() {
                    try countNode()
                    stack[stack.count - 1].children.append(.element(instruction))
                }
            } else if hasPrefix("<!--") {
                try skipComment()
            } else if hasPrefix("<!") {
                throw .limitExceeded("DTD declarations are not allowed in canonicalized XML")
            } else {
                var (open, selfClosing) = try parseStartTag()
                open.namespaceCount = (stack.last?.namespaceCount ?? 0) + open.attributes.count(where: \.isNamespaceDeclaration)
                guard open.namespaceCount <= XMLTreeParser.maxNamespaces else {
                    throw .limitExceeded("More than \(XMLTreeParser.maxNamespaces) XML namespaces are in effect in C14N input")
                }
                guard stack.count < limits.maxXMLDepth else {
                    throw .limitExceeded("C14N XML nesting exceeds maxXMLDepth (\(limits.maxXMLDepth))")
                }
                if selfClosing {
                    let element = SwiftOfficeCore.XMLElement(open.name, attributes: open.attributes, children: [])
                    if stack.isEmpty { return element }
                    stack[stack.count - 1].children.append(.element(element))
                } else {
                    stack.append(open)
                }
            }
        } while true
    }

    private mutating func flushText(_ pending: inout [UInt8], into stack: inout [OpenElement]) {
        guard !pending.isEmpty, !stack.isEmpty else {
            pending.removeAll(keepingCapacity: true)
            return
        }
        stack[stack.count - 1].children.append(.text(String(decoding: pending, as: UTF8.self)))
        pending.removeAll(keepingCapacity: true)
    }

    private mutating func parseStartTag() throws(OfficeError) -> (OpenElement, Bool) {
        pos += 1
        let name = try readName()
        try countNode()
        var attributes: [XMLAttribute] = []
        var seen: Set<String> = []
        let maxElementAttrs = min(1_024, max(1, limits.maxXMLNodeCount))
        let (scaledAttrCap, attrOv) = limits.maxXMLNodeCount.multipliedReportingOverflow(by: 4)
        let maxTotalAttrs = attrOv ? Int.max : max(1, scaledAttrCap)
        while true {
            let hadSpace = skipWhitespace()
            guard pos < bytes.count else { throw .damaged("Unterminated start tag <\(name)> in C14N input") }
            if bytes[pos] == 0x3E {
                pos += 1
                return (OpenElement(name: name, attributes: attributes), false)
            }
            if hasPrefix("/>") {
                pos += 2
                return (OpenElement(name: name, attributes: attributes), true)
            }
            guard hadSpace else { throw .damaged("Missing whitespace between attributes of <\(name)>") }
            let attrName = try readName()
            guard seen.insert(attrName).inserted else {
                throw .damaged("Duplicate attribute \(attrName) on <\(name)> in C14N input")
            }
            attributeCount += 1
            if attributes.count >= maxElementAttrs || attributeCount > maxTotalAttrs {
                throw .limitExceeded("C14N XML attribute count exceeds security limit")
            }
            skipWhitespace()
            guard pos < bytes.count, bytes[pos] == 0x3D else { throw .damaged("Expected '=' after \(attrName)") }
            pos += 1
            skipWhitespace()
            attributes.append(XMLAttribute(attrName, try readAttributeValue()))
        }
    }

    private mutating func parseEndTag(matching open: OpenElement?) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        pos += 2
        let name = try readName()
        skipWhitespace()
        guard pos < bytes.count, bytes[pos] == 0x3E, let open, open.name == name else {
            throw .damaged("Mismatched end tag </\(name)> in C14N input")
        }
        pos += 1
        return SwiftOfficeCore.XMLElement(open.name, attributes: open.attributes, children: open.children)
    }

    /// §3.3.3: literal whitespace becomes U+0020, references keep their exact character.
    private mutating func readAttributeValue() throws(OfficeError) -> String {
        guard pos < bytes.count, bytes[pos] == 0x22 || bytes[pos] == 0x27 else {
            throw .damaged("Unquoted attribute value in C14N input")
        }
        let quote = bytes[pos]
        pos += 1
        var value: [UInt8] = []
        while pos < bytes.count, bytes[pos] != quote {
            switch bytes[pos] {
            case 0x3C:
                throw .damaged("'<' in attribute value in C14N input")
            case 0x26:
                try appendReference(into: &value)
            case 0x09, 0x0A:
                value.append(0x20)
                pos += 1
            default:
                value.append(bytes[pos])
                pos += 1
            }
        }
        guard pos < bytes.count else { throw .damaged("Unterminated attribute value in C14N input") }
        pos += 1
        return String(decoding: value, as: UTF8.self)
    }

    // MARK: References, CDATA, comments, PIs

    private mutating func appendReference(into out: inout [UInt8]) throws(OfficeError) {
        guard let semicolon = bytes[pos...].prefix(16).firstIndex(of: 0x3B) else {
            throw .damaged("Unterminated entity reference in C14N input")
        }
        let body = String(decoding: bytes[(pos + 1) ..< semicolon], as: UTF8.self)
        pos = semicolon + 1
        let scalar: Unicode.Scalar?
        switch body {
        case "lt": scalar = "<"
        case "gt": scalar = ">"
        case "amp": scalar = "&"
        case "apos": scalar = "'"
        case "quot": scalar = "\""
        default:
            if body.hasPrefix("#x") {
                scalar = UInt32(body.dropFirst(2), radix: 16).flatMap { Unicode.Scalar($0) }
            } else if body.hasPrefix("#") {
                scalar = UInt32(body.dropFirst(), radix: 10).flatMap { Unicode.Scalar($0) }
            } else {
                throw .limitExceeded("Undeclared entity &\(body); in canonicalized XML")
            }
        }
        guard let scalar, isXMLChar(scalar) else {
            throw .damaged("Invalid character reference &\(body); in C14N input")
        }
        out.append(contentsOf: Array(String(Character(scalar)).utf8))
    }

    private mutating func appendCDATA(into out: inout [UInt8]) throws(OfficeError) {
        let start = pos + 9
        guard let end = find([0x5D, 0x5D, 0x3E], from: start) else {
            throw .damaged("Unterminated CDATA section in C14N input")
        }
        out.append(contentsOf: bytes[start ..< end])
        pos = end + 3
    }

    private mutating func skipComment() throws(OfficeError) {
        guard let end = find([0x2D, 0x2D, 0x3E], from: pos + 4) else {
            throw .damaged("Unterminated comment in C14N input")
        }
        pos = end + 3
    }

    /// Returns `nil` for the XML declaration, which is not a processing instruction.
    private mutating func parseProcessingInstruction() throws(OfficeError) -> SwiftOfficeCore.XMLElement? {
        pos += 2
        let target = try readName()
        guard let end = find([0x3F, 0x3E], from: pos) else {
            throw .damaged("Unterminated processing instruction in C14N input")
        }
        skipWhitespace()
        let dataStart = min(pos, end)
        let data = String(decoding: bytes[dataStart ..< end], as: UTF8.self)
        pos = end + 2
        if target.lowercased() == "xml" { return nil }
        return C14NProcessingInstruction.make(target: target, data: data)
    }

    // MARK: Lexical helpers

    private mutating func countNode() throws(OfficeError) {
        nodeCount += 1
        guard nodeCount <= limits.maxXMLNodeCount else {
            throw .limitExceeded("C14N XML node count exceeds maxXMLNodeCount (\(limits.maxXMLNodeCount))")
        }
    }

    private mutating func readName() throws(OfficeError) -> String {
        let start = pos
        while pos < bytes.count {
            let byte = bytes[pos]
            if isXMLWhitespace(byte) || byte == 0x3E || byte == 0x2F || byte == 0x3D || byte == 0x3F
                || byte == 0x3C || byte == 0x22 || byte == 0x27 {
                break
            }
            pos += 1
        }
        guard pos > start else { throw .damaged("Expected an XML name in C14N input") }
        return String(decoding: bytes[start ..< pos], as: UTF8.self)
    }

    @discardableResult
    private mutating func skipWhitespace() -> Bool {
        let start = pos
        while pos < bytes.count, isXMLWhitespace(bytes[pos]) { pos += 1 }
        return pos > start
    }

    private func hasPrefix(_ literal: StaticString) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard bytes.count - pos >= count else { return false }
        return literal.withUTF8Buffer { buffer in
            for idx in 0 ..< count where bytes[pos + idx] != buffer[idx] { return false }
            return true
        }
    }

    private func find(_ needle: [UInt8], from start: Int) -> Int? {
        guard needle.count <= bytes.count, start <= bytes.count - needle.count else { return nil }
        var idx = start
        while idx <= bytes.count - needle.count {
            if bytes[idx] == needle[0], bytes[idx ..< idx + needle.count].elementsEqual(needle) { return idx }
            idx += 1
        }
        return nil
    }

    private func isXMLWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private func isXMLChar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x0D, 0x20 ... 0xD7FF, 0xE000 ... 0xFFFD, 0x10000 ... 0x10FFFF: return true
        default: return false
        }
    }
}
