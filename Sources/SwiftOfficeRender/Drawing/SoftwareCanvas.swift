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

package struct SoftwareCanvas: Sendable {
    package static let maxDimension = 16_384
    package static let maxPixelCount = 32_000_000

    package let width: Int
    package let height: Int

    var buffer: [UInt8]
    var state: RenderState
    private var stateStack: [RenderState] = []

    struct SubrectClipMask: Sendable {
        let bounds: PixelScissor
        let stride: Int
        var bytes: [UInt8]

        @inline(__always)
        func coverage(px: Int, py: Int) -> UInt8 {
            guard px >= bounds.minX, px < bounds.maxX, py >= bounds.minY, py < bounds.maxY else {
                return 0
            }
            return bytes[(py - bounds.minY) * stride + (px - bounds.minX)]
        }
    }

    struct RenderState: Sendable {
        var transform: CanvasAffineTransform
        var globalOpacity: Double
        var scissor: PixelScissor
        var clipMask: SubrectClipMask?
    }

    package init(width: Int, height: Int, background: CanvasRGBA = .clear) throws(OfficeError) {
        guard width >= 1, height >= 1, width <= Self.maxDimension, height <= Self.maxDimension else {
            throw .invalidImageSize
        }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixelCount <= Self.maxPixelCount else { throw .invalidImageSize }
        self.width = width
        self.height = height
        self.state = RenderState(
            transform: .identity,
            globalOpacity: 1.0,
            scissor: PixelScissor(minX: 0, minY: 0, maxX: width, maxY: height),
            clipMask: nil
        )
        if background.a == 0 {
            self.buffer = [UInt8](repeating: 0, count: pixelCount * 4)
        } else {
            let pr = Self.mul255(background.r, background.a)
            let pg = Self.mul255(background.g, background.a)
            let pb = Self.mul255(background.b, background.a)
            var bytes = [UInt8](repeating: 0, count: pixelCount * 4)
            for idx in 0..<pixelCount {
                let off = idx * 4
                (bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]) = (pr, pg, pb, background.a)
            }
            self.buffer = bytes
        }
    }

    package var transform: CanvasAffineTransform {
        get { state.transform }
        set { state.transform = newValue }
    }

    package var globalOpacity: Double {
        get { state.globalOpacity }
        set { state.globalOpacity = newValue.isFinite ? min(1.0, max(0.0, newValue)) : 1.0 }
    }

    @discardableResult
    package static func registerFontData(_ data: Data, familyAlias: String? = nil) -> Bool {
        OfficeFontRegistry.registerFontData(data, familyAlias: familyAlias)
    }

    package mutating func saveState() {
        if stateStack.count < 128 { stateStack.append(state) }
    }

    package mutating func restoreState() {
        if let prev = stateStack.popLast() { state = prev }
    }

    package mutating func concat(_ local: CanvasAffineTransform) {
        state.transform = state.transform.concatenating(local)
    }
    package mutating func translateBy(x: Double, y: Double) { concat(.translation(x: x, y: y)) }
    package mutating func scaleBy(x: Double, y: Double) { concat(.scaling(x: x, y: y)) }
    package mutating func rotate(byRadians radians: Double) { concat(.rotation(radians: radians)) }
    package mutating func rotate(byDegrees degrees: Double) { concat(.rotation(degrees: degrees)) }

    package mutating func clear(_ color: CanvasRGBA = .clear) {
        let count = width * height
        let (pr, pg, pb) = (
            Self.mul255(color.r, color.a),
            Self.mul255(color.g, color.a),
            Self.mul255(color.b, color.a)
        )
        for idx in 0..<count {
            let off = idx * 4
            (buffer[off], buffer[off + 1], buffer[off + 2], buffer[off + 3]) = (pr, pg, pb, color.a)
        }
    }
}

// MARK: - Path, Gradient, Image and Text Drawing Operations

extension SoftwareCanvas {
    package mutating func clip(to rect: CanvasRect) {
        if abs(state.transform.b) <= 1e-9 && abs(state.transform.c) <= 1e-9 {
            let p0 = state.transform.applying(to: CanvasPoint(x: rect.minX, y: rect.minY))
            let p1 = state.transform.applying(to: CanvasPoint(x: rect.maxX, y: rect.maxY))
            let (x0, y0, x1, y1) = (min(p0.x, p1.x), min(p0.y, p1.y), max(p0.x, p1.x), max(p0.y, p1.y))
            let outward = PixelScissor(
                minX: clampedInt(floor(x0), min: 0, max: width),
                minY: clampedInt(floor(y0), min: 0, max: height),
                maxX: clampedInt(ceil(x1), min: 0, max: width),
                maxY: clampedInt(ceil(y1), min: 0, max: height)
            )
            state.scissor = state.scissor.intersected(with: outward)
            if state.scissor.isEmpty {
                state.clipMask = nil
                return
            }
            if abs(x0 - x0.rounded()) < 1e-6 && abs(y0 - y0.rounded()) < 1e-6
                && abs(x1 - x1.rounded()) < 1e-6 && abs(y1 - y1.rounded()) < 1e-6 {
                return
            }
        }
        var path = CanvasPath()
        path.addRect(rect)
        clip(to: path, rule: .nonZero)
    }

