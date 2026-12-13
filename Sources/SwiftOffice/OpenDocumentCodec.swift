import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument

extension SwiftOfficeCore.XMLElement {
    fileprivate init(
        _ name: String,
        _ attributes: [String: String],
        elements: [SwiftOfficeCore.XMLElement] = []
    ) {
        let sorted = attributes.keys.sorted().map { ($0, attributes[$0] ?? "") }
        self.init(name, sorted, elements: elements)
    }

    fileprivate static func text(
        _ name: String,
        _ attributes: [String: String],
        _ content: String
    ) -> SwiftOfficeCore.XMLElement {
        let sorted = attributes.keys.sorted().map { ($0, attributes[$0] ?? "") }
        return SwiftOfficeCore.XMLElement(name, sorted, text: content)
    }
}

/// OASIS OpenDocument 1.2/1.3 (`.odt`, `.ods`, `.odp`) reader and writer.
public enum OpenDocumentCodec: Sendable {
    /// Supported OASIS OpenDocument formats.
    public enum ODFFormat: String, Sendable, Codable, CaseIterable {
        case odt
        case ods
        case odp

        /// Canonical OASIS OpenDocument MIME media type.
        public var mimeType: String {
            switch self {
            case .odt: return "application/vnd.oasis.opendocument.text"
            case .ods: return "application/vnd.oasis.opendocument.spreadsheet"
            case .odp: return "application/vnd.oasis.opendocument.presentation"
            }
        }

        /// File extension without a leading dot.
        public var fileExtension: String { rawValue }

