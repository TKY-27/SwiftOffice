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

    func rect(_ frame: SlideFrame) -> CGRect {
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

    func draw(_ elements: [SlideElement]) {
        draw(elements, mapping: FrameMapping())
    }

    private func draw(_ elements: [SlideElement], mapping: FrameMapping) {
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
        withTransform(around: rect, rotation: box.rotation.degrees) {
            paint(CGPath(rect: rect, transform: nil), fill: box.fill, stroke: box.stroke, shadow: nil)
            text.draw(box.text, in: rect, usesMajorFont: Self.isTitle(box.placeholder))
        }
    }

    private func drawShape(_ shape: AutoShape, _ mapping: FrameMapping) {
        let rect = mapping.rect(shape.frame)
        let rotation = shape.rotation.degrees
        let adjOverrides = Dictionary(uniqueKeysWithValues: shape.adjustments.map { ($0.key, Double($0.value)) })
        if shape.customGeometry == nil && shape.geometry == .line {
            if let stroke = shape.stroke {
                withTransform(around: rect, rotation: rotation) {
                    strokeConnector(
                        "line", in: rect,
                        flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically,
                        stroke: stroke
                    )
                }
            }
        } else if let customGeom = shape.customGeometry {
            let subpaths = customGeom.resolve(width: rect.width, height: rect.height, adjustOverrides: adjOverrides)
            withTransform(
                around: rect, rotation: rotation,
                flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically
            ) {
                paintSubpaths(subpaths, in: rect, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow)
            }
        } else if shape.geometry.ooxmlName != "pie" && shape.geometry.ooxmlName != "blockArc",
                  let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            let subpaths = preset.resolveSubpaths(width: rect.width, height: rect.height, adjustValues: adjOverrides)
            withTransform(
                around: rect, rotation: rotation,
                flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically
            ) {
                paintSubpaths(subpaths, in: rect, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow)
            }
        } else {
            withTransform(
                around: rect, rotation: rotation,
                flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically
            ) {
                let path = PresetPath.make(shape.geometry, in: rect, adjustments: shape.adjustments)
                paint(path, fill: shape.fill, stroke: shape.stroke, shadow: shape.shadow)
            }
        }
        guard let body = shape.text else { return }
        let textBoxRect: CGRect
        if let customGeom = shape.customGeometry {
            let tr = customGeom.resolveTextRect(width: rect.width, height: rect.height, adjustOverrides: adjOverrides)
            textBoxRect = CGRect(x: rect.minX + tr.x, y: rect.minY + tr.y, width: tr.width, height: tr.height)
        } else if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            let tr = preset.resolveTextRect(width: rect.width, height: rect.height, adjustValues: adjOverrides)
            textBoxRect = CGRect(x: rect.minX + tr.x, y: rect.minY + tr.y, width: tr.width, height: tr.height)
        } else {
            textBoxRect = PresetPath.textRect(shape.geometry, in: rect)
        }
        // PowerPoint never mirrors text; a vertical flip turns it upside down instead.
        withTransform(around: rect, rotation: rotation + (shape.isFlippedVertically ? 180 : 0)) {
            text.draw(body, in: textBoxRect, usesMajorFont: Self.isTitle(shape.placeholder))
        }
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

    private func paintSubpaths(
        _ subpaths: [ResolvedSubpath],
        in rect: CGRect,
        fill: FillStyle,
        stroke: StrokeStyle?,
        shadow: ShadowStyle?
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
        strokeConnector(
            connector.presetGeometry, in: mapping.rect(connector.frame),
            flipH: connector.isFlippedHorizontally, flipV: connector.isFlippedVertically,
            stroke: connector.stroke
        )
    }

    private func drawGroup(_ group: ShapeGroup, _ mapping: FrameMapping) {
        let rect = mapping.rect(group.frame)
        let child = group.childCoordinateFrame ?? group.frame
        var inner = FrameMapping()
        inner.scaleX = child.width.points > 0 ? rect.width / child.width.points : 1
        inner.scaleY = child.height.points > 0 ? rect.height / child.height.points : 1
        inner.offsetX = rect.minX - child.x.points * inner.scaleX
        inner.offsetY = rect.minY - child.y.points * inner.scaleY
        withTransform(around: rect, rotation: group.rotation.degrees) {
            draw(group.elements, mapping: inner)
        }
    }

    private func drawPicture(_ picture: Picture, _ mapping: FrameMapping) {
        // inspectMetadata enforces the package's pixel/byte security limits before ImageIO decodes anything.
        guard let metadata = try? picture.image.inspectMetadata() else {
            drawMissingImage(mapping.rect(picture.frame), rotation: picture.rotation.degrees)
            return
        }
        let rotated = (5...8).contains(metadata.exifOrientation)
        let oriented = rotated
            ? (width: metadata.pixelHeight, height: metadata.pixelWidth)
            : (width: metadata.pixelWidth, height: metadata.pixelHeight)
        // Same placement math as PackageWriter so the rendering matches the saved .pptx.
        let placement = ImageAsset.computePlacement(
            imageSize: oriented,
            dpi: (x: metadata.dpiX, y: metadata.dpiY),
            targetFrame: picture.frame,
            placement: picture.placement,
            manualCrop: picture.crop
        )
        let rect = mapping.rect(placement.frame)
        guard rect.width > 0, rect.height > 0 else { return }
        guard let image = decodeImage(picture.image.data, crop: placement.crop, displaySize: rect.size, nativeSize: oriented) else {
            drawMissingImage(rect, rotation: picture.rotation.degrees)
            return
        }

        withTransform(around: rect, rotation: picture.rotation.degrees) {
            let mask: CGPath = {
                if let preset = DrawingMLPresetShape(rawValue: picture.maskGeometry.ooxmlName) {
                    let offset = CGAffineTransform(translationX: rect.minX, y: rect.minY)
                    return preset.cgPath(width: rect.width, height: rect.height, transform: offset)
                }
                return PresetPath.make(picture.maskGeometry, in: rect, adjustments: [:])
            }()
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
        }
    }

    // MARK: - Images

    private func decodeImage(
        _ data: Data,
        crop: ImageCrop,
        displaySize: CGSize,
        nativeSize: (width: Int, height: Int)
    ) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }

        let visibleW = max(0.01, 1 - (crop.leadingPercent + crop.trailingPercent) / 100)
        let visibleH = max(0.01, 1 - (crop.topPercent + crop.bottomPercent) / 100)
        let deviceUnit = context.convertToDeviceSpace(CGSize(width: 1, height: 0))
        // PDF contexts report 1 device unit per point; keep at least 2x so embedded bitmaps stay crisp.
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

        let w = CGFloat(full.width)
        let h = CGFloat(full.height)
        let cropRect = CGRect(
            x: w * crop.leadingPercent / 100,
            y: h * crop.topPercent / 100,
            width: w * visibleW,
            height: h * visibleH
        ).integral
        guard cropRect.width >= 1, cropRect.height >= 1 else { return nil }
        return full.cropping(to: cropRect) ?? full
    }

    /// CGContext.draw assumes a y-up space; flip locally so the image is not upside down in the y-down context.
    private func drawUpright(_ image: CGImage, in rect: CGRect) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()
    }

    private func drawMissingImage(_ rect: CGRect, rotation: Double) {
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

    // MARK: - Painting

    private var text: AppleText { AppleText(context: context, theme: theme) }

    private static func isTitle(_ placeholder: PlaceholderDescriptor?) -> Bool {
        placeholder?.type == "title" || placeholder?.type == "ctrTitle"
    }

    private func color(_ color: SlideColor) -> CGColor {
        let c = theme.resolveRGBA(color)
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }

    private func withTransform(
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

    private func paint(_ path: CGPath, fill: FillStyle, stroke: StrokeStyle?, shadow: ShadowStyle?) {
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

    private func fillPath(_ path: CGPath, _ fill: FillStyle, boundsOverride: CGRect? = nil) {
        switch fill {
        case .none:
            return
        case .solid(let c):
            context.addPath(path)
            context.setFillColor(color(c))
            context.fillPath(using: .evenOdd)
        case .linearGradient(let stops, let angle):
            guard let gradient = makeGradient(stops) else { return }
            let box = boundsOverride ?? path.boundingBoxOfPath
            // OOXML `lin ang` runs clockwise from +x, which is the natural direction in a y-down space.
            let radians = angle * .pi / 180
            let dx = cos(radians)
            let dy = sin(radians)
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
        case .radialGradient(let stops, let centerX, let centerY):
            guard let gradient = makeGradient(stops) else { return }
            let box = boundsOverride ?? path.boundingBoxOfPath
            let cx = box.minX + box.width * min(max(centerX, 0), 1)
            let cy = box.minY + box.height * min(max(centerY, 0), 1)
            let center = CGPoint(x: cx, y: cy)
            let maxDX = max(abs(cx - box.minX), abs(box.maxX - cx))
            let maxDY = max(abs(cy - box.minY), abs(box.maxY - cy))
            let radius = max(1, hypot(maxDX, maxDY))
            context.saveGState()
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: radius,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            context.restoreGState()
        case .picture(let asset, let crop):
            let box = boundsOverride ?? path.boundingBoxOfPath
            guard box.width > 0, box.height > 0,
                  let meta = try? asset.inspectMetadata() else { return }
            let rotated = (5...8).contains(meta.exifOrientation)
            let native = rotated
                ? (width: meta.pixelHeight, height: meta.pixelWidth)
                : (width: meta.pixelWidth, height: meta.pixelHeight)
            guard let cgImg = decodeImage(asset.data, crop: crop, displaySize: box.size, nativeSize: native) else {
                return
            }
            context.saveGState()
            context.addPath(path)
            context.clip(using: .evenOdd)
            drawUpright(cgImg, in: box)
            context.restoreGState()
        }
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

    private func applyStroke(_ stroke: StrokeStyle) -> CGFloat {
        // Width 0 is DrawingML's "thinnest visible line".
        let width = max(stroke.width.points, 0.25)
        context.setLineWidth(width)
        context.setStrokeColor(color(stroke.color))
        context.setLineJoin(.round)
        context.setLineCap(.butt)
        context.setLineDash(phase: 0, lengths: Self.dashPattern(stroke.dash).map { $0 * width })
        return width
    }

    private func strokePath(_ path: CGPath, _ stroke: StrokeStyle) {
        _ = applyStroke(stroke)
        context.addPath(path)
        context.strokePath()
    }

    private static func dashPattern(_ dash: LineDash) -> [CGFloat] {
        switch dash {
        case .solid: return []
        case .dot: return [1, 3]
        case .dash: return [4, 3]
        case .lgDash: return [8, 3]
        case .dashDot: return [4, 3, 1, 3]
        case .lgDashDot: return [8, 3, 1, 3]
        case .lgDashDotDot: return [8, 3, 1, 3, 1, 3]
        case .sysDot: return [1, 1]
        case .sysDash: return [3, 1]
        }
    }

    private func applyShadow(_ shadow: ShadowStyle) {
        let radians = shadow.angleDegrees * .pi / 180
        let distance = shadow.distance.points
        // Shadow offset and blur are specified in device space; convert so flips and scale are honored.
        let offset = context.convertToDeviceSpace(CGSize(width: distance * cos(radians), height: distance * sin(radians)))
        let blurVector = context.convertToDeviceSpace(CGSize(width: shadow.blurRadius.points, height: 0))
        let c = theme.resolveRGBA(shadow.color)
        context.setShadow(
            offset: offset,
            blur: hypot(blurVector.width, blurVector.height),
            color: CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha * shadow.opacityPercent / 100)
        )
    }

    // MARK: - Connectors and arrowheads

    private func strokeConnector(_ kind: String, in rect: CGRect, flipH: Bool, flipV: Bool, stroke: StrokeStyle) {
        func point(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.minX + (flipH ? 1 - fx : fx) * rect.width,
                y: rect.minY + (flipV ? 1 - fy : fy) * rect.height
            )
        }
        let isCurved = kind.hasPrefix("curvedConnector")
        var points: [CGPoint]
        if kind == "bentConnector2" {
            points = [point(0, 0), point(1, 0), point(1, 1)]
        } else if kind.hasPrefix("bentConnector") || isCurved {
            // shortcut: bentConnector4/5 and adjusted elbows use the default midpoint elbow; add adj handling if needed.
            points = [point(0, 0), point(0.5, 0), point(0.5, 1), point(1, 1)]
        } else {
            points = [point(0, 0), point(1, 1)]
        }

        context.saveGState()
        defer { context.restoreGState() }
        let width = applyStroke(stroke)
        let headDir = Self.direction(from: points[1], to: points[0]) ?? Self.direction(from: points[points.count - 1], to: points[0])
        let tailDir = Self.direction(from: points[points.count - 2], to: points[points.count - 1])
            ?? Self.direction(from: points[0], to: points[points.count - 1])
        let headTip = points[0]
        let tailTip = points[points.count - 1]
        if let headDir { points[0] = Self.offset(headTip, by: headDir, -arrowInset(stroke.headArrow, width)) }
        if let tailDir { points[points.count - 1] = Self.offset(tailTip, by: tailDir, -arrowInset(stroke.tailArrow, width)) }

        let path = CGMutablePath()
        path.move(to: points[0])
        if isCurved {
            path.addCurve(to: points[3], control1: points[1], control2: points[2])
        } else {
            for p in points.dropFirst() { path.addLine(to: p) }
        }
        context.addPath(path)
        context.strokePath()

        context.setLineDash(phase: 0, lengths: [])
        context.setFillColor(color(stroke.color))
        if let headDir { drawArrowhead(stroke.headArrow, tip: headTip, direction: headDir, lineWidth: width) }
        if let tailDir { drawArrowhead(stroke.tailArrow, tip: tailTip, direction: tailDir, lineWidth: width) }
    }

    private static func direction(from a: CGPoint, to b: CGPoint) -> CGPoint? {
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len > 1e-6 else { return nil }
        return CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
    }

    private static func offset(_ p: CGPoint, by dir: CGPoint, _ amount: CGFloat) -> CGPoint {
        CGPoint(x: p.x + dir.x * amount, y: p.y + dir.y * amount)
    }

    /// DrawingML "medium" arrowheads are about three line widths long and wide.
    private static func arrowSize(_ lineWidth: CGFloat) -> CGFloat { max(lineWidth * 3, 7) }

    private func arrowInset(_ head: ArrowHead, _ lineWidth: CGFloat) -> CGFloat {
        switch head {
        case .triangle: return Self.arrowSize(lineWidth) * 0.9
        case .stealth: return Self.arrowSize(lineWidth) * 0.55
        case .none, .diamond, .oval, .arrow: return 0
        }
    }

    private func drawArrowhead(_ head: ArrowHead, tip: CGPoint, direction d: CGPoint, lineWidth: CGFloat) {
        let size = Self.arrowSize(lineWidth)
        let perp = CGPoint(x: -d.y, y: d.x)
        func at(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: tip.x + d.x * along + perp.x * across, y: tip.y + d.y * along + perp.y * across)
        }
        let path = CGMutablePath()
        switch head {
        case .none:
            return
        case .triangle:
            path.addLines(between: [tip, at(-size, size / 2), at(-size, -size / 2)])
        case .stealth:
            path.addLines(between: [tip, at(-size, size / 2), at(-size * 0.6, 0), at(-size, -size / 2)])
        case .diamond:
            path.addLines(between: [at(size / 2, 0), at(0, size / 2), at(-size / 2, 0), at(0, -size / 2)])
        case .oval:
            path.addEllipse(in: CGRect(x: tip.x - size / 2, y: tip.y - size / 2, width: size, height: size))
        case .arrow:
            path.addLines(between: [at(-size, size / 2), tip, at(-size, -size / 2)])
            context.addPath(path)
            context.strokePath()
            return
        }
        path.closeSubpath()
        context.addPath(path)
        context.fillPath()
    }
}

