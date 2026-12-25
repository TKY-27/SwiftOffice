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

@inline(__always)
private func u16(_ buf: [UInt8], _ off: Int) -> UInt16 { UInt16(buf[off]) | (UInt16(buf[off + 1]) << 8) }

@inline(__always)
private func i16W(_ buf: [UInt8], _ off: Int) -> Int64 { Int64(Int16(bitPattern: u16(buf, off))) }

@inline(__always)
private func u32(_ buf: [UInt8], _ off: Int) -> UInt32 {
    UInt32(buf[off]) | (UInt32(buf[off + 1]) << 8) | (UInt32(buf[off + 2]) << 16) | (UInt32(buf[off + 3]) << 24)
}

@inline(__always)
private func i32W(_ buf: [UInt8], _ off: Int) -> Int64 { Int64(Int32(bitPattern: u32(buf, off))) }

@inline(__always)
private func f32(_ buf: [UInt8], _ off: Int) -> Double {
    let val = Float(bitPattern: u32(buf, off))
    return val.isFinite ? Double(val) : 0.0
}

// MARK: - DIB Bitmap Unpacking

extension MetafileBinary {
    struct DIBCrop {
        let x, y, w, h: Int
    }

    private struct DIBHeaderInfo {
        let headerSize, dibW, dibH, bpp, clrUsed: Int
        let topDown: Bool
        let compression: UInt32
    }

    private struct DIBRasterSpec {
        let dibW, dibH, bpp, rowStride, cropX, cropY, outW, outH: Int
        let topDown: Bool
        let compression: UInt32
        let masks: (UInt32, UInt32, UInt32)
        let palette: [(UInt8, UInt8, UInt8)]
    }

    static func unpackDIB(
        _ bytes: [UInt8], bmiStart: Int, bmiLength: Int, bitsStart: Int, bitsLength: Int,
        srcRect: DIBCrop?, limits: SecurityLimits
    ) throws(OfficeError) -> (rgba: [UInt8], width: Int, height: Int)? {
        guard let hdr = parseDIBHeader(
            bytes, bmiStart: bmiStart, bmiLength: bmiLength, bitsStart: bitsStart, bitsLength: bitsLength
        ) else { return nil }
        guard hdr.dibW <= min(16_384, limits.maxImageDimension),
              hdr.dibH <= min(16_384, limits.maxImageDimension) else {
            throw .limitExceeded("Metafile DIB dimension exceeds security limits")
        }
        let (totalPx, pxOv) = hdr.dibW.multipliedReportingOverflow(by: hdr.dibH)
        guard !pxOv, totalPx <= min(32_000_000, limits.maxImagePixels) else {
            throw .limitExceeded("Metafile DIB pixel count exceeds security limits")
        }
        let (rowBits, rOv) = hdr.dibW.multipliedReportingOverflow(by: hdr.bpp)
        guard !rOv else { return nil }
        let rowStride = ((rowBits + 31) / 32) * 4
        let (neededBytes, bOv) = rowStride.multipliedReportingOverflow(by: hdr.dibH)
        guard !bOv, neededBytes <= bitsLength else { return nil }

        var masks: (UInt32, UInt32, UInt32) = hdr.bpp == 16
            ? (0x7C00, 0x03E0, 0x001F) : (0x00FF_0000, 0x0000_FF00, 0x0000_00FF)
        if hdr.compression == 3 && 52 <= bmiLength {
            let mOff = bmiStart + 40
            masks = (u32(bytes, mOff), u32(bytes, mOff + 4), u32(bytes, mOff + 8))
        }
        let palette = readDIBPalette(
            bytes, bmiStart: bmiStart, bmiLength: bmiLength,
            headerSize: hdr.headerSize, bpp: hdr.bpp, clrUsed: hdr.clrUsed
        )

        let (cropX, cropY, outW, outH): (Int, Int, Int, Int)
        if let sr = srcRect, sr.w > 0, sr.h > 0 {
            let (cx, cy) = (max(0, min(hdr.dibW - 1, sr.x)), max(0, min(hdr.dibH - 1, sr.y)))
            (cropX, cropY, outW, outH) = (cx, cy, max(1, min(hdr.dibW - cx, sr.w)), max(1, min(hdr.dibH - cy, sr.h)))
        } else {
            (cropX, cropY, outW, outH) = (0, 0, hdr.dibW, hdr.dibH)
        }
        let (outBytes, outOv) = (outW * outH).multipliedReportingOverflow(by: 4)
        guard !outOv, outBytes <= limits.maxEntryUncompressedSize else {
            throw .limitExceeded("Metafile DIB RGBA buffer exceeds security limits")
        }

        let spec = DIBRasterSpec(
            dibW: hdr.dibW, dibH: hdr.dibH, bpp: hdr.bpp, rowStride: rowStride,
            cropX: cropX, cropY: cropY, outW: outW, outH: outH,
            topDown: hdr.topDown, compression: hdr.compression, masks: masks, palette: palette
        )
        let rgba = decodeDIBRasterPixels(bytes, bitsStart: bitsStart, outBytes: outBytes, spec: spec)
        return (rgba, outW, outH)
    }