        /// Initializes an ODF format from a MIME media type string (including template variants).
        public init?(mimeType: String) {
            switch mimeType.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "application/vnd.oasis.opendocument.text",
                 "application/vnd.oasis.opendocument.text-template":
                self = .odt
            case "application/vnd.oasis.opendocument.spreadsheet",
                 "application/vnd.oasis.opendocument.spreadsheet-template":
                self = .ods
            case "application/vnd.oasis.opendocument.presentation",
                 "application/vnd.oasis.opendocument.presentation-template":
                self = .odp
            default:
                return nil
            }
        }
    }

    /// Detects whether a `ZIPArchive` is an OpenDocument package via `mimetype` or `META-INF/manifest.xml`.
    public static func detect(in archive: ZIPArchive, limits: SecurityLimits = .standard) -> ODFFormat? {
        if let mimeData = try? ODFArchiveHelper.extractEntry("mimetype", from: archive, limits: limits),
           let detected = ODFFormat(mimeType: String(decoding: mimeData, as: UTF8.self)) {
            return detected
        }
        guard let manifestData = try? ODFArchiveHelper.extractEntry("META-INF/manifest.xml", from: archive, limits: limits),
              let doc = try? XMLTreeParser.parse(manifestData, partName: "META-INF/manifest.xml", limits: limits) else {
            return nil
        }
        for child in doc.root.elementChildren where ODFXML.hasLocalName(child, "file-entry") {
            if ODFXML.attr(child, "manifest:full-path", local: "full-path") == "/",
               let media = ODFXML.attr(child, "manifest:media-type", local: "media-type"),
               let detected = ODFFormat(mimeType: media) {
                return detected
            }
        }
        return nil
    }

    /// Reads an OpenDocument archive into a unified `OfficeDocument`.
    public static func read(
        from archive: ZIPArchive,
        format: ODFFormat,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> OfficeDocument {
        try ODFArchiveHelper.verifyNotEncrypted(archive: archive, limits: limits)
        switch format {
        case .odt: return .word(try readWordDocument(from: archive, limits: limits))
        case .ods: return .spreadsheet(try readWorkbook(from: archive, limits: limits))
        case .odp: return .presentation(try readPresentation(from: archive, limits: limits))
        }
    }

    /// Reads raw OpenDocument bytes by auto-detecting `.odt`, `.ods`, or `.odp`.
    public static func read(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) -> OfficeDocument {
        let archive = try ZIPArchive(data: data, limits: limits)
        guard let format = detect(in: archive, limits: limits) else {
            throw .invalidArchive("ZIP archive is not a recognized OpenDocument (.odt/.ods/.odp) package")
        }
        return try read(from: archive, format: format, limits: limits)
    }

    /// Reads an `.odt` OpenDocument Text archive into a `WordDocument`.
    public static func readWordDocument(
        from archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> WordDocument {
        let pkg = try ODFPackageLoader.load(from: archive, limits: limits)
        return try ODTContentReader(archive: archive, limits: limits, catalog: pkg.catalog).read(pkg: pkg)
    }

    /// Reads an `.ods` OpenDocument Spreadsheet archive into a `Workbook`.
    public static func readWorkbook(
        from archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Workbook {
        let pkg = try ODFPackageLoader.load(from: archive, limits: limits)
        return try ODSContentReader(limits: limits, catalog: pkg.catalog).read(pkg: pkg)
    }

    /// Reads an `.odp` OpenDocument Presentation archive into a `Presentation`.
    public static func readPresentation(
        from archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Presentation {
        let pkg = try ODFPackageLoader.load(from: archive, limits: limits)
        return try ODPContentReader(archive: archive, limits: limits, catalog: pkg.catalog).read(pkg: pkg)
    }

    /// Serializes a unified `OfficeDocument` into its corresponding `.odt`, `.ods`, or `.odp` ODF 1.2 package.
    public static func write(_ document: OfficeDocument) throws(OfficeError) -> Data {
        switch document {
        case .word(let wordDoc): return try writeWordDocument(wordDoc)
        case .spreadsheet(let workbook): return try writeWorkbook(workbook)
        case .presentation(let presentation): return try writePresentation(presentation)
        }
    }

    /// Serializes a `WordDocument` into a spec-compliant `.odt` ODF 1.2 package.
    public static func writeWordDocument(_ document: WordDocument) throws(OfficeError) -> Data {
        try ODTContentWriter().write(document)
    }

    /// Serializes a `Workbook` into a spec-compliant `.ods` ODF 1.2 package.
    public static func writeWorkbook(_ workbook: Workbook) throws(OfficeError) -> Data {
        try ODSContentWriter().write(workbook)
    }

    /// Serializes a `Presentation` into a spec-compliant `.odp` ODF 1.2 package.
    public static func writePresentation(_ presentation: Presentation) throws(OfficeError) -> Data {
        try ODPContentWriter().write(presentation)
    }
}

// MARK: - ODF Namespaces, XML Helpers & Package Loader

private enum ODFNamespaces {
    static let office = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
    static let style = "urn:oasis:names:tc:opendocument:xmlns:style:1.0"
    static let text = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
    static let table = "urn:oasis:names:tc:opendocument:xmlns:table:1.0"
    static let draw = "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"
    static let xslFO = "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
    static let xlink = "http://www.w3.org/1999/xlink"
    static let dublinCore = "http://purl.org/dc/elements/1.1/"
    static let meta = "urn:oasis:names:tc:opendocument:xmlns:meta:1.0"
    static let number = "urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0"
    static let presentation = "urn:oasis:names:tc:opendocument:xmlns:presentation:1.0"
    static let svg = "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"
    static let openFormula = "urn:oasis:names:tc:opendocument:xmlns:of:1.2"
    static let manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"

    static func contentRootAttributes() -> [String: String] {
        [
            "xmlns:office": office, "xmlns:style": style, "xmlns:text": text,
            "xmlns:table": table, "xmlns:draw": draw, "xmlns:fo": xslFO,
            "xmlns:xlink": xlink, "xmlns:dc": dublinCore, "xmlns:meta": meta,
            "xmlns:number": number, "xmlns:presentation": presentation,
            "xmlns:svg": svg, "xmlns:of": openFormula, "office:version": "1.2"
        ]
    }

    static func stylesRootAttributes() -> [String: String] {
        [
            "xmlns:office": office, "xmlns:style": style, "xmlns:text": text,
            "xmlns:table": table, "xmlns:draw": draw, "xmlns:fo": xslFO,
            "xmlns:svg": svg, "xmlns:number": number, "xmlns:presentation": presentation,
            "office:version": "1.2"
        ]
    }

    static func metaRootAttributes() -> [String: String] {
        [
            "xmlns:office": office, "xmlns:dc": dublinCore,
            "xmlns:meta": meta, "xmlns:xlink": xlink, "office:version": "1.2"
        ]
    }
}

private enum ODFXML {
    static func localName(of qname: String) -> String {
        guard let colon = qname.lastIndex(of: ":") else { return qname }
        return String(qname[qname.index(after: colon)...])
    }

    static func hasLocalName(_ element: XMLElement, _ target: String) -> Bool {
        localName(of: element.name) == target
    }

    static func firstChild(_ element: XMLElement, local target: String) -> XMLElement? {
        for child in element.elementChildren where hasLocalName(child, target) { return child }
        return nil
    }

    static func attr(_ element: XMLElement, _ qualified: String, local: String) -> String? {
        if let exact = element[attribute: qualified] { return exact }
        if let plain = element[attribute: local] { return plain }
        for item in element.attributes where localName(of: item.name) == local { return item.value }
        return nil
    }

    static func parseLengthPoints(_ raw: String?) -> Double? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, !trimmed.hasSuffix("%") else {
            return nil
        }
        let units: [(suffix: String, factor: Double)] = [
            ("pt", 1.0), ("in", 72.0), ("cm", 72.0 / 2.54),
            ("mm", 72.0 / 25.4), ("px", 0.75), ("pc", 12.0)
        ]
        let lower = trimmed.lowercased()
        for item in units where lower.hasSuffix(item.suffix) {
            let numStr = lower.dropLast(item.suffix.count).trimmingCharacters(in: .whitespaces)
            guard let val = Double(numStr), val.isFinite else { return nil }
            return val * item.factor
        }
        guard let plain = Double(lower), plain.isFinite else { return nil }
        return plain
    }

    static func formatPoints(_ points: Double) -> String {
        let rounded = (max(0, points) * 100.0).rounded() / 100.0
        return rounded == rounded.rounded() ? "\(Int(rounded))pt" : "\(rounded)pt"
    }

    static func normalizeHexColor(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text.caseInsensitiveCompare("transparent") != .orderedSame,
              text.caseInsensitiveCompare("auto") != .orderedSame else {
            return nil
        }
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 {
            let chs = Array(text)
            text = String([chs[0], chs[0], chs[1], chs[1], chs[2], chs[2]])
        }
        guard text.count == 6, text.unicodeScalars.allSatisfy({
            ($0.value >= 48 && $0.value <= 57)
                || ($0.value >= 65 && $0.value <= 70)
                || ($0.value >= 97 && $0.value <= 102)
        }) else { return nil }
        return text.uppercased()
    }

    static func extractPlainParagraphText(_ elem: XMLElement, firstLink: inout String?) -> String {
        var output = ""
        collectPlain(elem, into: &output, firstLink: &firstLink)
        return output
    }

    private static func collectPlain(_ elem: XMLElement, into output: inout String, firstLink: inout String?) {
        for node in elem.children {
            if case .text(let str) = node {
                output += str
            } else if case .element(let child) = node {
                switch localName(of: child.name) {
                case "s":
                    let count = max(1, min(4096, Int(attr(child, "text:c", local: "c") ?? "1") ?? 1))
                    output += String(repeating: " ", count: count)
                case "tab":
                    output += "\t"
                case "line-break":
                    output += "\n"
                case "a":
                    if firstLink == nil { firstLink = attr(child, "xlink:href", local: "href") }
                    collectPlain(child, into: &output, firstLink: &firstLink)
                default:
                    collectPlain(child, into: &output, firstLink: &firstLink)
                }
            }
        }
    }

    static func encodeTextSegments(_ text: String, spanStyleName: String?) -> [XMLElement] {
        let spanAttrs = spanStyleName.map { ["text:style-name": $0] } ?? [:]
        var nodes: [XMLElement] = []
        var buffer = ""
        let chars = Array(text)
        var idx = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            nodes.append(XMLElement.text("text:span", spanAttrs, buffer))
            buffer = ""
        }

        while idx < chars.count {
            let chr = chars[idx]
            if chr == "\t" {
                flush()
                nodes.append(XMLElement("text:tab", [:], elements: []))
                idx += 1
            } else if chr == "\n" {
                flush()
                nodes.append(XMLElement("text:line-break", [:], elements: []))
                idx += 1
            } else if chr == " " {
                var runLen = 0
                while idx + runLen < chars.count, chars[idx + runLen] == " " { runLen += 1 }
                if runLen == 1 && !buffer.isEmpty && idx + 1 < chars.count {
                    buffer.append(" ")
                } else {
                    buffer.append(" ")
                    flush()
                    if runLen > 1 {
                        nodes.append(XMLElement("text:s", ["text:c": "\(runLen - 1)"], elements: []))
                    }
                }
                idx += runLen
            } else {
                buffer.append(chr)
                idx += 1
            }
        }
        flush()
        return nodes
    }
}

private enum ODFArchiveHelper {
    static func extractEntry(
        _ targetPath: String,
        from archive: ZIPArchive,
        limits: SecurityLimits
    ) throws(OfficeError) -> Data? {
        let normalized = targetPath.replacingOccurrences(of: "\\", with: "/")
        let trimmed = normalized.hasPrefix("/") ? String(normalized.dropFirst()) : normalized
        if let exact = archive.entries.first(where: { $0.path == trimmed }) {
            return try exact.decodedData(limits: limits)
        }
        if let matched = archive.entries.first(where: { $0.path.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return try matched.decodedData(limits: limits)
        }
        return nil
    }

    static func verifyNotEncrypted(archive: ZIPArchive, limits: SecurityLimits) throws(OfficeError) {
        guard let manifestData = try extractEntry("META-INF/manifest.xml", from: archive, limits: limits) else {
            return
        }
        let doc = try XMLTreeParser.parse(manifestData, partName: "META-INF/manifest.xml", limits: limits)
        for entry in doc.root.elementChildren
        where ODFXML.hasLocalName(entry, "file-entry") && ODFXML.firstChild(entry, local: "encryption-data") != nil {
            throw .encryptedDocument("Encrypted OpenDocument package")
        }
    }

    static func detectImageMediaInfo(_ data: Data) -> (ext: String, mime: String) {
        if data.count >= 8 {
            let base = data.startIndex
            if data[base] == 0x89, data[base + 1] == 0x50, data[base + 2] == 0x4E, data[base + 3] == 0x47 {
                return ("png", "image/png")
            }
            if data[base] == 0xFF, data[base + 1] == 0xD8, data[base + 2] == 0xFF {
                return ("jpg", "image/jpeg")
            }
            if data[base] == 0x47, data[base + 1] == 0x49, data[base + 2] == 0x46 {
                return ("gif", "image/gif")
            }
        }
        return ("png", "image/png")
    }
}

private struct LoadedODFPackage {
    var properties: DocumentProperties
    var catalog: ODFStyleCatalog
    var contentRoot: XMLElement
}

private enum ODFPackageLoader {
    static func load(from archive: ZIPArchive, limits: SecurityLimits) throws(OfficeError) -> LoadedODFPackage {
        try ODFArchiveHelper.verifyNotEncrypted(archive: archive, limits: limits)
        guard let contentData = try ODFArchiveHelper.extractEntry("content.xml", from: archive, limits: limits) else {
            throw .invalidArchive("Missing content.xml in OpenDocument package")
        }
        let contentDoc = try XMLTreeParser.parse(contentData, partName: "content.xml", limits: limits)

        var catalog = ODFStyleCatalog()
        if let stylesData = try ODFArchiveHelper.extractEntry("styles.xml", from: archive, limits: limits) {
            let stylesDoc = try XMLTreeParser.parse(stylesData, partName: "styles.xml", limits: limits)
            catalog.absorb(documentRoot: stylesDoc.root)
        }
        catalog.absorb(documentRoot: contentDoc.root)
        let props = try parseMeta(from: archive, limits: limits)
        return LoadedODFPackage(properties: props, catalog: catalog, contentRoot: contentDoc.root)
    }

    private static func parseMeta(
        from archive: ZIPArchive,
        limits: SecurityLimits
    ) throws(OfficeError) -> DocumentProperties {
        var props = DocumentProperties()
        guard let metaData = try ODFArchiveHelper.extractEntry("meta.xml", from: archive, limits: limits) else {
            return props
        }
        let doc = try XMLTreeParser.parse(metaData, partName: "meta.xml", limits: limits)
        guard let metaElem = ODFXML.firstChild(doc.root, local: "meta") else { return props }

        var initialCreator: String?
        var creator: String?
        var keywords: [String] = []
        for child in metaElem.elementChildren {
            let value = child.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch ODFXML.localName(of: child.name) {
            case "title": props.title = value
            case "subject": props.subject = value
            case "description": props.description = value
            case "creator": creator = value
            case "initial-creator": initialCreator = value
            case "keyword": keywords.append(value)
            default: break
            }
        }
        props.author = initialCreator ?? creator
        props.lastModifiedBy = creator ?? initialCreator
        if !keywords.isEmpty { props.keywords = keywords }
        return props
    }
}

// MARK: - OpenFormula <-> Excel Formula Converter

private enum OpenFormulaConverter {
    static func toExcelFormula(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["of:", "oooc:", "msoxl:"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        while text.hasPrefix("=") { text.removeFirst() }
        guard !text.isEmpty else { return "" }

        let chars = Array(text)
        var output = ""
        var idx = 0
        var inQuotes = false

        while idx < chars.count {
            let chr = chars[idx]
            if chr == "\"" {
                output.append(chr)
                if inQuotes, idx + 1 < chars.count, chars[idx + 1] == "\"" {
                    output.append("\"")
                    idx += 2
                    continue
                }
                inQuotes.toggle()
                idx += 1
            } else if !inQuotes && chr == ";" {
                output.append(",")
                idx += 1
            } else if !inQuotes, chr == "[", let endIdx = findClosingBracket(chars, from: idx + 1) {
                output += convertBracketRef(String(chars[(idx + 1) ..< endIdx]))
                idx = endIdx + 1
            } else {
                output.append(chr)
                idx += 1
            }
        }
        return output
    }

    private static func findClosingBracket(_ chars: [Character], from start: Int) -> Int? {
        var inQuote = false
        for pos in start ..< chars.count {
            if chars[pos] == "'" { inQuote.toggle() }
            if chars[pos] == "]" && !inQuote { return pos }
        }
        return nil
    }

    private static func convertBracketRef(_ inner: String) -> String {
        let converted = inner.split(separator: ":", omittingEmptySubsequences: false).map { seg -> String in
            let trimmed = seg.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(".") { return String(trimmed.dropFirst()) }
            if let dotIdx = findUnquotedDot(in: trimmed) {
                let sheetName = trimmed[..<dotIdx].replacingOccurrences(of: "$", with: "")
                let cellRef = trimmed[trimmed.index(after: dotIdx)...]
                return cellRef.isEmpty ? sheetName : "\(sheetName)!\(cellRef)"
            }
            return trimmed
        }
        if converted.count == 2, converted[1].contains("!") {
            let rhs = converted[1].split(separator: "!").last.map(String.init) ?? converted[1]
            return "\(converted[0]):\(rhs)"
        }
        return converted.joined(separator: ":")
    }

    private static func findUnquotedDot(in text: String) -> String.Index? {
        var inQuote = false
        for idx in text.indices {
            if text[idx] == "'" { inQuote.toggle() }
            if text[idx] == "." && !inQuote { return idx }
        }
        return nil
    }

    static func toOpenFormula(_ excelFormula: String) -> String {
        var trimmed = excelFormula.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("=") { trimmed.removeFirst() }
        guard !trimmed.isEmpty else { return "" }

        let chars = Array(trimmed)
        var out = "of:="
        var idx = 0
        var inQuotes = false
        var inSheetQuote = false

        while idx < chars.count {
            let chr = chars[idx]
            if chr == "\"" && !inSheetQuote {
                out.append(chr)
                if inQuotes, idx + 1 < chars.count, chars[idx + 1] == "\"" {
                    out.append("\"")
                    idx += 2
                    continue
                }
                inQuotes.toggle()
                idx += 1
            } else if inQuotes {
                out.append(chr)
                idx += 1
            } else if chr == "'" {
                inSheetQuote.toggle()
                out.append(chr)
                idx += 1
            } else if !inSheetQuote && chr == "," {
                out.append(";")
                idx += 1
            } else if !inSheetQuote, let refMatch = matchSimpleA1Range(chars, at: idx) {
                out += refMatch.openFormula
                idx = refMatch.nextIndex
            } else {
                out.append(chr)
                idx += 1
            }
        }
        return out
    }

    private static func matchSimpleA1Range(
        _ chars: [Character],
        at start: Int
    ) -> (openFormula: String, nextIndex: Int)? {
        if start > 0 {
            let prev = chars[start - 1]
            if prev.isLetter || prev.isNumber || prev == "_" || prev == "." || prev == "!" || prev == "'" {
                return nil
            }
        }
        guard let firstEnd = scanA1Cell(chars, at: start) else { return nil }
        if firstEnd < chars.count {
            let next = chars[firstEnd]
            if next == "(" || next.isLetter || next.isNumber || next == "_" { return nil }
            if next == ":", let secondEnd = scanA1Cell(chars, at: firstEnd + 1) {
                if secondEnd < chars.count {
                    let tail = chars[secondEnd]
                    if tail.isLetter || tail.isNumber || tail == "_" || tail == "(" { return nil }
                }
                return ("[.\(String(chars[start ..< firstEnd])):.\(String(chars[(firstEnd + 1) ..< secondEnd]))]", secondEnd)
            }
        }
        return ("[.\(String(chars[start ..< firstEnd]))]", firstEnd)
    }

    private static func scanA1Cell(_ chars: [Character], at start: Int) -> Int? {
        var pos = start
        if pos < chars.count, chars[pos] == "$" { pos += 1 }
        let colStart = pos
        while pos < chars.count, chars[pos].isASCII && chars[pos].isLetter { pos += 1 }
        guard (1 ... 3).contains(pos - colStart) else { return nil }
        if pos < chars.count, chars[pos] == "$" { pos += 1 }
        let rowStart = pos
        while pos < chars.count, chars[pos].isASCII && chars[pos].isNumber { pos += 1 }
        guard (1 ... 7).contains(pos - rowStart) else { return nil }
        return pos
    }
}

// MARK: - ODF Style Sheet Model & Parser

private struct ODFStyleDefinition: Sendable {
    var name: String
    var family: String
    var parentName: String?
    var dataStyleName: String?
    var defaultOutlineLevel: Int?
    var fontName: String?
    var fontSize: Double?
    var fontColor: String?
    var isBold: Bool?
    var isItalic: Bool?
    var isUnderline: Bool?
    var alignment: WordAlignment?
    var backgroundColor: String?
    var columnWidthPoints: Double?
    var rowHeightPoints: Double?
}

private struct ODFResolvedStyle: Sendable {
    var fontName: String?
    var fontSize: Double?
    var fontColor: String?
    var isBold = false
    var isItalic = false
    var isUnderline = false
    var alignment: WordAlignment?
    var outlineLevel: Int?
    var isTitle = false
    var backgroundColor: String?
    var columnWidthPoints: Double?
    var rowHeightPoints: Double?
    var numberFormat: String?
}

private struct ODFStyleCatalog: Sendable {
    var fontFaces: [String: String] = [:]
    var stylesByKey: [String: ODFStyleDefinition] = [:]
    var stylesByName: [String: ODFStyleDefinition] = [:]
    var dataFormats: [String: String] = [:]
    var listLevelNumbered: [String: [Int: Bool]] = [:]

    mutating func absorb(documentRoot: XMLElement) {
        for child in documentRoot.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "font-face-decls" {
                for face in child.elementChildren where ODFXML.hasLocalName(face, "font-face") {
                    guard let name = ODFXML.attr(face, "style:name", local: "name") else { continue }
                    let fam = ODFXML.attr(face, "svg:font-family", local: "font-family") ?? name
                    let cleaned = fam.trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
                    if !cleaned.isEmpty { fontFaces[name] = cleaned }
                }
            } else if local == "styles" || local == "automatic-styles" {
                parseStyleContainer(in: child)
            }
        }
    }

    private mutating func parseStyleContainer(in container: XMLElement) {
        for node in container.elementChildren {
            let local = ODFXML.localName(of: node.name)
            switch local {
            case "style", "default-style":
                parseSingleStyle(node, isDefault: local == "default-style")
            case "list-style":
                parseListStyle(node)
            case "number-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") {
                    dataFormats[name] = inferNumericFormat(from: node, suffix: "")
                }
            case "percentage-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") {
                    dataFormats[name] = inferNumericFormat(from: node, suffix: "%")
                }
            case "currency-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") { dataFormats[name] = "$#,##0.00" }
            case "date-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") { dataFormats[name] = "yyyy-mm-dd" }
            case "time-style":
                if let name = ODFXML.attr(node, "style:name", local: "name") { dataFormats[name] = "hh:mm:ss" }
            default:
                break
            }
        }
    }

    private func inferNumericFormat(from node: XMLElement, suffix: String) -> String {
        for child in node.elementChildren where ODFXML.hasLocalName(child, "number") {
            let decimals = max(0, min(10, Int(ODFXML.attr(child, "number:decimal-places", local: "decimal-places") ?? "0") ?? 0))
            let grouped = ODFXML.attr(child, "number:grouping", local: "grouping") == "true"
            let frac = decimals > 0 ? "." + String(repeating: "0", count: decimals) : ""
            return (grouped ? "#,##0" : "0") + frac + suffix
        }
        return "0" + suffix
    }

    private mutating func parseSingleStyle(_ element: XMLElement, isDefault: Bool) {
        let family = ODFXML.attr(element, "style:family", local: "family") ?? ""
        let rawName = ODFXML.attr(element, "style:name", local: "name") ?? ""
        let name = isDefault ? "__default_\(family)" : rawName
        guard !name.isEmpty else { return }

        var def = ODFStyleDefinition(name: name, family: family)
        def.parentName = ODFXML.attr(element, "style:parent-style-name", local: "parent-style-name")
        def.dataStyleName = ODFXML.attr(element, "style:data-style-name", local: "data-style-name")
        if let lvl = Int(ODFXML.attr(element, "style:default-outline-level", local: "default-outline-level") ?? ""),
           lvl >= 1 {
            def.defaultOutlineLevel = min(6, lvl)
        }

        for prop in element.elementChildren {
            switch ODFXML.localName(of: prop.name) {
            case "text-properties":
                applyTextProps(prop, into: &def)
            case "paragraph-properties":
                applyParagraphProps(prop, into: &def)
            case "table-cell-properties":
                def.backgroundColor = ODFXML.normalizeHexColor(ODFXML.attr(prop, "fo:background-color", local: "background-color"))
            case "table-column-properties":
                def.columnWidthPoints = ODFXML.parseLengthPoints(ODFXML.attr(prop, "style:column-width", local: "column-width"))
            case "table-row-properties":
                def.rowHeightPoints = ODFXML.parseLengthPoints(ODFXML.attr(prop, "style:row-height", local: "row-height"))
            default:
                break
            }
        }
        stylesByKey["\(family)|\(name)"] = def
        stylesByName[name] = def
    }

    private func applyTextProps(_ prop: XMLElement, into def: inout ODFStyleDefinition) {
        if let weight = ODFXML.attr(prop, "fo:font-weight", local: "font-weight")?.lowercased() {
            if weight == "bold" || (Int(weight) ?? 0) >= 600 { def.isBold = true }
            if weight == "normal" { def.isBold = false }
        }
        if let slant = ODFXML.attr(prop, "fo:font-style", local: "font-style")?.lowercased() {
            if slant == "italic" || slant == "oblique" { def.isItalic = true }
            if slant == "normal" { def.isItalic = false }
        }
        if let uline = ODFXML.attr(prop, "style:text-underline-style", local: "text-underline-style") {
            def.isUnderline = uline.lowercased() != "none" && !uline.isEmpty
        }
        if let hex = ODFXML.normalizeHexColor(ODFXML.attr(prop, "fo:color", local: "color")) { def.fontColor = hex }
        if let sizePt = ODFXML.parseLengthPoints(ODFXML.attr(prop, "fo:font-size", local: "font-size")) { def.fontSize = sizePt }
        if let logical = ODFXML.attr(prop, "style:font-name", local: "font-name") {
            def.fontName = fontFaces[logical] ?? logical
        } else if let direct = ODFXML.attr(prop, "fo:font-family", local: "font-family") {
            let cleaned = direct.trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
            if !cleaned.isEmpty { def.fontName = cleaned }
        }
    }

    private func applyParagraphProps(_ prop: XMLElement, into def: inout ODFStyleDefinition) {
        switch ODFXML.attr(prop, "fo:text-align", local: "text-align")?.lowercased() {
        case "left", "start": def.alignment = .left
        case "center": def.alignment = .center
        case "right", "end": def.alignment = .right
        case "justify": def.alignment = .justify
        default: break
        }
    }

    private mutating func parseListStyle(_ node: XMLElement) {
        guard let listName = ODFXML.attr(node, "style:name", local: "name") else { return }
        var levels: [Int: Bool] = [:]
        for child in node.elementChildren {
            let local = ODFXML.localName(of: child.name)
            let lvl = max(1, Int(ODFXML.attr(child, "text:level", local: "level") ?? "1") ?? 1)
            if local == "list-level-style-number" { levels[lvl] = true }
            if local == "list-level-style-bullet" { levels[lvl] = false }
        }
        listLevelNumbered[listName] = levels
    }

    func resolve(styleName: String?, family: String) -> ODFResolvedStyle {
        var resolved = ODFResolvedStyle()
        guard let initial = styleName, !initial.isEmpty else { return resolved }
        var chain: [ODFStyleDefinition] = []
        var visited: Set<String> = []
        var cursorName: String? = initial

        while let active = cursorName, !visited.contains(active), chain.count < 16 {
            visited.insert(active)
            if let exact = stylesByKey["\(family)|\(active)"] ?? stylesByName[active] {
                chain.append(exact)
                cursorName = exact.parentName
            } else {
                applyBuiltInStyleName(active, into: &resolved)
                break
            }
        }
        for item in chain.reversed() {
            applyDefinition(item, into: &resolved)
        }
        return resolved
    }

    private func applyDefinition(_ item: ODFStyleDefinition, into resolved: inout ODFResolvedStyle) {
        applyBuiltInStyleName(item.name, into: &resolved)
        if let lvl = item.defaultOutlineLevel { resolved.outlineLevel = lvl }
        if let font = item.fontName { resolved.fontName = font }
        if let size = item.fontSize { resolved.fontSize = size }
        if let color = item.fontColor { resolved.fontColor = color }
        if let bold = item.isBold { resolved.isBold = bold }
        if let italic = item.isItalic { resolved.isItalic = italic }
        if let uline = item.isUnderline { resolved.isUnderline = uline }
        if let align = item.alignment { resolved.alignment = align }
        if let bgVal = item.backgroundColor { resolved.backgroundColor = bgVal }
        if let colW = item.columnWidthPoints { resolved.columnWidthPoints = colW }
        if let rowH = item.rowHeightPoints { resolved.rowHeightPoints = rowH }
        if let dataName = item.dataStyleName, let fmt = dataFormats[dataName] { resolved.numberFormat = fmt }
    }

    private func applyBuiltInStyleName(_ name: String, into resolved: inout ODFResolvedStyle) {
        let norm = name.replacingOccurrences(of: "_20_", with: " ").lowercased()
        if norm == "title" {
            resolved.isTitle = true
        } else if norm.hasPrefix("heading "),
                  let lvl = Int(norm.dropFirst("heading ".count).trimmingCharacters(in: .whitespaces)),
                  (1 ... 6).contains(lvl) {
            resolved.outlineLevel = lvl
        }
    }

    func isNumberedList(styleName: String?, level: Int) -> Bool {
        guard let name = styleName, let map = listLevelNumbered[name] else { return false }
        return map[level + 1] ?? map[1] ?? false
    }
}