    private static func outwardPixelBounds(
        of contours: [[CanvasPoint]],
        canvasWidth: Int,
        canvasHeight: Int
    ) -> PixelScissor {
        var (minX, minY) = (Double.infinity, Double.infinity)
        var (maxX, maxY) = (-Double.infinity, -Double.infinity)
        for ring in contours {
            for pt in ring where pt.x.isFinite && pt.y.isFinite {
                minX = min(minX, pt.x)
                minY = min(minY, pt.y)
                maxX = max(maxX, pt.x)
                maxY = max(maxY, pt.y)
            }
        }
        guard minX <= maxX, minY <= maxY else {
            return PixelScissor(minX: 0, minY: 0, maxX: 0, maxY: 0)
        }
        return PixelScissor(
            minX: clampedInt(floor(minX), min: 0, max: canvasWidth),
            minY: clampedInt(floor(minY), min: 0, max: canvasHeight),
            maxX: clampedInt(ceil(maxX), min: 0, max: canvasWidth),
            maxY: clampedInt(ceil(maxY), min: 0, max: canvasHeight)
        )
    }

    package mutating func clip(to path: CanvasPath, rule: CanvasFillRule = .nonZero) {
        guard !state.scissor.isEmpty else { return }
        let contours = CanvasPathFlattener.flatten(path: path, transform: state.transform, forceClose: true)
        let outward = Self.outwardPixelBounds(of: contours, canvasWidth: width, canvasHeight: height)
        state.scissor = state.scissor.intersected(with: outward)
        if state.scissor.isEmpty {
            state.clipMask = nil
            return
        }

        let maskBounds = state.scissor
        let maskStride = maskBounds.maxX - maskBounds.minX
        let maskHeight = maskBounds.maxY - maskBounds.minY
        var newBytes = [UInt8](repeating: 0, count: maskStride * maskHeight)
        var (minHitX, minHitY, maxHitX, maxHitY) = (maskBounds.maxX, maskBounds.maxY, maskBounds.minX, maskBounds.minY)
        let existing = state.clipMask

        CanvasAETRasterizer.rasterize(contours: contours, rule: rule, scissor: maskBounds) { py, spanMinX, coverages in
            let dstRow = (py - maskBounds.minY) * maskStride
            var rowTouched = false
            for idx in 0..<coverages.count where coverages[idx] > 0 {
                let px = spanMinX + idx
                let combined: UInt8
                if let prev = existing {
                    let prevVal = prev.coverage(px: px, py: py)
                    guard prevVal > 0 else { continue }
                    combined = Self.mul255(prevVal, coverages[idx])
                } else {
                    combined = coverages[idx]
                }
                if combined > 0 {
                    newBytes[dstRow + (px - maskBounds.minX)] = combined
                    minHitX = min(minHitX, px)
                    maxHitX = max(maxHitX, px + 1)
                    rowTouched = true
                }
            }
            if rowTouched {
                minHitY = min(minHitY, py)
                maxHitY = max(maxHitY, py + 1)
            }
        }
        if minHitX >= maxHitX || minHitY >= maxHitY {
            state.scissor = PixelScissor(minX: 0, minY: 0, maxX: 0, maxY: 0)
            state.clipMask = nil
        } else {
            let hitBounds = PixelScissor(minX: minHitX, minY: minHitY, maxX: maxHitX, maxY: maxHitY)
            state.scissor = state.scissor.intersected(with: hitBounds)
            state.clipMask = SubrectClipMask(bounds: maskBounds, stride: maskStride, bytes: newBytes)
        }
    }

    package mutating func fillRect(_ rect: CanvasRect, color: CanvasRGBA) {
        var path = CanvasPath()
        path.addRect(rect)
        fillPath(path, color: color, rule: .nonZero)
    }

    package mutating func strokeRect(
        _ rect: CanvasRect,
        color: CanvasRGBA,
        style: CanvasStrokeStyle = CanvasStrokeStyle()
    ) {
        var path = CanvasPath()
        path.addRect(rect)
        strokePath(path, color: color, style: style)
    }

    package mutating func fillPolygon(_ points: [CanvasPoint], color: CanvasRGBA, rule: CanvasFillRule = .nonZero) {
        guard points.count >= 3 else { return }
        var path = CanvasPath()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        path.closeSubpath()
        fillPath(path, color: color, rule: rule)
    }