    private static func parseDIBHeader(
        _ bytes: [UInt8], bmiStart: Int, bmiLength: Int, bitsStart: Int, bitsLength: Int
    ) -> DIBHeaderInfo? {
        guard bmiLength >= 12, bmiStart >= 0, bitsStart >= 0,
              bmiStart + bmiLength <= bytes.count, bitsStart + bitsLength <= bytes.count else { return nil }
        let headerSize = Int(clamping: u32(bytes, bmiStart))
        guard headerSize >= 12, headerSize <= bmiLength else { return nil }

        let (dibW, dibH, topDown, bpp): (Int, Int, Bool, Int)
        var (compression, clrUsed) = (UInt32(0), 0)
        if headerSize == 12 {
            guard u16(bytes, bmiStart + 8) == 1 else { return nil }
            (dibW, dibH, topDown, bpp) = (
                Int(u16(bytes, bmiStart + 4)), Int(u16(bytes, bmiStart + 6)), false, Int(u16(bytes, bmiStart + 10))
            )
        } else {
            guard bmiLength >= 40 else { return nil }
            let (rawW, rawH) = (i32W(bytes, bmiStart + 4), i32W(bytes, bmiStart + 8))
            guard rawW > 0, rawH != 0, u16(bytes, bmiStart + 12) == 1 else { return nil }
            (dibW, topDown, dibH) = (Int(clamping: rawW), rawH < 0, Int(clamping: rawH < 0 ? -rawH : rawH))
            bpp = Int(u16(bytes, bmiStart + 14))
            compression = u32(bytes, bmiStart + 16)
            clrUsed = Int(clamping: u32(bytes, bmiStart + 32))
        }
        guard compression == 0 || (compression == 3 && (bpp == 16 || bpp == 32)),
              bpp == 1 || bpp == 4 || bpp == 8 || bpp == 16 || bpp == 24 || bpp == 32 else { return nil }
        return DIBHeaderInfo(
            headerSize: headerSize, dibW: dibW, dibH: dibH, bpp: bpp,
            clrUsed: clrUsed, topDown: topDown, compression: compression
        )
    }

    private static func decodeDIBRasterPixels(
        _ bytes: [UInt8], bitsStart: Int, outBytes: Int, spec: DIBRasterSpec
    ) -> [UInt8] {
        var rgba = [UInt8](repeating: 255, count: outBytes)
        var anyAlpha = false
        for dy in 0..<spec.outH {
            let sy = spec.cropY + dy
            let rowOff = bitsStart + (spec.topDown ? sy : (spec.dibH - 1 - sy)) * spec.rowStride
            let dstRow = dy * spec.outW * 4
            for dx in 0..<spec.outW {
                let (sx, dOff) = (spec.cropX + dx, dstRow + dx * 4)
                switch spec.bpp {
                case 32 where spec.compression == 0:
                    let sOff = rowOff + sx * 4
                    let alpha = bytes[sOff + 3]
                    if alpha != 0 { anyAlpha = true }
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                        bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], alpha
                    )
                case 32:
                    let px = u32(bytes, rowOff + sx * 4)
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                        scaleMask(px, spec.masks.0), scaleMask(px, spec.masks.1), scaleMask(px, spec.masks.2), 255
                    )
                case 24:
                    let sOff = rowOff + sx * 3
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                        bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], 255
                    )
                case 16:
                    let px = UInt32(u16(bytes, rowOff + sx * 2))
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                        scaleMask(px, spec.masks.0), scaleMask(px, spec.masks.1), scaleMask(px, spec.masks.2), 255
                    )
                case 8:
                    let clr = spec.palette[Int(bytes[rowOff + sx])]
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
                case 4:
                    let raw = bytes[rowOff + (sx >> 1)]
                    let clr = spec.palette[(sx & 1) == 0 ? Int(raw >> 4) : Int(raw & 0x0F)]
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
                default:
                    let bit = Int((bytes[rowOff + (sx >> 3)] >> UInt8(7 - (sx & 7))) & 1)
                    let clr = spec.palette[bit]
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
                }
            }
        }
        if spec.bpp == 32 && spec.compression == 0 && !anyAlpha {
            for idx in 0..<(spec.outW * spec.outH) { rgba[idx * 4 + 3] = 255 }
        }
        return rgba
    }

    private static func readDIBPalette(
        _ bytes: [UInt8], bmiStart: Int, bmiLength: Int, headerSize: Int, bpp: Int, clrUsed: Int
    ) -> [(UInt8, UInt8, UInt8)] {
        guard bpp <= 8 else { return [] }
        let (entrySize, maxColors) = (headerSize == 12 ? 3 : 4, 1 << bpp)
        let count = (clrUsed > 0 && clrUsed <= maxColors) ? clrUsed : maxColors
        let palBase = bmiStart + headerSize
        let avail = max(0, (bmiStart + bmiLength - palBase) / entrySize)
        var pal = [(UInt8, UInt8, UInt8)]()
        pal.reserveCapacity(maxColors)
        for idx in 0..<min(count, avail) {
            let off = palBase + idx * entrySize
            pal.append((bytes[off + 2], bytes[off + 1], bytes[off]))
        }
        while pal.count < maxColors {
            let fill: UInt8 = pal.isEmpty ? 0 : 255
            pal.append((fill, fill, fill))
        }
        return pal
    }

    @inline(__always)
    private static func scaleMask(_ px: UInt32, _ mask: UInt32) -> UInt8 {
        guard mask != 0 else { return 0 }
        let shift = mask.trailingZeroBitCount
        let maxVal = mask >> shift
        let raw = (px & mask) >> shift
        return UInt8(clamping: (UInt64(raw) * 255 + UInt64(maxVal / 2)) / UInt64(maxVal))
    }
}

// MARK: - Enhanced Metafile (EMF) Engine

struct EMFEngine {
    let bytes: [UInt8]
    let targetW: Double
    let targetH: Double
    let limits: SecurityLimits

    private var (refLeftDev, refTopDev, refWidthDev, refHeightDev) = (0.0, 0.0, 1.0, 1.0)
    private var (devPxPerMmX, devPxPerMmY) = (96.0 / 25.4, 96.0 / 25.4)
    private var state = GDIState()
    private var savedStack = [GDIState]()
    private var objects = [UInt32: GDIObject]()
    private var inPathBracket = false
    private var bracketSubpaths = [[MetafileSegment]]()
    private var activeSubpath = [MetafileSegment]()
    private var commands = [MetafileCommand]()

    init(bytes: [UInt8], targetW: Double, targetH: Double, limits: SecurityLimits) {
        self.bytes = bytes
        self.targetW = targetW
        self.targetH = targetH
        self.limits = limits
    }

