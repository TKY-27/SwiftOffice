import Foundation
import SwiftOfficeCore

// MARK: - Bounds-Checked Binary Reader

struct MediaByteReader {
    let base: UnsafeRawBufferPointer
    let startOffset: Int
    let count: Int

    init(buffer: UnsafeRawBufferPointer, startOffset: Int = 0, count: Int? = nil) {
        self.base = buffer
        let clampedStart = min(max(startOffset, 0), buffer.count)
        self.startOffset = clampedStart
        let maxRemaining = buffer.count - clampedStart
        if let count {
            self.count = min(max(count, 0), maxRemaining)
        } else {
            self.count = maxRemaining
        }
    }

    func slice(offset: Int, length: Int) -> MediaByteReader? {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
            return nil
        }
        return MediaByteReader(buffer: base, startOffset: startOffset + offset, count: length)
    }

    func u8(at offset: Int) -> UInt8? {
        guard offset >= 0, offset < count else { return nil }
        return base[startOffset + offset]
    }

    func u16BE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        let idx = startOffset + offset
        return (UInt16(base[idx]) << 8) | UInt16(base[idx + 1])
    }

    func u16LE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        let idx = startOffset + offset
        return UInt16(base[idx]) | (UInt16(base[idx + 1]) << 8)
    }

    func i16LE(at offset: Int) -> Int16? {
        u16LE(at: offset).map { Int16(bitPattern: $0) }
    }

    func u24LE(at offset: Int) -> Int? {
        guard offset >= 0, offset <= count - 3 else { return nil }
        let idx = startOffset + offset
        return Int(base[idx]) | (Int(base[idx + 1]) << 8) | (Int(base[idx + 2]) << 16)
    }

    func u32BE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        let idx = startOffset + offset
        return (UInt32(base[idx]) << 24)
            | (UInt32(base[idx + 1]) << 16)
            | (UInt32(base[idx + 2]) << 8)
            | UInt32(base[idx + 3])
    }

    func u32LE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        let idx = startOffset + offset
        return UInt32(base[idx])
            | (UInt32(base[idx + 1]) << 8)
            | (UInt32(base[idx + 2]) << 16)
            | (UInt32(base[idx + 3]) << 24)
    }

    func i32LE(at offset: Int) -> Int32? {
        u32LE(at: offset).map { Int32(bitPattern: $0) }
    }

    func u64BE(at offset: Int) -> UInt64? {
        guard let hi = u32BE(at: offset), let lo = u32BE(at: offset + 4) else { return nil }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    func matches(_ expected: [UInt8], at offset: Int = 0) -> Bool {
        guard offset >= 0, offset <= count, expected.count <= count - offset else {
            return false
        }
        for i in 0..<expected.count where base[startOffset + offset + i] != expected[i] {
            return false
        }
        return true
    }

    func ascii(at offset: Int, count length: Int) -> String? {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
            return nil
        }
        let sub = UnsafeRawBufferPointer(
            rebasing: base[(startOffset + offset)..<(startOffset + offset + length)]
        )
        return String(decoding: sub, as: UTF8.self)
    }
}

// MARK: - Container Header Parsers