    package mutating func fillPath(_ path: CanvasPath, color: CanvasRGBA, rule: CanvasFillRule = .nonZero) {
        let effColor = color.withMultipliedOpacity(state.globalOpacity)
        guard effColor.a > 0, !state.scissor.isEmpty, !path.isEmpty else { return }
        let contours = CanvasPathFlattener.flatten(path: path, transform: state.transform, forceClose: true)
        fillDeviceContours(contours, color: effColor, rule: rule)
    }

    package mutating func strokePolyline(
        _ points: [CanvasPoint],
        closed: Bool = false,
        color: CanvasRGBA,
        style: CanvasStrokeStyle = CanvasStrokeStyle()
    ) {
        guard points.count >= 2 else { return }
        var path = CanvasPath()
        path.move(to: points[0])
        for pt in points.dropFirst() { path.addLine(to: pt) }
        if closed { path.closeSubpath() }
        strokePath(path, color: color, style: style)
    }

    package mutating func strokePath(
        _ path: CanvasPath,
        color: CanvasRGBA,
        style: CanvasStrokeStyle = CanvasStrokeStyle()
    ) {
        let effColor = color.withMultipliedOpacity(state.globalOpacity)
        guard effColor.a > 0, style.width > 1e-6, !state.scissor.isEmpty, !path.isEmpty,
              let inv = state.transform.inverted() else { return }
        let avgScale = max(1e-6, state.transform.averageScale)
        let tolUser = 0.15 / max(0.25, avgScale)
        let polylines = CanvasPathFlattener.flattenPolylines(path: path, tolerance: tolUser)
        guard !polylines.isEmpty else { return }

        let guardBox = CanvasGuardBandClipper.computeUserGuardBox(
            scissor: state.scissor,
            inverseTransform: inv,
            strokeWidth: style.width,
            dash: style.dash
        )
        let clipped = CanvasGuardBandClipper.clip(
            polylines: polylines,
            box: guardBox,
            dash: style.dash,
            initialPhase: style.dashPhase
        )
        guard !clipped.isEmpty else { return }

        let dashed = CanvasDashWalker.apply(polylines: clipped, dash: style.dash)
        let outlineUser = CanvasStrokeExpander.expand(polylines: dashed, style: style)
        guard !outlineUser.isEmpty else { return }
        let deviceContours = outlineUser.map { ring in ring.map { state.transform.applying(to: $0) } }
        fillDeviceContours(deviceContours, color: effColor, rule: .nonZero)
    }

    package mutating func fillLinearGradient(rect: CanvasRect, stops: [CanvasGradientStop], angleDegrees: Double) {
        let rad = angleDegrees * .pi / 180.0
        let (dx, dy) = (cos(rad), sin(rad))
        let halfDiag = 0.5 * (abs(rect.width * dx) + abs(rect.height * dy))
        let start = CanvasPoint(x: rect.midX - dx * halfDiag, y: rect.midY - dy * halfDiag)
        let end = CanvasPoint(x: rect.midX + dx * halfDiag, y: rect.midY + dy * halfDiag)
        var path = CanvasPath()
        path.addRect(rect)
        fillLinearGradient(path: path, stops: stops, start: start, end: end, rule: .nonZero)
    }

    package mutating func fillLinearGradient(
        path: CanvasPath,
        stops: [CanvasGradientStop],
        start: CanvasPoint,
        end: CanvasPoint,
        rule: CanvasFillRule = .nonZero
    ) {
        guard !stops.isEmpty, !state.scissor.isEmpty, !path.isEmpty, state.globalOpacity > 0 else { return }
        let lut = Self.buildGradientLUT(stops: stops, globalOpacity: state.globalOpacity)
        let (dx, dy) = (end.x - start.x, end.y - start.y)
        let lenSq = dx * dx + dy * dy
        if lenSq <= 1e-12 {
            fillPath(path, color: lut[255], rule: rule)
            return
        }
        let invLenSq = 1.0 / lenSq
        fillShadedPath(path: path, rule: rule) { ux, uy in
            let tVal = ((ux - start.x) * dx + (uy - start.y) * dy) * invLenSq
            return lut[tVal <= 0.0 ? 0 : (tVal >= 1.0 ? 255 : Int(tVal * 255.0 + 0.5))]
        }
    }

    package mutating func fillRadialGradient(
        rect: CanvasRect,
        stops: [CanvasGradientStop],
        centerX: Double = 0.5,
        centerY: Double = 0.5
    ) {
        let (cx, cy) = (rect.x + rect.width * centerX, rect.y + rect.height * centerY)
        let r0 = max(hypot(cx - rect.minX, cy - rect.minY), hypot(cx - rect.maxX, cy - rect.minY))
        let r1 = max(hypot(cx - rect.minX, cy - rect.maxY), hypot(cx - rect.maxX, cy - rect.maxY))
        var path = CanvasPath()
        path.addRect(rect)
        fillRadialGradient(
            path: path,
            stops: stops,
            center: CanvasPoint(x: cx, y: cy),
            radius: max(1e-3, max(r0, r1)),
            rule: .nonZero
        )
    }

