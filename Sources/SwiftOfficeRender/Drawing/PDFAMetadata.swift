import Foundation
import SwiftOfficeCore

// MARK: - Options

/// Which kind of PDF an export writes.
public enum PDFConformance: String, Sendable, Hashable, Codable, CaseIterable {
    /// An ordinary PDF. Common fonts such as Arial are not embedded, because all viewers have them.
    case standard
    /// PDF/A-2b for archives: the file looks the same everywhere, because it contains all its fonts.
    case pdfA2b = "pdfa-2b"
    /// PDF/A-2u: like `pdfA2b`, and all text can be searched and copied.
    case pdfA2u = "pdfa-2u"
    /// PDF/A-2a: like `pdfA2u`, and the file is tagged.
    case pdfA2a = "pdfa-2a"

    var isArchival: Bool { self != .standard }

    /// The letter in the metadata.
    fileprivate var level: String? {
        switch self {
        case .standard: nil
        case .pdfA2b: "B"
        case .pdfA2u: "U"
        case .pdfA2a: "A"
        }
    }
}

/// What an exported PDF contains besides its pages.
///
/// A missing language, title, author, subject or keywords come from the document, if it has them.
public struct PDFExportOptions: Sendable, Hashable, Codable {
    public var conformance: PDFConformance
    /// Writes headings, lists, tables and descriptions of pictures for screen readers, and bookmarks for the headings. Always
    /// on with `PDFConformance.pdfA2a`.
    public var isTagged: Bool
    /// Language tag of the text, such as `en-US`.
    public var language: String?
    public var title: String?
    public var author: String?
    public var subject: String?
    public var keywords: [String]
    /// `nil` takes the time in the environment variable `SOURCE_DATE_EPOCH`. Without it, the file has no date, so that the same
    /// document always gives the same file.
    public var creationDate: Date?

    public init(
        conformance: PDFConformance = .standard,
        isTagged: Bool = false,
        language: String? = nil,
        title: String? = nil,
        author: String? = nil,
        subject: String? = nil,
        keywords: [String] = [],
        creationDate: Date? = nil
    ) {
        self.conformance = conformance
        self.isTagged = isTagged
        self.language = language
        self.title = title
        self.author = author
        self.subject = subject
        self.keywords = keywords
        self.creationDate = creationDate
    }

    var writesTags: Bool { isTagged || conformance == .pdfA2a }
    /// The file holds its pages and nothing about them.
    var isPlain: Bool { self == PDFExportOptions() }

    /// Fills what is missing with the properties of a document. Throws for a language that is no language tag; one in a document
    /// counts as missing.
    func completed(with properties: DocumentProperties?, language other: String?) throws(OfficeError) -> PDFExportOptions {
        func stated(_ own: String?, _ other: String?) -> String? { [own, other].compactMap { $0 }.first { !$0.isEmpty } }
        if let language, !language.isEmpty, !LanguageTag.isWellFormed(language) {
            throw .invalidArgument("'\(language)' is not a language tag such as en-US.")
        }
        var result = self
        result.language = stated(language, other.flatMap { LanguageTag.isWellFormed($0) ? $0 : nil })
        result.title = stated(title, properties?.title)
        result.author = stated(author, properties?.author)
        result.subject = stated(subject, properties?.subject)
        if keywords.isEmpty { result.keywords = properties?.keywords ?? [] }
        result.creationDate = creationDate ?? SourceDateEpoch.date(ProcessInfo.processInfo.environment["SOURCE_DATE_EPOCH"])
        return result
    }
}

/// Tags for languages (BCP 47, RFC 5646 section 2.1).
enum LanguageTag {
    /// Old tags that do not follow the syntax.
    private static let irregular: Set<String> = [
        "en-gb-oed", "i-ami", "i-bnn", "i-default", "i-enochian", "i-hak", "i-klingon", "i-lux", "i-mingo", "i-navajo", "i-pwn", "i-tao",
        "i-tay", "i-tsu", "sgn-be-fr", "sgn-be-nl", "sgn-ch-de"
    ]

