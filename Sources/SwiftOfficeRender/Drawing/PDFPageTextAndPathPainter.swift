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

// MARK: - Path Painting, Gradients, Shadows & Strokes

extension PDFPageContext {
    // MARK: Path Painting, Gradients, Shadows & Strokes

    static func rectSubpath(width w: Double, height h: Double) -> ResolvedSubpath {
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

    mutating func paintSubpaths(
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

    mutating func drawShadowPass(
        subpaths: [ResolvedSubpath],
        in rect: ResolvedRect,
        shadow: ShadowStyle,
        opacityScale: Double
    ) {
        let rad = shadow.angleDegrees * .pi / 180.0
        let dist = shadow.distance.points
        let (dx, dy) = (dist * cos(rad), dist * sin(rad))
        let c = theme.resolveRGBA(shadow.color)
        let baseAlpha = min(max(c.alpha * (shadow.opacityPercent / 100.0) * opacityScale, 0.0), 1.0)
        guard baseAlpha > 0.005 else { return }

        let blur = shadow.blurRadius.points
        let passes: [(spread: Double, alpha: Double)] = blur > 1.5
            ? [(blur * 0.45, baseAlpha * 0.35), (0.0, baseAlpha * 0.65)]
            : [(0.0, baseAlpha)]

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
            guard let (shName, avgAlpha) = buildLinearShading(stops: stops, angle: angle, in: rect, doc: &doc) else { return }
            saveState()
            setAlpha(fill: avgAlpha, stroke: avgAlpha)
            appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
            commands += "W* n /\(shName) sh\n"
            restoreState()
        case .radialGradient(let stops, let centerX, let centerY):
            guard let (shName, avgAlpha) = buildRadialShading(
                stops: stops, centerX: centerX, centerY: centerY, in: rect, doc: &doc
            ) else { return }
            saveState()
            setAlpha(fill: avgAlpha, stroke: avgAlpha)
            appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
            commands += "W* n /\(shName) sh\n"
            restoreState()
        case .picture(let asset, let crop):
            guard rect.width > 0, rect.height > 0 else { return }
            if MetafileDecoder.isEMF(asset.data) || MetafileDecoder.isWMF(asset.data),
               let cmds = try? MetafileDecoder.decode(asset.data, targetWidthPt: rect.width, targetHeightPt: rect.height) {
                saveState()
                appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
                commands += "W* n\n"
                drawMetafileCommands(cmds, offsetX: rect.x, offsetY: rect.y, opacity: 1.0, doc: &doc)
                restoreState()
            } else if let embedded = doc.embedImage(asset) {
                saveState()
                appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
                commands += "W* n\n"
                drawEmbeddedImage(embedded, in: rect, crop: crop, opacity: 1.0)
                restoreState()
            }
        }
    }

    private mutating func buildGradientFunction(
        stops: [GradientStop],
        doc: inout PDFDocumentBuilder
    ) -> (funcID: Int, avgAlpha: Double)? {
        var sorted = stops.sorted { $0.position < $1.position }
        guard let first = sorted.first else { return nil }
        if sorted.count == 1 { sorted.append(GradientStop(position: 1.0, color: first.color)) }
        for idx in sorted.indices {
            sorted[idx].position = min(max(sorted[idx].position, 0.0), 1.0)
            if idx > 0 && sorted[idx].position < sorted[idx - 1].position {
                sorted[idx].position = sorted[idx - 1].position
            }
        }
        if sorted[0].position > 0.0 { sorted.insert(GradientStop(position: 0.0, color: sorted[0].color), at: 0) }
        if let last = sorted.last, last.position < 1.0 {
            sorted.append(GradientStop(position: 1.0, color: last.color))
        }

        let resolvedColors = sorted.map { theme.resolveRGBA($0.color) }
        let avgAlpha = resolvedColors.reduce(0.0) { $0 + $1.alpha } / Double(resolvedColors.count)
        if sorted.count == 2 {
            let (c0, c1) = (resolvedColors[0], resolvedColors[1])
            let fnDict = "<< /FunctionType 2 /Domain [0 1] "
                + "/C0 [\(PDFNum.fmt(c0.red)) \(PDFNum.fmt(c0.green)) \(PDFNum.fmt(c0.blue))] "
                + "/C1 [\(PDFNum.fmt(c1.red)) \(PDFNum.fmt(c1.green)) \(PDFNum.fmt(c1.blue))] /N 1 >>"
            return (doc.registerFunction(fnDict), avgAlpha)
        }

        var subFuncIDs: [Int] = []
        var bounds: [String] = []
        var encodes: [String] = []
        var prevTick = 0
        for idx in 0..<(sorted.count - 1) {
            let (c0, c1) = (resolvedColors[idx], resolvedColors[idx + 1])
            let subDict = "<< /FunctionType 2 /Domain [0 1] "
                + "/C0 [\(PDFNum.fmt(c0.red)) \(PDFNum.fmt(c0.green)) \(PDFNum.fmt(c0.blue))] "
                + "/C1 [\(PDFNum.fmt(c1.red)) \(PDFNum.fmt(c1.green)) \(PDFNum.fmt(c1.blue))] /N 1 >>"
            subFuncIDs.append(doc.registerFunction(subDict))
            encodes.append("0 1")
            if idx < sorted.count - 2 {
                let maxTick = max(1, 9_999 - ((sorted.count - 3) - idx))
                let rawTick = Int((sorted[idx + 1].position * 10_000.0).rounded())
                prevTick = min(max(rawTick, prevTick + 1), maxTick)
                bounds.append(PDFNum.fmt(Double(prevTick) / 10_000.0, precision: 4))
            }
        }
        let funcsStr = subFuncIDs.map { "\($0) 0 R" }.joined(separator: " ")
        let stitchDict = "<< /FunctionType 3 /Domain [0 1] /Functions [\(funcsStr)] "
            + "/Bounds [\(bounds.joined(separator: " "))] /Encode [\(encodes.joined(separator: " "))] >>"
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
        let (dx, dy) = (cos(rad), sin(sin(0) + rad))
        let half = (abs(rect.width * dx) + abs(rect.height * dy)) * 0.5
        let (midX, midY) = (rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
        let shDict = "<< /ShadingType 2 /ColorSpace /DeviceRGB "
            + "/Coords [\(PDFNum.fmt(midX - dx * half)) \(PDFNum.fmt(midY - dy * half)) "
            + "\(PDFNum.fmt(midX + dx * half)) \(PDFNum.fmt(midY + dy * half))] "
            + "/Function \(fnID) 0 R /Extend [true true] >>"
        let name = "Sh\(shadings.count + 1)"
        shadings.append(PDFShadingRef(name: name, objectID: doc.registerShading(shDict)))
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
        let rx = max(abs(cx - rect.x), abs(rect.x + rect.width - cx))
        let ry = max(abs(cy - rect.y), abs(rect.y + rect.height - cy))
        let r = max(1.0, hypot(rx, ry))
        let shDict = "<< /ShadingType 3 /ColorSpace /DeviceRGB "
            + "/Coords [\(PDFNum.fmt(cx)) \(PDFNum.fmt(cy)) 0 \(PDFNum.fmt(cx)) \(PDFNum.fmt(cy)) \(PDFNum.fmt(r))] "
            + "/Function \(fnID) 0 R /Extend [true true] >>"
        let name = "Sh\(shadings.count + 1)"
        shadings.append(PDFShadingRef(name: name, objectID: doc.registerShading(shDict)))
        return (name, alpha)
    }

    mutating func strokeSubpaths(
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
        let pattern: [Double] = switch dash {
        case .solid: []
        case .dot: [1, 3]
        case .dash: [4, 3]
        case .lgDash: [8, 3]
        case .dashDot: [4, 3, 1, 3]
        case .lgDashDot: [8, 3, 1, 3]
        case .lgDashDotDot: [8, 3, 1, 3, 1, 3]
        case .sysDot: [1, 1]
        case .sysDash: [3, 1]
        }
        let dashStr = pattern.map { PDFNum.fmt($0 * lineWidth) }.joined(separator: " ")
        commands += "\(PDFNum.fmt(lineWidth)) w [\(dashStr)] 0 d 0 J 1 j\n"
    }

    mutating func strokeConnector(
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
            commands += "[] 0 d\n"
            for arrow in [resolved.headArrow, resolved.tailArrow].compactMap({ $0 }) {
                appendOperations(arrow.operations, offsetX: rect.x, offsetY: rect.y)
                commands += arrow.isFilled ? "f\n" : "S\n"
            }
        }
        restoreState()
    }

    mutating func appendSubpaths(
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
        var (curX, curY) = (offsetX, offsetY)
        var (subStartX, subStartY) = (offsetX, offsetY)
        var hasCurrent = false

        for op in operations {
            switch op {
            case .moveTo(let p):
                (curX, curY) = (offsetX + p.x, offsetY + p.y)
                (subStartX, subStartY) = (curX, curY)
                hasCurrent = true
                commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
            case .lineTo(let p):
                if !hasCurrent {
                    (curX, curY, subStartX, subStartY, hasCurrent) = (offsetX, offsetY, offsetX, offsetY, true)
                    commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
                }
                (curX, curY) = (offsetX + p.x, offsetY + p.y)
                commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) l\n"
            case .quadTo(let ctrl, let end):
                if !hasCurrent {
                    (curX, curY, subStartX, subStartY, hasCurrent) = (offsetX, offsetY, offsetX, offsetY, true)
                    commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
                }
                let (qx, qy, ex, ey) = (offsetX + ctrl.x, offsetY + ctrl.y, offsetX + end.x, offsetY + end.y)
                let (c1x, c1y) = (curX + (2.0 / 3.0) * (qx - curX), curY + (2.0 / 3.0) * (qy - curY))
                let (c2x, c2y) = (ex + (2.0 / 3.0) * (qx - ex), ey + (2.0 / 3.0) * (qy - ey))
                commands += "\(PDFNum.fmt(c1x)) \(PDFNum.fmt(c1y)) \(PDFNum.fmt(c2x)) \(PDFNum.fmt(c2y)) "
                    + "\(PDFNum.fmt(ex)) \(PDFNum.fmt(ey)) c\n"
                (curX, curY) = (ex, ey)
            case .cubicTo(let c1, let c2, let end):
                if !hasCurrent {
                    (curX, curY, subStartX, subStartY, hasCurrent) = (offsetX, offsetY, offsetX, offsetY, true)
                    commands += "\(PDFNum.fmt(curX)) \(PDFNum.fmt(curY)) m\n"
                }
                let (ex, ey) = (offsetX + end.x, offsetY + end.y)
                commands += "\(PDFNum.fmt(offsetX + c1.x)) \(PDFNum.fmt(offsetY + c1.y)) "
                    + "\(PDFNum.fmt(offsetX + c2.x)) \(PDFNum.fmt(offsetY + c2.y)) "
                    + "\(PDFNum.fmt(ex)) \(PDFNum.fmt(ey)) c\n"
                (curX, curY) = (ex, ey)
            case .close:
                if hasCurrent {
                    commands += "h\n"
                    (curX, curY) = (subStartX, subStartY)
                }
            }
        }
    }

}