    package mutating func fillRadialGradient(
        path: CanvasPath,
        stops: [CanvasGradientStop],
        center: CanvasPoint,
        radius: Double,
        rule: CanvasFillRule = .nonZero
    ) {
        guard !stops.isEmpty, !state.scissor.isEmpty, !path.isEmpty, state.globalOpacity > 0 else { return }
        let lut = Self.buildGradientLUT(stops: stops, globalOpacity: state.globalOpacity)
        if radius <= 1e-9 {
            fillPath(path, color: lut[255], rule: rule)
            return
        }
        let invRadius = 1.0 / radius
        fillShadedPath(path: path, rule: rule) { ux, uy in
            let tVal = hypot(ux - center.x, uy - center.y) * invRadius
            return lut[tVal <= 0.0 ? 0 : (tVal >= 1.0 ? 255 : Int(tVal * 255.0 + 0.5))]
        }
    }

    package mutating func drawRGBAImage(
        _ image: JPEGCodec.DecodedRGBAImage,
        in destRect: CanvasRect,
        cropTop: Double = 0,
        cropLeft: Double = 0,
        cropBottom: Double = 0,
        cropRight: Double = 0,
        opacity: Double = 1.0
    ) {
        let opacityByte = UInt8((min(1.0, max(0.0, opacity * state.globalOpacity)) * 255.0).rounded())
        guard opacityByte > 0, !state.scissor.isEmpty,
              image.width > 0, image.height > 0, image.rgba.count >= image.width * image.height * 4,
              abs(destRect.width) > 1e-6, abs(destRect.height) > 1e-6 else { return }

        let cL = min(0.999, max(0.0, cropLeft))
        let cR = min(0.999 - cL, max(0.0, cropRight))
        let cT = min(0.999, max(0.0, cropTop))
        let cB = min(0.999 - cT, max(0.0, cropBottom))
        let (srcX0, srcY0) = (cL * Double(image.width), cT * Double(image.height))
        let srcW = max(1e-3, (1.0 - cL - cR) * Double(image.width))
        let srcH = max(1e-3, (1.0 - cT - cB) * Double(image.height))

        var rectPath = CanvasPath()
        rectPath.addRect(destRect)
        let (imgW, imgH, srcBytes) = (image.width, image.height, image.rgba)
        fillShadedPath(path: rectPath, rule: .nonZero, extraAlpha: opacityByte) { ux, uy in
            let uVal = min(1.0, max(0.0, (ux - destRect.x) / destRect.width))
            let vVal = min(1.0, max(0.0, (uy - destRect.y) / destRect.height))
            return Self.sampleBilinear(
                srcBytes, width: imgW, height: imgH,
                sx: srcX0 + uVal * srcW - 0.5, sy: srcY0 + vVal * srcH - 0.5
            )
        }
    }

    package mutating func drawText(
        _ text: String,
        at origin: CanvasPoint,
        fontSize: Double,
        fontFamily: String? = nil,
        color: CanvasRGBA = .black,
        bold: Bool = false,
        italic: Bool = false,
        isBaselineOrigin: Bool = false
    ) {
        let effColor = color.withMultipliedOpacity(state.globalOpacity)
        guard !text.isEmpty, fontSize > 0.25, effColor.a > 0, !state.scissor.isEmpty else { return }

        let primaryFont = OfficeFontRegistry.shared.resolveFont(family: fontFamily, bold: bold, italic: italic)
        let metrics = Self.metrics(family: fontFamily, bold: bold, italic: italic)
        var currentBaselineY = isBaselineOrigin
            ? origin.y
            : (origin.y + (primaryFont?.ascentPoints(forSize: fontSize) ?? (fontSize * 0.80)))
        var cursorX = origin.x
        let lineHeight = fontSize * 1.2
        var combinedPath = CanvasPath()

        let tokens = OfficeFontRegistry.shared.shapeText(text, primary: primaryFont, bold: bold, italic: italic)
        for token in tokens {
            switch token {
            case .newline:
                cursorX = origin.x
                currentBaselineY += lineHeight
            case .tab:
                cursorX += fontSize * 2.0
            case .resolved(let scalar, let resolved):
                let (font, gid) = (resolved.font, resolved.glyphID)
                let scale = fontSize / Double(font.unitsPerEm)
                let (advance, widthScale) = Self.advance(of: scalar, glyph: resolved, metrics: metrics)
                let synBold = bold && !font.isBoldFace
                let skewX = (italic && !font.isItalicFace) ? 0.21 : 0.0
                if let segs = font.outlineSegments(for: gid) {
                    Self.appendGlyphSegments(
                        segs, originX: cursorX, baselineY: currentBaselineY,
                        scale: scale, widthScale: widthScale, skewX: skewX, into: &combinedPath
                    )
                    if synBold {
                        Self.appendGlyphSegments(
                            segs, originX: cursorX + fontSize * 0.035, baselineY: currentBaselineY,
                            scale: scale, widthScale: widthScale, skewX: skewX, into: &combinedPath
                        )
                    }
                }
                cursorX += advance * fontSize
            case .fallbackScalar(let val):
                let natural = CanvasMicroBitmapFont.advanceWidth(for: val, fontSize: fontSize, bold: bold)
                let advance = UnicodeScalar(val).map { metrics.advanceFactor(Character($0)) * fontSize } ?? natural
                CanvasMicroBitmapFont.appendGlyph(
                    scalar: val, originX: cursorX, baselineY: currentBaselineY, fontSize: fontSize,
                    widthScale: advance / natural, bold: bold, skewX: italic ? 0.20 : 0.0, into: &combinedPath
                )
                cursorX += advance
            }
        }
        if !combinedPath.isEmpty { fillPath(combinedPath, color: effColor, rule: .nonZero) }
    }

