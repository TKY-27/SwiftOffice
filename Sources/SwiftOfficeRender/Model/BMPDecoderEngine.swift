import Foundation
import SwiftOfficeCore

enum BMPDecoderEngine {
    struct ChannelMasks {
        var rMask: UInt32
        var gMask: UInt32
        var bMask: UInt32
        var aMask: UInt32
    }

    private struct ParsedHeader {
        let pixelOffset: Int
        let dibSize: Int
        let width: Int
        let height: Int
        let topDown: Bool
        let planes: Int
        let bpp: Int
        let compression: UInt32
        let clrUsed: Int
        let dpiX: Double
        let dpiY: Double
    }

    static func decode(_ bytes: [UInt8], limits: SecurityLimits) throws(OfficeError) -> JPEGCodec.DecodedRGBAImage {
        let hdr = try parseHeader(bytes)
        guard isSupportedFormat(hdr) else {
            throw .unsupportedMediaFormat("Unsupported BMP compression or bit depth")
        }

        let pixels = try JPEGCodec.validateDimensions(width: hdr.width, height: hdr.height, limits: limits)
        let (bitsPerRow, o1) = hdr.width.multipliedReportingOverflow(by: hdr.bpp)
        guard !o1 else { throw .securityLimitExceeded("BMP row stride overflow") }
        let rowStride = ((bitsPerRow + 31) / 32) * 4
        let (reqBytes, o2) = rowStride.multipliedReportingOverflow(by: hdr.height)
        guard !o2, hdr.pixelOffset + reqBytes <= bytes.count else {
            throw .unsupportedMediaFormat("BMP pixel data is truncated")
        }

        let masks = try resolveChannelMasks(bytes, hdr: hdr)
        let palette = try readPalette(
            bytes,
            dibSize: hdr.dibSize,
            bpp: hdr.bpp,
            clrUsed: hdr.clrUsed,
            pixelOffset: hdr.pixelOffset
        )
        var rgba = [UInt8](repeating: 255, count: pixels * 4)
        var anyNonZeroAlpha = false

        for dy in 0..<hdr.height {
            let rowStart = hdr.pixelOffset + (hdr.topDown ? dy : (hdr.height - 1 - dy)) * rowStride
            unpackBMPRow(
                bytes,
                rowStart: rowStart,
                width: hdr.width,
                bpp: hdr.bpp,
                compression: hdr.compression,
                masks: masks,
                palette: palette,
                dstRow: dy * hdr.width * 4,
                rgba: &rgba,
                anyAlpha: &anyNonZeroAlpha
            )
        }
        if hdr.bpp == 32 && hdr.compression == 0 && !anyNonZeroAlpha {
            for idx in 0..<pixels { rgba[idx * 4 + 3] = 255 }
        }
        return JPEGCodec.DecodedRGBAImage(
            width: hdr.width,
            height: hdr.height,
            rgba: rgba,
            dpiX: hdr.dpiX,
            dpiY: hdr.dpiY
        )
    }

    private static func isSupportedFormat(_ hdr: ParsedHeader) -> Bool {
        guard hdr.planes == 1, [1, 4, 8, 16, 24, 32].contains(hdr.bpp) else { return false }
        if hdr.compression == 0 { return true }
        return (hdr.compression == 3 || hdr.compression == 6) && (hdr.bpp == 16 || hdr.bpp == 32)
    }

    private static func parseHeader(_ bytes: [UInt8]) throws(OfficeError) -> ParsedHeader {
        guard bytes.count >= 26 else { throw .unsupportedMediaFormat("Truncated BMP header") }
        let (pixelOffset, dibSize) = (Int(u32LE(bytes, 10)), Int(u32LE(bytes, 14)))
        guard dibSize >= 12, 14 + dibSize <= bytes.count, pixelOffset <= bytes.count else {
            throw .unsupportedMediaFormat("Invalid BMP DIB header offset or size")
        }

        if dibSize == 12 {
            return ParsedHeader(
                pixelOffset: pixelOffset,
                dibSize: dibSize,
                width: Int(u16LE(bytes, 18)),
                height: Int(u16LE(bytes, 20)),
                topDown: false,
                planes: Int(u16LE(bytes, 22)),
                bpp: Int(u16LE(bytes, 24)),
                compression: 0,
                clrUsed: 0,
                dpiX: 72.0,
                dpiY: 72.0
            )
        }

        guard bytes.count >= 54 else { throw .unsupportedMediaFormat("Truncated BMP INFOHEADER") }
        let (rawW, rawH) = (Int64(i32LE(bytes, 18)), Int64(i32LE(bytes, 22)))
        guard rawW > 0, rawH != 0 else { throw .unsupportedMediaFormat("Invalid BMP dimensions") }
        let (xPpm, yPpm) = (i32LE(bytes, 38), i32LE(bytes, 42))
        return ParsedHeader(
            pixelOffset: pixelOffset,
            dibSize: dibSize,
            width: Int(clamping: rawW),
            height: Int(clamping: rawH < 0 ? -rawH : rawH),
            topDown: rawH < 0,
            planes: Int(u16LE(bytes, 26)),
            bpp: Int(u16LE(bytes, 28)),
            compression: u32LE(bytes, 30),
            clrUsed: Int(u32LE(bytes, 46)),
            dpiX: xPpm > 0 ? Double(xPpm) * 0.0254 : 72.0,
            dpiY: yPpm > 0 ? Double(yPpm) * 0.0254 : 72.0
        )
    }