    mutating func run() throws(OfficeError) -> [MetafileCommand] {
        parseHeader()
        let maxRecords = max(limits.maxXMLNodeCount, 100_000)
        var (offset, recordCount) = (0, 0)
        while offset + 8 <= bytes.count {
            recordCount += 1
            if recordCount > maxRecords { throw .limitExceeded("EMF record count exceeds security limit") }
            let recType = u32(bytes, offset)
            let recSize = Int(clamping: u32(bytes, offset + 4))
            guard recSize >= 8, (recSize % 4) == 0 else { throw .unsupportedPicture("Malformed EMF record size") }
            let (recEnd, ov) = offset.addingReportingOverflow(recSize)
            guard !ov, recEnd <= bytes.count else { throw .unsupportedPicture("Truncated EMF record") }
            if recType == 14 { break }
            try dispatchRecord(type: recType, start: offset, end: recEnd)
            offset = recEnd
        }
        return commands
    }

    private mutating func parseHeader() {
        let (bLeft, bTop, bRight, bBottom) = (i32W(bytes, 8), i32W(bytes, 12), i32W(bytes, 16), i32W(bytes, 20))
        let (fLeft, fTop, fRight, fBottom) = (i32W(bytes, 24), i32W(bytes, 28), i32W(bytes, 32), i32W(bytes, 36))
        let (devCx, devCy, mmCx, mmCy) = (i32W(bytes, 72), i32W(bytes, 76), i32W(bytes, 80), i32W(bytes, 84))
        if devCx > 0 && mmCx > 0 { devPxPerMmX = Double(devCx) / Double(mmCx) }
        if devCy > 0 && mmCy > 0 { devPxPerMmY = Double(devCy) / Double(mmCy) }

        let (boundsW, boundsH) = (Double(bRight - bLeft), Double(bBottom - bTop))
        let (frameW, frameH) = (Double(fRight - fLeft), Double(fBottom - fTop))
        if frameW > 0 && frameH > 0 && devCx > 0 && mmCx > 0 && devCy > 0 && mmCy > 0 {
            (refLeftDev, refTopDev) = (Double(fLeft) * 0.01 * devPxPerMmX, Double(fTop) * 0.01 * devPxPerMmY)
            (refWidthDev, refHeightDev) = (frameW * 0.01 * devPxPerMmX, frameH * 0.01 * devPxPerMmY)
        } else if boundsW > 0 && boundsH > 0 {
            (refLeftDev, refTopDev, refWidthDev, refHeightDev) = (Double(bLeft), Double(bTop), boundsW, boundsH)
        } else {
            (refLeftDev, refTopDev, refWidthDev, refHeightDev) = (0.0, 0.0, targetW, targetH)
        }
    }

    private func logicalToTargetPt(_ lx: Double, _ ly: Double) -> (Double, Double) {
        let (wx, wy) = state.worldTransform.apply(x: lx, y: ly)
        let (sx, sy) = effectiveWindowToViewportScale()
        let devX = (wx - Double(state.windowOrgX)) * sx + Double(state.viewportOrgX)
        let devY = (wy - Double(state.windowOrgY)) * sy + Double(state.viewportOrgY)
        return (
            ((devX - refLeftDev) / max(1e-9, refWidthDev)) * targetW,
            ((devY - refTopDev) / max(1e-9, refHeightDev)) * targetH
        )
    }

    private func logicalScaleFactorPt() -> Double {
        let (p0, px, py) = (logicalToTargetPt(0, 0), logicalToTargetPt(1, 0), logicalToTargetPt(0, 1))
        return max(1e-6, (hypot(px.0 - p0.0, px.1 - p0.1) + hypot(py.0 - p0.0, py.1 - p0.1)) * 0.5)
    }

    private func effectiveWindowToViewportScale() -> (Double, Double) {
        switch state.mapMode {
        case 2: return (0.1 * devPxPerMmX, -0.1 * devPxPerMmY)
        case 3: return (0.01 * devPxPerMmX, -0.01 * devPxPerMmY)
        case 4: return (0.254 * devPxPerMmX, -0.254 * devPxPerMmY)
        case 5: return (0.0254 * devPxPerMmX, -0.0254 * devPxPerMmY)
        case 6: return ((25.4 / 1_440.0) * devPxPerMmX, -(25.4 / 1_440.0) * devPxPerMmY)
        case 7, 8:
            let wx = state.windowExtX != 0 ? Double(state.windowExtX) : 1.0
            let wy = state.windowExtY != 0 ? Double(state.windowExtY) : 1.0
            var sx = (state.viewportExtX != 0 ? Double(state.viewportExtX) : wx) / wx
            var sy = (state.viewportExtY != 0 ? Double(state.viewportExtY) : wy) / wy
            if state.mapMode == 7 {
                let mag = min(abs(sx), abs(sy))
                (sx, sy) = (sx < 0 ? -mag : mag, sy < 0 ? -mag : mag)
            }
            return (sx, sy)
        default:
            if state.hasExplicitWindowExt && state.hasExplicitViewportExt
                && state.windowExtX != 0 && state.windowExtY != 0 {
                return (
                    Double(state.viewportExtX) / Double(state.windowExtX),
                    Double(state.viewportExtY) / Double(state.windowExtY)
                )
            }
            return (1.0, 1.0)
        }
    }

    private mutating func dispatchRecord(type: UInt32, start: Int, end: Int) throws(OfficeError) {
        if processStateAndObjectRecord(type: type, start: start, end: end) { return }
        if processPathBracketRecord(type: type, start: start, len: end - start) { return }
        if processPolyRecord(type: type, start: start, end: end) { return }
        try processShapeTextAndBitmapRecord(type: type, start: start, end: end)
    }

    private mutating func processStateAndObjectRecord(type: UInt32, start: Int, end: Int) -> Bool {
        if processViewportAndModeRecord(type: type, start: start, len: end - start) { return true }
        return processTransformAndObjectRecord(type: type, start: start, end: end)
    }

