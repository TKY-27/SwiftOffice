import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX

extension SwiftOfficeCore.XMLElement {
    init(
        odfName name: String,
        _ attributes: [String: String],
        elements: [SwiftOfficeCore.XMLElement] = []
    ) {
        let sorted = attributes.keys.sorted().map { ($0, attributes[$0] ?? "") }
        self.init(name, sorted, elements: elements)
    }

    static func odfText(
        _ name: String,
        _ attributes: [String: String],
        _ content: String
    ) -> SwiftOfficeCore.XMLElement {
        let sorted = attributes.keys.sorted().map { ($0, attributes[$0] ?? "") }
        return SwiftOfficeCore.XMLElement(name, sorted, text: content)
    }
}

/// OASIS OpenDocument 1.2/1.3 (`.odt`, `.ods`, `.odp`) reader and writer.
package enum OpenDocumentCodec: Sendable {
    /// Supported OASIS OpenDocument formats.
    package enum ODFFormat: String, Sendable, Codable, CaseIterable {
        case odt
        case ods
        case odp

        /// Canonical OASIS OpenDocument MIME media type.
        package var mimeType: String {
            switch self {
            case .odt: return "application/vnd.oasis.opendocument.text"
            case .ods: return "application/vnd.oasis.opendocument.spreadsheet"
            case .odp: return "application/vnd.oasis.opendocument.presentation"
            }
        }

        /// File extension without a leading dot.
        package var fileExtension: String { rawValue }

        /// Initializes an ODF format from a MIME media type string (including template variants).
        package init?(mimeType: String) {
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
    package static func detect(in archive: ZIPArchive, limits: SecurityLimits = .standard) -> ODFFormat? {
        if let mimeData = try? ODFArchiveHelper.extractEntry("mimetype", from: archive, limits: limits),
           let detected = ODFFormat(mimeType: String(decoding: mimeData, as: UTF8.self)) {
            return detected
        }
        guard let manifestData = try? ODFArchiveHelper.extractEntry("META-INF/manifest.xml", from: archive, limits: limits),
              let doc = try? XMLTreeParser.parseODF(manifestData, partName: "META-INF/manifest.xml", limits: limits) else {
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

    /// Returns `true` when an OpenDocument archive embeds scripts/macros.
    package static func containsMacros(
        in archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) -> Bool {
        for entry in archive.entries {
            let clean = entry.path.replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()
            if clean == "basic" || clean == "scripts"
                || clean.hasPrefix("basic/") || clean.hasPrefix("scripts/") {
                return true
            }
        }
        if manifestHasMacros(in: archive, limits: limits) { return true }
        if let contentData = try? ODFArchiveHelper.extractEntry("content.xml", from: archive, limits: limits),
           let contentDoc = try? XMLTreeParser.parseODF(contentData, partName: "content.xml", limits: limits) {
            if let scripts = ODFXML.firstChild(contentDoc.root, local: "scripts"),
               !scripts.elementChildren.isEmpty {
                return true
            }
            if containsInlineScriptOrListener(contentDoc.root) { return true }
        }
        return false
    }

    private static func manifestHasMacros(in archive: ZIPArchive, limits: SecurityLimits) -> Bool {
        guard let manifestData = try? ODFArchiveHelper.extractEntry(
            "META-INF/manifest.xml",
            from: archive,
            limits: limits
        ),
              let doc = try? XMLTreeParser.parseODF(
                  manifestData,
                  partName: "META-INF/manifest.xml",
                  limits: limits
              ) else {
            return false
        }
        for child in doc.root.elementChildren where ODFXML.hasLocalName(child, "file-entry") {
            let fullPath = (ODFXML.attr(child, "manifest:full-path", local: "full-path") ?? "")
                .replacingOccurrences(of: "\\", with: "/")
            let media = (ODFXML.attr(child, "manifest:media-type", local: "media-type") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let cleanPath = fullPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if cleanPath == "basic" || cleanPath == "scripts"
                || cleanPath.hasPrefix("basic/") || cleanPath.hasPrefix("scripts/")
                || media.contains("script") {
                return true
            }
        }
        return false
    }

    private static func containsInlineScriptOrListener(_ root: SwiftOfficeCore.XMLElement) -> Bool {
        var stack: [SwiftOfficeCore.XMLElement] = [root]
        while let current = stack.popLast() {
            let local = ODFXML.localName(of: current.name)
            if local == "script" || local == "event-listener" {
                return true
            }
            stack.append(contentsOf: current.elementChildren)
        }
        return false
    }

    /// Reads an OpenDocument archive into a unified `OfficeDocument`.
    package static func read(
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
    package static func read(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) -> OfficeDocument {
        let archive = try ZIPArchive(data: data, limits: limits)
        guard let format = detect(in: archive, limits: limits) else {
            throw .wrongFileType("ZIP archive is not a recognized OpenDocument (.odt/.ods/.odp) package")
        }
        return try read(from: archive, format: format, limits: limits)
    }

    /// Reads an `.odt` OpenDocument Text archive into a `WordDocument`.
    package static func readWordDocument(
        from archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> WordDocument {
        let pkg = try ODFPackageLoader.load(from: archive, limits: limits)
        let pictures = ODFPictures(archive: archive, limits: limits)
        var document = try ODTContentReader(pictures: pictures, limits: limits, catalog: pkg.catalog).read(pkg: pkg)
        document.adoptReferences()
        return document
    }

    /// Reads an `.ods` OpenDocument Spreadsheet archive into a `Workbook`.
    /// Times and durations without a date are represented as fractions of a day.
    package static func readWorkbook(
        from archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Workbook {
        let pkg = try ODFPackageLoader.load(from: archive, limits: limits)
        var reader = ODSContentReader(limits: limits, catalog: pkg.catalog)
        return try reader.read(pkg: pkg)
    }

    /// Reads an `.odp` OpenDocument Presentation archive into a `Presentation`.
    package static func readPresentation(
        from archive: ZIPArchive,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Presentation {
        let pkg = try ODFPackageLoader.load(from: archive, limits: limits)
        let pictures = ODFPictures(archive: archive, limits: limits)
        return try ODPContentReader(pictures: pictures, limits: limits, catalog: pkg.catalog).read(pkg: pkg)
    }

    /// Serializes a unified `OfficeDocument` into its corresponding `.odt`, `.ods`, or `.odp` ODF 1.2/1.3 package.
    package static func write(_ document: OfficeDocument) throws(OfficeError) -> Data {
        switch document {
        case .word(let wordDoc): return try writeWordDocument(wordDoc)
        case .spreadsheet(let workbook): return try writeWorkbook(workbook)
        case .presentation(let presentation): return try writePresentation(presentation)
        }
    }

    /// Serializes a `WordDocument` into a spec-compliant `.odt` ODF 1.2/1.3 package.
    package static func writeWordDocument(_ document: WordDocument) throws(OfficeError) -> Data {
        try ODTContentWriter().write(document)
    }

    /// Serializes a `Workbook` into an `.ods` ODF 1.2/1.3 package, keeping timestamps in UTC with fractional seconds.
    package static func writeWorkbook(_ workbook: Workbook) throws(OfficeError) -> Data {
        try ODSContentWriter().write(workbook)
    }

    /// Serializes a `Presentation` into a spec-compliant `.odp` ODF 1.2/1.3 package.
    package static func writePresentation(_ presentation: Presentation) throws(OfficeError) -> Data {
        try ODPContentWriter().write(presentation)
    }
}

// MARK: - ODF Namespaces, XML Helpers and Package Loader

enum ODFNamespaces {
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
    static let calcext = "urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0"
    static let openFormula = "urn:oasis:names:tc:opendocument:xmlns:of:1.2"
    static let manifest = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"

    static func contentRootAttributes() -> [String: String] {
        [
            "xmlns:office": office, "xmlns:style": style, "xmlns:text": text,
            "xmlns:table": table, "xmlns:draw": draw, "xmlns:fo": xslFO,
            "xmlns:xlink": xlink, "xmlns:dc": dublinCore, "xmlns:meta": meta,
            "xmlns:number": number, "xmlns:presentation": presentation,
            "xmlns:svg": svg, "xmlns:of": openFormula, "xmlns:calcext": calcext, "office:version": "1.3"
        ]
    }

    static func stylesRootAttributes() -> [String: String] {
        contentRootAttributes()
    }

    static func metaRootAttributes() -> [String: String] {
        [
            "xmlns:office": office, "xmlns:dc": dublinCore,
            "xmlns:meta": meta, "xmlns:xlink": xlink, "office:version": "1.3"
        ]
    }
}

enum ODFXML {
    static func localName(of qname: String) -> String {
        guard let colon = qname.lastIndex(of: ":") else { return qname }
        return String(qname[qname.index(after: colon)...])
    }

    static func hasLocalName(_ element: SwiftOfficeCore.XMLElement, _ target: String) -> Bool {
        localName(of: element.name) == target
    }

    static func firstChild(_ element: SwiftOfficeCore.XMLElement, local target: String) -> SwiftOfficeCore.XMLElement? {
        for child in element.elementChildren where hasLocalName(child, target) { return child }
        return nil
    }

    static func attr(_ element: SwiftOfficeCore.XMLElement, _ qualified: String, local: String) -> String? {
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
        // The largest length of Office, about 30 km, is far below the limit.
        let limited = points.isFinite ? min(max(0, points), 1e9) : 0
        let rounded = (limited * 100.0).rounded() / 100.0
        return rounded == rounded.rounded() ? "\(Int(rounded))pt" : "\(rounded)pt"
    }

    /// A position, which may lie outside the page.
    static func formatOffset(_ points: Double) -> String {
        points < 0 ? "-" + formatPoints(-points) : formatPoints(points)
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

    static func extractPlainParagraphText(_ elem: SwiftOfficeCore.XMLElement, firstLink: inout String?) -> String {
        var output = ""
        collectPlain(elem, into: &output, firstLink: &firstLink)
        return output
    }

    private static func collectPlain(
        _ elem: SwiftOfficeCore.XMLElement,
        into output: inout String,
        firstLink: inout String?
    ) {
        for node in elem.children {
            if case .text(let str) = node {
                output += str
            } else if case .element(let child) = node {
                switch localName(of: child.name) {
                case "s":
                    let count = ODFRepeats.count(child, "text:c", local: "c", max: ODFRepeats.maxSpaces)
                    output += String(repeating: " ", count: count)
                case "tab":
                    output += "\t"
                case "line-break":
                    output += "\n"
                case "a":
                    if firstLink == nil { firstLink = attr(child, "xlink:href", local: "href") }
                    collectPlain(child, into: &output, firstLink: &firstLink)
                case "annotation", "annotation-end", "note", "note-citation", "note-body":
                    break
                default:
                    collectPlain(child, into: &output, firstLink: &firstLink)
                }
            }
        }
    }

    static func encodeTextSegments(_ text: String, spanStyleName: String?) -> [SwiftOfficeCore.XMLElement] {
        let spanAttrs = spanStyleName.map { ["text:style-name": $0] } ?? [:]
        var nodes: [SwiftOfficeCore.XMLElement] = []
        var buffer = ""
        let chars = Array(text)
        var idx = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            nodes.append(SwiftOfficeCore.XMLElement.odfText("text:span", spanAttrs, buffer))
            buffer = ""
        }

        while idx < chars.count {
            let chr = chars[idx]
            if chr == "\t" {
                flush()
                nodes.append(SwiftOfficeCore.XMLElement(odfName: "text:tab", [:], elements: []))
                idx += 1
            } else if chr == "\n" {
                flush()
                nodes.append(SwiftOfficeCore.XMLElement(odfName: "text:line-break", [:], elements: []))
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
                        nodes.append(SwiftOfficeCore.XMLElement(odfName: "text:s", ["text:c": "\(runLen - 1)"], elements: []))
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

/// Text and tables can say how often something repeats, and repeated cells can hold tables with repeated cells.
enum ODFRepeats {
    static let maxSpaces = 4096
    static let maxTextCells = 64

    static func count(_ element: SwiftOfficeCore.XMLElement, _ name: String, local: String, max limit: Int) -> Int {
        max(1, min(limit, Int(ODFXML.attr(element, name, local: local) ?? "1") ?? 1))
    }

    /// Refuses a part that would hold more than `maxXMLNodeCount` elements if it were written without repeat counts.
    static func check(_ root: SwiftOfficeCore.XMLElement, isText: Bool, limits: SecurityLimits) throws(OfficeError) {
        guard writtenOutSize(of: root, isText: isText) <= limits.maxXMLNodeCount else {
            throw .limitExceeded("Repeated OpenDocument content exceeds maxXMLNodeCount (\(limits.maxXMLNodeCount))")
        }
    }

    /// More than any limit, and 64 of them still fit.
    private static let tooLarge: Int64 = 1 << 40

    /// Worksheets are left out, because `ODSContentReader` counts the cells that it repeats.
    private static func writtenOutSize(of element: SwiftOfficeCore.XMLElement, isText: Bool) -> Int64 {
        // 64 spaces take about as much memory as an element.
        if ODFXML.hasLocalName(element, "s") { return Int64(1 + count(element, "text:c", local: "c", max: maxSpaces) / 64) }
        var size: Int64 = 1
        for case .element(let child) in element.children {
            size += writtenOutSize(of: child, isText: isText)
            guard size < tooLarge else { return tooLarge }
        }
        guard isText, ODFXML.hasLocalName(element, "table-cell") || ODFXML.hasLocalName(element, "covered-table-cell") else { return size }
        let copies = count(element, "table:number-columns-repeated", local: "number-columns-repeated", max: maxTextCells)
        return min(tooLarge, size * Int64(copies))
    }
}

/// The pictures of a package. Each one is unpacked once, however often the document shows it.
final class ODFPictures {
    private let archive: ZIPArchive
    private let limits: SecurityLimits
    private var unpacked: [String: Data?] = [:]

    init(archive: ZIPArchive, limits: SecurityLimits) {
        self.archive = archive
        self.limits = limits
    }

    func data(_ path: String) throws(OfficeError) -> Data? {
        if let known = unpacked[path] { return known }
        let data = try ODFArchiveHelper.extractEntry(path, from: archive, limits: limits)
        unpacked[path] = .some(data)
        return data
    }
}

enum ODFArchiveHelper {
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
        let doc = try XMLTreeParser.parseODF(manifestData, partName: "META-INF/manifest.xml", limits: limits)
        for entry in doc.root.elementChildren
        where ODFXML.hasLocalName(entry, "file-entry") && ODFXML.firstChild(entry, local: "encryption-data") != nil {
            throw .unsupportedEncryption("Encrypted OpenDocument package")
        }
    }

    /// OpenOffice.org 1 had a format of its own, which OpenDocument replaced in 2005.
    static func refuseOpenOffice1(archive: ZIPArchive, limits: SecurityLimits) throws(OfficeError) {
        guard let type = try extractEntry("mimetype", from: archive, limits: limits),
              String(decoding: type.prefix(64), as: UTF8.self).hasPrefix("application/vnd.sun.xml.") else { return }
        try verifyNotEncrypted(archive: archive, limits: limits)
        throw .wrongFileType("OpenOffice.org 1 files (.sxw, .sxc, .sxi) are not supported. Save the file as OpenDocument first.")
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

struct LoadedODFPackage {
    var properties: DocumentProperties
    var catalog: ODFStyleCatalog
    var contentRoot: SwiftOfficeCore.XMLElement
    var masterStyles: SwiftOfficeCore.XMLElement?
    var masterCatalog: ODFStyleCatalog?
    var pageLayouts = ODFPageLayouts()
}

enum ODFPackageLoader {
    static func load(from archive: ZIPArchive, limits: SecurityLimits) throws(OfficeError) -> LoadedODFPackage {
        try ODFArchiveHelper.verifyNotEncrypted(archive: archive, limits: limits)
        guard let contentData = try ODFArchiveHelper.extractEntry("content.xml", from: archive, limits: limits) else {
            throw .damaged("Missing content.xml in OpenDocument package")
        }
        let contentDoc = try XMLTreeParser.parseODF(contentData, partName: "content.xml", limits: limits)
        let isText = ODFXML.firstChild(contentDoc.root, local: "body").flatMap { ODFXML.firstChild($0, local: "text") } != nil
        try ODFRepeats.check(contentDoc.root, isText: isText, limits: limits)

        var catalog = ODFStyleCatalog()
        var masters: SwiftOfficeCore.XMLElement?
        var pageLayouts = ODFPageLayouts()
        if let stylesData = try ODFArchiveHelper.extractEntry("styles.xml", from: archive, limits: limits) {
            let stylesDoc = try XMLTreeParser.parseODF(stylesData, partName: "styles.xml", limits: limits)
            try ODFRepeats.check(stylesDoc.root, isText: isText, limits: limits)
            catalog.absorb(documentRoot: stylesDoc.root)
            masters = ODFXML.firstChild(stylesDoc.root, local: "master-styles")
            pageLayouts = ODFPageLayouts(stylesDoc.root)
        }
        if let body = contentDoc.root.firstChild(localName: "body"), body.firstChild(localName: "text") != nil,
           let data = try ODFArchiveHelper.extractEntry("settings.xml", from: archive, limits: limits) {
            let settings = try XMLTreeParser.parseODF(data, partName: "settings.xml", limits: limits)
            catalog.readParagraphSettings(settings.root)
        }
        // A header in styles.xml and the body in content.xml can both have an automatic style called P1.
        let masterCatalog = masters == nil ? nil : catalog
        catalog.absorb(documentRoot: contentDoc.root)
        let props = try parseMeta(from: archive, limits: limits)
        return LoadedODFPackage(
            properties: props, catalog: catalog, contentRoot: contentDoc.root, masterStyles: masters,
            masterCatalog: masterCatalog, pageLayouts: pageLayouts
        )
    }

    private static func parseMeta(
        from archive: ZIPArchive,
        limits: SecurityLimits
    ) throws(OfficeError) -> DocumentProperties {
        var props = DocumentProperties()
        guard let metaData = try ODFArchiveHelper.extractEntry("meta.xml", from: archive, limits: limits) else {
            return props
        }
        let doc = try XMLTreeParser.parseODF(metaData, partName: "meta.xml", limits: limits)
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
