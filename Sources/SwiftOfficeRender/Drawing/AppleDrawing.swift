import SwiftOfficeCore
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Maps slide-space frames (EMU) into the context's point space, accumulating group child-coordinate transforms.
struct FrameMapping {
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var mirrorX: Bool = false
    var mirrorY: Bool = false

    func rect(_ frame: OfficeFrame) -> CGRect {
        CGRect(
            x: offsetX + frame.x.points * scaleX,
            y: offsetY + frame.y.points * scaleY,
            width: frame.width.points * scaleX,
            height: frame.height.points * scaleY
        )
    }
}

/// Draws slide elements into a y-down, point-unit CoreGraphics context.
///
/// Tables, charts, and preserved XML are skipped: callers expand tables/charts into primitive elements beforehand.
internal struct AppleDrawing {
    let context: CGContext
    let theme: Theme
    var linkRecorder: ApplePDFLinkRecorder?

    func draw(_ elements: [PageElement]) {
        draw(elements, mapping: FrameMapping())
    }

    private func draw(_ elements: [PageElement], mapping: FrameMapping) {
        for element in elements {
            switch element {
            case .textBox(let box): drawTextBox(box, mapping)
            case .shape(let shape): drawShape(shape, mapping)
            case .picture(let picture): drawPicture(picture, mapping)
            case .connector(let connector): drawConnector(connector, mapping)
            case .group(let group): drawGroup(group, mapping)
            case .table, .chart, .preserved: continue
            }
        }
    }

    // MARK: - Elements

    private func drawTextBox(_ box: TextBox, _ mapping: FrameMapping) {
        let rect = mapping.rect(box.frame)
        withTransform(around: rect, rotation: box.rotation) {
            paint(CGPath(rect: rect, transform: nil), fill: box.fill, stroke: box.stroke, shadow: nil)
            linkRecorder?.record(box.hyperlink, localRect: rect, in: context)
            withUnmirroredText(around: rect, mapping: mapping) {
                text.draw(box.text, in: rect, usesMajorFont: Self.isTitle(box.placeholder))
            }
        }
    }

    private func drawShape(_ shape: AutoShape, _ mapping: FrameMapping) {
        let rect = mapping.rect(shape.frame)
        let rotation = shape.rotation
        let adjOverrides = Dictionary(uniqueKeysWithValues: shape.adjustments.map { ($0.key, Double($0.value)) })
        drawShapeGeometry(shape, in: rect, rotation: rotation, adjustOverrides: adjOverrides)

        guard let body = shape.text else { return }
        let textBoxRect = resolveShapeTextBoxRect(shape, in: rect, adjustOverrides: adjOverrides)
        withTransform(around: rect, rotation: rotation) {
            withUnmirroredText(around: textBoxRect, mapping: mapping) {
                text.draw(body, in: textBoxRect, usesMajorFont: Self.isTitle(shape.placeholder))
            }
        }
    }

