import Foundation
import SwiftOfficeCore

package struct PNGDecodedImage: Sendable {
    package let width: Int
    package let height: Int
    /// 8-bit grayscale (1 byte/pixel) or 8-bit RGB (3 bytes/pixel) ready for PDF `/FlateDecode`.
    package let colorData: Data
    /// `1` (`/DeviceGray`) or `3` (`/DeviceRGB`).
    package let colorComponents: Int
    /// Optional 8-bit grayscale alpha plane (`1` byte/pixel) when non-opaque pixels exist, ready for PDF `/SMask`.
    package let alphaData: Data?
}

package enum PNGCodec {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let tagIHDR: UInt32 = 0x4948_4452
    static let tagPLTE: UInt32 = 0x504C_5445
    static let tagTRNS: UInt32 = 0x7452_4E53
    static let tagPHYS: UInt32 = 0x7048_5973
    static let tagIDAT: UInt32 = 0x4944_4154
    static let tagIEND: UInt32 = 0x4945_4E44

    struct PNGHeader {
        let width: Int
        let height: Int
        let bitDepth: Int
        let colorType: Int
        let interlace: Int

        var samplesPerPixel: Int {
            switch colorType {
            case 0, 3: return 1
            case 2: return 3
            case 4: return 2
            case 6: return 4
            default: return 0
            }
        }

        var bitsPerPixel: Int {
            samplesPerPixel * bitDepth
        }

        var passes: [(x0: Int, y0: Int, dx: Int, dy: Int)] {
            interlace == 1
                ? [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]
                : [(0, 0, 1, 1)]
        }

        // All color and alpha planes fit if the largest output (RGBA) fits.
        func scanlineSize(limit: Int) throws(OfficeError) -> Int {
            let tooLarge = OfficeError.limitExceeded("PNG decoded image exceeds byte limit")
            guard limit >= 0, width <= limit / 4 / height else { throw tooLarge }
            var total = 0
            for pass in passes where pass.x0 < width && pass.y0 < height {
                let columns = (width - 1 - pass.x0) / pass.dx + 1
                let rows = (height - 1 - pass.y0) / pass.dy + 1
                guard columns <= (Int.max - 7) / bitsPerPixel else { throw tooLarge }
                let stride = (columns * bitsPerPixel + 7) / 8 + 1
                guard stride <= (limit - total) / rows else { throw tooLarge }
                total += stride * rows
            }
            return total
        }
    }

    struct ParsedChunks {
        let scanlineSize: Int
        let header: PNGHeader
        let palette: [UInt8]
        let trns: [UInt8]
        let compressedIDAT: Data
    }

    // MARK: - PNG Decoder

    // Uniform pictures routinely exceed the ZIP default. The byte budget still bounds the inflated stream.
    private static func compressionRatio(_ limits: SecurityLimits) -> Int {
        max(limits.maxCompressionRatio, 16_384)
    }

    // PDF rendering normally skips unreadable pictures. Check explicit limits before handing pages to it.
    package static func checkLimits(in elements: [PageElement], limits: SecurityLimits, depth: Int = 0) throws(OfficeError) {
        guard depth <= min(limits.maxXMLDepth, SecurityLimits.standard.maxXMLDepth) else {
            throw .limitExceeded("PDF group nesting exceeds limit")
        }
        for element in elements {
            switch element {
            case .picture(let picture) where picture.image.data.starts(with: signature):
                let data = picture.image.data
                guard data.count <= limits.maxEntryUncompressedSize else { throw .limitExceeded("PNG data exceeds byte limit") }
                let parsed = try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
                    try parseChunks(raw, limits: limits)
                }
                // A PNG can inflate to more than its declared scanlines. PDFDrawing decodes with the default byte limit.
                let budget = min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize)
                if budget < SecurityLimits.standard.maxEntryUncompressedSize {
                    _ = try inflate(parsed, limits: limits)
                }
            case .group(let group):
                try checkLimits(in: group.elements, limits: limits, depth: depth + 1)
            case .preserved(let preserved):
                try checkLimits(in: preserved.fallbackElements, limits: limits, depth: depth + 1)
            default:
                continue
            }
        }
    }

    package static func decode(
        _ data: Data,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> PNGDecodedImage {
        guard data.count >= 33 else {
            throw .unsupportedPicture("Truncated PNG container")
        }
        return try data.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            guard matchesSignature(raw) else {
                throw .unsupportedPicture("Invalid PNG signature")
            }
            let parsed = try parseChunks(raw, limits: limits)
            let rawStream = try inflate(parsed, limits: limits)
            return try unpackPixels(
                header: parsed.header,
                palette: parsed.palette,
                trns: parsed.trns,
                rawStream: rawStream
            )
        }
    }

    private static func inflate(_ parsed: ParsedChunks, limits: SecurityLimits) throws(OfficeError) -> Data {
        let stream = try Compression.zlibDecompress(
            parsed.compressedIDAT,
            maxUncompressedSize: min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize),
            maxCompressionRatio: compressionRatio(limits)
        )
        guard stream.count >= parsed.scanlineSize else { throw .unsupportedPicture("Truncated PNG scanlines") }
        return stream
    }

    // MARK: - PNG Encoder

    package static func encodeRGBA(
        width: Int,
        height: Int,
        rgba: [UInt8],
        dpiX: Double = 96.0,
        dpiY: Double = 96.0
    ) throws(OfficeError) -> Data {
        guard width > 0, height > 0 else {
            throw .unsupportedPicture("Invalid PNG encode dimensions \(width)x\(height)")
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, rgba.count >= pixelCount * 4 else {
            throw .unsupportedPicture("RGBA buffer too small for \(width)x\(height)")
        }

        let rowBytes = width * 4
        var filtered = Data(count: height * (1 + rowBytes))
        filtered.withTypedUnsafeMutableBytes { (outBuf: UnsafeMutableRawBufferPointer) in
            guard let dst = outBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for row in 0..<height {
                let dstRow = dst.advanced(by: row * (1 + rowBytes))
                dstRow[0] = 1 // Sub filter
                let srcBase = row * rowBytes
                for col in 0..<rowBytes {
                    let cur = rgba[srcBase + col]
                    let left: UInt8 = col >= 4 ? rgba[srcBase + col - 4] : 0
                    dstRow[1 + col] = cur &- left
                }
            }
        }

        let compressed = try Compression.zlibCompress(filtered)
        var out = Data()
        out.reserveCapacity(64 + compressed.count)
        out.append(contentsOf: signature)

        var ihdr = [UInt8](repeating: 0, count: 13)
        writeU32BE(UInt32(width), into: &ihdr, at: 0)
        writeU32BE(UInt32(height), into: &ihdr, at: 4)
        ihdr[8] = 8  // bitDepth
        ihdr[9] = 6  // RGBA
        appendChunk(type: tagIHDR, payload: Data(ihdr), into: &out)

        if dpiX.isFinite, dpiY.isFinite, dpiX > 0, dpiY > 0 {
            var phys = [UInt8](repeating: 0, count: 9)
            let ppuX = UInt32(min(max((dpiX / 0.0254).rounded(), 1), Double(UInt32.max)))
            let ppuY = UInt32(min(max((dpiY / 0.0254).rounded(), 1), Double(UInt32.max)))
            writeU32BE(ppuX, into: &phys, at: 0)
            writeU32BE(ppuY, into: &phys, at: 4)
            phys[8] = 1
            appendChunk(type: tagPHYS, payload: Data(phys), into: &out)
        }

        appendChunk(type: tagIDAT, payload: compressed, into: &out)
        appendChunk(type: tagIEND, payload: Data(), into: &out)
        return out
    }
}