// MARK: - .odt Reader

private struct ODTContentReader {
    let archive: ZIPArchive
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private struct ListContext {
        var styleName: String?
        var level: Int
    }

    private struct InlineScope {
        var format: WordRunFormat
        var link: String?
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> WordDocument {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let textRoot = ODFXML.firstChild(body, local: "text") else {
            throw .invalidArchive("Missing <office:text> body in .odt content.xml")
        }
        return WordDocument(blocks: try parseBlocks(in: textRoot, listStack: []), properties: pkg.properties)
    }

    private func parseBlocks(in container: XMLElement, listStack: [ListContext]) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        for child in container.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "h":
                blocks.append(.paragraph(try parseParagraph(child, isHeading: true, listCtx: listStack.last)))
            case "p":
                blocks.append(.paragraph(try parseParagraph(child, isHeading: false, listCtx: listStack.last)))
            case "list":
                try parseList(child, listStack: listStack, into: &blocks)
            case "table":
                blocks.append(.table(try parseTable(child)))
            case "section":
                blocks.append(contentsOf: try parseBlocks(in: child, listStack: listStack))
            case "soft-page-break":
                blocks.append(.paragraph(WordParagraph(content: [.pageBreak])))
            case "frame":
                if let img = try parseFrameImage(child) { blocks.append(.paragraph(WordParagraph(content: [img]))) }
            default:
                break
            }
        }
        return blocks
    }

    private func parseList(
        _ listElem: XMLElement,
        listStack: [ListContext],
        into blocks: inout [WordBlock]
    ) throws(OfficeError) {
        let styleName = ODFXML.attr(listElem, "text:style-name", local: "style-name") ?? listStack.last?.styleName
        var nextStack = listStack
        nextStack.append(ListContext(styleName: styleName, level: min(8, listStack.count)))
        for item in listElem.elementChildren {
            let local = ODFXML.localName(of: item.name)
            if local == "list-item" || local == "list-header" {
                blocks.append(contentsOf: try parseBlocks(in: item, listStack: nextStack))
            }
        }
    }

    private func parseParagraph(
        _ elem: XMLElement,
        isHeading: Bool,
        listCtx: ListContext?
    ) throws(OfficeError) -> WordParagraph {
        let resolved = catalog.resolve(
            styleName: ODFXML.attr(elem, "text:style-name", local: "style-name"),
            family: "paragraph"
        )
        let paraStyle: WordParagraphStyle
        if resolved.isTitle {
            paraStyle = .title
        } else if isHeading {
            let rawLvl = Int(ODFXML.attr(elem, "text:outline-level", local: "outline-level") ?? "1") ?? 1
            paraStyle = .heading(max(1, min(6, rawLvl)))
        } else if let lvl = resolved.outlineLevel, (1 ... 6).contains(lvl) {
            paraStyle = .heading(lvl)
        } else {
            paraStyle = .normal
        }

        let scope = InlineScope(
            format: WordRunFormat(
                bold: resolved.isBold,
                italic: resolved.isItalic,
                underline: resolved.isUnderline,
                fontName: resolved.fontName,
                fontSize: resolved.fontSize,
                color: resolved.fontColor
            ),
            link: nil
        )
        var inlines: [WordInline] = []
        try collectInlines(from: elem, scope: scope, into: &inlines)

        let listItem: WordListItem?
        if let ctx = listCtx, !isHeading {
            let numbered = catalog.isNumberedList(styleName: ctx.styleName, level: ctx.level)
            listItem = WordListItem(kind: numbered ? .numbered : .bullet, level: ctx.level)
        } else {
            listItem = nil
        }
        return WordParagraph(content: inlines, style: paraStyle, alignment: resolved.alignment, list: listItem)
    }

    private func collectInlines(
        from element: XMLElement,
        scope: InlineScope,
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        for node in element.children {
            if case .text(let str) = node {
                if !str.isEmpty { inlines.append(.text(WordRun(str, format: scope.format, link: scope.link))) }
            } else if case .element(let child) = node {
                try collectChildInline(child, scope: scope, into: &inlines)
            }
        }
    }

    private func collectChildInline(
        _ child: XMLElement,
        scope: InlineScope,
        into inlines: inout [WordInline]
    ) throws(OfficeError) {
        switch ODFXML.localName(of: child.name) {
        case "span":
            let spanRes = catalog.resolve(
                styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                family: "text"
            )
            let merged = WordRunFormat(
                bold: spanRes.isBold || scope.format.bold,
                italic: spanRes.isItalic || scope.format.italic,
                underline: spanRes.isUnderline || scope.format.underline,
                fontName: spanRes.fontName ?? scope.format.fontName,
                fontSize: spanRes.fontSize ?? scope.format.fontSize,
                color: spanRes.fontColor ?? scope.format.color
            )
            try collectInlines(from: child, scope: InlineScope(format: merged, link: scope.link), into: &inlines)
        case "s":
            let count = max(1, min(4096, Int(ODFXML.attr(child, "text:c", local: "c") ?? "1") ?? 1))
            let spaces = String(repeating: " ", count: count)
            inlines.append(.text(WordRun(spaces, format: scope.format, link: scope.link)))
        case "tab":
            inlines.append(.tab)
        case "line-break":
            inlines.append(.lineBreak)
        case "soft-page-break":
            inlines.append(.pageBreak)
        case "a":
            let href = ODFXML.attr(child, "xlink:href", local: "href") ?? scope.link
            try collectInlines(from: child, scope: InlineScope(format: scope.format, link: href), into: &inlines)
        case "frame":
            if let img = try parseFrameImage(child) {
                inlines.append(img)
            } else if let txbx = ODFXML.firstChild(child, local: "text-box") {
                try collectInlines(from: txbx, scope: scope, into: &inlines)
            }
        default:
            try collectInlines(from: child, scope: scope, into: &inlines)
        }
    }

    private func parseFrameImage(_ frame: XMLElement) throws(OfficeError) -> WordInline? {
        guard let imgNode = ODFXML.firstChild(frame, local: "image"),
              let href = ODFXML.attr(imgNode, "xlink:href", local: "href"), !href.isEmpty,
              let imgData = try ODFArchiveHelper.extractEntry(href, from: archive, limits: limits),
              !imgData.isEmpty else {
            return nil
        }
        let widthPt = ODFXML.parseLengthPoints(ODFXML.attr(frame, "svg:width", local: "width")) ?? 180.0
        let heightPt = ODFXML.parseLengthPoints(ODFXML.attr(frame, "svg:height", local: "height")) ?? 120.0
        return .image(WordImage(asset: ImageAsset(data: imgData), width: max(1, widthPt), height: max(1, heightPt)))
    }

    private func parseTable(_ tableElem: XMLElement) throws(OfficeError) -> WordTable {
        var rows: [WordTableRow] = []
        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-header-rows" {
                for hRow in child.elementChildren where ODFXML.hasLocalName(hRow, "table-row") {
                    rows.append(try parseTableRow(hRow, isHeader: true))
                }
            } else if local == "table-row" {
                rows.append(try parseTableRow(child, isHeader: false))
            }
        }
        return WordTable(rows: rows)
    }

    private func parseTableRow(_ rowElem: XMLElement, isHeader: Bool) throws(OfficeError) -> WordTableRow {
        var cells: [WordTableCell] = []
        for child in rowElem.elementChildren where ODFXML.hasLocalName(child, "table-cell") {
            let span = max(1, Int(ODFXML.attr(child, "table:number-columns-spanned", local: "number-columns-spanned") ?? "1") ?? 1)
            let rep = max(1, min(64, Int(ODFXML.attr(child, "table:number-columns-repeated", local: "number-columns-repeated") ?? "1") ?? 1))
            let parsed = try parseBlocks(in: child, listStack: [])
            let cell = WordTableCell(blocks: parsed.isEmpty ? [.paragraph(WordParagraph(content: []))] : parsed, columnSpan: span)
            for _ in 0 ..< rep { cells.append(cell) }
        }
        return WordTableRow(cells: cells, isHeader: isHeader)
    }
}

// MARK: - .ods Reader

private struct ODSContentReader {
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private struct TableScanState {
        var rowCursor = 1
        var populatedCells = 0
        var maxCells: Int
    }

    private struct RowCellEntry {
        var colOffset: Int
        var repeatCount: Int
        var cell: Cell
        var colSpan: Int
        var rowSpan: Int
    }