    /// Whether a tag follows the syntax. The languages themselves are not looked up.
    static func isWellFormed(_ tag: String) -> Bool {
        // Some other letters, such as the sign for kelvin, have ASCII ones as their lower case.
        guard tag.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        let tag = tag.lowercased()
        if irregular.contains(tag) { return true }
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ (1...8).contains($0.utf8.count) && $0.utf8.allSatisfy(isLetterOrDigit) }) else { return false }
        func isLetters(_ part: Substring) -> Bool { part.utf8.allSatisfy { $0 > 0x39 } }
        func isDigits(_ part: Substring) -> Bool { part.utf8.allSatisfy { $0 <= 0x39 } }
        var rest = parts[...]
        func take(upTo count: Int = 1, _ matches: (Substring) -> Bool) {
            for _ in 0..<count { if let next = rest.first, matches(next) { rest.removeFirst() } }
        }
        if let first = rest.first, first != "x" {
            guard isLetters(first), first.count >= 2 else { return false }
            rest.removeFirst()
            if first.count <= 3 { take(upTo: 3) { $0.count == 3 && isLetters($0) } }
            take { $0.count == 4 && isLetters($0) }
            take { $0.count == 2 && isLetters($0) || $0.count == 3 && isDigits($0) }
            // Neither variants nor extensions may occur twice.
            let variants = rest.prefix { $0.count >= 5 || $0.count == 4 && ($0.utf8.first ?? 0) <= 0x39 }
            guard Set(variants).count == variants.count else { return false }
            rest = rest.dropFirst(variants.count)
            // Extensions: a letter or digit of its own, and what belongs to it.
            var marks: Set<Substring> = []
            while let mark = rest.first, mark.count == 1, mark != "x" {
                guard marks.insert(mark).inserted else { return false }
                rest.removeFirst()
                guard let next = rest.first, next.count >= 2 else { return false }
                take(upTo: parts.count) { $0.count >= 2 }
            }
        }
        return rest.isEmpty || (rest.first == "x" && rest.count > 1)
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) || (0x61...0x7A).contains(byte) }
}

package enum SourceDateEpoch {
    /// Seconds since 1970, which reproducible builds set for all their tools.
    package static func date(_ value: String?) -> Date? {
        value.flatMap(Int64.init).flatMap { (0...253_402_300_799).contains($0) ? Date(timeIntervalSince1970: Double($0)) : nil }
    }
}

// MARK: - Document Information and XMP Metadata

/// The same facts for the information dictionary and the XMP packet, which PDF/A wants to agree.
struct PDFDocumentInfo {
    private static let producer = "SwiftOffice"

    private let options: PDFExportOptions
    /// Whether the file claims PDF/UA-1.
    private let isAccessible: Bool
    private let title: String?
    private let author: String?
    private let subject: String?
    private let keywords: String?
    private let moment: DateComponents?