// MARK: - Chunk Parsing and CRC-32 Verification

extension PNGCodec {
    fileprivate static func matchesSignature(_ raw: UnsafeRawBufferPointer) -> Bool {
        guard raw.count >= 8 else { return false }
        for idx in 0..<8 where raw[idx] != signature[idx] {
            return false
        }
        return true
    }

    fileprivate static func readU32BE(_ raw: UnsafeRawBufferPointer, at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= raw.count - 4 else { return nil }
        return (UInt32(raw[offset]) << 24)
            | (UInt32(raw[offset + 1]) << 16)
            | (UInt32(raw[offset + 2]) << 8)
            | UInt32(raw[offset + 3])
    }

    fileprivate static func writeU32BE(_ val: UInt32, into buf: inout [UInt8], at offset: Int) {
        buf[offset] = UInt8((val >> 24) & 0xFF)
        buf[offset + 1] = UInt8((val >> 16) & 0xFF)
        buf[offset + 2] = UInt8((val >> 8) & 0xFF)
        buf[offset + 3] = UInt8(val & 0xFF)
    }

    fileprivate static func appendChunk(type: UInt32, payload: Data, into out: inout Data) {
        var header = [UInt8](repeating: 0, count: 8)
        writeU32BE(UInt32(payload.count), into: &header, at: 0)
        writeU32BE(type, into: &header, at: 4)
        out.append(contentsOf: header)
        out.append(payload)

        var typeAndPayload = Data(capacity: 4 + payload.count)
        var typeBytes = [UInt8](repeating: 0, count: 4)
        writeU32BE(type, into: &typeBytes, at: 0)
        typeAndPayload.append(contentsOf: typeBytes)
        typeAndPayload.append(payload)
        let crc = PureCRC32.checksum(typeAndPayload)

        var crcBytes = [UInt8](repeating: 0, count: 4)
        writeU32BE(crc, into: &crcBytes, at: 0)
        out.append(contentsOf: crcBytes)
    }