enum MediaHeaderParser {
    static let maxSegmentIterations = 1_000
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let gif87a: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]
    private static let gif89a: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]

    static let tagIHDR: UInt32 = 0x49484452
    static let tagPHYs: UInt32 = 0x70485973
    static let tagIDAT: UInt32 = 0x49444154
    static let tagIEND: UInt32 = 0x49454E44
    static let tagRIFF: UInt32 = 0x52494646
    static let tagWEBP: UInt32 = 0x57454250
    static let tagVP8X: UInt32 = 0x56503858
    static let tagVP8L: UInt32 = 0x5650384C
    static let tagVP8S: UInt32 = 0x56503820
    static let tagEXIF: UInt32 = 0x45584946
    static let tagFtyp: UInt32 = 0x66747970
    static let tagMeta: UInt32 = 0x6D657461
    static let tagPitm: UInt32 = 0x7069746D
    static let tagIprp: UInt32 = 0x69707270
    static let tagIpco: UInt32 = 0x6970636F
    static let tagIpma: UInt32 = 0x69706D61
    static let tagIspe: UInt32 = 0x69737065
    static let tagIrot: UInt32 = 0x69726F74

    static let heicBrands: Set<UInt32> = [
        0x68656963, 0x68656978, 0x6D696631, 0x68657663, 0x68657678, 0x6D736631
    ]

    static func parse(reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        if reader.matches(pngSignature) { return try parsePNG(reader) }
        if reader.matches([0xFF, 0xD8]) { return try parseJPEG(reader) }
        if reader.matches(gif87a) || reader.matches(gif89a) { return try parseGIF(reader) }
        if reader.matches([0x42, 0x4D]) { return try parseBMP(reader) }
        if reader.matches([0x49, 0x49, 0x2A, 0x00]) || reader.matches([0x4D, 0x4D, 0x00, 0x2A]) {
            return try parseTIFF(reader)
        }
        if let emfMeta = parseEMFIfApplicable(reader) { return emfMeta }
        if let wmfMeta = parseWMFIfApplicable(reader) { return wmfMeta }
        if reader.u32BE(at: 0) == tagRIFF && reader.u32BE(at: 8) == tagWEBP {
            return try parseWebP(reader)
        }
        if isHEICContainer(reader) { return try parseHEIC(reader) }
        if let svgMeta = try parseSVGIfApplicable(reader) { return svgMeta }
        throw .unsupportedMediaFormat("Unrecognized or unsupported image header")
    }

    // MARK: EMF & WMF Vector Metafiles

    private static func parseEMFIfApplicable(_ reader: MediaByteReader) -> ImageMetadata? {
        guard reader.count >= 88,
              reader.u32LE(at: 0) == 1,
              reader.u32LE(at: 40) == 0x464D_4520,
              let recSize = reader.u32LE(at: 4),
              recSize == 0 || (recSize >= 88 && recSize % 4 == 0) else {
            return nil
        }

        var pixelWidth = 300
        var pixelHeight = 200
        if let bL = reader.i32LE(at: 8),
           let bT = reader.i32LE(at: 12),
           let bR = reader.i32LE(at: 16),
           let bB = reader.i32LE(at: 20) {
            let bw = Int64(bR) - Int64(bL)
            let bh = Int64(bB) - Int64(bT)
            if bw > 0 && bh > 0 && bw <= 16_384 && bh <= 16_384 {
                pixelWidth = max(1, Int(bw))
                pixelHeight = max(1, Int(bh))
                return ImageMetadata(format: .emf, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
            }
        }
        if let fL = reader.i32LE(at: 24),
           let fT = reader.i32LE(at: 28),
           let fR = reader.i32LE(at: 32),
           let fB = reader.i32LE(at: 36) {
            let fw = abs(Int64(fR) - Int64(fL))
            let fh = abs(Int64(fB) - Int64(fT))
            if fw > 0 && fh > 0 {
                pixelWidth = max(1, min(16_384, Int((Double(fw) * 96.0 / 2540.0).rounded())))
                pixelHeight = max(1, min(16_384, Int((Double(fh) * 96.0 / 2540.0).rounded())))
            }
        }
        return ImageMetadata(format: .emf, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    private static func isStandardWMFHeader(_ reader: MediaByteReader, at offset: Int) -> Bool {
        guard let mtType = reader.u16LE(at: offset),
              let mtHeaderSize = reader.u16LE(at: offset + 2),
              let mtVersion = reader.u16LE(at: offset + 4) else {
            return false
        }
        return (mtType == 1 || mtType == 2)
            && mtHeaderSize == 9
            && (mtVersion == 0 || mtVersion == 0x0100 || mtVersion == 0x0300)
    }

    private static func parseWMFIfApplicable(_ reader: MediaByteReader) -> ImageMetadata? {
        if reader.count >= 22, reader.u32LE(at: 0) == 0x9AC6_CDD7 {
            let left = Int(reader.i16LE(at: 6) ?? 0)
            let top = Int(reader.i16LE(at: 8) ?? 0)
            let right = Int(reader.i16LE(at: 10) ?? 0)
            let bottom = Int(reader.i16LE(at: 12) ?? 0)
            let inch = Int(reader.u16LE(at: 14) ?? 0)
            let unitsPerInch = inch > 0 ? Double(inch) : 1440.0
            let rawW = abs(right - left)
            let rawH = abs(bottom - top)
            let pxW = rawW > 0 ? max(1, min(16_384, Int((Double(rawW) * 96.0 / unitsPerInch).rounded()))) : 300
            let pxH = rawH > 0 ? max(1, min(16_384, Int((Double(rawH) * 96.0 / unitsPerInch).rounded()))) : 200
            return ImageMetadata(format: .wmf, pixelWidth: pxW, pixelHeight: pxH)
        }

        if reader.count >= 18, isStandardWMFHeader(reader, at: 0) {
            let (pxW, pxH) = scanStandardWMFWindowExt(reader)
            return ImageMetadata(format: .wmf, pixelWidth: pxW, pixelHeight: pxH)
        }
        return nil
    }

    private static func scanStandardWMFWindowExt(_ reader: MediaByteReader) -> (Int, Int) {
        var recOff = 18
        for _ in 0..<32 where recOff + 6 <= reader.count {
            guard let recWords = reader.u32LE(at: recOff),
                  let recFunc = reader.u16LE(at: recOff + 4),
                  recWords >= 3, recFunc != 0x0000 else { break }
            if recFunc == 0x020C, recWords >= 5,
               let yExt = reader.i16LE(at: recOff + 6),
               let xExt = reader.i16LE(at: recOff + 8),
               xExt != 0, yExt != 0 {
                return (min(4_096, abs(Int(xExt))), min(4_096, abs(Int(yExt))))
            }
            let byteStep = Int(min(recWords, 1_000_000)) * 2
            if recOff + byteStep > reader.count { break }
            recOff += byteStep
        }
        return (300, 200)
    }
}

// MARK: - Raster & Vector Header Decoders

extension MediaHeaderParser {
    fileprivate static func parsePNG(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 33 else { throw .unsupportedMediaFormat("Truncated PNG header") }
        var width: Int?
        var height: Int?
        var (dpiX, dpiY) = (96.0, 96.0)
        var offset = 8

        for iteration in 0..<maxSegmentIterations {
            guard offset + 12 <= reader.count,
                  let len32 = reader.u32BE(at: offset),
                  let chunkTag = reader.u32BE(at: offset + 4) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Malformed PNG chunk header")
            }
            guard len32 <= UInt32(Int32.max) else {
                throw .unsupportedMediaFormat("PNG chunk length exceeds specification maximum")
            }
            let chunkLen = Int(len32)
            guard chunkLen <= reader.count - (offset + 12) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Truncated PNG chunk")
            }

            let payloadOffset = offset + 8
            if iteration == 0 {
                (width, height) = try readPNGIHDRDimensions(reader, payloadOffset: payloadOffset, tag: chunkTag, len: chunkLen)
            } else if chunkTag == tagPHYs && chunkLen == 9 {
                readPNGPhys(reader, payloadOffset: payloadOffset, dpiX: &dpiX, dpiY: &dpiY)
            } else if chunkTag == tagIDAT || chunkTag == tagIEND {
                break
            }
            offset += 12 + chunkLen
            if offset >= reader.count { break }
        }

        guard let w = width, let h = height else {
            throw .unsupportedMediaFormat("PNG missing IHDR dimensions")
        }
        return ImageMetadata(format: .png, pixelWidth: w, pixelHeight: h, dpiX: dpiX, dpiY: dpiY)
    }

    private static func readPNGIHDRDimensions(
        _ reader: MediaByteReader, payloadOffset: Int, tag: UInt32, len: Int
    ) throws(OfficeError) -> (Int, Int) {
        guard tag == tagIHDR, len >= 13,
              let w32 = reader.u32BE(at: payloadOffset),
              let h32 = reader.u32BE(at: payloadOffset + 4),
              w32 > 0, h32 > 0,
              w32 <= UInt32(Int32.max), h32 <= UInt32(Int32.max) else {
            throw .unsupportedMediaFormat("PNG missing valid initial IHDR chunk")
        }
        return (Int(w32), Int(h32))
    }

    private static func readPNGPhys(
        _ reader: MediaByteReader, payloadOffset: Int, dpiX: inout Double, dpiY: inout Double
    ) {
        guard let ppuX = reader.u32BE(at: payloadOffset),
              let ppuY = reader.u32BE(at: payloadOffset + 4),
              reader.u8(at: payloadOffset + 8) == 1 else { return }
        if ppuX > 0 { dpiX = Double(ppuX) * 0.0254 }
        if ppuY > 0 { dpiY = Double(ppuY) * 0.0254 }
    }

    fileprivate static func parseJPEG(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        var width: Int?
        var height: Int?
        var (dpiX, dpiY, hasJFIFDensity, orientation) = (96.0, 96.0, false, 1)
        var offset = 2

        for _ in 0..<maxSegmentIterations {
            guard offset < reader.count, reader.u8(at: offset) == 0xFF else { break }
            while offset < reader.count, reader.u8(at: offset) == 0xFF { offset += 1 }
            guard let marker = reader.u8(at: offset) else { break }
            offset += 1
            if marker == 0x00 || marker == 0xD9 || marker == 0xDA { break }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }

            guard let segLen16 = reader.u16BE(at: offset), segLen16 >= 2 else {
                throw .unsupportedMediaFormat("Malformed JPEG segment length")
            }
            let payloadLength = Int(segLen16) - 2
            let payloadStart = offset + 2
            guard let payload = reader.slice(offset: payloadStart, length: payloadLength) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Truncated JPEG segment")
            }

            try inspectJPEGSegment(
                marker: marker, payload: payload,
                width: &width, height: &height,
                dpiX: &dpiX, dpiY: &dpiY,
                hasJFIFDensity: &hasJFIFDensity, orientation: &orientation
            )
            offset = payloadStart + payloadLength
        }

        guard let w = width, let h = height else {
            throw .unsupportedMediaFormat("JPEG missing SOF frame dimensions")
        }
        return ImageMetadata(
            format: .jpeg, pixelWidth: w, pixelHeight: h, dpiX: dpiX, dpiY: dpiY, exifOrientation: orientation
        )
    }

    private static func inspectJPEGSegment(
        marker: UInt8,
        payload: MediaByteReader,
        width: inout Int?,
        height: inout Int?,
        dpiX: inout Double,
        dpiY: inout Double,
        hasJFIFDensity: inout Bool,
        orientation: inout Int
    ) throws(OfficeError) {
        if marker == 0xE0 {
            parseJFIFPayload(payload, dpiX: &dpiX, dpiY: &dpiY, hasJFIFDensity: &hasJFIFDensity)
        } else if marker == 0xE1 {
            guard payload.count >= 14,
                  payload.matches([0x45, 0x78, 0x69, 0x66, 0x00, 0x00], at: 0),
                  let tiffSlice = payload.slice(offset: 6, length: payload.count - 6),
                  let tiffInfo = try? parseTIFFFields(tiffSlice, requireDimensions: false) else { return }
            orientation = tiffInfo.orientation
            if !hasJFIFDensity, let rx = tiffInfo.dpiX, let ry = tiffInfo.dpiY { (dpiX, dpiY) = (rx, ry) }
        } else if isSOFMarker(marker) {
            guard payload.count >= 5,
                  let h16 = payload.u16BE(at: 1), let w16 = payload.u16BE(at: 3),
                  w16 > 0, h16 > 0 else {
                throw .unsupportedMediaFormat("Malformed JPEG SOF segment")
            }
            (width, height) = (Int(w16), Int(h16))
        }
    }

    private static func parseJFIFPayload(
        _ payload: MediaByteReader,
        dpiX: inout Double,
        dpiY: inout Double,
        hasJFIFDensity: inout Bool
    ) {
        guard payload.count >= 12,
              payload.matches([0x4A, 0x46, 0x49, 0x46, 0x00], at: 0),
              let units = payload.u8(at: 7),
              let xDen = payload.u16BE(at: 8),
              let yDen = payload.u16BE(at: 10),
              xDen > 0, yDen > 0 else { return }
        if units == 1 {
            (dpiX, dpiY, hasJFIFDensity) = (Double(xDen), Double(yDen), true)
        } else if units == 2 {
            (dpiX, dpiY, hasJFIFDensity) = (Double(xDen) * 2.54, Double(yDen) * 2.54, true)
        }
    }

    private static func isSOFMarker(_ marker: UInt8) -> Bool {
        switch marker {
        case 0xC0...0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF: return true
        default: return false
        }
    }

    fileprivate static func parseGIF(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 10,
              let w16 = reader.u16LE(at: 6),
              let h16 = reader.u16LE(at: 8),
              w16 > 0, h16 > 0 else {
            throw .unsupportedMediaFormat("Malformed GIF logical screen descriptor")
        }
        return ImageMetadata(format: .gif, pixelWidth: Int(w16), pixelHeight: Int(h16))
    }

    fileprivate static func parseBMP(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 22, let dibSize = reader.u32LE(at: 14) else {
            throw .unsupportedMediaFormat("Truncated BMP header")
        }
        var (width, height, dpiX, dpiY) = (0, 0, 96.0, 96.0)
        if dibSize == 12 {
            guard let w16 = reader.u16LE(at: 18), let h16 = reader.u16LE(at: 20) else {
                throw .unsupportedMediaFormat("Truncated BMP OS/2 core header")
            }
            (width, height) = (Int(w16), Int(h16))
        } else if dibSize >= 16 {
            guard reader.count >= 26,
                  let rawW32 = reader.u32LE(at: 18),
                  let rawH32 = reader.u32LE(at: 22) else {
                throw .unsupportedMediaFormat("Truncated BMP DIB info header")
            }
            let signedW = Int32(bitPattern: rawW32)
            let signedH = Int32(bitPattern: rawH32)
            guard signedW > 0, signedH != 0, signedH != Int32.min else {
                throw .unsupportedMediaFormat("Invalid BMP dimensions")
            }
            (width, height) = (Int(signedW), Int(abs(signedH)))
            if dibSize >= 40, reader.count >= 46,
               let xPPM = reader.i32LE(at: 38), let yPPM = reader.i32LE(at: 42) {
                if xPPM > 0 { dpiX = Double(xPPM) * 0.0254 }
                if yPPM > 0 { dpiY = Double(yPPM) * 0.0254 }
            }
        } else {
            throw .unsupportedMediaFormat("Unsupported BMP DIB header size \(dibSize)")
        }
        return ImageMetadata(format: .bmp, pixelWidth: width, pixelHeight: height, dpiX: dpiX, dpiY: dpiY)
    }

    private struct TIFFParsedFields {
        var width: Int?
        var height: Int?
        var orientation: Int = 1
        var dpiX: Double?
        var dpiY: Double?
    }

    fileprivate static func parseTIFF(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        let parsed = try parseTIFFFields(reader, requireDimensions: true)
        guard let w = parsed.width, let h = parsed.height else {
            throw .unsupportedMediaFormat("TIFF IFD0 missing ImageWidth or ImageLength")
        }
        return ImageMetadata(
            format: .tiff, pixelWidth: w, pixelHeight: h,
            dpiX: parsed.dpiX ?? 96.0, dpiY: parsed.dpiY ?? 96.0, exifOrientation: parsed.orientation
        )
    }

    private static func parseTIFFFields(
        _ reader: MediaByteReader,
        requireDimensions: Bool
    ) throws(OfficeError) -> TIFFParsedFields {
        let isLE: Bool
        if reader.matches([0x49, 0x49, 0x2A, 0x00]) {
            isLE = true
        } else if reader.matches([0x4D, 0x4D, 0x00, 0x2A]) {
            isLE = false
        } else {
            throw .unsupportedMediaFormat("Invalid TIFF byte-order header")
        }

        func readU16(_ off: Int) -> UInt16? { isLE ? reader.u16LE(at: off) : reader.u16BE(at: off) }
        func readU32(_ off: Int) -> UInt32? { isLE ? reader.u32LE(at: off) : reader.u32BE(at: off) }

        guard let ifdOff32 = readU32(4), ifdOff32 >= 8, ifdOff32 <= UInt32(Int32.max) else {
            throw .unsupportedMediaFormat("Invalid TIFF IFD0 offset")
        }
        let ifdOff = Int(ifdOff32)
        guard ifdOff <= reader.count - 2, let rawCount = readU16(ifdOff) else {
            throw .unsupportedMediaFormat("Truncated TIFF IFD0 header")
        }

        var fields = TIFFParsedFields()
        var (xRes, yRes, resUnit): (Double?, Double?, Int) = (nil, nil, 2)
        let entryCount = min(Int(rawCount), maxSegmentIterations)

        for idx in 0..<entryCount {
            let ePos = ifdOff + 2 + idx * 12
            guard ePos <= reader.count - 12,
                  let tag = readU16(ePos),
                  let fType = readU16(ePos + 2),
                  let count = readU32(ePos + 4) else {
                if requireDimensions && (fields.width == nil || fields.height == nil) {
                    throw .unsupportedMediaFormat("Truncated TIFF IFD0 entry")
                }
                break
            }
            guard count >= 1 else { continue }
            applyTIFFEntry(
                reader: reader, isLE: isLE, entryPos: ePos, tag: tag, fieldType: fType,
                fields: &fields, xRes: &xRes, yRes: &yRes, resUnit: &resUnit
            )
        }

        if let rx = xRes, let ry = yRes, resUnit == 2 || resUnit == 3 {
            let scale = resUnit == 3 ? 2.54 : 1.0
            (fields.dpiX, fields.dpiY) = (rx * scale, ry * scale)
        }
        return fields
    }

    private static func applyTIFFEntry(
        reader: MediaByteReader,
        isLE: Bool,
        entryPos: Int,
        tag: UInt16,
        fieldType: UInt16,
        fields: inout TIFFParsedFields,
        xRes: inout Double?,
        yRes: inout Double?,
        resUnit: inout Int
    ) {
        let u16 = isLE ? reader.u16LE(at: entryPos + 8) : reader.u16BE(at: entryPos + 8)
        let u32 = isLE ? reader.u32LE(at: entryPos + 8) : reader.u32BE(at: entryPos + 8)
        let scalar: Int?
        switch fieldType {
        case 1: scalar = reader.u8(at: entryPos + 8).map(Int.init)
        case 3: scalar = u16.map(Int.init)
        case 4: scalar = u32.flatMap { $0 <= UInt32(Int32.max) ? Int($0) : nil }
        default: scalar = nil
        }

        switch tag {
        case 0x0100: if let v = scalar, v > 0 { fields.width = v }
        case 0x0101: if let v = scalar, v > 0 { fields.height = v }
        case 0x0112: if let v = scalar, (1...8).contains(v) { fields.orientation = v }
        case 0x0128: if let v = scalar { resUnit = v }
        case 0x011A, 0x011B:
            guard fieldType == 5, let off32 = u32, off32 <= UInt32(max(0, reader.count - 8)) else { return }
            let off = Int(off32)
            let num = isLE ? reader.u32LE(at: off) : reader.u32BE(at: off)
            let den = isLE ? reader.u32LE(at: off + 4) : reader.u32BE(at: off + 4)
            if let num, let den, den > 0 {
                let ratio = Double(num) / Double(den)
                if ratio > 0 {
                    if tag == 0x011A { xRes = ratio } else { yRes = ratio }
                }
            }
        default:
            break
        }
    }

    fileprivate static func parseWebP(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        guard reader.count >= 20 else { throw .unsupportedMediaFormat("Truncated WebP container") }
        var (width, height, orientation, offset): (Int?, Int?, Int, Int) = (nil, nil, 1, 12)

        for _ in 0..<maxSegmentIterations {
            guard offset <= reader.count - 8,
                  let fourCC = reader.u32BE(at: offset),
                  let chunkLen32 = reader.u32LE(at: offset + 4),
                  chunkLen32 <= UInt32(Int32.max) else { break }
            let chunkLen = Int(chunkLen32)
            let payloadStart = offset + 8
            guard let payload = reader.slice(offset: payloadStart, length: chunkLen) else {
                if width != nil { break }
                throw .unsupportedMediaFormat("Truncated WebP chunk")
            }

            if width == nil {
                try parseWebPDimensionChunk(fourCC: fourCC, payload: payload, width: &width, height: &height)
            }
            if fourCC == tagEXIF {
                let tiffSlice = payload.matches([0x45, 0x78, 0x69, 0x66, 0x00, 0x00])
                    ? payload.slice(offset: 6, length: payload.count - 6)
                    : payload
                if let tiffSlice, let info = try? parseTIFFFields(tiffSlice, requireDimensions: false) {
                    orientation = info.orientation
                }
            }
            let paddedLen = chunkLen + (chunkLen & 1)
            guard paddedLen <= reader.count - payloadStart else { break }
            offset = payloadStart + paddedLen
        }

        guard let w = width, let h = height else {
            throw .unsupportedMediaFormat("WebP missing VP8/VP8L/VP8X dimensions")
        }
        return ImageMetadata(format: .webp, pixelWidth: w, pixelHeight: h, exifOrientation: orientation)
    }

    private static func parseWebPDimensionChunk(
        fourCC: UInt32,
        payload: MediaByteReader,
        width: inout Int?,
        height: inout Int?
    ) throws(OfficeError) {
        if fourCC == tagVP8X {
            guard payload.count >= 10,
                  let wMinus1 = payload.u24LE(at: 4),
                  let hMinus1 = payload.u24LE(at: 7) else {
                throw .unsupportedMediaFormat("Malformed WebP VP8X chunk")
            }
            (width, height) = (wMinus1 + 1, hMinus1 + 1)
        } else if fourCC == tagVP8L {
            guard payload.count >= 5, payload.u8(at: 0) == 0x2F, let bits = payload.u32LE(at: 1) else {
                throw .unsupportedMediaFormat("Malformed WebP VP8L chunk")
            }
            (width, height) = (Int(bits & 0x3FFF) + 1, Int((bits >> 14) & 0x3FFF) + 1)
        } else if fourCC == tagVP8S {
            guard payload.count >= 10,
                  let frameTag0 = payload.u8(at: 0), (frameTag0 & 0x01) == 0,
                  payload.matches([0x9D, 0x01, 0x2A], at: 3),
                  let rawW = payload.u16LE(at: 6), let rawH = payload.u16LE(at: 8) else {
                throw .unsupportedMediaFormat("Malformed WebP VP8 keyframe")
            }
            (width, height) = (Int(rawW & 0x3FFF), Int(rawH & 0x3FFF))
        }
    }
}