    /// `fallbackTitle` names a tagged file without a title, because PDF/UA needs one.
    init(_ options: PDFExportOptions, isAccessible: Bool, fallbackTitle: String?) {
        (self.options, self.isAccessible) = (options, isAccessible)
        title = Self.clean(options.title) ?? (options.writesTags ? Self.clean(fallbackTitle) ?? "Untitled" : nil)
        (author, subject) = (Self.clean(options.author), Self.clean(options.subject))
        keywords = Self.clean(options.keywords.joined(separator: ", "))
        moment = options.creationDate.flatMap { date in
            // Dates in PDF have four digits for the year.
            guard (-62_135_596_800...253_402_300_799).contains(date.timeIntervalSince1970), let utc = TimeZone(secondsFromGMT: 0) else {
                return nil
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = utc
            return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        }
    }

    /// Without the characters that XML cannot hold; `nil` if nothing is left.
    private static func clean(_ text: String?) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in (text ?? "").unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: scalars.append(" ")
            case 0..<0x20, 0xFFFE, 0xFFFF: break
            default: scalars.append(scalar)
            }
        }
        let result = PDFNum.limited(String(scalars).trimmingCharacters(in: .whitespacesAndNewlines))
        return result.isEmpty ? nil : result
    }

    private func date(_ format: String) -> String? {
        moment.map {
            String(format: format, $0.year ?? 0, $0.month ?? 0, $0.day ?? 0, $0.hour ?? 0, $0.minute ?? 0, $0.second ?? 0)
        }
    }

    /// The information dictionary.
    var dictionary: String {
        let date = date("(D:%04d%02d%02d%02d%02d%02dZ)")
        let entries: [(name: String, value: String?)] = [
            ("Title", title.map(PDFNum.textString)),
            ("Author", author.map(PDFNum.textString)),
            ("Subject", subject.map(PDFNum.textString)),
            ("Keywords", keywords.map(PDFNum.textString)),
            ("Creator", "(\(Self.producer))"),
            ("Producer", "(\(Self.producer))"),
            ("CreationDate", date),
            ("ModDate", date)
        ]
        let written = entries.compactMap { entry in entry.value.map { "/\(entry.name) \($0)" } }
        return "<< " + written.joined(separator: " ") + " >>"
    }

    /// The XMP packet.
    var packet: Data {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        func property(_ name: String, _ value: String?) -> String {
            value.map { "   <\(name)>\(escaped($0))</\(name)>\n" } ?? ""
        }
        func list(_ name: String, _ kind: String, _ value: String?) -> String {
            let language = kind == "Alt" ? " xml:lang=\"x-default\"" : ""
            return value.map { "   <\(name)><rdf:\(kind)><rdf:li\(language)>\(escaped($0))</rdf:li></rdf:\(kind)></\(name)>\n" } ?? ""
        }
        let date = date("%04d-%02d-%02dT%02d:%02d:%02dZ")
        var body = list("dc:title", "Alt", title)
        body += list("dc:creator", "Seq", author)
        body += list("dc:description", "Alt", subject)
        body += property("pdf:Keywords", keywords)
        body += property("pdf:Producer", Self.producer)
        body += property("xmp:CreatorTool", Self.producer)
        body += property("xmp:CreateDate", date)
        body += property("xmp:ModifyDate", date)
        if let level = options.conformance.level {
            body += property("pdfaid:part", "2") + property("pdfaid:conformance", level)
        }
        if isAccessible {
            body += property("pdfuaid:part", "1")
            // PDF/A does not know this property, so the file has to describe it.
            if options.conformance.isArchival { body += Self.accessibilitySchema }
        }
        let xmp = """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:pdf="http://ns.adobe.com/pdf/1.3/"
            xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/"
            xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/"
            xmlns:pdfaExtension="http://www.aiim.org/pdfa/ns/extension/"
            xmlns:pdfaSchema="http://www.aiim.org/pdfa/ns/schema#"
            xmlns:pdfaProperty="http://www.aiim.org/pdfa/ns/property#">
        \(body)  </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        return Data(xmp.utf8)
    }

    private static let accessibilitySchema = """
       <pdfaExtension:schemas>
        <rdf:Bag>
         <rdf:li rdf:parseType="Resource">
          <pdfaSchema:schema>PDF/UA Universal Accessibility Schema</pdfaSchema:schema>
          <pdfaSchema:namespaceURI>http://www.aiim.org/pdfua/ns/id/</pdfaSchema:namespaceURI>
          <pdfaSchema:prefix>pdfuaid</pdfaSchema:prefix>
          <pdfaSchema:property>
           <rdf:Seq>
            <rdf:li rdf:parseType="Resource">
             <pdfaProperty:name>part</pdfaProperty:name>
             <pdfaProperty:valueType>Integer</pdfaProperty:valueType>
             <pdfaProperty:category>internal</pdfaProperty:category>
             <pdfaProperty:description>Part of ISO 14289 that the file follows</pdfaProperty:description>
            </rdf:li>
           </rdf:Seq>
          </pdfaSchema:property>
         </rdf:li>
        </rdf:Bag>
       </pdfaExtension:schemas>

    """
}

/// What ISO 19005-2, 6.1.13 allows, so that every reader can open a file.
enum PDFALimits {
    static let stringBytes = 32_767
    static let graphicsStates = 28
    static let pageSide = 3.0...14_400.0
}

extension PDFNum {
    private static func isPlain(_ text: String) -> Bool { text.utf8.allSatisfy { (0x20...0x7E).contains($0) } }

    /// The start of `text` that fits into a string of PDF/A.
    static func limited(_ text: String) -> String {
        let most = PDFALimits.stringBytes
        // No text takes more than two bytes for each in UTF-8, and the mark in front.
        guard text.utf8.count > (most - 2) / 2 else { return text }
        if isPlain(text) { return String(text.prefix(most)) }
        var bytes = 2
        let end = text.indices.first { index in
            bytes += text[index].utf16.count * 2
            return bytes > most
        }
        return end.map { String(text[..<$0]) } ?? text
    }

    /// A text string: ASCII as it is, all other text in UTF-16. Longer text than PDF/A allows is cut.
    static func textString(_ whole: String) -> String {
        let text = limited(whole)
        if isPlain(text) { return escapeLiteralString(text) }
        return "<FEFF" + text.utf16.map { String(format: "%04X", $0) }.joined() + ">"
    }
}

// MARK: - sRGB Profile

/// A small profile of sRGB (ICC.1:2001-04), which says what the color numbers of a PDF/A mean.
enum SRGBProfile {
    static let data: Data = {
        func bytes16(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
        func bytes32(_ value: Int) -> [UInt8] { bytes16(value >> 16) + bytes16(value) }
        func xyz(_ x: Double, _ y: Double, _ z: Double) -> [UInt8] {
            [x, y, z].flatMap { bytes32(Int(($0 * 65_536).rounded())) }
        }
        func tag(_ type: String, _ content: [UInt8]) -> [UInt8] {
            let data: [UInt8] = Array(type.utf8) + bytes32(0) + content
            return data + [UInt8](repeating: 0, count: (4 - data.count % 4) % 4)
        }
        func curve(steps: Int) -> [UInt8] {
            let values = (0..<steps).flatMap { step -> [UInt8] in
                let value = Double(step) / Double(steps - 1)
                let linear = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                return bytes16(Int((linear * 65_535).rounded()))
            }
            return tag("curv", bytes32(steps) + values)
        }
        let name: [UInt8] = Array("sRGB IEC61966-2.1".utf8) + [0]
        // No name in Unicode, and none for old Macs.
        let description: [UInt8] = bytes32(name.count) + name + [UInt8](repeating: 0, count: 8 + 3 + 67)
        // The light D50, which all colors of a profile are relative to. The primaries are adapted to it.
        let white = xyz(0.9642, 1, 0.8249)
        let tags: [(names: [String], data: [UInt8])] = [
            (["desc"], tag("desc", description)),
            (["cprt"], tag("text", Array("No copyright, use freely".utf8) + [0])),
            (["wtpt"], tag("XYZ ", white)),
            (["rXYZ"], tag("XYZ ", xyz(0.43607, 0.22249, 0.01392))),
            (["gXYZ"], tag("XYZ ", xyz(0.38515, 0.71687, 0.09708))),
            (["bXYZ"], tag("XYZ ", xyz(0.14307, 0.06061, 0.71410))),
            (["rTRC", "gTRC", "bTRC"], curve(steps: 64))
        ]
        let count = tags.reduce(0) { $0 + $1.names.count }
        let contentStart = 128 + 4 + 12 * count
        var table = bytes32(count)
        var content: [UInt8] = []
        for tag in tags {
            for name in tag.names {
                table += Array(name.utf8)
                table += bytes32(contentStart + content.count) + bytes32(tag.data.count)
            }
            content += tag.data
        }
        var header = bytes32(contentStart + content.count) + bytes32(0) + bytes32(0x0210_0000)
        header += Array("mntrRGB XYZ ".utf8)
        header += [2024, 1, 1, 0, 0, 0].flatMap(bytes16)
        header += Array("acsp".utf8) + [UInt8](repeating: 0, count: 28)
        header += white
        header += [UInt8](repeating: 0, count: 128 - header.count)
        return Data(header + table + content)
    }()
}