    private struct DecodedCell {
        var cell: Cell
        var hasVisualStyle: Bool
        var colSpan: Int
        var rowSpan: Int
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> Workbook {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let sheetRoot = ODFXML.firstChild(body, local: "spreadsheet") else {
            throw .invalidArchive("Missing <office:spreadsheet> body in .ods content.xml")
        }
        var uses1904 = false
        var definedNames: [String: String] = [:]
        var sheets: [Worksheet] = []

        for child in sheetRoot.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "calculation-settings":
                if let nullDate = ODFXML.firstChild(child, local: "null-date"),
                   (ODFXML.attr(nullDate, "table:date-value", local: "date-value") ?? "").hasPrefix("1904") {
                    uses1904 = true
                }
            case "named-expressions":
                parseNamedExpressions(child, into: &definedNames)
            case "table":
                sheets.append(try parseSheet(child, index: sheets.count + 1))
            default:
                break
            }
        }
        return Workbook(
            sheets: sheets,
            uses1904DateSystem: uses1904,
            definedNames: definedNames,
            properties: pkg.properties
        )
    }

    private func parseNamedExpressions(_ container: XMLElement, into map: inout [String: String]) {
        for child in container.elementChildren {
            guard let name = ODFXML.attr(child, "table:name", local: "name"), !name.isEmpty else { continue }
            let local = ODFXML.localName(of: child.name)
            if local == "named-range",
               let addr = ODFXML.attr(child, "table:cell-range-address", local: "cell-range-address") {
                map[name] = OpenFormulaConverter.toExcelFormula("[\(addr)]")
            } else if local == "named-expression",
                      let expr = ODFXML.attr(child, "table:expression", local: "expression") {
                map[name] = OpenFormulaConverter.toExcelFormula(expr)
            }
        }
    }

    private func parseSheet(_ tableElem: XMLElement, index: Int) throws(OfficeError) -> Worksheet {
        let rawName = ODFXML.attr(tableElem, "table:name", local: "name") ?? "Sheet\(index)"
        var sheet = Worksheet(name: rawName.isEmpty ? "Sheet\(index)" : rawName)
        var colCursor = 1
        var scan = TableScanState(maxCells: max(100_000, limits.maxXMLNodeCount * 2))

        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-column" {
                parseColumn(child, colCursor: &colCursor, sheet: &sheet)
            } else if local == "table-header-rows" || local == "table-rows" {
                for subRow in child.elementChildren where ODFXML.hasLocalName(subRow, "table-row") {
                    try parseRow(subRow, scan: &scan, sheet: &sheet)
                }
            } else if local == "table-row" {
                try parseRow(child, scan: &scan, sheet: &sheet)
            }
        }
        return sheet
    }

    private func parseColumn(_ colElem: XMLElement, colCursor: inout Int, sheet: inout Worksheet) {
        let rep = max(1, min(16_384, Int(ODFXML.attr(colElem, "table:number-columns-repeated", local: "number-columns-repeated") ?? "1") ?? 1))
        let resolved = catalog.resolve(styleName: ODFXML.attr(colElem, "table:style-name", local: "style-name"), family: "table-column")
        let vis = ODFXML.attr(colElem, "table:visibility", local: "visibility")
        if vis == "collapse" || vis == "filter" {
            for off in 0 ..< min(rep, 256) where colCursor + off <= 16_384 { sheet.columnWidths[colCursor + off] = 0 }
        } else if let widthPt = resolved.columnWidthPoints, widthPt > 0, rep <= 256 {
            let chars = (widthPt / 7.0 * 100.0).rounded() / 100.0
            for off in 0 ..< rep where colCursor + off <= 16_384 { sheet.columnWidths[colCursor + off] = chars }
        }
        colCursor = min(16_385, colCursor + rep)
    }

    private func parseRow(_ rowElem: XMLElement, scan: inout TableScanState, sheet: inout Worksheet) throws(OfficeError) {
        guard scan.rowCursor <= 1_048_576 else { return }
        let rowRepeat = max(1, Int(ODFXML.attr(rowElem, "table:number-rows-repeated", local: "number-rows-repeated") ?? "1") ?? 1)
        let rowRes = catalog.resolve(styleName: ODFXML.attr(rowElem, "table:style-name", local: "style-name"), family: "table-row")
        let rowHidden = ODFXML.attr(rowElem, "table:visibility", local: "visibility") == "collapse"
        let items = extractRowEntries(in: rowElem)

        if items.isEmpty {
            if (rowHidden || rowRes.rowHeightPoints != nil) && rowRepeat <= 64 {
                let heightVal = rowHidden ? 0.0 : (rowRes.rowHeightPoints ?? 15.0)
                for off in 0 ..< rowRepeat where scan.rowCursor + off <= 1_048_576 {
                    sheet.rowHeights[scan.rowCursor + off] = heightVal
                }
            }
            scan.rowCursor = min(1_048_577, scan.rowCursor + rowRepeat)
            return
        }

        let cappedRepeat = min(rowRepeat, min(4096, 1_048_576 - scan.rowCursor + 1))
        for rOff in 0 ..< cappedRepeat {
            let targetRow = scan.rowCursor + rOff
            if rowHidden {
                sheet.rowHeights[targetRow] = 0
            } else if let heightPt = rowRes.rowHeightPoints, heightPt > 0 {
                sheet.rowHeights[targetRow] = heightPt
            }
            try populateRowItems(items, targetRow: targetRow, isFirstRepeat: rOff == 0, scan: &scan, sheet: &sheet)
        }
        scan.rowCursor = min(1_048_577, scan.rowCursor + rowRepeat)
    }

    private func populateRowItems(
        _ items: [RowCellEntry],
        targetRow: Int,
        isFirstRepeat: Bool,
        scan: inout TableScanState,
        sheet: inout Worksheet
    ) throws(OfficeError) {
        for item in items {
            for cOff in 0 ..< item.repeatCount {
                let targetCol = item.colOffset + cOff
                guard targetCol <= 16_384 else { break }
                scan.populatedCells += 1
                guard scan.populatedCells <= scan.maxCells else {
                    throw .securityLimitExceeded("ODS cell count exceeds configured security limit")
                }
                sheet[targetRow, targetCol] = item.cell
                let hasSpan = item.colSpan > 1 || item.rowSpan > 1
                if isFirstRepeat, cOff == 0, hasSpan {
                    if let range = try? CellRange(
                        start: CellAddress(row: targetRow, column: targetCol),
                        end: CellAddress(
                            row: min(1_048_576, targetRow + item.rowSpan - 1),
                            column: min(16_384, targetCol + item.colSpan - 1)
                        )
                    ) {
                        sheet.mergedRanges.append(range)
                    }
                }
            }
        }
    }

    private func extractRowEntries(in rowElem: XMLElement) -> [RowCellEntry] {
        var colCursor = 1
        var items: [RowCellEntry] = []
        let children = rowElem.elementChildren

        for (idx, child) in children.enumerated() {
            let local = ODFXML.localName(of: child.name)
            guard local == "table-cell" || local == "covered-table-cell" else { continue }
            let rep = max(1, Int(ODFXML.attr(child, "table:number-columns-repeated", local: "number-columns-repeated") ?? "1") ?? 1)
            if local == "covered-table-cell" {
                colCursor += rep
                continue
            }
            let decoded = decodeCell(child)
            let isTrailing = idx == children.count - 1
            if isBlank(decoded.cell) && decoded.colSpan <= 1 && decoded.rowSpan <= 1 {
                if decoded.hasVisualStyle && !isTrailing && rep <= 256 {
                    items.append(RowCellEntry(colOffset: colCursor, repeatCount: rep, cell: decoded.cell, colSpan: 1, rowSpan: 1))
                }
                colCursor += rep
                continue
            }
            let maxRep = isTrailing ? min(rep, 256) : min(rep, 16_384 - colCursor + 1)
            if maxRep >= 1, colCursor <= 16_384 {
                items.append(RowCellEntry(
                    colOffset: colCursor,
                    repeatCount: maxRep,
                    cell: decoded.cell,
                    colSpan: decoded.colSpan,
                    rowSpan: decoded.rowSpan
                ))
            }
            colCursor += rep
        }
        return items
    }

    private func isBlank(_ cell: Cell) -> Bool {
        if case .blank = cell.value, cell.formula == nil, cell.hyperlink == nil { return true }
        return false
    }

    private func decodeCell(_ elem: XMLElement) -> DecodedCell {
        let res = catalog.resolve(styleName: ODFXML.attr(elem, "table:style-name", local: "style-name"), family: "table-cell")
        let colSpan = max(1, Int(ODFXML.attr(elem, "table:number-columns-spanned", local: "number-columns-spanned") ?? "1") ?? 1)
        let rowSpan = max(1, Int(ODFXML.attr(elem, "table:number-rows-spanned", local: "number-rows-spanned") ?? "1") ?? 1)

        var formula: String?
        if let rawF = ODFXML.attr(elem, "table:formula", local: "formula") {
            let conv = OpenFormulaConverter.toExcelFormula(rawF)
            if !conv.isEmpty { formula = conv }
        }

        var link: String?
        let lines = elem.elementChildren.filter { ODFXML.hasLocalName($0, "p") }.map {
            ODFXML.extractPlainParagraphText($0, firstLink: &link)
        }
        let display = lines.joined(separator: "\n")
        let valType = ODFXML.attr(elem, "office:value-type", local: "value-type")?.lowercased() ?? ""
        let value = decodeCellValue(elem: elem, valueType: valType, displayText: display, hasFormula: formula != nil)

        let hasStyle = res.fontName != nil || res.fontSize != nil || res.fontColor != nil
            || res.backgroundColor != nil || res.isBold || res.isItalic || res.numberFormat != nil

        let cell: Cell
        if hasStyle {
            let style = CellStyle(
                fontName: res.fontName,
                fontSize: res.fontSize,
                fontColor: res.fontColor,
                backgroundColor: res.backgroundColor,
                isBold: res.isBold,
                isItalic: res.isItalic,
                numberFormat: res.numberFormat
            )
            cell = Cell(value, style: style, formula: formula, hyperlink: link)
        } else {
            cell = Cell(value, formula: formula, hyperlink: link)
        }
        return DecodedCell(cell: cell, hasVisualStyle: hasStyle, colSpan: colSpan, rowSpan: rowSpan)
    }

    private func decodeCellValue(elem: XMLElement, valueType: String, displayText: String, hasFormula: Bool) -> CellValue {
        if hasFormula && isErrorLiteral(displayText) { return .error(displayText) }
        switch valueType {
        case "float", "percentage", "currency":
            if let numStr = ODFXML.attr(elem, "office:value", local: "value"),
               let num = Double(numStr), num.isFinite {
                return .number(num)
            }
            return displayText.isEmpty ? .blank : .text(displayText)
        case "boolean":
            if let boolStr = ODFXML.attr(elem, "office:boolean-value", local: "boolean-value") {
                return .boolean(boolStr.lowercased() == "true")
            }
            return .boolean(displayText.lowercased() == "true")
        case "date":
            let str = ODFXML.attr(elem, "office:date-value", local: "date-value") ?? displayText
            return str.isEmpty ? .blank : .text(str)
        case "time":
            let str = ODFXML.attr(elem, "office:time-value", local: "time-value") ?? displayText
            return str.isEmpty ? .blank : .text(str)
        case "string":
            let str = ODFXML.attr(elem, "office:string-value", local: "string-value") ?? displayText
            return isErrorLiteral(str) ? .error(str) : .text(str)
        default:
            if displayText.isEmpty { return .blank }
            return isErrorLiteral(displayText) ? .error(displayText) : .text(displayText)
        }
    }

    private func isErrorLiteral(_ text: String) -> Bool {
        switch text {
        case "#NULL!", "#DIV/0!", "#VALUE!", "#REF!", "#NAME?", "#NUM!", "#N/A", "#SPILL!", "#CALC!":
            return true
        default:
            return false
        }
    }
}

// MARK: - .odp Reader

private struct ODPContentReader {
    let archive: ZIPArchive
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private struct SlideAccumulator {
        var title: String?
        var subtitle: String?
        var elements: [SlideElement] = []
        var notes: TextBody?
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> Presentation {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let presRoot = ODFXML.firstChild(body, local: "presentation") else {
            throw .invalidArchive("Missing <office:presentation> body in .odp content.xml")
        }
        var slides: [Slide] = []
        for page in presRoot.elementChildren where ODFXML.hasLocalName(page, "page") {
            slides.append(try parseSlide(page))
        }
        return Presentation(properties: pkg.properties, slides: slides)
    }

    private func parseSlide(_ pageElem: XMLElement) throws(OfficeError) -> Slide {
        var acc = SlideAccumulator()
        for child in pageElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "notes" {
                acc.notes = parseNotesContainer(child)
            } else if local == "frame" {
                try parseFrame(child, acc: &acc)
            }
        }
        return Slide(
            layout: .titleAndContent,
            title: acc.title,
            subtitle: acc.subtitle,
            elements: acc.elements,
            notes: acc.notes.map { SpeakerNotes($0) }
        )
    }

