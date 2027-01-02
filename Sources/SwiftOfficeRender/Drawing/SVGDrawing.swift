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

/// Maps slide-space frames (EMU) into SVG point space so group child-coordinate scaling
/// maps element rectangles directly without anisotropically distorting stroke widths or font sizes.
private struct SVGFrameMapping {
    var offsetX: Double = 0
    var offsetY: Double = 0
    var scaleX: Double = 1
    var scaleY: Double = 1
    var mirrorX: Bool = false
    var mirrorY: Bool = false

    func rect(_ frame: OfficeFrame) -> (x: Double, y: Double, width: Double, height: Double) {
        (
            x: offsetX + frame.x.points * scaleX,
            y: offsetY + frame.y.points * scaleY,
            width: max(0, frame.width.points * scaleX),
            height: max(0, frame.height.points * scaleY)
        )
    }
}

/// Serializes a static scene to SVG 1.1. Only generated SVG elements, sanitized hyperlinks,
/// and validated raster data are emitted.
struct SVGDrawing {
    let theme: Theme
    /// `nil` in a file with a single page, where links to others lead nowhere.
    var pageLinks: SVGPageLinks?

    func render(
        _ elements: [PageElement],
        size: OfficeSize,
        idPrefix: String = "slide"
    ) throws(OfficeError) -> String {
        let rawPfx = idPrefix.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let prefix = (rawPfx.first?.isLetter == true) ? rawPfx : ("s" + rawPfx)
        let width = number(size.width.points)
        let height = number(size.height.points)
        let root = SwiftOfficeCore.XMLElement(
            "svg",
            [
                ("xmlns", "http://www.w3.org/2000/svg"),
                ("width", width),
                ("height", height),
                ("viewBox", "0 0 \(width) \(height)")
            ],
            elements: draw(elements, prefix: prefix, mapping: SVGFrameMapping())
        )
        do {
            return try XMLWriter.serializeElement(root)
        } catch {
            // A cell can hold control characters in an escaped form. XML has no place for them, and pages do not show them.
            return try XMLWriter.serializeElement(Self.withoutControlCharacters(root))
        }
    }

