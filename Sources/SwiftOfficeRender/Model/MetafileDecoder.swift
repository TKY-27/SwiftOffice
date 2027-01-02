import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(WASILibc)
import WASILibc
#elseif os(Windows)
import WinSDK
import ucrt
#endif
import SwiftOfficeCore

package enum MetafileSegment: Sendable, Equatable {
    case moveTo(Double, Double)
    case lineTo(Double, Double)
    case cubicTo(Double, Double, Double, Double, Double, Double)
    case close
}

package enum MetafileCommand: Sendable, Equatable {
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

    package static func == (lhs: MetafileCommand, rhs: MetafileCommand) -> Bool {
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

package enum MetafileDecoder: Sendable {
    package static func isEMF(_ data: Data) -> Bool {
        guard data.count >= 88 else { return false }
        let base = data.startIndex
        let recType = readU32LE(data, at: base)
        let recSize = readU32LE(data, at: base + 4)
        return recType == 0x0000_0001 && recSize >= 88 && (recSize % 4 == 0)
            && readU32LE(data, at: base + 40) == 0x464D_4520
    }

    package static func isWMF(_ data: Data) -> Bool {
        guard !isEMF(data), data.count >= 18 else { return false }
        let base = data.startIndex
        if data.count >= 40 && readU32LE(data, at: base) == 0x9AC6_CDD7 {
            return hasValidWMFStandardHeader(data, at: base + 22)
        }
        return hasValidWMFStandardHeader(data, at: base)
    }

    package static func decode(
        _ data: Data, targetWidthPt: Double, targetHeightPt: Double, limits: SecurityLimits = .standard
    ) throws(OfficeError) -> [MetafileCommand] {
        if data.count > limits.maxEntryUncompressedSize {
            throw .limitExceeded("Metafile byte count exceeds security limits")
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
        throw .unsupportedPicture("Data is neither a valid EMF nor a valid WMF metafile")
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
        UInt32(data[idx]) | (UInt32(data[idx + 1]) << 8)
            | (UInt32(data[idx + 2]) << 16) | (UInt32(data[idx + 3]) << 24)
    }
}

typealias GDIRGBA = (UInt8, UInt8, UInt8, UInt8)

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

struct GDIAffine: Sendable {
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

struct GDIPen: Sendable {
    var style: UInt32
    var widthLogical: Double
    var color: GDIRGBA?
    var userDash: [Double]

    static let defaultBlack = GDIPen(style: 0, widthLogical: 1.0, color: (0, 0, 0, 255), userDash: [])
    static let defaultWhite = GDIPen(style: 0, widthLogical: 1.0, color: (255, 255, 255, 255), userDash: [])
    static let nullPen = GDIPen(style: 5, widthLogical: 0.0, color: nil, userDash: [])
}

struct GDIBrush: Sendable {
    var color: GDIRGBA?

    static let defaultWhite = GDIBrush(color: (255, 255, 255, 255))
    static let ltGray = GDIBrush(color: (192, 192, 192, 255))
    static let gray = GDIBrush(color: (128, 128, 128, 255))
    static let dkGray = GDIBrush(color: (64, 64, 64, 255))
    static let defaultBlack = GDIBrush(color: (0, 0, 0, 255))
    static let nullBrush = GDIBrush(color: nil)
}

struct GDIFont: Sendable {
    var heightLogical: Double
    var family: String?
    var bold: Bool
    var italic: Bool
    var escapementDeg: Double
    var charSet: UInt8 = 0

    static let defaultFont = GDIFont(
        heightLogical: 12.0, family: "Arial", bold: false, italic: false, escapementDeg: 0.0, charSet: 0
    )
}

enum GDIObject: Sendable {
    case pen(GDIPen)
    case brush(GDIBrush)
    case font(GDIFont)
    case placeholder
}

struct GDIState: Sendable {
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
        var (dx, dy) = (0.0, 0.0)
        let vAlign = textAlign & 0x18
        if vAlign == 0x18 { dy -= fontPt * 0.8 } else if vAlign == 0x08 { dy -= fontPt }
        let hAlign = textAlign & 0x06
        if hAlign != 0 {
            let estW = MetafileBinary.estimatedTextWidth(text, fontPt: fontPt)
            if hAlign == 0x06 { dx -= estW * 0.5 } else if hAlign == 0x02 { dx -= estW }
        }
        if abs(font.escapementDeg) > 1e-6 {
            let rad = font.escapementDeg * .pi / 180.0
            let (cosA, sinA) = (cos(rad), sin(rad))
            pt.0 += dx * cosA - dy * sinA
            pt.1 += dx * sinA + dy * cosA
        } else {
            pt.0 += dx
            pt.1 += dy
        }
        return .text(
            string: text, xPt: pt.0, yPt: pt.1, fontSizePt: fontPt, fontFamily: font.family,
            colorRGBA: textColor, bold: font.bold, italic: font.italic, rotationDeg: font.escapementDeg
        )
    }
}

enum MetafileBinary {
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

    static func estimatedTextWidth(_ text: String, fontPt: Double) -> Double {
        var units = 0.0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isWide = (0x1100...0x11FF).contains(v)
                || (0x2E80...0x9FFF).contains(v)
                || (0xAC00...0xD7FF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFE10...0xFE6F).contains(v)
                || (0xFF01...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v)
                || (0x20000...0x323AF).contains(v)
            units += isWide ? 1.0 : 0.54
        }
        return units * fontPt
    }

    static func decodeMBCSString(
        _ bytes: [UInt8], start: Int, count: Int, charSet: UInt8, stopAtNull: Bool = true
    ) -> String {
        guard count > 0, checkArrayBounds(offset: start, count: count, stride: 1, end: bytes.count) else { return "" }
        var endIdx = start + count
        if stopAtNull {
            for idx in start..<endIdx where bytes[idx] == 0 {
                endIdx = idx
                break
            }
        } else {
            while endIdx > start && bytes[endIdx - 1] == 0 {
                endIdx -= 1
            }
        }
        guard endIdx > start else { return "" }
        if charSet == 128 {
            let sliceData = Data(bytes[start..<endIdx])
            if let decoded = decodeShiftJISOrCP932(sliceData) {
                return decoded
            }
        }
        return decodeLatinString(bytes, start: start, count: endIdx - start)
    }

    private static func decodeShiftJISOrCP932(_ data: Data) -> String? {
        #if canImport(CoreFoundation) && (os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS))
        let cfCP932 = CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
        let nsCP932 = CFStringConvertEncodingToNSStringEncoding(cfCP932)
        if nsCP932 != UInt(kCFStringEncodingInvalidId),
           let str = String(data: data, encoding: String.Encoding(rawValue: nsCP932)) {
            return str
        }
        #endif
        if let str = String(data: data, encoding: .shiftJIS) {
            return str
        }
        #if canImport(Glibc)
        if let converted = decodeWithGlibcIconvCP932(data) {
            return converted
        }
        #elseif os(Windows)
        if let converted = decodeWithWindowsCP932(data) {
            return converted
        }
        #endif
        if data.allSatisfy({ $0 < 0x80 || ($0 >= 0xA1 && $0 <= 0xDF) }) {
            var scalars = String.UnicodeScalarView()
            scalars.reserveCapacity(data.count)
            for byte in data {
                if byte >= 0xA1 && byte <= 0xDF, let us = Unicode.Scalar(0xFF61 + UInt32(byte - 0xA1)) {
                    scalars.append(us)
                } else {
                    scalars.append(Unicode.Scalar(byte))
                }
            }
            return String(scalars)
        }
        return nil
    }

    #if canImport(Glibc)
    private static func decodeWithGlibcIconvCP932(_ rawData: Data) -> String? {
        if rawData.isEmpty { return "" }
        let invalidHandle = iconv_t(bitPattern: -1)
        for charset in ["CP932", "SHIFT_JIS"] {
            let descriptor = "UTF-8".withCString { toPtr in
                charset.withCString { fromPtr in iconv_open(toPtr, fromPtr) }
            }
            guard let cd = descriptor, cd != invalidHandle else { continue }
            defer { _ = iconv_close(cd) }
            var inBytes = rawData.map { CChar(bitPattern: $0) }
            var outBytes = [CChar](repeating: 0, count: rawData.count * 4 + 8)
            let outCap = outBytes.count
            var inLeft = inBytes.count
            var outLeft = outCap
            let rc = inBytes.withUnsafeMutableBufferPointer { inBuf in
                outBytes.withUnsafeMutableBufferPointer { outBuf -> Int in
                    var inPtr: UnsafeMutablePointer<CChar>? = inBuf.baseAddress
                    var outPtr: UnsafeMutablePointer<CChar>? = outBuf.baseAddress
                    return iconv(cd, &inPtr, &inLeft, &outPtr, &outLeft)
                }
            }
            if rc != Int(bitPattern: ~0) && inLeft == 0 {
                let utf8 = outBytes.prefix(outCap - outLeft).map { UInt8(bitPattern: $0) }
                return String(decoding: utf8, as: UTF8.self)
            }
        }
        return nil
    }
    #elseif os(Windows)
    private static func decodeWithWindowsCP932(_ rawData: Data) -> String? {
        if rawData.isEmpty { return "" }
        return rawData.withUnsafeBytes { rawBuf -> String? in
            guard let base = rawBuf.bindMemory(to: CHAR.self).baseAddress else { return nil }
            let needed = MultiByteToWideChar(932, 0, base, Int32(rawData.count), nil, 0)
            guard needed > 0 else { return nil }
            var wide = [WCHAR](repeating: 0, count: Int(needed))
            let written = wide.withUnsafeMutableBufferPointer { wBuf in
                MultiByteToWideChar(932, 0, base, Int32(rawData.count), wBuf.baseAddress, needed)
            }
            guard written > 0 else { return nil }
            return String(utf16CodeUnits: wide, count: Int(written))
        }
    }
    #endif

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
}

struct WMFEngine {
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
            throw .unsupportedPicture("Invalid or truncated WMF standard header")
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
            if recordCount > maxRecords { throw .limitExceeded("WMF record count exceeds security limit") }
            let sizeWords = UInt64(u32(bytes, offset))
            let funcCode = u16(bytes, offset + 4)
            if funcCode == 0x0000 { break }
            guard sizeWords >= 3, sizeWords <= UInt64(bytes.count) else {
                throw .unsupportedPicture("Malformed WMF record word length")
            }
            let (recEnd, ov) = offset.addingReportingOverflow(Int(clamping: sizeWords * 2))
            guard !ov, recEnd <= bytes.count else { throw .unsupportedPicture("Truncated WMF record") }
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
        if processModeAndColorRecord(funcCode: funcCode, pStart: pStart, pLen: pLen) { return true }
        if processWindowAndViewportRecord(funcCode: funcCode, pStart: pStart, pLen: pLen) { return true }
        return processObjectSlotRecord(funcCode: funcCode, pStart: pStart, end: end)
    }

    private mutating func processModeAndColorRecord(funcCode: UInt16, pStart: Int, pLen: Int) -> Bool {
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
        default: return false
        }
        return true
    }

    private mutating func processWindowAndViewportRecord(funcCode: UInt16, pStart: Int, pLen: Int) -> Bool {
        switch funcCode {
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
            let (yDen, yNum) = (i16W(bytes, pStart), i16W(bytes, pStart + 2))
            let (xDen, xNum) = (i16W(bytes, pStart + 4), i16W(bytes, pStart + 6))
            if xDen != 0 && xNum != 0 {
                let (prod, ov) = state.windowExtX.multipliedReportingOverflow(by: xNum)
                if !ov && (prod / xDen) != 0 { state.windowExtX = prod / xDen }
            }
            if yDen != 0 && yNum != 0 {
                let (prod, ov) = state.windowExtY.multipliedReportingOverflow(by: yNum)
                if !ov && (prod / yDen) != 0 { state.windowExtY = prod / yDen }
            }
        default: return false
        }
        return true
    }

    private mutating func processObjectSlotRecord(funcCode: UInt16, pStart: Int, end: Int) -> Bool {
        let pLen = end - pStart
        switch funcCode {
        case 0x00F7, 0x01F9, 0x06FF, 0x0142:
            allocateSlot(.placeholder)
        case 0x02FA where pLen >= 10:
            let wX = i16W(bytes, pStart + 2)
            allocateSlot(.pen(MetafileBinary.makePen(
                style: UInt32(u16(bytes, pStart)), widthLogical: Double(abs(wX)), colorRaw: u32(bytes, pStart + 6)
            )))
        case 0x02FC where pLen >= 8:
            allocateSlot(.brush(MetafileBinary.makeBrush(
                style: UInt32(u16(bytes, pStart)), colorRaw: u32(bytes, pStart + 2)
            )))
        case 0x02FB where pLen >= 18:
            let (rawH, esc, weight) = (i16W(bytes, pStart), i16W(bytes, pStart + 4), i16W(bytes, pStart + 8))
            let lfCharSet = bytes[pStart + 13]
            let face = MetafileBinary.decodeMBCSString(
                bytes, start: pStart + 18, count: min(32, end - (pStart + 18)), charSet: lfCharSet
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            allocateSlot(.font(GDIFont(
                heightLogical: rawH == 0 ? 12.0 : Double(rawH < 0 ? -rawH : rawH),
                family: face.isEmpty ? nil : face, bold: weight >= 600, italic: bytes[pStart + 10] != 0,
                escapementDeg: -Double(esc) * 0.1, charSet: lfCharSet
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
        default: return false
        }
        return true
    }
}

extension WMFEngine {
    private mutating func processDrawingRecord(funcCode: UInt16, pStart: Int, end: Int) throws(OfficeError) {
        if processShapeAndPolyRecord(funcCode: funcCode, pStart: pStart, end: end) { return }
        try processTextAndBitmapRecord(funcCode: funcCode, pStart: pStart, end: end)
    }

    private mutating func processShapeAndPolyRecord(funcCode: UInt16, pStart: Int, end: Int) -> Bool {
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
        default: return false
        }
        return true
    }

    private mutating func processTextAndBitmapRecord(funcCode: UInt16, pStart: Int, end: Int) throws(OfficeError) {
        let pLen = end - pStart
        switch funcCode {
        case 0x0521:
            guard pLen >= 6 else { break }
            let rawLen = Int(i16W(bytes, pStart))
            let coordOff = pStart + 2 + ((rawLen + 1) & ~1)
            guard rawLen > 0, coordOff + 4 <= end else { break }
            let text = MetafileBinary.decodeMBCSString(
                bytes, start: pStart + 2, count: rawLen, charSet: state.font.charSet, stopAtNull: false
            )
            if let cmd = state.buildTextCommand(
                text: text, refX: Double(i16W(bytes, coordOff + 2)), refY: Double(i16W(bytes, coordOff)),
                scale: logicalScalePt(), map: logicalToTargetPt
            ) { commands.append(cmd) }
            state.advanceCurrentPosition(pastText: text, advance: nil)
        case 0x0A32:
            guard pLen >= 8 else { break }
            let (ly, lx) = (Double(i16W(bytes, pStart)), Double(i16W(bytes, pStart + 2)))
            let (strLen, opts) = (Int(i16W(bytes, pStart + 4)), u16(bytes, pStart + 6))
            let strOff = pStart + 8 + ((opts & 0x0006) != 0 ? 8 : 0)
            guard strLen > 0, MetafileBinary.checkArrayBounds(offset: strOff, count: strLen, stride: 1, end: end) else { break }
            let text = MetafileBinary.decodeMBCSString(
                bytes, start: strOff, count: strLen, charSet: state.font.charSet, stopAtNull: false
            )
            if let cmd = state.buildTextCommand(text: text, refX: lx, refY: ly, scale: logicalScalePt(), map: logicalToTargetPt) {
                commands.append(cmd)
            }
            let dxOffset = strOff + ((strLen + 1) & ~1)
            let dxSum = GDIState.spacingSum(bytes, offset: dxOffset, count: strLen, stride: 2, end: end)
            state.advanceCurrentPosition(pastText: text, advance: dxSum)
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
        let (dstH, dstW) = (i16W(bytes, base + 8), i16W(bytes, base + 10))
        let (yDst, xDst) = (i16W(bytes, base + 12), i16W(bytes, base + 14))
        let (dibStart, dibTotal) = (base + 16, end - (base + 16))
        let headerSize = Int(clamping: u32(bytes, dibStart))
        guard headerSize >= 12, headerSize <= end - dibStart else { return }

        let bpp: Int
        var (compression, clrUsed) = (UInt32(0), 0)
        if headerSize == 12 {
            bpp = Int(u16(bytes, dibStart + 10))
        } else {
            guard dibTotal >= 40 else { return }
            bpp = Int(u16(bytes, dibStart + 14))
            compression = u32(bytes, dibStart + 16)
            clrUsed = Int(clamping: u32(bytes, dibStart + 32))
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
                  bytes, bmiStart: dibStart, bmiLength: bmiBytes,
                  bitsStart: dibStart + bmiBytes, bitsLength: dibTotal - bmiBytes,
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