// MARK: - Image Drawing & Hyperlinks

extension PDFPageContext {

    mutating func drawEmbeddedImage(
        _ image: PDFEmbeddedImageInfo,
        in rect: ResolvedRect,
        crop: ImageCrop,
        opacity: Double
    ) {
        let visW = max(1.0, 100.0 - crop.leadingPercent - crop.trailingPercent)
        let visH = max(1.0, 100.0 - crop.topPercent - crop.bottomPercent)
        let (fullW, fullH) = (rect.width * 100.0 / visW, rect.height * 100.0 / visH)
        let (boxX, boxY) = (rect.x - fullW * (crop.leadingPercent / 100.0), rect.y - fullH * (crop.topPercent / 100.0))

        let m: PDFAffineMatrix = switch image.exifOrientation {
        case 2: PDFAffineMatrix(a: -fullW, b: 0, c: 0, d: -fullH, tx: boxX + fullW, ty: boxY + fullH)
        case 3: PDFAffineMatrix(a: -fullW, b: 0, c: 0, d: fullH, tx: boxX + fullW, ty: boxY)
        case 4: PDFAffineMatrix(a: fullW, b: 0, c: 0, d: fullH, tx: boxX, ty: boxY)
        case 5: PDFAffineMatrix(a: 0, b: fullH, c: -fullW, d: 0, tx: boxX + fullW, ty: boxY)
        case 6: PDFAffineMatrix(a: 0, b: fullH, c: fullW, d: 0, tx: boxX, ty: boxY)
        case 7: PDFAffineMatrix(a: 0, b: -fullH, c: fullW, d: 0, tx: boxX, ty: boxY + fullH)
        case 8: PDFAffineMatrix(a: 0, b: -fullH, c: -fullW, d: 0, tx: boxX + fullW, ty: boxY + fullH)
        default: PDFAffineMatrix(a: fullW, b: 0, c: 0, d: -fullH, tx: boxX, ty: boxY + fullH)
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
        let rectArray = "[\(PDFNum.fmt(box.llx)) \(PDFNum.fmt(box.lly)) "
            + "\(PDFNum.fmt(box.urx)) \(PDFNum.fmt(box.ury))]"

        if case .url(let raw, _) = hyperlink {
            guard let safeURL = HyperlinkSanitizer.safeExternalURLString(raw) else { return }
            let action = "<< /S /URI /URI \(PDFNum.escapeLiteralString(safeURL)) >>"
            annotations.append("<< /Type /Annot /Subtype /Link /Rect \(rectArray) /Border [0 0 0] /A \(action) >>")
            return
        }
        if let targetIdx = resolveSlideJumpTarget(hyperlink), targetIdx >= 0, targetIdx < pageObjIDs.count {
            appendPageJumpAnnotation(rectArray: rectArray, targetIndex: targetIdx)
        }
    }

    private func resolveSlideJumpTarget(_ hyperlink: SlideHyperlink) -> Int? {
        switch hyperlink {
        case .url: return nil
        case .slide(let targetID, _): return slideIDToIndex[targetID]
        case .nextSlide: return pageIndex + 1 < pageCount ? pageIndex + 1 : nil
        case .previousSlide: return pageIndex > 0 ? pageIndex - 1 : nil
        case .firstSlide: return pageCount > 0 ? 0 : nil
        case .lastSlide: return pageCount > 0 ? pageCount - 1 : nil
        }
    }

    private mutating func appendPageJumpAnnotation(rectArray: String, targetIndex: Int) {
        let dest = "[\(pageObjIDs[targetIndex]) 0 R /Fit]"
        annotations.append("<< /Type /Annot /Subtype /Link /Rect \(rectArray) /Border [0 0 0] /Dest \(dest) >>")
    }
}

// MARK: - Text Layout & Span Drawing

extension PDFPageContext {
    mutating func drawTextBody(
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
            concatCTM(PDFAffineMatrix.translation(box.x + box.width, box.y).concatenating(.rotation(.pi * 0.5)))
            let rotatedBox = ResolvedRect(x: 0, y: 0, width: box.height, height: box.width)
            drawHorizontalText(body, in: rotatedBox, usesMajorFont: usesMajorFont, doc: &doc)
        case .rotate270:
            concatCTM(PDFAffineMatrix.translation(box.x, box.y + box.height).concatenating(.rotation(-.pi * 0.5)))
            let rotatedBox = ResolvedRect(x: 0, y: 0, width: box.height, height: box.width)
            drawHorizontalText(body, in: rotatedBox, usesMajorFont: usesMajorFont, doc: &doc)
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

        var (fontScale, lineReduction) = (1.0, 0.0)
        if case .shrinkText(let scalePct, let redPct) = body.autofit {
            fontScale = Double(min(max(scalePct, 1), 100)) / 100.0
            lineReduction = Double(min(max(redPct, 0), 90)) / 100.0
        }

        let lines = layoutFittedLines(
            body: body,
            columnWidth: columnWidth,
            maxHeight: rect.height * Double(columns),
            usesMajorFont: usesMajorFont,
            fontScale: &fontScale,
            lineReduction: &lineReduction
        )

        let totalH = Self.stackedHeight(of: lines)
        var curY: Double = if columns > 1 {
            0.0
        } else {
            switch body.verticalAnchor {
            case .top: 0.0
            case .middle: (rect.height - totalH) * 0.5
            case .bottom: rect.height - totalH
            }
        }

        var col = 0
        for line in lines {
            if columns > 1, col < columns - 1, curY > 0,
               curY + line.spaceBeforePoints + line.lineHeightPoints > rect.height {
                col += 1
                curY = 0.0
            }
            curY += line.spaceBeforePoints
            let originX = rect.x + Double(col) * (columnWidth + spacing)
            let baselineY = rect.y + curY + line.lineHeightPoints * 0.5 + line.maxFontSize * 0.33

            if let bullet = line.bullet {
                drawSpan(
                    bullet, atX: originX + line.bulletOffsetPoints, baselineY: baselineY,
                    fontScale: fontScale, usesMajorFont: usesMajorFont, doc: &doc
                )
            }
            if !line.spans.isEmpty {
                var cursorX = originX + line.indentPoints
                switch line.alignment {
                case .center:
                    cursorX += (line.availableWidthPoints - line.textWidthPoints) * 0.5
                case .trailing:
                    cursorX += (line.availableWidthPoints - line.textWidthPoints)
                case .leading, .justified, .distributed:
                    break
                }
                for span in line.spans {
                    drawSpan(
                        span, atX: cursorX, baselineY: baselineY,
                        fontScale: fontScale, usesMajorFont: usesMajorFont, doc: &doc
                    )
                    cursorX += span.widthPoints
                }
            }
            curY += line.lineHeightPoints + line.spaceAfterPoints
        }
    }