    private static func withoutControlCharacters(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
        func clean(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.filter { XMLWriter.isValidXMLScalar($0.value) }))
        }
        var copy = element
        for index in copy.attributes.indices { copy.attributes[index].value = clean(copy.attributes[index].value) }
        copy.children = element.children.map { child in
            switch child {
            case .element(let inner): .element(withoutControlCharacters(inner))
            case .text(let text): .text(clean(text))
            }
        }
        return copy
    }

    private func draw(
        _ elements: [PageElement],
        prefix: String,
        mapping: SVGFrameMapping
    ) -> [SwiftOfficeCore.XMLElement] {
        elements.enumerated().compactMap { index, element in
            let id = "\(prefix)-\(index)"
            switch element {
            case .shape(let shape):
                return drawShape(shape, id: id, mapping: mapping)
            case .textBox(let box):
                return drawTextBox(box, id: id, mapping: mapping)
            case .connector(let connector):
                return drawConnector(connector, mapping: mapping)
            case .picture(let picture):
                return drawPicture(picture, id: id, mapping: mapping)
            case .group(let group):
                return drawGroup(group, id: id, mapping: mapping)
            case .preserved, .table, .chart:
                // Pages take these apart beforehand.
                guard let parts = try? VisualElements.expand([element], theme: theme), parts != [element] else { return nil }
                let drawn = draw(parts, prefix: id, mapping: mapping)
                return drawn.isEmpty ? nil : SwiftOfficeCore.XMLElement("g", [("id", id)], elements: drawn)
            }
        }
    }

    // MARK: - Element Renderers

    private func drawShape(
        _ shape: AutoShape,
        id: String,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement {
        let r = mapping.rect(shape.frame)
        let (w, h) = (r.width, r.height)
        let adjOverrides = Dictionary(uniqueKeysWithValues: shape.adjustments.map { ($0.key, Double($0.value)) })

        var shapeNodes: [SwiftOfficeCore.XMLElement]
        if shape.customGeometry == nil && shape.geometry == .line {
            shapeNodes = shape.stroke.map {
                renderConnectorPaths(
                    preset: "line", width: w, height: h,
                    flipH: shape.isFlippedHorizontally, flipV: shape.isFlippedVertically,
                    adjustments: shape.adjustments, stroke: $0
                )
            } ?? []
        } else {
            shapeNodes = paintedShape(
                preset: shape.geometry, width: w, height: h, fill: shape.fill, stroke: shape.stroke,
                id: id, adjustments: shape.adjustments, customGeometry: shape.customGeometry
            )
            if shape.isFlippedHorizontally || shape.isFlippedVertically {
                let (fx, fy) = (shape.isFlippedHorizontally, shape.isFlippedVertically)
                let mirror = "translate(\(number(fx ? w : 0)) \(number(fy ? h : 0))) "
                    + "scale(\(fx ? -1 : 1) \(fy ? -1 : 1))"
                shapeNodes = [SwiftOfficeCore.XMLElement("g", [("transform", mirror)], elements: shapeNodes)]
            }
        }

        shapeNodes = wrapWithHyperlink(shape.hyperlink, elements: shapeNodes)

        if let body = shape.text {
            var tr = resolveShapeTextRect(shape, width: w, height: h, adjustOverrides: adjOverrides)
            if shape.isFlippedHorizontally {
                tr = ResolvedRect(x: w - tr.x - tr.width, y: tr.y, width: tr.width, height: tr.height)
            }
            if shape.isFlippedVertically {
                tr = ResolvedRect(x: tr.x, y: h - tr.y - tr.height, width: tr.width, height: tr.height)
            }
            let usesMajor = shape.placeholder?.isTitle == true
            let textNode = unmirrorTextIfNeeded(
                renderText(body, rect: tr, usesMajorFont: usesMajor),
                rect: tr,
                mapping: mapping
            )
            shapeNodes.append(textNode)
        }

        var transform = "translate(\(number(r.x)) \(number(r.y)))"
        if shape.rotation != 0 {
            transform += " rotate(\(number(shape.rotation)) \(number(w / 2)) \(number(h / 2)))"
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: shapeNodes)
    }

    private func resolveShapeTextRect(
        _ shape: AutoShape,
        width w: Double,
        height h: Double,
        adjustOverrides: [String: Double]
    ) -> ResolvedRect {
        if let customGeom = shape.customGeometry {
            return customGeom.resolveTextRect(width: w, height: h, adjustOverrides: adjustOverrides)
        }
        if let preset = DrawingMLPresetShape(rawValue: shape.geometry.ooxmlName) {
            return preset.resolveTextRect(width: w, height: h, adjustValues: adjustOverrides)
        }
        return ResolvedRect(x: 0, y: 0, width: w, height: h)
    }

    private func unmirrorTextIfNeeded(
        _ node: SwiftOfficeCore.XMLElement,
        rect: ResolvedRect,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement {
        guard mapping.mirrorX || mapping.mirrorY else { return node }
        let cx = rect.x + rect.width * 0.5
        let cy = rect.y + rect.height * 0.5
        let sx = mapping.mirrorX ? -1 : 1
        let sy = mapping.mirrorY ? -1 : 1
        let xf = "translate(\(number(cx)) \(number(cy))) scale(\(sx) \(sy)) translate(\(number(-cx)) \(number(-cy)))"
        return SwiftOfficeCore.XMLElement("g", [("transform", xf)], elements: [node])
    }

    private func drawTextBox(
        _ box: TextBox,
        id: String,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement {
        let r = mapping.rect(box.frame)
        var nodes: [SwiftOfficeCore.XMLElement] = []
        if box.fill != .none || box.stroke != nil {
            nodes = paintedShape(
                preset: .rectangle, width: r.width, height: r.height,
                fill: box.fill, stroke: box.stroke, id: id
            )
        }
        let usesMajor = box.placeholder?.isTitle == true
        let tr = ResolvedRect(x: 0, y: 0, width: r.width, height: r.height)
        let textNode = unmirrorTextIfNeeded(
            renderText(box.text, rect: tr, usesMajorFont: usesMajor),
            rect: tr,
            mapping: mapping
        )
        nodes.append(textNode)
        nodes = wrapWithHyperlink(box.hyperlink, elements: nodes)

        var transform = "translate(\(number(r.x)) \(number(r.y)))"
        if box.rotation != 0 {
            transform += " rotate(\(number(box.rotation)) \(number(r.width / 2)) \(number(r.height / 2)))"
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: nodes)
    }

    private func drawConnector(
        _ connector: Connector,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement {
        let r = mapping.rect(connector.frame)
        let nodes = renderConnectorPaths(
            preset: connector.geometry.ooxmlName, width: r.width, height: r.height,
            flipH: connector.isFlippedHorizontally, flipV: connector.isFlippedVertically,
            adjustments: connector.adjustments, stroke: connector.stroke
        )
        var transform = "translate(\(number(r.x)) \(number(r.y)))"
        if connector.rotation != 0 {
            transform += " rotate(\(number(connector.rotation)) \(number(r.width / 2)) \(number(r.height / 2)))"
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: nodes)
    }

    private func drawGroup(
        _ group: ShapeGroup,
        id: String,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement {
        let r = mapping.rect(group.frame)
        let child = group.childCoordinateFrame ?? group.frame
        var inner = SVGFrameMapping()
        inner.scaleX = child.width.points > 0 ? r.width / child.width.points : 1
        inner.scaleY = child.height.points > 0 ? r.height / child.height.points : 1
        inner.offsetX = -child.x.points * inner.scaleX
        inner.offsetY = -child.y.points * inner.scaleY
        inner.mirrorX = mapping.mirrorX != group.isFlippedHorizontally
        inner.mirrorY = mapping.mirrorY != group.isFlippedVertically

        var children = draw(group.elements, prefix: id, mapping: inner)
        if group.isFlippedHorizontally || group.isFlippedVertically {
            let (fx, fy) = (group.isFlippedHorizontally, group.isFlippedVertically)
            let mirror = "translate(\(number(fx ? r.width : 0)) \(number(fy ? r.height : 0))) "
                + "scale(\(fx ? -1 : 1) \(fy ? -1 : 1))"
            children = [SwiftOfficeCore.XMLElement("g", [("transform", mirror)], elements: children)]
        }

        if group.clipsToFrame {
            let area = SwiftOfficeCore.XMLElement("rect", [("width", number(r.width)), ("height", number(r.height))])
            children = [
                SwiftOfficeCore.XMLElement("clipPath", [("id", id + "-clip")], elements: [area]),
                SwiftOfficeCore.XMLElement("g", [("clip-path", "url(#\(id)-clip)")], elements: children)
            ]
        }

        var transform = "translate(\(number(r.x)) \(number(r.y)))"
        if group.rotation != 0 {
            transform += " rotate(\(number(group.rotation)) \(number(r.width / 2)) \(number(r.height / 2)))"
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: children)
    }

    private func drawPicture(
        _ picture: Picture,
        id: String,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement? {
        if MetafileDecoder.isEMF(picture.image.data) || MetafileDecoder.isWMF(picture.image.data) {
            return drawMetafilePicture(picture, mapping: mapping)
        }
        guard let metadata = try? picture.image.metadata(),
              metadata.format != .svg, metadata.format != .unknown else { return nil }
        let rotated = (5...8).contains(metadata.exifOrientation)
        let dimensions = rotated
            ? (metadata.pixelHeight, metadata.pixelWidth)
            : (metadata.pixelWidth, metadata.pixelHeight)
        let (placedFrame, crop) = ImageAsset.computePlacement(
            imageSize: dimensions,
            dpi: (metadata.dpiX, metadata.dpiY),
            targetFrame: picture.frame,
            placement: picture.placement,
            manualCrop: picture.crop
        )
        let r = mapping.rect(placedFrame)
        let (w, h) = (r.width, r.height)
        guard w > 0, h > 0 else { return nil }

        let fullW = w * 100 / max(1, 100 - crop.leadingPercent - crop.trailingPercent)
        let fullH = h * 100 / max(1, 100 - crop.topPercent - crop.bottomPercent)
        let maskElement = clipGeometryElement(picture.maskGeometry, width: w, height: h)
        let clip = SwiftOfficeCore.XMLElement("clipPath", [("id", id)], elements: [maskElement])
        let img = SwiftOfficeCore.XMLElement("image", [
            ("x", number(-fullW * crop.leadingPercent / 100)),
            ("y", number(-fullH * crop.topPercent / 100)),
            ("width", number(fullW)),
            ("height", number(fullH)),
            ("preserveAspectRatio", "none"),
            ("clip-path", "url(#\(id))"),
            ("opacity", number(picture.opacityPercent / 100)),
            ("href", "data:\(metadata.format.mimeType);base64,\(picture.image.data.base64EncodedString())")
        ])
        var nodes: [SwiftOfficeCore.XMLElement] = [clip, img]
        if let stroke = picture.stroke {
            nodes += paintedShape(
                preset: picture.maskGeometry, width: w, height: h, fill: .none, stroke: stroke, id: id + "-border"
            )
        }
        nodes = wrapWithHyperlink(picture.hyperlink, elements: nodes)

        var transform = "translate(\(number(r.x)) \(number(r.y)))"
        if picture.rotation != 0 {
            transform += " rotate(\(number(picture.rotation)) \(number(w / 2)) \(number(h / 2)))"
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: nodes)
    }

    private func drawMetafilePicture(
        _ picture: Picture,
        mapping: SVGFrameMapping
    ) -> SwiftOfficeCore.XMLElement? {
        let rect = mapping.rect(picture.frame)
        guard rect.width > 0, rect.height > 0,
              let commands = try? MetafileDecoder.decode(
                  picture.image.data,
                  targetWidthPt: rect.width,
                  targetHeightPt: rect.height
              ) else { return nil }
        var nodes: [SwiftOfficeCore.XMLElement] = []
        for cmd in commands {
            switch cmd {
            case let .path(subpaths, evenOdd, fill, stroke, strokeWidth, dash):
                let pathStr = buildMetafileSVGPath(subpaths)
                guard !pathStr.isEmpty else { continue }
                var attrs: [(String, String)] = [("d", pathStr)]
                if evenOdd { attrs.append(("fill-rule", "evenodd")) }
                if let fl = fill {
                    attrs.append(("fill", String(format: "#%02X%02X%02X", fl.0, fl.1, fl.2)))
                    if fl.3 < 255 { attrs.append(("fill-opacity", number(Double(fl.3) / 255.0))) }
                } else {
                    attrs.append(("fill", "none"))
                }
                if let st = stroke, strokeWidth > 0 {
                    attrs.append(("stroke", String(format: "#%02X%02X%02X", st.0, st.1, st.2)))
                    attrs.append(("stroke-width", number(strokeWidth)))
                    if st.3 < 255 { attrs.append(("stroke-opacity", number(Double(st.3) / 255.0))) }
                    if !dash.isEmpty {
                        attrs.append(("stroke-dasharray", dash.map { number($0) }.joined(separator: " ")))
                    }
                }
                nodes.append(SwiftOfficeCore.XMLElement("path", attrs))

            case let .text(str, xPt, yPt, fsPt, family, clr, bold, italic, rotDeg):
                guard !str.isEmpty else { continue }
                let fam = resolveSVGFontFamily(family).map { "\($0), sans-serif" } ?? "sans-serif"
                var attrs: [(String, String)] = [
                    ("xml:space", "preserve"),
                    ("font-family", fam),
                    ("font-size", number(max(1, fsPt))),
                    ("fill", String(format: "#%02X%02X%02X", clr.0, clr.1, clr.2))
                ]
                if clr.3 < 255 { attrs.append(("fill-opacity", number(Double(clr.3) / 255.0))) }
                if bold { attrs.append(("font-weight", "bold")) }
                if italic { attrs.append(("font-style", "italic")) }
                if abs(rotDeg) > 1e-4 {
                    attrs += [
                        ("x", "0"), ("y", number(fsPt * 0.80)),
                        ("transform", "translate(\(number(xPt)) \(number(yPt))) rotate(\(number(rotDeg)))")
                    ]
                } else {
                    attrs += [("x", number(xPt)), ("y", number(yPt + fsPt * 0.80))]
                }
                nodes.append(SwiftOfficeCore.XMLElement("text", attrs, text: str))

            case let .bitmap(rgba, pw, ph, xPt, yPt, wPt, hPt):
                guard let png = try? PNGCodec.encodeRGBA(width: pw, height: ph, rgba: rgba) else { continue }
                nodes.append(SwiftOfficeCore.XMLElement("image", [
                    ("x", number(xPt)), ("y", number(yPt)),
                    ("width", number(wPt)), ("height", number(hPt)),
                    ("preserveAspectRatio", "none"),
                    ("href", "data:image/png;base64,\(png.base64EncodedString())")
                ]))
            }
        }
        nodes = wrapWithHyperlink(picture.hyperlink, elements: nodes)
        var transform = "translate(\(number(rect.x)) \(number(rect.y)))"
        if picture.rotation != 0 {
            transform += " rotate(\(number(picture.rotation)) \(number(rect.width / 2)) \(number(rect.height / 2)))"
        }
        if picture.opacityPercent < 100 {
            return SwiftOfficeCore.XMLElement(
                "g",
                [("transform", transform), ("opacity", number(min(max(picture.opacityPercent / 100.0, 0), 1)))],
                elements: nodes
            )
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: nodes)
    }

    private func buildMetafileSVGPath(_ subpaths: [[MetafileSegment]]) -> String {
        var pathStr = ""
        for sub in subpaths {
            for seg in sub {
                switch seg {
                case let .moveTo(px, py): pathStr += "M \(number(px)) \(number(py)) "
                case let .lineTo(px, py): pathStr += "L \(number(px)) \(number(py)) "
                case let .cubicTo(x1, y1, x2, y2, px, py):
                    pathStr += "C \(number(x1)) \(number(y1)) \(number(x2)) \(number(y2)) \(number(px)) \(number(py)) "
                case .close: pathStr += "Z "
                }
            }
        }
        return pathStr.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - SVG Geometry, Fill, Stroke and Kinsoku Text

extension SVGDrawing {
    fileprivate func resolveSubpaths(
        preset: PresetGeometry,
        width w: Double,
        height h: Double,
        adjustments: [String: Int],
        customGeometry: CustomGeometry?
    ) -> [ResolvedSubpath] {
        let adjOverrides = Dictionary(uniqueKeysWithValues: adjustments.map { ($0.key, Double($0.value)) })
        if let customGeometry {
            return customGeometry.resolve(width: w, height: h, adjustOverrides: adjOverrides)
        }
        if let rich = DrawingMLPresetShape(rawValue: preset.ooxmlName) {
            return rich.resolveSubpaths(width: w, height: h, adjustValues: adjOverrides)
        }
        return [
            ResolvedSubpath(operations: [
                .moveTo(ResolvedPoint(x: 0, y: 0)),
                .lineTo(ResolvedPoint(x: w, y: 0)),
                .lineTo(ResolvedPoint(x: w, y: h)),
                .lineTo(ResolvedPoint(x: 0, y: h)),
                .close
            ])
        ]
    }

    fileprivate func clipGeometryElement(
        _ preset: PresetGeometry,
        width w: Double,
        height h: Double
    ) -> SwiftOfficeCore.XMLElement {
        if preset == .rectangle {
            return SwiftOfficeCore.XMLElement("rect", [("width", number(w)), ("height", number(h))])
        }
        if preset == .ellipse {
            return SwiftOfficeCore.XMLElement(
                "ellipse",
                [("cx", number(w / 2)), ("cy", number(h / 2)), ("rx", number(w / 2)), ("ry", number(h / 2))]
            )
        }
        let d = resolveSubpaths(preset: preset, width: w, height: h, adjustments: [:], customGeometry: nil)
            .svgPathData(includeStrokeOnly: false, includeFillOnly: true)
        return SwiftOfficeCore.XMLElement("path", [("d", d.isEmpty ? "M 0 0 Z" : d)])
    }

    fileprivate func paintedShape(
        preset: PresetGeometry,
        width w: Double,
        height h: Double,
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        id: String,
        adjustments: [String: Int] = [:],
        customGeometry: CustomGeometry? = nil
    ) -> [SwiftOfficeCore.XMLElement] {
        var nodes: [SwiftOfficeCore.XMLElement] = []

        let isPrimitive = if case .pathGradient(_, .shape, _, _) = fill { preset == .rectangle } else { true }
        if isPrimitive && customGeometry == nil && adjustments.isEmpty && (preset == .rectangle || preset == .ellipse) {
            var prim = clipGeometryElement(preset, width: w, height: h)
            nodes.append(contentsOf: applyFillAttributes(to: &prim, fill: fill, width: w, height: h, defID: id))
            if let stroke { applyStrokeAttributes(to: &prim, stroke: stroke) }
            nodes.append(prim)
            return nodes
        }

        let subpaths = resolveSubpaths(
            preset: preset, width: w, height: h, adjustments: adjustments, customGeometry: customGeometry
        )
        guard !subpaths.isEmpty else { return nodes }

        if subpaths.count == 1 {
            let sp = subpaths[0]
            let d = sp.svgPathData()
            var pathEl = SwiftOfficeCore.XMLElement("path", [("d", d.isEmpty ? "M 0 0" : d), ("fill-rule", "evenodd")])
            let spFill = fill.adjusted(for: sp, width: w, height: h, theme: theme)
            nodes.append(contentsOf: applyFillAttributes(to: &pathEl, fill: spFill, width: w, height: h, defID: id))
            if sp.stroke, let stroke { applyStrokeAttributes(to: &pathEl, stroke: stroke) }
            nodes.append(pathEl)
            return nodes
        }

        for (spIdx, sp) in subpaths.enumerated() where sp.fillMode != .none {
            let spFill = fill.adjusted(for: sp, width: w, height: h, theme: theme)
            guard spFill != .none else { continue }
            let d = sp.svgPathData()
            guard !d.isEmpty else { continue }
            var fillEl = SwiftOfficeCore.XMLElement("path", [("d", d), ("fill-rule", "evenodd")])
            nodes.append(contentsOf: applyFillAttributes(
                to: &fillEl, fill: spFill, width: w, height: h, defID: "\(id)-f\(spIdx)"
            ))
            nodes.append(fillEl)
        }

        if let stroke {
            let strokeD = subpaths.filter(\.stroke).map { $0.svgPathData() }.filter { !$0.isEmpty }.joined(separator: " ")
            if !strokeD.isEmpty {
                var strokeEl = SwiftOfficeCore.XMLElement("path", [("d", strokeD), ("fill", "none")])
                applyStrokeAttributes(to: &strokeEl, stroke: stroke)
                nodes.append(strokeEl)
            }
        }
        return nodes
    }

    private func applyFillAttributes(
        to element: inout SwiftOfficeCore.XMLElement,
        fill: OfficeFillStyle,
        width w: Double,
        height h: Double,
        defID: String
    ) -> [SwiftOfficeCore.XMLElement] {
        var defs: [SwiftOfficeCore.XMLElement] = []
        switch fill {
        case .none:
            element[attribute: "fill"] = "none"
        case .solid(let value):
            element.attributes += color(value, property: "fill").map(SwiftOfficeCore.XMLAttribute.init)
        case .linearGradient(let stops, let angle):
            defs.append(makeLinearGradientDef(stops: stops, angle: angle, width: w, height: h, defID: defID))
            element[attribute: "fill"] = "url(#\(defID))"
        case .radialGradient(let stops, let centerX, let centerY):
            defs.append(makeRadialGradientDef(
                stops: stops, centerX: centerX, centerY: centerY, width: w, height: h, defID: defID
            ))
            element[attribute: "fill"] = "url(#\(defID))"
        case .pattern, .pathGradient:
            let picture = fill.patternPicture(width: w, height: h, theme: theme)
            return applyFillAttributes(to: &element, fill: picture, width: w, height: h, defID: defID)
        case .picture(let asset, let crop, let opacity):
            if let pat = makePicturePatternDef(
                asset: asset, crop: crop, opacity: OfficeFillStyle.share(opacity), width: w, height: h, defID: defID
            ) {
                defs.append(pat)
                element[attribute: "fill"] = "url(#\(defID))"
            } else {
                element[attribute: "fill"] = "none"
            }
        }
        return defs
    }

    private func makeLinearGradientDef(
        stops: [GradientStop], angle: Double, width w: Double, height h: Double, defID: String
    ) -> SwiftOfficeCore.XMLElement {
        let radians = angle * .pi / 180
        let (dx, dy) = (cos(radians), sin(radians))
        let length = (abs(w * dx) + abs(h * dy)) / 2
        var sortedStops = stops.sorted { $0.position < $1.position }
        if sortedStops.count == 1, let first = sortedStops.first {
            sortedStops.append(GradientStop(position: 1, color: first.color))
        }
        return SwiftOfficeCore.XMLElement(
            "linearGradient",
            [
                ("id", defID),
                ("gradientUnits", "userSpaceOnUse"),
                ("x1", number(w / 2 - dx * length)),
                ("y1", number(h / 2 - dy * length)),
                ("x2", number(w / 2 + dx * length)),
                ("y2", number(h / 2 + dy * length))
            ],
            elements: sortedStops.map {
                SwiftOfficeCore.XMLElement("stop", [("offset", number($0.position))] + color($0.color, property: "stop-color"))
            }
        )
    }

    private func makeRadialGradientDef(
        stops: [GradientStop], centerX: Double, centerY: Double, width w: Double, height h: Double, defID: String
    ) -> SwiftOfficeCore.XMLElement {
        let cx = w * min(max(centerX, 0), 1)
        let cy = h * min(max(centerY, 0), 1)
        let radius = max(1, hypot(max(cx, w - cx), max(cy, h - cy)))
        var sortedStops = stops.sorted { $0.position < $1.position }
        if sortedStops.count == 1, let first = sortedStops.first {
            sortedStops.append(GradientStop(position: 1, color: first.color))
        }
        return SwiftOfficeCore.XMLElement(
            "radialGradient",
            [
                ("id", defID),
                ("gradientUnits", "userSpaceOnUse"),
                ("cx", number(cx)),
                ("cy", number(cy)),
                ("r", number(radius))
            ],
            elements: sortedStops.map {
                SwiftOfficeCore.XMLElement("stop", [("offset", number($0.position))] + color($0.color, property: "stop-color"))
            }
        )
    }

    private func makePicturePatternDef(
        asset: ImageAsset, crop: ImageCrop, opacity: Double, width w: Double, height h: Double, defID: String
    ) -> SwiftOfficeCore.XMLElement? {
        guard let meta = try? asset.metadata(), meta.format != .unknown else { return nil }
        let imgW = w * 100 / max(1, 100 - crop.leadingPercent - crop.trailingPercent)
        let imgH = h * 100 / max(1, 100 - crop.topPercent - crop.bottomPercent)
        return SwiftOfficeCore.XMLElement(
            "pattern",
            [
                ("id", defID),
                ("patternUnits", "userSpaceOnUse"),
                ("width", number(max(1, w))),
                ("height", number(max(1, h)))
            ],
            elements: [
                SwiftOfficeCore.XMLElement("image", [
                    ("x", number(-imgW * crop.leadingPercent / 100)),
                    ("y", number(-imgH * crop.topPercent / 100)),
                    ("width", number(imgW)),
                    ("height", number(imgH)),
                    ("preserveAspectRatio", "none")
                ] + (opacity < 1 ? [("opacity", number(opacity))] : []) + [
                    ("href", "data:\(meta.format.mimeType);base64,\(asset.data.base64EncodedString())")
                ])
            ]
        )
    }

    fileprivate func applyStrokeAttributes(to element: inout SwiftOfficeCore.XMLElement, stroke: OfficeStrokeStyle) {
        let width = max(stroke.width.points, 0.25)
        element.attributes += color(stroke.color, property: "stroke").map(SwiftOfficeCore.XMLAttribute.init)
        element[attribute: "stroke-width"] = number(width)
        element[attribute: "stroke-linejoin"] = "round"
        let dash = Self.dashPattern(stroke.dash)
        if !dash.isEmpty {
            element[attribute: "stroke-dasharray"] = dash.map { number(width * $0) }.joined(separator: " ")
        }
    }

    fileprivate func renderConnectorPaths(
        preset: String,
        width w: Double,
        height h: Double,
        flipH: Bool,
        flipV: Bool,
        adjustments: [String: Int],
        stroke: OfficeStrokeStyle
    ) -> [SwiftOfficeCore.XMLElement] {
        let lineWidth = max(stroke.width.points, 0.25)
        let resolved = DrawingMLConnectorGeometry.resolve(
            preset: preset, width: w, height: h, flipH: flipH, flipV: flipV,
            adjustments: adjustments, strokeWidth: lineWidth,
            headArrow: stroke.headArrow, tailArrow: stroke.tailArrow
        )
        var out: [SwiftOfficeCore.XMLElement] = []
        let lineD = resolved.lineOperations.svgPathData()
        if !lineD.isEmpty {
            var lineEl = SwiftOfficeCore.XMLElement("path", [("d", lineD), ("fill", "none")])
            applyStrokeAttributes(to: &lineEl, stroke: stroke)
            out.append(lineEl)
        }
        for arrow in [resolved.headArrow, resolved.tailArrow].compactMap({ $0 }) {
            let ad = arrow.operations.svgPathData()
            guard !ad.isEmpty else { continue }
            if arrow.isFilled {
                out.append(SwiftOfficeCore.XMLElement("path", [("d", ad)] + color(stroke.color, property: "fill")))
            } else {
                var openArrow = SwiftOfficeCore.XMLElement("path", [("d", ad), ("fill", "none")])
                openArrow.attributes += color(stroke.color, property: "stroke").map(SwiftOfficeCore.XMLAttribute.init)
                openArrow[attribute: "stroke-width"] = number(lineWidth)
                openArrow[attribute: "stroke-linejoin"] = "round"
                out.append(openArrow)
            }
        }
        return out
    }

    static func dashPattern(_ dash: LineDash) -> [Double] {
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
}

// MARK: - SVG Text and Hyperlink Serialization

extension SVGDrawing {
    fileprivate func renderText(
        _ body: TextBody,
        rect: ResolvedRect,
        usesMajorFont: Bool
    ) -> SwiftOfficeCore.XMLElement {
        let insetLeft = rect.x + body.insets.leading.points
        let insetTop = rect.y + body.insets.top.points
        let insetW = max(1.0, rect.width - body.insets.leading.points - body.insets.trailing.points)
        let insetH = max(1.0, rect.height - body.insets.top.points - body.insets.bottom.points)
        let insetFrame = OfficeFrame(x: .pt(insetLeft), y: .pt(insetTop), width: .pt(insetW), height: .pt(insetH))

        var (fontScale, lineReduction) = (1.0, 0.0)
        if case .shrinkText(let scalePercent, let reductionPercent) = body.autofit {
            let metrics = DefaultTextMeasurer.shared.measure(
                body, in: OfficeSize(width: .pt(rect.width), height: .pt(rect.height))
            )
            fontScale = Double(max(1, min(scalePercent, metrics.recommendedFontScalePercent))) / 100.0
            lineReduction = Double(min(max(reductionPercent, 0), 90)) / 100.0
        }

        if body.direction == .eastAsianVertical || body.direction == .stacked {
            return verticalText(body, in: insetFrame, scale: fontScale, usesMajorFont: usesMajorFont)
        }

        let rotated = body.direction == .rotate90 || body.direction == .rotate270
        let flowWidth = rotated ? insetH : insetW
        let flowHeight = rotated ? insetW : insetH
        let columns = max(1, body.columnCount)
        let colGap = body.columnSpacing.points
        let colWidth = max(1.0, (flowWidth - colGap * Double(columns - 1)) / Double(columns))

        let laidOut = KinsokuTextLayout.layoutLines(
            body: body, columnWidthPoints: colWidth, fontScale: fontScale, lineReduction: lineReduction,
            theme: theme, usesMajorFont: usesMajorFont
        )

        let totalHeight = laidOut.reduce(0.0) { $0 + $1.spacingBefore + $1.lineHeightPoints + $1.spacingAfter }
        let verticalOffset = columns > 1 ? 0.0 : computeVerticalAnchorOffset(
            anchor: body.verticalAnchor, flowHeight: flowHeight, totalHeight: totalHeight
        )
        let lineNodes = buildHorizontalLineNodes(
            laidOut: laidOut, columns: columns, colWidth: colWidth, colGap: colGap,
            flowHeight: flowHeight, usesMajorFont: usesMajorFont
        )

        var transform = "translate(\(number(insetLeft)) \(number(insetTop)))"
        if body.direction == .rotate90 {
            transform += " translate(\(number(insetW)) 0) rotate(90)"
        } else if body.direction == .rotate270 {
            transform += " translate(0 \(number(insetH))) rotate(-90)"
        }
        if verticalOffset != 0.0 {
            transform += " translate(0 \(number(verticalOffset)))"
        }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: lineNodes)
    }

    private func computeVerticalAnchorOffset(anchor: VerticalTextAnchor, flowHeight: Double, totalHeight: Double) -> Double {
        switch anchor {
        case .top: return 0.0
        case .middle: return (flowHeight - totalHeight) * 0.5
        case .bottom: return flowHeight - totalHeight
        }
    }

    private func buildHorizontalLineNodes(
        laidOut: [KinsokuLaidOutLine],
        columns: Int,
        colWidth: Double,
        colGap: Double,
        flowHeight: Double,
        usesMajorFont: Bool
    ) -> [SwiftOfficeCore.XMLElement] {
        var lineNodes: [SwiftOfficeCore.XMLElement] = []
        var (y, col) = (0.0, 0)
        for line in laidOut {
            if columns > 1, col < columns - 1, y > 0,
               y + line.spacingBefore + line.lineHeightPoints > flowHeight {
                col += 1; y = 0.0
            }
            y += line.spacingBefore
            let colOriginX = Double(col) * (colWidth + colGap)
            let baselineY = y + line.baselinePoints

            if let bullet = line.bullet.first {
                let bulletAttrs = [
                    ("x", number(colOriginX + line.bulletStartPoints)),
                    ("y", number(baselineY)),
                    ("xml:space", "preserve")
                ] + spanAttributes(bullet.style, size: bullet.fontSize, hasHyperlink: false, usesMajor: usesMajorFont)
                let text = line.bullet.map { Self.shown($0.text, style: $0.style) }.joined()
                lineNodes.append(SwiftOfficeCore.XMLElement("text", bulletAttrs, text: text))
            }

            if !line.spans.isEmpty {
                lineNodes.append(buildLineTextElement(
                    line: line, colOriginX: colOriginX, baselineY: baselineY, usesMajorFont: usesMajorFont
                ))
            }
            y += line.lineHeightPoints + line.spacingAfter
        }
        return lineNodes
    }

    private func buildLineTextElement(
        line: KinsokuLaidOutLine,
        colOriginX: Double,
        baselineY: Double,
        usesMajorFont: Bool
    ) -> SwiftOfficeCore.XMLElement {
        // Text stays text in reading order: viewers shape and reorder it, and it can be found, copied and read aloud.
        let (left, right) = line.isRightToLeft ? ("end", "start") : ("start", "end")
        var (x, anchor): (Double, String) = switch line.alignment {
        case .center: (colOriginX + line.indentPoints + line.availableWidthPoints * 0.5, "middle")
        case .trailing: (colOriginX + line.indentPoints + line.availableWidthPoints, right)
        case .leading, .justified, .distributed: (colOriginX + line.indentPoints, left)
        }

        let isReordered = line.isReordered
        if isReordered {
            // Browsers take the side that a line is anchored on from its first or last piece, whose direction may differ.
            // The middle is the same for all. Justified lines are ragged, see below.
            let width = line.textWidthPoints - line.spans.reduce(0) { $0 + $1.extraAdvances.reduce(0, +) }
            let slack = line.availableWidthPoints - width
            let left = switch line.alignment {
            case .center: slack / 2
            case .trailing: slack
            case .leading, .justified, .distributed: line.isRightToLeft ? slack : 0
            }
            x = colOriginX + line.indentPoints + left + width / 2
            anchor = "middle"
        }
        var spanChildren: [SwiftOfficeCore.XMLElement] = []
        for sp in line.spans {
            var sAttrs = spanAttributes(sp.style, size: sp.fontSize, hasHyperlink: sp.hyperlink != nil, usesMajor: usesMajorFont)
            // Viewers see one line of the paragraph, so they are told its levels. Each override goes one level deeper.
            let depth = isReordered ? Int(sp.style.bidiLevel ?? 0) - (line.isRightToLeft ? 1 : 0) : 0
            func override(_ level: Int) -> [(String, String)] {
                [("direction", level.isMultiple(of: 2) == line.isRightToLeft ? "rtl" : "ltr"), ("unicode-bidi", "bidi-override")]
            }
            if depth > 0 { sAttrs += override(depth) }
            var tspan = SwiftOfficeCore.XMLElement("tspan", sAttrs, text: Self.shown(sp.text, style: sp.style))
            for level in stride(from: depth - 1, to: 0, by: -1) {
                tspan = SwiftOfficeCore.XMLElement("tspan", override(level), elements: [tspan])
            }
            if let link = sp.hyperlink, let href = address(of: link) {
                spanChildren.append(SwiftOfficeCore.XMLElement("a", [("href", href)], elements: [tspan]))
            } else {
                spanChildren.append(tspan)
            }
        }
        let preserveWrapSpace = !line.isLastInSegment && line.hadTrailingWhitespace && !line.isStretched
        let canInlineWrapSpace = spanChildren.count == 1 && !isReordered
            && line.spans.first?.hyperlink == nil
            && line.alignment == .leading
        if preserveWrapSpace && !canInlineWrapSpace {
            spanChildren.append(SwiftOfficeCore.XMLElement("tspan", [("font-size", "0")], text: " "))
        }

        var textEl = SwiftOfficeCore.XMLElement(
            "text",
            [
                ("x", number(x)),
                ("y", number(baselineY)),
                ("text-anchor", anchor),
                ("xml:space", "preserve"),
                ("direction", line.isRightToLeft ? "rtl" : "ltr")
            ] + (isReordered ? [("unicode-bidi", "bidi-override")] : []),
            elements: spanChildren
        )
        if line.isStretched {
            // Widen the spaces as the other painters do; `textLength` then absorbs what the viewer's own
            // font metrics differ by, so the right edge is flush.
            // WebKit loses the order of the words where it widens right-to-left lines, so those stay ragged.
            if !isReordered, let share = line.spans.flatMap(\.extraAdvances).max(), line.spans.contains(where: { $0.text.contains(" ") }) {
                textEl[attribute: "word-spacing"] = number(share)
            }
            // Viewers would also pull letters apart that connect.
            if !line.spans.contains(where: \.needsShaping) {
                textEl[attribute: "textLength"] = number(line.availableWidthPoints)
                textEl[attribute: "lengthAdjust"] = "spacing"
            }
        } else if !isReordered, line.textWidthPoints > 0, let last = line.spans.last {
            // The viewer may substitute the font; the line keeps the width it was laid out with.
            let wrapSpace = preserveWrapSpace && canInlineWrapSpace
                ? OfficeTextFont.resolve(last.style, theme: theme, usesMajor: usesMajorFont).advanceFactor(" ") * last.fontSize : 0
            textEl[attribute: "textLength"] = number(line.textWidthPoints + wrapSpace)
            textEl[attribute: "lengthAdjust"] = "spacingAndGlyphs"
        }
        if let firstSpan = line.spans.first {
            let lifted = spanAttributes(
                firstSpan.style,
                size: firstSpan.fontSize,
                hasHyperlink: firstSpan.hyperlink != nil,
                usesMajor: usesMajorFont
            )
            if spanChildren.count == 1 && firstSpan.hyperlink == nil && !isReordered {
                let inlineText = Self.shown(firstSpan.text, style: firstSpan.style) + (preserveWrapSpace && canInlineWrapSpace ? " " : "")
                textEl.children = [.text(inlineText)]
                textEl.attributes += lifted.map(SwiftOfficeCore.XMLAttribute.init)
            } else {
                textEl.attributes += lifted
                    .filter { ["font-family", "font-size", "fill"].contains($0.0) }
                    .map(SwiftOfficeCore.XMLAttribute.init)
            }
        }
        return textEl
    }

    private func verticalText(
        _ body: TextBody,
        in frame: OfficeFrame,
        scale: Double,
        usesMajorFont: Bool
    ) -> SwiftOfficeCore.XMLElement {
        var glyphs: [SwiftOfficeCore.XMLElement] = []
        var right = frame.maxX.points
        for paragraph in body.paragraphs {
            let em = max(1, paragraph.runs.map { $0.style.fontSize ?? 18 }.max() ?? 18) * scale
            let advance = paragraph.style.lineHeight(of: em, scale: scale)
            let space = paragraph.style.space(around: em, scale: scale)
            var y = frame.y.points
            right -= space.before
            for run in paragraph.runs {
                let size = max(1, run.style.fontSize ?? 18) * scale
                let attributes = spanAttributes(run.style, size: size, hasHyperlink: run.hyperlink != nil, usesMajor: usesMajorFont)
                for ch in Self.shown(run.shownText, style: run.style) {
                    if ch.isNewline || (body.wrapsText && y > frame.y.points && y + size > frame.maxY.points) {
                        right -= advance; y = frame.y.points
                    }
                    if ch.isNewline { continue }
                    let x = right - em / 2
                    var position = [("x", number(x)), ("y", number(y + size * 0.85)), ("text-anchor", "middle")]
                    if body.direction == .eastAsianVertical && "ー（）「」『』【】".contains(ch) {
                        position.append(("transform", "rotate(90 \(number(x)) \(number(y + size / 2)))"))
                    }
                    let glyphNode = SwiftOfficeCore.XMLElement("text", position + attributes, text: String(ch))
                    if let link = run.hyperlink, let href = address(of: link) {
                        glyphs.append(SwiftOfficeCore.XMLElement("a", [("href", href)], elements: [glyphNode]))
                    } else {
                        glyphs.append(glyphNode)
                    }
                    y += size + (run.style.characterSpacing ?? 0) * scale
                }
            }
            right -= advance + space.after
        }
        return SwiftOfficeCore.XMLElement("g", elements: glyphs)
    }

    /// Viewers draw the text with their own fonts.
    private static func shown(_ text: String, style: TextStyle) -> String { SymbolFont.widespread(text, font: style.fonts.latin) }

    private func address(of link: OfficeHyperlink) -> String? {
        if case .url(let raw, _) = link { return LinkSafety.pageAddress(raw) }
        return pageLinks.flatMap { link.target(from: $0.page, of: $0.count, slides: $0.slides) }.map { "#page\($0 + 1)" }
    }

    fileprivate func wrapWithHyperlink(
        _ hyperlink: OfficeHyperlink?,
        elements: [SwiftOfficeCore.XMLElement]
    ) -> [SwiftOfficeCore.XMLElement] {
        guard !elements.isEmpty, let hyperlink, let href = address(of: hyperlink) else {
            return elements
        }
        return [SwiftOfficeCore.XMLElement("a", [("href", href)], elements: elements)]
    }

    private func spanAttributes(
        _ style: TextStyle,
        size: Double,
        hasHyperlink: Bool,
        usesMajor: Bool
    ) -> [(String, String)] {
        let defaults = usesMajor ? theme.fonts.major : theme.fonts.minor
        let themeEA = theme.fonts.resolvedEastAsian(major: usesMajor, language: style.language)
        let names = [style.fonts.latin ?? defaults.latin, style.fonts.eastAsian ?? themeEA]
        let families = names.compactMap { resolveSVGFontFamily($0, language: style.language) }
            + [LatinFontFamily(theme.fonts.resolveTypefaceToken(names[0], language: style.language) ?? "").genericName]

        let effectiveColor = hasHyperlink ? .scheme(.hyperlink) : (style.color ?? .scheme(.text1))
        let isRaised = (style.baselineOffsetPercent ?? 0) != 0
        let size = isRaised ? size * OfficeTextFont.raisedTextScale : size
        var attributes = color(effectiveColor, property: "fill")
        attributes += [("font-family", families.joined(separator: ", ")), ("font-size", number(size))]
        if style.isBold == true { attributes.append(("font-weight", "bold")) }
        if style.isItalic == true { attributes.append(("font-style", "italic")) }
        var decorations: [String] = []
        if style.isUnderlined == true || hasHyperlink { decorations.append("underline") }
        if style.isStrikethrough == true { decorations.append("line-through") }
        if !decorations.isEmpty { attributes.append(("text-decoration", decorations.joined(separator: " "))) }
        if let tracking = style.characterSpacing, tracking != 0 {
            attributes.append(("letter-spacing", number(tracking)))
        }
        if let offset = style.baselineOffsetPercent, offset != 0 {
            attributes.append(("baseline-shift", number(offset) + "%"))
        }
        return attributes
    }

    private func resolveSVGFontFamily(_ name: String?, language: String? = nil) -> String? {
        guard let finalName = theme.fonts.resolveTypefaceToken(name, language: language),
              !finalName.isEmpty, !finalName.hasPrefix("+") else { return nil }
        let cleaned = finalName.filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }
        return cleaned.isEmpty ? nil : "'\(cleaned)'"
    }

    fileprivate func color(_ value: OfficeColor, property: String) -> [(String, String)] {
        let rgba = theme.resolveRGBA(value)
        func byte(_ channel: Double) -> Int { clampedInt(channel * 255, min: 0, max: 255) }
        let hex = String(format: "#%02X%02X%02X", byte(rgba.red), byte(rgba.green), byte(rgba.blue))
        var attributes = [(property, hex)]
        if rgba.alpha < 1 {
            let opacity = property == "stop-color" ? "stop-opacity" : property + "-opacity"
            attributes.append((opacity, number(rgba.alpha)))
        }
        return attributes
    }

    fileprivate func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 1_000).rounded() / 1_000
        if rounded == 0 { return "0" }
        let text = String(rounded)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