// MARK: - Preset geometry

/// Approximations of the DrawingML preset shapes the model exposes; unknown presets fall back to a rectangle.
enum PresetPath {
    static func make(_ geometry: PresetGeometry, in r: CGRect, adjustments: [String: Int]) -> CGPath {
        let w = r.width
        let h = r.height
        let ss = min(w, h)
        func adj(_ key: String, _ fallback: Int) -> CGFloat {
            CGFloat(adjustments[key] ?? (key == "adj1" ? adjustments["adj"] : nil) ?? fallback) / 100_000
        }
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x, y: r.minY + y) }
        func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points.map { pt($0.0, $0.1) })
            path.closeSubpath()
            return path
        }

        switch geometry.ooxmlName {
        case "pie", "blockArc":
            let sector = CircularSector(geometry, adjustments: adjustments)
            let path = CGMutablePath()
            path.addArc(center: .zero, radius: 1, startAngle: sector.start, endAngle: sector.end, clockwise: false)
            if sector.inner > 0 {
                path.addArc(center: .zero, radius: sector.inner, startAngle: sector.end, endAngle: sector.start, clockwise: true)
            } else {
                path.addLine(to: .zero)
            }
            path.closeSubpath()
            var transform = CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: w / 2, y: h / 2)
            return path.copy(using: &transform) ?? path
        case "roundRect":
            let radius = min(ss * adj("adj", 16_667), ss / 2)
            return CGPath(roundedRect: r, cornerWidth: max(radius, 0), cornerHeight: max(radius, 0), transform: nil)
        case "snip1Rect":
            let d = ss * adj("adj", 16_667)
            return polygon([(0, 0), (w - d, 0), (w, d), (w, h), (0, h)])
        case "ellipse":
            return CGPath(ellipseIn: r, transform: nil)
        case "triangle":
            return polygon([(w * adj("adj", 50_000), 0), (w, h), (0, h)])
        case "rtTriangle":
            return polygon([(0, 0), (w, h), (0, h)])
        case "diamond":
            return polygon([(w / 2, 0), (w, h / 2), (w / 2, h), (0, h / 2)])
        case "parallelogram":
            let o = ss * adj("adj", 25_000)
            return polygon([(o, 0), (w, 0), (w - o, h), (0, h)])
        case "trapezoid":
            let o = ss * adj("adj", 25_000)
            return polygon([(0, h), (o, 0), (w - o, 0), (w, h)])
        case "pentagon":
            return polygon([(w / 2, 0), (w, h * 0.382), (w * 0.809, h), (w * 0.191, h), (0, h * 0.382)])
        case "hexagon":
            let o = ss * adj("adj", 25_000)
            return polygon([(o, 0), (w - o, 0), (w, h / 2), (w - o, h), (o, h), (0, h / 2)])
        case "octagon":
            let o = ss * adj("adj", 29_289)
            return polygon([(o, 0), (w - o, 0), (w, o), (w, h - o), (w - o, h), (o, h), (0, h - o), (0, o)])
        case "star5":
            let inner = adj("adj", 19_098) * 2
            let points = (0..<10).map { i -> (CGFloat, CGFloat) in
                let angle = -CGFloat.pi / 2 + CGFloat(i) * .pi / 5
                let k: CGFloat = i.isMultiple(of: 2) ? 1 : inner
                return (w / 2 + cos(angle) * w / 2 * k, h / 2 + sin(angle) * h / 2 * k)
            }
            return polygon(points)
        case "rightArrow", "leftArrow", "upArrow", "downArrow":
            return arrow(geometry.ooxmlName, in: r, shaft: adj("adj1", 50_000), head: adj("adj2", 50_000))
        case "chevron":
            let o = ss * adj("adj", 50_000)
            return polygon([(0, 0), (w - o, 0), (w, h / 2), (w - o, h), (0, h), (o, h / 2)])
        case "homePlate":
            let o = ss * adj("adj", 50_000)
            return polygon([(0, 0), (w - o, 0), (w, h / 2), (w - o, h), (0, h)])
        case "wedgeRoundRectCallout", "wedgeRectCallout":
            let radius = geometry.ooxmlName == "wedgeRectCallout" ? 0 : ss * 0.16667
            let tip = CGPoint(x: w / 2 + w * adj("adj1", -20_833), y: h / 2 + h * adj("adj2", 62_500))
            return callout(in: r, radius: radius, tip: tip)
        case "cloud":
            return cloud(in: r)
        case "heart":
            let path = CGMutablePath()
            path.move(to: pt(w / 2, h / 4))
            path.addCurve(to: pt(0, h / 4), control1: pt(w / 2, -h / 12), control2: pt(0, -h / 12))
            path.addCurve(to: pt(w / 2, h), control1: pt(0, h * 0.55), control2: pt(w / 2, h * 0.75))
            path.addCurve(to: pt(w, h / 4), control1: pt(w / 2, h * 0.75), control2: pt(w, h * 0.55))
            path.addCurve(to: pt(w / 2, h / 4), control1: pt(w, -h / 12), control2: pt(w / 2, -h / 12))
            path.closeSubpath()
            return path
        case "lightningBolt":
            let raw: [(CGFloat, CGFloat)] = [
                (8_458, 0), (12_158, 6_971), (10_533, 7_516), (16_733, 13_183), (14_876, 13_740),
                (21_600, 21_600), (10_667, 14_858), (12_477, 14_313), (5_209, 8_436), (7_175, 7_806), (0, 3_226)
            ]
            return polygon(raw.map { ($0.0 / 21_600 * w, $0.1 / 21_600 * h) })
        case "donut":
            let d = ss * adj("adj", 25_000)
            let path = CGMutablePath()
            path.addEllipse(in: r)
            path.addEllipse(in: r.insetBy(dx: min(d, w / 2), dy: min(d, h / 2)))
            return path
        case "mathPlus":
            let t = ss * adj("adj", 23_520) / 2
            let dx = w * 0.73490 / 2
            let dy = h * 0.73490 / 2
            let cx = w / 2
            let cy = h / 2
            return polygon([
                (cx - t, cy - dy), (cx + t, cy - dy), (cx + t, cy - t), (cx + dx, cy - t),
                (cx + dx, cy + t), (cx + t, cy + t), (cx + t, cy + dy), (cx - t, cy + dy),
                (cx - t, cy + t), (cx - dx, cy + t), (cx - dx, cy - t), (cx - t, cy - t)
            ])
        case "line":
            let path = CGMutablePath()
            path.move(to: pt(0, 0))
            path.addLine(to: pt(w, h))
            return path
        default:
            return CGPath(rect: r, transform: nil)
        }
    }

    /// Text area inside a preset; DrawingML insets ellipses to their inscribed rectangle.
    static func textRect(_ geometry: PresetGeometry, in r: CGRect) -> CGRect {
        guard geometry.ooxmlName == "ellipse" else { return r }
        let k = (1 - 1 / 2.squareRoot()) / 2
        return r.insetBy(dx: r.width * k, dy: r.height * k)
    }

    private static func arrow(_ name: String, in r: CGRect, shaft: CGFloat, head: CGFloat) -> CGPath {
        let vertical = name == "upArrow" || name == "downArrow"
        let length = vertical ? r.height : r.width
        let across = vertical ? r.width : r.height
        let thickness = across * min(max(shaft, 0), 1)
        let headLength = min(min(r.width, r.height) * head, length)
        // Right-pointing arrow in (along, across) space, then mapped onto the requested axis/direction.
        let local: [(CGFloat, CGFloat)] = [
            (0, (across - thickness) / 2), (length - headLength, (across - thickness) / 2), (length - headLength, 0),
            (length, across / 2), (length - headLength, across), (length - headLength, (across + thickness) / 2),
            (0, (across + thickness) / 2)
        ]
        let points = local.map { along, side -> CGPoint in
            switch name {
            case "leftArrow": return CGPoint(x: r.maxX - along, y: r.minY + side)
            case "downArrow": return CGPoint(x: r.minX + side, y: r.minY + along)
            case "upArrow": return CGPoint(x: r.minX + side, y: r.maxY - along)
            default: return CGPoint(x: r.minX + along, y: r.minY + side)
            }
        }
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    private static func callout(in r: CGRect, radius: CGFloat, tip localTip: CGPoint) -> CGPath {
        let w = r.width
        let h = r.height
        let tip = CGPoint(x: r.minX + localTip.x, y: r.minY + localTip.y)
        let inside = localTip.x >= 0 && localTip.x <= w && localTip.y >= 0 && localTip.y <= h
        // Pick the edge the tip points away from; the wedge base sits on the third of that edge nearest the tip.
        let dx = (localTip.x - w / 2) / max(w, 1)
        let dy = (localTip.y - h / 2) / max(h, 1)
        enum Edge { case top, right, bottom, left }
        let edge: Edge = abs(dy) >= abs(dx) ? (dy > 0 ? .bottom : .top) : (dx > 0 ? .right : .left)
        func base(_ length: CGFloat, nearStart: Bool) -> (CGFloat, CGFloat) {
            nearStart ? (length * 2 / 12, length * 5 / 12) : (length * 7 / 12, length * 10 / 12)
        }

        let path = CGMutablePath()
        let rr = min(radius, min(w, h) / 2)
        path.move(to: CGPoint(x: r.minX + rr, y: r.minY))
        if !inside && edge == .top {
            let (a, b) = base(w, nearStart: localTip.x < w / 2)
            path.addLine(to: CGPoint(x: r.minX + a, y: r.minY))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: r.minX + b, y: r.minY))
        }
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: rr)
        if !inside && edge == .right {
            let (a, b) = base(h, nearStart: localTip.y < h / 2)
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY + a))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY + b))
        }
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: rr)
        if !inside && edge == .bottom {
            let (a, b) = base(w, nearStart: localTip.x < w / 2)
            path.addLine(to: CGPoint(x: r.minX + b, y: r.maxY))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: r.minX + a, y: r.maxY))
        }
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: rr)
        if !inside && edge == .left {
            let (a, b) = base(h, nearStart: localTip.y < h / 2)
            path.addLine(to: CGPoint(x: r.minX, y: r.minY + b))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: r.minX, y: r.minY + a))
        }
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: rr)
        path.closeSubpath()
        return path
    }

    private static func cloud(in r: CGRect) -> CGPath {
        // shortcut: scalloped ellipse outline, not the exact 11-arc DrawingML cloud.
        let bumps = 10
        let center = CGPoint(x: r.midX, y: r.midY)
        let rx = r.width * 0.4
        let ry = r.height * 0.38
        let points = (0..<bumps).map { i -> CGPoint in
            let angle = CGFloat(i) / CGFloat(bumps) * 2 * .pi
            return CGPoint(x: center.x + cos(angle) * rx, y: center.y + sin(angle) * ry)
        }
        let path = CGMutablePath()
        path.move(to: points[0])
        for i in 0..<bumps {
            let a = points[i]
            let b = points[(i + 1) % bumps]
            let mid = (CGFloat(i) + 0.5) / CGFloat(bumps) * 2 * .pi
            // Control chosen so each bump peaks on the frame edge: peak = (a + b) / 4 + control / 2.
            let peak = CGPoint(x: center.x + cos(mid) * r.width / 2, y: center.y + sin(mid) * r.height / 2)
            path.addQuadCurve(to: b, control: CGPoint(x: 2 * peak.x - (a.x + b.x) / 2, y: 2 * peak.y - (a.y + b.y) / 2))
        }
        path.closeSubpath()
        return path
    }
}
#endif