    private mutating func processViewportAndModeRecord(type: UInt32, start: Int, len: Int) -> Bool {
        switch type {
        case 9 where len >= 16:
            let (cx, cy) = (i32W(bytes, start + 8), i32W(bytes, start + 12))
            if cx != 0 { state.windowExtX = cx }
            if cy != 0 { state.windowExtY = cy }
            state.hasExplicitWindowExt = true
        case 10 where len >= 16:
            (state.windowOrgX, state.windowOrgY) = (i32W(bytes, start + 8), i32W(bytes, start + 12))
        case 11 where len >= 16:
            let (cx, cy) = (i32W(bytes, start + 8), i32W(bytes, start + 12))
            if cx != 0 { state.viewportExtX = cx }
            if cy != 0 { state.viewportExtY = cy }
            state.hasExplicitViewportExt = true
        case 12 where len >= 16:
            (state.viewportOrgX, state.viewportOrgY) = (i32W(bytes, start + 8), i32W(bytes, start + 12))
        case 17 where len >= 12: state.mapMode = u32(bytes, start + 8)
        case 18 where len >= 12: state.bkMode = u32(bytes, start + 8)
        case 19 where len >= 12: state.polyFillEvenOdd = u32(bytes, start + 8) != 2
        case 22 where len >= 12: state.textAlign = u32(bytes, start + 8)
        case 24 where len >= 12: state.textColor = MetafileBinary.colorRef(u32(bytes, start + 8))
        case 25 where len >= 12: state.bkColor = MetafileBinary.colorRef(u32(bytes, start + 8))
        case 57 where len >= 12: state.arcCounterClockwise = u32(bytes, start + 8) != 2
        default: return false
        }
        return true
    }

    private mutating func processTransformAndObjectRecord(type: UInt32, start: Int, end: Int) -> Bool {
        let len = end - start
        switch type {
        case 33:
            if savedStack.count >= MetafileBinary.maxSavedDC { savedStack.removeFirst() }
            savedStack.append(state)
        case 34 where len >= 12:
            MetafileBinary.restoreSavedDC(stack: &savedStack, current: &state, relativeIndex: i32W(bytes, start + 8))
        case 35 where len >= 32:
            state.worldTransform = readXForm(at: start + 8)
        case 36 where len >= 36:
            let xf = readXForm(at: start + 8)
            switch u32(bytes, start + 32) {
            case 1: state.worldTransform = .identity
            case 2: state.worldTransform = xf.concatenating(state.worldTransform)
            case 3: state.worldTransform = state.worldTransform.concatenating(xf)
            case 4: state.worldTransform = xf
            default: break
            }
        case 37 where len >= 12:
            selectObject(handle: u32(bytes, start + 8))
        case 38 where len >= 28:
            let wRaw = i32W(bytes, start + 16)
            let pen = MetafileBinary.makePen(
                style: u32(bytes, start + 12), widthLogical: Double(abs(wRaw)), colorRaw: u32(bytes, start + 24)
            )
            storeObject(u32(bytes, start + 8), .pen(pen))
        case 39 where len >= 24:
            let brush = MetafileBinary.makeBrush(style: u32(bytes, start + 12), colorRaw: u32(bytes, start + 16))
            storeObject(u32(bytes, start + 8), .brush(brush))
        case 40 where len >= 12:
            objects.removeValue(forKey: u32(bytes, start + 8))
        case 82:
            parseExtCreateFontW(start: start, end: end)
        case 95:
            parseExtCreatePen(start: start, end: end)
        default: return false
        }
        return true
    }

    private func readXForm(at off: Int) -> GDIAffine {
        GDIAffine(
            m11: f32(bytes, off), m12: f32(bytes, off + 4), m21: f32(bytes, off + 8),
            m22: f32(bytes, off + 12), dx: f32(bytes, off + 16), dy: f32(bytes, off + 20)
        )
    }

    private mutating func storeObject(_ handle: UInt32, _ obj: GDIObject) {
        if handle >= 1 && handle < UInt32(MetafileBinary.maxObjectSlots) { objects[handle] = obj }
    }

    private mutating func selectObject(handle: UInt32) {
        if (handle & 0x8000_0000) != 0 {
            switch handle & 0x7FFF_FFFF {
            case 0, 18: state.brush = .defaultWhite
            case 1: state.brush = .ltGray
            case 2: state.brush = .gray
            case 3: state.brush = .dkGray
            case 4: state.brush = .defaultBlack
            case 5: state.brush = .nullBrush
            case 6: state.pen = .defaultWhite
            case 7, 19: state.pen = .defaultBlack
            case 8: state.pen = .nullPen
            case 10, 11, 12, 13, 14, 16, 17: state.font = .defaultFont
            default: break
            }
            return
        }
        guard let obj = objects[handle] else { return }
        switch obj {
        case .pen(let pen): state.pen = pen
        case .brush(let brush): state.brush = brush
        case .font(let font): state.font = font
        case .placeholder: break
        }
    }
}

extension EMFEngine {
    private enum PolyKind {
        case polyline(rel: Bool), polygon, polyBezier(rel: Bool)
    }

    private mutating func processPathBracketRecord(type: UInt32, start: Int, len: Int) -> Bool {
        switch type {
        case 27 where len >= 16: handleMoveTo(lx: Double(i32W(bytes, start + 8)), ly: Double(i32W(bytes, start + 12)))
        case 54 where len >= 16: handleLineTo(lx: Double(i32W(bytes, start + 8)), ly: Double(i32W(bytes, start + 12)))
        case 59:
            inPathBracket = true
            bracketSubpaths.removeAll(keepingCapacity: true)
            activeSubpath.removeAll(keepingCapacity: true)
        case 60:
            flushActiveSubpath()
            inPathBracket = false
        case 61:
            if !activeSubpath.isEmpty {
                activeSubpath.append(.close)
                flushActiveSubpath()
            }
        case 62, 63, 64:
            flushActiveSubpath()
            emitPathCommand(subpaths: bracketSubpaths, fill: type != 64, stroke: type != 62)
            bracketSubpaths.removeAll(keepingCapacity: true)
        case 68:
            inPathBracket = false
            bracketSubpaths.removeAll(keepingCapacity: true)
            activeSubpath.removeAll(keepingCapacity: true)
        default: return false
        }
        return true
    }