// MARK: - HEIC & SVG Header Decoders

extension MediaHeaderParser {
    private struct ISOBMFFBox {
        let type: UInt32
        let payload: MediaByteReader
        let nextOffset: Int
    }

    private enum HEICPropertyEntry {
        case ispe(width: Int, height: Int)
        case irot(exifOrientation: Int)
        case other
    }

    fileprivate static func isHEICContainer(_ reader: MediaByteReader) -> Bool {
        guard reader.count >= 12,
              reader.u32BE(at: 4) == tagFtyp,
              let boxHeader = readISOBMFFBox(in: reader, at: 0),
              boxHeader.payload.count >= 4 else { return false }
        if let majorBrand = boxHeader.payload.u32BE(at: 0), heicBrands.contains(majorBrand) { return true }
        var (off, checked) = (8, 0)
        while off <= boxHeader.payload.count - 4 && checked < 64 {
            if let compat = boxHeader.payload.u32BE(at: off), heicBrands.contains(compat) { return true }
            off += 4; checked += 1
        }
        return false
    }

    private static func readISOBMFFBox(in reader: MediaByteReader, at offset: Int) -> ISOBMFFBox? {
        guard offset <= reader.count - 8,
              let size32 = reader.u32BE(at: offset),
              let boxType = reader.u32BE(at: offset + 4) else { return nil }
        let (headerSize, totalSize): (Int, Int)
        if size32 == 1 {
            guard offset <= reader.count - 16,
                  let size64 = reader.u64BE(at: offset + 8),
                  size64 >= 16, size64 <= UInt64(reader.count - offset) else { return nil }
            (headerSize, totalSize) = (16, Int(size64))
        } else if size32 == 0 {
            (headerSize, totalSize) = (8, reader.count - offset)
        } else {
            guard size32 >= 8, Int(size32) <= reader.count - offset else { return nil }
            (headerSize, totalSize) = (8, Int(size32))
        }
        guard let payload = reader.slice(offset: offset + headerSize, length: totalSize - headerSize) else {
            return nil
        }
        return ISOBMFFBox(type: boxType, payload: payload, nextOffset: offset + totalSize)
    }