    private func layoutFittedLines(
        body: TextBody,
        columnWidth: Double,
        maxHeight: Double,
        usesMajorFont: Bool,
        fontScale: inout Double,
        lineReduction: inout Double
    ) -> [KinsokuLaidOutLine] {
        let themeRef = theme
        func measureChar(_ ch: Character, _ style: TextStyle, _ fSize: Double) -> Double {
            let tracking = (style.characterSpacingPoints ?? 0.0) * fontScale
            let factor = PDFFontEmbedder.advanceFactor(for: ch, style: style, theme: themeRef, usesMajor: usesMajorFont)
            return max(0.0, factor * fSize + (factor > 0 ? tracking : 0.0))
        }

        var lines = KinsokuTextLayout.layoutLines(
            body: body, columnWidthPoints: columnWidth,
            fontScale: fontScale, lineReduction: lineReduction, measureGrapheme: measureChar
        )
        if case .shrinkText = body.autofit {
            var attempts = 0
            while Self.stackedHeight(of: lines) > maxHeight, attempts < 12, fontScale > 0.25 {
                fontScale *= 0.9
                lineReduction = min(lineReduction + 0.02, 0.2)
                lines = KinsokuTextLayout.layoutLines(
                    body: body, columnWidthPoints: columnWidth,
                    fontScale: fontScale, lineReduction: lineReduction, measureGrapheme: measureChar
                )
                attempts += 1
            }
        }
        return lines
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
            var curY = rect.y
            right -= (paragraph.style.spaceBeforePoints ?? 0.0) * fontScale

            for run in paragraph.runs {
                let size = max(1.0, (run.style.fontSize ?? 18.0) * fontScale)
                let tracking = (run.style.characterSpacingPoints ?? 0.0) * fontScale
                for ch in run.plainText {
                    if ch.isNewline || (body.wrapsText && curY > rect.y && curY + size > rect.y + rect.height) {
                        right -= advance
                        curY = rect.y
                    }
                    if ch.isNewline { continue }
                    let w = PDFFontEmbedder.advanceFactor(
                        for: ch, style: run.style, theme: theme, usesMajor: usesMajorFont
                    ) * size
                    let span = KinsokuStyledSpan(
                        text: String(ch), style: run.style, hyperlink: run.hyperlink,
                        fontSize: size, widthPoints: w
                    )
                    drawSpan(
                        span, atX: right - em * 0.5 - w * 0.5, baselineY: curY + size * 0.85,
                        fontScale: fontScale, usesMajorFont: usesMajorFont, doc: &doc
                    )
                    curY += size + tracking
                }
            }
            right -= advance + (paragraph.style.spaceAfterPoints ?? 0.0) * fontScale
        }
    }

