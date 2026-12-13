import Foundation
import SwiftOfficeCore

public enum MetafileSegment: Sendable, Equatable {
    case moveTo(Double, Double)
    case lineTo(Double, Double)
    case cubicTo(Double, Double, Double, Double, Double, Double)
    case close
}

public enum MetafileCommand: Sendable, Equatable {
    case path(
        subpaths: [[MetafileSegment]],
        fillRuleEvenOdd: Bool,
        fillRGBA: (UInt8, UInt8, UInt8, UInt8)?,
        strokeRGBA: (UInt8, UInt8, UInt8, UInt8)?,
        strokeWidthPt: Double,
        dash: [Double]
    )
    case text(
        string: String,
        xPt: Double,
        yPt: Double,
        fontSizePt: Double,
        fontFamily: String?,
        colorRGBA: (UInt8, UInt8, UInt8, UInt8),
        bold: Bool,
        italic: Bool,
        rotationDeg: Double
    )
    case bitmap(
        rgba: [UInt8],
        pixelWidth: Int,
        pixelHeight: Int,
        xPt: Double,
        yPt: Double,
        widthPt: Double,
        heightPt: Double
    )

    public static func == (lhs: MetafileCommand, rhs: MetafileCommand) -> Bool {
        switch (lhs, rhs) {
        case let (.path(s1, eo1, f1, st1, sw1, d1), .path(s2, eo2, f2, st2, sw2, d2)):
            return s1 == s2 && eo1 == eo2 && rgbaEqual(f1, f2) && rgbaEqual(st1, st2) && sw1 == sw2 && d1 == d2
        case let (.text(str1, x1, y1, fs1, ff1, c1, b1, i1, r1), .text(str2, x2, y2, fs2, ff2, c2, b2, i2, r2)):
            return str1 == str2 && x1 == x2 && y1 == y2 && fs1 == fs2 && ff1 == ff2
                && c1 == c2 && b1 == b2 && i1 == i2 && r1 == r2
        case let (.bitmap(b1, pw1, ph1, x1, y1, w1, h1), .bitmap(b2, pw2, ph2, x2, y2, w2, h2)):
            return b1 == b2 && pw1 == pw2 && ph1 == ph2 && x1 == x2 && y1 == y2 && w1 == w2 && h1 == h2
        default:
            return false
        }
    }

    private static func rgbaEqual(_ lhs: (UInt8, UInt8, UInt8, UInt8)?, _ rhs: (UInt8, UInt8, UInt8, UInt8)?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): return true
        case let (.some(c1), .some(c2)): return c1 == c2
        default: return false
        }
    }
}

public enum MetafileDecoder: Sendable {
    public static func isEMF(_ data: Data) -> Bool {
        guard data.count >= 88 else { return false }
        let base = data.startIndex
        let recType = readU32LE(data, at: base)
        let recSize = readU32LE(data, at: base + 4)
        return recType == 0x0000_0001 && recSize >= 88 && (recSize % 4 == 0) && readU32LE(data, at: base + 40) == 0x464D_4520
    }

    public static func isWMF(_ data: Data) -> Bool {
        guard !isEMF(data), data.count >= 18 else { return false }
        let base = data.startIndex
        if data.count >= 40 && readU32LE(data, at: base) == 0x9AC6_CDD7 {
            return hasValidWMFStandardHeader(data, at: base + 22)
        }
        return hasValidWMFStandardHeader(data, at: base)
    }

    public static func decode(
        _ data: Data, targetWidthPt: Double, targetHeightPt: Double, limits: SecurityLimits = .standard
    ) throws(OfficeError) -> [MetafileCommand] {
        if data.count > limits.maxEntryUncompressedSize {
            throw .securityLimitExceeded("Metafile byte count exceeds security limits")
        }
        let safeW = (targetWidthPt.isFinite && targetWidthPt > 0) ? targetWidthPt : 72.0
        let safeH = (targetHeightPt.isFinite && targetHeightPt > 0) ? targetHeightPt : 72.0
        if isEMF(data) {
            var engine = EMFEngine(bytes: [UInt8](data), targetW: safeW, targetH: safeH, limits: limits)
            return try engine.run()
        }
        if isWMF(data) {
            var engine = WMFEngine(bytes: [UInt8](data), targetW: safeW, targetH: safeH, limits: limits)
            return try engine.run()
        }
        throw .unsupportedMediaFormat("Data is neither a valid EMF nor a valid WMF metafile")
    }

    private static func hasValidWMFStandardHeader(_ data: Data, at offset: Data.Index) -> Bool {
        guard data.endIndex - offset >= 18 else { return false }
        let mtType = readU16LE(data, at: offset)
        let mtHeaderSize = readU16LE(data, at: offset + 2)
        let mtVersion = readU16LE(data, at: offset + 4)
        return (mtType == 1 || mtType == 2) && mtHeaderSize == 9
            && (mtVersion == 0x0100 || mtVersion == 0x0300) && readU32LE(data, at: offset + 6) >= 9
    }

    @inline(__always)
    private static func readU16LE(_ data: Data, at idx: Data.Index) -> UInt16 {
        UInt16(data[idx]) | (UInt16(data[idx + 1]) << 8)
    }

    @inline(__always)
    private static func readU32LE(_ data: Data, at idx: Data.Index) -> UInt32 {
        UInt32(data[idx]) | (UInt32(data[idx + 1]) << 8) | (UInt32(data[idx + 2]) << 16) | (UInt32(data[idx + 3]) << 24)
    }
}

private typealias GDIRGBA = (UInt8, UInt8, UInt8, UInt8)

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

private struct GDIAffine: Sendable {
    var m11: Double = 1.0
    var m12: Double = 0.0
    var m21: Double = 0.0
    var m22: Double = 1.0
    var dx: Double = 0.0
    var dy: Double = 0.0

    static let identity = GDIAffine()

    func apply(x: Double, y: Double) -> (Double, Double) { (x * m11 + y * m21 + dx, x * m12 + y * m22 + dy) }

    func concatenating(_ rhs: GDIAffine) -> GDIAffine {
        GDIAffine(
            m11: m11 * rhs.m11 + m12 * rhs.m21, m12: m11 * rhs.m12 + m12 * rhs.m22,
            m21: m21 * rhs.m11 + m22 * rhs.m21, m22: m21 * rhs.m12 + m22 * rhs.m22,
            dx: dx * rhs.m11 + dy * rhs.m21 + rhs.dx, dy: dx * rhs.m12 + dy * rhs.m22 + rhs.dy
        )
    }
}

private struct GDIPen: Sendable {
    var style: UInt32
    var widthLogical: Double
    var color: GDIRGBA?
    var userDash: [Double]

    static let defaultBlack = GDIPen(style: 0, widthLogical: 1.0, color: (0, 0, 0, 255), userDash: [])
    static let defaultWhite = GDIPen(style: 0, widthLogical: 1.0, color: (255, 255, 255, 255), userDash: [])
    static let nullPen = GDIPen(style: 5, widthLogical: 0.0, color: nil, userDash: [])
}

private struct GDIBrush: Sendable {
    var color: GDIRGBA?