    fileprivate static func parseHEIC(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata {
        var (topOffset, metaPayload): (Int, MediaByteReader?) = (0, nil)
        for _ in 0..<maxSegmentIterations where topOffset <= reader.count - 8 {
            guard let box = readISOBMFFBox(in: reader, at: topOffset) else { break }
            if box.type == tagMeta { metaPayload = box.payload; break }
            guard box.nextOffset > topOffset else { break }
            topOffset = box.nextOffset
        }
        guard let rawMeta = metaPayload, rawMeta.count >= 12 else {
            throw .unsupportedMediaFormat("HEIC container missing meta box")
        }
        let metaChildren: MediaByteReader
        if let afterFull = rawMeta.slice(offset: 4, length: rawMeta.count - 4),
           readISOBMFFBox(in: afterFull, at: 0) != nil {
            metaChildren = afterFull
        } else {
            metaChildren = rawMeta
        }

        let (primaryItemID, iprp) = try extractHEICPitmAndIprp(metaChildren)
        let (properties, ipma) = extractHEICProperties(iprp)
        let (w, h, orient) = try resolveHEICDimensions(primaryItemID: primaryItemID, properties: properties, ipma: ipma)
        return ImageMetadata(format: .heic, pixelWidth: w, pixelHeight: h, exifOrientation: orient)
    }

    private static func extractHEICPitmAndIprp(
        _ metaChildren: MediaByteReader
    ) throws(OfficeError) -> (UInt32?, MediaByteReader) {
        var (primaryID, iprpPayload, mOff): (UInt32?, MediaByteReader?, Int) = (nil, nil, 0)
        for _ in 0..<maxSegmentIterations where mOff <= metaChildren.count - 8 {
            guard let box = readISOBMFFBox(in: metaChildren, at: mOff) else { break }
            if box.type == tagPitm, let version = box.payload.u8(at: 0) {
                primaryID = version == 0 ? box.payload.u16BE(at: 4).map(UInt32.init) : box.payload.u32BE(at: 4)
            } else if box.type == tagIprp {
                iprpPayload = box.payload
            }
            guard box.nextOffset > mOff else { break }
            mOff = box.nextOffset
        }
        guard let iprp = iprpPayload else {
            throw .unsupportedMediaFormat("HEIC meta box missing item properties (iprp)")
        }
        return (primaryID, iprp)
    }

    private static func extractHEICProperties(
        _ iprp: MediaByteReader
    ) -> ([HEICPropertyEntry], MediaByteReader?) {
        var properties = [HEICPropertyEntry]()
        var (ipmaPayload, pOff): (MediaByteReader?, Int) = (nil, 0)
        for _ in 0..<maxSegmentIterations where pOff <= iprp.count - 8 {
            guard let box = readISOBMFFBox(in: iprp, at: pOff) else { break }
            if box.type == tagIpco {
                var cOff = 0
                for _ in 0..<maxSegmentIterations where cOff <= box.payload.count - 8 {
                    guard let propBox = readISOBMFFBox(in: box.payload, at: cOff) else { break }
                    properties.append(decodeHEICPropertyBox(propBox))
                    guard propBox.nextOffset > cOff else { break }
                    cOff = propBox.nextOffset
                }
            } else if box.type == tagIpma {
                ipmaPayload = box.payload
            }
            guard box.nextOffset > pOff else { break }
            pOff = box.nextOffset
        }
        return (properties, ipmaPayload)
    }

    private static func decodeHEICPropertyBox(_ propBox: ISOBMFFBox) -> HEICPropertyEntry {
        if propBox.type == tagIspe, propBox.payload.count >= 12,
           let w32 = propBox.payload.u32BE(at: 4), let h32 = propBox.payload.u32BE(at: 8),
           w32 > 0, h32 > 0, w32 <= UInt32(Int32.max), h32 <= UInt32(Int32.max) {
            return .ispe(width: Int(w32), height: Int(h32))
        }
        if propBox.type == tagIrot, let angleByte = propBox.payload.u8(at: 0) {
            let exif: Int
            switch angleByte & 0x03 {
            case 1: exif = 8
            case 2: exif = 3
            case 3: exif = 6
            default: exif = 1
            }
            return .irot(exifOrientation: exif)
        }
        return .other
    }

    private static func resolveHEICDimensions(
        primaryItemID: UInt32?,
        properties: [HEICPropertyEntry],
        ipma: MediaByteReader?
    ) throws(OfficeError) -> (Int, Int, Int) {
        var (resW, resH, resOrient): (Int?, Int?, Int) = (nil, nil, 1)
        if let targetID = primaryItemID, let ipma, ipma.count >= 8,
           let version = ipma.u8(at: 0), let flag3 = ipma.u8(at: 3), let count = ipma.u32BE(at: 4) {
            let largeIdx = (flag3 & 0x01) != 0
            var cursor = 8
            for _ in 0..<min(Int(min(count, UInt32(maxSegmentIterations))), maxSegmentIterations) {
                let itemID = version < 1 ? ipma.u16BE(at: cursor).map(UInt32.init) : ipma.u32BE(at: cursor)
                cursor += version < 1 ? 2 : 4
                guard let itemID, let assocCount = ipma.u8(at: cursor) else { break }
                cursor += 1
                for _ in 0..<Int(assocCount) {
                    let pIdx: Int?
                    if largeIdx {
                        pIdx = ipma.u16BE(at: cursor).map { Int($0 & 0x7FFF) }; cursor += 2
                    } else {
                        pIdx = ipma.u8(at: cursor).map { Int($0 & 0x7F) }; cursor += 1
                    }
                    guard let pIdx else { cursor = ipma.count; break }
                    if itemID == targetID, pIdx >= 1, pIdx <= properties.count {
                        switch properties[pIdx - 1] {
                        case .ispe(let w, let h): (resW, resH) = (w, h)
                        case .irot(let o): resOrient = o
                        case .other: break
                        }
                    }
                }
                if itemID == targetID && resW != nil { break }
            }
        }
        if resW == nil || resH == nil {
            for prop in properties {
                switch prop {
                case .ispe(let w, let h):
                    if let cw = resW, let ch = resH, Int64(w) * Int64(h) <= Int64(cw) * Int64(ch) { continue }
                    (resW, resH) = (w, h)
                case .irot(let o) where resOrient == 1:
                    resOrient = o
                default:
                    break
                }
            }
        }
        guard let w = resW, let h = resH else {
            throw .unsupportedMediaFormat("HEIC header missing spatial extents (ispe)")
        }
        return (w, h, resOrient)
    }

    fileprivate static func parseSVGIfApplicable(_ reader: MediaByteReader) throws(OfficeError) -> ImageMetadata? {
        guard let openTag = locateSVGOpenTag(reader) else { return nil }
        let attrW = extractXMLAttribute("width", in: openTag).flatMap(parseSVGLengthInPixels)
        let attrH = extractXMLAttribute("height", in: openTag).flatMap(parseSVGLengthInPixels)
        let vbSize = parseSVGViewBoxSize(openTag)
        let finalW = attrW ?? vbSize?.0 ?? 300.0
        let finalH = attrH ?? vbSize?.1 ?? 150.0
        guard finalW.isFinite, finalH.isFinite, finalW > 0, finalH > 0,
              finalW <= Double(Int32.max), finalH <= Double(Int32.max) else {
            throw .unsupportedMediaFormat("Invalid SVG dimensions")
        }
        return ImageMetadata(format: .svg, pixelWidth: max(1, Int(finalW.rounded())), pixelHeight: max(1, Int(finalH.rounded())))
    }

    private static func locateSVGOpenTag(_ reader: MediaByteReader) -> Substring? {
        var start = reader.matches([0xEF, 0xBB, 0xBF], at: 0) ? 3 : 0
        let ws: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        while start < min(reader.count, 1_024), let b = reader.u8(at: start), ws.contains(b) { start += 1 }
        let inspectLen = min(reader.count - start, 8_192)
        guard inspectLen >= 4, let prefix = reader.ascii(at: start, count: inspectLen) else { return nil }
        let lower = prefix.lowercased()
        guard ["<svg", "<?xml", "<!doctype", "<!--"].contains(where: { lower.hasPrefix($0) }),
              let svgRange = lower.range(of: "<svg") else { return nil }
        if let next = lower[svgRange.upperBound...].first, !(next.isWhitespace || next == ">" || next == "/") {
            return nil
        }
        let fromSVG = prefix[svgRange.lowerBound...]
        return fromSVG.firstIndex(of: ">").map { fromSVG[...$0] } ?? fromSVG
    }

    private static func parseSVGViewBoxSize(_ openTag: Substring) -> (Double, Double)? {
        guard let vb = extractXMLAttribute("viewBox", in: openTag) ?? extractXMLAttribute("viewbox", in: openTag) else {
            return nil
        }
        let parts = vb.split { $0.isWhitespace || $0 == "," }.compactMap { Double($0) }
        guard parts.count == 4, parts[2] > 0, parts[3] > 0, parts[2].isFinite, parts[3].isFinite else { return nil }
        return (parts[2], parts[3])
    }

    private static func extractXMLAttribute(_ name: String, in tag: Substring) -> String? {
        var searchStart = tag.startIndex
        while searchStart < tag.endIndex, let range = tag[searchStart...].range(of: name) {
            let beforeOK = range.lowerBound != tag.startIndex && {
                let prev = tag[tag.index(before: range.lowerBound)]
                return prev.isWhitespace || prev == "\"" || prev == "'"
            }()
            var cursor = range.upperBound
            while cursor < tag.endIndex && tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
            if beforeOK, cursor < tag.endIndex, tag[cursor] == "=" {
                cursor = tag.index(after: cursor)
                while cursor < tag.endIndex && tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
                guard cursor < tag.endIndex, tag[cursor] == "\"" || tag[cursor] == "'" else { return nil }
                let quote = tag[cursor]
                let valStart = tag.index(after: cursor)
                guard let valEnd = tag[valStart...].firstIndex(of: quote) else { return nil }
                return String(tag[valStart..<valEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            searchStart = range.upperBound
        }
        return nil
    }

    private static func parseSVGLengthInPixels(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.hasSuffix("%"), !trimmed.hasSuffix("em") else { return nil }
        let units: [(String, Double)] = [
            ("px", 1.0), ("pt", 96.0 / 72.0), ("pc", 16.0), ("in", 96.0), ("cm", 96.0 / 2.54), ("mm", 96.0 / 25.4)
        ]
        for (suffix, scale) in units where trimmed.hasSuffix(suffix) {
            let numPart = trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard let val = Double(numPart), val.isFinite, val > 0 else { return nil }
            return val * scale
        }
        guard let val = Double(trimmed), val.isFinite, val > 0 else { return nil }
        return val
    }
}
