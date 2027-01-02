import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(CRT)
import CRT
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#endif
import SwiftOfficeCore

// MARK: - PDF 1.4 Vector Renderer

package enum PDFDrawing {
    package static func render(_ pages: [OfficePage], options: PDFExportOptions = PDFExportOptions()) throws -> Data {
        guard !pages.isEmpty else {
            throw OfficeError.emptyDocument
        }
        for page in pages {
            guard page.size.width > .zero, page.size.height > .zero else {
                throw OfficeError.invalidPageSize
            }
            guard !options.conformance.isArchival
                || [page.size.width.points, page.size.height.points].allSatisfy(PDFALimits.pageSide.contains) else {
                throw OfficeError.limitExceeded("A page of PDF/A has sides from 3 to 14,400 points.")
            }
        }

        var slideIDToIndex: [SlideID: Int] = [:]
        for (idx, page) in pages.enumerated() {
            if let pageID = page.pageID {
                slideIDToIndex[pageID] = idx
            }
        }

        var doc = PDFDocumentBuilder(pageCount: pages.count, slideIDToIndex: slideIDToIndex, options: options)
        try PDFFontEmbedder.$embedsAllFonts.withValue(options.conformance.isArchival || options.writesTags) {
            for (index, page) in pages.enumerated() {
                let elements = try page.drawingElements()
                try doc.renderPage(
                    index: index,
                    elements: elements,
                    size: page.size,
                    theme: page.theme
                )
            }
        }
        return try doc.finalize()
    }
}

// MARK: - 2D Affine Matrix (y-down -> PDF MediaBox y-up)

struct PDFAffineMatrix: Sendable {
    var a: Double
    var b: Double
    var c: Double
    var d: Double
    var tx: Double
    var ty: Double

    static let identity = PDFAffineMatrix(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    func concatenating(_ m: PDFAffineMatrix) -> PDFAffineMatrix {
        PDFAffineMatrix(
            a: m.a * a + m.b * c,
            b: m.a * b + m.b * d,
            c: m.c * a + m.d * c,
            d: m.c * b + m.d * d,
            tx: m.tx * a + m.ty * c + tx,
            ty: m.tx * b + m.ty * d + ty
        )
    }

    static func translation(_ dx: Double, _ dy: Double) -> PDFAffineMatrix {
        PDFAffineMatrix(a: 1, b: 0, c: 0, d: 1, tx: dx, ty: dy)
    }

    static func scale(_ sx: Double, _ sy: Double) -> PDFAffineMatrix {
        PDFAffineMatrix(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0)
    }

    static func rotation(_ radians: Double) -> PDFAffineMatrix {
        let cs = cos(radians)
        let sn = sin(radians)
        return PDFAffineMatrix(a: cs, b: sn, c: -sn, d: cs, tx: 0, ty: 0)
    }

    func apply(to pt: (x: Double, y: Double)) -> (x: Double, y: Double) {
        (x: a * pt.x + c * pt.y + tx, y: b * pt.x + d * pt.y + ty)
    }

    func boundingBox(of rect: ResolvedRect) -> (llx: Double, lly: Double, urx: Double, ury: Double) {
        let p0 = apply(to: (rect.x, rect.y))
        let p1 = apply(to: (rect.x + rect.width, rect.y))
        let p2 = apply(to: (rect.x + rect.width, rect.y + rect.height))
        let p3 = apply(to: (rect.x, rect.y + rect.height))
        return (
            min(min(p0.x, p1.x), min(p2.x, p3.x)),
            min(min(p0.y, p1.y), min(p2.y, p3.y)),
            max(max(p0.x, p1.x), max(p2.x, p3.x)),
            max(max(p0.y, p1.y), max(p2.y, p3.y))
        )
    }
}

struct PDFFrameMapping {
    var offsetX: Double = 0
    var offsetY: Double = 0
    var scaleX: Double = 1
    var scaleY: Double = 1
    var mirrorX: Bool = false
    var mirrorY: Bool = false

    func rect(_ frame: OfficeFrame) -> ResolvedRect {
        ResolvedRect(
            x: offsetX + frame.x.points * scaleX,
            y: offsetY + frame.y.points * scaleY,
            width: max(0, frame.width.points * scaleX),
            height: max(0, frame.height.points * scaleY)
        )
    }
}

// MARK: - PDF 1.4 Object Table and Number Formatting

enum PDFNum {
    private static let powersOf10: [Int64] = [1, 10, 100, 1_000, 10_000, 100_000, 1_000_000]