    private static func requiresCRCVerification(_ chunkType: UInt32) -> Bool {
        chunkType == tagIHDR
            || chunkType == tagPLTE
            || chunkType == tagTRNS
            || chunkType == tagIDAT
            || chunkType == tagIEND
    }

    private static func verifyChunkCRC(
        _ raw: UnsafeRawBufferPointer,
        typeOffset: Int,
        payloadLength: Int
    ) throws(OfficeError) {
        let crcOffset = typeOffset + 4 + payloadLength
        guard let expectedCRC = readU32BE(raw, at: crcOffset) else {
            throw .unsupportedPicture("Truncated PNG chunk CRC")
        }
        let slice = UnsafeRawBufferPointer(rebasing: raw[typeOffset..<crcOffset])
        let actualCRC = PureCRC32.checksum(slice)
        guard actualCRC == expectedCRC else {
            throw .unsupportedPicture("PNG chunk CRC-32 mismatch")
        }
    }

    private static func parseIHDRPayload(
        _ raw: UnsafeRawBufferPointer,
        payloadStart: Int,
        length: Int,
        limits: SecurityLimits
    ) throws(OfficeError) -> PNGHeader {
        guard length == 13,
              let w32 = readU32BE(raw, at: payloadStart),
              let h32 = readU32BE(raw, at: payloadStart + 4),
              w32 > 0, h32 > 0,
              w32 <= UInt32(Int32.max), h32 <= UInt32(Int32.max) else {
            throw .unsupportedPicture("Invalid PNG IHDR")
        }
        let width = Int(w32)
        let height = Int(h32)
        if limits.maxImageDimension > 0 && (width > limits.maxImageDimension || height > limits.maxImageDimension) {
            throw .limitExceeded("PNG dimensions \(width)x\(height) exceed limit")
        }
        let (px, over) = width.multipliedReportingOverflow(by: height)
        if over || (limits.maxImagePixels > 0 && px > limits.maxImagePixels) {
            throw .limitExceeded("PNG pixel count exceeds limit")
        }
        let bd = Int(raw[payloadStart + 8])
        let ct = Int(raw[payloadStart + 9])
        let comp = raw[payloadStart + 10]
        let filt = raw[payloadStart + 11]
        let inter = Int(raw[payloadStart + 12])
        guard comp == 0, filt == 0, inter == 0 || inter == 1,
              isValidBitDepthAndColorType(bitDepth: bd, colorType: ct) else {
            throw .unsupportedPicture("Unsupported PNG colorType=\(ct) bitDepth=\(bd)")
        }
        return PNGHeader(width: width, height: height, bitDepth: bd, colorType: ct, interlace: inter)
    }

    fileprivate static func parseChunks(
        _ raw: UnsafeRawBufferPointer,
        limits: SecurityLimits
    ) throws(OfficeError) -> ParsedChunks {
        let limit = min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize)
        var scanlineSize = 0
        var header: PNGHeader?
        var palette: [UInt8] = []
        var trns: [UInt8] = []
        var idat = Data()
        var offset = 8
        var chunkIndex = 0
        var sawIEND = false