    private func parseFrame(_ frameElem: XMLElement, acc: inout SlideAccumulator) throws(OfficeError) {
        let presClass = ODFXML.attr(frameElem, "presentation:class", local: "class")?.lowercased() ?? ""
        let xPt = ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:x", local: "x")) ?? 48.0
        let yPt = ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:y", local: "y")) ?? 96.0
        let wPt = max(1, ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:width", local: "width")) ?? 600.0)
        let hPt = max(1, ODFXML.parseLengthPoints(ODFXML.attr(frameElem, "svg:height", local: "height")) ?? 120.0)
        let frame = SlideFrame.pt(x: xPt, y: yPt, width: wPt, height: hPt)

        if presClass == "notes", let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            acc.notes = parseTextBody(txbx)
            return
        }
        if let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            let plain = extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines)
            if presClass == "title" && acc.title == nil {
                acc.title = plain
            } else if presClass == "subtitle" && acc.subtitle == nil {
                acc.subtitle = plain
            } else if !plain.isEmpty {
                acc.elements.append(.textBox(TextBox(parseTextBody(txbx), frame: frame)))
            }
            return
        }
        if let imgNode = ODFXML.firstChild(frameElem, local: "image"),
           let href = ODFXML.attr(imgNode, "xlink:href", local: "href"),
           let imgData = try ODFArchiveHelper.extractEntry(href, from: archive, limits: limits),
           !imgData.isEmpty {
            acc.elements.append(.picture(Picture(ImageAsset(data: imgData), frame: frame)))
            return
        }
        if let tblNode = ODFXML.firstChild(frameElem, local: "table") {
            let grid = parseTableGrid(tblNode)
            if !grid.isEmpty {
                let tbl = SlideTable(
                    headers: grid.count > 1 ? grid[0] : [],
                    rows: grid.count > 1 ? Array(grid.dropFirst()) : grid,
                    totalWidth: frame.size.width
                )
                acc.elements.append(.table(TableElement(tbl, frame: frame)))
            }
        }
    }

    private func parseNotesContainer(_ notesElem: XMLElement) -> TextBody? {
        var paras: [TextParagraph] = []
        for frame in notesElem.elementChildren where ODFXML.hasLocalName(frame, "frame") {
            let cls = ODFXML.attr(frame, "presentation:class", local: "class")?.lowercased() ?? ""
            guard cls == "notes" || cls.isEmpty,
                  let txbx = ODFXML.firstChild(frame, local: "text-box"),
                  !extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            paras.append(contentsOf: parseParagraphs(txbx))
        }
        return paras.isEmpty ? nil : TextBody(paragraphs: paras)
    }

    private func parseTextBody(_ container: XMLElement) -> TextBody {
        let paras = parseParagraphs(container)
        return paras.isEmpty ? TextBody(paragraphs: [TextParagraph(runs: [TextRun("", style: TextStyle())])]) : TextBody(paragraphs: paras)
    }

    private func parseParagraphs(_ container: XMLElement) -> [TextParagraph] {
        var paragraphs: [TextParagraph] = []
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "p" || local == "h" {
                let pRes = catalog.resolve(styleName: ODFXML.attr(child, "text:style-name", local: "style-name"), family: "paragraph")
                var runs: [TextRun] = []
                collectRuns(from: child, base: pRes, into: &runs)
                if runs.isEmpty {
                    runs.append(TextRun("", style: TextStyle(fontSize: pRes.fontSize, isBold: pRes.isBold, isItalic: pRes.isItalic)))
                }
                paragraphs.append(TextParagraph(runs: runs))
            } else if local == "list" {
                for item in child.elementChildren where ODFXML.hasLocalName(item, "list-item") {
                    paragraphs.append(contentsOf: parseParagraphs(item))
                }
            }
        }
        return paragraphs
    }

    private func collectRuns(from elem: XMLElement, base: ODFResolvedStyle, into runs: inout [TextRun]) {
        let style = TextStyle(fontSize: base.fontSize, isBold: base.isBold, isItalic: base.isItalic)
        for node in elem.children {
            if case .text(let str) = node {
                if !str.isEmpty { runs.append(TextRun(str, style: style)) }
            } else if case .element(let child) = node {
                switch ODFXML.localName(of: child.name) {
                case "span":
                    var merged = catalog.resolve(styleName: ODFXML.attr(child, "text:style-name", local: "style-name"), family: "text")
                    merged.fontSize = merged.fontSize ?? base.fontSize
                    merged.isBold = merged.isBold || base.isBold
                    merged.isItalic = merged.isItalic || base.isItalic
                    collectRuns(from: child, base: merged, into: &runs)
                case "s":
                    let count = max(1, min(256, Int(ODFXML.attr(child, "text:c", local: "c") ?? "1") ?? 1))
                    runs.append(TextRun(String(repeating: " ", count: count), style: style))
                case "tab":
                    runs.append(TextRun("\t", style: style))
                case "line-break":
                    runs.append(TextRun("\n", style: style))
                default:
                    collectRuns(from: child, base: base, into: &runs)
                }
            }
        }
    }

    private func extractContainerPlainText(_ container: XMLElement) -> String {
        var lines: [String] = []
        var dummyLink: String?
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "p" || local == "h" {
                lines.append(ODFXML.extractPlainParagraphText(child, firstLink: &dummyLink))
            } else if local == "list" {
                for item in child.elementChildren where ODFXML.hasLocalName(item, "list-item") {
                    lines.append(extractContainerPlainText(item))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func parseTableGrid(_ tableElem: XMLElement) -> [[String]] {
        var grid: [[String]] = []
        var dummyLink: String?
        for rowElem in tableElem.elementChildren where ODFXML.hasLocalName(rowElem, "table-row") {
            var rowVals: [String] = []
            for cellElem in rowElem.elementChildren where ODFXML.hasLocalName(cellElem, "table-cell") {
                let cellLines = cellElem.elementChildren.filter { ODFXML.hasLocalName($0, "p") }.map {
                    ODFXML.extractPlainParagraphText($0, firstLink: &dummyLink)
                }
                rowVals.append(cellLines.joined(separator: "\n"))
            }
            if !rowVals.isEmpty { grid.append(rowVals) }
        }
        return grid
    }
}

// MARK: - Shared ODF Writer Style Registry & Package Builder

private struct ODFMediaEntry: Sendable {
    var path: String
    var mediaType: String
    var data: Data
}

private struct ODFArchivePart: Sendable {
    var path: String
    var data: Data
    var compress: Bool
}

private struct ODFFrameRect: Sendable {
    var xPt: Double
    var yPt: Double
    var widthPt: Double
    var heightPt: Double
}

private struct ODFTextFormatSpec: Sendable {
    var bold: Bool = false
    var italic: Bool = false
    var underline: Bool = false
    var fontSize: Double?
    var fontName: String?
    var color: String?
}

private struct ODFPageDimensions: Sendable {
    var widthPt: Double
    var heightPt: Double
}

private struct ODFWriterRegistry {
    var autoStyles: [XMLElement] = []
    var styleKeys: [String: String] = [:]
    var fontNames: Set<String> = ["Liberation Sans", "Liberation Serif"]
    var mediaEntries: [ODFMediaEntry] = []

    mutating func registerImage(_ data: Data) -> String {
        let info = ODFArchiveHelper.detectImageMediaInfo(data)
        let idx = mediaEntries.count + 1
        let path = "Pictures/image\(idx).\(info.ext)"
        mediaEntries.append(ODFMediaEntry(path: path, mediaType: info.mime, data: data))
        return path
    }

    mutating func internParagraphStyle(
        parent: String,
        alignment: WordAlignment?,
        pageBreakBefore: Bool
    ) -> String {
        var alignVal: String?
        if let align = alignment {
            switch align {
            case .left: alignVal = "start"
            case .center: alignVal = "center"
            case .right: alignVal = "end"
            case .justify: alignVal = "justify"
            }
        }
        let key = "P|\(parent)|\(alignVal ?? "")|\(pageBreakBefore)"
        if let existing = styleKeys[key] { return existing }

        let name = "P\(styleKeys.count + 1)"
        styleKeys[key] = name
        var props: [String: String] = [:]
        if let alignStr = alignVal { props["fo:text-align"] = alignStr }
        if pageBreakBefore { props["fo:break-before"] = "page" }
        autoStyles.append(XMLElement(
            "style:style",
            ["style:name": name, "style:family": "paragraph", "style:parent-style-name": parent],
            elements: [XMLElement("style:paragraph-properties", props, elements: [])]
        ))
        return name
    }

    mutating func internTextStyle(_ spec: ODFTextFormatSpec) -> String? {
        let hex = ODFXML.normalizeHexColor(spec.color)
        if let fName = spec.fontName, !fName.isEmpty { fontNames.insert(fName) }
        if !spec.bold, !spec.italic, !spec.underline, spec.fontSize == nil, spec.fontName == nil, hex == nil {
            return nil
        }
        let sizeTok = spec.fontSize.map(ODFXML.formatPoints) ?? ""
        let key = "T|\(spec.bold)|\(spec.italic)|\(spec.underline)|\(sizeTok)|\(spec.fontName ?? "")|\(hex ?? "")"
        if let existing = styleKeys[key] { return existing }

        let name = "T\(styleKeys.count + 1)"
        styleKeys[key] = name
        var props: [String: String] = [:]
        if spec.bold { props["fo:font-weight"] = "bold" }
        if spec.italic { props["fo:font-style"] = "italic" }
        if spec.underline {
            props["style:text-underline-style"] = "solid"
            props["style:text-underline-width"] = "auto"
        }
        if let sizePt = spec.fontSize, sizePt > 0 {
            let formatted = ODFXML.formatPoints(sizePt)
            props["fo:font-size"] = formatted
            props["style:font-size-asian"] = formatted
        }
        if let fName = spec.fontName, !fName.isEmpty {
            props["style:font-name"] = fName
            props["fo:font-family"] = fName
        }
        if let hexVal = hex { props["fo:color"] = "#\(hexVal)" }

        autoStyles.append(XMLElement(
            "style:style",
            ["style:name": name, "style:family": "text"],
            elements: [XMLElement("style:text-properties", props, elements: [])]
        ))
        return name
    }

    mutating func internCellStyle(_ style: CellStyle) -> String? {
        let fgHex = ODFXML.normalizeHexColor(style.fontColor)
        let bgHex = ODFXML.normalizeHexColor(style.backgroundColor)
        if let fName = style.fontName, !fName.isEmpty { fontNames.insert(fName) }
        if style.fontName == nil, style.fontSize == nil, fgHex == nil,
           bgHex == nil, !style.isBold, !style.isItalic, style.numberFormat == nil {
            return nil
        }
        let szTok = style.fontSize.map(ODFXML.formatPoints) ?? ""
        let key = "CE|\(style.fontName ?? "")|\(szTok)|\(fgHex ?? "")|\(bgHex ?? "")|\(style.isBold)|\(style.isItalic)|\(style.numberFormat ?? "")"
        if let existing = styleKeys[key] { return existing }

        var dataStyleName: String?
        if let fmt = style.numberFormat, !fmt.isEmpty { dataStyleName = internDataFormat(fmt) }

        let name = "ce\(styleKeys.count + 1)"
        styleKeys[key] = name
        var attrs: [String: String] = ["style:name": name, "style:family": "table-cell"]
        if let dsName = dataStyleName { attrs["style:data-style-name"] = dsName }

        var children: [XMLElement] = []
        if let bgVal = bgHex {
            children.append(XMLElement("style:table-cell-properties", ["fo:background-color": "#\(bgVal)"], elements: []))
        }
        var tProps: [String: String] = [:]
        if style.isBold { tProps["fo:font-weight"] = "bold" }
        if style.isItalic { tProps["fo:font-style"] = "italic" }
        if let sizePt = style.fontSize, sizePt > 0 { tProps["fo:font-size"] = ODFXML.formatPoints(sizePt) }
        if let fName = style.fontName, !fName.isEmpty {
            tProps["style:font-name"] = fName
            tProps["fo:font-family"] = fName
        }
        if let fgVal = fgHex { tProps["fo:color"] = "#\(fgVal)" }
        if !tProps.isEmpty { children.append(XMLElement("style:text-properties", tProps, elements: [])) }

        autoStyles.append(XMLElement("style:style", attrs, elements: children))
        return name
    }

    private mutating func internDataFormat(_ formatCode: String) -> String {
        let key = "NF|\(formatCode)"
        if let existing = styleKeys[key] { return existing }
        let name = "N\(styleKeys.count + 1)"
        styleKeys[key] = name
        let lower = formatCode.lowercased()
        let dec = lower.contains(".00") ? "2" : (lower.contains(".0") ? "1" : "0")

        if lower.contains("%") {
            autoStyles.append(XMLElement("number:percentage-style", ["style:name": name], elements: [
                XMLElement("number:number", ["number:decimal-places": dec, "number:min-integer-digits": "1"], elements: []),
                XMLElement.text("number:text", [:], "%")
            ]))
        } else if lower.contains("y") && (lower.contains("m") || lower.contains("d")) {
            autoStyles.append(XMLElement("number:date-style", ["style:name": name], elements: [
                XMLElement("number:year", ["number:style": "long"], elements: []),
                XMLElement.text("number:text", [:], "-"),
                XMLElement("number:month", ["number:style": "long"], elements: []),
                XMLElement.text("number:text", [:], "-"),
                XMLElement("number:day", ["number:style": "long"], elements: [])
            ]))
        } else {
            let grp = lower.contains(",") ? "true" : "false"
            autoStyles.append(XMLElement("number:number-style", ["style:name": name], elements: [
                XMLElement("number:number", ["number:decimal-places": dec, "number:min-integer-digits": "1", "number:grouping": grp], elements: [])
            ]))
        }
        return name
    }

    mutating func internColumnStyle(widthPt: Double) -> String {
        let formatted = ODFXML.formatPoints(widthPt)
        let key = "CO|\(formatted)"
        if let existing = styleKeys[key] { return existing }
        let name = "co\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            "style:style",
            ["style:name": name, "style:family": "table-column"],
            elements: [XMLElement("style:table-column-properties", ["style:column-width": formatted], elements: [])]
        ))
        return name
    }

    mutating func internRowStyle(heightPt: Double) -> String {
        let formatted = ODFXML.formatPoints(heightPt)
        let key = "RO|\(formatted)"
        if let existing = styleKeys[key] { return existing }
        let name = "ro\(styleKeys.count + 1)"
        styleKeys[key] = name
        autoStyles.append(XMLElement(
            "style:style",
            ["style:name": name, "style:family": "table-row"],
            elements: [XMLElement("style:table-row-properties", ["style:row-height": formatted, "style:use-optimal-row-height": "false"], elements: [])]
        ))
        return name
    }

    func makeFontFaceDecls() -> XMLElement {
        let faces = fontNames.sorted().map {
            XMLElement("style:font-face", ["style:name": $0, "svg:font-family": $0], elements: [])
        }
        return XMLElement("office:font-face-decls", [:], elements: faces)
    }

    func finalizePackage(
        format: OpenDocumentCodec.ODFFormat,
        properties: DocumentProperties,
        pageDims: ODFPageDimensions,
        bodyChild: XMLElement
    ) throws(OfficeError) -> Data {
        let contentDoc = XMLDocument(root: XMLElement(
            "office:document-content",
            ODFNamespaces.contentRootAttributes(),
            elements: [
                makeFontFaceDecls(),
                XMLElement("office:automatic-styles", [:], elements: autoStyles),
                XMLElement("office:body", [:], elements: [bodyChild])
            ]
        ))
        var parts: [ODFArchivePart] = [
            ODFArchivePart(path: "META-INF/manifest.xml", data: try XMLWriter.serialize(buildManifest(format: format)), compress: true),
            ODFArchivePart(path: "meta.xml", data: try XMLWriter.serialize(buildMeta(properties)), compress: true),
            ODFArchivePart(path: "styles.xml", data: try XMLWriter.serialize(buildStyles(format: format, pageDims: pageDims)), compress: true),
            ODFArchivePart(path: "content.xml", data: try XMLWriter.serialize(contentDoc), compress: true)
        ]
        for media in mediaEntries {
            parts.append(ODFArchivePart(path: media.path, data: media.data, compress: false))
        }
        return try ODFZIPPacker.pack(mimeType: format.mimeType, parts: parts)
    }

    private func buildMeta(_ props: DocumentProperties) -> XMLDocument {
        var nodes: [XMLElement] = [XMLElement.text("meta:generator", [:], "SwiftOffice/1.0")]
        if let title = props.title, !title.isEmpty { nodes.append(XMLElement.text("dc:title", [:], title)) }
        if let subject = props.subject, !subject.isEmpty { nodes.append(XMLElement.text("dc:subject", [:], subject)) }
        if let desc = props.description, !desc.isEmpty { nodes.append(XMLElement.text("dc:description", [:], desc)) }
        if let author = props.author, !author.isEmpty { nodes.append(XMLElement.text("meta:initial-creator", [:], author)) }
        if let editor = props.lastModifiedBy ?? props.author, !editor.isEmpty {
            nodes.append(XMLElement.text("dc:creator", [:], editor))
        }
        for rawToken in props.keywords {
            let clean = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { nodes.append(XMLElement.text("meta:keyword", [:], clean)) }
        }
        return XMLDocument(root: XMLElement(
            "office:document-meta",
            ODFNamespaces.metaRootAttributes(),
            elements: [XMLElement("office:meta", [:], elements: nodes)]
        ))
    }

    private func buildStyles(format: OpenDocumentCodec.ODFFormat, pageDims: ODFPageDimensions) -> XMLDocument {
        var named: [XMLElement] = [
            XMLElement("style:style", ["style:name": "Standard", "style:family": "paragraph"], elements: []),
            XMLElement("style:style", ["style:name": "Title", "style:family": "paragraph", "style:parent-style-name": "Standard"], elements: [
                XMLElement("style:text-properties", ["fo:font-size": "24pt", "fo:font-weight": "bold"], elements: [])
            ])
        ]
        let sizes = [20, 16, 14, 12, 11, 10]
        for lvl in 1 ... 6 {
            named.append(XMLElement(
                "style:style",
                [
                    "style:name": "Heading_20_\(lvl)", "style:display-name": "Heading \(lvl)",
                    "style:family": "paragraph", "style:parent-style-name": "Standard",
                    "style:default-outline-level": "\(lvl)"
                ],
                elements: [XMLElement("style:text-properties", ["fo:font-size": "\(sizes[lvl - 1])pt", "fo:font-weight": "bold"], elements: [])]
            ))
        }
        let margin = format == .odp ? "0pt" : "54pt"
        let pageLayout = XMLElement("style:page-layout", ["style:name": "PM1"], elements: [
            XMLElement("style:page-layout-properties", [
                "fo:page-width": ODFXML.formatPoints(pageDims.widthPt),
                "fo:page-height": ODFXML.formatPoints(pageDims.heightPt),
                "style:print-orientation": pageDims.widthPt > pageDims.heightPt ? "landscape" : "portrait",
                "fo:margin-top": margin, "fo:margin-bottom": margin,
                "fo:margin-left": margin, "fo:margin-right": margin
            ], elements: [])
        ])
        return XMLDocument(root: XMLElement("office:document-styles", ODFNamespaces.stylesRootAttributes(), elements: [
            XMLElement("office:styles", [:], elements: named),
            XMLElement("office:automatic-styles", [:], elements: [pageLayout]),
            XMLElement("office:master-styles", [:], elements: [
                XMLElement("style:master-page", ["style:name": "Standard", "style:page-layout-name": "PM1"], elements: [])
            ])
        ]))
    }

    private func buildManifest(format: OpenDocumentCodec.ODFFormat) -> XMLDocument {
        let rootAttrs = [
            "manifest:full-path": "/",
            "manifest:version": "1.2",
            "manifest:media-type": format.mimeType
        ]
        var entries: [XMLElement] = [
            XMLElement("manifest:file-entry", rootAttrs, elements: []),
            XMLElement("manifest:file-entry", ["manifest:full-path": "meta.xml", "manifest:media-type": "text/xml"], elements: []),
            XMLElement("manifest:file-entry", ["manifest:full-path": "styles.xml", "manifest:media-type": "text/xml"], elements: []),
            XMLElement("manifest:file-entry", ["manifest:full-path": "content.xml", "manifest:media-type": "text/xml"], elements: [])
        ]
        for media in mediaEntries {
            entries.append(XMLElement("manifest:file-entry", ["manifest:full-path": media.path, "manifest:media-type": media.mediaType], elements: []))
        }
        return XMLDocument(root: XMLElement(
            "manifest:manifest",
            ["xmlns:manifest": ODFNamespaces.manifest, "manifest:version": "1.2"],
            elements: entries
        ))
    }
}