    /// Draws the glyphs that a PDF would show.
    mutating func drawChunk(
        _ chunk: PDFSegmentedChunk, font: OfficeTextFont, at origin: CanvasPoint, fontSize: Double, tracking: Double, color: CanvasRGBA
    ) {
        guard case let .embeddedSFNT(_, face, isBold, isItalic) = chunk.backend, chunk.glyphs.first?.placement != nil else {
            var cursorX = origin.x
            for character in chunk.text {
                drawText(
                    String(character), at: CanvasPoint(x: cursorX, y: origin.y), fontSize: fontSize, fontFamily: font.latinFamily,
                    color: color, bold: font.isBold, italic: font.isItalic, isBaselineOrigin: true
                )
                cursorX += font.advanceFactor(character) * fontSize + tracking
            }
            return
        }
        let shade = color.withMultipliedOpacity(state.globalOpacity)
        guard shade.a > 0, !state.scissor.isEmpty else { return }
        var path = CanvasPath()
        let copies = isBold ? [0, fontSize * OfficeTextFont.syntheticBoldAdvance] : [0]
        for glyph in chunk.glyphs {
            guard let place = glyph.placement, let segments = face.outlineSegments(for: glyph.glyphID) else { continue }
            let x = origin.x + place.x * fontSize + (chunk.isCursive ? 0 : Double(place.cluster) * tracking)
            for shift in copies {
                Self.appendGlyphSegments(
                    segments, originX: x + shift, baselineY: origin.y - place.y * fontSize, scale: fontSize / Double(face.unitsPerEm),
                    widthScale: 1, skewX: isItalic ? 0.21 : 0, into: &path
                )
            }
        }
        if !path.isEmpty { fillPath(path, color: shade, rule: .nonZero) }
    }

    package func measureTextWidth(
        _ text: String,
        fontSize: Double,
        fontFamily: String? = nil,
        bold: Bool = false
    ) -> Double {
        Self.measureTextWidthStatic(text, fontSize: fontSize, fontFamily: fontFamily, bold: bold)
    }

    package static func measureTextWidthStatic(
        _ text: String,
        fontSize: Double,
        fontFamily: String? = nil,
        bold: Bool = false,
        italic: Bool = false
    ) -> Double {
        guard !text.isEmpty, fontSize > 0 else { return 0 }
        let primary = OfficeFontRegistry.shared.resolveFont(family: fontFamily, bold: bold, italic: italic)
        let metrics = metrics(family: fontFamily, bold: bold, italic: italic)
        let tokens = OfficeFontRegistry.shared.shapeText(text, primary: primary, bold: bold, italic: italic)
        var (maxLine, cur) = (0.0, 0.0)
        for token in tokens {
            switch token {
            case .newline:
                maxLine = max(maxLine, cur)
                cur = 0
            case .tab:
                cur += fontSize * 2.0
            case .resolved(let scalar, let resolved):
                cur += advance(of: scalar, glyph: resolved, metrics: metrics).advance * fontSize
            case .fallbackScalar(let val):
                cur += UnicodeScalar(val).map { metrics.advanceFactor(Character($0)) * fontSize } ?? 0
            }
        }
        return max(maxLine, cur)
    }

    private static func metrics(family: String?, bold: Bool, italic: Bool) -> OfficeTextFont {
        let fonts = FontSet(latin: family ?? "Helvetica", eastAsian: family)
        return .resolve(TextStyle(isBold: bold, isItalic: italic, fonts: fonts), theme: .office)
    }

