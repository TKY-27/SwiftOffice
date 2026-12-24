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

/// Maps slide-space frames into point-space rectangles while tracking group mirror parity
/// so child stroke widths and text remain undistorted and upright.
private struct SoftwareFrameMapping {
    var offsetX: Double = 0
    var offsetY: Double = 0
    var scaleX: Double = 1
    var scaleY: Double = 1
    var mirrorX: Bool = false
    var mirrorY: Bool = false

    func rect(_ frame: OfficeFrame) -> CanvasRect {
        CanvasRect(
            x: offsetX + frame.x.points * scaleX,
            y: offsetY + frame.y.points * scaleY,
            width: max(0, frame.width.points * scaleX),
            height: max(0, frame.height.points * scaleY)
        )
    }
}

/// High-fidelity pure-Swift `SoftwareCanvas` scene painter with geometry, gradient, shadow,
/// connector/arrowhead, masked/cropped image, and Kinsoku rich-text parity across Linux, Windows, macOS, and WASI.
package struct SoftwarePagePainter {
    let theme: Theme

    package init(theme: Theme) {
        self.theme = theme
    }

    package func paint(_ elements: [PageElement], into canvas: inout SoftwareCanvas) {
        paintElements(elements, mapping: SoftwareFrameMapping(), into: &canvas)
    }

    private func paintElements(
        _ elements: [PageElement],
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        for element in elements {
            switch element {
            case .shape(let shape):
                paintShape(shape, mapping: mapping, into: &canvas)
            case .textBox(let box):
                paintTextBox(box, mapping: mapping, into: &canvas)
            case .connector(let conn):
                paintConnector(conn, mapping: mapping, into: &canvas)
            case .picture(let pic):
                paintPicture(pic, mapping: mapping, into: &canvas)
            case .group(let grp):
                paintGroup(grp, mapping: mapping, into: &canvas)
            case .table, .chart:
                if let expanded = try? VisualElements.expand([element], theme: theme) {
                    paintElements(expanded, mapping: mapping, into: &canvas)
                }
            case .preserved(let preserved):
                if !preserved.fallbackElements.isEmpty {
                    paintElements(preserved.fallbackElements, mapping: mapping, into: &canvas)
                }
            }
        }
    }

    // MARK: - Element Renderers

    private func paintTextBox(
        _ box: TextBox,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        let rect = mapping.rect(box.frame)
        withTransform(around: rect, rotationDegrees: box.rotation, into: &canvas) { cnv in
            let subpaths = [Self.rectSubpath(width: rect.width, height: rect.height)]
            paintSubpaths(subpaths, in: rect, fill: box.fill, stroke: box.stroke, shadow: nil, into: &cnv)
            withUnmirroredText(around: rect, mapping: mapping, into: &cnv) { textCanvas in
                paintTextBody(box.text, in: rect, usesMajorFont: Self.isTitle(box.placeholder), into: &textCanvas)
            }
        }
    }

    private func paintShape(
        _ shape: AutoShape,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        let rect = mapping.rect(shape.frame)
        let rotation = shape.rotation
        let adjOverrides = Dictionary(uniqueKeysWithValues: shape.adjustments.map { ($0.key, Double($0.value)) })

        if shape.customGeometry == nil && shape.geometry == .line {
            if let stroke = shape.stroke {
                withTransform(around: rect, rotationDegrees: rotation, into: &canvas) { cnv in
                    strokeConnector(
                        preset: "line",
                        in: rect,
                        flipH: shape.isFlippedHorizontally,
                        flipV: shape.isFlippedVertically,
                        adjustments: shape.adjustments,
                        stroke: stroke,
                        into: &cnv
                    )
                }
            }
        } else {
            let subpaths = resolveShapeSubpaths(shape, width: rect.width, height: rect.height, adjustOverrides: adjOverrides)
            withTransform(
                around: rect,
                rotationDegrees: rotation,
                flipH: shape.isFlippedHorizontally,
                flipV: shape.isFlippedVertically,
                into: &canvas
            ) { cnv in
                paintSubpaths(subpaths, in: rect, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow, into: &cnv)
            }
        }

        guard let body = shape.text else { return }
        let textRect = resolveShapeTextRect(shape, in: rect, adjustOverrides: adjOverrides)
        withTransform(around: rect, rotationDegrees: rotation, into: &canvas) { cnv in
            withUnmirroredText(around: textRect, mapping: mapping, into: &cnv) { textCanvas in
                paintTextBody(body, in: textRect, usesMajorFont: Self.isTitle(shape.placeholder), into: &textCanvas)
            }
        }
    }

    private func paintConnector(
        _ connector: Connector,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        let rect = mapping.rect(connector.frame)
        withTransform(around: rect, rotationDegrees: connector.rotation, into: &canvas) { cnv in
            strokeConnector(
                preset: connector.geometry.ooxmlName,
                in: rect,
                flipH: connector.isFlippedHorizontally,
                flipV: connector.isFlippedVertically,
                adjustments: connector.adjustments,
                stroke: connector.stroke,
                into: &cnv
            )
        }
    }

    private func paintGroup(
        _ group: ShapeGroup,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        let rect = mapping.rect(group.frame)
        let child = group.childCoordinateFrame ?? group.frame
        var inner = SoftwareFrameMapping()
        inner.scaleX = child.width.points > 0 ? rect.width / child.width.points : 1.0
        inner.scaleY = child.height.points > 0 ? rect.height / child.height.points : 1.0
        inner.offsetX = rect.x - child.x.points * inner.scaleX
        inner.offsetY = rect.y - child.y.points * inner.scaleY
        inner.mirrorX = mapping.mirrorX != group.isFlippedHorizontally
        inner.mirrorY = mapping.mirrorY != group.isFlippedVertically

        withTransform(
            around: rect,
            rotationDegrees: group.rotation,
            flipH: group.isFlippedHorizontally,
            flipV: group.isFlippedVertically,
            into: &canvas
        ) { cnv in
            guard group.clipsToFrame else { return paintElements(group.elements, mapping: inner, into: &cnv) }
            cnv.saveState()
            cnv.clip(to: rect)
            paintElements(group.elements, mapping: inner, into: &cnv)
            cnv.restoreState()
        }
    }

    private func paintPicture(
        _ picture: Picture,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        if MetafileDecoder.isEMF(picture.image.data) || MetafileDecoder.isWMF(picture.image.data) {
            paintMetafilePicture(picture, mapping: mapping, into: &canvas)
            return
        }
        guard let decoded = Self.decodeRasterImage(picture.image) else {
            paintMissingImagePlaceholder(mapping.rect(picture.frame), rotation: picture.rotation, into: &canvas)
            return
        }
        let placement = ImageAsset.computePlacement(
            imageSize: (width: decoded.width, height: decoded.height),
            dpi: (x: decoded.dpiX, y: decoded.dpiY),
            targetFrame: picture.frame,
            placement: picture.placement,
            manualCrop: picture.crop
        )
        let rect = mapping.rect(placement.frame)
        guard rect.width > 0, rect.height > 0 else { return }

        let maskSubpaths = resolveMaskSubpaths(picture.maskGeometry, width: rect.width, height: rect.height)
        let maskPath = Self.buildCanvasPath(from: maskSubpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
        let opacity = min(max(picture.opacityPercent / 100.0, 0.0), 1.0)

        withTransform(around: rect, rotationDegrees: picture.rotation, into: &canvas) { cnv in
            if let shadow = picture.shadow {
                paintShadowPass(subpaths: maskSubpaths, in: rect, shadow: shadow, opacityScale: opacity, into: &cnv)
            }
            cnv.saveState()
            cnv.clip(to: maskPath, rule: .evenOdd)
            cnv.drawRGBAImage(
                decoded,
                in: rect,
                cropTop: placement.crop.topPercent / 100.0,
                cropLeft: placement.crop.leadingPercent / 100.0,
                cropBottom: placement.crop.bottomPercent / 100.0,
                cropRight: placement.crop.trailingPercent / 100.0,
                opacity: opacity
            )
            cnv.restoreState()

            if let stroke = picture.stroke {
                cnv.saveState()
                cnv.globalOpacity *= opacity
                strokeSubpaths(maskSubpaths, in: rect, stroke: stroke, into: &cnv)
                cnv.restoreState()
            }
        }
    }

    private func paintMetafilePicture(
        _ picture: Picture,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas
    ) {
        let rect = mapping.rect(picture.frame)
        guard rect.width > 0, rect.height > 0,
              let cmds = try? MetafileDecoder.decode(
                  picture.image.data, targetWidthPt: rect.width, targetHeightPt: rect.height
              ) else {
            paintMissingImagePlaceholder(rect, rotation: picture.rotation, into: &canvas)
            return
        }
        let maskSubpaths = resolveMaskSubpaths(picture.maskGeometry, width: rect.width, height: rect.height)
        let maskPath = Self.buildCanvasPath(from: maskSubpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
        let opacity = min(max(picture.opacityPercent / 100.0, 0.0), 1.0)

        withTransform(around: rect, rotationDegrees: picture.rotation, into: &canvas) { cnv in
            if let shadow = picture.shadow {
                paintShadowPass(subpaths: maskSubpaths, in: rect, shadow: shadow, opacityScale: opacity, into: &cnv)
            }
            cnv.saveState()
            cnv.clip(to: maskPath, rule: .evenOdd)
            cnv.translateBy(x: rect.x, y: rect.y)
            cnv.drawMetafile(cmds, opacity: opacity)
            cnv.restoreState()

            if let stroke = picture.stroke {
                cnv.saveState()
                cnv.globalOpacity *= opacity
                strokeSubpaths(maskSubpaths, in: rect, stroke: stroke, into: &cnv)
                cnv.restoreState()
            }
        }
    }

    fileprivate func paintMissingImagePlaceholder(
        _ rect: CanvasRect,
        rotation: Double,
        into canvas: inout SoftwareCanvas
    ) {
        guard rect.width > 0, rect.height > 0 else { return }
        withTransform(around: rect, rotationDegrees: rotation, into: &canvas) { cnv in
            cnv.fillRect(rect, color: CanvasRGBA(r: 230, g: 230, b: 230, a: 255))
            cnv.strokeRect(
                rect,
                color: CanvasRGBA(r: 153, g: 153, b: 153, a: 255),
                style: CanvasStrokeStyle(width: 1.0)
            )
        }
    }
}

// MARK: - Geometry, Fill, Gradient, Shadow and Stroke Helpers

extension SoftwarePagePainter {
    fileprivate static func isTitle(_ placeholder: PlaceholderDescriptor?) -> Bool {
        placeholder?.isTitle == true
    }

    fileprivate static func rectSubpath(width w: Double, height h: Double) -> ResolvedSubpath {
        ResolvedSubpath(operations: [
            .moveTo(ResolvedPoint(x: 0, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: 0)),
            .lineTo(ResolvedPoint(x: w, y: h)),
            .lineTo(ResolvedPoint(x: 0, y: h)),
            .close
        ])
    }

    func resolveCanvasColor(_ slideColor: OfficeColor) -> CanvasRGBA {
        let rgba = theme.resolveRGBA(slideColor)
        return CanvasRGBA(
            r: UInt8((min(1.0, max(0.0, rgba.red)) * 255.0).rounded()),
            g: UInt8((min(1.0, max(0.0, rgba.green)) * 255.0).rounded()),
            b: UInt8((min(1.0, max(0.0, rgba.blue)) * 255.0).rounded()),
            a: UInt8((min(1.0, max(0.0, rgba.alpha)) * 255.0).rounded())
        )
    }

    fileprivate func resolveShapeSubpaths(
        _ shape: AutoShape,
        width w: Double,
        height h: Double,
        adjustOverrides: [String: Double]
    ) -> [ResolvedSubpath] {
        if let customGeom = shape.customGeometry {
            return customGeom.resolve(width: w, height: h, adjustOverrides: adjustOverrides)
        }
        if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            return preset.resolveSubpaths(width: w, height: h, adjustValues: adjustOverrides)
        }
        return [Self.rectSubpath(width: w, height: h)]
    }

    fileprivate func resolveMaskSubpaths(_ mask: PresetGeometry, width w: Double, height h: Double) -> [ResolvedSubpath] {
        if let preset = DrawingMLPresetShape(rawValue: mask.ooxmlName) {
            return preset.resolveSubpaths(width: w, height: h)
        }
        return [Self.rectSubpath(width: w, height: h)]
    }

    fileprivate func resolveShapeTextRect(
        _ shape: AutoShape,
        in rect: CanvasRect,
        adjustOverrides: [String: Double]
    ) -> CanvasRect {
        var tr: ResolvedRect
        if let customGeom = shape.customGeometry {
            tr = customGeom.resolveTextRect(width: rect.width, height: rect.height, adjustOverrides: adjustOverrides)
        } else if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            tr = preset.resolveTextRect(width: rect.width, height: rect.height, adjustValues: adjustOverrides)
        } else {
            return rect
        }
        if shape.isFlippedHorizontally {
            tr = ResolvedRect(x: rect.width - tr.x - tr.width, y: tr.y, width: tr.width, height: tr.height)
        }
        if shape.isFlippedVertically {
            tr = ResolvedRect(x: tr.x, y: rect.height - tr.y - tr.height, width: tr.width, height: tr.height)
        }
        return CanvasRect(x: rect.x + tr.x, y: rect.y + tr.y, width: tr.width, height: tr.height)
    }

    fileprivate func withTransform(
        around rect: CanvasRect,
        rotationDegrees: Double,
        flipH: Bool = false,
        flipV: Bool = false,
        into canvas: inout SoftwareCanvas,
        _ body: (inout SoftwareCanvas) -> Void
    ) {
        guard rotationDegrees != 0 || flipH || flipV else {
            body(&canvas)
            return
        }
        canvas.saveState()
        canvas.translateBy(x: rect.midX, y: rect.midY)
        if rotationDegrees != 0 { canvas.rotate(byDegrees: rotationDegrees) }
        if flipH || flipV { canvas.scaleBy(x: flipH ? -1.0 : 1.0, y: flipV ? -1.0 : 1.0) }
        canvas.translateBy(x: -rect.midX, y: -rect.midY)
        body(&canvas)
        canvas.restoreState()
    }

    fileprivate func withUnmirroredText(
        around box: CanvasRect,
        mapping: SoftwareFrameMapping,
        into canvas: inout SoftwareCanvas,
        _ body: (inout SoftwareCanvas) -> Void
    ) {
        guard mapping.mirrorX || mapping.mirrorY else {
            body(&canvas)
            return
        }
        canvas.saveState()
        canvas.translateBy(x: box.midX, y: box.midY)
        canvas.scaleBy(x: mapping.mirrorX ? -1.0 : 1.0, y: mapping.mirrorY ? -1.0 : 1.0)
        canvas.translateBy(x: -box.midX, y: -box.midY)
        body(&canvas)
        canvas.restoreState()
    }

    private static func adjustedFill(_ fill: OfficeFillStyle, mode: PathFillMode) -> OfficeFillStyle {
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

    fileprivate func paintSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: CanvasRect,
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        shadow: OfficeShadowStyle?,
        into canvas: inout SoftwareCanvas
    ) {
        guard !subpaths.isEmpty, fill != .none || stroke != nil else { return }
        if let shadow {
            paintShadowPass(subpaths: subpaths, in: rect, shadow: shadow, opacityScale: 1.0, into: &canvas)
        }
        for sp in subpaths where sp.fillMode != .none {
            let spFill = Self.adjustedFill(fill, mode: sp.fillMode)
            if spFill != .none {
                let spPath = Self.buildCanvasPath(from: sp.operations, offsetX: rect.x, offsetY: rect.y)
                fillCanvasPath(spPath, in: rect, fill: spFill, into: &canvas)
            }
        }
        if let stroke {
            strokeSubpaths(subpaths, in: rect, stroke: stroke, into: &canvas)
        }
    }

    fileprivate func paintShadowPass(
        subpaths: [ResolvedSubpath],
        in rect: CanvasRect,
        shadow: OfficeShadowStyle,
        opacityScale: Double,
        into canvas: inout SoftwareCanvas
    ) {
        let rad = shadow.angleDegrees * .pi / 180.0
        let dist = shadow.distance.points
        let (dx, dy) = (dist * cos(rad), dist * sin(rad))
        let baseColor = resolveCanvasColor(shadow.color)
        let alphaFactor = min(max((shadow.opacityPercent / 100.0) * opacityScale, 0.0), 1.0)
        guard baseColor.a > 0, alphaFactor > 0.005 else { return }

        let blur = shadow.blurRadius.points
        let passes: [(spread: Double, alpha: Double)] = blur > 1.5
            ? [(blur * 0.45, alphaFactor * 0.35), (0.0, alphaFactor * 0.65)]
            : [(0.0, alphaFactor)]
        let path = Self.buildCanvasPath(from: subpaths, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: false)
        guard !path.isEmpty else { return }

        for pass in passes {
            let sx = rect.width > 1.0 ? (rect.width + pass.spread * 2.0) / rect.width : 1.0
            let sy = rect.height > 1.0 ? (rect.height + pass.spread * 2.0) / rect.height : 1.0
            canvas.saveState()
            canvas.translateBy(x: rect.midX + dx, y: rect.midY + dy)
            canvas.scaleBy(x: sx, y: sy)
            canvas.translateBy(x: -rect.midX, y: -rect.midY)
            canvas.fillPath(path, color: baseColor.withMultipliedOpacity(pass.alpha), rule: .evenOdd)
            canvas.restoreState()
        }
    }

    private func fillCanvasPath(
        _ path: CanvasPath,
        in rect: CanvasRect,
        fill: OfficeFillStyle,
        into canvas: inout SoftwareCanvas
    ) {
        guard !path.isEmpty else { return }
        switch fill {
        case .none:
            return
        case .solid(let sc):
            canvas.fillPath(path, color: resolveCanvasColor(sc), rule: .evenOdd)
        case .linearGradient(let stops, let angle):
            let cStops = stops.map { CanvasGradientStop(position: $0.position, color: resolveCanvasColor($0.color)) }
            let rad = angle * .pi / 180.0
            let (dx, dy) = (cos(rad), sin(rad))
            let half = 0.5 * (abs(rect.width * dx) + abs(rect.height * dy))
            let start = CanvasPoint(x: rect.midX - dx * half, y: rect.midY - dy * half)
            let end = CanvasPoint(x: rect.midX + dx * half, y: rect.midY + dy * half)
            canvas.fillLinearGradient(path: path, stops: cStops, start: start, end: end, rule: .evenOdd)
        case .radialGradient(let stops, let cxFrac, let cyFrac):
            let cStops = stops.map { CanvasGradientStop(position: $0.position, color: resolveCanvasColor($0.color)) }
            let cx = rect.x + rect.width * min(max(cxFrac, 0.0), 1.0)
            let cy = rect.y + rect.height * min(max(cyFrac, 0.0), 1.0)
            let maxDX = max(abs(cx - rect.minX), abs(rect.maxX - cx))
            let maxDY = max(abs(cy - rect.minY), abs(rect.maxY - cy))
            let radius = max(1.0, hypot(maxDX, maxDY))
            canvas.fillRadialGradient(
                path: path, stops: cStops, center: CanvasPoint(x: cx, y: cy), radius: radius, rule: .evenOdd
            )
        case .picture(let asset, let crop):
            guard rect.width > 0, rect.height > 0 else { return }
            canvas.saveState()
            canvas.clip(to: path, rule: .evenOdd)
            drawAssetInRect(asset, rect: rect, crop: crop, opacity: 1.0, into: &canvas)
            canvas.restoreState()
        }
    }

    private func drawAssetInRect(
        _ asset: ImageAsset,
        rect: CanvasRect,
        crop: ImageCrop,
        opacity: Double,
        into canvas: inout SoftwareCanvas
    ) {
        if MetafileDecoder.isEMF(asset.data) || MetafileDecoder.isWMF(asset.data),
           let cmds = try? MetafileDecoder.decode(asset.data, targetWidthPt: rect.width, targetHeightPt: rect.height) {
            canvas.saveState()
            canvas.translateBy(x: rect.x, y: rect.y)
            canvas.drawMetafile(cmds, opacity: opacity)
            canvas.restoreState()
        } else if let decoded = Self.decodeRasterImage(asset) {
            canvas.drawRGBAImage(
                decoded,
                in: rect,
                cropTop: crop.topPercent / 100.0,
                cropLeft: crop.leadingPercent / 100.0,
                cropBottom: crop.bottomPercent / 100.0,
                cropRight: crop.trailingPercent / 100.0,
                opacity: opacity
            )
        } else {
            paintMissingImagePlaceholder(rect, rotation: 0, into: &canvas)
        }
    }

    fileprivate static func decodeRasterImage(_ asset: ImageAsset) -> JPEGCodec.DecodedRGBAImage? {
        if let direct = try? JPEGCodec.decodeToRGBA(asset.data) {
            return direct
        }
        if let normalized = try? asset.normalizedForEmbedding(),
           let fallback = try? JPEGCodec.decodeToRGBA(normalized.asset.data) {
            return fallback
        }
        return nil
    }

    fileprivate func strokeSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: CanvasRect,
        stroke: OfficeStrokeStyle,
        into canvas: inout SoftwareCanvas
    ) {
        let stroked = subpaths.filter(\.stroke)
        guard !stroked.isEmpty else { return }
        let path = Self.buildCanvasPath(from: stroked, offsetX: rect.x, offsetY: rect.y, includeStrokeOnly: true)
        guard !path.isEmpty else { return }
        let lineWidth = max(stroke.width.points, 0.25)
        let dash = Self.dashMultipliers(stroke.dash).map { $0 * lineWidth }
        let style = CanvasStrokeStyle(width: lineWidth, cap: .butt, join: .round, dash: dash)
        canvas.strokePath(path, color: resolveCanvasColor(stroke.color), style: style)
    }

    fileprivate func strokeConnector(
        preset: String,
        in rect: CanvasRect,
        flipH: Bool,
        flipV: Bool,
        adjustments: [String: Int],
        stroke: OfficeStrokeStyle,
        into canvas: inout SoftwareCanvas
    ) {
        let color = resolveCanvasColor(stroke.color)
        guard color.a > 0 else { return }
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

        let linePath = Self.buildCanvasPath(from: resolved.lineOperations, offsetX: rect.x, offsetY: rect.y)
        if !linePath.isEmpty {
            let dash = Self.dashMultipliers(stroke.dash).map { $0 * lineWidth }
            let style = CanvasStrokeStyle(width: lineWidth, cap: .butt, join: .round, dash: dash)
            canvas.strokePath(linePath, color: color, style: style)
        }

        let arrowStrokeStyle = CanvasStrokeStyle(width: lineWidth, cap: .round, join: .round)
        for arrow in [resolved.headArrow, resolved.tailArrow].compactMap({ $0 }) {
            let arrowPath = Self.buildCanvasPath(from: arrow.operations, offsetX: rect.x, offsetY: rect.y)
            guard !arrowPath.isEmpty else { continue }
            if arrow.isFilled {
                canvas.fillPath(arrowPath, color: color, rule: .nonZero)
            } else {
                canvas.strokePath(arrowPath, color: color, style: arrowStrokeStyle)
            }
        }
    }

    private static func dashMultipliers(_ dash: LineDash) -> [Double] {
        switch dash {
        case .solid: return []
        case .dot: return [1, 3]
        case .dash: return [4, 3]
        case .longDash: return [8, 3]
        case .dashDot: return [4, 3, 1, 3]
        case .longDashDot: return [8, 3, 1, 3]
        case .longDashDotDot: return [8, 3, 1, 3, 1, 3]
        case .systemDot: return [1, 1]
        case .systemDash: return [3, 1]
        }
    }

    fileprivate static func buildCanvasPath(
        from subpaths: [ResolvedSubpath],
        offsetX: Double,
        offsetY: Double,
        includeStrokeOnly: Bool
    ) -> CanvasPath {
        var path = CanvasPath()
        for sp in subpaths {
            if sp.fillMode == .none && !includeStrokeOnly { continue }
            appendOperations(sp.operations, offsetX: offsetX, offsetY: offsetY, into: &path)
        }
        return path
    }

    fileprivate static func buildCanvasPath(
        from operations: [ResolvedPathOp],
        offsetX: Double,
        offsetY: Double
    ) -> CanvasPath {
        var path = CanvasPath()
        appendOperations(operations, offsetX: offsetX, offsetY: offsetY, into: &path)
        return path
    }

    private static func appendOperations(
        _ operations: [ResolvedPathOp],
        offsetX: Double,
        offsetY: Double,
        into path: inout CanvasPath
    ) {
        var hasCurrent = false
        for op in operations {
            switch op {
            case .moveTo(let pt):
                path.move(to: CanvasPoint(x: offsetX + pt.x, y: offsetY + pt.y))
                hasCurrent = true
            case .lineTo(let pt):
                if !hasCurrent {
                    path.move(to: CanvasPoint(x: offsetX, y: offsetY))
                    hasCurrent = true
                }
                path.addLine(to: CanvasPoint(x: offsetX + pt.x, y: offsetY + pt.y))
            case .quadTo(let ctrl, let end):
                if !hasCurrent {
                    path.move(to: CanvasPoint(x: offsetX, y: offsetY))
                    hasCurrent = true
                }
                path.addQuadCurve(
                    to: CanvasPoint(x: offsetX + end.x, y: offsetY + end.y),
                    control: CanvasPoint(x: offsetX + ctrl.x, y: offsetY + ctrl.y)
                )
            case .cubicTo(let c1, let c2, let end):
                if !hasCurrent {
                    path.move(to: CanvasPoint(x: offsetX, y: offsetY))
                    hasCurrent = true
                }
                path.addCubicCurve(
                    to: CanvasPoint(x: offsetX + end.x, y: offsetY + end.y),
                    control1: CanvasPoint(x: offsetX + c1.x, y: offsetY + c1.y),
                    control2: CanvasPoint(x: offsetX + c2.x, y: offsetY + c2.y)
                )
            case .close:
                if hasCurrent { path.closeSubpath() }
            }
        }
    }
}