    static let defaultWhite = GDIBrush(color: (255, 255, 255, 255))
    static let ltGray = GDIBrush(color: (192, 192, 192, 255))
    static let gray = GDIBrush(color: (128, 128, 128, 255))
    static let dkGray = GDIBrush(color: (64, 64, 64, 255))
    static let defaultBlack = GDIBrush(color: (0, 0, 0, 255))
    static let nullBrush = GDIBrush(color: nil)
}

private struct GDIFont: Sendable {
    var heightLogical: Double
    var family: String?
    var bold: Bool
    var italic: Bool
    var escapementDeg: Double

    static let defaultFont = GDIFont(heightLogical: 12.0, family: "Arial", bold: false, italic: false, escapementDeg: 0.0)
}

private enum GDIObject: Sendable {
    case pen(GDIPen)
    case brush(GDIBrush)
    case font(GDIFont)
    case placeholder
}

private struct GDIState: Sendable {
    var worldTransform: GDIAffine = .identity
    var mapMode: UInt32 = 1
    var windowOrgX: Int64 = 0
    var windowOrgY: Int64 = 0
    var windowExtX: Int64 = 1
    var windowExtY: Int64 = 1
    var viewportOrgX: Int64 = 0
    var viewportOrgY: Int64 = 0
    var viewportExtX: Int64 = 1
    var viewportExtY: Int64 = 1
    var hasExplicitWindowExt = false
    var hasExplicitViewportExt = false
    var polyFillEvenOdd = true
    var arcCounterClockwise = true
    var textAlign: UInt32 = 0
    var textColor: GDIRGBA = (0, 0, 0, 255)
    var bkColor: GDIRGBA = (255, 255, 255, 255)
    var bkMode: UInt32 = 2
    var curX: Double = 0.0
    var curY: Double = 0.0
    var pen: GDIPen = .defaultBlack
    var brush: GDIBrush = .defaultWhite
    var font: GDIFont = .defaultFont

    func buildPathCommand(subpaths: [[MetafileSegment]], fill: Bool, stroke: Bool, scale: Double) -> MetafileCommand? {
        guard !subpaths.isEmpty else { return nil }
        let fillColor = fill ? brush.color : nil
        let strokeColor = stroke ? pen.color : nil
        guard fillColor != nil || strokeColor != nil else { return nil }
        let rawW = pen.widthLogical <= 0 ? 0.75 : (pen.widthLogical * scale)
        let widthPt = strokeColor != nil ? max(0.5, rawW) : 0.0
        let dash = strokeColor != nil ? MetafileBinary.resolveDash(pen: pen, strokeWidthPt: widthPt, scale: scale) : []
        return .path(
            subpaths: subpaths, fillRuleEvenOdd: polyFillEvenOdd,
            fillRGBA: fillColor, strokeRGBA: strokeColor, strokeWidthPt: widthPt, dash: dash
        )
    }

    func buildTextCommand(
        text: String, refX: Double, refY: Double, scale: Double, map: (Double, Double) -> (Double, Double)
    ) -> MetafileCommand? {
        guard !text.isEmpty else { return nil }
        let useCP = (textAlign & 0x01) != 0
        var pt = map(useCP ? curX : refX, useCP ? curY : refY)
        let fontPt = max(1.0, font.heightLogical * scale)
        let vAlign = textAlign & 0x18
        if vAlign == 0x18 { pt.1 -= fontPt * 0.8 } else if vAlign == 0x08 { pt.1 -= fontPt }
        let hAlign = textAlign & 0x06
        if hAlign != 0 {
            let estW = Double(text.count) * fontPt * 0.54
            if hAlign == 0x06 { pt.0 -= estW * 0.5 } else if hAlign == 0x02 { pt.0 -= estW }
        }
        return .text(
            string: text, xPt: pt.0, yPt: pt.1, fontSizePt: fontPt, fontFamily: font.family,
            colorRGBA: textColor, bold: font.bold, italic: font.italic, rotationDeg: font.escapementDeg
        )
    }
}

private enum MetafileBinary {
    static let kappa = 0.5522847498307936
    static let maxSavedDC = 64
    static let maxObjectSlots = 65_536

    @inline(__always)
    static func colorRef(_ raw: UInt32) -> GDIRGBA {
        (UInt8(raw & 0xFF), UInt8((raw >> 8) & 0xFF), UInt8((raw >> 16) & 0xFF), 255)
    }

    static func checkArrayBounds(offset: Int, count: Int, stride: Int, end: Int) -> Bool {
        guard count >= 0, offset >= 0, offset <= end else { return false }
        let (byteCount, ov1) = count.multipliedReportingOverflow(by: stride)
        guard !ov1 else { return false }
        let (limit, ov2) = offset.addingReportingOverflow(byteCount)
        return !ov2 && limit <= end
    }

    static func checkSlice(base: Int, relOffset: Int, length: Int, end: Int) -> Bool {
        guard relOffset >= 0, length > 0 else { return false }
        let (sliceStart, ov1) = base.addingReportingOverflow(relOffset)
        guard !ov1, sliceStart >= base else { return false }
        let (sliceEnd, ov2) = sliceStart.addingReportingOverflow(length)
        return !ov2 && sliceEnd <= end
    }

    static func resolveDash(pen: GDIPen, strokeWidthPt: Double, scale: Double) -> [Double] {
        let unit = max(1.0, strokeWidthPt)
        switch pen.style & 0x0000_000F {
        case 1: return [unit * 4.0, unit * 2.0]
        case 2: return [unit * 1.2, unit * 1.8]
        case 3: return [unit * 4.0, unit * 1.8, unit * 1.2, unit * 1.8]
        case 4: return [unit * 4.0, unit * 1.8, unit * 1.2, unit * 1.8, unit * 1.2, unit * 1.8]
        case 7: return pen.userDash.map { max(0.5, $0 * scale) }
        default: return []
        }
    }

    static func makePen(style: UInt32, widthLogical: Double, colorRaw: UInt32, userDash: [Double] = []) -> GDIPen {
        if (style & 0x0000_000F) == 5 { return .nullPen }
        return GDIPen(style: style, widthLogical: max(0.0, widthLogical), color: colorRef(colorRaw), userDash: userDash)
    }

    static func makeBrush(style: UInt32, colorRaw: UInt32) -> GDIBrush {
        (style == 0 || style == 2) ? GDIBrush(color: colorRef(colorRaw)) : .nullBrush
    }

