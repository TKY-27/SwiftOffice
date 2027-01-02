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

// MARK: - Path Painting, Gradients, Shadows and Strokes

extension PDFPageContext {
    // MARK: Path Painting, Gradients, Shadows and Strokes

    static func rectSubpath(width w: Double, height h: Double) -> ResolvedSubpath {
        ResolvedSubpath(operations: [
            .moveTo(ResolvedPoint(x: 0, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: h)),
            .lineTo(ResolvedPoint(x: 0, y: h)),
            .close
        ])
    }

    mutating func paintSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: ResolvedRect,
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        shadow: OfficeShadowStyle?,
        doc: inout PDFDocumentBuilder
    ) {
        guard !subpaths.isEmpty, fill != .none || stroke != nil else { return }
        mark(.artifact(.layout))
        if let shadow, fill != .none || stroke != nil {
            drawShadowPass(subpaths: subpaths, in: rect, shadow: shadow, opacityScale: 1.0)
        }
        for sp in subpaths where sp.fillMode != .none {
            let spFill = fill.adjusted(for: sp, width: rect.width, height: rect.height, theme: theme)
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
        shadow: OfficeShadowStyle,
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
        fill: OfficeFillStyle,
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
            paintShading(Self.linearShading(angle: angle, in: rect), stops: stops, inside: subpath, of: rect, doc: &doc)
        case .radialGradient(let stops, let centerX, let centerY):
            let geometry = Self.radialShading(centerX: centerX, centerY: centerY, in: rect)
            paintShading(geometry, stops: stops, inside: subpath, of: rect, doc: &doc)
        case .pattern, .pathGradient:
            let picture = fill.patternPicture(width: rect.width, height: rect.height, theme: theme)
            fillSubpath(subpath, in: rect, fill: picture, doc: &doc)
        case .picture(let asset, let crop, let opacityPercent):
            let opacity = OfficeFillStyle.share(opacityPercent)
            guard rect.width > 0, rect.height > 0 else { return }
            if MetafileDecoder.isEMF(asset.data) || MetafileDecoder.isWMF(asset.data),
               let cmds = try? MetafileDecoder.decode(asset.data, targetWidthPt: rect.width, targetHeightPt: rect.height) {
                saveState()
                appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
                commands += "W* n\n"
                drawMetafileCommands(cmds, offsetX: rect.x, offsetY: rect.y, opacity: opacity, doc: &doc)
                restoreState()
            } else if let embedded = doc.embedImage(asset) {
                saveState()
                appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
                commands += "W* n\n"
                drawEmbeddedImage(embedded, in: rect, crop: crop, opacity: opacity)
                restoreState()
            } else {
                saveState()
                appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
                commands += "W* n\n"
                drawMissingImagePlaceholder(rect, rotation: 0)
                restoreState()
            }
        }
    }

    /// Paints a gradient clipped to `subpath`. Stops of different opacity go into a luminosity soft mask.
    private mutating func paintShading(
        _ geometry: String,
        stops: [GradientStop],
        inside subpath: ResolvedSubpath,
        of rect: ResolvedRect,
        doc: inout PDFDocumentBuilder
    ) {
        let stops = Self.normalizedStops(stops)
        let colors = stops.map { theme.resolveRGBA($0.color) }
        guard let first = colors.first, colors.contains(where: { $0.alpha > 0 }) else { return }
        let positions = stops.map(\.position)
        let color = Self.gradientFunction(positions: positions, values: colors.map { [$0.red, $0.green, $0.blue] }, doc: &doc)
        let shading = doc.registerShading("<< \(geometry) /ColorSpace /DeviceRGB /Function \(color) 0 R /Extend [true true] >>")
        let name = "Sh\(shadings.count + 1)"
        shadings.append(PDFNamedResource(name: name, objectID: shading))

        saveState()
        if colors.allSatisfy({ abs($0.alpha - first.alpha) < 0.0005 }) {
            setAlpha(fill: first.alpha, stroke: first.alpha)
        } else {
            setAlpha(fill: 1, stroke: 1)
            let opacity = Self.gradientFunction(positions: positions, values: colors.map { [$0.alpha] }, doc: &doc)
            let mask = doc.registerSoftMask(
                shading: "<< \(geometry) /ColorSpace /DeviceGray /Function \(opacity) 0 R /Extend [true true] >>",
                bounds: subpath.bounds(offsetX: rect.x, offsetY: rect.y)
            )
            let maskName = "SM\(softMasks.count + 1)"
            softMasks.append(PDFNamedResource(name: maskName, objectID: mask))
            commands += "/\(maskName) gs\n"
        }
        appendOperations(subpath.operations, offsetX: rect.x, offsetY: rect.y)
        commands += "W* n /\(name) sh\n"
        restoreState()
    }

    /// Stops in ascending order, covering 0...1.
    private static func normalizedStops(_ stops: [GradientStop]) -> [GradientStop] {
        var sorted = stops.sorted { $0.position < $1.position }
        for idx in sorted.indices { sorted[idx].position = min(max(sorted[idx].position, 0.0), 1.0) }
        guard let first = sorted.first, let last = sorted.last else { return [] }
        if first.position > 0.0 { sorted.insert(GradientStop(position: 0.0, color: first.color), at: 0) }
        if last.position < 1.0 || sorted.count == 1 { sorted.append(GradientStop(position: 1.0, color: last.color)) }
        return sorted
    }

    /// A function of 0...1 through `values`, one array of components per position.
    private static func gradientFunction(positions: [Double], values: [[Double]], doc: inout PDFDocumentBuilder) -> Int {
        func segment(_ index: Int) -> Int {
            let ends = [values[index], values[index + 1]].map { value in value.map { PDFNum.fmt($0) }.joined(separator: " ") }
            return doc.registerFunction("<< /FunctionType 2 /Domain [0 1] /C0 [\(ends[0])] /C1 [\(ends[1])] /N 1 >>")
        }
        guard positions.count > 2 else { return segment(0) }

        let last = positions.count - 2
        var bounds: [String] = []
        var prevTick = 0
        for idx in 0..<last {
            // Bounds have to increase strictly inside 0...1, also where stops share a position.
            let maxTick = max(1, 9_999 - (last - 1 - idx))
            let rawTick = Int((positions[idx + 1] * 10_000.0).rounded())
            prevTick = min(max(rawTick, prevTick + 1), maxTick)
            bounds.append(PDFNum.fmt(Double(prevTick) / 10_000.0, precision: 4))
        }
        let functions = (0...last).map { "\(segment($0)) 0 R" }.joined(separator: " ")
        let encode = [String](repeating: "0 1", count: last + 1).joined(separator: " ")
        return doc.registerFunction(
            "<< /FunctionType 3 /Domain [0 1] /Functions [\(functions)] "
                + "/Bounds [\(bounds.joined(separator: " "))] /Encode [\(encode)] >>"
        )
    }

    private static func linearShading(angle: Double, in rect: ResolvedRect) -> String {
        let rad = angle * .pi / 180.0
        let (dx, dy) = (cos(rad), sin(rad))
        let half = (abs(rect.width * dx) + abs(rect.height * dy)) * 0.5
        let (midX, midY) = (rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
        return "/ShadingType 2 /Coords [\(PDFNum.fmt(midX - dx * half)) \(PDFNum.fmt(midY - dy * half)) "
            + "\(PDFNum.fmt(midX + dx * half)) \(PDFNum.fmt(midY + dy * half))]"
    }

    private static func radialShading(centerX: Double, centerY: Double, in rect: ResolvedRect) -> String {
        let cx = rect.x + rect.width * min(max(centerX, 0.0), 1.0)
        let cy = rect.y + rect.height * min(max(centerY, 0.0), 1.0)
        let rx = max(abs(cx - rect.x), abs(rect.x + rect.width - cx))
        let ry = max(abs(cy - rect.y), abs(rect.y + rect.height - cy))
        let center = "\(PDFNum.fmt(cx)) \(PDFNum.fmt(cy))"
        return "/ShadingType 3 /Coords [\(center) 0 \(center) \(PDFNum.fmt(max(1.0, hypot(rx, ry))))]"
    }

    mutating func strokeSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: ResolvedRect,
        stroke: OfficeStrokeStyle,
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
        case .longDash: [8, 3]
        case .dashDot: [4, 3, 1, 3]
        case .longDashDot: [8, 3, 1, 3]
        case .longDashDotDot: [8, 3, 1, 3, 1, 3]
        case .systemDot: [1, 1]
        case .systemDash: [3, 1]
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
        stroke: OfficeStrokeStyle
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

private extension ResolvedSubpath {
    /// Bounding box of all points, control points included.
    func bounds(offsetX: Double, offsetY: Double) -> ResolvedRect {
        let points = operations.flatMap { operation -> [ResolvedPoint] in
            switch operation {
            case .moveTo(let point), .lineTo(let point): [point]
            case .quadTo(let control, let end): [control, end]
            case .cubicTo(let first, let second, let end): [first, second, end]
            case .close: []
            }
        }
        let (minX, maxX) = (points.map(\.x).min() ?? 0, points.map(\.x).max() ?? 0)
        let (minY, maxY) = (points.map(\.y).min() ?? 0, points.map(\.y).max() ?? 0)
        // Paths that start without a move begin at the origin.
        let (left, top) = (min(0, minX), min(0, minY))
        return ResolvedRect(x: offsetX + left, y: offsetY + top, width: max(0, maxX) - left, height: max(0, maxY) - top)
    }
}

// MARK: - Image Drawing and Hyperlinks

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

    /// Whether a click on the link leads anywhere.
    func isShown(_ hyperlink: OfficeHyperlink) -> Bool {
        if case .url(let raw, _) = hyperlink { return LinkSafety.pageAddress(raw) != nil }
        return hyperlink.target(from: pageIndex, of: pageCount, slides: slideIDToIndex) != nil
    }

    /// `isWholeElement` is for the link of an object, whose text is not marked as a link yet.
    mutating func recordHyperlink(_ hyperlink: OfficeHyperlink?, localRect: ResolvedRect, isWholeElement: Bool = false) {
        guard let hyperlink, localRect.width > 0, localRect.height > 0 else { return }
        let box = currentCTM.boundingBox(of: localRect)
        guard box.urx > box.llx, box.ury > box.lly else { return }
        let rectArray = "[\(PDFNum.fmt(box.llx)) \(PDFNum.fmt(box.lly)) "
            + "\(PDFNum.fmt(box.urx)) \(PDFNum.fmt(box.ury))]"

        if case .url(let raw, _) = hyperlink {
            guard let safeURL = LinkSafety.pageAddress(raw) else { return }
            let action = "<< /S /URI /URI \(PDFNum.escapeLiteralString(safeURL)) >>"
            addAnnotation(rect: rectArray, action: "/A \(action)", contents: hyperlink.tooltip ?? safeURL, isWholeElement: isWholeElement)
            return
        }
        if let target = hyperlink.target(from: pageIndex, of: pageCount, slides: slideIDToIndex), target < pageObjIDs.count {
            addAnnotation(
                rect: rectArray, action: "/Dest [\(pageObjIDs[target]) 0 R /Fit]",
                contents: hyperlink.tooltip ?? "Page \(target + 1)", isWholeElement: isWholeElement
            )
        }
    }

    private mutating func addAnnotation(rect: String, action: String, contents: String, isWholeElement: Bool) {
        var owner = tags?.scope.link?.node
        if owner == nil, let container = tags?.scope.container {
            if isWholeElement {
                // The first text of the object becomes the link.
                tags?.scope.openLinks.append(annotations.count)
            } else {
                // The text is part of a picture or skipped, but the link can still be followed.
                owner = tags?.tree.add(.link, to: container)
            }
        }
        annotations.append(PDFLinkAnnotation(rect: rect, action: action, contents: contents, owner: owner))
    }
}

