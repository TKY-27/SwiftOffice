import Foundation
import SwiftOfficeCore

// MARK: - Cross-Platform Pure-Swift PDF 1.4 Vector Renderer

package enum PDFDrawing {
    package static func render(_ pages: [OfficePage]) throws -> Data {
        guard !pages.isEmpty else {
            throw OfficeExportError.emptyDocument
        }
        for page in pages {
            guard page.size.width > .zero, page.size.height > .zero else {
                throw OfficeExportError.invalidPageSize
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
        return try doc.finalize()
    }
}

// MARK: - 2D Affine Matrix (y-down -> PDF MediaBox y-up)

private struct PDFAffineMatrix: Sendable {
    var a: Double
    var b: Double
    var c: Double
    var d: Double
    var tx: Double
    var ty: Double

    static let identity = PDFAffineMatrix(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    /// Concatenates `local * self` matching PDF `a b c d e f cm` (pre-multiplication of CTM).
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
        let minX = min(min(p0.x, p1.x), min(p2.x, p3.x))
        let maxX = max(max(p0.x, p1.x), max(p2.x, p3.x))
        let minY = min(min(p0.y, p1.y), min(p2.y, p3.y))
        let maxY = max(max(p0.y, p1.y), max(p2.y, p3.y))
        return (minX, minY, maxX, maxY)
    }
}

private struct PDFFrameMapping {
    var offsetX: Double = 0
    var offsetY: Double = 0
    var scaleX: Double = 1
    var scaleY: Double = 1

    func rect(_ frame: SlideFrame) -> ResolvedRect {
        ResolvedRect(
            x: offsetX + frame.x.points * scaleX,
            y: offsetY + frame.y.points * scaleY,
            width: max(0, frame.width.points * scaleX),
            height: max(0, frame.height.points * scaleY)
        )
    }
}

// MARK: - Low-Level PDF 1.4 Object Table & Number Formatting

private enum PDFNum {
    static func fmt(_ value: Double, precision: Int = 3) -> String {
        guard value.isFinite else { return "0" }
        var scale = 1.0
        for _ in 0..<max(0, min(precision, 6)) { scale *= 10.0 }
        let rounded = (value * scale).rounded() / scale
        if abs(rounded) < 1e-7 { return "0" }
        if rounded == rounded.rounded(), abs(rounded) < 1e15 {
            return String(Int64(rounded))
        }
        var s = String(format: "%.\(precision)f", rounded)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) {
            let last = s.removeLast()
            if last == "." { break }
        }
        return s == "-0" ? "0" : s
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

private struct PDFObjectStore {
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
                let line: String
                if off > 0 {
                    line = String(format: "%010d 00000 n \n", off)
                } else {
                    line = "0000000000 65535 f \n"
                }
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

// MARK: - Document & Page Builder

private struct PDFEmbeddedImageInfo {
    let objectID: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let exifOrientation: Int
}

private struct PDFStandardFontKey: Hashable {
    let baseFont: String
}

private struct PDFDocumentBuilder {
    private var store = PDFObjectStore()
    private let catalogID: Int
    private let pagesTreeID: Int
    private let pageObjIDs: [Int]
    private var pageHeights: [Double]
    private let slideIDToIndex: [SlideID: Int]

    private var imageCache: [String: PDFEmbeddedImageInfo] = [:]
    private var standardFontObjIDs: [PDFStandardFontKey: Int] = [:]
    private var cidCJKFontObjID: Int?
    private var usedTrueTypeGlyphs: [Int: [UInt16: [UInt16]]] = [:]
    private var trueTypeFontObjIDs: [Int: Int] = [:]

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
        elements: [SlideElement],
        size: SlideSize,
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

        let rawContent = Data(pageCtx.commands.utf8)
        let compressedContent: Data
        let filterDict: String
        if let z = try? Compression.zlibCompress(rawContent) {
            compressedContent = z
            filterDict = "/Filter /FlateDecode "
        } else {
            compressedContent = rawContent
            filterDict = ""
        }
        let contentID = store.addObject(
            "<< \(filterDict)/Length \(compressedContent.count) >>",
            stream: compressedContent
        )

        var resParts: [String] = []
        if !pageCtx.extGStates.isEmpty {
            let entries = pageCtx.extGStates.sorted { $0.value.name < $1.value.name }.map { key, info in
                let objID = store.addObject(
                    "<< /Type /ExtGState /ca \(PDFNum.fmt(Double(key.fillPermille) / 1000.0)) "
                        + "/CA \(PDFNum.fmt(Double(key.strokePermille) / 1000.0)) >>"
                )
                return "/\(info.name) \(objID) 0 R"
            }.joined(separator: " ")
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

        let annotSection: String
        if pageCtx.annotations.isEmpty {
            annotSection = ""
        } else {
            let annotRefs = pageCtx.annotations.map { annotDict -> String in
                let id = store.addObject(annotDict)
                return "\(id) 0 R"
            }.joined(separator: " ")
            annotSection = " /Annots [ \(annotRefs) ]"
        }

        let mediaBox = "[ 0 0 \(PDFNum.fmt(w)) \(PDFNum.fmt(h)) ]"
        let pageDict = "<< /Type /Page /Parent \(pagesTreeID) 0 R /MediaBox \(mediaBox) "
            + "/Resources << \(resParts.joined(separator: " ")) >> "
            + "/Contents \(contentID) 0 R\(annotSection) >>"
        store.setObject(pageObjIDs[index], body: pageDict)
    }

    mutating func finalize() throws -> Data {
        // Materialize embedded TrueType /Type0 fonts now that all glyph usages are collected
        for (faceIdx, objID) in trueTypeFontObjIDs {
            let glyphMap = usedTrueTypeGlyphs[faceIdx] ?? [:]
            try PDFSystemFontRegistry.shared.populateTrueTypeFontObject(
                faceIndex: faceIdx,
                type0ObjectID: objID,
                usedGlyphs: glyphMap,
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

    // MARK: Shared Resource Registration

    mutating func registerShading(_ dict: String) -> Int {
        store.addObject(dict)
    }

    mutating func registerFunction(_ dict: String) -> Int {
        store.addObject(dict)
    }

    mutating func registerStandard14Font(baseFont: String) -> Int {
        let key = PDFStandardFontKey(baseFont: baseFont)
        if let existing = standardFontObjIDs[key] {
            return existing
        }
        let id = store.addObject(
            "<< /Type /Font /Subtype /Type1 /BaseFont /\(baseFont) /Encoding /WinAnsiEncoding >>"
        )
        standardFontObjIDs[key] = id
        return id
    }

    mutating func registerFallbackCJKFont() -> Int {
        if let existing = cidCJKFontObjID {
            return existing
        }
        let fdID = store.addObject(
            "<< /Type /FontDescriptor /FontName /HeiseiKakuGo-W5 /Flags 4 "
                + "/FontBBox [ -100 -250 1000 900 ] /ItalicAngle 0 /Ascent 880 "
                + "/Descent -120 /CapHeight 740 /StemV 80 >>"
        )
        let cidID = store.addObject(
            "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiKakuGo-W5 "
                + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> "
                + "/FontDescriptor \(fdID) 0 R /DW 1000 /W [ 32 126 500 ] >>"
        )
        let type0ID = store.addObject(
            "<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiKakuGo-W5 "
                + "/Encoding /UniJIS-UTF16-H /DescendantFonts [ \(cidID) 0 R ] >>"
        )
        cidCJKFontObjID = type0ID
        return type0ID
    }

    mutating func reserveTrueTypeFont(faceIndex: Int) -> Int {
        if let existing = trueTypeFontObjIDs[faceIndex] {
            return existing
        }
        let id = store.reserveID()
        trueTypeFontObjIDs[faceIndex] = id
        return id
    }

    mutating func recordTrueTypeGlyph(faceIndex: Int, glyphID: UInt16, utf16Units: [UInt16]) {
        if usedTrueTypeGlyphs[faceIndex]?[glyphID] == nil {
            usedTrueTypeGlyphs[faceIndex, default: [:]][glyphID] = utf16Units
        }
    }

    mutating func embedImage(_ asset: ImageAsset) -> PDFEmbeddedImageInfo? {
        let digest = asset.sha256Hex
        if let cached = imageCache[digest] {
            return cached
        }
        guard let meta = try? asset.inspectMetadata() else {
            return nil
        }

        switch meta.format {
        case .jpeg:
            let colorSpace = Self.jpegColorSpace(in: asset.data)
            let decodeEntry = colorSpace == "/DeviceCMYK" ? "/Decode [1 0 1 0 1 0 1 0] " : ""
            let dict = "<< /Type /XObject /Subtype /Image "
                + "/Width \(meta.pixelWidth) /Height \(meta.pixelHeight) "
                + "/ColorSpace \(colorSpace) /BitsPerComponent 8 "
                + "\(decodeEntry)/Filter /DCTDecode /Length \(asset.data.count) >>"
            let objID = store.addObject(dict, stream: asset.data)
            let info = PDFEmbeddedImageInfo(
                objectID: objID,
                pixelWidth: meta.pixelWidth,
                pixelHeight: meta.pixelHeight,
                exifOrientation: meta.exifOrientation
            )
            imageCache[digest] = info
            return info

        case .png:
            guard let decoded = try? PNGCodec.decode(asset.data),
                  let compressedColor = try? Compression.zlibCompress(decoded.colorData)
            else {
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
            let info = PDFEmbeddedImageInfo(
                objectID: objID,
                pixelWidth: decoded.width,
                pixelHeight: decoded.height,
                exifOrientation: 1
            )
            imageCache[digest] = info
            return info

        default:
            if let normalized = try? asset.normalizedForEmbedding(),
               normalized.metadata.format == .png || normalized.metadata.format == .jpeg {
                return embedImage(normalized.asset)
            }
            return nil
        }
    }

    private static func jpegColorSpace(in data: Data) -> String {
        let bytes = [UInt8](data)
        var offset = 2
        while offset + 4 < bytes.count {
            guard bytes[offset] == 0xFF else { break }
            while offset < bytes.count && bytes[offset] == 0xFF { offset += 1 }
            guard offset < bytes.count else { break }
            let marker = bytes[offset]
            offset += 1
            if marker == 0xD9 || marker == 0xDA || marker == 0x00 { break }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }
            guard offset + 2 <= bytes.count else { break }
            let segLen = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            guard segLen >= 2, offset + segLen <= bytes.count else { break }
            switch marker {
            case 0xC0...0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
                if segLen >= 8 {
                    let components = bytes[offset + 7]
                    if components == 1 { return "/DeviceGray" }
                    if components == 4 { return "/DeviceCMYK" }
                    return "/DeviceRGB"
                }
            default:
                break
            }
            offset += segLen
        }
        return "/DeviceRGB"
    }
}

// MARK: - Per-Page Content Stream & Graphics State Context

private struct PDFAlphaKey: Hashable {
    let fillPermille: Int
    let strokePermille: Int
}

private struct PDFExtGStateInfo {
    let name: String
}

private struct PDFShadingRef {
    let name: String
    let objectID: Int
}

private struct PDFPageContext {
    let pageIndex: Int
    let pageCount: Int
    let pageWidth: Double
    let pageHeight: Double
    let theme: Theme
    let pageObjIDs: [Int]
    let slideIDToIndex: [SlideID: Int]

    var commands = ""
    var ctmStack: [PDFAffineMatrix] = []
    var currentCTM: PDFAffineMatrix = .identity
    var currentAlpha = PDFAlphaKey(fillPermille: 1_000, strokePermille: 1_000)
    var alphaStack: [PDFAlphaKey] = []

    var extGStates: [PDFAlphaKey: PDFExtGStateInfo] = [:]
    var shadings: [PDFShadingRef] = []
    var xObjects: [String: Int] = [:]
    var xObjectByObjID: [Int: String] = [:]
    var fonts: [String: Int] = [:]
    var fontByObjID: [Int: String] = [:]
    var annotations: [String] = []

    mutating func beginPage() {
        commands.reserveCapacity(8_192)
        commands += "q\n"
        // Flip root coordinate system to y-down slide points (origin at top-left)
        let flip = PDFAffineMatrix(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: pageHeight)
        concatCTM(flip)
        commands += "1 J 1 j\n"
    }

    mutating func endPage() {
        commands += "Q\n"
    }

    mutating func saveState() {
        ctmStack.append(currentCTM)
        alphaStack.append(currentAlpha)
        commands += "q\n"
    }

    mutating func restoreState() {
        if let m = ctmStack.popLast() { currentCTM = m }
        if let a = alphaStack.popLast() { currentAlpha = a }
        commands += "Q\n"
    }

    mutating func concatCTM(_ m: PDFAffineMatrix) {
        currentCTM = currentCTM.concatenating(m)
        commands += "\(PDFNum.fmt(m.a, precision: 5)) \(PDFNum.fmt(m.b, precision: 5)) "
            + "\(PDFNum.fmt(m.c, precision: 5)) \(PDFNum.fmt(m.d, precision: 5)) "
            + "\(PDFNum.fmt(m.tx)) \(PDFNum.fmt(m.ty)) cm\n"
    }

    mutating func withTransform(
        around rect: ResolvedRect,
        rotationDegrees: Double,
        flipH: Bool = false,
        flipV: Bool = false,
        _ body: (inout PDFPageContext) -> Void
    ) {
        let hasTransform = rotationDegrees != 0 || flipH || flipV
        if !hasTransform {
            body(&self)
            return
        }
        saveState()
        let cx = rect.x + rect.width * 0.5
        let cy = rect.y + rect.height * 0.5
        let step1 = PDFAffineMatrix.translation(cx, cy)
        let step2 = rotationDegrees != 0 ? PDFAffineMatrix.rotation(rotationDegrees * .pi / 180.0) : .identity
        let step3 = (flipH || flipV) ? PDFAffineMatrix.scale(flipH ? -1 : 1, flipV ? -1 : 1) : .identity
        let step4 = PDFAffineMatrix.translation(-cx, -cy)
        let combined = step1.concatenating(step2).concatenating(step3).concatenating(step4)
        concatCTM(combined)
        body(&self)
        restoreState()
    }

    mutating func setAlpha(fill fillAlpha: Double, stroke strokeAlpha: Double) {
        let fp = min(max(Int((fillAlpha * 1000.0).rounded()), 0), 1000)
        let sp = min(max(Int((strokeAlpha * 1000.0).rounded()), 0), 1000)
        let key = PDFAlphaKey(fillPermille: fp, strokePermille: sp)
        guard key != currentAlpha else { return }
        currentAlpha = key
        let info: PDFExtGStateInfo
        if let existing = extGStates[key] {
            info = existing
        } else {
            let created = PDFExtGStateInfo(name: "GS\(extGStates.count + 1)")
            extGStates[key] = created
            info = created
        }
        commands += "/\(info.name) gs\n"
    }

    mutating func setFillRGB(_ r: Double, _ g: Double, _ b: Double) {
        commands += "\(PDFNum.fmt(r)) \(PDFNum.fmt(g)) \(PDFNum.fmt(b)) rg\n"
    }

    mutating func setStrokeRGB(_ r: Double, _ g: Double, _ b: Double) {
        commands += "\(PDFNum.fmt(r)) \(PDFNum.fmt(g)) \(PDFNum.fmt(b)) RG\n"
    }

    mutating func xObjectName(for objectID: Int) -> String {
        if let existing = xObjectByObjID[objectID] {
            return existing
        }
        let name = "Im\(xObjects.count + 1)"
        xObjects[name] = objectID
        xObjectByObjID[objectID] = name
        return name
    }

    mutating func fontResourceName(for objectID: Int) -> String {
        if let existing = fontByObjID[objectID] {
            return existing
        }
        let name = "F\(fonts.count + 1)"
        fonts[name] = objectID
        fontByObjID[objectID] = name
        return name
    }

    // MARK: Element Dispatch

    mutating func drawElements(
        _ elements: [SlideElement],
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        for element in elements {
            switch element {
            case .textBox(let box):
                drawTextBox(box, mapping: mapping, doc: &doc)
            case .shape(let shape):
                drawShape(shape, mapping: mapping, doc: &doc)
            case .picture(let picture):
                drawPicture(picture, mapping: mapping, doc: &doc)
            case .connector(let connector):
                drawConnector(connector, mapping: mapping)
            case .group(let group):
                drawGroup(group, mapping: mapping, doc: &doc)
            case .table, .chart, .preserved:
                continue
            }
        }
    }

    private mutating func drawTextBox(
        _ box: TextBox,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(box.frame)
        let usesMajor = box.placeholder?.type == "title" || box.placeholder?.type == "ctrTitle"
        withTransform(around: rect, rotationDegrees: box.rotation.degrees) { ctx in
            let rectSubpath = Self.rectSubpath(width: rect.width, height: rect.height)
            ctx.paintSubpaths(
                [rectSubpath],
                in: rect,
                fill: box.fill,
                stroke: box.stroke,
                shadow: nil,
                doc: &doc
            )
            ctx.recordHyperlink(box.hyperlink, localRect: rect)
            ctx.drawTextBody(box.text, in: rect, usesMajorFont: usesMajor, doc: &doc)
        }
    }

    private mutating func drawShape(
        _ shape: AutoShape,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(shape.frame)
        let rotation = shape.rotation.degrees
        let adjOverrides = Dictionary(uniqueKeysWithValues: shape.adjustments.map { ($0.key, Double($0.value)) })

        if shape.customGeometry == nil && shape.geometry == .line {
            if let stroke = shape.stroke {
                withTransform(around: rect, rotationDegrees: rotation) { ctx in
                    ctx.strokeConnector(
                        preset: "line",
                        in: rect,
                        flipH: shape.isFlippedHorizontally,
                        flipV: shape.isFlippedVertically,
                        adjustments: shape.adjustments,
                        stroke: stroke
                    )
                    ctx.recordHyperlink(shape.hyperlink, localRect: rect)
                }
            }
        } else {
            let subpaths: [ResolvedSubpath]
            if let customGeom = shape.customGeometry {
                subpaths = customGeom.resolve(width: rect.width, height: rect.height, adjustOverrides: adjOverrides)
            } else if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
                subpaths = preset.resolveSubpaths(width: rect.width, height: rect.height, adjustValues: adjOverrides)
            } else {
                subpaths = [Self.rectSubpath(width: rect.width, height: rect.height)]
            }
            withTransform(
                around: rect,
                rotationDegrees: rotation,
                flipH: shape.isFlippedHorizontally,
                flipV: shape.isFlippedVertically
            ) { ctx in
                ctx.paintSubpaths(
                    subpaths,
                    in: rect,
                    fill: shape.fill,
                    stroke: shape.stroke,
                    shadow: shape.shadow,
                    doc: &doc
                )
                ctx.recordHyperlink(shape.hyperlink, localRect: rect)
            }
        }

        guard let body = shape.text else { return }
        let localTR: ResolvedRect
        if let customGeom = shape.customGeometry {
            localTR = customGeom.resolveTextRect(width: rect.width, height: rect.height, adjustOverrides: adjOverrides)
        } else if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            localTR = preset.resolveTextRect(width: rect.width, height: rect.height, adjustValues: adjOverrides)
        } else {
            localTR = ResolvedRect(x: 0, y: 0, width: rect.width, height: rect.height)
        }
        let textRect = ResolvedRect(
            x: rect.x + localTR.x,
            y: rect.y + localTR.y,
            width: localTR.width,
            height: localTR.height
        )
        let usesMajor = shape.placeholder?.type == "title" || shape.placeholder?.type == "ctrTitle"
        withTransform(
            around: rect,
            rotationDegrees: rotation + (shape.isFlippedVertically ? 180.0 : 0.0)
        ) { ctx in
            ctx.drawTextBody(body, in: textRect, usesMajorFont: usesMajor, doc: &doc)
        }
    }

    private mutating func drawConnector(_ connector: Connector, mapping: PDFFrameMapping) {
        let rect = mapping.rect(connector.frame)
        withTransform(around: rect, rotationDegrees: connector.rotation.degrees) { ctx in
            ctx.strokeConnector(
                preset: connector.presetGeometry,
                in: rect,
                flipH: connector.isFlippedHorizontally,
                flipV: connector.isFlippedVertically,
                adjustments: connector.adjustments,
                stroke: connector.stroke
            )
        }
    }

    private mutating func drawGroup(
        _ group: ShapeGroup,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        let rect = mapping.rect(group.frame)
        let child = group.childCoordinateFrame ?? group.frame
        var inner = PDFFrameMapping()
        inner.scaleX = child.width.points > 0 ? rect.width / child.width.points : 1
        inner.scaleY = child.height.points > 0 ? rect.height / child.height.points : 1
        inner.offsetX = rect.x - child.x.points * inner.scaleX
        inner.offsetY = rect.y - child.y.points * inner.scaleY
        withTransform(
            around: rect,
            rotationDegrees: group.rotation.degrees,
            flipH: group.isFlippedHorizontally,
            flipV: group.isFlippedVertically
        ) { ctx in
            ctx.drawElements(group.elements, mapping: inner, doc: &doc)
        }
    }

    private mutating func drawPicture(
        _ picture: Picture,
        mapping: PDFFrameMapping,
        doc: inout PDFDocumentBuilder
    ) {
        guard let meta = try? picture.image.inspectMetadata() else {
            drawMissingImagePlaceholder(mapping.rect(picture.frame), rotation: picture.rotation.degrees)
            return
        }
        let rotated = (5...8).contains(meta.exifOrientation)
        let oriented = rotated
            ? (width: meta.pixelHeight, height: meta.pixelWidth)
            : (width: meta.pixelWidth, height: meta.pixelHeight)
        let placement = ImageAsset.computePlacement(
            imageSize: oriented,
            dpi: (x: meta.dpiX, y: meta.dpiY),
            targetFrame: picture.frame,
            placement: picture.placement,
            manualCrop: picture.crop
        )
        let rect = mapping.rect(placement.frame)
        guard rect.width > 0, rect.height > 0 else { return }
        guard let embedded = doc.embedImage(picture.image) else {
            drawMissingImagePlaceholder(rect, rotation: picture.rotation.degrees)
            return
        }

        let maskSubpaths: [ResolvedSubpath]
        if let preset = DrawingMLPresetShape(rawValue: picture.maskGeometry.ooxmlName) {
            maskSubpaths = preset.resolveSubpaths(width: rect.width, height: rect.height)
        } else {
            maskSubpaths = [Self.rectSubpath(width: rect.width, height: rect.height)]
        }

        let opacity = min(max(picture.opacityPercent / 100.0, 0.0), 1.0)
        withTransform(around: rect, rotationDegrees: picture.rotation.degrees) { ctx in
            if let shadow = picture.shadow {
                ctx.drawShadowPass(subpaths: maskSubpaths, in: rect, shadow: shadow, opacityScale: opacity)
            }
            ctx.saveState()
            ctx.setAlpha(fill: opacity, stroke: opacity)
            ctx.appendSubpaths(maskSubpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
            ctx.commands += "W* n\n"
            ctx.drawEmbeddedImage(embedded, in: rect, crop: placement.crop, opacity: opacity)
            ctx.restoreState()

            if let stroke = picture.stroke {
                ctx.strokeSubpaths(maskSubpaths, in: rect, stroke: stroke, opacityScale: opacity)
            }
            ctx.recordHyperlink(picture.hyperlink, localRect: rect)
        }
    }

    private mutating func drawMissingImagePlaceholder(_ rect: ResolvedRect, rotation: Double) {
        guard rect.width > 0, rect.height > 0 else { return }
        withTransform(around: rect, rotationDegrees: rotation) { ctx in
            ctx.saveState()
            ctx.setAlpha(fill: 1.0, stroke: 1.0)
            ctx.setFillRGB(0.9, 0.9, 0.9)
            ctx.setStrokeRGB(0.6, 0.6, 0.6)
            ctx.commands += "1 w [] 0 d\n"
            ctx.commands += "\(PDFNum.fmt(rect.x)) \(PDFNum.fmt(rect.y)) "
                + "\(PDFNum.fmt(rect.width)) \(PDFNum.fmt(rect.height)) re B\n"
            ctx.restoreState()
        }
    }

    // MARK: Path Painting, Gradients, Shadows & Strokes

    private static func rectSubpath(width w: Double, height h: Double) -> ResolvedSubpath {
        ResolvedSubpath(operations: [
            .moveTo(ResolvedPoint(x: 0, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: h)),
            .lineTo(ResolvedPoint(x: 0, y: h)),
            .close
        ])
    }

    private static func adjustedFill(_ fill: FillStyle, mode: PathFillMode) -> FillStyle {
        switch mode {
        case .none: return .none
        case .norm: return fill
        case .lighten, .lightenLess, .darken, .darkenLess:
            guard case .solid(let base) = fill else { return fill }
            switch mode {
            case .lighten: return .solid(base.tinted(60))
            case .lightenLess: return .solid(base.tinted(80))
            case .darken: return .solid(base.shaded(60))
            case .darkenLess: return .solid(base.shaded(80))
            default: return fill
            }
        }
    }

    private mutating func paintSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: ResolvedRect,
        fill: FillStyle,
        stroke: StrokeStyle?,
        shadow: ShadowStyle?,
        doc: inout PDFDocumentBuilder
    ) {
        guard !subpaths.isEmpty, fill != .none || stroke != nil else { return }
        if let shadow, fill != .none || stroke != nil {
            drawShadowPass(subpaths: subpaths, in: rect, shadow: shadow, opacityScale: 1.0)
        }
        for sp in subpaths where sp.fillMode != .none {
            let spFill = Self.adjustedFill(fill, mode: sp.fillMode)
            if spFill != .none {
                fillSubpath(sp, in: rect, fill: spFill, doc: &doc)
            }
        }
        if let stroke {
            strokeSubpaths(subpaths, in: rect, stroke: stroke, opacityScale: 1.0)
        }
    }

    private mutating func drawShadowPass(
        subpaths: [ResolvedSubpath],
        in rect: ResolvedRect,
        shadow: ShadowStyle,
        opacityScale: Double
    ) {
        let rad = shadow.angleDegrees * .pi / 180.0
        let dist = shadow.distance.points
        let dx = dist * cos(rad)
        let dy = dist * sin(rad)
        let c = theme.resolveRGBA(shadow.color)
        let baseAlpha = min(max(c.alpha * (shadow.opacityPercent / 100.0) * opacityScale, 0.0), 1.0)
        guard baseAlpha > 0.005 else { return }

        let blur = shadow.blurRadius.points
        let passes: [(spread: Double, alpha: Double)]
        if blur > 1.5 {
            passes = [(spread: blur * 0.45, alpha: baseAlpha * 0.35), (spread: 0.0, alpha: baseAlpha * 0.65)]
        } else {
            passes = [(spread: 0.0, alpha: baseAlpha)]
        }

        for pass in passes {
            saveState()
            setAlpha(fill: pass.alpha, stroke: pass.alpha)
            setFillRGB(c.red, c.green, c.blue)
            let sx = rect.width > 1 ? (rect.width + pass.spread * 2) / rect.width : 1.0
            let sy = rect.height > 1 ? (rect.height + pass.spread * 2) / rect.height : 1.0
            let cx = rect.x + rect.width * 0.5
            let cy = rect.y + rect.height * 0.5
            let m = PDFAffineMatrix.translation(cx + dx, cy + dy)
                .concatenating(.scale(sx, sy))
                .concatenating(.translation(-cx, -cy))
            concatCTM(m)
            appendSubpaths(subpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
            commands += "f*\n"
            restoreState()
        }
    }

    private mutating func fillSubpath(
        _ subpath: ResolvedSubpath,
        in rect: ResolvedRect,
        fill: FillStyle,
        doc: inout PDFDocumentBuilder
    ) {
        guard !subpath.operations.isEmpty else { return }
        switch fill {
        case .none:
            return

        case .solid(let slideColor):
            let rgba = theme.resolveRGBA(slideColor)
            guard rgba.alpha > 0 else { return }
            saveState()
            setAlpha(fill: rgba.alpha, stroke: currentAlpha.strokePermille == 1000 ? 1.0 : rgba.alpha)
            setFillRGB(rgba.red, rgba.green, rgba.blue)
            appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
            commands += "f*\n"
            restoreState()

        case .linearGradient(let stops, let angle):
            guard let (shName, avgAlpha) = buildLinearShading(stops: stops, angle: angle, in: rect, doc: &doc) else {
                return
            }
            saveState()
            setAlpha(fill: avgAlpha, stroke: avgAlpha)
            appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
            commands += "W* n /\(shName) sh\n"
            restoreState()

        case .radialGradient(let stops, let centerX, let centerY):
            guard let (shName, avgAlpha) = buildRadialShading(
                stops: stops,
                centerX: centerX,
                centerY: centerY,
                in: rect,
                doc: &doc
            ) else {
                return
            }
            saveState()
            setAlpha(fill: avgAlpha, stroke: avgAlpha)
            appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
            commands += "W* n /\(shName) sh\n"
            restoreState()

        case .picture(let asset, let crop):
            guard rect.width > 0, rect.height > 0,
                  let embedded = doc.embedImage(asset) else { return }
            saveState()
            appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
            commands += "W* n\n"
            drawEmbeddedImage(embedded, in: rect, crop: crop, opacity: 1.0)
            restoreState()
        }
    }

    private mutating func buildGradientFunction(
        stops: [GradientStop],
        doc: inout PDFDocumentBuilder
    ) -> (funcID: Int, avgAlpha: Double)? {
        var sorted = stops.sorted { $0.position < $1.position }
        guard let first = sorted.first else { return nil }
        if sorted.count == 1 {
            sorted.append(GradientStop(position: 1.0, color: first.color))
        }
        // Clamp positions monotonically to [0, 1]
        for idx in sorted.indices {
            sorted[idx].position = min(max(sorted[idx].position, 0.0), 1.0)
            if idx > 0 && sorted[idx].position < sorted[idx - 1].position {
                sorted[idx].position = sorted[idx - 1].position
            }
        }
        if sorted[0].position > 0.0 {
            sorted.insert(GradientStop(position: 0.0, color: sorted[0].color), at: 0)
        }
        if let last = sorted.last, last.position < 1.0 {
            sorted.append(GradientStop(position: 1.0, color: last.color))
        }

        let resolvedColors = sorted.map { theme.resolveRGBA($0.color) }
        let avgAlpha = resolvedColors.reduce(0.0) { $0 + $1.alpha } / Double(resolvedColors.count)

        if sorted.count == 2 {
            let c0 = resolvedColors[0]
            let c1 = resolvedColors[1]
            let fnDict = "<< /FunctionType 2 /Domain [ 0 1 ] "
                + "/C0 [ \(PDFNum.fmt(c0.red)) \(PDFNum.fmt(c0.green)) \(PDFNum.fmt(c0.blue)) ] "
                + "/C1 [ \(PDFNum.fmt(c1.red)) \(PDFNum.fmt(c1.green)) \(PDFNum.fmt(c1.blue)) ] /N 1 >>"
            return (doc.registerFunction(fnDict), avgAlpha)
        }

        var subFuncIDs: [Int] = []
        var bounds: [String] = []
        var encodes: [String] = []
        for idx in 0..<(sorted.count - 1) {
            let c0 = resolvedColors[idx]
            let c1 = resolvedColors[idx + 1]
            let subDict = "<< /FunctionType 2 /Domain [ 0 1 ] "
                + "/C0 [ \(PDFNum.fmt(c0.red)) \(PDFNum.fmt(c0.green)) \(PDFNum.fmt(c0.blue)) ] "
                + "/C1 [ \(PDFNum.fmt(c1.red)) \(PDFNum.fmt(c1.green)) \(PDFNum.fmt(c1.blue)) ] /N 1 >>"
            subFuncIDs.append(doc.registerFunction(subDict))
            encodes.append("0 1")
            if idx < sorted.count - 2 {
                let b = min(max(sorted[idx + 1].position, 0.0001), 0.9999)
                bounds.append(PDFNum.fmt(b, precision: 4))
            }
        }

        let funcsStr = subFuncIDs.map { "\($0) 0 R" }.joined(separator: " ")
        let stitchDict = "<< /FunctionType 3 /Domain [ 0 1 ] "
            + "/Functions [ \(funcsStr) ] "
            + "/Bounds [ \(bounds.joined(separator: " ")) ] "
            + "/Encode [ \(encodes.joined(separator: " ")) ] >>"
        return (doc.registerFunction(stitchDict), avgAlpha)
    }

    private mutating func buildLinearShading(
        stops: [GradientStop],
        angle: Double,
        in rect: ResolvedRect,
        doc: inout PDFDocumentBuilder
    ) -> (name: String, alpha: Double)? {
        guard let (fnID, alpha) = buildGradientFunction(stops: stops, doc: &doc) else { return nil }
        let rad = angle * .pi / 180.0
        let dx = cos(rad)
        let dy = sin(rad)
        let half = (abs(rect.width * dx) + abs(rect.height * dy)) * 0.5
        let midX = rect.x + rect.width * 0.5
        let midY = rect.y + rect.height * 0.5
        let x0 = midX - dx * half
        let y0 = midY - dy * half
        let x1 = midX + dx * half
        let y1 = midY + dy * half

        let shDict = "<< /ShadingType 2 /ColorSpace /DeviceRGB "
            + "/Coords [ \(PDFNum.fmt(x0)) \(PDFNum.fmt(y0)) \(PDFNum.fmt(x1)) \(PDFNum.fmt(y1)) ] "
            + "/Function \(fnID) 0 R /Extend [ true true ] >>"
        let shID = doc.registerShading(shDict)
        let name = "Sh\(shadings.count + 1)"
        shadings.append(PDFShadingRef(name: name, objectID: shID))
        return (name, alpha)
    }

    private mutating func buildRadialShading(
        stops: [GradientStop],
        centerX: Double,
        centerY: Double,
        in rect: ResolvedRect,
        doc: inout PDFDocumentBuilder
    ) -> (name: String, alpha: Double)? {
        guard let (fnID, alpha) = buildGradientFunction(stops: stops, doc: &doc) else { return nil }
        let cx = rect.x + rect.width * min(max(centerX, 0.0), 1.0)
        let cy = rect.y + rect.height * min(max(centerY, 0.0), 1.0)
        let maxDX = max(abs(cx - rect.x), abs(rect.x + rect.width - cx))
        let maxDY = max(abs(cy - rect.y), abs(rect.y + rect.height - cy))
        let r = max(1.0, hypot(maxDX, maxDY))

        let shDict = "<< /ShadingType 3 /ColorSpace /DeviceRGB "
            + "/Coords [ \(PDFNum.fmt(cx)) \(PDFNum.fmt(cy)) 0 \(PDFNum.fmt(cx)) \(PDFNum.fmt(cy)) \(PDFNum.fmt(r)) ] "
            + "/Function \(fnID) 0 R /Extend [ true true ] >>"
        let shID = doc.registerShading(shDict)
        let name = "Sh\(shadings.count + 1)"
        shadings.append(PDFShadingRef(name: name, objectID: shID))
        return (name, alpha)
    }

    private mutating func strokeSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: ResolvedRect,
        stroke: StrokeStyle,
        opacityScale: Double
    ) {
        let stroked = subpaths.filter(\.stroke)
        guard !stroked.isEmpty else { return }
        let rgba = theme.resolveRGBA(stroke.color)
        let alpha = min(max(rgba.alpha * opacityScale, 0.0), 1.0)
        guard alpha > 0 else { return }

        let lineWidth = max(stroke.width.points, 0.25)
        saveState()
        setAlpha(fill: alpha, stroke: alpha)
        setStrokeRGB(rgba.red, rgba.green, rgba.blue)
        applyDashAndWidth(lineWidth: lineWidth, dash: stroke.dash)
        for sp in stroked where !sp.operations.isEmpty {
            appendOperations(sp.operations, offsetX: rect.x, offsetY: rect.y)
        }
        commands += "S\n"
        restoreState()
    }

    private mutating func applyDashAndWidth(lineWidth: Double, dash: LineDash) {
        let pattern: [Double]
        switch dash {
        case .solid: pattern = []
        case .dot: pattern = [1, 3]
        case .dash: pattern = [4, 3]
        case .lgDash: pattern = [8, 3]
        case .dashDot: pattern = [4, 3, 1, 3]
        case .lgDashDot: pattern = [8, 3, 1, 3]
        case .lgDashDotDot: pattern = [8, 3, 1, 3, 1, 3]
        case .sysDot: pattern = [1, 1]
        case .sysDash: pattern = [3, 1]
        }
        let dashStr = pattern.map { PDFNum.fmt($0 * lineWidth) }.joined(separator: " ")
        commands += "\(PDFNum.fmt(lineWidth)) w [ \(dashStr) ] 0 d 0 J 1 j\n"
    }

    private mutating func strokeConnector(
        preset: String,
        in rect: ResolvedRect,
        flipH: Bool,
        flipV: Bool,
        adjustments: [String: Int],
        stroke: StrokeStyle
    ) {
        let rgba = theme.resolveRGBA(stroke.color)
        guard rgba.alpha > 0 else { return }
        let lineWidth = max(stroke.width.points, 0.25)
        let resolved = DrawingMLConnectorGeometry.resolve(
            preset: preset,
            width: rect.width,
            height: rect.height,
            flipH: flipH,
            flipV: flipV,
            adjustments: adjustments,
            strokeWidth: lineWidth,
            headArrow: stroke.headArrow,
            tailArrow: stroke.tailArrow
        )

        saveState()
        setAlpha(fill: rgba.alpha, stroke: rgba.alpha)
        setStrokeRGB(rgba.red, rgba.green, rgba.blue)
        setFillRGB(rgba.red, rgba.green, rgba.blue)
        applyDashAndWidth(lineWidth: lineWidth, dash: stroke.dash)
        appendOperations(resolved.lineOperations, offsetX: rect.x, offsetY: rect.y)
        commands += "S\n"

        if resolved.headArrow != nil || resolved.tailArrow != nil {
            commands += "[ ] 0 d\n"
            for arrow in [resolved.headArrow, resolved.tailArrow].compactMap({ $0 }) {
                appendOperations(arrow.operations, offsetX: rect.x, offsetY: rect.y)
                commands += arrow.isFilled ? "f\n" : "S\n"
            }
        }
        restoreState()
    }

    private mutating func appendSubpaths(
        _ subpaths: [ResolvedSubpath],
        offsetX: Double,
        offsetY: Double,
        includeStrokeOnly: Bool
    ) {
        for sp in subpaths {
            if sp.fillMode == .none && !includeStrokeOnly { continue }
            appendOperations(sp.operations, offsetX: offsetX, offsetY: offsetY)
        }
    }

    private mutating func appendOperations(
        _ operations: [ResolvedPathOp],
        offsetX: Double,
        offsetY: Double
    ) {
        var curX = offsetX
        var curY = offsetY
        var subStartX = offsetX
        var subStartY = offsetY
        var hasCurrent = false

        for op in operations {
            switch op {
            case .moveTo(let p):
                curX = offsetX + p.x
                curY = offsetY + p.y
                subStartX = curX
                subStartY = curY
                hasCurrent = true
                commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"

            case .lineTo(let p):
                if !hasCurrent {
                    curX = offsetX
                    curY = offsetY
                    subStartX = curX
                    subStartY = curY
                    hasCurrent = true
                    commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
                }
                curX = offsetX + p.x
                curY = offsetY + p.y
                commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) l\n"

            case .quadTo(let ctrl, let end):
                if !hasCurrent {
                    curX = offsetX
                    curY = offsetY
                    subStartX = curX
                    subStartY = curY
                    hasCurrent = true
                    commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
                }
                let qx = offsetX + ctrl.x
                let qy = offsetY + ctrl.y
                let ex = offsetX + end.x
                let ey = offsetY + end.y
                // Exact degree elevation from quadratic (cur, q, e) to cubic (cur, c1, c2, e)
                let c1x = curX + (2.0 / 3.0) * (qx - curX)
                let c1y = curY + (2.0 / 3.0) * (qy - curY)
                let c2x = ex + (2.0 / 3.0) * (qx - ex)
                let c2y = ey + (2.0 / 3.0) * (qy - ey)
                commands += "\(PDFNum.fmt(c1x)) \(PDFNum.fmt(c1y)) "
                    + "\(PDFNum.fmt(c2x)) \(PDFNum.fmt(c2y)) "
                    + "\(PDFNum.fmt(ex)) \(PDFNum.fmt(ey)) c\n"
                curX = ex
                curY = ey

            case .cubicTo(let c1, let c2, let end):
                if !hasCurrent {
                    curX = offsetX
                    curY = offsetY
                    subStartX = curX
                    subStartY = curY
                    hasCurrent = true
                    commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
                }
                let ex = offsetX + end.x
                let ey = offsetY + end.y
                commands += "\(PDFNum.fmt(offsetX + c1.x)) \(PDFNum.fmt(offsetY + c1.y)) "
                    + "\(PDFNum.fmt(offsetX + c2.x)) \(PDFNum.fmt(offsetY + c2.y)) "
                    + "\(PDFNum.fmt(ex)) \(PDFNum.fmt(ey)) c\n"
                curX = ex
                curY = ey

            case .close:
                if hasCurrent {
                    commands += "h\n"
                    curX = subStartX
                    curY = subStartY
                }
            }
        }
    }

    // MARK: Image Drawing with Crop & EXIF Orientation

    private mutating func drawEmbeddedImage(
        _ image: PDFEmbeddedImageInfo,
        in rect: ResolvedRect,
        crop: ImageCrop,
        opacity: Double
    ) {
        let visW = max(1.0, 100.0 - crop.leadingPercent - crop.trailingPercent)
        let visH = max(1.0, 100.0 - crop.topPercent - crop.bottomPercent)
        let fullW = rect.width * 100.0 / visW
        let fullH = rect.height * 100.0 / visH
        let boxX = rect.x - fullW * (crop.leadingPercent / 100.0)
        let boxY = rect.y - fullH * (crop.topPercent / 100.0)

        // PDF image XObject maps [0,1]x[0,1] with (0,0)=bottom-left, (1,1)=top-right of coded raster.
        // In our y-down space, upright top-left is (boxX, boxY) and bottom-right is (boxX + fullW, boxY + fullH):
        // upright matrix: x' = boxX + fullW * u, y' = (boxY + fullH) - fullH * v.
        let m: PDFAffineMatrix
        switch image.exifOrientation {
        case 2: // Mirror horizontal
            m = PDFAffineMatrix(a: -fullW, b: 0, c: 0, d: -fullH, tx: boxX + fullW, ty: boxY + fullH)
        case 3: // Rotate 180
            m = PDFAffineMatrix(a: -fullW, b: 0, c: 0, d: fullH, tx: boxX + fullW, ty: boxY)
        case 4: // Mirror vertical
            m = PDFAffineMatrix(a: fullW, b: 0, c: 0, d: fullH, tx: boxX, ty: boxY)
        case 5: // Transpose
            m = PDFAffineMatrix(a: 0, b: fullH, c: -fullW, d: 0, tx: boxX + fullW, ty: boxY)
        case 6: // Rotate 90 CW
            m = PDFAffineMatrix(a: 0, b: fullH, c: fullW, d: 0, tx: boxX, ty: boxY)
        case 7: // Transverse
            m = PDFAffineMatrix(a: 0, b: -fullH, c: fullW, d: 0, tx: boxX, ty: boxY + fullH)
        case 8: // Rotate 270 CW
            m = PDFAffineMatrix(a: 0, b: -fullH, c: -fullW, d: 0, tx: boxX + fullW, ty: boxY + fullH)
        default: // 1: Upright
            m = PDFAffineMatrix(a: fullW, b: 0, c: 0, d: -fullH, tx: boxX, ty: boxY + fullH)
        }

        let name = xObjectName(for: image.objectID)
        saveState()
        setAlpha(fill: opacity, stroke: opacity)
        concatCTM(m)
        commands += "/\(name) Do\n"
        restoreState()
    }

    // MARK: Hyperlinks (/Annots /Subtype /Link)

    mutating func recordHyperlink(_ hyperlink: SlideHyperlink?, localRect: ResolvedRect) {
        guard let hyperlink, localRect.width > 0, localRect.height > 0 else { return }
        let box = currentCTM.boundingBox(of: localRect)
        guard box.urx > box.llx, box.ury > box.lly else { return }
        let rectArray = "[ \(PDFNum.fmt(box.llx)) \(PDFNum.fmt(box.lly)) "
            + "\(PDFNum.fmt(box.urx)) \(PDFNum.fmt(box.ury)) ]"

        switch hyperlink {
        case .url(let raw, _):
            guard let safeURL = HyperlinkSanitizer.safeExternalURLString(raw) else { return }
            let action = "<< /S /URI /URI \(PDFNum.escapeLiteralString(safeURL)) >>"
            annotations.append(
                "<< /Type /Annot /Subtype /Link /Rect \(rectArray) /Border [ 0 0 0 ] /A \(action) >>"
            )

        case .slide(let targetID, _):
            if let targetIdx = slideIDToIndex[targetID], targetIdx >= 0, targetIdx < pageObjIDs.count {
                appendPageJumpAnnotation(rectArray: rectArray, targetIndex: targetIdx)
            }
        case .nextSlide:
            if pageIndex + 1 < pageCount {
                appendPageJumpAnnotation(rectArray: rectArray, targetIndex: pageIndex + 1)
            }
        case .previousSlide:
            if pageIndex > 0 {
                appendPageJumpAnnotation(rectArray: rectArray, targetIndex: pageIndex - 1)
            }
        case .firstSlide:
            if pageCount > 0 {
                appendPageJumpAnnotation(rectArray: rectArray, targetIndex: 0)
            }
        case .lastSlide:
            if pageCount > 0 {
                appendPageJumpAnnotation(rectArray: rectArray, targetIndex: pageCount - 1)
            }
        }
    }

    private mutating func appendPageJumpAnnotation(rectArray: String, targetIndex: Int) {
        let targetObj = pageObjIDs[targetIndex]
        let dest = "[ \(targetObj) 0 R /Fit ]"
        annotations.append(
            "<< /Type /Annot /Subtype /Link /Rect \(rectArray) /Border [ 0 0 0 ] /Dest \(dest) >>"
        )
    }

    // MARK: Text Layout & Drawing

    private mutating func drawTextBody(
        _ body: TextBody,
        in frame: ResolvedRect,
        usesMajorFont: Bool,
        doc: inout PDFDocumentBuilder
    ) {
        let insetX = frame.x + body.insets.leading.points
        let insetY = frame.y + body.insets.top.points
        let insetW = max(1.0, frame.width - body.insets.leading.points - body.insets.trailing.points)
        let insetH = max(1.0, frame.height - body.insets.top.points - body.insets.bottom.points)
        let box = ResolvedRect(x: insetX, y: insetY, width: insetW, height: insetH)

        saveState()
        switch body.direction {
        case .horizontal:
            drawHorizontalText(body, in: box, usesMajorFont: usesMajorFont, doc: &doc)
        case .rotate90:
            let m = PDFAffineMatrix.translation(box.x + box.width, box.y)
                .concatenating(.rotation(.pi * 0.5))
            concatCTM(m)
            let rotBox = ResolvedRect(x: 0, y: 0, width: box.height, height: box.width)
            drawHorizontalText(body, in: rotBox, usesMajorFont: usesMajorFont, doc: &doc)
        case .rotate270:
            let m = PDFAffineMatrix.translation(box.x, box.y + box.height)
                .concatenating(.rotation(-.pi * 0.5))
            concatCTM(m)
            let rotBox = ResolvedRect(x: 0, y: 0, width: box.height, height: box.width)
            drawHorizontalText(body, in: rotBox, usesMajorFont: usesMajorFont, doc: &doc)
        case .eastAsianVertical, .stacked:
            drawVerticalText(body, in: box, usesMajorFont: usesMajorFont, doc: &doc)
        }
        restoreState()
    }

    private mutating func drawHorizontalText(
        _ body: TextBody,
        in rect: ResolvedRect,
        usesMajorFont: Bool,
        doc: inout PDFDocumentBuilder
    ) {
        let columns = max(1, body.columnCount)
        let spacing = body.columnSpacing.points
        let columnWidth = max(1.0, (rect.width - spacing * Double(columns - 1)) / Double(columns))

        var fontScale = 1.0
        var lineReduction = 0.0
        if case .shrinkText(let scalePct, let redPct) = body.autofit {
            fontScale = Double(min(max(scalePct, 1), 100)) / 100.0
            lineReduction = Double(min(max(redPct, 0), 90)) / 100.0
        }

        let themeRef = theme
        func measureChar(_ ch: Character, _ style: TextStyle, _ fSize: Double) -> Double {
            let tracking = (style.characterSpacingPoints ?? 0.0) * fontScale
            let widthFactor = PDFSystemFontRegistry.shared.advanceFactor(
                for: ch,
                style: style,
                theme: themeRef,
                usesMajor: usesMajorFont
            )
            return max(0.0, widthFactor * fSize + (widthFactor > 0 ? tracking : 0.0))
        }

        var lines = KinsokuTextLayout.layoutLines(
            body: body,
            columnWidthPoints: columnWidth,
            fontScale: fontScale,
            lineReduction: lineReduction,
            measureGrapheme: measureChar
        )

        if case .shrinkText = body.autofit {
            var attempts = 0
            while Self.stackedHeight(of: lines) > rect.height * Double(columns),
                  attempts < 12,
                  fontScale > 0.25 {
                fontScale *= 0.9
                lineReduction = min(lineReduction + 0.02, 0.2)
                lines = KinsokuTextLayout.layoutLines(
                    body: body,
                    columnWidthPoints: columnWidth,
                    fontScale: fontScale,
                    lineReduction: lineReduction,
                    measureGrapheme: measureChar
                )
                attempts += 1
            }
        }

        let totalH = Self.stackedHeight(of: lines)
        var y: Double
        if columns > 1 {
            y = 0.0
        } else {
            switch body.verticalAnchor {
            case .top: y = 0.0
            case .middle: y = (rect.height - totalH) * 0.5
            case .bottom: y = rect.height - totalH
            }
        }

        var col = 0
        for line in lines {
            if columns > 1, col < columns - 1, y > 0,
               y + line.spaceBeforePoints + line.lineHeightPoints > rect.height {
                col += 1
                y = 0.0
            }
            y += line.spaceBeforePoints
            let originX = rect.x + Double(col) * (columnWidth + spacing)
            let baselineY = rect.y + y + line.lineHeightPoints * 0.5 + line.maxFontSize * 0.33

            if let bullet = line.bullet {
                drawSpan(
                    bullet,
                    atX: originX + line.bulletOffsetPoints,
                    baselineY: baselineY,
                    fontScale: fontScale,
                    usesMajorFont: usesMajorFont,
                    doc: &doc
                )
            }

            if !line.spans.isEmpty {
                var cursorX: Double
                switch line.alignment {
                case .center:
                    cursorX = originX + line.indentPoints + (line.availableWidthPoints - line.textWidthPoints) * 0.5
                case .trailing:
                    cursorX = originX + line.indentPoints + (line.availableWidthPoints - line.textWidthPoints)
                case .leading, .justified, .distributed:
                    cursorX = originX + line.indentPoints
                }

                for span in line.spans {
                    drawSpan(
                        span,
                        atX: cursorX,
                        baselineY: baselineY,
                        fontScale: fontScale,
                        usesMajorFont: usesMajorFont,
                        doc: &doc
                    )
                    cursorX += span.widthPoints
                }
            }
            y += line.lineHeightPoints + line.spaceAfterPoints
        }
    }

    private mutating func drawVerticalText(
        _ body: TextBody,
        in rect: ResolvedRect,
        usesMajorFont: Bool,
        doc: inout PDFDocumentBuilder
    ) {
        var fontScale = 1.0
        if case .shrinkText(let pct, _) = body.autofit {
            fontScale = Double(min(max(pct, 25), 100)) / 100.0
        }
        var right = rect.x + rect.width
        for paragraph in body.paragraphs {
            let em = max(1.0, (paragraph.runs.compactMap(\.style.fontSize).max() ?? 18.0) * fontScale)
            let advance = em * max(0.5, paragraph.style.lineSpacingMultiple ?? 1.2)
            var y = rect.y
            right -= (paragraph.style.spaceBeforePoints ?? 0.0) * fontScale

            for run in paragraph.runs {
                let size = max(1.0, (run.style.fontSize ?? 18.0) * fontScale)
                let tracking = (run.style.characterSpacingPoints ?? 0.0) * fontScale
                for ch in run.plainText {
                    if ch.isNewline || (body.wrapsText && y > rect.y && y + size > rect.y + rect.height) {
                        right -= advance
                        y = rect.y
                    }
                    if ch.isNewline { continue }
                    let chStr = String(ch)
                    let w = PDFSystemFontRegistry.shared.advanceFactor(
                        for: ch,
                        style: run.style,
                        theme: theme,
                        usesMajor: usesMajorFont
                    ) * size
                    let span = KinsokuStyledSpan(
                        text: chStr,
                        style: run.style,
                        hyperlink: run.hyperlink,
                        fontSize: size,
                        widthPoints: w
                    )
                    let cx = right - em * 0.5
                    drawSpan(
                        span,
                        atX: cx - w * 0.5,
                        baselineY: y + size * 0.85,
                        fontScale: fontScale,
                        usesMajorFont: usesMajorFont,
                        doc: &doc
                    )
                    y += size + tracking
                }
            }
            right -= advance + (paragraph.style.spaceAfterPoints ?? 0.0) * fontScale
        }
    }

    private static func stackedHeight(of lines: [KinsokuLaidOutLine]) -> Double {
        lines.reduce(0.0) { $0 + $1.spaceBeforePoints + $1.lineHeightPoints + $1.spaceAfterPoints }
    }

    private mutating func drawSpan(
        _ span: KinsokuStyledSpan,
        atX startX: Double,
        baselineY rawBaselineY: Double,
        fontScale: Double,
        usesMajorFont: Bool,
        doc: inout PDFDocumentBuilder
    ) {
        guard !span.text.isEmpty else { return }
        let style = span.style
        var renderSize = span.fontSize
        let baselineShift = renderSize * (style.baselineOffsetPercent ?? 0.0) / 100.0
        if baselineShift != 0.0 {
            renderSize *= (2.0 / 3.0)
        }
        let baselineY = rawBaselineY - baselineShift
        let spanRect = ResolvedRect(
            x: startX,
            y: baselineY - renderSize * 0.82,
            width: max(1.0, span.widthPoints),
            height: renderSize * 1.05
        )

        if let hl = style.highlight {
            let hc = theme.resolveRGBA(hl)
            if hc.alpha > 0 {
                saveState()
                setAlpha(fill: hc.alpha, stroke: hc.alpha)
                setFillRGB(hc.red, hc.green, hc.blue)
                commands += "\(PDFNum.fmt(spanRect.x)) \(PDFNum.fmt(spanRect.y)) "
                    + "\(PDFNum.fmt(spanRect.width)) \(PDFNum.fmt(spanRect.height)) re f\n"
                restoreState()
            }
        }

        if let link = span.hyperlink {
            recordHyperlink(link, localRect: spanRect)
        }

        let fgColor = span.hyperlink != nil ? .scheme(.hlink) : (style.color ?? .scheme(.tx1))
        let fg = theme.resolveRGBA(fgColor)
        guard fg.alpha > 0 else { return }

        let tracking = (style.characterSpacingPoints ?? 0.0) * fontScale
        let chunks = PDFSystemFontRegistry.shared.segmentText(
            span.text,
            style: style,
            theme: theme,
            usesMajor: usesMajorFont
        )

        saveState()
        setAlpha(fill: fg.alpha, stroke: fg.alpha)
        setFillRGB(fg.red, fg.green, fg.blue)
        setStrokeRGB(fg.red, fg.green, fg.blue)

        var cursorX = startX
        for chunk in chunks {
            let fontResName: String
            let encodedOperand: String
            var syntheticItalic = false
            var syntheticBold = false

            switch chunk.backend {
            case .standard14(let baseFont):
                let objID = doc.registerStandard14Font(baseFont: baseFont)
                fontResName = fontResourceName(for: objID)
                encodedOperand = PDFWinAnsiEncoder.encodeLiteral(chunk.text)

            case .trueType(let faceIdx, let needsBold, let needsItalic):
                let objID = doc.reserveTrueTypeFont(faceIndex: faceIdx)
                fontResName = fontResourceName(for: objID)
                syntheticBold = needsBold
                syntheticItalic = needsItalic
                var hex = "<"
                for ch in chunk.text {
                    let utf16 = Array(String(ch).utf16)
                    let gid = PDFSystemFontRegistry.shared.glyphID(faceIndex: faceIdx, for: ch)
                    doc.recordTrueTypeGlyph(faceIndex: faceIdx, glyphID: gid, utf16Units: utf16)
                    hex += String(format: "%04X", gid)
                }
                hex += ">"
                encodedOperand = hex

            case .cidFallbackCJK(let needsBold, let needsItalic):
                let objID = doc.registerFallbackCJKFont()
                fontResName = fontResourceName(for: objID)
                syntheticBold = needsBold
                syntheticItalic = needsItalic
                var hex = "<"
                for codeUnit in chunk.text.utf16 {
                    hex += String(format: "%04X", codeUnit)
                }
                hex += ">"
                encodedOperand = hex
            }

            // In y-down user space, a glyph must use `Tm = [1, 0, skewX, -1, cursorX, baselineY]`
            // so the font's y-up glyph outlines render upright!
            let skewC = syntheticItalic ? 0.20 : 0.0
            commands += "BT\n"
            commands += "/\(fontResName) \(PDFNum.fmt(renderSize)) Tf\n"
            if tracking != 0.0 {
                commands += "\(PDFNum.fmt(tracking)) Tc\n"
            }
            if syntheticBold {
                commands += "2 Tr \(PDFNum.fmt(max(0.25, renderSize * 0.028))) w\n"
            }
            commands += "1 0 \(PDFNum.fmt(skewC)) -1 \(PDFNum.fmt(cursorX)) \(PDFNum.fmt(baselineY)) Tm\n"
            commands += "\(encodedOperand) Tj\n"
            if syntheticBold {
                commands += "0 Tr\n"
            }
            if tracking != 0.0 {
                commands += "0 Tc\n"
            }
            commands += "ET\n"

            cursorX += chunk.advanceFactorSum * renderSize + Double(chunk.characterCount) * tracking
        }

        let drawUnderline = (style.isUnderlined == true) || (span.hyperlink != nil)
        let drawStrike = style.isStrikethrough == true
        if drawUnderline || drawStrike {
            let thickness = max(renderSize * 0.05, 0.5)
            let lineSpanW = max(span.widthPoints, cursorX - startX)
            if drawUnderline {
                let uy = baselineY + renderSize * 0.10
                commands += "\(PDFNum.fmt(startX)) \(PDFNum.fmt(uy)) "
                    + "\(PDFNum.fmt(lineSpanW)) \(PDFNum.fmt(thickness)) re f\n"
            }
            if drawStrike {
                let sy = baselineY - renderSize * 0.30
                commands += "\(PDFNum.fmt(startX)) \(PDFNum.fmt(sy)) "
                    + "\(PDFNum.fmt(lineSpanW)) \(PDFNum.fmt(thickness)) re f\n"
            }
        }
        restoreState()
    }
}

// MARK: - WinAnsi (Windows-1252) Encoder for Standard 14 Fonts

private enum PDFWinAnsiEncoder {
    private static let extraMap: [UInt32: UInt8] = [
        0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85,
        0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A,
        0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92,
        0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97,
        0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C,
        0x017E: 0x9E, 0x0178: 0x9F
    ]

    static func winAnsiByte(for ch: Character) -> UInt8? {
        let scalars = ch.unicodeScalars
        guard scalars.count == 1, let first = scalars.first else { return nil }
        let v = first.value
        if v >= 0x20 && v <= 0x7E {
            return UInt8(v)
        }
        if v >= 0xA0 && v <= 0xFF {
            return UInt8(v)
        }
        return extraMap[v]
    }

    static func encodeLiteral(_ text: String) -> String {
        var out = "("
        for ch in text {
            let byte = winAnsiByte(for: ch) ?? 0x3F
            switch byte {
            case 0x28: out += "\\("
            case 0x29: out += "\\)"
            case 0x5C: out += "\\\\"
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

// MARK: - Cross-Platform System SFNT TrueType Font Scanner & Embedder

private enum PDFRunBackend: Equatable {
    case standard14(baseFont: String)
    case trueType(faceIndex: Int, syntheticBold: Bool, syntheticItalic: Bool)
    case cidFallbackCJK(syntheticBold: Bool, syntheticItalic: Bool)
}

private struct PDFSegmentedChunk {
    var text: String
    var backend: PDFRunBackend
    var advanceFactorSum: Double
    var characterCount: Int
}

private final class PDFSystemFontRegistry: @unchecked Sendable {
    static let shared = PDFSystemFontRegistry()

    private struct FaceDescriptor {
        let fileURL: URL
        let ttcIndex: Int
        let familyNormalized: String
        let postScriptName: String
        let postScriptNormalized: String
        let isBold: Bool
        let isItalic: Bool
        let isCJKCapable: Bool
    }

    private let lock = NSLock()
    private var hasScanned = false
    private var descriptors: [FaceDescriptor] = []
    private var loadedFaces: [Int: SFNTFontFace] = [:]

    private init() {}

    func advanceFactor(
        for ch: Character,
        style: TextStyle,
        theme: Theme,
        usesMajor: Bool
    ) -> Double {
        if let sel = selectBackend(for: ch, style: style, theme: theme, usesMajor: usesMajor) {
            switch sel {
            case .standard14(let base):
                return Self.standard14AdvanceFactor(for: ch, baseFont: base)
            case .trueType(let faceIdx, _, _):
                if let face = loadFace(at: faceIdx) {
                    let gid = face.glyphID(for: ch)
                    return face.advanceFactor(forGlyphID: gid)
                }
            case .cidFallbackCJK:
                return HeuristicTextMeasurer.characterWidthFactor(ch)
            }
        }
        return HeuristicTextMeasurer.characterWidthFactor(ch)
    }

    func segmentText(
        _ text: String,
        style: TextStyle,
        theme: Theme,
        usesMajor: Bool
    ) -> [PDFSegmentedChunk] {
        var result: [PDFSegmentedChunk] = []
        for ch in text {
            let backend = selectBackend(for: ch, style: style, theme: theme, usesMajor: usesMajor)
                ?? .cidFallbackCJK(syntheticBold: style.isBold == true, syntheticItalic: style.isItalic == true)
            let adv: Double
            switch backend {
            case .standard14(let base):
                adv = Self.standard14AdvanceFactor(for: ch, baseFont: base)
            case .trueType(let faceIdx, _, _):
                if let face = loadFace(at: faceIdx) {
                    adv = face.advanceFactor(forGlyphID: face.glyphID(for: ch))
                } else {
                    adv = HeuristicTextMeasurer.characterWidthFactor(ch)
                }
            case .cidFallbackCJK:
                adv = HeuristicTextMeasurer.characterWidthFactor(ch)
            }

            if let lastIdx = result.indices.last, result[lastIdx].backend == backend {
                result[lastIdx].text.append(ch)
                result[lastIdx].advanceFactorSum += adv
                result[lastIdx].characterCount += 1
            } else {
                result.append(PDFSegmentedChunk(
                    text: String(ch),
                    backend: backend,
                    advanceFactorSum: adv,
                    characterCount: 1
                ))
            }
        }
        return result
    }

    func glyphID(faceIndex: Int, for ch: Character) -> UInt16 {
        guard let face = loadFace(at: faceIndex) else { return 0 }
        return face.glyphID(for: ch)
    }

    func populateTrueTypeFontObject(
        faceIndex: Int,
        type0ObjectID: Int,
        usedGlyphs: [UInt16: [UInt16]],
        store: inout PDFObjectStore
    ) throws {
        guard let face = loadFace(at: faceIndex),
              let sfntBytes = face.extractSingleFaceSFNT()
        else {
            let fallbackFD = store.addObject(
                "<< /Type /FontDescriptor /FontName /HeiseiKakuGo-W5 /Flags 4 "
                    + "/FontBBox [ -100 -250 1000 900 ] /ItalicAngle 0 /Ascent 880 "
                    + "/Descent -120 /CapHeight 740 /StemV 80 >>"
            )
            let fallbackCID = store.addObject(
                "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiKakuGo-W5 "
                    + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> "
                    + "/FontDescriptor \(fallbackFD) 0 R /DW 1000 >>"
            )
            store.setObject(
                type0ObjectID,
                body: "<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiKakuGo-W5 "
                    + "/Encoding /UniJIS-UTF16-H /DescendantFonts [ \(fallbackCID) 0 R ] >>"
            )
            return
        }

        let compressedFont: Data
        let fontFilter: String
        if let z = try? Compression.zlibCompress(sfntBytes) {
            compressedFont = z
            fontFilter = "/Filter /FlateDecode "
        } else {
            compressedFont = sfntBytes
            fontFilter = ""
        }
        let fontFile2ID = store.addObject(
            "<< \(fontFilter)/Length \(compressedFont.count) /Length1 \(sfntBytes.count) >>",
            stream: compressedFont
        )

        let cleanPS = Self.sanitizePDFName(face.postScriptName)
        let upm = max(1.0, Double(face.unitsPerEm))
        let scale = 1000.0 / upm
        let bbox = "[ \(Int((Double(face.xMin) * scale).rounded())) "
            + "\(Int((Double(face.yMin) * scale).rounded())) "
            + "\(Int((Double(face.xMax) * scale).rounded())) "
            + "\(Int((Double(face.yMax) * scale).rounded())) ]"
        let ascent = Int((Double(face.ascent) * scale).rounded())
        let descent = min(-1, Int((Double(face.descent) * scale).rounded()))
        let capH = Int((Double(face.capHeight) * scale).rounded())
        let flags = face.isFixedPitch ? 33 : 32

        let fdID = store.addObject(
            "<< /Type /FontDescriptor /FontName /\(cleanPS) /Flags \(flags) "
                + "/FontBBox \(bbox) /ItalicAngle \(PDFNum.fmt(face.italicAngle)) "
                + "/Ascent \(ascent) /Descent \(descent) /CapHeight \(capH) /StemV 80 "
                + "/FontFile2 \(fontFile2ID) 0 R >>"
        )

        let sortedGIDs = usedGlyphs.keys.sorted()
        var wEntries: [String] = []
        wEntries.reserveCapacity(sortedGIDs.count)
        for gid in sortedGIDs {
            let w1000 = Int((face.advanceFactor(forGlyphID: gid) * 1000.0).rounded())
            wEntries.append("\(gid) [ \(w1000) ]")
        }

        let cidID = store.addObject(
            "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /\(cleanPS) "
                + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
                + "/FontDescriptor \(fdID) 0 R /DW 1000 "
                + "/W [ \(wEntries.joined(separator: " ")) ] /CIDToGIDMap /Identity >>"
        )

        let cmapText = Self.buildToUnicodeCMap(usedGlyphs: usedGlyphs)
        let cmapRaw = Data(cmapText.utf8)
        let cmapStream: Data
        let cmapFilter: String
        if let z = try? Compression.zlibCompress(cmapRaw) {
            cmapStream = z
            cmapFilter = "/Filter /FlateDecode "
        } else {
            cmapStream = cmapRaw
            cmapFilter = ""
        }
        let toUnicodeID = store.addObject(
            "<< \(cmapFilter)/Length \(cmapStream.count) >>",
            stream: cmapStream
        )

        store.setObject(
            type0ObjectID,
            body: "<< /Type /Font /Subtype /Type0 /BaseFont /\(cleanPS) "
                + "/Encoding /Identity-H /DescendantFonts [ \(cidID) 0 R ] "
                + "/ToUnicode \(toUnicodeID) 0 R >>"
        )
    }

    // MARK: Font Selection & Discovery

    private func selectBackend(
        for ch: Character,
        style: TextStyle,
        theme: Theme,
        usesMajor: Bool
    ) -> PDFRunBackend? {
        let wantBold = style.isBold == true
        let wantItalic = style.isItalic == true
        let isEA = Self.isEastAsianScalar(ch)

        // Pure WinAnsi characters use compact Standard 14 fonts unless a non-WinAnsi or CJK glyph is needed
        if !isEA, PDFWinAnsiEncoder.winAnsiByte(for: ch) != nil {
            let set = usesMajor ? theme.fonts.major : theme.fonts.minor
            let requested = Self.resolveThemeFontName(
                style.fonts.latin ?? set.latin ?? "Helvetica",
                theme: theme,
                eastAsian: false
            )
            return .standard14(baseFont: Self.standard14BaseFont(for: requested, bold: wantBold, italic: wantItalic))
        }

        ensureScanned()
        let set = usesMajor ? theme.fonts.major : theme.fonts.minor
        let rawCandidates: [String?]
        if isEA {
            rawCandidates = [
                style.fonts.eastAsian,
                set.eastAsian,
                "Noto Sans CJK JP", "Noto Sans JP", "IPAexGothic", "IPAGothic",
                "VL Gothic", "TakaoPGothic", "Droid Sans Fallback", "WenQuanYi Zen Hei",
                "Arial Unicode MS", "STHeiti", "AppleGothic"
            ]
        } else {
            rawCandidates = [
                style.fonts.latin,
                set.latin,
                "DejaVu Sans", "Liberation Sans", "Noto Sans", "FreeSans", "Ubuntu",
                "Arial Unicode MS", "Arial", "Helvetica"
            ]
        }

        let normalizedCandidates = rawCandidates.compactMap { raw -> String? in
            guard let raw, !raw.isEmpty else { return nil }
            let r = Self.resolveThemeFontName(raw, theme: theme, eastAsian: isEA)
            let n = Self.normalizeFontName(r)
            return n.isEmpty ? nil : n
        }

        // 1. Try matching candidate family names that actually contain a glyph for `ch`
        for cand in normalizedCandidates {
            if let match = bestMatchingFace(prefix: cand, wantBold: wantBold, wantItalic: wantItalic, covering: ch) {
                return match
            }
        }

        // 2. Try any discovered CJK-capable or general TrueType face that covers `ch`
        lock.lock()
        let count = descriptors.count
        lock.unlock()
        for idx in 0..<count {
            lock.lock()
            let desc = descriptors[idx]
            lock.unlock()
            if isEA && !desc.isCJKCapable { continue }
            if let face = loadFace(at: idx), face.glyphID(for: ch) != 0 {
                return .trueType(
                    faceIndex: idx,
                    syntheticBold: wantBold && !desc.isBold,
                    syntheticItalic: wantItalic && !desc.isItalic
                )
            }
        }
        if isEA {
            for idx in 0..<count {
                if let face = loadFace(at: idx), face.glyphID(for: ch) != 0 {
                    lock.lock()
                    let desc = descriptors[idx]
                    lock.unlock()
                    return .trueType(
                        faceIndex: idx,
                        syntheticBold: wantBold && !desc.isBold,
                        syntheticItalic: wantItalic && !desc.isItalic
                    )
                }
            }
        }

        return .cidFallbackCJK(syntheticBold: wantBold, syntheticItalic: wantItalic)
    }

    private func bestMatchingFace(
        prefix: String,
        wantBold: Bool,
        wantItalic: Bool,
        covering ch: Character
    ) -> PDFRunBackend? {
        lock.lock()
        var candidates: [(idx: Int, score: Int, desc: FaceDescriptor)] = []
        for (idx, desc) in descriptors.enumerated() {
            if desc.familyNormalized.hasPrefix(prefix) || desc.postScriptNormalized.hasPrefix(prefix) {
                var score = 0
                if desc.isBold == wantBold { score += 4 }
                if desc.isItalic == wantItalic { score += 2 }
                if desc.familyNormalized == prefix { score += 1 }
                candidates.append((idx, score, desc))
            }
        }
        lock.unlock()

        candidates.sort { $0.score > $1.score }
        for cand in candidates {
            if let face = loadFace(at: cand.idx), face.glyphID(for: ch) != 0 {
                return .trueType(
                    faceIndex: cand.idx,
                    syntheticBold: wantBold && !cand.desc.isBold,
                    syntheticItalic: wantItalic && !cand.desc.isItalic
                )
            }
        }
        return nil
    }

    private func loadFace(at index: Int) -> SFNTFontFace? {
        lock.lock()
        if let cached = loadedFaces[index] {
            lock.unlock()
            return cached
        }
        guard index >= 0 && index < descriptors.count else {
            lock.unlock()
            return nil
        }
        let desc = descriptors[index]
        lock.unlock()

        guard let data = try? Data(contentsOf: desc.fileURL, options: .mappedIfSafe),
              let face = SFNTFontFace(data: data, ttcIndex: desc.ttcIndex)
        else {
            return nil
        }

        lock.lock()
        if loadedFaces.count >= 16 {
            loadedFaces.removeAll(keepingCapacity: true)
        }
        loadedFaces[index] = face
        lock.unlock()
        return face
    }

    private func ensureScanned() {
        lock.lock()
        if hasScanned {
            lock.unlock()
            return
        }
        hasScanned = true
        lock.unlock()

        var searchRoots: [String] = [
            "/usr/share/fonts",
            "/usr/local/share/fonts",
            "/System/Library/Fonts",
            "/System/Library/Fonts/Supplemental",
            "/Library/Fonts"
        ]
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty {
            searchRoots.append("\(home)/.local/share/fonts")
            searchRoots.append("\(home)/.fonts")
            searchRoots.append("\(home)/Library/Fonts")
        }

        let fm = FileManager.default
        var found: [FaceDescriptor] = []
        let maxFontFileSize = 36 * 1024 * 1024

        for root in searchRoots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                let ext = fileURL.pathExtension.lowercased()
                guard ext == "ttf" || ext == "ttc" else { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      vals.isRegularFile == true,
                      let size = vals.fileSize,
                      size > 256,
                      size <= maxFontFileSize,
                      let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe)
                else {
                    continue
                }

                let faceCount = SFNTFontFace.collectionFaceCount(in: data)
                let cappedFaces = min(faceCount, 8)
                for fIdx in 0..<cappedFaces {
                    guard let meta = SFNTFontFace.quickInspect(data: data, ttcIndex: fIdx) else { continue }
                    found.append(FaceDescriptor(
                        fileURL: fileURL,
                        ttcIndex: fIdx,
                        familyNormalized: Self.normalizeFontName(meta.familyName),
                        postScriptName: meta.postScriptName,
                        postScriptNormalized: Self.normalizeFontName(meta.postScriptName),
                        isBold: meta.isBold,
                        isItalic: meta.isItalic,
                        isCJKCapable: meta.isCJKCapable
                    ))
                }
                if found.count >= 512 { break }
            }
            if found.count >= 512 { break }
        }

        lock.lock()
        descriptors = found
        lock.unlock()
    }

    // MARK: Standard 14 Metrics & Helpers

    private static func resolveThemeFontName(_ raw: String, theme: Theme, eastAsian: Bool) -> String {
        guard raw.hasPrefix("+mj") || raw.hasPrefix("+mn") else { return raw }
        let set = raw.hasPrefix("+mj") ? theme.fonts.major : theme.fonts.minor
        if raw.hasSuffix("-ea") {
            return set.eastAsian ?? (eastAsian ? "Noto Sans CJK JP" : "Helvetica")
        }
        return set.latin ?? "Helvetica"
    }

    private static func normalizeFontName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func sanitizePDFName(_ raw: String) -> String {
        let filtered = raw.filter {
            $0.isASCII && !$0.isWhitespace && !"()<>[]{}/%#".contains($0)
        }
        return filtered.isEmpty ? "EmbeddedTrueType" : filtered
    }

    private static func isEastAsianScalar(_ ch: Character) -> Bool {
        for s in ch.unicodeScalars {
            let v = s.value
            if (0x1100...0x11FF).contains(v)
                || (0x2E80...0x9FFF).contains(v)
                || (0xAC00...0xD7FF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFE10...0xFE6F).contains(v)
                || (0xFF00...0xFFEF).contains(v)
                || (0x20000...0x323AF).contains(v) {
                return true
            }
        }
        return false
    }

    private static func standard14BaseFont(for requested: String, bold: Bool, italic: Bool) -> String {
        let norm = normalizeFontName(requested)
        let isMono = norm.contains("mono") || norm.contains("courier")
            || norm.contains("consolas") || norm.contains("menlo") || norm.contains("cascadia")
        let isSerif = !isMono && (
            norm.contains("times") || norm.contains("cambria")
                || norm.contains("georgia") || norm.contains("mincho") || norm.contains("serif")
                && !norm.contains("sans")
        )

        if isMono {
            switch (bold, italic) {
            case (true, true): return "Courier-BoldOblique"
            case (true, false): return "Courier-Bold"
            case (false, true): return "Courier-Oblique"
            case (false, false): return "Courier"
            }
        }
        if isSerif {
            switch (bold, italic) {
            case (true, true): return "Times-BoldItalic"
            case (true, false): return "Times-Bold"
            case (false, true): return "Times-Italic"
            case (false, false): return "Times-Roman"
            }
        }
        switch (bold, italic) {
        case (true, true): return "Helvetica-BoldOblique"
        case (true, false): return "Helvetica-Bold"
        case (false, true): return "Helvetica-Oblique"
        case (false, false): return "Helvetica"
        }
    }

    private static func standard14AdvanceFactor(for ch: Character, baseFont: String) -> Double {
        if baseFont.hasPrefix("Courier") {
            return 0.60
        }
        let isBold = baseFont.contains("Bold")
        switch ch {
        case " ", "\u{00A0}": return 0.278
        case "\t": return 0.278 * 4.0
        case "i", "l", "!", ".", ",", ":", ";", "|", "'": return isBold ? 0.278 : 0.222
        case "I", "j", "f", "t", "r", "(", ")", "[", "]": return isBold ? 0.333 : 0.278
        case "m", "w": return isBold ? 0.889 : 0.833
        case "M", "W": return isBold ? 0.944 : 0.889
        case "@", "%": return 0.889
        case "A"..."Z": return isBold ? 0.722 : 0.667
        case "0"..."9": return 0.556
        default: return isBold ? 0.580 : 0.535
        }
    }

    private static func buildToUnicodeCMap(usedGlyphs: [UInt16: [UInt16]]) -> String {
        let sorted = usedGlyphs.keys.sorted()
        var lines: [String] = [
            "/CIDInit /ProcSet findresource begin",
            "12 dict begin",
            "begincmap",
            "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def",
            "/CMapName /Adobe-Identity-UCS def",
            "/CMapType 2 def",
            "1 begincodespacerange",
            "<0000> <FFFF>",
            "endcodespacerange"
        ]

        var idx = 0
        while idx < sorted.count {
            let chunkEnd = min(idx + 100, sorted.count)
            lines.append("\(chunkEnd - idx) beginbfchar")
            for k in idx..<chunkEnd {
                let gid = sorted[k]
                let units = usedGlyphs[gid] ?? [0xFFFD]
                let dstHex = units.map { String(format: "%04X", $0) }.joined()
                lines.append(String(format: "<%04X> <%@>", gid, dstHex))
            }
            lines.append("endbfchar")
            idx = chunkEnd
        }

        lines.append(contentsOf: [
            "endcmap",
            "CMapName currentdict /CMap defineresource pop",
            "end",
            "end"
        ])
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Minimal Pure-Swift SFNT (TrueType / TTC) Parser & Single-Face Extractor

private struct SFNTQuickMeta {
    let familyName: String
    let postScriptName: String
    let isBold: Bool
    let isItalic: Bool
    let isCJKCapable: Bool
}

private struct SFNTFontFace {
    private struct TableEntry {
        let tag: UInt32
        let checksum: UInt32
        let offset: Int
        let length: Int
    }

    let data: Data
    let sfntVersion: UInt32
    private let tables: [UInt32: TableEntry]
    private let orderedTags: [UInt32]

    let familyName: String
    let postScriptName: String
    let unitsPerEm: UInt16
    let xMin: Int16
    let yMin: Int16
    let xMax: Int16
    let yMax: Int16
    let ascent: Int16
    let descent: Int16
    let capHeight: Int16
    let italicAngle: Double
    let isFixedPitch: Bool
    private let numberOfHMetrics: Int
    private let hmtxOffset: Int
    private let hmtxLength: Int
    private let cmapFormat12Offset: Int?
    private let cmapFormat4Offset: Int?

    private static let tagTTCF: UInt32 = 0x74746366 // 'ttcf'
    private static let tagTrue: UInt32 = 0x74727565 // 'true'
    private static let tagGlyf: UInt32 = 0x676C7966 // 'glyf'
    private static let tagHead: UInt32 = 0x68656164 // 'head'
    private static let tagHhea: UInt32 = 0x68686561 // 'hhea'
    private static let tagHmtx: UInt32 = 0x686D7478 // 'hmtx'
    private static let tagCmap: UInt32 = 0x636D6170 // 'cmap'
    private static let tagName: UInt32 = 0x6E616D65 // 'name'
    private static let tagOS2: UInt32  = 0x4F532F32 // 'OS/2'
    private static let tagPost: UInt32 = 0x706F7374 // 'post'

    static func collectionFaceCount(in data: Data) -> Int {
        guard data.count >= 12 else { return 0 }
        if readU32(data, at: 0) == tagTTCF {
            let count = Int(readU32(data, at: 8))
            return (count > 0 && count <= 64) ? count : 0
        }
        return 1
    }

    static func quickInspect(data: Data, ttcIndex: Int) -> SFNTQuickMeta? {
        guard let dirOffset = faceDirectoryOffset(in: data, ttcIndex: ttcIndex),
              dirOffset + 12 <= data.count
        else {
            return nil
        }
        let version = readU32(data, at: dirOffset)
        guard version == 0x00010000 || version == tagTrue else { return nil }
        let numTables = Int(readU16(data, at: dirOffset + 4))
        guard numTables > 0, numTables <= 128, dirOffset + 12 + numTables * 16 <= data.count else {
            return nil
        }

        var hasGlyf = false
        var nameEntry: TableEntry?
        var headEntry: TableEntry?
        var os2Entry: TableEntry?
        for i in 0..<numTables {
            let pos = dirOffset + 12 + i * 16
            let tag = readU32(data, at: pos)
            let chk = readU32(data, at: pos + 4)
            let off = Int(readU32(data, at: pos + 8))
            let len = Int(readU32(data, at: pos + 12))
            guard off >= 0, len >= 0, off <= data.count - len else { continue }
            let entry = TableEntry(tag: tag, checksum: chk, offset: off, length: len)
            if tag == tagGlyf { hasGlyf = true }
            if tag == tagName { nameEntry = entry }
            if tag == tagHead { headEntry = entry }
            if tag == tagOS2 { os2Entry = entry }
        }
        guard hasGlyf, let nameEntry, let headEntry, headEntry.length >= 54 else { return nil }

        let (family, ps) = parseNames(data: data, entry: nameEntry)
        guard !family.isEmpty || !ps.isEmpty else { return nil }
        let macStyle = readU16(data, at: headEntry.offset + 44)
        var isBold = (macStyle & 0x01) != 0
        var isItalic = (macStyle & 0x02) != 0
        var isCJK = false
        if let os2 = os2Entry, os2.length >= 86 {
            let weight = readU16(data, at: os2.offset + 4)
            if weight >= 600 { isBold = true }
            let fsSelection = readU16(data, at: os2.offset + 62)
            if (fsSelection & 0x01) != 0 { isItalic = true }
            let ulUnicodeRange2 = readU32(data, at: os2.offset + 46)
            // Bits 48..59 in ulUnicodeRange2 cover CJK symbols, Hiragana, Katakana, Hangul, CJK Unified Ideographs
            if (ulUnicodeRange2 & 0x0FFF0000) != 0 {
                isCJK = true
            }
        }
        return SFNTQuickMeta(
            familyName: family.isEmpty ? ps : family,
            postScriptName: ps.isEmpty ? family : ps,
            isBold: isBold,
            isItalic: isItalic,
            isCJKCapable: isCJK
        )
    }

    init?(data: Data, ttcIndex: Int) {
        let data = data.startIndex == 0 ? data : Data(data)
        guard let dirOffset = Self.faceDirectoryOffset(in: data, ttcIndex: ttcIndex),
              dirOffset + 12 <= data.count
        else {
            return nil
        }
        let version = Self.readU32(data, at: dirOffset)
        guard version == 0x00010000 || version == Self.tagTrue else { return nil }
        let numTables = Int(Self.readU16(data, at: dirOffset + 4))
        guard numTables > 0, numTables <= 128, dirOffset + 12 + numTables * 16 <= data.count else {
            return nil
        }

        var map: [UInt32: TableEntry] = [:]
        var tags: [UInt32] = []
        for i in 0..<numTables {
            let pos = dirOffset + 12 + i * 16
            let tag = Self.readU32(data, at: pos)
            let chk = Self.readU32(data, at: pos + 4)
            let off = Int(Self.readU32(data, at: pos + 8))
            let len = Int(Self.readU32(data, at: pos + 12))
            guard off >= 0, len >= 0, off <= data.count - len else { return nil }
            map[tag] = TableEntry(tag: tag, checksum: chk, offset: off, length: len)
            tags.append(tag)
        }

        guard map[Self.tagGlyf] != nil,
              let head = map[Self.tagHead], head.length >= 54,
              let hhea = map[Self.tagHhea], hhea.length >= 36,
              let hmtx = map[Self.tagHmtx], hmtx.length >= 4,
              let cmap = map[Self.tagCmap], cmap.length >= 4
        else {
            return nil
        }

        self.data = data
        self.sfntVersion = version
        self.tables = map
        self.orderedTags = tags

        if let nameTable = map[Self.tagName] {
            let (fam, ps) = Self.parseNames(data: data, entry: nameTable)
            self.familyName = fam.isEmpty ? "EmbeddedFont" : fam
            self.postScriptName = ps.isEmpty ? self.familyName : ps
        } else {
            self.familyName = "EmbeddedFont"
            self.postScriptName = "EmbeddedFont"
        }

        self.unitsPerEm = max(16, Self.readU16(data, at: head.offset + 18))
        self.xMin = Self.readI16(data, at: head.offset + 36)
        self.yMin = Self.readI16(data, at: head.offset + 38)
        self.xMax = Self.readI16(data, at: head.offset + 40)
        self.yMax = Self.readI16(data, at: head.offset + 42)
        self.ascent = Self.readI16(data, at: hhea.offset + 4)
        self.descent = Self.readI16(data, at: hhea.offset + 6)
        self.numberOfHMetrics = max(1, Int(Self.readU16(data, at: hhea.offset + 34)))
        self.hmtxOffset = hmtx.offset
        self.hmtxLength = hmtx.length

        if let os2 = map[Self.tagOS2], os2.length >= 90, Self.readU16(data, at: os2.offset) >= 2 {
            let ch = Self.readI16(data, at: os2.offset + 88)
            self.capHeight = ch > 0 ? ch : Int16(Double(self.ascent) * 0.75)
        } else {
            self.capHeight = Int16(Double(self.ascent) * 0.75)
        }

        if let post = map[Self.tagPost], post.length >= 16 {
            let fixedAngle = Int32(bitPattern: Self.readU32(data, at: post.offset + 4))
            self.italicAngle = Double(fixedAngle) / 65536.0
            self.isFixedPitch = Self.readU32(data, at: post.offset + 12) != 0
        } else {
            self.italicAngle = 0.0
            self.isFixedPitch = false
        }

        let (fmt12, fmt4) = Self.findUnicodeCmapSubtables(data: data, entry: cmap)
        guard fmt12 != nil || fmt4 != nil else { return nil }
        self.cmapFormat12Offset = fmt12
        self.cmapFormat4Offset = fmt4
    }

    func glyphID(for ch: Character) -> UInt16 {
        guard let scalar = ch.unicodeScalars.first else { return 0 }
        let code = scalar.value
        if let f12 = cmapFormat12Offset, let gid = lookupFormat12(codePoint: code, subtableOffset: f12) {
            return gid
        }
        if code <= 0xFFFF, let f4 = cmapFormat4Offset, let gid = lookupFormat4(codePoint: UInt16(code), subtableOffset: f4) {
            return gid
        }
        return 0
    }

    func advanceFactor(forGlyphID gid: UInt16) -> Double {
        let idx = min(Int(gid), numberOfHMetrics - 1)
        let metricPos = hmtxOffset + idx * 4
        guard metricPos + 2 <= hmtxOffset + hmtxLength else {
            return 0.6
        }
        let advUnits = Self.readU16(data, at: metricPos)
        return Double(advUnits) / Double(unitsPerEm)
    }

    func extractSingleFaceSFNT() -> Data? {
        // If already a standalone .ttf, return raw bytes directly
        if Self.readU32(data, at: 0) != Self.tagTTCF {
            return data
        }

        let sortedTags = orderedTags.sorted()
        let numTables = sortedTags.count
        guard numTables > 0 else { return nil }
        var searchRange = 1
        var entrySelector = 0
        while searchRange * 2 <= numTables {
            searchRange *= 2
            entrySelector += 1
        }
        searchRange *= 16
        let rangeShift = numTables * 16 - searchRange

        let headerSize = 12 + numTables * 16
        var totalSize = headerSize
        for tag in sortedTags {
            guard let t = tables[tag] else { return nil }
            totalSize += (t.length + 3) & ~3
        }
        guard totalSize <= 36 * 1024 * 1024 else { return nil }

        var out = Data(count: totalSize)
        Self.writeU32(&out, at: 0, value: sfntVersion)
        Self.writeU16(&out, at: 4, value: UInt16(numTables))
        Self.writeU16(&out, at: 6, value: UInt16(searchRange))
        Self.writeU16(&out, at: 8, value: UInt16(entrySelector))
        Self.writeU16(&out, at: 10, value: UInt16(rangeShift))

        var writeCursor = headerSize
        for (idx, tag) in sortedTags.enumerated() {
            guard let t = tables[tag] else { return nil }
            let dirPos = 12 + idx * 16
            Self.writeU32(&out, at: dirPos, value: t.tag)
            Self.writeU32(&out, at: dirPos + 4, value: t.checksum)
            Self.writeU32(&out, at: dirPos + 8, value: UInt32(writeCursor))
            Self.writeU32(&out, at: dirPos + 12, value: UInt32(t.length))
            if t.length > 0 {
                out.replaceSubrange(writeCursor..<(writeCursor + t.length), with: data[t.offset..<(t.offset + t.length)])
            }
            writeCursor += (t.length + 3) & ~3
        }
        return out
    }

    // MARK: Cmap Subtable Lookups

    private func lookupFormat12(codePoint: UInt32, subtableOffset: Int) -> UInt16? {
        guard subtableOffset + 16 <= data.count else { return nil }
        let numGroups = Int(Self.readU32(data, at: subtableOffset + 12))
        guard numGroups > 0, subtableOffset + 16 + numGroups * 12 <= data.count else { return nil }

        var low = 0
        var high = numGroups - 1
        while low <= high {
            let mid = (low + high) / 2
            let gOff = subtableOffset + 16 + mid * 12
            let startChar = Self.readU32(data, at: gOff)
            let endChar = Self.readU32(data, at: gOff + 4)
            if codePoint < startChar {
                high = mid - 1
            } else if codePoint > endChar {
                low = mid + 1
            } else {
                let startGID = Self.readU32(data, at: gOff + 8)
                let gid = startGID &+ (codePoint &- startChar)
                return gid <= 0xFFFF ? UInt16(gid) : 0
            }
        }
        return nil
    }

    private func lookupFormat4(codePoint: UInt16, subtableOffset: Int) -> UInt16? {
        guard subtableOffset + 14 <= data.count else { return nil }
        let segCountX2 = Int(Self.readU16(data, at: subtableOffset + 6))
        let segCount = segCountX2 / 2
        guard segCount > 0 else { return nil }
        let endCodeStart = subtableOffset + 14
        let startCodeStart = endCodeStart + segCountX2 + 2
        let idDeltaStart = startCodeStart + segCountX2
        let idRangeOffsetStart = idDeltaStart + segCountX2
        guard idRangeOffsetStart + segCountX2 <= data.count else { return nil }

        var low = 0
        var high = segCount - 1
        while low <= high {
            let mid = (low + high) / 2
            let endCode = Self.readU16(data, at: endCodeStart + mid * 2)
            if codePoint > endCode {
                low = mid + 1
            } else {
                let startCode = Self.readU16(data, at: startCodeStart + mid * 2)
                if codePoint < startCode {
                    if mid == 0 { return nil }
                    high = mid - 1
                } else {
                    let idDelta = Self.readU16(data, at: idDeltaStart + mid * 2)
                    let idRangeOffPos = idRangeOffsetStart + mid * 2
                    let idRangeOffset = Int(Self.readU16(data, at: idRangeOffPos))
                    if idRangeOffset == 0 {
                        return codePoint &+ idDelta
                    }
                    let glyphIdxPos = idRangeOffPos + idRangeOffset + Int(codePoint - startCode) * 2
                    guard glyphIdxPos + 2 <= data.count else { return nil }
                    let rawGID = Self.readU16(data, at: glyphIdxPos)
                    return rawGID == 0 ? 0 : (rawGID &+ idDelta)
                }
            }
        }
        return nil
    }

    private static func findUnicodeCmapSubtables(data: Data, entry: TableEntry) -> (fmt12: Int?, fmt4: Int?) {
        let base = entry.offset
        let numTables = Int(readU16(data, at: base + 2))
        guard base + 4 + numTables * 8 <= entry.offset + entry.length else { return (nil, nil) }

        var fmt12: Int?
        var fmt4: Int?
        for i in 0..<numTables {
            let rec = base + 4 + i * 8
            let platform = readU16(data, at: rec)
            let encoding = readU16(data, at: rec + 2)
            let relOff = Int(readU32(data, at: rec + 4))
            let subOff = base + relOff
            guard subOff + 6 <= entry.offset + entry.length else { continue }
            let isUnicode = platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10))
            guard isUnicode else { continue }
            let format = readU16(data, at: subOff)
            if format == 12 && fmt12 == nil {
                fmt12 = subOff
            } else if format == 4 && fmt4 == nil {
                fmt4 = subOff
            }
        }
        return (fmt12, fmt4)
    }

    private static func parseNames(data: Data, entry: TableEntry) -> (family: String, postScript: String) {
        let base = entry.offset
        guard entry.length >= 6 else { return ("", "") }
        let count = min(Int(readU16(data, at: base + 2)), 256)
        let storageOff = base + Int(readU16(data, at: base + 4))
        guard base + 6 + count * 12 <= base + entry.length else { return ("", "") }

        var family = ""
        var postScript = ""
        for i in 0..<count {
            let rec = base + 6 + i * 12
            let platform = readU16(data, at: rec)
            let nameID = readU16(data, at: rec + 6)
            guard nameID == 1 || nameID == 6 else { continue }
            let len = Int(readU16(data, at: rec + 8))
            let strOff = storageOff + Int(readU16(data, at: rec + 10))
            guard len > 0, strOff >= base, strOff + len <= base + entry.length else { continue }

            let decoded: String
            if platform == 0 || platform == 3 {
                guard len % 2 == 0 else { continue }
                var utf16: [UInt16] = []
                utf16.reserveCapacity(len / 2)
                for p in stride(from: strOff, to: strOff + len, by: 2) {
                    utf16.append(readU16(data, at: p))
                }
                decoded = String(decoding: utf16, as: UTF16.self)
            } else if platform == 1 {
                let bytes = Array(data[strOff..<(strOff + len)])
                decoded = String(decoding: bytes, as: UTF8.self)
            } else {
                continue
            }

            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if nameID == 1 && (family.isEmpty || platform == 3) {
                family = trimmed
            } else if nameID == 6 && (postScript.isEmpty || platform == 3) {
                postScript = trimmed
            }
        }
        return (family, postScript)
    }

    private static func faceDirectoryOffset(in data: Data, ttcIndex: Int) -> Int? {
        guard data.count >= 12 else { return nil }
        if readU32(data, at: 0) == tagTTCF {
            let count = Int(readU32(data, at: 8))
            guard ttcIndex >= 0, ttcIndex < count, 12 + count * 4 <= data.count else {
                return nil
            }
            return Int(readU32(data, at: 12 + ttcIndex * 4))
        }
        return ttcIndex == 0 ? 0 : nil
    }

    @inline(__always)
    private static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    @inline(__always)
    private static func readI16(_ data: Data, at offset: Int) -> Int16 {
        Int16(bitPattern: readU16(data, at: offset))
    }

    @inline(__always)
    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    @inline(__always)
    private static func writeU16(_ data: inout Data, at offset: Int, value: UInt16) {
        data[offset] = UInt8((value >> 8) & 0xFF)
        data[offset + 1] = UInt8(value & 0xFF)
    }

    @inline(__always)
    private static func writeU32(_ data: inout Data, at offset: Int, value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }
}