    private func drawShapeGeometry(
        _ shape: AutoShape,
        in rect: CGRect,
        rotation: Double,
        adjustOverrides: [String: Double]
    ) {
        if shape.customGeometry == nil && shape.geometry == .line {
            if let stroke = shape.stroke {
                withTransform(around: rect, rotation: rotation) {
                    strokeConnector(
                        "line", in: rect,
                        flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically,
                        adjustments: shape.adjustments, stroke: stroke
                    )
                    linkRecorder?.record(shape.hyperlink, localRect: rect, in: context)
                }
            }
            return
        }
        if let customGeom = shape.customGeometry {
            let subpaths = customGeom.resolve(width: rect.width, height: rect.height, adjustOverrides: adjustOverrides)
            withTransform(around: rect, rotation: rotation, flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically) {
                paintSubpaths(subpaths, in: rect, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow)
                linkRecorder?.record(shape.hyperlink, localRect: rect, in: context)
            }
            return
        }
        if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            let subpaths = preset.resolveSubpaths(width: rect.width, height: rect.height, adjustValues: adjustOverrides)
            withTransform(around: rect, rotation: rotation, flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically) {
                paintSubpaths(subpaths, in: rect, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow)
                linkRecorder?.record(shape.hyperlink, localRect: rect, in: context)
            }
            return
        }
        withTransform(around: rect, rotation: rotation, flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically) {
            paint(CGPath(rect: rect, transform: nil), fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow)
            linkRecorder?.record(shape.hyperlink, localRect: rect, in: context)
        }
    }

    private func resolveShapeTextBoxRect(
        _ shape: AutoShape,
        in rect: CGRect,
        adjustOverrides: [String: Double]
    ) -> CGRect {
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
        return CGRect(x: rect.minX + tr.x, y: rect.minY + tr.y, width: tr.width, height: tr.height)
    }

    private func withUnmirroredText(around box: CGRect, mapping: FrameMapping, _ body: () -> Void) {
        guard mapping.mirrorX || mapping.mirrorY else {
            body()
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: box.midX, y: box.midY)
        context.scaleBy(x: mapping.mirrorX ? -1 : 1, y: mapping.mirrorY ? -1 : 1)
        context.translateBy(x: -box.midX, y: -box.midY)
        body()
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

    private func paintSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: CGRect,
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        shadow: OfficeShadowStyle?
    ) {
        guard !subpaths.isEmpty, fill != .none || stroke != nil else { return }
        let offset = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        context.saveGState()
        defer { context.restoreGState() }
        if let shadow {
            applyShadow(shadow)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        for sp in subpaths where sp.fillMode != .none {
            let spFill = Self.adjustedFill(fill, mode: sp.fillMode)
            if spFill != .none {
                fillPath(sp.cgPath(transform: offset), spFill, boundsOverride: rect)
            }
        }
        if let stroke {
            for sp in subpaths where sp.stroke {
                strokePath(sp.cgPath(transform: offset), stroke)
            }
        }
        if shadow != nil { context.endTransparencyLayer() }
    }

    private func drawConnector(_ connector: Connector, _ mapping: FrameMapping) {
        let rect = mapping.rect(connector.frame)
        withTransform(around: rect, rotation: connector.rotation) {
            strokeConnector(
                connector.geometry.ooxmlName, in: rect,
                flipH: connector.isFlippedHorizontally, flipV: connector.isFlippedVertically,
                adjustments: connector.adjustments, stroke: connector.stroke
            )
        }
    }

    private func drawGroup(_ group: ShapeGroup, _ mapping: FrameMapping) {
        let rect = mapping.rect(group.frame)
        let child = group.childCoordinateFrame ?? group.frame
        var inner = FrameMapping()
        inner.scaleX = child.width.points > 0 ? rect.width / child.width.points : 1
        inner.scaleY = child.height.points > 0 ? rect.height / child.height.points : 1
        inner.offsetX = rect.minX - child.x.points * inner.scaleX
        inner.offsetY = rect.minY - child.y.points * inner.scaleY
        inner.mirrorX = mapping.mirrorX != group.isFlippedHorizontally
        inner.mirrorY = mapping.mirrorY != group.isFlippedVertically
        withTransform(
            around: rect,
            rotation: group.rotation,
            flipH: group.isFlippedHorizontally,
            flipV: group.isFlippedVertically
        ) {
            if group.clipsToFrame { context.clip(to: rect) }
            draw(group.elements, mapping: inner)
        }
    }

    private func drawPicture(_ picture: Picture, _ mapping: FrameMapping) {
        if MetafileDecoder.isEMF(picture.image.data) || MetafileDecoder.isWMF(picture.image.data) {
            drawMetafilePicture(picture, mapping: mapping)
            return
        }

        guard let metadata = try? picture.image.metadata() else {
            drawMissingImage(mapping.rect(picture.frame), rotation: picture.rotation)
            return
        }
        let rotated = (5...8).contains(metadata.exifOrientation)
        let oriented = rotated
            ? (width: metadata.pixelHeight, height: metadata.pixelWidth)
            : (width: metadata.pixelWidth, height: metadata.pixelHeight)
        let placement = ImageAsset.computePlacement(
            imageSize: oriented,
            dpi: (x: metadata.dpiX, y: metadata.dpiY),
            targetFrame: picture.frame,
            placement: picture.placement,
            manualCrop: picture.crop
        )
        let rect = mapping.rect(placement.frame)
        guard rect.width > 0, rect.height > 0 else { return }
        guard let image = decodeImage(
            picture.image.data, crop: placement.crop, displaySize: rect.size, nativeSize: oriented
        ) else {
            drawMissingImage(rect, rotation: picture.rotation)
            return
        }
        drawMaskedCGImage(image, picture: picture, in: rect)
    }

    private func drawMetafilePicture(_ picture: Picture, mapping: FrameMapping) {
        let rect = mapping.rect(picture.frame)
        guard rect.width > 0, rect.height > 0,
              let cmds = try? MetafileDecoder.decode(
                  picture.image.data, targetWidthPt: rect.width, targetHeightPt: rect.height
              ),
              var canvas = try? SoftwareCanvas(
                  width: clampedInt(rect.width * 2, min: 1, max: Int(Int32.max), fallback: 1),
                  height: clampedInt(rect.height * 2, min: 1, max: Int(Int32.max), fallback: 1),
                  background: .clear
              ) else {
            drawMissingImage(rect, rotation: picture.rotation)
            return
        }
        canvas.scaleBy(x: 2.0, y: 2.0)
        canvas.drawMetafile(cmds, opacity: picture.opacityPercent / 100.0)
        guard let png = try? canvas.exportPNG(),
              let cgImg = decodeImage(png, crop: picture.crop, displaySize: rect.size, nativeSize: (canvas.width, canvas.height)) else {
            drawMissingImage(rect, rotation: picture.rotation)
            return
        }
        withTransform(around: rect, rotation: picture.rotation) {
            drawUpright(cgImg, in: rect)
            linkRecorder?.record(picture.hyperlink, localRect: rect, in: context)
        }
    }

    private func drawMaskedCGImage(_ image: CGImage, picture: Picture, in rect: CGRect) {
        withTransform(around: rect, rotation: picture.rotation) {
            let mask: CGPath
            if let preset = DrawingMLPresetShape(rawValue: picture.maskGeometry.ooxmlName) {
                let offset = CGAffineTransform(translationX: rect.minX, y: rect.minY)
                mask = preset.cgPath(width: rect.width, height: rect.height, transform: offset)
            } else {
                mask = CGPath(rect: rect, transform: nil)
            }
            context.saveGState()
            defer { context.restoreGState() }
            context.setAlpha(picture.opacityPercent / 100)
            if let shadow = picture.shadow { applyShadow(shadow) }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.saveGState()
            context.addPath(mask)
            context.clip()
            drawUpright(image, in: rect)
            context.restoreGState()
            if let stroke = picture.stroke { strokePath(mask, stroke) }
            context.endTransparencyLayer()
            linkRecorder?.record(picture.hyperlink, localRect: rect, in: context)
        }
    }
}