    /// Advance in em that layout gave `scalar`, and the horizontal scale that fits the drawn glyph to it.
    private static func advance(
        of scalar: UInt32, glyph: OfficeFontRegistry.ResolvedGlyph, metrics: OfficeTextFont
    ) -> (advance: Double, widthScale: Double) {
        let synthetic = metrics.isBold && !glyph.font.isBoldFace ? OfficeTextFont.syntheticBoldAdvance : 0
        let natural = Double(glyph.font.advanceWidth(for: glyph.glyphID)) / Double(glyph.font.unitsPerEm) + synthetic
        if let planned = metrics.latinAdvance(scalar), natural > 0 { return (planned, planned / natural) }
        guard metrics.latinFace == nil, !OfficeTextFont.isEastAsian(scalar) else { return (natural, 1) }
        return (natural * metrics.latinWidthScale, metrics.latinWidthScale)
    }

    package mutating func drawMetafile(_ commands: [MetafileCommand], opacity: Double = 1.0) {
        saveState()
        globalOpacity *= opacity
        for cmd in commands {
            drawSingleMetafileCommand(cmd)
        }
        restoreState()
    }

    private mutating func drawSingleMetafileCommand(_ cmd: MetafileCommand) {
        switch cmd {
        case let .path(subpaths, evenOdd, fill, stroke, strokeWidth, dash):
            var cPath = CanvasPath()
            for sub in subpaths {
                for seg in sub {
                    switch seg {
                    case let .moveTo(px, py): cPath.move(to: CanvasPoint(x: px, y: py))
                    case let .lineTo(px, py): cPath.addLine(to: CanvasPoint(x: px, y: py))
                    case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
                        cPath.addCubicCurve(
                            to: CanvasPoint(x: px, y: py),
                            control1: CanvasPoint(x: c1x, y: c1y),
                            control2: CanvasPoint(x: c2x, y: c2y)
                        )
                    case .close: cPath.closeSubpath()
                    }
                }
            }
            if let fl = fill {
                let fillRGBA = CanvasRGBA(r: fl.0, g: fl.1, b: fl.2, a: fl.3)
                fillPath(cPath, color: fillRGBA, rule: evenOdd ? .evenOdd : .nonZero)
            }
            if let st = stroke, strokeWidth > 0 {
                strokePath(
                    cPath,
                    color: CanvasRGBA(r: st.0, g: st.1, b: st.2, a: st.3),
                    style: CanvasStrokeStyle(width: strokeWidth, cap: .round, join: .round, dash: dash)
                )
            }
        case let .text(str, xPt, yPt, fsPt, family, clr, bold, italic, rotDeg):
            saveState()
            translateBy(x: xPt, y: yPt)
            if abs(rotDeg) > 1e-4 { rotate(byDegrees: rotDeg) }
            drawText(
                str, at: .zero, fontSize: fsPt, fontFamily: family,
                color: CanvasRGBA(r: clr.0, g: clr.1, b: clr.2, a: clr.3), bold: bold, italic: italic
            )
            restoreState()
        case let .bitmap(rgba, pw, ph, xPt, yPt, wPt, hPt):
            drawRGBAImage(
                JPEGCodec.DecodedRGBAImage(width: pw, height: ph, rgba: rgba),
                in: CanvasRect(x: xPt, y: yPt, width: wPt, height: hPt)
            )
        }
    }

    package func toRGBABytes() -> [UInt8] {
        let pixelCount = width * height
        var straight = [UInt8](repeating: 0, count: pixelCount * 4)
        for idx in 0..<pixelCount {
            let off = idx * 4
            let pa = buffer[off + 3]
            if pa == 0 {
                continue
            } else if pa == 255 {
                (straight[off], straight[off + 1], straight[off + 2], straight[off + 3]) = (
                    buffer[off], buffer[off + 1], buffer[off + 2], 255
                )
            } else {
                let (aInt, half) = (Int(pa), Int(pa) / 2)
                straight[off] = UInt8(min(255, (Int(buffer[off]) * 255 + half) / aInt))
                straight[off + 1] = UInt8(min(255, (Int(buffer[off + 1]) * 255 + half) / aInt))
                straight[off + 2] = UInt8(min(255, (Int(buffer[off + 2]) * 255 + half) / aInt))
                straight[off + 3] = pa
            }
        }
        return straight
    }

    package func exportPNG(dpiX: Double = 72, dpiY: Double = 72) throws(OfficeError) -> Data {
        try PNGCodec.encodeRGBA(width: width, height: height, rgba: toRGBABytes(), dpiX: dpiX, dpiY: dpiY)
    }