    private mutating func processPolyRecord(type: UInt32, start: Int, end: Int) -> Bool {
        switch type {
        case 2: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyBezier(rel: false))
        case 3: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polygon)
        case 4: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyline(rel: false))
        case 5: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyBezier(rel: true))
        case 6: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyline(rel: true))
        case 7: parsePolyPoly(start: start, end: end, is16Bit: false, closed: false)
        case 8: parsePolyPoly(start: start, end: end, is16Bit: false, closed: true)
        case 85: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyBezier(rel: false))
        case 86: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polygon)
        case 87: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyline(rel: false))
        case 88: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyBezier(rel: true))
        case 89: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyline(rel: true))
        case 90: parsePolyPoly(start: start, end: end, is16Bit: true, closed: false)
        case 91: parsePolyPoly(start: start, end: end, is16Bit: true, closed: true)
        default: return false
        }
        return true
    }

    private mutating func processShapeTextAndBitmapRecord(type: UInt32, start: Int, end: Int) throws(OfficeError) {
        let len = end - start
        switch type {
        case 42 where len >= 24:
            let sub = MetafileBinary.ellipseSubpath(
                left: i32W(bytes, start + 8), top: i32W(bytes, start + 12),
                right: i32W(bytes, start + 16), bottom: i32W(bytes, start + 20), map: logicalToTargetPt
            )
            emitOrRecordClosedShape(sub)
        case 43 where len >= 24:
            let sub = MetafileBinary.rectSubpath(
                left: i32W(bytes, start + 8), top: i32W(bytes, start + 12),
                right: i32W(bytes, start + 16), bottom: i32W(bytes, start + 20), map: logicalToTargetPt
            )
            emitOrRecordClosedShape(sub)
        case 44 where len >= 32:
            let sub = MetafileBinary.roundRectSubpath(
                left: i32W(bytes, start + 8), top: i32W(bytes, start + 12),
                right: i32W(bytes, start + 16), bottom: i32W(bytes, start + 20),
                ew: i32W(bytes, start + 24), eh: i32W(bytes, start + 28), map: logicalToTargetPt
            )
            emitOrRecordClosedShape(sub)
        case 45, 46, 47, 55:
            guard len >= 40 else { break }
            let box = MetafileBinary.Int64Box(
                left: i32W(bytes, start + 8), top: i32W(bytes, start + 12),
                right: i32W(bytes, start + 16), bottom: i32W(bytes, start + 20)
            )
            let kind: MetafileBinary.ArcKind = type == 46 ? .chord : (type == 47 ? .pie : .openArc)
            let segs = MetafileBinary.arcSubpath(
                box: box, startPt: (i32W(bytes, start + 24), i32W(bytes, start + 28)),
                endPt: (i32W(bytes, start + 32), i32W(bytes, start + 36)),
                counterClockwise: state.arcCounterClockwise, kind: kind, map: logicalToTargetPt
            )
            guard !segs.isEmpty else { break }
            if inPathBracket {
                flushActiveSubpath()
                bracketSubpaths.append(segs)
            } else {
                emitPathCommand(subpaths: [segs], fill: kind != .openArc, stroke: true)
            }
        case 76: try parseBitBlt(start: start, end: end)
        case 81: try parseStretchDIBits(start: start, end: end)
        case 83: parseExtTextOut(start: start, end: end, isWide: false)
        case 84: parseExtTextOut(start: start, end: end, isWide: true)
        default: break
        }
    }

    private mutating func parsePolyPoints(start: Int, end: Int, is16Bit: Bool, kind: PolyKind) {
        guard end - start >= 28 else { return }
        let count = Int(clamping: u32(bytes, start + 24))
        let stride = is16Bit ? 4 : 8
        guard count > 0, MetafileBinary.checkArrayBounds(offset: start + 28, count: count, stride: stride, end: end) else { return }
        var pts = [(Double, Double)]()
        pts.reserveCapacity(count)
        for idx in 0..<count {
            let off = start + 28 + idx * stride
            pts.append(is16Bit
                ? (Double(i16W(bytes, off)), Double(i16W(bytes, off + 2)))
                : (Double(i32W(bytes, off)), Double(i32W(bytes, off + 4))))
        }
        switch kind {
        case .polyline(let rel): applyPolylinePoints(pts, rel: rel)
        case .polygon: applyPolygonPoints(pts)
        case .polyBezier(let rel): applyPolyBezierPoints(pts, rel: rel)
        }
    }

    private mutating func applyPolylinePoints(_ pts: [(Double, Double)], rel: Bool) {
        var segs = [MetafileSegment]()
        if rel {
            if !inPathBracket || activeSubpath.isEmpty {
                let p0 = logicalToTargetPt(state.curX, state.curY)
                segs.append(.moveTo(p0.0, p0.1))
            }
            for pt in pts {
                let mp = logicalToTargetPt(pt.0, pt.1)
                segs.append(.lineTo(mp.0, mp.1))
            }
        } else if inPathBracket || pts.count >= 2 {
            let p0 = logicalToTargetPt(pts[0].0, pts[0].1)
            segs.append(.moveTo(p0.0, p0.1))
            for pt in pts.dropFirst() {
                let mp = logicalToTargetPt(pt.0, pt.1)
                segs.append(.lineTo(mp.0, mp.1))
            }
        }
        if inPathBracket {
            if !rel { flushActiveSubpath() }
            activeSubpath.append(contentsOf: segs)
        } else if segs.count >= 2 {
            emitPathCommand(subpaths: [segs], fill: false, stroke: true)
        }
        if rel, let last = pts.last { (state.curX, state.curY) = last }
    }

    private mutating func applyPolygonPoints(_ pts: [(Double, Double)]) {
        guard pts.count >= 2 else { return }
        var segs = [MetafileSegment]()
        segs.reserveCapacity(pts.count + 1)
        let p0 = logicalToTargetPt(pts[0].0, pts[0].1)
        segs.append(.moveTo(p0.0, p0.1))
        for pt in pts.dropFirst() {
            let mp = logicalToTargetPt(pt.0, pt.1)
            segs.append(.lineTo(mp.0, mp.1))
        }
        segs.append(.close)
        emitOrRecordClosedShape(segs)
    }

    private mutating func applyPolyBezierPoints(_ pts: [(Double, Double)], rel: Bool) {
        let startIdx: Int
        var segs = [MetafileSegment]()
        if rel {
            guard pts.count >= 3 else { return }
            startIdx = 0
            if !inPathBracket || activeSubpath.isEmpty {
                let p0 = logicalToTargetPt(state.curX, state.curY)
                segs.append(.moveTo(p0.0, p0.1))
            }
        } else {
            guard pts.count >= 4 else { return }
            startIdx = 1
            let p0 = logicalToTargetPt(pts[0].0, pts[0].1)
            segs.append(.moveTo(p0.0, p0.1))
        }
        var idx = startIdx
        var lastLogical: (Double, Double)?
        while idx + 2 < pts.count {
            let c1 = logicalToTargetPt(pts[idx].0, pts[idx].1)
            let c2 = logicalToTargetPt(pts[idx + 1].0, pts[idx + 1].1)
            let ep = logicalToTargetPt(pts[idx + 2].0, pts[idx + 2].1)
            segs.append(.cubicTo(c1.0, c1.1, c2.0, c2.1, ep.0, ep.1))
            lastLogical = pts[idx + 2]
            idx += 3
        }
        if inPathBracket {
            if !rel { flushActiveSubpath() }
            activeSubpath.append(contentsOf: segs)
        } else if segs.count >= 2 {
            emitPathCommand(subpaths: [segs], fill: false, stroke: true)
        }
        if rel, let last = lastLogical { (state.curX, state.curY) = last }
    }

    private mutating func parsePolyPoly(start: Int, end: Int, is16Bit: Bool, closed: Bool) {
        guard end - start >= 32 else { return }
        let (nPolys, totalPts) = (Int(clamping: u32(bytes, start + 24)), Int(clamping: u32(bytes, start + 28)))
        guard nPolys > 0, MetafileBinary.checkArrayBounds(offset: start + 32, count: nPolys, stride: 4, end: end) else { return }
        let (ptsOffset, ptStride) = (start + 32 + nPolys * 4, is16Bit ? 4 : 8)
        guard MetafileBinary.checkArrayBounds(offset: ptsOffset, count: totalPts, stride: ptStride, end: end) else { return }

        var subpaths = [[MetafileSegment]]()
        var ptCursor = 0
        for pIdx in 0..<nPolys {
            let cnt = Int(clamping: u32(bytes, start + 32 + pIdx * 4))
            guard cnt <= totalPts - ptCursor else { return }
            defer { ptCursor += cnt }
            guard cnt >= 2 else { continue }
            var segs = [MetafileSegment]()
            segs.reserveCapacity(cnt + (closed ? 1 : 0))
            for kIdx in 0..<cnt {
                let off = ptsOffset + (ptCursor + kIdx) * ptStride
                let mp = is16Bit
                    ? logicalToTargetPt(Double(i16W(bytes, off)), Double(i16W(bytes, off + 2)))
                    : logicalToTargetPt(Double(i32W(bytes, off)), Double(i32W(bytes, off + 4)))
                segs.append(kIdx == 0 ? .moveTo(mp.0, mp.1) : .lineTo(mp.0, mp.1))
            }
            if closed { segs.append(.close) }
            subpaths.append(segs)
        }
        guard !subpaths.isEmpty else { return }
        if inPathBracket {
            flushActiveSubpath()
            bracketSubpaths.append(contentsOf: subpaths)
        } else {
            emitPathCommand(subpaths: subpaths, fill: closed, stroke: true)
        }
    }

    private mutating func parseExtCreatePen(start: Int, end: Int) {
        guard end - start >= 52 else { return }
        let (ih, penStyle, penWidth) = (u32(bytes, start + 8), u32(bytes, start + 28), Double(u32(bytes, start + 32)))
        let (brushStyle, colorRaw, numEntries) = (u32(bytes, start + 36), u32(bytes, start + 40), Int(clamping: u32(bytes, start + 48)))
        if brushStyle == 1 {
            storeObject(ih, .pen(.nullPen))
            return
        }
        var userDash = [Double]()
        if (penStyle & 0x0F) == 7 && numEntries > 0
            && MetafileBinary.checkArrayBounds(offset: start + 52, count: numEntries, stride: 4, end: end) {
            for idx in 0..<min(numEntries, 16) { userDash.append(Double(u32(bytes, start + 52 + idx * 4))) }
        }
        let pen = MetafileBinary.makePen(
            style: penStyle, widthLogical: penWidth, colorRaw: colorRaw, userDash: userDash
        )
        storeObject(ih, .pen(pen))
    }

    private mutating func parseExtCreateFontW(start: Int, end: Int) {
        guard end - start >= 72 else { return }
        let (ih, rawH) = (u32(bytes, start + 8), i32W(bytes, start + 12))
        let (esc, weight) = (i32W(bytes, start + 20), i32W(bytes, start + 28))
        let italic = bytes[start + 32] != 0
        let charSet = bytes[start + 35]
        let family = MetafileBinary.decodeUTF16LEString(
            bytes, start: start + 40, charCount: min(32, max(0, (end - (start + 40)) / 2)), stopAtNull: true
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        storeObject(ih, .font(GDIFont(
            heightLogical: rawH == 0 ? 12.0 : Double(rawH < 0 ? -rawH : rawH),
            family: family.isEmpty ? nil : family, bold: weight >= 600, italic: italic,
            escapementDeg: -Double(esc) * 0.1, charSet: charSet
        )))
    }

    private mutating func parseExtTextOut(start: Int, end: Int, isWide: Bool) {
        guard end - start >= 76 else { return }
        let (refX, refY) = (Double(i32W(bytes, start + 36)), Double(i32W(bytes, start + 40)))
        let (nChars, offString) = (Int(clamping: u32(bytes, start + 44)), Int(clamping: u32(bytes, start + 48)))
        let fOptions = u32(bytes, start + 52)
        guard nChars > 0, (fOptions & 0x0010) == 0 else { return }
        let (strStart, ov) = start.addingReportingOverflow(offString)
        guard !ov, strStart >= start, strStart <= end else { return }

        let text: String
        if isWide {
            guard MetafileBinary.checkArrayBounds(offset: strStart, count: nChars, stride: 2, end: end) else { return }
            text = MetafileBinary.decodeUTF16LEString(bytes, start: strStart, charCount: nChars, stopAtNull: false)
        } else {
            guard MetafileBinary.checkArrayBounds(offset: strStart, count: nChars, stride: 1, end: end) else { return }
            text = MetafileBinary.decodeMBCSString(
                bytes, start: strStart, count: nChars, charSet: state.font.charSet, stopAtNull: false
            )
        }
        if let cmd = state.buildTextCommand(
            text: text, refX: refX, refY: refY, scale: logicalScaleFactorPt(), map: logicalToTargetPt
        ) {
            commands.append(cmd)
        }
        state.advanceCurrentPosition(pastText: text, advanceOffset: Self.extTextAdvance(
            bytes, recordStart: start, end: end, nChars: nChars, options: fOptions
        ))
    }

    /// Baseline advance from the `EMRTEXT.offDx` array; with `ETO_PDY` (0x2000) entries are (dx, dy)
    /// pairs and both horizontal and vertical offsets advance the current position.
    private static func extTextAdvance(
        _ bytes: [UInt8],
        recordStart: Int,
        end: Int,
        nChars: Int,
        options: UInt32
    ) -> GDIState.TextAdvance? {
        let offDx = Int(clamping: u32(bytes, recordStart + 72))
        guard offDx > 0 else { return nil }
        let (dxStart, overflow) = recordStart.addingReportingOverflow(offDx)
        guard !overflow else { return nil }
        guard (options & 0x2000) != 0 else {
            guard let dx = GDIState.spacingSum(bytes, offset: dxStart, count: nChars, stride: 4, end: end) else {
                return nil
            }
            return GDIState.TextAdvance(dx: dx, dy: 0)
        }
        let (pairCount, pairOv) = nChars.multipliedReportingOverflow(by: 2)
        guard !pairOv, MetafileBinary.checkArrayBounds(offset: dxStart, count: pairCount, stride: 4, end: end) else {
            return nil
        }
        var sumX = 0.0
        var sumY = 0.0
        for index in 0..<nChars {
            sumX += Double(i32W(bytes, dxStart + index * 8))
            sumY += Double(i32W(bytes, dxStart + index * 8 + 4))
        }
        return GDIState.TextAdvance(dx: sumX, dy: sumY)
    }

    private mutating func parseStretchDIBits(start: Int, end: Int) throws(OfficeError) {
        guard end - start >= 80 else { return }
        let (xDest, yDest) = (i32W(bytes, start + 24), i32W(bytes, start + 28))
        let crop = MetafileBinary.DIBCrop(
            x: Int(clamping: i32W(bytes, start + 32)), y: Int(clamping: i32W(bytes, start + 36)),
            w: Int(clamping: i32W(bytes, start + 40)), h: Int(clamping: i32W(bytes, start + 44))
        )
        let (offBmi, cbBmi) = (Int(clamping: u32(bytes, start + 48)), Int(clamping: u32(bytes, start + 52)))
        let (offBits, cbBits) = (Int(clamping: u32(bytes, start + 56)), Int(clamping: u32(bytes, start + 60)))
        let (cxDest, cyDest) = (i32W(bytes, start + 72), i32W(bytes, start + 76))
        guard MetafileBinary.checkSlice(base: start, relOffset: offBmi, length: cbBmi, end: end),
              MetafileBinary.checkSlice(base: start, relOffset: offBits, length: cbBits, end: end),
              let unpacked = try MetafileBinary.unpackDIB(
                  bytes, bmiStart: start + offBmi, bmiLength: cbBmi, bitsStart: start + offBits, bitsLength: cbBits,
                  srcRect: crop, limits: limits
              ) else { return }
        emitBitmapCommand(unpacked: unpacked, xDest: xDest, yDest: yDest, cxDest: cxDest, cyDest: cyDest)
    }

    private mutating func parseBitBlt(start: Int, end: Int) throws(OfficeError) {
        guard end - start >= 100 else { return }
        let (xDest, yDest) = (i32W(bytes, start + 24), i32W(bytes, start + 28))
        let (cxDest, cyDest) = (i32W(bytes, start + 32), i32W(bytes, start + 36))
        let rop = u32(bytes, start + 40)
        let (xSrc, ySrc) = (Int(clamping: i32W(bytes, start + 44)), Int(clamping: i32W(bytes, start + 48)))
        let (offBmi, cbBmi) = (Int(clamping: u32(bytes, start + 84)), Int(clamping: u32(bytes, start + 88)))
        let (offBits, cbBits) = (Int(clamping: u32(bytes, start + 92)), Int(clamping: u32(bytes, start + 96)))
        if MetafileBinary.checkSlice(base: start, relOffset: offBmi, length: cbBmi, end: end),
           MetafileBinary.checkSlice(base: start, relOffset: offBits, length: cbBits, end: end) {
            let crop = MetafileBinary.DIBCrop(
                x: xSrc, y: ySrc,
                w: Int(clamping: cxDest < 0 ? -cxDest : cxDest),
                h: Int(clamping: cyDest < 0 ? -cyDest : cyDest)
            )
            if let unpacked = try MetafileBinary.unpackDIB(
                bytes, bmiStart: start + offBmi, bmiLength: cbBmi, bitsStart: start + offBits, bitsLength: cbBits,
                srcRect: crop, limits: limits
            ) {
                emitBitmapCommand(unpacked: unpacked, xDest: xDest, yDest: yDest, cxDest: cxDest, cyDest: cyDest)
                return
            }
        }
        let patFill: GDIRGBA? = switch rop {
        case 0x0000_0042: (0, 0, 0, 255)
        case 0x00FF_0062: (255, 255, 255, 255)
        case 0x00F0_0021: state.brush.color
        default: nil
        }
        if let fill = patFill, cxDest != 0, cyDest != 0 {
            let sub = MetafileBinary.rectSubpath(
                left: xDest, top: yDest, right: xDest + cxDest, bottom: yDest + cyDest, map: logicalToTargetPt
            )
            commands.append(.path(
                subpaths: [sub], fillRuleEvenOdd: state.polyFillEvenOdd,
                fillRGBA: fill, strokeRGBA: nil, strokeWidthPt: 0, dash: []
            ))
        }
    }

    private mutating func emitBitmapCommand(
        unpacked: (rgba: [UInt8], width: Int, height: Int), xDest: Int64, yDest: Int64, cxDest: Int64, cyDest: Int64
    ) {
        let p0 = logicalToTargetPt(Double(xDest), Double(yDest))
        let p1 = logicalToTargetPt(Double(xDest + cxDest), Double(yDest + cyDest))
        let (wPt, hPt) = (abs(p1.0 - p0.0), abs(p1.1 - p0.1))
        guard wPt > 1e-4, hPt > 1e-4 else { return }
        commands.append(.bitmap(
            rgba: unpacked.rgba, pixelWidth: unpacked.width, pixelHeight: unpacked.height,
            xPt: min(p0.0, p1.0), yPt: min(p0.1, p1.1), widthPt: wPt, heightPt: hPt
        ))
    }

    private mutating func handleMoveTo(lx: Double, ly: Double) {
        (state.curX, state.curY) = (lx, ly)
        if inPathBracket {
            flushActiveSubpath()
            let pt = logicalToTargetPt(lx, ly)
            activeSubpath.append(.moveTo(pt.0, pt.1))
        }
    }

    private mutating func handleLineTo(lx: Double, ly: Double) {
        let (p0, p1) = (logicalToTargetPt(state.curX, state.curY), logicalToTargetPt(lx, ly))
        (state.curX, state.curY) = (lx, ly)
        if inPathBracket {
            if activeSubpath.isEmpty { activeSubpath.append(.moveTo(p0.0, p0.1)) }
            activeSubpath.append(.lineTo(p1.0, p1.1))
        } else {
            emitPathCommand(subpaths: [[.moveTo(p0.0, p0.1), .lineTo(p1.0, p1.1)]], fill: false, stroke: true)
        }
    }

    private mutating func flushActiveSubpath() {
        if activeSubpath.count >= 2 { bracketSubpaths.append(activeSubpath) }
        activeSubpath.removeAll(keepingCapacity: true)
    }

    private mutating func emitOrRecordClosedShape(_ segs: [MetafileSegment]) {
        guard !segs.isEmpty else { return }
        if inPathBracket {
            flushActiveSubpath()
            bracketSubpaths.append(segs)
        } else {
            emitPathCommand(subpaths: [segs], fill: true, stroke: true)
        }
    }

    private mutating func emitPathCommand(subpaths: [[MetafileSegment]], fill: Bool, stroke: Bool) {
        if let cmd = state.buildPathCommand(subpaths: subpaths, fill: fill, stroke: stroke, scale: logicalScaleFactorPt()) {
            commands.append(cmd)
        }
    }
}