        while offset < raw.count {
            guard offset <= raw.count - 12,
                  let len32 = readU32BE(raw, at: offset),
                  let chunkType = readU32BE(raw, at: offset + 4),
                  len32 <= UInt32(Int32.max) else {
                throw .unsupportedPicture("Malformed or truncated PNG chunk header")
            }
            let len = Int(len32)
            let payloadStart = offset + 8
            guard len <= raw.count - (offset + 12) else {
                throw .unsupportedPicture("Truncated PNG chunk")
            }
            if chunkIndex == 0 && chunkType != tagIHDR {
                throw .unsupportedPicture("PNG first chunk must be IHDR")
            }
            if requiresCRCVerification(chunkType) {
                try verifyChunkCRC(raw, typeOffset: offset + 4, payloadLength: len)
            }
            if chunkType == tagIHDR {
                guard header == nil else { throw .unsupportedPicture("Duplicate PNG IHDR chunk") }
                let parsed = try parseIHDRPayload(raw, payloadStart: payloadStart, length: len, limits: limits)
                scanlineSize = try parsed.scanlineSize(limit: limit)
                header = parsed
            } else if chunkType == tagPLTE {
                guard len > 0, len <= 768, len % 3 == 0 else {
                    throw .unsupportedPicture("Invalid PNG PLTE chunk")
                }
                guard len <= limit else { throw .limitExceeded("PNG palette exceeds byte limit") }
                palette = Array(UnsafeRawBufferPointer(rebasing: raw[payloadStart..<(payloadStart + len)]))
            } else if chunkType == tagTRNS {
                guard len <= limit else { throw .limitExceeded("PNG transparency exceeds byte limit") }
                guard len <= 256 else { throw .unsupportedPicture("Invalid PNG transparency chunk") }
                trns = Array(UnsafeRawBufferPointer(rebasing: raw[payloadStart..<(payloadStart + len)]))
            } else if chunkType == tagIDAT {
                guard len <= limit - idat.count else { throw .limitExceeded("PNG data exceeds byte limit") }
                if let base = raw.baseAddress {
                    idat.append(base.assumingMemoryBound(to: UInt8.self).advanced(by: payloadStart), count: len)
                }
            } else if chunkType == tagIEND {
                guard len == 0 else { throw .unsupportedPicture("Invalid non-empty PNG IEND chunk") }
                sawIEND = true
                break
            }
            offset += 12 + len
            chunkIndex += 1
        }

        guard let resolvedHeader = header, sawIEND, !idat.isEmpty else {
            throw .unsupportedPicture("PNG missing IHDR, IDAT, or IEND chunk")
        }
        // Match the inflater's small-entry exemption, including when preflighting PDF pictures.
        let ratio = compressionRatio(limits)
        if scanlineSize > 65_536, ratio > 0, (scanlineSize - 1) / idat.count >= ratio {
            throw .limitExceeded("PNG compression ratio exceeds limit")
        }
        if resolvedHeader.colorType == 3 && palette.isEmpty {
            throw .unsupportedPicture("Indexed PNG missing PLTE chunk")
        }
        return ParsedChunks(scanlineSize: scanlineSize, header: resolvedHeader, palette: palette, trns: trns, compressedIDAT: idat)
    }

    private static func isValidBitDepthAndColorType(bitDepth: Int, colorType: Int) -> Bool {
        switch colorType {
        case 0: return [1, 2, 4, 8, 16].contains(bitDepth)
        case 2, 4, 6: return bitDepth == 8 || bitDepth == 16
        case 3: return [1, 2, 4, 8].contains(bitDepth)
        default: return false
        }
    }
}

// MARK: - Scanline Unfiltering and Sample Unpacking

