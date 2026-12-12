import Foundation

public enum XMLWriter {
    public static func serialize(_ document: XMLDocument) throws(OfficeError) -> Data {
        let xml = try serializeToString(document)
        return Data(xml.utf8)
    }

    public static func serializeToString(_ document: XMLDocument) throws(OfficeError) -> String {
        let standaloneValue = document.standalone ? "yes" : "no"
        var buffer = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"\(standaloneValue)\"?>\n"
        try writeElement(document.root, into: &buffer)
        return buffer
    }

    public static func serializeElement(_ element: XMLElement) throws(OfficeError) -> String {
        var buffer = ""
        try writeElement(element, into: &buffer)
        return buffer
    }

    public static func containsInvalidXMLCharacters(_ text: String) -> Unicode.Scalar? {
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

    private static func writeElement(_ element: XMLElement, into buffer: inout String) throws(OfficeError) {
        if element.name.isEmpty {
            throw .malformedXML(part: "xml", reason: "XML element name cannot be empty")
        }
        if let invalid = containsInvalidXMLCharacters(element.name) {
            throw .malformedXML(
                part: element.name,
                reason: "Illegal XML character \(formatScalar(invalid)) in element name"
            )
        }

        buffer.append("<")
        buffer.append(element.name)

        for attr in element.attributes {
            if attr.name.isEmpty {
                throw .malformedXML(part: element.name, reason: "XML attribute name cannot be empty")
            }
            if let invalid = containsInvalidXMLCharacters(attr.name) {
                throw .malformedXML(
                    part: element.name,
                    reason: "Illegal XML character \(formatScalar(invalid)) in attribute name"
                )
            }
            if let invalid = containsInvalidXMLCharacters(attr.value) {
                throw .malformedXML(
                    part: element.name,
                    reason: "Illegal XML character \(formatScalar(invalid)) in attribute '\(attr.name)'"
                )
            }
            buffer.append(" ")
            buffer.append(attr.name)
            buffer.append("=\"")
            appendEscapedAttribute(attr.value, into: &buffer)
            buffer.append("\"")
        }

        if element.children.isEmpty {
            buffer.append("/>")
            return
        }

        buffer.append(">")
        for child in element.children {
            switch child {
            case .text(let text):
                if let invalid = containsInvalidXMLCharacters(text) {
                    throw .malformedXML(
                        part: element.name,
                        reason: "Illegal XML character \(formatScalar(invalid)) in text content"
                    )
                }
                appendEscapedText(text, into: &buffer)
            case .element(let childElement):
                try writeElement(childElement, into: &buffer)
            }
        }
        buffer.append("</")
        buffer.append(element.name)
        buffer.append(">")
    }

    private static func appendEscapedText(_ text: String, into buffer: inout String) {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: // &
                buffer.append("&amp;")
            case 0x3C: // <
                buffer.append("&lt;")
            case 0x3E: // >
                buffer.append("&gt;")
            default:
                buffer.unicodeScalars.append(scalar)
            }
        }
    }

    private static func appendEscapedAttribute(_ value: String, into buffer: inout String) {
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x26: // &
                buffer.append("&amp;")
            case 0x3C: // <
                buffer.append("&lt;")
            case 0x3E: // >
                buffer.append("&gt;")
            case 0x22: // "
                buffer.append("&quot;")
            case 0x09: // \t
                buffer.append("&#9;")
            case 0x0A: // \n
                buffer.append("&#10;")
            case 0x0D: // \r
                buffer.append("&#13;")
            default:
                buffer.unicodeScalars.append(scalar)
            }
        }
    }

    private static func formatScalar(_ scalar: Unicode.Scalar) -> String {
        let hex = String(scalar.value, radix: 16, uppercase: true)
        let padded = hex.count < 4 ? String(repeating: "0", count: 4 - hex.count) + hex : hex
        return "0x\(padded)"
    }
}