    private static func stackedHeight(of lines: [KinsokuLaidOutLine]) -> Double {
        lines.reduce(0.0) { $0 + $1.spaceBeforePoints + $1.lineHeightPoints + $1.spaceAfterPoints }
    }

    mutating func drawSpan(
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
        if baselineShift != 0.0 { renderSize *= (2.0 / 3.0) }
        let baselineY = rawBaselineY - baselineShift
        let spanRect = ResolvedRect(
            x: startX, y: baselineY - renderSize * 0.82,
            width: max(1.0, span.widthPoints), height: renderSize * 1.05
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
        if let link = span.hyperlink { recordHyperlink(link, localRect: spanRect) }

        let fgColor = span.hyperlink != nil ? .scheme(.hlink) : (style.color ?? .scheme(.tx1))
        let fg = theme.resolveRGBA(fgColor)
        guard fg.alpha > 0 else { return }

        let tracking = (style.characterSpacingPoints ?? 0.0) * fontScale
        let chunks = PDFFontEmbedder.segmentText(span.text, style: style, theme: theme, usesMajor: usesMajorFont)

        saveState()
        setAlpha(fill: fg.alpha, stroke: fg.alpha)
        setFillRGB(fg.red, fg.green, fg.blue)
        setStrokeRGB(fg.red, fg.green, fg.blue)

        var cursorX = startX
        for chunk in chunks {
            cursorX += emitSegmentedChunk(
                chunk, atX: cursorX, baselineY: baselineY,
                renderSize: renderSize, tracking: tracking, doc: &doc
            )
        }

        let drawUnderline = (style.isUnderlined == true) || (span.hyperlink != nil)
        let drawStrike = style.isStrikethrough == true
        if drawUnderline || drawStrike {
            let thickness = max(renderSize * 0.05, 0.5)
            let lineSpanW = max(span.widthPoints, cursorX - startX)
            if drawUnderline {
                let uy = baselineY + renderSize * 0.10
                commands += "\(PDFNum.fmt(startX)) \(PDFNum.fmt(uy)) \(PDFNum.fmt(lineSpanW)) \(PDFNum.fmt(thickness)) re f\n"
            }
            if drawStrike {
                let sy = baselineY - renderSize * 0.30
                commands += "\(PDFNum.fmt(startX)) \(PDFNum.fmt(sy)) \(PDFNum.fmt(lineSpanW)) \(PDFNum.fmt(thickness)) re f\n"
            }
        }
        restoreState()
    }

    private mutating func emitSegmentedChunk(
        _ chunk: PDFSegmentedChunk,
        atX cursorX: Double,
        baselineY: Double,
        renderSize: Double,
        tracking: Double,
        doc: inout PDFDocumentBuilder
    ) -> Double {
        let fontResName: String
        let encodedOperand: String
        var (syntheticBold, syntheticItalic) = (false, false)

        switch chunk.backend {
        case .standard14(let baseFont):
            fontResName = fontResourceName(for: doc.registerStandard14Font(baseFont: baseFont))
            encodedOperand = PDFWinAnsiEncoder.encodeLiteral(chunk.text)

        case let .embeddedSFNT(fontKey, face, needsBold, needsItalic):
            let objID = doc.reserveEmbeddedFont(key: fontKey, face: face)
            fontResName = fontResourceName(for: objID)
            syntheticBold = needsBold
            syntheticItalic = needsItalic
            var hex = "<"
            for gl in chunk.glyphs {
                let code = doc.allocateEmbeddedGlyphCode(
                    fontKey: fontKey,
                    glyphID: gl.glyphID,
                    utf16Units: gl.utf16Units
                )
                hex += String(format: "%04X", code)
            }
            hex += ">"
            encodedOperand = hex

        case let .cidFallbackCJK(needsBold, needsItalic):
            fontResName = fontResourceName(for: doc.reserveFallbackCJKFont())
            syntheticBold = needsBold
            syntheticItalic = needsItalic
            var hex = "<"
            for gl in chunk.glyphs {
                let code = doc.allocateFallbackGlyphCode(
                    utf16Units: gl.utf16Units,
                    width1000: gl.fallbackWidth1000
                )
                hex += String(format: "%04X", code)
            }
            hex += ">"
            encodedOperand = hex
        }

        let skewC = syntheticItalic ? 0.20 : 0.0
        commands += "BT\n/\(fontResName) \(PDFNum.fmt(renderSize)) Tf\n"
        if tracking != 0.0 { commands += "\(PDFNum.fmt(tracking)) Tc\n" }
        if syntheticBold { commands += "2 Tr \(PDFNum.fmt(max(0.25, renderSize * 0.028))) w\n" }
        commands += "1 0 \(PDFNum.fmt(skewC)) -1 \(PDFNum.fmt(cursorX)) \(PDFNum.fmt(baselineY)) Tm\n"
        commands += "\(encodedOperand) Tj\n"
        if syntheticBold { commands += "0 Tr\n" }
        if tracking != 0.0 { commands += "0 Tc\n" }
        commands += "ET\n"

        return chunk.advanceFactorSum * renderSize + Double(chunk.characterCount) * tracking
    }
}