// MARK: - .odt, .ods, and .odp Writers

private struct ODTContentWriter {
    private struct ListEntry {
        var item: WordListItem
        var paragraph: WordParagraph
    }

    func write(_ document: WordDocument) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry()
        var allBlocks: [WordBlock] = []
        if !document.sections.isEmpty {
            for (secIdx, section) in document.sections.enumerated() {
                if secIdx > 0 { allBlocks.append(.paragraph(WordParagraph(content: [.pageBreak]))) }
                allBlocks.append(contentsOf: section.blocks)
            }
        } else {
            allBlocks = document.blocks
        }

        let bodyNodes = serializeBlocks(allBlocks, registry: &registry)
        registry.autoStyles.append(makeListStyle(name: "L_bullet", numbered: false))
        registry.autoStyles.append(makeListStyle(name: "L_num", numbered: true))

        return try registry.finalizePackage(
            format: .odt,
            properties: document.properties,
            pageDims: ODFPageDimensions(widthPt: 612, heightPt: 792),
            bodyChild: XMLElement("office:text", [:], elements: bodyNodes)
        )
    }

    private func serializeBlocks(_ blocks: [WordBlock], registry: inout ODFWriterRegistry) -> [XMLElement] {
        var out: [XMLElement] = []
        var pendingList: [ListEntry] = []

        for block in blocks {
            if case .paragraph(let para) = block {
                if let listInfo = para.list {
                    pendingList.append(ListEntry(item: listInfo, paragraph: para))
                } else {
                    if !pendingList.isEmpty {
                        out.append(contentsOf: buildLists(pendingList, registry: &registry))
                        pendingList.removeAll()
                    }
                    out.append(serializeParagraph(para, registry: &registry))
                }
            } else if case .table(let table) = block {
                if !pendingList.isEmpty {
                    out.append(contentsOf: buildLists(pendingList, registry: &registry))
                    pendingList.removeAll()
                }
                out.append(serializeTable(table, registry: &registry))
            }
        }
        if !pendingList.isEmpty { out.append(contentsOf: buildLists(pendingList, registry: &registry)) }
        return out
    }

    private func buildLists(_ entries: [ListEntry], registry: inout ODFWriterRegistry) -> [XMLElement] {
        var result: [XMLElement] = []
        var idx = 0
        while idx < entries.count {
            let rootKind = entries[idx].item.kind
            var items: [XMLElement] = []
            while idx < entries.count, entries[idx].item.kind == rootKind {
                var node = serializeParagraph(entries[idx].paragraph, registry: &registry)
                for _ in 0 ..< max(0, min(8, entries[idx].item.level)) {
                    node = XMLElement("text:list", [:], elements: [XMLElement("text:list-item", [:], elements: [node])])
                }
                items.append(XMLElement("text:list-item", [:], elements: [node]))
                idx += 1
            }
            let styleName = rootKind == .numbered ? "L_num" : "L_bullet"
            result.append(XMLElement("text:list", ["text:style-name": styleName], elements: items))
        }
        return result
    }

    private func serializeParagraph(_ para: WordParagraph, registry: inout ODFWriterRegistry) -> XMLElement {
        var tag = "text:p"
        var parent = "Standard"
        var attrs: [String: String] = [:]

        if case .title = para.style {
            parent = "Title"
        } else if case .heading(let level) = para.style {
            let clamped = max(1, min(6, level))
            tag = "text:h"
            attrs["text:outline-level"] = "\(clamped)"
            parent = "Heading_20_\(clamped)"
        }

        let hasBreak = para.content.contains {
            if case .pageBreak = $0 { return true }
            return false
        }
        if para.alignment != nil || hasBreak {
            attrs["text:style-name"] = registry.internParagraphStyle(
                parent: parent,
                alignment: para.alignment,
                pageBreakBefore: hasBreak && para.content.count == 1
            )
        } else if parent != "Standard" {
            attrs["text:style-name"] = parent
        }

        var children: [XMLElement] = []
        for inline in para.content {
            appendInline(inline, singleElementParagraph: para.content.count == 1, registry: &registry, into: &children)
        }
        return XMLElement(tag, attrs, elements: children)
    }

    private func appendInline(
        _ inline: WordInline,
        singleElementParagraph: Bool,
        registry: inout ODFWriterRegistry,
        into children: inout [XMLElement]
    ) {
        if case .text(let run) = inline, !run.text.isEmpty {
            let fmt = run.format
            let styleName = registry.internTextStyle(ODFTextFormatSpec(
                bold: fmt.bold, italic: fmt.italic, underline: fmt.underline,
                fontSize: fmt.fontSize, fontName: fmt.fontName, color: fmt.color
            ))
            let segs = ODFXML.encodeTextSegments(run.text, spanStyleName: styleName)
            if let href = run.link, !href.isEmpty {
                children.append(XMLElement("text:a", ["xlink:type": "simple", "xlink:href": href], elements: segs))
            } else {
                children.append(contentsOf: segs)
            }
        } else if case .lineBreak = inline {
            children.append(XMLElement("text:line-break", [:], elements: []))
        } else if case .tab = inline {
            children.append(XMLElement("text:tab", [:], elements: []))
        } else if case .pageBreak = inline, !singleElementParagraph {
            children.append(XMLElement("text:soft-page-break", [:], elements: []))
        } else if case .image(let wordImg) = inline,
                  let imgData = ODFReflection.extractImageData(from: wordImg), !imgData.isEmpty {
            let mediaPath = registry.registerImage(imgData)
            children.append(XMLElement("draw:frame", [
                "text:anchor-type": "as-char",
                "svg:width": ODFXML.formatPoints(wordImg.width),
                "svg:height": ODFXML.formatPoints(wordImg.height)
            ], elements: [
                XMLElement("draw:image", [
                    "xlink:href": mediaPath, "xlink:type": "simple",
                    "xlink:show": "embed", "xlink:actuate": "onLoad"
                ], elements: [])
            ]))
        }
    }

    private func serializeTable(_ table: WordTable, registry: inout ODFWriterRegistry) -> XMLElement {
        let maxCols = table.rows.reduce(1) { cur, row in
            max(cur, row.cells.reduce(0) { $0 + max(1, $1.columnSpan) })
        }
        var children: [XMLElement] = [
            XMLElement("table:table-column", maxCols > 1 ? ["table:number-columns-repeated": "\(maxCols)"] : [:], elements: [])
        ]
        var headerRows: [XMLElement] = []
        var bodyRows: [XMLElement] = []

        for row in table.rows {
            var cellNodes: [XMLElement] = []
            for cell in row.cells {
                let span = max(1, cell.columnSpan)
                let attrs = span > 1 ? ["table:number-columns-spanned": "\(span)"] : [:]
                var blocks = serializeBlocks(cell.blocks, registry: &registry)
                if blocks.isEmpty { blocks.append(XMLElement("text:p", [:], elements: [])) }
                cellNodes.append(XMLElement("table:table-cell", attrs, elements: blocks))
                for _ in 1 ..< span { cellNodes.append(XMLElement("table:covered-table-cell", [:], elements: [])) }
            }
            let rowElem = XMLElement("table:table-row", [:], elements: cellNodes)
            if row.isHeader && bodyRows.isEmpty { headerRows.append(rowElem) } else { bodyRows.append(rowElem) }
        }
        if !headerRows.isEmpty { children.append(XMLElement("table:table-header-rows", [:], elements: headerRows)) }
        children.append(contentsOf: bodyRows)
        return XMLElement("table:table", [:], elements: children)
    }

    private func makeListStyle(name: String, numbered: Bool) -> XMLElement {
        let tag = numbered ? "text:list-level-style-number" : "text:list-level-style-bullet"
        let levels = (1 ... 9).map { lvl -> XMLElement in
            var attrs: [String: String] = ["text:level": "\(lvl)"]
            if numbered {
                attrs["style:num-suffix"] = "."
                attrs["style:num-format"] = "1"
            } else {
                attrs["text:bullet-char"] = "\u{2022}"
            }
            return XMLElement(tag, attrs, elements: [
                XMLElement("style:list-level-properties", ["text:space-before": "\(lvl * 18)pt", "text:min-label-width": "16pt"], elements: [])
            ])
        }
        return XMLElement("text:list-style", ["style:name": name], elements: levels)
    }
}