extension PNGCodec {
    fileprivate static func unpackPixels(
        header: PNGHeader,
        palette: [UInt8],
        trns: [UInt8],
        rawStream: Data
    ) throws(OfficeError) -> PNGDecodedImage {
        let outComponents = (header.colorType == 0 || header.colorType == 4) ? 1 : 3
        let pixelCount = header.width * header.height
        var colorOut = [UInt8](repeating: 0, count: pixelCount * outComponents)
        var alphaOut = [UInt8](repeating: 255, count: pixelCount)
        var hasNonOpaque = false

        let bpp = max(1, (header.bitsPerPixel + 7) / 8)

        try rawStream.withTypedUnsafeBytes { (raw: UnsafeRawBufferPointer) throws(OfficeError) in
            var streamCursor = 0
            for pass in header.passes {
                guard pass.x0 < header.width, pass.y0 < header.height else { continue }
                let passW = (header.width - 1 - pass.x0) / pass.dx + 1
                let passH = (header.height - 1 - pass.y0) / pass.dy + 1
                let rowBytes = (passW * header.bitsPerPixel + 7) / 8

                var prevRow = [UInt8](repeating: 0, count: rowBytes)
                var curRow = [UInt8](repeating: 0, count: rowBytes)

                for py in 0..<passH {
                    guard streamCursor + 1 + rowBytes <= raw.count else {
                        throw .unsupportedPicture("Truncated PNG scanline data")
                    }
                    let filterType = raw[streamCursor]
                    streamCursor += 1
                    try unfilterRow(
                        filter: filterType,
                        raw: raw,
                        srcOffset: streamCursor,
                        bpp: bpp,
                        prev: prevRow,
                        into: &curRow
                    )
                    streamCursor += rowBytes

                    let dstY = pass.y0 + py * pass.dy
                    decodeRowSamples(
                        header: header,
                        rowBytes: curRow,
                        passWidth: passW,
                        x0: pass.x0,
                        dx: pass.dx,
                        dstY: dstY,
                        palette: palette,
                        trns: trns,
                        outComponents: outComponents,
                        colorOut: &colorOut,
                        alphaOut: &alphaOut,
                        hasNonOpaque: &hasNonOpaque
                    )
                    swap(&prevRow, &curRow)
                }
            }
        }

        return PNGDecodedImage(
            width: header.width,
            height: header.height,
            colorData: Data(colorOut),
            colorComponents: outComponents,
            alphaData: hasNonOpaque ? Data(alphaOut) : nil
        )
    }

    private static func unfilterRow(
        filter: UInt8,
        raw: UnsafeRawBufferPointer,
        srcOffset: Int,
        bpp: Int,
        prev: [UInt8],
        into cur: inout [UInt8]
    ) throws(OfficeError) {
        let count = cur.count
        switch filter {
        case 0:
            for i in 0..<count { cur[i] = raw[srcOffset + i] }
        case 1:
            for i in 0..<count {
                let left: UInt8 = i >= bpp ? cur[i - bpp] : 0
                cur[i] = raw[srcOffset + i] &+ left
            }
        case 2:
            for i in 0..<count { cur[i] = raw[srcOffset + i] &+ prev[i] }
        case 3:
            for i in 0..<count {
                let left = i >= bpp ? Int(cur[i - bpp]) : 0
                let up = Int(prev[i])
                cur[i] = raw[srcOffset + i] &+ UInt8((left + up) >> 1)
            }
        case 4:
            for i in 0..<count {
                let a = i >= bpp ? Int(cur[i - bpp]) : 0
                let b = Int(prev[i])
                let c = i >= bpp ? Int(prev[i - bpp]) : 0
                cur[i] = raw[srcOffset + i] &+ paethPredictor(a: a, b: b, c: c)
            }
        default:
            throw .unsupportedPicture("Unknown PNG scanline filter \(filter)")
        }
    }

    @inline(__always)
    private static func paethPredictor(a: Int, b: Int, c: Int) -> UInt8 {
        let p = a + b - c
        let pa = abs(p - a)
        let pb = abs(p - b)
        let pc = abs(p - c)
        if pa <= pb && pa <= pc { return UInt8(a) }
        if pb <= pc { return UInt8(b) }
        return UInt8(c)
    }

    private static func decodeRowSamples(
        header: PNGHeader,
        rowBytes: [UInt8],
        passWidth: Int,
        x0: Int,
        dx: Int,
        dstY: Int,
        palette: [UInt8],
        trns: [UInt8],
        outComponents: Int,
        colorOut: inout [UInt8],
        alphaOut: inout [UInt8],
        hasNonOpaque: inout Bool
    ) {
        let bd = header.bitDepth
        let maxSample = (1 << min(bd, 8)) - 1
        let grayKey: Int? = (header.colorType == 0 && trns.count >= 2)
            ? ((Int(trns[0]) << 8) | Int(trns[1]))
            : nil
        let rgbKey: (Int, Int, Int)? = (header.colorType == 2 && trns.count >= 6)
            ? ((Int(trns[0]) << 8) | Int(trns[1]), (Int(trns[2]) << 8) | Int(trns[3]), (Int(trns[4]) << 8) | Int(trns[5]))
            : nil

        for px in 0..<passWidth {
            let dstIdx = dstY * header.width + (x0 + px * dx)
            let colorBase = dstIdx * outComponents
            let alpha = decodeSinglePixelSample(
                colorType: header.colorType,
                bitDepth: bd,
                maxSample: maxSample,
                px: px,
                rowBytes: rowBytes,
                palette: palette,
                trns: trns,
                grayKey: grayKey,
                rgbKey: rgbKey,
                colorBase: colorBase,
                colorOut: &colorOut
            )
            alphaOut[dstIdx] = alpha
            if alpha < 255 {
                hasNonOpaque = true
            }
        }
    }