    package func exportJPEG(quality: Double = 0.9, dpiX: Int = 72, dpiY: Int = 72) throws(OfficeError) -> Data {
        try JPEGCodec.encodeRGBA(
            width: width, height: height, rgba: toRGBABytes(), quality: quality, dpiX: dpiX, dpiY: dpiY
        )
    }
}

// MARK: - Pixel Blending, Bilinear Sampling and Glyph Placement

extension SoftwareCanvas {
    mutating func fillDeviceContours(_ contours: [[CanvasPoint]], color: CanvasRGBA, rule: CanvasFillRule) {
        guard !contours.isEmpty else { return }
        let (mask, canvasW) = (state.clipMask, width)
        CanvasAETRasterizer.rasterize(contours: contours, rule: rule, scissor: state.scissor) { py, spanMinX, coverages in
            let rowBase = py * canvasW
            buffer.withUnsafeMutableBufferPointer { (pixels: inout UnsafeMutableBufferPointer<UInt8>) in
                for idx in 0..<coverages.count where coverages[idx] > 0 {
                    var cov = coverages[idx]
                    let px = spanMinX + idx
                    if let msk = mask {
                        cov = Self.mul255(cov, msk.coverage(px: px, py: py))
                        guard cov > 0 else { continue }
                    }
                    Self.blendPixel(pixels, offset: (rowBase + px) * 4, color: color, coverage: cov)
                }
            }
        }
    }

    mutating func fillShadedPath(
        path: CanvasPath,
        rule: CanvasFillRule,
        extraAlpha: UInt8 = 255,
        sampleAt: (_ ux: Double, _ uy: Double) -> CanvasRGBA
    ) {
        guard let inv = state.transform.inverted() else { return }
        let contours = CanvasPathFlattener.flatten(path: path, transform: state.transform, forceClose: true)
        guard !contours.isEmpty else { return }
        let (mask, canvasW) = (state.clipMask, width)

        CanvasAETRasterizer.rasterize(contours: contours, rule: rule, scissor: state.scissor) { py, spanMinX, coverages in
            let (devY, startDevX) = (Double(py) + 0.5, Double(spanMinX) + 0.5)
            var ux = inv.a * startDevX + inv.c * devY + inv.tx
            var uy = inv.b * startDevX + inv.d * devY + inv.ty
            let devRow = py * canvasW
            buffer.withUnsafeMutableBufferPointer { (pixels: inout UnsafeMutableBufferPointer<UInt8>) in
                for idx in 0..<coverages.count {
                    var cov = coverages[idx]
                    let px = spanMinX + idx
                    if cov > 0 {
                        if extraAlpha < 255 { cov = Self.mul255(cov, extraAlpha) }
                        if let msk = mask { cov = Self.mul255(cov, msk.coverage(px: px, py: py)) }
                    }
                    if cov > 0 {
                        Self.blendPixel(pixels, offset: (devRow + px) * 4, color: sampleAt(ux, uy), coverage: cov)
                    }
                    ux += inv.a
                    uy += inv.b
                }
            }
        }
    }

    @inline(__always)
    static func mul255(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        let prod = Int(lhs) * Int(rhs) + 128
        return UInt8((prod + (prod >> 8)) >> 8)
    }

    @inline(__always)
    private static func blendPixel(
        _ buf: UnsafeMutableBufferPointer<UInt8>, offset: Int, color: CanvasRGBA, coverage: UInt8
    ) {
        let effA = mul255(color.a, coverage)
        guard effA > 0 else { return }
        if effA == 255 {
            (buf[offset], buf[offset + 1], buf[offset + 2], buf[offset + 3]) = (color.r, color.g, color.b, 255)
            return
        }
        let invA = 255 - Int(effA)
        buf[offset] = UInt8(min(255, Int(mul255(color.r, effA)) + (Int(buf[offset]) * invA + 127) / 255))
        buf[offset + 1] = UInt8(min(255, Int(mul255(color.g, effA)) + (Int(buf[offset + 1]) * invA + 127) / 255))
        buf[offset + 2] = UInt8(min(255, Int(mul255(color.b, effA)) + (Int(buf[offset + 2]) * invA + 127) / 255))
        buf[offset + 3] = UInt8(min(255, Int(effA) + (Int(buf[offset + 3]) * invA + 127) / 255))
    }