private struct ODSContentWriter {
    private struct GridCoord: Hashable {
        var row: Int
        var col: Int
    }

    private struct MergeSpan {
        var colSpan: Int
        var rowSpan: Int
    }

    private struct SheetMergeLayout {
        var maxCol: Int
        var origins: [GridCoord: MergeSpan]
        var covered: Set<GridCoord>
    }

    private static func optionalCell(_ cell: Cell?) -> Cell? { cell }

    func write(_ workbook: Workbook) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry()
        var children: [XMLElement] = []

        if workbook.uses1904DateSystem {
            children.append(XMLElement("table:calculation-settings", [:], elements: [
                XMLElement("table:null-date", ["table:date-value": "1904-01-01"], elements: [])
            ]))
        }
        for sheet in workbook.sheets {
            children.append(serializeSheet(sheet, registry: &registry))
        }
        if !workbook.definedNames.isEmpty {
            let named = workbook.definedNames.keys.sorted().compactMap { key -> XMLElement? in
                guard let expr = workbook.definedNames[key], !expr.isEmpty else { return nil }
                return XMLElement("table:named-expression", [
                    "table:name": key, "table:expression": OpenFormulaConverter.toOpenFormula(expr)
                ], elements: [])
            }
            if !named.isEmpty { children.append(XMLElement("table:named-expressions", [:], elements: named)) }
        }

        return try registry.finalizePackage(
            format: .ods,
            properties: workbook.properties,
            pageDims: ODFPageDimensions(widthPt: 595, heightPt: 842),
            bodyChild: XMLElement("office:spreadsheet", [:], elements: children)
        )
    }

    private func serializeSheet(_ sheet: Worksheet, registry: inout ODFWriterRegistry) -> XMLElement {
        var maxRow = sheet.usedRange?.end.row ?? 0
        var maxCol = sheet.usedRange?.end.column ?? 0
        for merge in sheet.mergedRanges {
            maxRow = max(maxRow, merge.end.row)
            maxCol = max(maxCol, merge.end.column)
        }
        for rKey in sheet.rowHeights.keys { maxRow = max(maxRow, rKey) }
        for cKey in sheet.columnWidths.keys { maxCol = max(maxCol, cKey) }

        var origins: [GridCoord: MergeSpan] = [:]
        var covered: Set<GridCoord> = []
        for range in sheet.mergedRanges {
            let rSpan = max(1, range.end.row - range.start.row + 1)
            let cSpan = max(1, range.end.column - range.start.column + 1)
            guard rSpan > 1 || cSpan > 1 else { continue }
            let origin = GridCoord(row: range.start.row, col: range.start.column)
            origins[origin] = MergeSpan(colSpan: cSpan, rowSpan: rSpan)
            for row in range.start.row ... range.end.row {
                for col in range.start.column ... range.end.column where row != origin.row || col != origin.col {
                    covered.insert(GridCoord(row: row, col: col))
                }
            }
        }

        var nodes = buildColumnNodes(sheet: sheet, maxCol: max(1, maxCol), registry: &registry)
        if maxRow >= 1 && maxCol >= 1 {
            let layout = SheetMergeLayout(maxCol: maxCol, origins: origins, covered: covered)
            for row in 1 ... maxRow {
                nodes.append(serializeRow(row: row, sheet: sheet, layout: layout, registry: &registry))
            }
        } else {
            nodes.append(XMLElement("table:table-row", [:], elements: [XMLElement("table:table-cell", [:], elements: [])]))
        }
        return XMLElement("table:table", ["table:name": sheet.name], elements: nodes)
    }

    private func buildColumnNodes(sheet: Worksheet, maxCol: Int, registry: inout ODFWriterRegistry) -> [XMLElement] {
        (1 ... maxCol).map { col in
            var attrs: [String: String] = [:]
            if let chars = sheet.columnWidths[col] {
                if chars <= 0 {
                    attrs["table:visibility"] = "collapse"
                } else {
                    attrs["table:style-name"] = registry.internColumnStyle(widthPt: chars * 7.0)
                }
            }
            return XMLElement("table:table-column", attrs, elements: [])
        }
    }

    private func serializeRow(
        row: Int,
        sheet: Worksheet,
        layout: SheetMergeLayout,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var rowAttrs: [String: String] = [:]
        if let height = sheet.rowHeights[row] {
            if height <= 0 {
                rowAttrs["table:visibility"] = "collapse"
            } else {
                rowAttrs["table:style-name"] = registry.internRowStyle(heightPt: height)
            }
        }
        var cells: [XMLElement] = []
        for col in 1 ... layout.maxCol {
            let coord = GridCoord(row: row, col: col)
            if layout.covered.contains(coord) {
                cells.append(XMLElement("table:covered-table-cell", [:], elements: []))
            } else {
                let cell = Self.optionalCell(sheet[row, col]) ?? Cell(.blank)
                cells.append(serializeCell(cell, span: layout.origins[coord], registry: &registry))
            }
        }
        return XMLElement("table:table-row", rowAttrs, elements: cells)
    }

    private func serializeCell(_ cell: Cell, span: MergeSpan?, registry: inout ODFWriterRegistry) -> XMLElement {
        var attrs: [String: String] = [:]
        if let spanInfo = span {
            if spanInfo.colSpan > 1 { attrs["table:number-columns-spanned"] = "\(spanInfo.colSpan)" }
            if spanInfo.rowSpan > 1 { attrs["table:number-rows-spanned"] = "\(spanInfo.rowSpan)" }
        }
        if let formula = cell.formula, !formula.isEmpty {
            attrs["table:formula"] = OpenFormulaConverter.toOpenFormula(formula)
        }
        if let styleName = registry.internCellStyle(cell.style) {
            attrs["table:style-name"] = styleName
        }

        let displayStr = applyCellValueAttributes(cell.value, into: &attrs)
        var children: [XMLElement] = []
        if let text = displayStr {
            children = buildCellParagraphs(text: text, hyperlink: cell.hyperlink)
        } else if let href = cell.hyperlink, !href.isEmpty {
            children = buildCellParagraphs(text: href, hyperlink: href)
        }
        return XMLElement("table:table-cell", attrs, elements: children)
    }

    private func applyCellValueAttributes(_ value: CellValue, into attrs: inout [String: String]) -> String? {
        if case .blank = value { return nil }
        if case .number(let num) = value {
            attrs["office:value-type"] = "float"
            let clean = (num.isFinite && num == num.rounded() && abs(num) < 1e15) ? String(Int64(num)) : String(num)
            attrs["office:value"] = clean
            return clean
        }
        if case .boolean(let flag) = value {
            attrs["office:value-type"] = "boolean"
            attrs["office:boolean-value"] = flag ? "true" : "false"
            return flag ? "TRUE" : "FALSE"
        }
        if case .error(let err) = value {
            attrs["office:value-type"] = "string"
            return err
        }
        if case .text(let str) = value {
            attrs["office:value-type"] = "string"
            return str
        }
        if let fallback = value.stringValue {
            attrs["office:value-type"] = "string"
            return fallback
        }
        return nil
    }

    private func buildCellParagraphs(text: String, hyperlink: String?) -> [XMLElement] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let segs = ODFXML.encodeTextSegments(String(line), spanStyleName: nil)
            if let href = hyperlink, !href.isEmpty {
                let inner = segs.isEmpty ? [XMLElement.text("text:span", [:], href)] : segs
                return XMLElement("text:p", [:], elements: [
                    XMLElement("text:a", ["xlink:type": "simple", "xlink:href": href], elements: inner)
                ])
            }
            return XMLElement("text:p", [:], elements: segs)
        }
    }
}

private struct ODPContentWriter {
    func write(_ presentation: Presentation) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry()
        let dims = ODFReflection.extractSlideSizePoints(presentation.slideSize)
        let pages = presentation.slides.enumerated().map { idx, slide in
            serializeSlide(slide, pageIndex: idx + 1, dims: dims, registry: &registry)
        }
        return try registry.finalizePackage(
            format: .odp,
            properties: presentation.properties,
            pageDims: dims,
            bodyChild: XMLElement("office:presentation", [:], elements: pages)
        )
    }

    private func serializeSlide(
        _ slide: Slide,
        pageIndex: Int,
        dims: ODFPageDimensions,
        registry: inout ODFWriterRegistry
    ) -> XMLElement {
        var nodes: [XMLElement] = []
        let contentW = max(120.0, dims.widthPt - 96.0)

        if let title = slide.title, !title.isEmpty {
            let tStyle = registry.internTextStyle(ODFTextFormatSpec(bold: true, fontSize: 28))
            nodes.append(makeTextFrame(
                presClass: "title",
                rect: ODFFrameRect(xPt: 48, yPt: 32, widthPt: contentW, heightPt: 68),
                paragraphs: [XMLElement("text:p", [:], elements: ODFXML.encodeTextSegments(title, spanStyleName: tStyle))]
            ))
        }
        if let subtitle = slide.subtitle, !subtitle.isEmpty {
            let sStyle = registry.internTextStyle(ODFTextFormatSpec(fontSize: 20))
            nodes.append(makeTextFrame(
                presClass: "subtitle",
                rect: ODFFrameRect(xPt: 48, yPt: 108, widthPt: contentW, heightPt: 48),
                paragraphs: [XMLElement("text:p", [:], elements: ODFXML.encodeTextSegments(subtitle, spanStyleName: sStyle))]
            ))
        }
        for (idx, elem) in slide.elements.enumerated() {
            if let node = serializeElement(elem, fallbackY: 164.0 + Double(idx) * 90.0, registry: &registry) {
                nodes.append(node)
            }
        }
        if let notes = slide.notes {
            let noteParas = serializeTextBody(notes.body, registry: &registry)
            if !noteParas.isEmpty {
                nodes.append(XMLElement("presentation:notes", [:], elements: [
                    makeTextFrame(
                        presClass: "notes",
                        rect: ODFFrameRect(xPt: 48, yPt: 360, widthPt: 500, heightPt: 200),
                        paragraphs: noteParas
                    )
                ]))
            }
        }
        return XMLElement("draw:page", ["draw:name": "page\(pageIndex)", "draw:master-page-name": "Standard"], elements: nodes)
    }

    private func makeTextFrame(presClass: String?, rect: ODFFrameRect, paragraphs: [XMLElement]) -> XMLElement {
        var attrs = rectAttributes(rect)
        if let cls = presClass { attrs["presentation:class"] = cls }
        return XMLElement("draw:frame", attrs, elements: [XMLElement("draw:text-box", [:], elements: paragraphs)])
    }

    private func serializeElement(
        _ element: SlideElement,
        fallbackY: Double,
        registry: inout ODFWriterRegistry
    ) -> XMLElement? {
        if case .textBox(let box) = element,
           let body = ODFReflection.extractChild(ofType: TextBody.self, from: box) {
            let rect = ODFReflection.extractFramePoints(from: box, fallbackY: fallbackY)
            return makeTextFrame(presClass: nil, rect: rect, paragraphs: serializeTextBody(body, registry: &registry))
        }
        if case .picture(let pic) = element,
           let imgData = ODFReflection.extractImageData(from: pic), !imgData.isEmpty {
            let rect = ODFReflection.extractFramePoints(from: pic, fallbackY: fallbackY)
            let path = registry.registerImage(imgData)
            return XMLElement("draw:frame", rectAttributes(rect), elements: [
                XMLElement("draw:image", [
                    "xlink:href": path, "xlink:type": "simple",
                    "xlink:show": "embed", "xlink:actuate": "onLoad"
                ], elements: [])
            ])
        }
        if case .table(let tblElem) = element {
            let rows = ODFReflection.extractSlideTableGrid(from: tblElem)
            guard !rows.isEmpty else { return nil }
            let rect = ODFReflection.extractFramePoints(from: tblElem, fallbackY: fallbackY)
            let cols = rows.map(\.count).max() ?? 1
            var tblChildren: [XMLElement] = [
                XMLElement("table:table-column", cols > 1 ? ["table:number-columns-repeated": "\(cols)"] : [:], elements: [])
            ]
            for row in rows {
                let cells = row.map { str in
                    XMLElement("table:table-cell", [:], elements: [
                        XMLElement("text:p", [:], elements: ODFXML.encodeTextSegments(str, spanStyleName: nil))
                    ])
                }
                tblChildren.append(XMLElement("table:table-row", [:], elements: cells))
            }
            return XMLElement("draw:frame", rectAttributes(rect), elements: [
                XMLElement("table:table", [:], elements: tblChildren)
            ])
        }
        return nil
    }

    private func rectAttributes(_ rect: ODFFrameRect) -> [String: String] {
        [
            "svg:x": ODFXML.formatPoints(rect.xPt),
            "svg:y": ODFXML.formatPoints(rect.yPt),
            "svg:width": ODFXML.formatPoints(max(1, rect.widthPt)),
            "svg:height": ODFXML.formatPoints(max(1, rect.heightPt))
        ]
    }

    private func serializeTextBody(_ body: TextBody, registry: inout ODFWriterRegistry) -> [XMLElement] {
        let paragraphs = ODFReflection.extractChild(ofType: [TextParagraph].self, from: body) ?? []
        return paragraphs.map { para in
            let runs = ODFReflection.extractChild(ofType: [TextRun].self, from: para) ?? []
            var nodes: [XMLElement] = []
            for run in runs {
                let text = ODFReflection.extractChild(ofType: String.self, from: run) ?? ""
                guard !text.isEmpty else { continue }
                let style = ODFReflection.extractChild(ofType: TextStyle.self, from: run)
                let styleName = registry.internTextStyle(ODFTextFormatSpec(
                    bold: style?.isBold ?? false,
                    italic: style?.isItalic ?? false,
                    fontSize: style?.fontSize
                ))
                nodes.append(contentsOf: ODFXML.encodeTextSegments(text, spanStyleName: styleName))
            }
            return XMLElement("text:p", [:], elements: nodes)
        }
    }
}

