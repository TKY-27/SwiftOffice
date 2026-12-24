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
    package static func render(_ pages: [OfficePage]) throws -> Data {
        guard !pages.isEmpty else {
            throw OfficeError.emptyDocument
        }
        for page in pages {
            guard page.size.width > .zero, page.size.height > .zero else {
                throw OfficeError.invalidPageSize
            }
        }

        var slideIDToIndex: [SlideID: Int] = [:]
        for (idx, page) in pages.enumerated() {
            if let pageID = page.pageID {
                slideIDToIndex[pageID] = idx
            }
        }

        var doc = PDFDocumentBuilder(pageCount: pages.count, slideIDToIndex: slideIDToIndex)
        for (index, page) in pages.enumerated() {
            let elements = try page.drawingElements()
            try doc.renderPage(
                index: index,
                elements: elements,
                size: page.size,
                theme: page.theme
            )
        }
        return doc.finalize()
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
        appendDecimal(intPart, into: &out)
        out.append(0x2E) // '.'
        var place = scale / 10
        while fraction != 0 {
            out.append(UInt8(0x30 + Int(fraction / place)))
            fraction %= place
            place /= 10
        }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    private static func appendDecimal(_ value: Int64, into out: inout [UInt8]) {
        if value == 0 {
            out.append(0x30)
            return
        }
        var n = value
        var start = out.count
        while n > 0 {
            out.append(UInt8(0x30 + Int(n % 10)))
            n /= 10
        }
        var end = out.count - 1
        while start < end {
            out.swapAt(start, end)
            start += 1
            end -= 1
        }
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

    func serialize(catalogID: Int) -> Data {
        let maxID = nextID - 1
        var out = Data()
        out.reserveCapacity(maxID * 256)
        out.append(contentsOf: "%PDF-1.4\n".utf8)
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

        let trailer = """
        trailer
        << /Size \(maxID + 1) /Root \(catalogID) 0 R >>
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
    private var pageHeights: [Double]
    private let slideIDToIndex: [SlideID: Int]

    private var imageCache: [String: PDFEmbeddedImageInfo] = [:]
    private var standardFontObjIDs: [String: Int] = [:]
    private var cidCJKFontObjID: Int?
    private var nextFallbackCode: UInt16 = 0
    private var fallbackCodeByUTF16: [[UInt16]: UInt16] = [:]
    private var fallbackEntriesByCode: [UInt16: PDFFallbackGlyphEntry] = [:]
    private var embeddedFaces: [String: SFNTFontFace] = [:]
    private var embeddedFontObjIDs: [String: Int] = [:]
    private var nextPDFCodeByFont: [String: UInt16] = [:]
    private var assignedPDFCodesByFont: [String: [PDFGlyphUsageKey: UInt16]] = [:]
    private var usedGlyphsByFont: [String: [UInt16: PDFGlyphUsageKey]] = [:]

    init(pageCount: Int, slideIDToIndex: [SlideID: Int]) {
        self.catalogID = store.reserveID()
        self.pagesTreeID = store.reserveID()
        var ids: [Int] = []
        ids.reserveCapacity(pageCount)
        for _ in 0..<pageCount {
            ids.append(store.reserveID())
        }
        self.pageObjIDs = ids
        self.pageHeights = [Double](repeating: 540.0, count: pageCount)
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
        pageHeights[index] = h

        var pageCtx = PDFPageContext(
            pageIndex: index,
            pageCount: pageObjIDs.count,
            pageWidth: w,
            pageHeight: h,
            theme: theme,
            pageObjIDs: pageObjIDs,
            slideIDToIndex: slideIDToIndex
        )
        pageCtx.beginPage()
        pageCtx.drawElements(elements, mapping: PDFFrameMapping(), doc: &self)
        pageCtx.endPage()

        let contentID = addCompressedStream(Data(pageCtx.commands.utf8))
        let resources = buildPageResourcesDict(pageCtx: pageCtx)
        let annotSection = buildAnnotationsEntry(annotations: pageCtx.annotations)
        let mediaBox = "[0 0 \(PDFNum.fmt(w)) \(PDFNum.fmt(h))]"
        let pageDict = "<< /Type /Page /Parent \(pagesTreeID) 0 R /MediaBox \(mediaBox) "
            + "/Resources << \(resources) >> "
            + "/Contents \(contentID) 0 R\(annotSection) >>"
        store.setObject(pageObjIDs[index], body: pageDict)
    }

    mutating func finalize() -> Data {
        // In the order of their first use, so that the same pages give the same file.
        for (fontKey, objID) in embeddedFontObjIDs.sorted(by: { $0.value < $1.value }) {
            guard let face = embeddedFaces[fontKey] else { continue }
            let glyphMap = usedGlyphsByFont[fontKey] ?? [:]
            PDFFontEmbedder.populateEmbeddedFontObject(
                face: face,
                type0ObjectID: objID,
                usedCodes: glyphMap,
                store: &store
            )
        }
        if let fallbackObjID = cidCJKFontObjID {
            PDFFontEmbedder.populateSyntheticFallbackFontObject(
                type0ObjectID: fallbackObjID,
                entriesByCode: fallbackEntriesByCode,
                store: &store
            )
        }

        let kids = pageObjIDs.map { "\($0) 0 R" }.joined(separator: " ")
        store.setObject(
            pagesTreeID,
            body: "<< /Type /Pages /Kids [ \(kids) ] /Count \(pageObjIDs.count) >>"
        )
        store.setObject(
            catalogID,
            body: "<< /Type /Catalog /Pages \(pagesTreeID) 0 R >>"
        )
        return store.serialize(catalogID: catalogID)
    }

    private mutating func addCompressedStream(_ raw: Data) -> Int {
        let compressed: Data
        let filterDict: String
        if let z = try? Compression.zlibCompress(raw) {
            compressed = z
            filterDict = "/Filter /FlateDecode "
        } else {
            compressed = raw
            filterDict = ""
        }
        return store.addObject("<< \(filterDict)/Length \(compressed.count) >>", stream: compressed)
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

    private mutating func buildAnnotationsEntry(annotations: [String]) -> String {
        guard !annotations.isEmpty else { return "" }
        let annotRefs = annotations.map { "\(store.addObject($0)) 0 R" }.joined(separator: " ")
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

    mutating func reserveFallbackCJKFont() -> Int {
        if let existing = cidCJKFontObjID { return existing }
        let id = store.reserveID()
        cidCJKFontObjID = id
        return id
    }

    mutating func allocateFallbackGlyphCode(utf16Units: [UInt16], width1000: Int) -> UInt16 {
        if let existing = fallbackCodeByUTF16[utf16Units] {
            return existing
        }
        let next = nextFallbackCode < 65_534 ? (nextFallbackCode + 1) : 65_534
        nextFallbackCode = next
        fallbackCodeByUTF16[utf16Units] = next
        fallbackEntriesByCode[next] = PDFFallbackGlyphEntry(
            utf16Units: utf16Units,
            width1000: max(250, min(2_000, width1000))
        )
        return next
    }

    mutating func reserveEmbeddedFont(key: String, face: SFNTFontFace) -> Int {
        if let existing = embeddedFontObjIDs[key] { return existing }
        let id = store.reserveID()
        embeddedFaces[key] = face
        embeddedFontObjIDs[key] = id
        return id
    }

    mutating func allocateEmbeddedGlyphCode(
        fontKey: String, glyphID: UInt16, utf16Units: [UInt16]
    ) -> UInt16 {
        let usage = PDFGlyphUsageKey(glyphID: glyphID, utf16Units: utf16Units)
        if let existing = assignedPDFCodesByFont[fontKey]?[usage] {
            return existing
        }
        let prev = nextPDFCodeByFont[fontKey] ?? 0
        let code = prev < 65_534 ? (prev + 1) : 65_534
        nextPDFCodeByFont[fontKey] = code
        assignedPDFCodesByFont[fontKey, default: [:]][usage] = code
        usedGlyphsByFont[fontKey, default: [:]][code] = usage
        return code
    }

    mutating func embedImage(_ asset: ImageAsset) -> PDFEmbeddedImageInfo? {
        let digest = asset.sha256Hex
        if let cached = imageCache[digest] { return cached }
        guard let meta = try? asset.metadata() else { return nil }

        let info: PDFEmbeddedImageInfo?
        switch meta.format {
        case .jpeg:
            info = embedJPEGStream(data: asset.data, meta: meta)
        case .png:
            info = embedPNGStream(data: asset.data)
        default:
            if let normalized = try? asset.normalizedForEmbedding(),
               normalized.metadata.format == .png || normalized.metadata.format == .jpeg {
                return embedImage(normalized.asset)
            }
            info = embedDecodedRGBASnapshot(data: asset.data)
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

    private mutating func embedDecodedRGBASnapshot(data: Data) -> PDFEmbeddedImageInfo? {
        guard let decoded = try? JPEGCodec.decodeToRGBA(data) else { return nil }
        return embedRawRGBAImage(width: decoded.width, height: decoded.height, rgba: decoded.rgba)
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