    private static let cp1252Extra: [UInt32] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
    ]

    static func decodeLatinString(_ bytes: [UInt8], start: Int, count: Int) -> String {
        guard count > 0, checkArrayBounds(offset: start, count: count, stride: 1, end: bytes.count) else { return "" }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(count)
        for idx in start..<(start + count) {
            let raw = bytes[idx]
            if raw == 0 { break }
            if raw >= 0x80 && raw <= 0x9F {
                scalars.append(Unicode.Scalar(cp1252Extra[Int(raw - 0x80)]) ?? Unicode.Scalar(raw))
            } else {
                scalars.append(Unicode.Scalar(raw))
            }
        }
        return String(scalars)
    }

    static func decodeUTF16LEString(_ bytes: [UInt8], start: Int, charCount: Int, stopAtNull: Bool) -> String {
        guard charCount > 0, checkArrayBounds(offset: start, count: charCount, stride: 2, end: bytes.count) else { return "" }
        var units = [UInt16]()
        units.reserveCapacity(charCount)
        for idx in 0..<charCount {
            let code = u16(bytes, start + idx * 2)
            if stopAtNull && code == 0 { break }
            units.append(code)
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func rectSubpath(
        left: Int64, top: Int64, right: Int64, bottom: Int64, map: (Double, Double) -> (Double, Double)
    ) -> [MetafileSegment] {
        let (p0, p1) = (map(Double(left), Double(top)), map(Double(right), Double(top)))
        let (p2, p3) = (map(Double(right), Double(bottom)), map(Double(left), Double(bottom)))
        return [.moveTo(p0.0, p0.1), .lineTo(p1.0, p1.1), .lineTo(p2.0, p2.1), .lineTo(p3.0, p3.1), .close]
    }

    static func ellipseSubpath(
        left: Int64, top: Int64, right: Int64, bottom: Int64, map: (Double, Double) -> (Double, Double)
    ) -> [MetafileSegment] {
        let (cx, cy) = ((Double(left) + Double(right)) * 0.5, (Double(top) + Double(bottom)) * 0.5)
        let (rx, ry) = ((Double(right) - Double(left)) * 0.5, (Double(bottom) - Double(top)) * 0.5)
        let (kx, ky) = (rx * kappa, ry * kappa)
        let (pT, pR, pB, pL) = (map(cx, cy - ry), map(cx + rx, cy), map(cx, cy + ry), map(cx - rx, cy))
        let (c0a, c0b) = (map(cx + kx, cy - ry), map(cx + rx, cy - ky))
        let (c1a, c1b) = (map(cx + rx, cy + ky), map(cx + kx, cy + ry))
        let (c2a, c2b) = (map(cx - kx, cy + ry), map(cx - rx, cy + ky))
        let (c3a, c3b) = (map(cx - rx, cy - ky), map(cx - kx, cy - ry))
        return [
            .moveTo(pT.0, pT.1), .cubicTo(c0a.0, c0a.1, c0b.0, c0b.1, pR.0, pR.1),
            .cubicTo(c1a.0, c1a.1, c1b.0, c1b.1, pB.0, pB.1), .cubicTo(c2a.0, c2a.1, c2b.0, c2b.1, pL.0, pL.1),
            .cubicTo(c3a.0, c3a.1, c3b.0, c3b.1, pT.0, pT.1), .close
        ]
    }

    static func roundRectSubpath(
        left: Int64, top: Int64, right: Int64, bottom: Int64, ew: Int64, eh: Int64,
        map: (Double, Double) -> (Double, Double)
    ) -> [MetafileSegment] {
        let (minX, maxX) = (Double(min(left, right)), Double(max(left, right)))
        let (minY, maxY) = (Double(min(top, bottom)), Double(max(top, bottom)))
        let rx = min((maxX - minX) * 0.5, Double(ew < 0 ? -ew : ew) * 0.5)
        let ry = min((maxY - minY) * 0.5, Double(eh < 0 ? -eh : eh) * 0.5)
        if rx <= 1e-6 || ry <= 1e-6 {
            return rectSubpath(left: left, top: top, right: right, bottom: bottom, map: map)
        }
        let (kx, ky) = (rx * kappa, ry * kappa)
        let (p0, p1) = (map(minX + rx, minY), map(maxX - rx, minY))
        let (c1a, c1b, p2) = (map(maxX - rx + kx, minY), map(maxX, minY + ry - ky), map(maxX, minY + ry))
        let (p3, c3a) = (map(maxX, maxY - ry), map(maxX, maxY - ry + ky))
        let (c3b, p4, p5) = (map(maxX - rx + kx, maxY), map(maxX - rx, maxY), map(minX + rx, maxY))
        let (c5a, c5b, p6) = (map(minX + rx - kx, maxY), map(minX, maxY - ry + ky), map(minX, maxY - ry))
        let (p7, c7a, c7b) = (map(minX, minY + ry), map(minX, minY + ry - ky), map(minX + rx - kx, minY))
        return [
            .moveTo(p0.0, p0.1), .lineTo(p1.0, p1.1),
            .cubicTo(c1a.0, c1a.1, c1b.0, c1b.1, p2.0, p2.1), .lineTo(p3.0, p3.1),
            .cubicTo(c3a.0, c3a.1, c3b.0, c3b.1, p4.0, p4.1), .lineTo(p5.0, p5.1),
            .cubicTo(c5a.0, c5a.1, c5b.0, c5b.1, p6.0, p6.1), .lineTo(p7.0, p7.1),
            .cubicTo(c7a.0, c7a.1, c7b.0, c7b.1, p0.0, p0.1), .close
        ]
    }

    enum ArcKind {
        case openArc, chord, pie
    }

    struct Int64Box {
        let left: Int64
        let top: Int64
        let right: Int64
        let bottom: Int64
    }

    static func arcSubpath(
        box: Int64Box, startPt: (Int64, Int64), endPt: (Int64, Int64),
        counterClockwise: Bool, kind: ArcKind, map: (Double, Double) -> (Double, Double)
    ) -> [MetafileSegment] {
        let (cx, cy) = ((Double(box.left) + Double(box.right)) * 0.5, (Double(box.top) + Double(box.bottom)) * 0.5)
        let (rx, ry) = (abs(Double(box.right) - Double(box.left)) * 0.5, abs(Double(box.bottom) - Double(box.top)) * 0.5)
        guard rx > 1e-6, ry > 1e-6 else { return [] }

        let a0 = atan2((Double(startPt.1) - cy) / ry, (Double(startPt.0) - cx) / rx)
        let a1 = atan2((Double(endPt.1) - cy) / ry, (Double(endPt.0) - cx) / rx)
        var sweep = a1 - a0
        if counterClockwise {
            if sweep >= 0 { sweep -= 2.0 * .pi }
            if abs(sweep) < 1e-7 { sweep = -2.0 * .pi }
        } else {
            if sweep <= 0 { sweep += 2.0 * .pi }
            if abs(sweep) < 1e-7 { sweep = 2.0 * .pi }
        }

        let steps = max(1, Int(ceil(abs(sweep) / (.pi * 0.5))))
        let dTheta = sweep / Double(steps)
        let alpha = (4.0 / 3.0) * tan(dTheta * 0.25)
        var segs = [MetafileSegment]()
        let first = map(cx + rx * cos(a0), cy + ry * sin(a0))
        if kind == .pie {
            let ctr = map(cx, cy)
            segs.append(.moveTo(ctr.0, ctr.1))
            segs.append(.lineTo(first.0, first.1))
        } else {
            segs.append(.moveTo(first.0, first.1))
        }

        for step in 0..<steps {
            let th0 = a0 + Double(step) * dTheta
            let th1 = th0 + dTheta
            let (c0, s0, c1, s1) = (cos(th0), sin(th0), cos(th1), sin(th1))
            let cp1 = map(cx + rx * (c0 - alpha * s0), cy + ry * (s0 + alpha * c0))
            let cp2 = map(cx + rx * (c1 + alpha * s1), cy + ry * (s1 - alpha * c1))
            let ep = map(cx + rx * c1, cy + ry * s1)
            segs.append(.cubicTo(cp1.0, cp1.1, cp2.0, cp2.1, ep.0, ep.1))
        }
        if kind != .openArc { segs.append(.close) }
        return segs
    }

    static func restoreSavedDC(stack: inout [GDIState], current: inout GDIState, relativeIndex: Int64) {
        guard !stack.isEmpty else { return }
        if relativeIndex < 0 {
            let popCount = Int(min(Int64(stack.count), -relativeIndex))
            for _ in 0..<(popCount - 1) { _ = stack.popLast() }
            if let restored = stack.popLast() { current = restored }
        } else if relativeIndex >= 1 && relativeIndex <= Int64(stack.count) {
            let idx = Int(relativeIndex - 1)
            current = stack[idx]
            stack.removeSubrange(idx..<stack.count)
        }
    }

    struct DIBCrop {
        let x: Int
        let y: Int
        let w: Int
        let h: Int
    }

    static func unpackDIB(
        _ bytes: [UInt8], bmiStart: Int, bmiLength: Int, bitsStart: Int, bitsLength: Int,
        srcRect: DIBCrop?, limits: SecurityLimits
    ) throws(OfficeError) -> (rgba: [UInt8], width: Int, height: Int)? {
        guard bmiLength >= 12, bmiStart >= 0, bitsStart >= 0,
              bmiStart + bmiLength <= bytes.count, bitsStart + bitsLength <= bytes.count else { return nil }
        let headerSize = Int(u32(bytes, bmiStart))
        guard headerSize >= 12, headerSize <= bmiLength else { return nil }

        let (dibW, dibH, topDown, bpp): (Int, Int, Bool, Int)
        var (compression, clrUsed) = (UInt32(0), 0)
        if headerSize == 12 {
            guard u16(bytes, bmiStart + 8) == 1 else { return nil }
            (dibW, dibH, topDown, bpp) = (Int(u16(bytes, bmiStart + 4)), Int(u16(bytes, bmiStart + 6)), false, Int(u16(bytes, bmiStart + 10)))
        } else {
            guard bmiLength >= 40 else { return nil }
            let (rawW, rawH) = (i32W(bytes, bmiStart + 4), i32W(bytes, bmiStart + 8))
            guard rawW > 0, rawH != 0, u16(bytes, bmiStart + 12) == 1 else { return nil }
            (dibW, topDown, dibH) = (Int(clamping: rawW), rawH < 0, Int(clamping: rawH < 0 ? -rawH : rawH))
            bpp = Int(u16(bytes, bmiStart + 14))
            compression = u32(bytes, bmiStart + 16)
            clrUsed = Int(u32(bytes, bmiStart + 32))
        }

        guard compression == 0 || (compression == 3 && (bpp == 16 || bpp == 32)),
              bpp == 1 || bpp == 4 || bpp == 8 || bpp == 16 || bpp == 24 || bpp == 32 else { return nil }
        guard dibW <= min(16_384, limits.maxImageDimension), dibH <= min(16_384, limits.maxImageDimension) else {
            throw .securityLimitExceeded("Metafile DIB dimension exceeds security limits")
        }
        let (totalPx, pxOv) = dibW.multipliedReportingOverflow(by: dibH)
        guard !pxOv, totalPx <= min(32_000_000, limits.maxImagePixels) else {
            throw .securityLimitExceeded("Metafile DIB pixel count exceeds security limits")
        }
        let (rowBits, rOv) = dibW.multipliedReportingOverflow(by: bpp)
        guard !rOv else { return nil }
        let rowStride = ((rowBits + 31) / 32) * 4
        let (neededBytes, bOv) = rowStride.multipliedReportingOverflow(by: dibH)
        guard !bOv, neededBytes <= bitsLength else { return nil }

        var masks: (UInt32, UInt32, UInt32) = bpp == 16 ? (0x7C00, 0x03E0, 0x001F) : (0x00FF_0000, 0x0000_FF00, 0x0000_00FF)
        if compression == 3 && headerSize + 12 <= bmiLength {
            let mOff = bmiStart + headerSize
            masks = (u32(bytes, mOff), u32(bytes, mOff + 4), u32(bytes, mOff + 8))
        }
        let palette = readDIBPalette(bytes, bmiStart: bmiStart, bmiLength: bmiLength, headerSize: headerSize, bpp: bpp, clrUsed: clrUsed)

        let (cropX, cropY, outW, outH): (Int, Int, Int, Int)
        if let sr = srcRect, sr.w > 0, sr.h > 0 {
            let cx = max(0, min(dibW - 1, sr.x))
            let cy = max(0, min(dibH - 1, sr.y))
            (cropX, cropY, outW, outH) = (cx, cy, max(1, min(dibW - cx, sr.w)), max(1, min(dibH - cy, sr.h)))
        } else {
            (cropX, cropY, outW, outH) = (0, 0, dibW, dibH)
        }
        let outPixels = outW * outH
        let (outBytes, outOv) = outPixels.multipliedReportingOverflow(by: 4)
        guard !outOv, outBytes <= limits.maxEntryUncompressedSize else {
            throw .securityLimitExceeded("Metafile DIB RGBA buffer exceeds security limits")
        }

        var rgba = [UInt8](repeating: 255, count: outBytes)
        var anyAlpha = false
        for dy in 0..<outH {
            let sy = cropY + dy
            let rowOff = bitsStart + (topDown ? sy : (dibH - 1 - sy)) * rowStride
            let dstRow = dy * outW * 4
            for dx in 0..<outW {
                let (sx, dOff) = (cropX + dx, dstRow + dx * 4)
                switch bpp {
                case 32 where compression == 0:
                    let sOff = rowOff + sx * 4
                    let alpha = bytes[sOff + 3]
                    if alpha != 0 { anyAlpha = true }
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], alpha)
                case 32:
                    let px = u32(bytes, rowOff + sx * 4)
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                        scaleMask(px, masks.0), scaleMask(px, masks.1), scaleMask(px, masks.2), 255
                    )
                case 24:
                    let sOff = rowOff + sx * 3
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (bytes[sOff + 2], bytes[sOff + 1], bytes[sOff], 255)
                case 16:
                    let px = UInt32(u16(bytes, rowOff + sx * 2))
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (
                        scaleMask(px, masks.0), scaleMask(px, masks.1), scaleMask(px, masks.2), 255
                    )
                case 8:
                    let clr = palette[Int(bytes[rowOff + sx])]
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
                case 4:
                    let raw = bytes[rowOff + (sx >> 1)]
                    let clr = palette[(sx & 1) == 0 ? Int(raw >> 4) : Int(raw & 0x0F)]
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
                default:
                    let clr = palette[Int((bytes[rowOff + (sx >> 3)] >> UInt8(7 - (sx & 7))) & 1)]
                    (rgba[dOff], rgba[dOff + 1], rgba[dOff + 2], rgba[dOff + 3]) = (clr.0, clr.1, clr.2, 255)
                }
            }
        }
        if bpp == 32 && compression == 0 && !anyAlpha {
            for idx in 0..<outPixels { rgba[idx * 4 + 3] = 255 }
        }
        return (rgba, outW, outH)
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