// MARK: - Reflection Extractors for Cross-Module Presentation & Media Types

private enum ODFReflection {
    static func extractChild<T>(ofType _: T.Type, from subject: Any) -> T? {
        if let direct = subject as? T { return direct }
        for child in Mirror(reflecting: subject).children {
            if let matched = child.value as? T { return matched }
        }
        return nil
    }

    static func extractImageData(from wrapper: Any) -> Data? {
        if let asset = extractChild(ofType: ImageAsset.self, from: wrapper),
           let direct = extractChild(ofType: Data.self, from: asset) {
            return direct
        }
        return extractChild(ofType: Data.self, from: wrapper)
    }

    static func extractSlideSizePoints(_ slideSize: SlideSize) -> ODFPageDimensions {
        var dims: [String: Double] = [:]
        for child in Mirror(reflecting: slideSize).children {
            if let key = child.label, let val = numericDouble(child.value) { dims[key] = val }
        }
        var width = dims["width"] ?? dims["widthPt"] ?? 960.0
        var height = dims["height"] ?? dims["heightPt"] ?? 540.0
        if width > 20_000 || height > 20_000 {
            width /= 12_700.0
            height /= 12_700.0
        }
        return ODFPageDimensions(widthPt: max(72, width), heightPt: max(72, height))
    }

    static func extractFramePoints(from elementWrapper: Any, fallbackY: Double) -> ODFFrameRect {
        guard let frame = extractChild(ofType: SlideFrame.self, from: elementWrapper) else {
            return ODFFrameRect(xPt: 64.0, yPt: fallbackY, widthPt: 832.0, heightPt: 96.0)
        }
        var coords: [String: Double] = [:]
        for child in Mirror(reflecting: frame).children {
            if let key = child.label, let val = numericDouble(child.value) { coords[key] = val }
        }
        var xVal = coords["x"] ?? 64.0
        var yVal = coords["y"] ?? fallbackY
        var wVal = coords["width"] ?? 832.0
        var hVal = coords["height"] ?? 96.0
        if wVal > 20_000 || hVal > 20_000 || abs(xVal) > 50_000 || abs(yVal) > 50_000 {
            xVal /= 12_700.0
            yVal /= 12_700.0
            wVal /= 12_700.0
            hVal /= 12_700.0
        }
        return ODFFrameRect(
            xPt: xVal,
            yPt: yVal,
            widthPt: wVal > 0 ? wVal : 832.0,
            heightPt: hVal > 0 ? hVal : 96.0
        )
    }

    static func extractSlideTableGrid(from tableElement: TableElement) -> [[String]] {
        guard let slideTable = extractChild(ofType: SlideTable.self, from: tableElement) else { return [] }
        if let direct = extractChild(ofType: [[String]].self, from: slideTable) { return direct }
        for child in Mirror(reflecting: slideTable).children where child.label == "rows" {
            let grid = Mirror(reflecting: child.value).children.map { extractRowStrings(from: $0.value) }
            if !grid.isEmpty { return grid }
        }
        return []
    }

    private static func extractRowStrings(from rowValue: Any) -> [String] {
        if let strRow = rowValue as? [String] { return strRow }
        for child in Mirror(reflecting: rowValue).children where child.label == "cells" {
            return Mirror(reflecting: child.value).children.map { extractCellString(from: $0.value) }
        }
        return []
    }

    private static func extractCellString(from cellValue: Any) -> String {
        if let str = cellValue as? String { return str }
        if let body = extractChild(ofType: TextBody.self, from: cellValue) {
            let paras = extractChild(ofType: [TextParagraph].self, from: body) ?? []
            return paras.map { para in
                let runs = extractChild(ofType: [TextRun].self, from: para) ?? []
                return runs.compactMap { extractChild(ofType: String.self, from: $0) }.joined()
            }.joined(separator: "\n")
        }
        return extractChild(ofType: String.self, from: cellValue) ?? ""
    }

    private static func numericDouble(_ anyValue: Any) -> Double? {
        if let dbl = anyValue as? Double { return dbl }
        if let intVal = anyValue as? Int { return Double(intVal) }
        if let int64Val = anyValue as? Int64 { return Double(int64Val) }
        if let flt = anyValue as? Float { return Double(flt) }
        return nil
    }
}

// MARK: - OASIS ODF 1.2 Part 3 §3.3 Spec-Compliant ZIP Packer

private enum ODFZIPPacker {
    private struct PreparedSlice {
        var pathBytes: [UInt8]
        var flags: UInt16
        var method: UInt16
        var crc32: UInt32
        var uncompressedSize: UInt32
        var payload: Data.SubSequence
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { index -> UInt32 in
        var crc = UInt32(index)
        for _ in 0 ..< 8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1) }
        return crc
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xFF)]
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func pack(mimeType: String, parts: [ODFArchivePart]) throws(OfficeError) -> Data {
        let mimePayload = Data(mimeType.utf8)
        var fullParts = [ODFArchivePart(path: "mimetype", data: mimePayload, compress: false)]
        fullParts.append(contentsOf: parts)

        let candidate = try ZIPArchive(
            entries: fullParts.map { ZIPEntry(path: $0.path, data: $0.data, compress: $0.compress) }
        ).serialize()
        if satisfiesODFMimetypeHeader(candidate, mimeLength: mimePayload.count) {
            return candidate
        }

        let compressedSub = try ZIPArchive(
            entries: parts.map { ZIPEntry(path: $0.path, data: $0.data, compress: $0.compress) }
        ).serialize()
        var slices = [
            PreparedSlice(
                pathBytes: Array("mimetype".utf8),
                flags: 0,
                method: 0,
                crc32: computeCRC32(mimePayload),
                uncompressedSize: UInt32(mimePayload.count),
                payload: mimePayload[mimePayload.startIndex ..< mimePayload.endIndex]
            )
        ]
        slices.append(contentsOf: try extractSlices(from: compressedSub))
        return try serializeCleanArchive(slices: slices)
    }

    private static func satisfiesODFMimetypeHeader(_ zip: Data, mimeLength: Int) -> Bool {
        guard zip.count >= 38 + mimeLength else { return false }
        let base = zip.startIndex
        guard readU32(zip, at: base) == 0x0403_4B50,
              (readU16(zip, at: base + 6) & 0x0008) == 0,
              readU16(zip, at: base + 8) == 0,
              Int(readU32(zip, at: base + 18)) == mimeLength,
              Int(readU32(zip, at: base + 22)) == mimeLength,
              Int(readU16(zip, at: base + 26)) == 8,
              Int(readU16(zip, at: base + 28)) == 0 else {
            return false
        }
        return Array(zip[(base + 30) ..< (base + 38)]) == Array("mimetype".utf8)
    }

    private static func extractSlices(from archiveData: Data) throws(OfficeError) -> [PreparedSlice] {
        let base = archiveData.startIndex
        let foundEOCD = try findEOCDOffset(in: archiveData)
        let entryCount = Int(readU16(archiveData, at: base + foundEOCD + 10))
        var cursor = Int(readU32(archiveData, at: base + foundEOCD + 16))
        var results: [PreparedSlice] = []
        results.reserveCapacity(entryCount)

        for _ in 0 ..< entryCount {
            guard cursor + 46 <= foundEOCD, readU32(archiveData, at: base + cursor) == 0x0201_4B50 else {
                throw .invalidArchive("Corrupted Central Directory in intermediate ODF ZIP")
            }
            let slice = try readOnePreparedSlice(archiveData, cdCursor: cursor, eocd: foundEOCD, nextCursor: &cursor)
            results.append(slice)
        }
        return results
    }

    private static func findEOCDOffset(in archiveData: Data) throws(OfficeError) -> Int {
        guard archiveData.count >= 22 else {
            throw .invalidArchive("Invalid intermediate ZIP container during ODF serialization")
        }
        let base = archiveData.startIndex
        let minOffset = max(0, archiveData.count - 65_557)
        for pos in stride(from: archiveData.count - 22, through: minOffset, by: -1)
        where readU32(archiveData, at: base + pos) == 0x0605_4B50 {
            let commentLen = Int(readU16(archiveData, at: base + pos + 20))
            if pos + 22 + commentLen == archiveData.count { return pos }
        }
        throw .invalidArchive("Missing EOCD in intermediate ODF ZIP container")
    }

    private static func readOnePreparedSlice(
        _ archiveData: Data,
        cdCursor: Int,
        eocd: Int,
        nextCursor: inout Int
    ) throws(OfficeError) -> PreparedSlice {
        let base = archiveData.startIndex
        let method = readU16(archiveData, at: base + cdCursor + 10)
        let crc = readU32(archiveData, at: base + cdCursor + 16)
        let compSize = Int(readU32(archiveData, at: base + cdCursor + 20))
        let uncompSize = readU32(archiveData, at: base + cdCursor + 24)
        let nameLen = Int(readU16(archiveData, at: base + cdCursor + 28))
        let extraLen = Int(readU16(archiveData, at: base + cdCursor + 30))
        let commentLen = Int(readU16(archiveData, at: base + cdCursor + 32))
        let localOffset = Int(readU32(archiveData, at: base + cdCursor + 42))

        guard cdCursor + 46 + nameLen + extraLen + commentLen <= eocd, localOffset + 30 <= eocd else {
            throw .invalidArchive("Truncated entry header in intermediate ODF ZIP")
        }
        let pathBytes = Array(archiveData[(base + cdCursor + 46) ..< (base + cdCursor + 46 + nameLen)])
        let localNameLen = Int(readU16(archiveData, at: base + localOffset + 26))
        let localExtraLen = Int(readU16(archiveData, at: base + localOffset + 28))
        let dataStart = localOffset + 30 + localNameLen + localExtraLen
        guard dataStart >= 0, compSize >= 0, dataStart + compSize <= eocd else {
            throw .invalidArchive("Truncated compressed payload in intermediate ODF ZIP")
        }
        nextCursor = cdCursor + 46 + nameLen + extraLen + commentLen
        return PreparedSlice(
            pathBytes: pathBytes,
            flags: pathBytes.contains(where: { $0 >= 0x80 }) ? 0x0800 : 0x0000,
            method: method,
            crc32: crc,
            uncompressedSize: uncompSize,
            payload: archiveData[(base + dataStart) ..< (base + dataStart + compSize)]
        )
    }

    private static func serializeCleanArchive(slices: [PreparedSlice]) throws(OfficeError) -> Data {
        guard slices.count <= Int(UInt16.max) else {
            throw .securityLimitExceeded("ODF archive entry count exceeds 16-bit ZIP limit")
        }
        var buffer: [UInt8] = []
        var localOffsets: [UInt32] = []
        localOffsets.reserveCapacity(slices.count)

        for item in slices {
            guard buffer.count <= Int(UInt32.max) - 1024 else {
                throw .securityLimitExceeded("ODF archive exceeds 4 GiB standard ZIP boundary")
            }
            localOffsets.append(UInt32(buffer.count))
            writeLocalHeader(for: item, into: &buffer)
        }
        let cdOffset = UInt32(buffer.count)
        for (idx, item) in slices.enumerated() {
            writeCentralHeader(for: item, localOffset: localOffsets[idx], into: &buffer)
        }
        let cdSize = UInt32(buffer.count) - cdOffset
        appendU32(&buffer, 0x0605_4B50)
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU16(&buffer, UInt16(slices.count))
        appendU16(&buffer, UInt16(slices.count))
        appendU32(&buffer, cdSize)
        appendU32(&buffer, cdOffset)
        appendU16(&buffer, 0)
        return Data(buffer)
    }

    private static func writeLocalHeader(for item: PreparedSlice, into buffer: inout [UInt8]) {
        appendU32(&buffer, 0x0403_4B50)
        appendU16(&buffer, 20)
        appendU16(&buffer, item.flags)
        appendU16(&buffer, item.method)
        appendU16(&buffer, 0x0000)
        appendU16(&buffer, 0x0021)
        appendU32(&buffer, item.crc32)
        appendU32(&buffer, UInt32(item.payload.count))
        appendU32(&buffer, item.uncompressedSize)
        appendU16(&buffer, UInt16(item.pathBytes.count))
        appendU16(&buffer, 0)
        buffer.append(contentsOf: item.pathBytes)
        buffer.append(contentsOf: item.payload)
    }

    private static func writeCentralHeader(for item: PreparedSlice, localOffset: UInt32, into buffer: inout [UInt8]) {
        appendU32(&buffer, 0x0201_4B50)
        appendU16(&buffer, 20)
        appendU16(&buffer, 20)
        appendU16(&buffer, item.flags)
        appendU16(&buffer, item.method)
        appendU16(&buffer, 0x0000)
        appendU16(&buffer, 0x0021)
        appendU32(&buffer, item.crc32)
        appendU32(&buffer, UInt32(item.payload.count))
        appendU32(&buffer, item.uncompressedSize)
        appendU16(&buffer, UInt16(item.pathBytes.count))
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU16(&buffer, 0)
        appendU32(&buffer, 0)
        appendU32(&buffer, localOffset)
        buffer.append(contentsOf: item.pathBytes)
    }

    private static func readU16(_ data: Data, at pos: Int) -> UInt16 {
        UInt16(data[pos]) | (UInt16(data[pos + 1]) << 8)
    }

    private static func readU32(_ data: Data, at pos: Int) -> UInt32 {
        let low = UInt32(data[pos]) | (UInt32(data[pos + 1]) << 8)
        let high = (UInt32(data[pos + 2]) << 16) | (UInt32(data[pos + 3]) << 24)
        return low | high
    }

    private static func appendU16(_ out: inout [UInt8], _ value: UInt16) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendU32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
        out.append(UInt8(truncatingIfNeeded: value >> 16))
        out.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
