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
package struct OpenDocumentCodec: Sendable {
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

    private var archive: ZIPArchive
    private let limits: SecurityLimits
    private let isOpenOffice1: Bool
    private(set) var isEncrypted = false
    private(set) var encryptionMetadata: EncryptionMetadata?
    private var manifestHasMacros = false
    private(set) var format: ODFFormat?

    init(archive: ZIPArchive, limits: SecurityLimits, password: String? = nil) throws(OfficeError) {
        self.archive = archive
        self.limits = limits
        let mime = try archive.entryData("mimetype", limits: limits).map { String(decoding: $0, as: UTF8.self) }
        format = mime.flatMap(ODFFormat.init(mimeType:))
        isOpenOffice1 = mime?.hasPrefix("application/vnd.sun.xml.") == true
        // An OPC package may carry an unrelated manifest at the same path.
        if format == nil, !isOpenOffice1, archive.entries.contains(where: {
            OPCPackage.canonicalPartKey(OPCPackage.percentDecodePath($0.path)) == "/[content_types].xml"
        }) { return }
        let path = "META-INF/manifest.xml"
        guard let data = try archive.entryData(path, limits: limits) else { return }
        let doc = try XMLTreeParser.parseODF(data, partName: path, limits: limits)
        for entry in doc.root.elementChildren where ODFXML.hasLocalName(entry, "file-entry") {
            let fullPath = ODFXML.attr(entry, "manifest:full-path", local: "full-path") ?? ""
            let media = ODFXML.attr(entry, "manifest:media-type", local: "media-type") ?? ""
            if format == nil, fullPath == "/" { format = ODFFormat(mimeType: media) }
            if let encryption = ODFXML.firstChild(entry, local: "encryption-data") {
                isEncrypted = true
                if encryptionMetadata == nil { encryptionMetadata = ODFEncryption.metadata(encryption) }
            }
            if Self.isScriptPath(fullPath) || media.lowercased().contains("script") { manifestHasMacros = true }
        }
        if format != nil, isEncrypted, let password, !password.isEmpty {
            self.archive = try ODFEncryption.decrypt(archive, manifest: doc.root, password: password, limits: limits)
            isEncrypted = false
        }
    }

    private static func isScriptPath(_ path: String) -> Bool {
        let clean = path.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return clean == "basic" || clean == "scripts" || clean.hasPrefix("basic/") || clean.hasPrefix("scripts/")
    }

    private var hasScriptParts: Bool { manifestHasMacros || archive.entries.contains { Self.isScriptPath($0.path) } }

    var containsMacros: Bool {
        if hasScriptParts { return true }
        guard !isEncrypted, let root = try? contentRoot() else { return false }
        return Self.containsInlineScriptOrListener(root)
    }

    private func verifyNotEncrypted() throws(OfficeError) {
        if isEncrypted { throw .passwordRequired }
    }

    func refuseOpenOffice1() throws(OfficeError) {
        guard isOpenOffice1 else { return }
        try verifyNotEncrypted()
        throw .wrongFileType("OpenOffice.org 1 files (.sxw, .sxc, .sxi) are not supported. Save the file as OpenDocument first.")
    }

    private func contentRoot() throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        guard let data = try archive.entryData("content.xml", limits: limits) else {
            throw .damaged("Missing content.xml in OpenDocument package")
        }
        return try XMLTreeParser.parseODF(data, partName: "content.xml", limits: limits).root
    }

    private static func containsInlineScriptOrListener(_ root: SwiftOfficeCore.XMLElement) -> Bool {
        if let scripts = ODFXML.firstChild(root, local: "scripts"), !scripts.elementChildren.isEmpty { return true }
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

    func read(format: ODFFormat, allowMacros: Bool) throws(OfficeError) -> OfficeDocument {
        let pkg = try load(format: format, allowMacros: allowMacros)
        switch format {
        case .odt: return .word(try wordDocument(pkg))
        case .ods: return .spreadsheet(try workbook(pkg))
        case .odp: return .presentation(try presentation(pkg))
        }
    }

    package static func read(data: Data, limits: SecurityLimits = .standard) throws(OfficeError) -> OfficeDocument {
        let codec = try Self(archive: ZIPArchive(data: data, limits: limits), limits: limits)
        guard let format = codec.format else {
            throw .wrongFileType("ZIP archive is not a recognized OpenDocument (.odt/.ods/.odp) package")
        }
        return try codec.read(format: format, allowMacros: true)
    }

    package static func readWordDocument(
        from archive: ZIPArchive, limits: SecurityLimits = .standard
    ) throws(OfficeError) -> WordDocument {
        let codec = try Self(archive: archive, limits: limits)
        return try codec.wordDocument(codec.load(format: .odt, allowMacros: true))
    }

    private func wordDocument(_ pkg: LoadedODFPackage) throws(OfficeError) -> WordDocument {
        let pictures = ODFPictures(archive: archive, limits: limits)
        var document = try ODTContentReader(pictures: pictures, limits: limits, catalog: pkg.catalog).read(pkg: pkg)
        document.adoptReferences()
        return document
    }

    package static func readWorkbook(
        from archive: ZIPArchive, limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Workbook {
        let codec = try Self(archive: archive, limits: limits)
        return try codec.workbook(codec.load(format: .ods, allowMacros: true))
    }

    private func workbook(_ pkg: LoadedODFPackage) throws(OfficeError) -> Workbook {
        var reader = ODSContentReader(limits: limits, catalog: pkg.catalog)
        return try reader.read(pkg: pkg, pictures: ODFPictures(archive: archive, limits: limits))
    }

    package static func readPresentation(
        from archive: ZIPArchive, limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Presentation {
        let codec = try Self(archive: archive, limits: limits)
        return try codec.presentation(codec.load(format: .odp, allowMacros: true))
    }

    private func presentation(_ pkg: LoadedODFPackage) throws(OfficeError) -> Presentation {
        let pictures = ODFPictures(archive: archive, limits: limits)
        return try ODPContentReader(pictures: pictures, limits: limits, catalog: pkg.catalog).read(pkg: pkg)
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

    static func count(_ element: SwiftOfficeCore.XMLElement, _ name: String, local: String, max limit: Int) -> Int {
        max(1, min(limit, Int(ODFXML.attr(element, name, local: local) ?? "1") ?? 1))
    }

    static func tableCopies(_ element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> Int {
        let key = ODFXML.hasLocalName(element, "table-row") ? "number-rows-repeated" : "number-columns-repeated"
        guard let raw = ODFXML.attr(element, "table:" + key, local: key) else { return 1 }
        guard let count = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), count > 0 else {
            throw .limitExceeded("Invalid OpenDocument \(key)")
        }
        return count
    }

    /// ODS budgets sparse worksheet cells separately. Text and slide tables expand rows as well as cells.
    @discardableResult
    static func check(_ root: SwiftOfficeCore.XMLElement, expandTables: Bool, limits: SecurityLimits) throws(OfficeError) -> Int {
        let limit = limits.maxXMLNodeCount
        let exceeded = OfficeError.limitExceeded("Repeated OpenDocument content exceeds maxXMLNodeCount (\(limit))")
        guard limit > 0 else { throw exceeded }
        func expandedSize(of element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> Int {
            var size = 1
            if ODFXML.hasLocalName(element, "s") {
                size += count(element, "text:c", local: "c", max: maxSpaces) / 64
            }
            for case .element(let child) in element.children {
                let childSize = try expandedSize(of: child)
                guard childSize <= limit - size else { throw exceeded }
                size += childSize
            }
            var copies = 1
            if expandTables {
                switch ODFXML.localName(of: element.name) {
                case "table-row", "table-cell", "covered-table-cell": copies = try tableCopies(element)
                default: break
                }
            }
            guard size <= limit / copies else { throw exceeded }
            return size * copies
        }
        return try expandedSize(of: root)
    }
}

/// The pictures of a package. Each one is unpacked once, however often the document shows it.
final class ODFPictures {
    private let archive: ZIPArchive
    private let limits: SecurityLimits
    private var chartBudget: Int
    private var chartCache: [String: OfficeChart?] = [:]
    private var unpacked: [String: Data?] = [:]

    init(archive: ZIPArchive, limits: SecurityLimits) {
        self.archive = archive
        self.limits = limits
        chartBudget = limits.maxXMLNodeCount
    }

    func chart(_ frame: SwiftOfficeCore.XMLElement, sheets: [Worksheet] = []) throws(OfficeError) -> OfficeChart? {
        guard var href = frame.firstChild(localName: "object")?.attribute(localName: "href")?.removingPercentEncoding else { return nil }
        if href.hasPrefix("./") { href.removeFirst(2) }
        if href.hasSuffix("/") { href.removeLast() }
        guard !href.contains(":"), !href.contains("\\"), !href.split(separator: "/", omittingEmptySubsequences: false)
            .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let path = href + "/content.xml"
        let key = OPCPackage.canonicalPartKey(path)
        if let cached = chartCache[key] { return cached }
        var parsed = 1
        do {
            guard let bytes = try data(path) else { return nil }
            var remaining = limits
            remaining.maxXMLNodeCount = chartBudget
            let root = try XMLTreeParser.parseODF(bytes, partName: path, limits: remaining) { parsed = max(1, $0) }.root
            chartBudget -= try ODFRepeats.check(root, expandTables: false, limits: remaining)
            parsed = 0
            let chart = try ODFChartCodec.read(root, sheets: sheets, limits: limits, budget: &chartBudget)
            chartCache[key] = .some(chart)
            return chart
        } catch OfficeError.damaged {
            // Count even an unfinished XML tree. The frame reader can still use its replacement image.
            chartBudget -= min(chartBudget, parsed)
            chartCache[key] = .some(nil)
            return nil
        }
    }

    func data(_ path: String) throws(OfficeError) -> Data? {
        let key = OPCPackage.canonicalPartKey(path)
        if let known = unpacked[key] { return known }
        let data = try archive.entryData(path, limits: limits)
        unpacked[key] = .some(data)
        return data
    }
}

enum ODFArchiveHelper {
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
    var panes: [String: WorksheetFreezePane] = [:]
}

private extension OpenDocumentCodec {
    func load(format: ODFFormat, allowMacros: Bool) throws(OfficeError) -> LoadedODFPackage {
        try verifyNotEncrypted()
        let blocked = OfficeError.macrosNotAllowed("Macro-enabled OpenDocument package blocked (set allowMacros: true to allow)")
        if !allowMacros && hasScriptParts { throw blocked }
        let root = try contentRoot()
        if !allowMacros && Self.containsInlineScriptOrListener(root) { throw blocked }
        try ODFRepeats.check(root, expandTables: format != .ods, limits: limits)

        var catalog = ODFStyleCatalog()
        var masters: SwiftOfficeCore.XMLElement?
        var pageLayouts = ODFPageLayouts()
        if let stylesData = try archive.entryData("styles.xml", limits: limits) {
            let stylesDoc = try XMLTreeParser.parseODF(stylesData, partName: "styles.xml", limits: limits)
            try ODFRepeats.check(stylesDoc.root, expandTables: format != .ods, limits: limits)
            catalog.absorb(documentRoot: stylesDoc.root)
            masters = ODFXML.firstChild(stylesDoc.root, local: "master-styles")
            pageLayouts = ODFPageLayouts(stylesDoc.root)
        }
        var panes: [String: WorksheetFreezePane] = [:]
        if format != .odp,
           let data = try archive.entryData("settings.xml", limits: limits) {
            let settings = try XMLTreeParser.parseODF(data, partName: "settings.xml", limits: limits)
            if format == .ods {
                panes = ODFSheetSettings.panes(settings.root)
            } else {
                catalog.readParagraphSettings(settings.root)
            }
        }
        // A header in styles.xml and the body in content.xml can both have an automatic style called P1.
        let masterCatalog = masters == nil ? nil : catalog
        catalog.absorb(documentRoot: root)
        let props = try parseMeta()
        return LoadedODFPackage(
            properties: props, catalog: catalog, contentRoot: root, masterStyles: masters,
            masterCatalog: masterCatalog, pageLayouts: pageLayouts, panes: panes
        )
    }

    func parseMeta() throws(OfficeError) -> DocumentProperties {
        var props = DocumentProperties()
        guard let metaData = try archive.entryData("meta.xml", limits: limits) else {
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