    private static func decodeSinglePixelSample(
        colorType: Int,
        bitDepth bd: Int,
        maxSample: Int,
        px: Int,
        rowBytes: [UInt8],
        palette: [UInt8],
        trns: [UInt8],
        grayKey: Int?,
        rgbKey: (Int, Int, Int)?,
        colorBase: Int,
        colorOut: inout [UInt8]
    ) -> UInt8 {
        switch colorType {
        case 0:
            let rawSample: Int
            if bd < 8 {
                let bitPos = px * bd
                let shift = 8 - bd - (bitPos % 8)
                rawSample = (Int(rowBytes[bitPos / 8]) >> shift) & maxSample
                colorOut[colorBase] = UInt8((rawSample * 255 + maxSample / 2) / maxSample)
            } else if bd == 8 {
                rawSample = Int(rowBytes[px])
                colorOut[colorBase] = rowBytes[px]
            } else {
                rawSample = (Int(rowBytes[px * 2]) << 8) | Int(rowBytes[px * 2 + 1])
                colorOut[colorBase] = rowBytes[px * 2]
            }
            return grayKey == rawSample ? 0 : 255

        case 2:
            if bd == 8 {
                let s = px * 3
                let (r, g, b) = (rowBytes[s], rowBytes[s + 1], rowBytes[s + 2])
                (colorOut[colorBase], colorOut[colorBase + 1], colorOut[colorBase + 2]) = (r, g, b)
                return (rgbKey != nil && rgbKey! == (Int(r), Int(g), Int(b))) ? 0 : 255
            }
            let s = px * 6
            let r16 = (Int(rowBytes[s]) << 8) | Int(rowBytes[s + 1])
            let g16 = (Int(rowBytes[s + 2]) << 8) | Int(rowBytes[s + 3])
            let b16 = (Int(rowBytes[s + 4]) << 8) | Int(rowBytes[s + 5])
            (colorOut[colorBase], colorOut[colorBase + 1], colorOut[colorBase + 2]) = (rowBytes[s], rowBytes[s + 2], rowBytes[s + 4])
            return (rgbKey != nil && rgbKey! == (r16, g16, b16)) ? 0 : 255

        case 3:
            let palIdx: Int
            if bd < 8 {
                let bitPos = px * bd
                let shift = 8 - bd - (bitPos % 8)
                palIdx = (Int(rowBytes[bitPos / 8]) >> shift) & maxSample
            } else {
                palIdx = Int(rowBytes[px])
            }
            let pBase = palIdx * 3
            if pBase + 2 < palette.count {
                colorOut[colorBase] = palette[pBase]
                colorOut[colorBase + 1] = palette[pBase + 1]
                colorOut[colorBase + 2] = palette[pBase + 2]
            }
            return palIdx < trns.count ? trns[palIdx] : 255

        case 4:
            colorOut[colorBase] = bd == 8 ? rowBytes[px * 2] : rowBytes[px * 4]
            return bd == 8 ? rowBytes[px * 2 + 1] : rowBytes[px * 4 + 2]

        case 6:
            if bd == 8 {
                let s = px * 4
                colorOut[colorBase] = rowBytes[s]
                colorOut[colorBase + 1] = rowBytes[s + 1]
                colorOut[colorBase + 2] = rowBytes[s + 2]
                return rowBytes[s + 3]
            }
            let s = px * 8
            colorOut[colorBase] = rowBytes[s]
            colorOut[colorBase + 1] = rowBytes[s + 2]
            colorOut[colorBase + 2] = rowBytes[s + 4]
            return rowBytes[s + 6]

        default:
            return 255
        }
    }
}