// MARK: - Text Layout and Span Drawing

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

        enterText(body, isTitle: usesMajorFont)
        endMarkBeforeSaving()
        // Every span has a graphics state of its own, and PDF/A limits how many are inside each other.
        if body.direction == .horizontal, doc.isArchival {
            return drawHorizontalText(body, in: box, usesMajorFont: usesMajorFont, doc: &doc)
        }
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
               curY + line.spacingBefore + line.lineHeightPoints > rect.height {
                col += 1
                curY = 0.0
            }
            curY += line.spacingBefore
            let originX = rect.x + Double(col) * (columnWidth + spacing)
            let baselineY = rect.y + curY + line.baselinePoints

            if !line.bullet.isEmpty {
                var cursorX = originX + line.bulletStartPoints
                for span in line.visualBullet {
                    markText(paragraph: line.paragraph, isBullet: true, link: nil)
                    drawSpan(
                        span, atX: cursorX, baselineY: baselineY,
                        fontScale: fontScale, usesMajorFont: usesMajorFont, doc: &doc
                    )
                    cursorX += span.widthPoints
                }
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
                for span in line.visualSpans {
                    drawSpan(
                        span, atX: cursorX, baselineY: baselineY,
                        fontScale: fontScale, usesMajorFont: usesMajorFont, paragraph: line.paragraph, doc: &doc
                    )
                    cursorX += span.widthPoints
                }
            }
            curY += line.lineHeightPoints + line.spacingAfter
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
        func layout() -> [KinsokuLaidOutLine] {
            KinsokuTextLayout.layoutLines(
                body: body, columnWidthPoints: columnWidth, fontScale: fontScale, lineReduction: lineReduction,
                theme: theme, usesMajorFont: usesMajorFont
            )
        }

        var lines = layout()
        if case .shrinkText = body.autofit {
            var attempts = 0
            while Self.stackedHeight(of: lines) > maxHeight, attempts < 12, fontScale > 0.25 {
                fontScale *= 0.9
                lineReduction = min(lineReduction + 0.02, 0.2)
                lines = layout()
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
        for (index, paragraph) in body.paragraphs.enumerated() {
            let em = max(1.0, (paragraph.runs.compactMap(\.style.fontSize).max() ?? 18.0) * fontScale)
            let advance = paragraph.style.lineHeight(of: em, scale: fontScale)
            let space = paragraph.style.space(around: em, scale: fontScale)
            var curY = rect.y
            right -= space.before

            for run in paragraph.runs {
                let size = max(1.0, (run.style.fontSize ?? 18.0) * fontScale)
                let tracking = (run.style.characterSpacing ?? 0.0) * fontScale
                for ch in run.shownText {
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
                        fontScale: fontScale, usesMajorFont: usesMajorFont, paragraph: index, doc: &doc
                    )
                    curY += size + tracking
                }
            }
            right -= advance + space.after
        }
    }

    private static func stackedHeight(of lines: [KinsokuLaidOutLine]) -> Double {
        lines.reduce(0.0) { $0 + $1.spacingBefore + $1.lineHeightPoints + $1.spacingAfter }
    }

    mutating func drawSpan(
        _ span: KinsokuStyledSpan,
        atX startX: Double,
        baselineY rawBaselineY: Double,
        fontScale: Double,
        usesMajorFont: Bool,
        paragraph: Int? = nil,
        doc: inout PDFDocumentBuilder
    ) {
        guard !span.text.isEmpty else { return }
        if let (plain, scale) = span.unstretched {
            if paragraph != nil { endMarkBeforeSaving() }
            saveState()
            concatCTM(PDFAffineMatrix(a: scale, b: 0, c: 0, d: 1, tx: startX, ty: 0))
            drawSpan(
                plain, atX: 0, baselineY: rawBaselineY, fontScale: fontScale, usesMajorFont: usesMajorFont, paragraph: paragraph,
                doc: &doc
            )
            restoreState()
            return
        }
        let style = span.style
        var renderSize = span.fontSize
        let baselineShift = renderSize * (style.baselineOffsetPercent ?? 0.0) / 100.0
        if baselineShift != 0.0 { renderSize *= OfficeTextFont.raisedTextScale }
        let baselineY = rawBaselineY - baselineShift
        let spanRect = ResolvedRect(
            x: startX, y: baselineY - renderSize * 0.82,
            width: max(1.0, span.widthPoints), height: renderSize * 1.05
        )

        if let hl = style.highlightColor {
            let hc = theme.resolveRGBA(hl)
            if hc.alpha > 0 {
                mark(.artifact(.layout))
                saveState()
                setAlpha(fill: hc.alpha, stroke: hc.alpha)
                setFillRGB(hc.red, hc.green, hc.blue)
                commands += "\(PDFNum.fmt(spanRect.x)) \(PDFNum.fmt(spanRect.y)) "
                    + "\(PDFNum.fmt(spanRect.width)) \(PDFNum.fmt(spanRect.height)) re f\n"
                restoreState()
            }
        }
        if let paragraph { markText(paragraph: paragraph, link: span.hyperlink) }
        if let link = span.hyperlink { recordHyperlink(link, localRect: spanRect) }

        let fgColor = span.hyperlink != nil ? .scheme(.hyperlink) : (style.color ?? .scheme(.text1))
        let fg = theme.resolveRGBA(fgColor)
        guard fg.alpha > 0 else { return }

        let tracking = (style.characterSpacing ?? 0.0) * fontScale
        let font = OfficeTextFont.resolve(style, theme: theme, usesMajor: usesMajorFont)
        saveState()
        setAlpha(fill: fg.alpha, stroke: fg.alpha)
        setFillRGB(fg.red, fg.green, fg.blue)
        setStrokeRGB(fg.red, fg.green, fg.blue)

        var cursorX = startX
        for piece in span.pieces {
            let chunks = PDFFontEmbedder.chunks(
                of: piece.text, context: piece.context, language: style.language, font: font, kerns: tracking == 0
            )
            for chunk in chunks {
                cursorX += emitSegmentedChunk(
                    chunk, atX: cursorX, baselineY: baselineY,
                    renderSize: renderSize, tracking: tracking, doc: &doc
                )
            }
            cursorX += piece.extraAdvance
        }

        let lines = TextLineBar.bars(
            underline: style.isUnderlined == true || span.hyperlink != nil, strikethrough: style.isStrikethrough == true,
            fontSize: renderSize
        )
        let width = max(span.widthPoints, cursorX - startX)
        for line in lines {
            commands += [startX, baselineY + line.offset, width, line.thickness].map { PDFNum.fmt($0) }.joined(separator: " ") + " re f\n"
        }
        restoreState()
    }

    @inline(__always)
    static func appendHex16(_ code: UInt16, into out: inout [UInt8]) {
        @inline(__always)
        func nibble(_ v: UInt16) -> UInt8 {
            let n = UInt8(v & 0xF)
            return n < 10 ? (0x30 + n) : (0x37 + n)
        }
        out.append(nibble(code >> 12))
        out.append(nibble(code >> 8))
        out.append(nibble(code >> 4))
        out.append(nibble(code))
    }

    private mutating func emitSegmentedChunk(
        _ chunk: PDFSegmentedChunk,
        atX cursorX: Double,
        baselineY: Double,
        renderSize: Double,
        tracking: Double,
        doc: inout PDFDocumentBuilder
    ) -> Double {
        let syntheticBold: Bool
        let syntheticItalic: Bool
        switch chunk.backend {
        case .standard14:
            (syntheticBold, syntheticItalic) = (false, false)
        case let .embeddedSFNT(_, _, bold, italic), let .cidFallbackCJK(bold, italic):
            (syntheticBold, syntheticItalic) = (bold, italic)
        }
        let skewC = syntheticItalic ? 0.20 : 0.0
        commands += "BT\n"
        // Letters that connect have no room between them.
        let tracking = chunk.isCursive ? 0 : tracking
        // The advances of imitated bold include the stroke; Tz also scales the character spacing.
        let boldSpacing = syntheticBold ? OfficeTextFont.syntheticBoldAdvance * renderSize : 0.0
        let characterSpacing = (tracking + boldSpacing) / chunk.widthScale
        if characterSpacing != 0.0 { commands += "\(PDFNum.fmt(characterSpacing)) Tc\n" }
        if chunk.widthScale != 1.0 { commands += "\(PDFNum.fmt(chunk.widthScale * 100.0)) Tz\n" }
        if syntheticBold { commands += "2 Tr \(PDFNum.fmt(max(0.25, renderSize * 0.028))) w\n" }
        func move(toX x: Double, y: Double) -> String { "1 0 \(PDFNum.fmt(skewC)) -1 \(PDFNum.fmt(x)) \(PDFNum.fmt(y)) Tm\n" }
        if case .embeddedSFNT(let fontKey, let face, _, _) = chunk.backend, chunk.glyphs.first?.placement != nil {
            appendPlacedGlyphs(
                of: chunk, fontKey: fontKey, face: face, renderSize: renderSize, tracking: tracking, spacing: characterSpacing, doc: &doc
            ) { move(toX: cursorX + $0, y: baselineY - $1) }
        } else {
            commands += move(toX: cursorX, y: baselineY)
            if let actualText = chunk.actualText { commands += Self.beginMarking(actualText.utf16) }
            if case .standard14(let baseFont) = chunk.backend {
                doc.useForeignFont(baseFont)
                let id = doc.registerStandard14Font(baseFont: baseFont, hasEuro: chunk.text.contains("€"))
                selectFont(id, size: renderSize)
                commands += "\(PDFWinAnsiEncoder.encodeLiteral(chunk.text)) Tj\n"
            } else {
                appendGlyphs(of: chunk, renderSize: renderSize, doc: &doc)
            }
            if chunk.actualText != nil { commands += "EMC\n" }
        }
        if syntheticBold { commands += "0 Tr\n" }
        if chunk.widthScale != 1.0 { commands += "100 Tz\n" }
        if characterSpacing != 0.0 { commands += "0 Tc\n" }
        commands += "ET\n"

        return chunk.advanceFactorSum * renderSize + Double(chunk.characterCount) * tracking
    }

    private mutating func selectFont(_ id: Int, size: Double) {
        let name = fontResourceName(for: id)
        commands += "/\(name) \(PDFNum.fmt(size)) Tf\n"
    }

    private mutating func appendGlyphs(of chunk: PDFSegmentedChunk, renderSize: Double, doc: inout PDFDocumentBuilder) {
        var fontID: Int?
        var hex: [UInt8] = []
        hex.reserveCapacity(chunk.glyphs.count * 4)
        func flush() {
            guard !hex.isEmpty else { return }
            commands += "<\(String(decoding: hex, as: UTF8.self))> Tj\n"
            hex.removeAll(keepingCapacity: true)
        }
        for glyph in chunk.glyphs {
            let assigned: PDFDocumentBuilder.GlyphCode
            switch chunk.backend {
            case .standard14: return
            case .embeddedSFNT(let key, let face, _, _):
                assigned = doc.allocateEmbeddedGlyphCode(
                    fontKey: key, face: face, glyphID: glyph.glyphID, utf16Units: glyph.utf16Units
                )
            case .cidFallbackCJK:
                assigned = doc.allocateFallbackGlyphCode(utf16Units: glyph.utf16Units, width1000: glyph.fallbackWidth1000)
            }
            if fontID != assigned.fontID {
                flush()
                selectFont(assigned.fontID, size: renderSize)
                fontID = assigned.fontID
            }
            let mark = (assigned.needsActualText || needsActualText(glyph.utf16Units)) && chunk.actualText == nil
            if mark {
                flush()
                commands += Self.beginMarking(glyph.utf16Units)
            }
            Self.appendHex16(assigned.code, into: &hex)
            if mark || hex.count >= Self.longestHex { flush() }
            if mark { commands += "EMC\n" }
        }
        flush()
    }

    /// Shows shaped glyphs: neighbours that follow each other as the font says in one string, all others where they belong.
    /// A cluster of several glyphs carries its text itself, because no single glyph stands for it. Some viewers ask the glyphs
    /// all the same, so the first one has the text and the others have none.
    ///
    /// `spacing` is what viewers add behind every glyph (`Tc`).
    private mutating func appendPlacedGlyphs(
        of chunk: PDFSegmentedChunk, fontKey: String, face: SFNTFontFace, renderSize: Double, tracking: Double, spacing: Double,
        doc: inout PDFDocumentBuilder, move: (Double, Double) -> String
    ) {
        var hex = ""
        func flush() {
            if !hex.isEmpty { commands += chunk.isKerned ? "[<\(hex)>] TJ\n" : "<\(hex)> Tj\n" }
            hex = ""
        }
        var fontID: Int?
        var pen: (x: Double, y: Double)?
        var index = 0
        while index < chunk.glyphs.count {
            guard let cluster = chunk.glyphs[index].placement?.cluster else { return }
            var end = index + 1
            while end < chunk.glyphs.count, chunk.glyphs[end].placement?.cluster == cluster { end += 1 }
            let isGroup = end - index > 1
            if isGroup {
                flush()
                commands += Self.beginMarking(chunk.glyphs[index].utf16Units)
            }
            for (number, glyph) in chunk.glyphs[index..<end].enumerated() {
                guard let place = glyph.placement else { continue }
                let target = (x: place.x * renderSize + Double(cluster) * tracking, y: place.y * renderSize)
                if chunk.isKerned, !hex.isEmpty, let last = pen, last.y == target.y {
                    let step = ((last.x - target.x) / renderSize * 1_000).rounded()
                    if step != 0 { hex += "> \(Int(step)) <" }
                    pen = (last.x - step * renderSize / 1_000, last.y)
                } else if tracking != 0 || pen.map({ abs($0.x - target.x) > 0.005 || abs($0.y - target.y) > 0.005 }) ?? true {
                    flush()
                    commands += move(target.x, target.y)
                }
                let units = number == 0 ? glyph.utf16Units : []
                let assigned = doc.allocateEmbeddedGlyphCode(fontKey: fontKey, face: face, glyphID: glyph.glyphID, utf16Units: units)
                if fontID != assigned.fontID {
                    flush()
                    selectFont(assigned.fontID, size: renderSize)
                    fontID = assigned.fontID
                }
                let mark = (assigned.needsActualText || needsActualText(units)) && !isGroup
                if mark || hex.utf8.count >= Self.longestHex { flush() }
                if mark { commands += Self.beginMarking(units) }
                hex += String(format: "%04X", assigned.code)
                if mark {
                    flush()
                    commands += "EMC\n"
                }
                // Steps of a kerned word are rounded, and the next one makes up for it.
                let start = chunk.isKerned && abs((pen?.x ?? target.x) - target.x) < renderSize / 1_000 ? pen?.x ?? target.x : target.x
                pen = (start + Double(face.scaledWidth1000(for: glyph.glyphID)) / 1_000 * renderSize + spacing, target.y)
            }
            if isGroup {
                flush()
                commands += "EMC\n"
            }
            index = end
        }
        flush()
    }

    /// Digits of a string with as many bytes as PDF/A allows, in whole glyphs.
    private static let longestHex = PDFALimits.stringBytes / 2 * 4

    /// Nobody can know what a character for private use means, so tagged files state it a second time (ISO 19005-2, 6.2.11.7.3).
    private func needsActualText(_ units: [UInt16]) -> Bool {
        guard tags != nil else { return false }
        return String(decoding: units, as: UTF16.self).unicodeScalars.contains { $0.properties.generalCategory == .privateUse }
    }

    private static func beginMarking(_ units: some Sequence<UInt16>) -> String {
        "/Span <</ActualText <FEFF" + units.map { String(format: "%04X", $0) }.joined() + ">>> BDC\n"
    }
}