// MARK: - TA_UPDATECP current-position tracking (shared by WMF and EMF text records)

extension GDIState {
    struct TextAdvance {
        var dx: Double
        var dy: Double = 0
    }

    /// `TA_UPDATECP` (0x0001): after each text output the current position moves past the text, so
    /// consecutive `TextOut`/`ExtTextOut` calls continue the line instead of overprinting.
    /// `advance` is the summed `(dx, dy)` array in logical units, or `nil` to estimate from the font.
    /// shortcut: assumes MM_TEXT-style axis orientation for escapement; y-flipped mappings drift.
    mutating func advanceCurrentPosition(pastText text: String, advanceOffset: TextAdvance?) {
        guard (textAlign & 0x01) != 0, !text.isEmpty else { return }
        let dx = advanceOffset?.dx ?? MetafileBinary.estimatedTextWidth(text, fontPt: max(1.0, font.heightLogical))
        let dy = advanceOffset?.dy ?? 0
        let radians = font.escapementDeg * .pi / 180.0
        let cosA = cos(radians)
        let sinA = sin(radians)
        curX += dx * cosA - dy * sinA
        curY += dx * sinA + dy * cosA
    }

    mutating func advanceCurrentPosition(pastText text: String, advance dx: Double?) {
        advanceCurrentPosition(pastText: text, advanceOffset: dx.map { TextAdvance(dx: $0, dy: 0) })
    }

    /// Sum of `count` little-endian spacing values (`stride` 2 = Int16 WMF, 4 = Int32 EMF) when the
    /// whole array lies inside the record; `nil` otherwise.
    static func spacingSum(_ bytes: [UInt8], offset: Int, count: Int, stride: Int, end: Int) -> Double? {
        guard count > 0, offset >= 0, MetafileBinary.checkArrayBounds(offset: offset, count: count, stride: stride, end: end) else {
            return nil
        }
        var total: Int64 = 0
        for index in 0..<count {
            let pos = offset + index * stride
            total += stride == 2 ? i16W(bytes, pos) : i32W(bytes, pos)
        }
        return Double(total)
    }
}