private struct EMFEngine {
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
            if recordCount > maxRecords { throw .securityLimitExceeded("EMF record count exceeds security limit") }
            let recType = u32(bytes, offset)
            let recSize = Int(u32(bytes, offset + 4))
            guard recSize >= 8, (recSize % 4) == 0 else { throw .unsupportedMediaFormat("Malformed EMF record size") }
            let (recEnd, ov) = offset.addingReportingOverflow(recSize)
            guard !ov, recEnd <= bytes.count else { throw .unsupportedMediaFormat("Truncated EMF record") }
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
        return (((devX - refLeftDev) / max(1e-9, refWidthDev)) * targetW, ((devY - refTopDev) / max(1e-9, refHeightDev)) * targetH)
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
            if state.hasExplicitWindowExt && state.hasExplicitViewportExt && state.windowExtX != 0 && state.windowExtY != 0 {
                return (Double(state.viewportExtX) / Double(state.windowExtX), Double(state.viewportExtY) / Double(state.windowExtY))
            }
            return (1.0, 1.0)
        }
    }

    private mutating func dispatchRecord(type: UInt32, start: Int, end: Int) throws(OfficeError) {
        if processStateAndObjectRecord(type: type, start: start, end: end) { return }
        if processPathBracketAndPolyRecord(type: type, start: start, end: end) { return }
        try processShapeTextAndBitmapRecord(type: type, start: start, end: end)
    }

    private mutating func processStateAndObjectRecord(type: UInt32, start: Int, end: Int) -> Bool {
        let len = end - start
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
            let pen = MetafileBinary.makePen(style: u32(bytes, start + 12), widthLogical: Double(abs(wRaw)), colorRaw: u32(bytes, start + 24))
            storeObject(u32(bytes, start + 8), .pen(pen))
        case 39 where len >= 24:
            storeObject(u32(bytes, start + 8), .brush(MetafileBinary.makeBrush(style: u32(bytes, start + 12), colorRaw: u32(bytes, start + 16))))
        case 40 where len >= 12:
            objects.removeValue(forKey: u32(bytes, start + 8))
        case 57 where len >= 12:
            state.arcCounterClockwise = u32(bytes, start + 8) != 2
        case 82:
            parseExtCreateFontW(start: start, end: end)
        case 95:
            parseExtCreatePen(start: start, end: end)
        default:
            return false
        }
        return true
    }

    private mutating func processPathBracketAndPolyRecord(type: UInt32, start: Int, end: Int) -> Bool {
        let len = end - start
        switch type {
        case 2: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyBezier(rel: false))
        case 3: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polygon)
        case 4: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyline(rel: false))
        case 5: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyBezier(rel: true))
        case 6: parsePolyPoints(start: start, end: end, is16Bit: false, kind: .polyline(rel: true))
        case 7: parsePolyPoly(start: start, end: end, is16Bit: false, closed: false)
        case 8: parsePolyPoly(start: start, end: end, is16Bit: false, closed: true)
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
        case 85: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyBezier(rel: false))
        case 86: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polygon)
        case 87: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyline(rel: false))
        case 88: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyBezier(rel: true))
        case 89: parsePolyPoints(start: start, end: end, is16Bit: true, kind: .polyline(rel: true))
        case 90: parsePolyPoly(start: start, end: end, is16Bit: true, closed: false)
        case 91: parsePolyPoly(start: start, end: end, is16Bit: true, closed: true)
        default:
            return false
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

    private enum PolyKind {
        case polyline(rel: Bool), polygon, polyBezier(rel: Bool)
    }

    private mutating func parsePolyPoints(start: Int, end: Int, is16Bit: Bool, kind: PolyKind) {
        guard end - start >= 28 else { return }
        let count = Int(u32(bytes, start + 24))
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
        let (nPolys, totalPts) = (Int(u32(bytes, start + 24)), Int(u32(bytes, start + 28)))
        guard nPolys > 0, MetafileBinary.checkArrayBounds(offset: start + 32, count: nPolys, stride: 4, end: end) else { return }
        let (ptsOffset, ptStride) = (start + 32 + nPolys * 4, is16Bit ? 4 : 8)
        guard MetafileBinary.checkArrayBounds(offset: ptsOffset, count: totalPts, stride: ptStride, end: end) else { return }

        var subpaths = [[MetafileSegment]]()
        var ptCursor = 0
        for pIdx in 0..<nPolys {
            let cnt = Int(u32(bytes, start + 32 + pIdx * 4))
            guard cnt >= 0, ptCursor + cnt <= totalPts else { return }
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
        let (brushStyle, colorRaw, numEntries) = (u32(bytes, start + 36), u32(bytes, start + 40), Int(u32(bytes, start + 48)))
        if brushStyle == 1 {
            storeObject(ih, .pen(.nullPen))
            return
        }
        var userDash = [Double]()
        if (penStyle & 0x0F) == 7 && numEntries > 0
            && MetafileBinary.checkArrayBounds(offset: start + 52, count: numEntries, stride: 4, end: end) {
            for idx in 0..<min(numEntries, 16) { userDash.append(Double(u32(bytes, start + 52 + idx * 4))) }
        }
        storeObject(ih, .pen(MetafileBinary.makePen(style: penStyle, widthLogical: penWidth, colorRaw: colorRaw, userDash: userDash)))
    }

    private mutating func parseExtCreateFontW(start: Int, end: Int) {
        guard end - start >= 72 else { return }
        let (ih, rawH, esc, weight) = (u32(bytes, start + 8), i32W(bytes, start + 12), i32W(bytes, start + 20), i32W(bytes, start + 28))
        let italic = bytes[start + 32] != 0
        let family = MetafileBinary.decodeUTF16LEString(
            bytes, start: start + 40, charCount: min(32, max(0, (end - (start + 40)) / 2)), stopAtNull: true
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        storeObject(ih, .font(GDIFont(
            heightLogical: rawH == 0 ? 12.0 : Double(rawH < 0 ? -rawH : rawH),
            family: family.isEmpty ? nil : family, bold: weight >= 600, italic: italic, escapementDeg: -Double(esc) * 0.1
        )))
    }

    private mutating func parseExtTextOut(start: Int, end: Int, isWide: Bool) {
        guard end - start >= 76 else { return }
        let (refX, refY) = (Double(i32W(bytes, start + 36)), Double(i32W(bytes, start + 40)))
        let (nChars, offString, fOptions) = (Int(u32(bytes, start + 44)), Int(u32(bytes, start + 48)), u32(bytes, start + 52))
        guard nChars > 0, (fOptions & 0x0010) == 0 else { return }
        let (strStart, ov) = start.addingReportingOverflow(offString)
        guard !ov, strStart >= start, strStart <= end else { return }

        let text: String
        if isWide {
            guard MetafileBinary.checkArrayBounds(offset: strStart, count: nChars, stride: 2, end: end) else { return }
            text = MetafileBinary.decodeUTF16LEString(bytes, start: strStart, charCount: nChars, stopAtNull: false)
        } else {
            guard MetafileBinary.checkArrayBounds(offset: strStart, count: nChars, stride: 1, end: end) else { return }
            text = MetafileBinary.decodeLatinString(bytes, start: strStart, count: nChars)
        }
        if let cmd = state.buildTextCommand(text: text, refX: refX, refY: refY, scale: logicalScaleFactorPt(), map: logicalToTargetPt) {
            commands.append(cmd)
        }
    }

    private mutating func parseStretchDIBits(start: Int, end: Int) throws(OfficeError) {
        guard end - start >= 80 else { return }
        let (xDest, yDest) = (i32W(bytes, start + 24), i32W(bytes, start + 28))
        let crop = MetafileBinary.DIBCrop(
            x: Int(clamping: i32W(bytes, start + 32)), y: Int(clamping: i32W(bytes, start + 36)),
            w: Int(clamping: i32W(bytes, start + 40)), h: Int(clamping: i32W(bytes, start + 44))
        )
        let (offBmi, cbBmi) = (Int(u32(bytes, start + 48)), Int(u32(bytes, start + 52)))
        let (offBits, cbBits) = (Int(u32(bytes, start + 56)), Int(u32(bytes, start + 60)))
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
        let (xDest, yDest, cxDest, cyDest) = (i32W(bytes, start + 24), i32W(bytes, start + 28), i32W(bytes, start + 32), i32W(bytes, start + 36))
        let rop = u32(bytes, start + 40)
        let (xSrc, ySrc) = (Int(clamping: i32W(bytes, start + 44)), Int(clamping: i32W(bytes, start + 48)))
        let (offBmi, cbBmi, offBits, cbBits) = (
            Int(u32(bytes, start + 84)), Int(u32(bytes, start + 88)), Int(u32(bytes, start + 92)), Int(u32(bytes, start + 96))
        )
        if MetafileBinary.checkSlice(base: start, relOffset: offBmi, length: cbBmi, end: end),
           MetafileBinary.checkSlice(base: start, relOffset: offBits, length: cbBits, end: end) {
            let crop = MetafileBinary.DIBCrop(
                x: xSrc, y: ySrc, w: Int(clamping: cxDest < 0 ? -cxDest : cxDest), h: Int(clamping: cyDest < 0 ? -cyDest : cyDest)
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
            let sub = MetafileBinary.rectSubpath(left: xDest, top: yDest, right: xDest + cxDest, bottom: yDest + cyDest, map: logicalToTargetPt)
            commands.append(.path(subpaths: [sub], fillRuleEvenOdd: state.polyFillEvenOdd, fillRGBA: fill, strokeRGBA: nil, strokeWidthPt: 0, dash: []))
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

private struct WMFEngine {
    let bytes: [UInt8]
    let targetW: Double
    let targetH: Double
    let limits: SecurityLimits

    private var state = GDIState()
    private var savedStack = [GDIState]()
    private var objectSlots = [GDIObject?]()
    private var commands = [MetafileCommand]()

    init(bytes: [UInt8], targetW: Double, targetH: Double, limits: SecurityLimits) {
        self.bytes = bytes
        self.targetW = targetW
        self.targetH = targetH
        self.limits = limits
    }

    mutating func run() throws(OfficeError) -> [MetafileCommand] {
        var offset = 0
        if bytes.count >= 40 && u32(bytes, 0) == 0x9AC6_CDD7 {
            let (bLeft, bTop, bRight, bBottom) = (i16W(bytes, 6), i16W(bytes, 8), i16W(bytes, 10), i16W(bytes, 12))
            (state.windowOrgX, state.windowOrgY) = (bLeft, bTop)
            let (extX, extY) = (bRight - bLeft, bBottom - bTop)
            state.windowExtX = extX != 0 ? extX : Int64(max(1.0, targetW))
            state.windowExtY = extY != 0 ? extY : Int64(max(1.0, targetH))
            offset = 22
        } else {
            (state.windowExtX, state.windowExtY) = (Int64(max(1.0, targetW)), Int64(max(1.0, targetH)))
        }

        guard offset + 18 <= bytes.count, u16(bytes, offset + 2) == 9 else {
            throw .unsupportedMediaFormat("Invalid or truncated WMF standard header")
        }
        let numObjects = Int(u16(bytes, offset + 10))
        if numObjects > 0 && numObjects <= MetafileBinary.maxObjectSlots {
            objectSlots = [GDIObject?](repeating: nil, count: numObjects)
        }
        offset += 18

        let maxRecords = max(limits.maxXMLNodeCount, 100_000)
        var recordCount = 0
        while offset + 6 <= bytes.count {
            recordCount += 1
            if recordCount > maxRecords { throw .securityLimitExceeded("WMF record count exceeds security limit") }
            let sizeWords = UInt64(u32(bytes, offset))
            let funcCode = u16(bytes, offset + 4)
            if funcCode == 0x0000 { break }
            guard sizeWords >= 3, sizeWords <= UInt64(bytes.count) else {
                throw .unsupportedMediaFormat("Malformed WMF record word length")
            }
            let (recEnd, ov) = offset.addingReportingOverflow(Int(sizeWords * 2))
            guard !ov, recEnd <= bytes.count else { throw .unsupportedMediaFormat("Truncated WMF record") }
            if !processStateAndObjectRecord(funcCode: funcCode, pStart: offset + 6, end: recEnd) {
                try processDrawingRecord(funcCode: funcCode, pStart: offset + 6, end: recEnd)
            }
            offset = recEnd
        }
        return commands
    }

    private func logicalToTargetPt(_ lx: Double, _ ly: Double) -> (Double, Double) {
        let wx = state.windowExtX != 0 ? Double(state.windowExtX) : targetW
        let wy = state.windowExtY != 0 ? Double(state.windowExtY) : targetH
        return (((lx - Double(state.windowOrgX)) / wx) * targetW, ((ly - Double(state.windowOrgY)) / wy) * targetH)
    }

    private func logicalScalePt() -> Double {
        let sx = targetW / max(1.0, abs(Double(state.windowExtX)))
        let sy = targetH / max(1.0, abs(Double(state.windowExtY)))
        return max(1e-6, (sx + sy) * 0.5)
    }

    private mutating func allocateSlot(_ obj: GDIObject) {
        if let freeIdx = objectSlots.firstIndex(where: { $0 == nil }) {
            objectSlots[freeIdx] = obj
        } else if objectSlots.count < MetafileBinary.maxObjectSlots {
            objectSlots.append(obj)
        }
    }

    private mutating func processStateAndObjectRecord(funcCode: UInt16, pStart: Int, end: Int) -> Bool {
        let pLen = end - pStart
        switch funcCode {
        case 0x001E:
            if savedStack.count >= MetafileBinary.maxSavedDC { savedStack.removeFirst() }
            savedStack.append(state)
        case 0x0127 where pLen >= 2:
            MetafileBinary.restoreSavedDC(stack: &savedStack, current: &state, relativeIndex: i16W(bytes, pStart))
        case 0x0102 where pLen >= 2: state.bkMode = UInt32(u16(bytes, pStart))
        case 0x0103 where pLen >= 2: state.mapMode = UInt32(u16(bytes, pStart))
        case 0x0106 where pLen >= 2: state.polyFillEvenOdd = u16(bytes, pStart) != 2
        case 0x012E where pLen >= 2: state.textAlign = UInt32(u16(bytes, pStart))
        case 0x0201 where pLen >= 4: state.bkColor = MetafileBinary.colorRef(u32(bytes, pStart))
        case 0x0209 where pLen >= 4: state.textColor = MetafileBinary.colorRef(u32(bytes, pStart))
        case 0x020B where pLen >= 4: (state.windowOrgY, state.windowOrgX) = (i16W(bytes, pStart), i16W(bytes, pStart + 2))
        case 0x020C where pLen >= 4:
            let (ey, ex) = (i16W(bytes, pStart), i16W(bytes, pStart + 2))
            if ex != 0 { state.windowExtX = ex }
            if ey != 0 { state.windowExtY = ey }
        case 0x020D where pLen >= 4: (state.viewportOrgY, state.viewportOrgX) = (i16W(bytes, pStart), i16W(bytes, pStart + 2))
        case 0x020E where pLen >= 4:
            let (ey, ex) = (i16W(bytes, pStart), i16W(bytes, pStart + 2))
            if ex != 0 { state.viewportExtX = ex }
            if ey != 0 { state.viewportExtY = ey }
        case 0x020F where pLen >= 4:
            state.windowOrgY += i16W(bytes, pStart)
            state.windowOrgX += i16W(bytes, pStart + 2)
        case 0x0410 where pLen >= 8:
            let (yDen, yNum, xDen, xNum) = (i16W(bytes, pStart), i16W(bytes, pStart + 2), i16W(bytes, pStart + 4), i16W(bytes, pStart + 6))
            if xDen != 0 && xNum != 0 {
                let (prod, ov) = state.windowExtX.multipliedReportingOverflow(by: xNum)
                if !ov && (prod / xDen) != 0 { state.windowExtX = prod / xDen }
            }
            if yDen != 0 && yNum != 0 {
                let (prod, ov) = state.windowExtY.multipliedReportingOverflow(by: yNum)
                if !ov && (prod / yDen) != 0 { state.windowExtY = prod / yDen }
            }
        case 0x00F7, 0x01F9, 0x06FF, 0x0142:
            allocateSlot(.placeholder)
        case 0x02FA where pLen >= 10:
            let wX = i16W(bytes, pStart + 2)
            allocateSlot(.pen(MetafileBinary.makePen(
                style: UInt32(u16(bytes, pStart)), widthLogical: Double(abs(wX)), colorRaw: u32(bytes, pStart + 6)
            )))
        case 0x02FC where pLen >= 8:
            allocateSlot(.brush(MetafileBinary.makeBrush(style: UInt32(u16(bytes, pStart)), colorRaw: u32(bytes, pStart + 2))))
        case 0x02FB where pLen >= 18:
            let (rawH, esc, weight) = (i16W(bytes, pStart), i16W(bytes, pStart + 4), i16W(bytes, pStart + 8))
            let face = MetafileBinary.decodeLatinString(
                bytes, start: pStart + 18, count: min(32, end - (pStart + 18))
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            allocateSlot(.font(GDIFont(
                heightLogical: rawH == 0 ? 12.0 : Double(rawH < 0 ? -rawH : rawH),
                family: face.isEmpty ? nil : face, bold: weight >= 600, italic: bytes[pStart + 10] != 0,
                escapementDeg: -Double(esc) * 0.1
            )))
        case 0x012D where pLen >= 2:
            let idx = Int(u16(bytes, pStart))
            if idx < objectSlots.count, let obj = objectSlots[idx] {
                switch obj {
                case .pen(let pen): state.pen = pen
                case .brush(let brush): state.brush = brush
                case .font(let font): state.font = font
                case .placeholder: break
                }
            }
        case 0x01F0 where pLen >= 2:
            let idx = Int(u16(bytes, pStart))
            if idx < objectSlots.count { objectSlots[idx] = nil }
        default:
            return false
        }
        return true
    }

    private mutating func processDrawingRecord(funcCode: UInt16, pStart: Int, end: Int) throws(OfficeError) {
        let pLen = end - pStart
        switch funcCode {
        case 0x0214 where pLen >= 4:
            (state.curY, state.curX) = (Double(i16W(bytes, pStart)), Double(i16W(bytes, pStart + 2)))
        case 0x0213 where pLen >= 4:
            let (ny, nx) = (Double(i16W(bytes, pStart)), Double(i16W(bytes, pStart + 2)))
            let (p0, p1) = (logicalToTargetPt(state.curX, state.curY), logicalToTargetPt(nx, ny))
            (state.curX, state.curY) = (nx, ny)
            emitPath(subpaths: [[.moveTo(p0.0, p0.1), .lineTo(p1.0, p1.1)]], fill: false, stroke: true)
        case 0x041B where pLen >= 8:
            let sub = MetafileBinary.rectSubpath(
                left: i16W(bytes, pStart + 6), top: i16W(bytes, pStart + 4),
                right: i16W(bytes, pStart + 2), bottom: i16W(bytes, pStart), map: logicalToTargetPt
            )
            emitPath(subpaths: [sub], fill: true, stroke: true)
        case 0x0418 where pLen >= 8:
            let sub = MetafileBinary.ellipseSubpath(
                left: i16W(bytes, pStart + 6), top: i16W(bytes, pStart + 4),
                right: i16W(bytes, pStart + 2), bottom: i16W(bytes, pStart), map: logicalToTargetPt
            )
            emitPath(subpaths: [sub], fill: true, stroke: true)
        case 0x061C where pLen >= 12:
            let sub = MetafileBinary.roundRectSubpath(
                left: i16W(bytes, pStart + 10), top: i16W(bytes, pStart + 8),
                right: i16W(bytes, pStart + 6), bottom: i16W(bytes, pStart + 4),
                ew: i16W(bytes, pStart + 2), eh: i16W(bytes, pStart), map: logicalToTargetPt
            )
            emitPath(subpaths: [sub], fill: true, stroke: true)
        case 0x0817, 0x081A, 0x0830:
            guard pLen >= 16 else { break }
            let box = MetafileBinary.Int64Box(
                left: i16W(bytes, pStart + 14), top: i16W(bytes, pStart + 12),
                right: i16W(bytes, pStart + 10), bottom: i16W(bytes, pStart + 8)
            )
            let kind: MetafileBinary.ArcKind = funcCode == 0x081A ? .pie : (funcCode == 0x0830 ? .chord : .openArc)
            let segs = MetafileBinary.arcSubpath(
                box: box, startPt: (i16W(bytes, pStart + 6), i16W(bytes, pStart + 4)),
                endPt: (i16W(bytes, pStart + 2), i16W(bytes, pStart)),
                counterClockwise: true, kind: kind, map: logicalToTargetPt
            )
            if !segs.isEmpty { emitPath(subpaths: [segs], fill: kind != .openArc, stroke: true) }
        case 0x0324, 0x0325:
            parsePolygonOrPolyline(pStart: pStart, end: end, closed: funcCode == 0x0324)
        case 0x0538:
            parsePolyPolygon(pStart: pStart, end: end)
        case 0x0521:
            guard pLen >= 6 else { break }
            let rawLen = Int(i16W(bytes, pStart))
            let coordOff = pStart + 2 + ((rawLen + 1) & ~1)
            guard rawLen > 0, coordOff + 4 <= end else { break }
            let text = MetafileBinary.decodeLatinString(bytes, start: pStart + 2, count: rawLen)
            if let cmd = state.buildTextCommand(
                text: text, refX: Double(i16W(bytes, coordOff + 2)), refY: Double(i16W(bytes, coordOff)),
                scale: logicalScalePt(), map: logicalToTargetPt
            ) { commands.append(cmd) }
        case 0x0A32:
            guard pLen >= 8 else { break }
            let (ly, lx, strLen, opts) = (
                Double(i16W(bytes, pStart)), Double(i16W(bytes, pStart + 2)), Int(i16W(bytes, pStart + 4)), u16(bytes, pStart + 6)
            )
            let strOff = pStart + 8 + ((opts & 0x0006) != 0 ? 8 : 0)
            guard strLen > 0, MetafileBinary.checkArrayBounds(offset: strOff, count: strLen, stride: 1, end: end) else { break }
            let text = MetafileBinary.decodeLatinString(bytes, start: strOff, count: strLen)
            if let cmd = state.buildTextCommand(text: text, refX: lx, refY: ly, scale: logicalScalePt(), map: logicalToTargetPt) {
                commands.append(cmd)
            }
        case 0x0F43: try parseStretchDIB(pStart: pStart, end: end, hasColorUsage: true)
        case 0x0B41: try parseStretchDIB(pStart: pStart, end: end, hasColorUsage: false)
        default: break
        }
    }

    private mutating func parsePolygonOrPolyline(pStart: Int, end: Int, closed: Bool) {
        guard end - pStart >= 2 else { return }
        let count = Int(u16(bytes, pStart))
        guard count >= 2, MetafileBinary.checkArrayBounds(offset: pStart + 2, count: count, stride: 4, end: end) else { return }
        var segs = [MetafileSegment]()
        segs.reserveCapacity(count + (closed ? 1 : 0))
        for idx in 0..<count {
            let off = pStart + 2 + idx * 4
            let mp = logicalToTargetPt(Double(i16W(bytes, off)), Double(i16W(bytes, off + 2)))
            segs.append(idx == 0 ? .moveTo(mp.0, mp.1) : .lineTo(mp.0, mp.1))
        }
        if closed { segs.append(.close) }
        emitPath(subpaths: [segs], fill: closed, stroke: true)
    }

    private mutating func parsePolyPolygon(pStart: Int, end: Int) {
        guard end - pStart >= 2 else { return }
        let nPolys = Int(u16(bytes, pStart))
        guard nPolys > 0, MetafileBinary.checkArrayBounds(offset: pStart + 2, count: nPolys, stride: 2, end: end) else { return }
        var (counts, totalPts) = ([Int](), 0)
        counts.reserveCapacity(nPolys)
        for idx in 0..<nPolys {
            let cnt = Int(u16(bytes, pStart + 2 + idx * 2))
            let (acc, ov) = totalPts.addingReportingOverflow(cnt)
            guard !ov else { return }
            totalPts = acc
            counts.append(cnt)
        }
        let ptsBase = pStart + 2 + nPolys * 2
        guard MetafileBinary.checkArrayBounds(offset: ptsBase, count: totalPts, stride: 4, end: end) else { return }
        var (subpaths, cursor) = ([[MetafileSegment]](), 0)
        for cnt in counts {
            defer { cursor += cnt }
            guard cnt >= 2 else { continue }
            var segs = [MetafileSegment]()
            segs.reserveCapacity(cnt + 1)
            for kIdx in 0..<cnt {
                let off = ptsBase + (cursor + kIdx) * 4
                let mp = logicalToTargetPt(Double(i16W(bytes, off)), Double(i16W(bytes, off + 2)))
                segs.append(kIdx == 0 ? .moveTo(mp.0, mp.1) : .lineTo(mp.0, mp.1))
            }
            segs.append(.close)
            subpaths.append(segs)
        }
        if !subpaths.isEmpty { emitPath(subpaths: subpaths, fill: true, stroke: true) }
    }

    private mutating func parseStretchDIB(pStart: Int, end: Int, hasColorUsage: Bool) throws(OfficeError) {
        let fixedBytes = hasColorUsage ? 22 : 20
        guard end - pStart > fixedBytes + 12 else { return }
        let base = pStart + (hasColorUsage ? 6 : 4)
        let crop = MetafileBinary.DIBCrop(
            x: Int(i16W(bytes, base + 6)), y: Int(i16W(bytes, base + 4)),
            w: Int(i16W(bytes, base + 2)), h: Int(i16W(bytes, base))
        )
        let (dstH, dstW, yDst, xDst) = (i16W(bytes, base + 8), i16W(bytes, base + 10), i16W(bytes, base + 12), i16W(bytes, base + 14))
        let (dibStart, dibTotal) = (base + 16, end - (base + 16))
        let headerSize = Int(u32(bytes, dibStart))
        guard headerSize >= 12, dibStart + headerSize <= end else { return }

        let bpp: Int
        var (compression, clrUsed) = (UInt32(0), 0)
        if headerSize == 12 {
            bpp = Int(u16(bytes, dibStart + 10))
        } else {
            guard dibTotal >= 40 else { return }
            bpp = Int(u16(bytes, dibStart + 14))
            compression = u32(bytes, dibStart + 16)
            clrUsed = Int(u32(bytes, dibStart + 32))
        }

        var bmiBytes = headerSize
        if bpp <= 8 {
            let (entrySize, maxEntries) = (headerSize == 12 ? 3 : 4, 1 << max(1, bpp))
            bmiBytes += ((clrUsed > 0 && clrUsed <= maxEntries) ? clrUsed : maxEntries) * entrySize
        } else if compression == 3 && headerSize == 40 {
            bmiBytes += 12
        }
        guard bmiBytes < dibTotal,
              let unpacked = try MetafileBinary.unpackDIB(
                  bytes, bmiStart: dibStart, bmiLength: bmiBytes, bitsStart: dibStart + bmiBytes, bitsLength: dibTotal - bmiBytes,
                  srcRect: crop, limits: limits
              ) else { return }

        let (p0, p1) = (logicalToTargetPt(Double(xDst), Double(yDst)), logicalToTargetPt(Double(xDst + dstW), Double(yDst + dstH)))
        let (wPt, hPt) = (abs(p1.0 - p0.0), abs(p1.1 - p0.1))
        guard wPt > 1e-4, hPt > 1e-4 else { return }
        commands.append(.bitmap(
            rgba: unpacked.rgba, pixelWidth: unpacked.width, pixelHeight: unpacked.height,
            xPt: min(p0.0, p1.0), yPt: min(p0.1, p1.1), widthPt: wPt, heightPt: hPt
        ))
    }

    private mutating func emitPath(subpaths: [[MetafileSegment]], fill: Bool, stroke: Bool) {
        if let cmd = state.buildPathCommand(subpaths: subpaths, fill: fill, stroke: stroke, scale: logicalScalePt()) {
            commands.append(cmd)
        }
    }
}