// MARK: - Images, Painting and Connectors

extension AppleDrawing {
    fileprivate func decodeImage(
        _ data: Data,
        crop: ImageCrop,
        displaySize: CGSize,
        nativeSize: (width: Int, height: Int)
    ) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), CGImageSourceGetCount(source) > 0 else { return nil }

        let visibleW = max(0.01, 1 - (crop.leadingPercent + crop.trailingPercent) / 100)
        let visibleH = max(0.01, 1 - (crop.topPercent + crop.bottomPercent) / 100)
        let deviceUnit = context.convertToDeviceSpace(CGSize(width: 1, height: 0))
        let scale = max(hypot(deviceUnit.width, deviceUnit.height), 2)
        let neededLongSide = max(displaySize.width / visibleW, displaySize.height / visibleH) * scale
        let nativeLongSide = CGFloat(max(nativeSize.width, nativeSize.height))
        let maxPixel = Int(min(neededLongSide, nativeLongSide, 8_192).rounded(.up))

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 1)
        ]
        guard let full = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard !crop.isZero else { return full }

        let (w, h) = (CGFloat(full.width), CGFloat(full.height))
        let cropRect = CGRect(
            x: w * crop.leadingPercent / 100,
            y: h * crop.topPercent / 100,
            width: w * visibleW,
            height: h * visibleH
        ).integral
        guard cropRect.width >= 1, cropRect.height >= 1 else { return nil }
        return full.cropping(to: cropRect) ?? full
    }

    fileprivate func drawUpright(_ image: CGImage, in rect: CGRect) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
    }

    fileprivate func drawMissingImage(_ rect: CGRect, rotation: Double) {
        guard rect.width > 0, rect.height > 0 else { return }
        withTransform(around: rect, rotation: rotation) {
            context.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1))
            context.fill(rect)
            context.setStrokeColor(CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1))
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [])
            context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    fileprivate var text: AppleText {
        AppleText(context: context, theme: theme, linkRecorder: linkRecorder)
    }

    fileprivate static func isTitle(_ placeholder: PlaceholderDescriptor?) -> Bool {
        placeholder?.isTitle == true
    }

    fileprivate func color(_ color: OfficeColor) -> CGColor {
        let c = theme.resolveRGBA(color)
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }

    fileprivate func withTransform(
        around rect: CGRect,
        rotation: Double,
        flipH: Bool = false,
        flipV: Bool = false,
        _ body: () -> Void
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        if rotation != 0 || flipH || flipV {
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: rotation * .pi / 180)
            context.scaleBy(x: flipH ? -1 : 1, y: flipV ? -1 : 1)
            context.translateBy(x: -rect.midX, y: -rect.midY)
        }
        body()
    }

    fileprivate func paint(_ path: CGPath, fill: OfficeFillStyle, stroke: OfficeStrokeStyle?, shadow: OfficeShadowStyle?) {
        guard fill != .none || stroke != nil else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if let shadow {
            applyShadow(shadow)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        fillPath(path, fill)
        if let stroke { strokePath(path, stroke) }
        if shadow != nil { context.endTransparencyLayer() }
    }

    fileprivate func fillPath(_ path: CGPath, _ fill: OfficeFillStyle, boundsOverride: CGRect? = nil) {
        switch fill {
        case .none:
            return
        case .solid(let c):
            context.addPath(path)
            context.setFillColor(color(c))
            context.fillPath(using: .evenOdd)
        case .linearGradient(let stops, let angle):
            drawLinearGradientFill(path: path, stops: stops, angle: angle, boundsOverride: boundsOverride)
        case .radialGradient(let stops, let centerX, let centerY):
            drawRadialGradientFill(path: path, stops: stops, centerX: centerX, centerY: centerY, boundsOverride: boundsOverride)
        case .picture(let asset, let crop):
            drawPictureFill(path: path, asset: asset, crop: crop, boundsOverride: boundsOverride)
        }
    }

    private func drawLinearGradientFill(path: CGPath, stops: [GradientStop], angle: Double, boundsOverride: CGRect?) {
        guard let gradient = makeGradient(stops) else { return }
        let box = boundsOverride ?? path.boundingBoxOfPath
        let radians = angle * .pi / 180
        let (dx, dy) = (cos(radians), sin(radians))
        let half = (abs(box.width * dx) + abs(box.height * dy)) / 2
        let start = CGPoint(x: box.midX - dx * half, y: box.midY - dy * half)
        let end = CGPoint(x: box.midX + dx * half, y: box.midY + dy * half)
        context.saveGState()
        context.addPath(path)
        context.clip(using: .evenOdd)
        context.drawLinearGradient(
            gradient, start: start, end: end,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()
    }

    private func drawRadialGradientFill(
        path: CGPath, stops: [GradientStop], centerX: Double, centerY: Double, boundsOverride: CGRect?
    ) {
        guard let gradient = makeGradient(stops) else { return }
        let box = boundsOverride ?? path.boundingBoxOfPath
        let cx = box.minX + box.width * min(max(centerX, 0), 1)
        let cy = box.minY + box.height * min(max(centerY, 0), 1)
        let center = CGPoint(x: cx, y: cy)
        let radius = max(1, hypot(max(abs(cx - box.minX), abs(box.maxX - cx)), max(abs(cy - box.minY), abs(box.maxY - cy))))
        context.saveGState()
        context.addPath(path)
        context.clip(using: .evenOdd)
        context.drawRadialGradient(
            gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()
    }

    private func drawPictureFill(path: CGPath, asset: ImageAsset, crop: ImageCrop, boundsOverride: CGRect?) {
        let box = boundsOverride ?? path.boundingBoxOfPath
        guard box.width > 0, box.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(path)
        context.clip(using: .evenOdd)
        guard let meta = try? asset.metadata() else { return drawMissingImage(box, rotation: 0) }
        let rotated = (5...8).contains(meta.exifOrientation)
        let native = rotated
            ? (width: meta.pixelHeight, height: meta.pixelWidth)
            : (width: meta.pixelWidth, height: meta.pixelHeight)
        guard let cgImg = decodeImage(asset.data, crop: crop, displaySize: box.size, nativeSize: native) else {
            return drawMissingImage(box, rotation: 0)
        }
        drawUpright(cgImg, in: box)
    }

    private func makeGradient(_ stops: [GradientStop]) -> CGGradient? {
        var sorted = stops.sorted { $0.position < $1.position }
        guard let first = sorted.first else { return nil }
        if sorted.count == 1 { sorted.append(GradientStop(position: 1, color: first.color)) }
        return CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: sorted.map { color($0.color) } as CFArray,
            locations: sorted.map { CGFloat($0.position) }
        )
    }

    fileprivate func applyStroke(_ stroke: OfficeStrokeStyle) -> CGFloat {
        let width = max(stroke.width.points, 0.25)
        context.setLineWidth(width)
        context.setStrokeColor(color(stroke.color))
        context.setLineJoin(.round)
        context.setLineCap(.butt)
        context.setLineDash(phase: 0, lengths: Self.dashPattern(stroke.dash).map { $0 * width })
        return width
    }

    fileprivate func strokePath(_ path: CGPath, _ stroke: OfficeStrokeStyle) {
        _ = applyStroke(stroke)
        context.addPath(path)
        context.strokePath()
    }

    package static func dashPattern(_ dash: LineDash) -> [CGFloat] {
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

    fileprivate func applyShadow(_ shadow: OfficeShadowStyle) {
        let radians = shadow.angleDegrees * .pi / 180
        let distance = shadow.distance.points
        let offset = context.convertToDeviceSpace(
            CGSize(width: distance * cos(radians), height: distance * sin(radians))
        )
        let blurVector = context.convertToDeviceSpace(CGSize(width: shadow.blurRadius.points, height: 0))
        let c = theme.resolveRGBA(shadow.color)
        context.setShadow(
            offset: offset,
            blur: hypot(blurVector.width, blurVector.height),
            color: CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha * shadow.opacityPercent / 100)
        )
    }

    fileprivate func strokeConnector(
        _ kind: String,
        in rect: CGRect,
        flipH: Bool,
        flipV: Bool,
        adjustments: [String: Int],
        stroke: OfficeStrokeStyle
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        let width = applyStroke(stroke)
        let resolved = DrawingMLConnectorGeometry.resolve(
            preset: kind, width: rect.width, height: rect.height,
            flipH: flipH, flipV: flipV, adjustments: adjustments,
            strokeWidth: width, headArrow: stroke.headArrow, tailArrow: stroke.tailArrow
        )
        let offset = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        context.addPath(resolved.lineOperations.cgPath(transform: offset))
        context.strokePath()

        context.setLineDash(phase: 0, lengths: [])
        context.setFillColor(color(stroke.color))
        for arrow in [resolved.headArrow, resolved.tailArrow].compactMap({ $0 }) {
            let arrowPath = arrow.operations.cgPath(transform: offset)
            context.addPath(arrowPath)
            if arrow.isFilled {
                context.fillPath()
            } else {
                context.strokePath()
            }
        }
    }
}
#endif