    static func buildGradientLUT(stops: [CanvasGradientStop], globalOpacity: Double) -> [CanvasRGBA] {
        let sorted = stops.sorted { $0.position < $1.position }
        var lut = [CanvasRGBA](repeating: .clear, count: 256)
        guard let first = sorted.first, let last = sorted.last else { return lut }

        for idx in 0..<256 {
            let tVal = Double(idx) / 255.0
            if tVal <= first.position || sorted.count == 1 {
                lut[idx] = first.color.withMultipliedOpacity(globalOpacity)
            } else if tVal >= last.position {
                lut[idx] = last.color.withMultipliedOpacity(globalOpacity)
            } else {
                var segIdx = 0
                while segIdx + 1 < sorted.count && sorted[segIdx + 1].position < tVal { segIdx += 1 }
                let (s0, s1) = (sorted[segIdx], sorted[min(sorted.count - 1, segIdx + 1)])
                let span = s1.position - s0.position
                let frac = span > 1e-9 ? ((tVal - s0.position) / span) : 0.0
                let rr = UInt8((Double(s0.color.r) + (Double(s1.color.r) - Double(s0.color.r)) * frac).rounded())
                let gg = UInt8((Double(s0.color.g) + (Double(s1.color.g) - Double(s0.color.g)) * frac).rounded())
                let bb = UInt8((Double(s0.color.b) + (Double(s1.color.b) - Double(s0.color.b)) * frac).rounded())
                let aRaw = (Double(s0.color.a) + (Double(s1.color.a) - Double(s0.color.a)) * frac) * globalOpacity
                lut[idx] = CanvasRGBA(r: rr, g: gg, b: bb, a: UInt8(min(255.0, max(0.0, aRaw.rounded()))))
            }
        }
        return lut
    }

    @inline(__always)
    static func sampleBilinear(_ rgba: [UInt8], width: Int, height: Int, sx: Double, sy: Double) -> CanvasRGBA {
        let (fx, fy) = (min(Double(width), max(-1, sx)).rounded(.down), min(Double(height), max(-1, sy)).rounded(.down))
        let (x0, y0) = (max(0, min(width - 1, Int(fx))), max(0, min(height - 1, Int(fy))))
        let (x1, y1) = (max(0, min(width - 1, Int(fx) + 1)), max(0, min(height - 1, Int(fy) + 1)))
        let (tx, ty) = (max(0.0, min(1.0, sx - fx)), max(0.0, min(1.0, sy - fy)))
        let (w00, w10, w01, w11) = ((1.0 - tx) * (1.0 - ty), tx * (1.0 - ty), (1.0 - tx) * ty, tx * ty)
        let (o00, o10, o01, o11) = (
            (y0 * width + x0) * 4, (y0 * width + x1) * 4, (y1 * width + x0) * 4, (y1 * width + x1) * 4
        )
        let (a00, a10, a01, a11) = (
            Double(rgba[o00 + 3]), Double(rgba[o10 + 3]), Double(rgba[o01 + 3]), Double(rgba[o11 + 3])
        )
        let aMix = w00 * a00 + w10 * a10 + w01 * a01 + w11 * a11
        guard aMix > 0.5 else { return .clear }

        let pr = w00 * Double(rgba[o00]) * a00 + w10 * Double(rgba[o10]) * a10
            + w01 * Double(rgba[o01]) * a01 + w11 * Double(rgba[o11]) * a11
        let pg = w00 * Double(rgba[o00 + 1]) * a00 + w10 * Double(rgba[o10 + 1]) * a10
            + w01 * Double(rgba[o01 + 1]) * a01 + w11 * Double(rgba[o11 + 1]) * a11
        let pb = w00 * Double(rgba[o00 + 2]) * a00 + w10 * Double(rgba[o10 + 2]) * a10
            + w01 * Double(rgba[o01 + 2]) * a01 + w11 * Double(rgba[o11 + 2]) * a11
        let invA = 1.0 / aMix
        return CanvasRGBA(
            r: UInt8(min(255.0, max(0.0, (pr * invA).rounded()))),
            g: UInt8(min(255.0, max(0.0, (pg * invA).rounded()))),
            b: UInt8(min(255.0, max(0.0, (pb * invA).rounded()))),
            a: UInt8(min(255.0, max(0.0, aMix.rounded())))
        )
    }

    static func appendGlyphSegments(
        _ segs: [CanvasPathSegment],
        originX: Double,
        baselineY: Double,
        scale: Double,
        widthScale: Double,
        skewX: Double,
        into path: inout CanvasPath
    ) {
        @inline(__always)
        func mapPt(_ fx: Double, _ fy: Double) -> CanvasPoint {
            CanvasPoint(x: originX + (fx * widthScale + fy * skewX) * scale, y: baselineY - fy * scale)
        }
        for seg in segs {
            switch seg {
            case let .moveTo(px, py): path.move(to: mapPt(px, py))
            case let .lineTo(px, py): path.addLine(to: mapPt(px, py))
            case let .quadTo(cx, cy, px, py): path.addQuadCurve(to: mapPt(px, py), control: mapPt(cx, cy))
            case let .cubicTo(c1x, c1y, c2x, c2y, px, py):
                path.addCubicCurve(to: mapPt(px, py), control1: mapPt(c1x, c1y), control2: mapPt(c2x, c2y))
            case .close: path.closeSubpath()
            }
        }
    }
}