    static func fmt(_ value: Double, precision: Int = 3) -> String {
        guard value.isFinite else { return "0" }
        let prec = max(0, min(precision, 6))
        let scale = powersOf10[prec]
        let scaled = (abs(value) * Double(scale)).rounded()
        guard scaled < 9e15 else { return String(format: "%.0f", value) }
        let units = Int64(scaled)
        guard units != 0 else { return "0" }
        let intPart = units / scale
        var fraction = units % scale
        if fraction == 0 {
            return value < 0 ? "-\(intPart)" : "\(intPart)"
        }
        var out: [UInt8] = []
        out.reserveCapacity(24)
        if value < 0 { out.append(0x2D) }
        out.append(contentsOf: String(intPart).utf8)
        out.append(0x2E) // '.'
        var place = scale / 10
        while fraction != 0 {
            out.append(UInt8(0x30 + Int(fraction / place)))
            fraction %= place
            place /= 10
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func escapeLiteralString(_ s: String) -> String {
        var out = "("
        for byte in s.utf8 {
            switch byte {
            case 0x28: out += "\\("
            case 0x29: out += "\\)"
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            default:
                if byte >= 0x20 && byte <= 0x7E {
                    out.append(Character(UnicodeScalar(byte)))
                } else {
                    out += String(format: "\\%03o", byte)
                }
            }
        }
        out += ")"
        return out
    }
}

private struct PDFObjectEntry {
    var dictOrBody: Data
    var streamData: Data?
}

struct PDFObjectStore {
    private var entries: [Int: PDFObjectEntry] = [:]
    private(set) var nextID: Int = 1
    /// PDF 1.7 with an identifier, for files that have more than pages.
    var isVersion17 = false

    mutating func reserveID() -> Int {
        let id = nextID
        nextID += 1
        return id
    }

    mutating func setObject(_ id: Int, body: String, stream: Data? = nil) {
        entries[id] = PDFObjectEntry(dictOrBody: Data(body.utf8), streamData: stream)
    }

    mutating func addObject(_ body: String, stream: Data? = nil) -> Int {
        let id = reserveID()
        setObject(id, body: body, stream: stream)
        return id
    }

    func serialize(catalogID: Int, infoID: Int? = nil) -> Data {
        let maxID = nextID - 1
        var out = Data()
        out.reserveCapacity(maxID * 256)
        out.append(contentsOf: (isVersion17 ? "%PDF-1.7\n" : "%PDF-1.4\n").utf8)
        out.append(contentsOf: [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])

        var offsets = [Int](repeating: 0, count: maxID + 1)
        if maxID >= 1 {
            for id in 1...maxID {
                guard let entry = entries[id] else { continue }
                offsets[id] = out.count
                out.append(contentsOf: "\(id) 0 obj\n".utf8)
                out.append(entry.dictOrBody)
                if let stream = entry.streamData {
                    out.append(contentsOf: "\nstream\n".utf8)
                    out.append(stream)
                    out.append(contentsOf: "\nendstream".utf8)
                }
                out.append(contentsOf: "\nendobj\n".utf8)
            }
        }

        let xrefOffset = out.count
        out.append(contentsOf: "xref\n0 \(maxID + 1)\n".utf8)
        out.append(contentsOf: "0000000000 65535 f \n".utf8)
        if maxID >= 1 {
            for id in 1...maxID {
                let off = offsets[id]
                let line = off > 0
                    ? String(format: "%010d 00000 n \n", off)
                    : "0000000000 65535 f \n"
                out.append(contentsOf: line.utf8)
            }
        }

        var entries = ""
        if isVersion17 {
            let digest = OfficeCryptoPrimitives.sha256(out).prefix(16).map { String(format: "%02X", $0) }.joined()
            entries = (infoID.map { " /Info \($0) 0 R" } ?? "") + " /ID [<\(digest)> <\(digest)>]"
        }
        let trailer = """
        trailer
        << /Size \(maxID + 1) /Root \(catalogID) 0 R\(entries) >>
        startxref
        \(xrefOffset)
        %%EOF
        """
        out.append(contentsOf: (trailer + "\n").utf8)
        return out
    }
}

// MARK: - Document and Page Builder

struct PDFEmbeddedImageInfo {
    let objectID: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let exifOrientation: Int
}

struct PDFDocumentBuilder {
    private var store = PDFObjectStore()
    private let catalogID: Int
    private let pagesTreeID: Int
    private let pageObjIDs: [Int]
    private let slideIDToIndex: [SlideID: Int]

    private let options: PDFExportOptions
    var isArchival: Bool { options.conformance.isArchival }
    /// `nil` in a file without tags.
    private let tree: PDFStructureTree?
    /// Whether text uses a font of the viewer, or rectangles because no font has its characters.
    private var lacksFonts = false
    /// Why a file that has to follow PDF/A cannot be written.
    private var failure: OfficeError?

    private var imageCache: [String: PDFEmbeddedImageInfo] = [:]
    private var standardFontObjIDs: [String: Int] = [:]
    struct GlyphCode {
        let fontID: Int
        let code: UInt16
        var needsActualText = false
    }

    // Both the TrueType maxp table and a CFF INDEX include the reserved .notdef glyph.
    private static let codeLimit = Int(UInt16.max) - 1
    private var fallbackFontID: Int?
    private var fallbackCodes: [[UInt16]: GlyphCode] = [:]
    private var fallbackEntries: [Int: [UInt16: PDFFallbackGlyphEntry]] = [:]
    private var embeddedFaces: [Int: SFNTFontFace] = [:]
    private var currentFontIDs: [String: Int] = [:]
    private var assignedCodes: [String: [PDFGlyphUsageKey: GlyphCode]] = [:]
    private var usedGlyphs: [Int: [UInt16: PDFGlyphUsageKey]] = [:]

    init(pageCount: Int, slideIDToIndex: [SlideID: Int], options: PDFExportOptions) {
        self.options = options
        store.isVersion17 = !options.isPlain
        tree = options.writesTags ? PDFStructureTree(pageCount: pageCount) : nil
        self.catalogID = store.reserveID()
        self.pagesTreeID = store.reserveID()
        var ids: [Int] = []
        ids.reserveCapacity(pageCount)
        for _ in 0..<pageCount {
            ids.append(store.reserveID())
        }
        self.pageObjIDs = ids
        self.slideIDToIndex = slideIDToIndex
    }

    mutating func renderPage(
        index: Int,
        elements: [PageElement],
        size: OfficeSize,
        theme: Theme
    ) throws {
        let w = size.width.points
        let h = size.height.points

        var pageCtx = PDFPageContext(
            pageIndex: index,
            pageCount: pageObjIDs.count,
            pageWidth: w,
            pageHeight: h,
            theme: theme,
            pageObjIDs: pageObjIDs,
            slideIDToIndex: slideIDToIndex
        )
        pageCtx.tags = tree.map { PDFTagState(tree: $0, page: index) }
        pageCtx.beginPage()
        pageCtx.drawElements(elements, mapping: PDFFrameMapping(), doc: &self)
        pageCtx.endPage()
        if isArchival, pageCtx.deepestState > PDFALimits.graphicsStates {
            throw OfficeError.limitExceeded("Groups on page \(index + 1) nest deeper than PDF/A allows.")
        }

        let contentID = addCompressedStream(Data(pageCtx.commands.utf8))
        let resources = buildPageResourcesDict(pageCtx: pageCtx)
        var annotSection = buildAnnotationsEntry(annotations: pageCtx.annotations, page: index)
        if let failure = failure ?? tree?.failure { throw failure }
        if tree != nil { annotSection += " /StructParents \(index) /Tabs /S" }
        let mediaBox = "[0 0 \(PDFNum.fmt(w)) \(PDFNum.fmt(h))]"
        let pageDict = "<< /Type /Page /Parent \(pagesTreeID) 0 R /MediaBox \(mediaBox) "
            + "/Resources << \(resources) >> "
            + "/Contents \(contentID) 0 R\(annotSection) >>"
        store.setObject(pageObjIDs[index], body: pageDict)
    }

    mutating func finalize() throws -> Data {
        // In the order of their first use, so that the same pages give the same file.
        var subsetTags = Set<String>()
        for (id, face) in embeddedFaces.sorted(by: { $0.key < $1.key }) {
            let isEmbedded = PDFFontEmbedder.populateEmbeddedFontObject(
                face: face, type0ObjectID: id, usedCodes: usedGlyphs[id] ?? [:], subsetTags: &subsetTags, store: &store
            )
            if !isEmbedded { useRectangles(for: "the font \(face.fullName)") }
        }
        if let failure { throw failure }
        for (id, entries) in fallbackEntries.sorted(by: { $0.key < $1.key }) {
            PDFFontEmbedder.populateSyntheticFallbackFontObject(type0ObjectID: id, entriesByCode: entries, store: &store)
        }

        let kids = pageObjIDs.map { "\($0) 0 R" }.joined(separator: " ")
        store.setObject(
            pagesTreeID,
            body: "<< /Type /Pages /Kids [ \(kids) ] /Count \(pageObjIDs.count) >>"
        )
        guard !options.isPlain else {
            store.setObject(catalogID, body: "<< /Type /Catalog /Pages \(pagesTreeID) 0 R >>")
            return store.serialize(catalogID: catalogID)
        }
        let (entries, infoID) = writeDocumentFacts()
        store.setObject(catalogID, body: "<< /Type /Catalog /Pages \(pagesTreeID) 0 R\(entries) >>")
        return store.serialize(catalogID: catalogID, infoID: infoID)
    }

    /// Writes what a file says about itself. Returns the entries for the catalog and the information dictionary.
    private mutating func writeDocumentFacts() -> (catalog: String, infoID: Int) {
        var entries = ""
        var headings: [PDFStructureTree.Heading] = []
        if let tree {
            entries += tree.write(pageObjectIDs: pageObjIDs, into: &store)
            headings = tree.headings()
            entries += PDFStructureTree.writeOutline(headings, pageObjectIDs: pageObjIDs, into: &store)
            entries += " /ViewerPreferences << /DisplayDocTitle true >>"
        }
        // `und` is the tag for a language that nobody has stated.
        if let language = options.language ?? (tree == nil ? nil : "und") { entries += " /Lang \(PDFNum.textString(language))" }
        let info = PDFDocumentInfo(options, isAccessible: tree != nil && !lacksFonts, fallbackTitle: headings.first?.title)
        let packet = info.packet
        // Without a filter, so that programs which do not know PDF can read it.
        let metadataID = store.addObject("<< /Type /Metadata /Subtype /XML /Length \(packet.count) >>", stream: packet)
        entries += " /Metadata \(metadataID) 0 R"
        if isArchival {
            let profileID = addCompressedStream(SRGBProfile.data, entries: "/N 3 ")
            let intent = "<< /Type /OutputIntent /S /GTS_PDFA1 /OutputConditionIdentifier (sRGB IEC61966-2.1) "
                + "/Info (sRGB IEC61966-2.1) /DestOutputProfile \(profileID) 0 R >>"
            entries += " /OutputIntents [ \(store.addObject(intent)) 0 R ]"
        }
        return (entries, store.addObject(info.dictionary))
    }

    private mutating func addCompressedStream(_ raw: Data, entries: String = "") -> Int {
        let compressed: Data
        let filterDict: String
        if let z = try? Compression.zlibCompress(raw) {
            compressed = z
            filterDict = "/Filter /FlateDecode "
        } else {
            compressed = raw
            filterDict = ""
        }
        return store.addObject("<< \(entries)\(filterDict)/Length \(compressed.count) >>", stream: compressed)
    }

    private mutating func buildPageResourcesDict(pageCtx: PDFPageContext) -> String {
        var resParts: [String] = []
        if !pageCtx.extGStates.isEmpty || !pageCtx.softMasks.isEmpty {
            let alphas = pageCtx.extGStates.sorted { $0.value.name < $1.value.name }.map { key, info in
                let objID = store.addObject(
                    "<< /Type /ExtGState /ca \(PDFNum.fmt(Double(key.fillPermille) / 1000.0)) "
                        + "/CA \(PDFNum.fmt(Double(key.strokePermille) / 1000.0)) >>"
                )
                return "/\(info.name) \(objID) 0 R"
            }
            let masks = pageCtx.softMasks.map { "/\($0.name) \($0.objectID) 0 R" }
            let entries = (alphas + masks).joined(separator: " ")
            resParts.append("/ExtGState << \(entries) >>")
        }
        if !pageCtx.shadings.isEmpty {
            let entries = pageCtx.shadings.map { "/\($0.name) \($0.objectID) 0 R" }.joined(separator: " ")
            resParts.append("/Shading << \(entries) >>")
        }
        if !pageCtx.xObjects.isEmpty {
            let entries = pageCtx.xObjects.sorted { $0.key < $1.key }.map { "/\($0.key) \($0.value) 0 R" }
                .joined(separator: " ")
            resParts.append("/XObject << \(entries) >>")
        }
        if !pageCtx.fonts.isEmpty {
            let entries = pageCtx.fonts.sorted { $0.key < $1.key }.map { "/\($0.key) \($0.value) 0 R" }
                .joined(separator: " ")
            resParts.append("/Font << \(entries) >>")
        }
        return resParts.joined(separator: " ")
    }

    private mutating func buildAnnotationsEntry(annotations: [PDFLinkAnnotation], page: Int) -> String {
        guard !annotations.isEmpty else { return "" }
        let annotRefs = annotations.map { annotation -> String in
            let id = store.reserveID()
            var entries = "<< /Type /Annot /Subtype /Link /Rect \(annotation.rect) /Border [0 0 0] \(annotation.action)"
            if isArchival, annotation.action.utf8.count > PDFALimits.stringBytes {
                failure = failure ?? .limitExceeded("The address of a link is longer than PDF/A allows.")
            }
            if !options.isPlain { entries += " /F 4 /Contents \(PDFNum.textString(annotation.contents))" }
            if let owner = annotation.owner, let key = tree?.addAnnotation(objectID: id, to: owner, page: page) {
                entries += " /StructParent \(key)"
            }
            store.setObject(id, body: entries + " >>")
            return "\(id) 0 R"
        }.joined(separator: " ")
        return " /Annots [ \(annotRefs) ]"
    }

}

// MARK: - Shared Resource Registration

extension PDFDocumentBuilder {

    mutating func registerShading(_ dict: String) -> Int { store.addObject(dict) }
    mutating func registerFunction(_ dict: String) -> Int { store.addObject(dict) }

    /// A graphics state that masks what follows with the luminosity of `shading`.
    mutating func registerSoftMask(shading: String, bounds: ResolvedRect) -> Int {
        let content = Data("/Sh sh\n".utf8)
        let box = "\(PDFNum.fmt(bounds.x)) \(PDFNum.fmt(bounds.y)) "
            + "\(PDFNum.fmt(bounds.x + bounds.width)) \(PDFNum.fmt(bounds.y + bounds.height))"
        let form = store.addObject(
            "<< /Type /XObject /Subtype /Form /BBox [\(box)] /Group << /S /Transparency /CS /DeviceGray >> "
                + "/Resources << /Shading << /Sh \(registerShading(shading)) 0 R >> >> /Length \(content.count) >>",
            stream: content
        )
        return store.addObject("<< /Type /ExtGState /SMask << /Type /Mask /S /Luminosity /G \(form) 0 R >> >>")
    }

    /// Uses a font that only the viewer has, which PDF/A does not allow.
    mutating func useForeignFont(_ name: String) {
        lacksFonts = true
        guard isArchival else { return }
        failure = failure ?? .unsupportedConversion(
            "PDF/A contains all its fonts, and there is none to use for \(name). Register one with OfficeFontRegistry.registerFontData."
        )
    }

    /// Shows rectangles in place of `text`, which an archive may not do.
    private mutating func useRectangles(for text: String) {
        lacksFonts = true
        guard isArchival else { return }
        failure = failure ?? .unsupportedConversion(
            "PDF/A has to show all text, and no font for \(text) can be embedded. Register one with OfficeFontRegistry.registerFontData."
        )
    }

    /// `hasEuro` gives a font with widths of its own, see `Standard14Metrics.advance`.
    mutating func registerStandard14Font(baseFont: String, hasEuro: Bool = false) -> Int {
        let hasWidths = hasEuro && !baseFont.hasPrefix("Courier")
        let key = hasWidths ? baseFont + " with widths" : baseFont
        if let existing = standardFontObjIDs[key] { return existing }
        var entries = ""
        if hasWidths {
            let (font, descriptor) = Standard14Metrics.widthEntries(baseFont: baseFont)
            entries = " \(font) /FontDescriptor \(store.addObject("<< \(descriptor) >>")) 0 R"
        }
        let id = store.addObject(
            "<< /Type /Font /Subtype /Type1 /BaseFont /\(baseFont) /Encoding /WinAnsiEncoding\(entries) >>"
        )
        standardFontObjIDs[key] = id
        return id
    }

    mutating func allocateFallbackGlyphCode(utf16Units: [UInt16], width1000: Int) -> GlyphCode {
        if let existing = fallbackCodes[utf16Units] { return existing }
        if !PDFSyntheticFallbackFont.isBlank(utf16Units) {
            let text = String(decoding: utf16Units, as: UTF16.self)
            let codes = text.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
            useRectangles(for: "'\(text)' (\(codes))")
        }
        let id = fallbackFontID ?? store.reserveID()
        let code = UInt16((fallbackEntries[id]?.count ?? 0) + 1)
        let assigned = GlyphCode(fontID: id, code: code)
        fallbackCodes[utf16Units] = assigned
        fallbackEntries[id, default: [:]][code] = PDFFallbackGlyphEntry(
            utf16Units: utf16Units, width1000: max(250, min(2_000, width1000))
        )
        fallbackFontID = Int(code) < Self.codeLimit ? id : nil
        return assigned
    }

    mutating func allocateEmbeddedGlyphCode(
        fontKey: String, face: SFNTFontFace, glyphID: UInt16, utf16Units: [UInt16]
    ) -> GlyphCode {
        let usage = PDFGlyphUsageKey(glyphID: glyphID, utf16Units: utf16Units)
        if let existing = assignedCodes[fontKey]?[usage] { return existing }
        let id: Int
        if let current = currentFontIDs[fontKey] {
            id = current
        } else {
            id = store.reserveID()
            embeddedFaces[id] = face
            currentFontIDs[fontKey] = id
        }
        let usesSourceCIDs = face.hasCFF && !face.hasTrueTypeOutlines && !face.allowsSubsetting
        let code = usesSourceCIDs ? face.pdfCharacterCode(for: glyphID) : UInt16((usedGlyphs[id]?.count ?? 0) + 1)
        // A non-subsettable CFF charset may give several Unicode sequences the same outline. Keep the first mapping intact.
        let alias = usedGlyphs[id]?[code] != nil
        let assigned = GlyphCode(fontID: id, code: code, needsActualText: alias)
        assignedCodes[fontKey, default: [:]][usage] = assigned
        if !alias { usedGlyphs[id, default: [:]][code] = usage }
        if !usesSourceCIDs, Int(code) == Self.codeLimit { currentFontIDs[fontKey] = nil }
        return assigned
    }

    mutating func embedImage(_ asset: ImageAsset) -> PDFEmbeddedImageInfo? {
        let digest = asset.sha256Hex
        if let cached = imageCache[digest] { return cached }
        guard let meta = try? asset.metadata() else { return nil }

        let info: PDFEmbeddedImageInfo?
        switch meta.format {
        case .jpeg where isArchival && Self.jpegColorSpace(in: asset.data) == "/DeviceCMYK":
            // The profile of the file is for RGB, and a PDF/A has only one.
            info = asset.decodedForRendering().flatMap { embedRawRGBAImage(width: $0.width, height: $0.height, rgba: $0.rgba) }
            if info == nil { failure = failure ?? .unsupportedPicture("A CMYK picture cannot be converted to RGB for PDF/A.") }
        case .jpeg:
            info = embedJPEGStream(data: asset.data, meta: meta)
        case .png:
            info = embedPNGStream(data: asset.data)
        default:
            guard let decoded = asset.decodedForRendering() else { return nil }
            info = embedRawRGBAImage(width: decoded.width, height: decoded.height, rgba: decoded.rgba)
        }
        if let info { imageCache[digest] = info }
        return info
    }

    private mutating func embedJPEGStream(data: Data, meta: ImageMetadata) -> PDFEmbeddedImageInfo {
        let colorSpace = Self.jpegColorSpace(in: data)
        let decodeEntry = colorSpace == "/DeviceCMYK" ? "/Decode [1 0 1 0 1 0 1 0] " : ""
        let dict = "<< /Type /XObject /Subtype /Image "
            + "/Width \(meta.pixelWidth) /Height \(meta.pixelHeight) "
            + "/ColorSpace \(colorSpace) /BitsPerComponent 8 "
            + "\(decodeEntry)/Filter /DCTDecode /Length \(data.count) >>"
        let objID = store.addObject(dict, stream: data)
        return PDFEmbeddedImageInfo(
            objectID: objID,
            pixelWidth: meta.pixelWidth,
            pixelHeight: meta.pixelHeight,
            exifOrientation: meta.exifOrientation
        )
    }

    private mutating func embedPNGStream(data: Data) -> PDFEmbeddedImageInfo? {
        guard let decoded = try? PNGCodec.decode(data),
              let compressedColor = try? Compression.zlibCompress(decoded.colorData) else {
            return nil
        }
        var smaskEntry = ""
        if let alpha = decoded.alphaData,
           let compressedAlpha = try? Compression.zlibCompress(alpha) {
            let smaskDict = "<< /Type /XObject /Subtype /Image "
                + "/Width \(decoded.width) /Height \(decoded.height) "
                + "/ColorSpace /DeviceGray /BitsPerComponent 8 "
                + "/Filter /FlateDecode /Length \(compressedAlpha.count) >>"
            let smaskID = store.addObject(smaskDict, stream: compressedAlpha)
            smaskEntry = "/SMask \(smaskID) 0 R "
        }
        let cs = decoded.colorComponents == 1 ? "/DeviceGray" : "/DeviceRGB"
        let dict = "<< /Type /XObject /Subtype /Image "
            + "/Width \(decoded.width) /Height \(decoded.height) "
            + "/ColorSpace \(cs) /BitsPerComponent 8 "
            + "\(smaskEntry)/Filter /FlateDecode /Length \(compressedColor.count) >>"
        let objID = store.addObject(dict, stream: compressedColor)
        return PDFEmbeddedImageInfo(
            objectID: objID,
            pixelWidth: decoded.width,
            pixelHeight: decoded.height,
            exifOrientation: 1
        )
    }

    package mutating func embedRawRGBAImage(width: Int, height: Int, rgba: [UInt8]) -> PDFEmbeddedImageInfo? {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else { return nil }
        let pixelCount = width * height
        var rgb = Data(count: pixelCount * 3)
        var alpha = Data(count: pixelCount)
        var hasAlpha = false
        for idx in 0..<pixelCount {
            let src = idx * 4
            let dst = idx * 3
            rgb[dst] = rgba[src]
            rgb[dst + 1] = rgba[src + 1]
            rgb[dst + 2] = rgba[src + 2]
            let a = rgba[src + 3]
            alpha[idx] = a
            if a < 255 { hasAlpha = true }
        }
        guard let compressedRGB = try? Compression.zlibCompress(rgb) else { return nil }
        var smaskEntry = ""
        if hasAlpha, let compressedAlpha = try? Compression.zlibCompress(alpha) {
            let smaskID = store.addObject(
                "<< /Type /XObject /Subtype /Image /Width \(width) /Height \(height) "
                    + "/ColorSpace /DeviceGray /BitsPerComponent 8 "
                    + "/Filter /FlateDecode /Length \(compressedAlpha.count) >>",
                stream: compressedAlpha
            )
            smaskEntry = "/SMask \(smaskID) 0 R "
        }
        let objID = store.addObject(
            "<< /Type /XObject /Subtype /Image /Width \(width) /Height \(height) "
                + "/ColorSpace /DeviceRGB /BitsPerComponent 8 "
                + "\(smaskEntry)/Filter /FlateDecode /Length \(compressedRGB.count) >>",
            stream: compressedRGB
        )
        return PDFEmbeddedImageInfo(objectID: objID, pixelWidth: width, pixelHeight: height, exifOrientation: 1)
    }

    private static func jpegColorSpace(in data: Data) -> String {
        let bytes = [UInt8](data)
        var offset = 2
        while offset + 4 < bytes.count, bytes[offset] == 0xFF {
            while offset < bytes.count && bytes[offset] == 0xFF { offset += 1 }
            guard offset < bytes.count else { break }
            let marker = bytes[offset]
            offset += 1
            if marker == 0xD9 || marker == 0xDA || marker == 0x00 { break }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }
            guard offset + 2 <= bytes.count else { break }
            let segLen = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            guard segLen >= 2, offset + segLen <= bytes.count else { break }
            if let cs = sofColorSpace(marker: marker, bytes: bytes, offset: offset, length: segLen) {
                return cs
            }
            offset += segLen
        }
        return "/DeviceRGB"
    }

    private static func sofColorSpace(marker: UInt8, bytes: [UInt8], offset: Int, length: Int) -> String? {
        let isSOF = (0xC0...0xC3).contains(marker) || (0xC5...0xC7).contains(marker)
            || (0xC9...0xCB).contains(marker) || (0xCD...0xCF).contains(marker)
        guard isSOF, length >= 8 else { return nil }
        switch bytes[offset + 7] {
        case 1: return "/DeviceGray"
        case 4: return "/DeviceCMYK"
        default: return "/DeviceRGB"
        }
    }
}