    private static func resolveChannelMasks(_ bytes: [UInt8], hdr: ParsedHeader) throws(OfficeError) -> ChannelMasks {
        let defaults = hdr.bpp == 16
            ? ChannelMasks(rMask: 0x7C00, gMask: 0x03E0, bMask: 0x001F, aMask: 0)
            : ChannelMasks(rMask: 0x00FF_0000, gMask: 0x0000_FF00, bMask: 0x0000_00FF, aMask: 0)
        guard hdr.compression == 3 || hdr.compression == 6 else { return defaults }
        let mBase = hdr.dibSize >= 56 ? 54 : (14 + hdr.dibSize)
        guard mBase + 12 <= bytes.count else { throw .unsupportedMediaFormat("Truncated BMP bitfields") }
        let hasAlpha = (hdr.compression == 6 || hdr.dibSize >= 56) && mBase + 16 <= bytes.count
        let aMask = hasAlpha ? u32LE(bytes, mBase + 12) : 0
        return ChannelMasks(
            rMask: u32LE(bytes, mBase),
            gMask: u32LE(bytes, mBase + 4),
            bMask: u32LE(bytes, mBase + 8),
            aMask: aMask
        )
    }

    private static func readPalette(
        _ bytes: [UInt8],
        dibSize: Int,
        bpp: Int,
        clrUsed: Int,
        pixelOffset: Int
    ) throws(OfficeError) -> [(UInt8, UInt8, UInt8)] {
        guard bpp <= 8 else { return [] }
        let (entrySize, maxEntries) = (dibSize == 12 ? 3 : 4, 1 << bpp)
        let count = (clrUsed > 0 && clrUsed <= maxEntries) ? clrUsed : maxEntries
        let palStart = 14 + dibSize
        guard palStart + count * entrySize <= pixelOffset else {
            throw .unsupportedMediaFormat("BMP palette overlaps pixel array")
        }
        var pal = [(UInt8, UInt8, UInt8)]()
        pal.reserveCapacity(maxEntries)
        for idx in 0..<count {
            let off = palStart + idx * entrySize
            pal.append((bytes[off + 2], bytes[off + 1], bytes[off]))
        }
        while pal.count < maxEntries { pal.append((0, 0, 0)) }
        return pal
    }

    private static func unpackBMPRow(
        _ bytes: [UInt8],
        rowStart: Int,
        width: Int,
        bpp: Int,
        compression: UInt32,
        masks: ChannelMasks,
        palette: [(UInt8, UInt8, UInt8)],
        dstRow: Int,
        rgba: inout [UInt8],
        anyAlpha: inout Bool
    ) {
        for dx in 0..<width {
            let dOff = dstRow + dx * 4
            switch bpp {
            case 24:
                let sOff = rowStart + dx * 3
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                    bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], 255
                )
            case 32 where compression == 0:
                let sOff = rowStart + dx * 4
                let alpha = bytes[sOff + 3]
                if alpha != 0 { anyAlpha = true }
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                    bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], alpha
                )
            case 32:
                let px = u32LE(bytes, rowStart + dx * 4)
                let alpha = masks.aMask != 0 ? extractChannel(px, masks.aMask) : 255
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                    extractChannel(px, masks.rMask), extractChannel(px, masks.gMask), extractChannel(px, masks.bMask), alpha
                )
            case 16:
                let px = UInt32(u16LE(bytes, rowStart + dx * 2))
                let alpha = masks.aMask != 0 ? extractChannel(px, masks.aMask) : 255
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                    extractChannel(px, masks.rMask), extractChannel(px, masks.gMask), extractChannel(px, masks.bMask), alpha
                )
            case 8:
                let clr = palette[Int(bytes[rowStart + dx])]
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
            case 4:
                let raw = bytes[rowStart + (dx >> 1)]
                let clr = palette[(dx & 1) == 0 ? Int(raw >> 4) : Int(raw & 0x0F)]
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
            default:
                let clr = palette[Int((bytes[rowStart + (dx >> 3)] >> UInt8(7 - (dx & 7))) & 1)]
                (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
            }
        }
    }

    @inline(__always)
    private static func extractChannel(_ pixel: UInt32, _ mask: UInt32) -> UInt8 {
        guard mask != 0 else { return 0 }
        let shift = mask.trailingZeroBitCount
        let maxVal = mask >> shift
        let raw = (pixel & mask) >> shift
        return UInt8(clamping: (UInt64(raw) * 255 + UInt64(maxVal / 2)) / UInt64(maxVal))
    }

    @inline(__always)
    private static func u16LE(_ buf: [UInt8], _ off: Int) -> UInt16 { UInt16(buf[off]) | (UInt16(buf[off + 1]) << 8) }

    @inline(__always)
    private static func u32LE(_ buf: [UInt8], _ off: Int) -> UInt32 {
        UInt32(buf[off]) | (UInt32(buf[off + 1]) << 8) | (UInt32(buf[off + 2]) << 16) | (UInt32(buf[off + 3]) << 24)
    }

    @inline(__always)
    private static func i32LE(_ buf: [UInt8], _ off: Int) -> Int32 { Int32(bitPattern: u32LE(buf, off)) }
}
