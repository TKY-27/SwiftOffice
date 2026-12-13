import SwiftOfficeCore
import Foundation

/// Serializes a static scene. Only generated SVG elements and validated raster data
/// are emitted; imported XML, hyperlinks and media filenames are never markup.
struct SVGDrawing {
    let theme: Theme

    func render(_ elements: [SlideElement], size: SlideSize, idPrefix: String = "slide") throws(OfficeError) -> String {
        let prefix = idPrefix.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let width = number(size.width.points), height = number(size.height.points)
        let root = SwiftOfficeCore.XMLElement("svg", [
            ("xmlns", "http://www.w3.org/2000/svg"),
            ("width", width), ("height", height), ("viewBox", "0 0 \(width) \(height)")
        ], elements: draw(elements, prefix: prefix))
        return try XMLWriter.serializeElement(root)
    }

    private func draw(_ elements: [SlideElement], prefix: String) -> [SwiftOfficeCore.XMLElement] {
        elements.enumerated().compactMap { index, element in
            guard let frame = element.frame else { return nil }
            let id = "\(prefix)-\(index)"
            let w = frame.width.points, h = frame.height.points
            var rotation = RotationAngle.zero
            var flipX = false, flipY = false
            var nodes: [SwiftOfficeCore.XMLElement] = []
            var body: TextBody?
            switch element {
            case .shape(let shape):
                rotation = shape.rotation
                flipX = shape.isFlippedHorizontally
                flipY = shape.isFlippedVertically
                nodes = painted(
                    shape.geometry, w, h, shape.fill, shape.stroke, id,
                    adjustments: shape.adjustments, customGeometry: shape.customGeometry
                )
                body = shape.text
            case .textBox(let box):
                rotation = box.rotation
                if box.fill != .none || box.stroke != nil {
                    nodes = painted(.rectangle, w, h, box.fill, box.stroke, id)
                }
                body = box.text
            case .connector(let line):
                flipX = line.isFlippedHorizontally
                flipY = line.isFlippedVertically
                nodes = painted(.line, w, h, .none, line.stroke, id)
            case .picture(let picture):
                rotation = picture.rotation
                nodes = image(picture, id: id)
            case .group(let group):
                rotation = group.rotation
                let source = group.childCoordinateFrame ?? frame
                let sx = source.width == .zero ? 1 : w / source.width.points
                let sy = source.height == .zero ? 1 : h / source.height.points
                let mapping = "scale(\(sx) \(sy)) translate(\(-source.x.points) \(-source.y.points))"
                nodes = [SwiftOfficeCore.XMLElement("g", [("transform", mapping)], elements: draw(group.elements, prefix: id))]
            case .preserved, .table, .chart:
                return nil
            }

            var transform = "translate(\(frame.x.points) \(frame.y.points))"
            if rotation != .zero { transform += " rotate(\(rotation.degrees) \(w / 2) \(h / 2))" }
            if flipX || flipY {
                let mirror = "translate(\(flipX ? w : 0) \(flipY ? h : 0)) scale(\(flipX ? -1 : 1) \(flipY ? -1 : 1))"
                nodes = [SwiftOfficeCore.XMLElement("g", [("transform", mirror)], elements: nodes)]
            }
            if let body { nodes.append(text(body, size: frame.size)) }
            return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: nodes)
        }
    }

    private func color(_ value: SlideColor, property: String) -> [(String, String)] {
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

    private func painted(
        _ preset: PresetGeometry, _ w: Double, _ h: Double,
        _ fill: FillStyle, _ stroke: StrokeStyle?, _ id: String,
        adjustments: [String: Int] = [:], customGeometry: CustomGeometry? = nil
    ) -> [SwiftOfficeCore.XMLElement] {
        var nodes: [SwiftOfficeCore.XMLElement] = []
        var shape = geometry(preset, w, h, adjustments: adjustments, customGeometry: customGeometry)
        switch fill {
        case .none:
            shape[attribute: "fill"] = "none"
        case .solid(let value):
            shape.attributes += color(value, property: "fill").map(SwiftOfficeCore.XMLAttribute.init)
        case .linearGradient(let stops, let angle):
            let radians = angle * .pi / 180
            let dx = cos(radians), dy = sin(radians)
            let length = (abs(w * dx) + abs(h * dy)) / 2
            var sortedStops = stops.sorted { $0.position < $1.position }
            if sortedStops.count == 1, let first = sortedStops.first {
                sortedStops.append(GradientStop(position: 1, color: first.color))
            }
            nodes.append(SwiftOfficeCore.XMLElement("linearGradient", [
                ("id", id), ("gradientUnits", "userSpaceOnUse"),
                ("x1", number(w / 2 - dx * length)), ("y1", number(h / 2 - dy * length)),
                ("x2", number(w / 2 + dx * length)), ("y2", number(h / 2 + dy * length))
            ], elements: sortedStops.map {
                SwiftOfficeCore.XMLElement("stop", [("offset", number($0.position))] + color($0.color, property: "stop-color"))
            }))
            shape[attribute: "fill"] = "url(#\(id))"
        case .radialGradient(let stops, let centerX, let centerY):
            let cx = w * min(max(centerX, 0), 1)
            let cy = h * min(max(centerY, 0), 1)
            let radius = max(1, hypot(max(cx, w - cx), max(cy, h - cy)))
            var sortedStops = stops.sorted { $0.position < $1.position }
            if sortedStops.count == 1, let first = sortedStops.first {
                sortedStops.append(GradientStop(position: 1, color: first.color))
            }
            nodes.append(SwiftOfficeCore.XMLElement("radialGradient", [
                ("id", id), ("gradientUnits", "userSpaceOnUse"),
                ("cx", number(cx)), ("cy", number(cy)), ("r", number(radius))
            ], elements: sortedStops.map {
                SwiftOfficeCore.XMLElement("stop", [("offset", number($0.position))] + color($0.color, property: "stop-color"))
            }))
            shape[attribute: "fill"] = "url(#\(id))"
        case .picture(let asset, let crop):
            if let meta = try? asset.inspectMetadata(), meta.format != .unknown {
                let imgW = w * 100 / max(1, 100 - crop.leadingPercent - crop.trailingPercent)
                let imgH = h * 100 / max(1, 100 - crop.topPercent - crop.bottomPercent)
                nodes.append(SwiftOfficeCore.XMLElement("pattern", [
                    ("id", id), ("patternUnits", "userSpaceOnUse"),
                    ("width", number(max(1, w))), ("height", number(max(1, h)))
                ], elements: [
                    SwiftOfficeCore.XMLElement("image", [
                        ("x", number(-imgW * crop.leadingPercent / 100)),
                        ("y", number(-imgH * crop.topPercent / 100)),
                        ("width", number(imgW)), ("height", number(imgH)),
                        ("preserveAspectRatio", "none"),
                        ("href", "data:\(meta.format.mimeType);base64,\(asset.data.base64EncodedString())")
                    ])
                ]))
                shape[attribute: "fill"] = "url(#\(id))"
            } else {
                shape[attribute: "fill"] = "none"
            }
        }
        if let stroke {
            let width = stroke.width.points
            shape.attributes += color(stroke.color, property: "stroke").map(SwiftOfficeCore.XMLAttribute.init)
            shape[attribute: "stroke-width"] = number(width)
            let dash: [Double]
            switch stroke.dash {
            case .solid: dash = []
            case .dot, .sysDot: dash = [1, 2]
            case .dash, .sysDash: dash = [4, 3]
            case .lgDash: dash = [8, 3]
            case .dashDot: dash = [4, 3, 1, 3]
            case .lgDashDot: dash = [8, 3, 1, 3]
            case .lgDashDotDot: dash = [8, 3, 1, 3, 1, 3]
            }
            if !dash.isEmpty {
                shape[attribute: "stroke-dasharray"] = dash.map { number(width * $0) }.joined(separator: " ")
            }
            for (end, arrow) in [("start", stroke.headArrow), ("end", stroke.tailArrow)] where arrow != .none {
                let markerID = id + "-" + end
                let path = end == "start" ? "M4 0 L0 2 L4 4 Z" : "M0 0 L4 2 L0 4 Z"
                nodes.append(SwiftOfficeCore.XMLElement("marker", [
                    ("id", markerID), ("orient", "auto"), ("refX", "2"), ("refY", "2"),
                    ("markerWidth", "4"), ("markerHeight", "4")
                ], elements: [SwiftOfficeCore.XMLElement("path", [("d", path)] + color(stroke.color, property: "fill"))]))
                shape[attribute: "marker-" + end] = "url(#\(markerID))"
            }
        }
        nodes.append(shape)
        return nodes
    }

    private func geometry(
        _ preset: PresetGeometry, _ w: Double, _ h: Double,
        adjustments: [String: Int] = [:], customGeometry: CustomGeometry? = nil
    ) -> SwiftOfficeCore.XMLElement {
        let adjOverrides = Dictionary(uniqueKeysWithValues: adjustments.map { ($0.key, Double($0.value)) })
        if let customGeometry {
            let d = customGeometry.svgPathData(width: w, height: h, adjustOverrides: adjOverrides)
            return SwiftOfficeCore.XMLElement("path", [("d", d.isEmpty ? "M 0 0 Z" : d)])
        }
        let points: [(Double, Double)]
        switch preset {
        case "pie", "blockArc":
            let sector = CircularSector(preset, adjustments: adjustments)
            func point(_ angle: Double, _ radius: Double) -> String {
                "\(w / 2 * (1 + radius * cos(angle))) \(h / 2 * (1 + radius * sin(angle)))"
            }
            // Two arcs also represent a full circle when there is just one value.
            func arc(_ radius: Double, _ direction: Int, _ end: Double) -> String {
                let command = " A \(w / 2 * radius) \(h / 2 * radius) 0 0 \(direction) "
                return command + point((sector.start + sector.end) / 2, radius) + command + point(end, radius)
            }
            var path = "M " + point(sector.start, 1) + arc(1, 1, sector.end)
            path += " L " + point(sector.end, sector.inner)
            if sector.inner > 0 { path += arc(sector.inner, 0, sector.start) }
            return SwiftOfficeCore.XMLElement("path", [("d", path + " Z")])
        case .line: return SwiftOfficeCore.XMLElement("line", [("x2", number(w)), ("y2", number(h))])
        case .ellipse:
            return SwiftOfficeCore.XMLElement("ellipse", [("cx", number(w/2)), ("cy", number(h/2)), ("rx", number(w/2)), ("ry", number(h/2))])
        case .triangle: points = [(0.5, 0), (1, 1), (0, 1)]
        case .rightTriangle: points = [(0, 0), (1, 1), (0, 1)]
        case .diamond: points = [(0.5, 0), (1, 0.5), (0.5, 1), (0, 0.5)]
        case .parallelogram: points = [(0.25, 0), (1, 0), (0.75, 1), (0, 1)]
        case .trapezoid: points = [(0.25, 0), (0.75, 0), (1, 1), (0, 1)]
        case .hexagon: points = [(0.25, 0), (0.75, 0), (1, 0.5), (0.75, 1), (0.25, 1), (0, 0.5)]
        case .pentagon: points = [(0.5, 0), (1, 0.38), (0.81, 1), (0.19, 1), (0, 0.38)]
        case .octagon: points = [(0.29, 0), (0.71, 0), (1, 0.29), (1, 0.71), (0.71, 1), (0.29, 1), (0, 0.71), (0, 0.29)]
        case .star5:
            points = (0..<10).map { index in
                let a = Double(index) * .pi / 5
                let r = index.isMultiple(of: 2) ? 0.5 : 0.19
                return (0.5 + sin(a) * r, 0.5 - cos(a) * r)
            }
        case .chevron, .homePlate:
            points = [(0, 0), (0.75, 0), (1, 0.5), (0.75, 1), (0, 1), (preset == .chevron ? 0.25 : 0, 0.5)]
        case .arrowRight, .arrowLeft, .arrowUp, .arrowDown:
            let arrow: [(Double, Double)] = [(0, 0.25), (0.65, 0.25), (0.65, 0), (1, 0.5), (0.65, 1), (0.65, 0.75), (0, 0.75)]
            points = arrow.map { x, y in
                switch preset {
                case .arrowLeft: return (1-x, y)
                case .arrowUp: return (y, 1-x)
                case .arrowDown: return (y, x)
                default: return (x, y)
                }
            }
        case .rectangle:
            return SwiftOfficeCore.XMLElement("rect", [("width", number(w)), ("height", number(h))])
        case .roundedRectangle where adjustments.isEmpty:
            return SwiftOfficeCore.XMLElement("rect", [("width", number(w)), ("height", number(h)), ("rx", number(min(w, h) / 6))])
        default:
            if let richPreset = DrawingMLPresetShape(rawValue: preset.ooxmlName) {
                let d = richPreset.svgPathData(width: w, height: h, adjustValues: adjOverrides)
                if !d.isEmpty {
                    return SwiftOfficeCore.XMLElement("path", [("d", d)])
                }
            }
            return SwiftOfficeCore.XMLElement("rect", [("width", number(w)), ("height", number(h))])
        }
        return SwiftOfficeCore.XMLElement("polygon", [("points", points.map { "\($0 * w),\($1 * h)" }.joined(separator: " "))])
    }

    private func image(_ picture: Picture, id: String) -> [SwiftOfficeCore.XMLElement] {
        guard let metadata = try? picture.image.inspectMetadata(),
              metadata.format != .svg, metadata.format != .unknown else { return [] }
        let rotated = (5...8).contains(metadata.exifOrientation)
        let dimensions = rotated ? (metadata.pixelHeight, metadata.pixelWidth) : (metadata.pixelWidth, metadata.pixelHeight)
        let local = SlideFrame(origin: .zero, size: picture.frame.size)
        let (frame, crop) = ImageAsset.computePlacement(
            imageSize: dimensions, dpi: (metadata.dpiX, metadata.dpiY),
            targetFrame: local, placement: picture.placement, manualCrop: picture.crop
        )
        let w = frame.width.points, h = frame.height.points
        let width = w * 100 / max(1, 100 - crop.leadingPercent - crop.trailingPercent)
        let height = h * 100 / max(1, 100 - crop.topPercent - crop.bottomPercent)
        let clip = SwiftOfficeCore.XMLElement("clipPath", [("id", id)], elements: [geometry(picture.maskGeometry, w, h)])
        let image = SwiftOfficeCore.XMLElement("image", [
            ("x", number(-width * crop.leadingPercent / 100)), ("y", number(-height * crop.topPercent / 100)),
            ("width", number(width)), ("height", number(height)), ("preserveAspectRatio", "none"),
            ("clip-path", "url(#\(id))"), ("opacity", number(picture.opacityPercent / 100)),
            ("href", "data:\(metadata.format.mimeType);base64,\(picture.image.data.base64EncodedString())")
        ])
        var nodes = [clip, image]
        if let stroke = picture.stroke { nodes += painted(picture.maskGeometry, w, h, .none, stroke, id + "-border") }
        return [SwiftOfficeCore.XMLElement("g", [("transform", "translate(\(frame.x.points) \(frame.y.points))")], elements: nodes)]
    }

    // SVG 1.1 has no automatic line wrapping. Keep each styled run selectable
    // and reuse the platform-independent measurer's grapheme advances.
    private func text(_ body: TextBody, size: SlideSize) -> SwiftOfficeCore.XMLElement {
        let frame = SlideFrame(origin: .zero, size: size).inset(by: body.insets)
        let scale: Double
        if case .shrinkText(let percent, _) = body.autofit {
            let metrics = DefaultTextMeasurer.shared.measure(body, in: size)
            scale = Double(max(1, min(percent, metrics.recommendedFontScalePercent))) / 100
        } else {
            scale = 1
        }

        if body.direction == .eastAsianVertical || body.direction == .stacked {
            return verticalText(body, in: frame, scale: scale)
        }

        var lines: [SwiftOfficeCore.XMLElement] = []
        var y = 0.0
        var previousBullet: BulletStyle?
        var counter = 0
        for paragraph in body.paragraphs {
            let style = paragraph.style
            let indent = Double(style.indentLevel) * 24
            let width = max(1, frame.width.points - indent)
            let x: Double
            let anchor: String
            switch style.alignment {
            case .center: x = indent + width / 2; anchor = "middle"
            case .trailing: x = indent + width; anchor = "end"
            default: x = indent; anchor = "start"
            }
            var spans: [SwiftOfficeCore.XMLElement] = []
            var used = 0.0
            var fontSize = 0.0
            func finishLine() {
                let size = fontSize > 0 ? fontSize : (paragraph.endParagraphStyle?.fontSize ?? 18) * scale
                let height = size * max(0.5, style.lineSpacingMultiple ?? 1.2)
                let attributes = [
                    ("x", number(x)), ("y", number(y + height / 2 + size * 0.34)),
                    ("text-anchor", anchor), ("xml:space", "preserve"),
                    ("direction", style.isRightToLeft ? "rtl" : "ltr")
                ]
                // Some native SVG readers ignore style attributes on tspan.
                // Lift the first run's font and paint to its containing text node.
                var line = SwiftOfficeCore.XMLElement("text", attributes, elements: spans)
                if let first = spans.first {
                    if spans.count == 1 {
                        line.children = first.children
                        line.attributes += first.attributes
                    } else {
                        line.attributes += first.attributes.filter {
                            ["font-family", "font-size", "fill"].contains($0.name)
                        }
                    }
                }
                lines.append(line)
                y += height
                spans.removeAll(keepingCapacity: true)
                used = 0
                fontSize = 0
            }

            y += style.spaceBeforePoints ?? 0
            var runs = paragraph.runs
            let prefix: String
            switch style.bullet {
            case .character(let glyph, _): prefix = glyph + " "
            case .numbered(_, let start):
                if previousBullet != style.bullet { counter = start }
                prefix = "\(counter). "
                if counter < Int.max { counter += 1 }
            default: prefix = ""
            }
            previousBullet = style.bullet
            if !prefix.isEmpty { runs.insert(TextRun(prefix, style: runs.first?.style ?? .body), at: 0) }
            for run in runs {
                let size = max(1, run.style.fontSize ?? 18) * scale
                let attributes = spanAttributes(run.style, size: size)
                var chunk = ""
                func flush() {
                    if !chunk.isEmpty {
                        spans.append(SwiftOfficeCore.XMLElement("tspan", attributes, text: chunk))
                        chunk = ""
                    }
                }
                var word = ""
                var advance = 0.0
                func pushWord() {
                    guard !word.isEmpty else { return }
                    if body.wrapsText && used > 0 && used + advance > width {
                        flush()
                        finishLine()
                    }
                    chunk += word
                    fontSize = max(fontSize, size)
                    used += advance
                    word = ""
                    advance = 0
                }
                for ch in run.plainText {
                    if ch.isNewline {
                        pushWord()
                        flush()
                        finishLine()
                        continue
                    }
                    let factor = HeuristicTextMeasurer.characterWidthFactor(ch)
                    let delta = max(0, factor * size + (run.style.characterSpacingPoints ?? 0))
                    let boundary = ch.isWhitespace || factor >= 1
                    if boundary || advance + delta > width { pushWord() }
                    if body.wrapsText && ch.isWhitespace && used + delta > width { continue }
                    word.append(ch)
                    advance += delta
                    if boundary { pushWord() }
                }
                pushWord()
                flush()
            }
            finishLine()
            y += style.spaceAfterPoints ?? 0
        }
        let alignment: Double = switch body.verticalAnchor {
        case .top: 0
        case .middle: 0.5
        case .bottom: 1
        }
        let top = frame.y.points + (frame.height.points - y) * alignment
        var transform = "translate(\(frame.x.points) \(number(top)))"
        if body.direction == .rotate90 { transform += " translate(\(frame.width.points) 0) rotate(90)" }
        if body.direction == .rotate270 { transform += " translate(0 \(frame.height.points)) rotate(-90)" }
        return SwiftOfficeCore.XMLElement("g", [("transform", transform)], elements: lines)
    }

    // Native image readers can ignore writing-mode. Position graphemes in
    // columns explicitly so the same SVG also works outside a browser.
    private func verticalText(_ body: TextBody, in frame: SlideFrame, scale: Double) -> SwiftOfficeCore.XMLElement {
        var glyphs: [SwiftOfficeCore.XMLElement] = []
        var right = frame.maxX.points
        for paragraph in body.paragraphs {
            let em = max(1, paragraph.runs.map { $0.style.fontSize ?? 18 }.max() ?? 18) * scale
            let advance = em * max(0.5, paragraph.style.lineSpacingMultiple ?? 1.2)
            var y = frame.y.points
            right -= paragraph.style.spaceBeforePoints ?? 0
            for run in paragraph.runs {
                let size = max(1, run.style.fontSize ?? 18) * scale
                let attributes = spanAttributes(run.style, size: size)
                for ch in run.plainText {
                    if ch.isNewline || (body.wrapsText && y > frame.y.points && y + size > frame.maxY.points) {
                        right -= advance
                        y = frame.y.points
                    }
                    if ch.isNewline { continue }
                    let x = right - em / 2
                    var position = [("x", number(x)), ("y", number(y + size * 0.85)), ("text-anchor", "middle")]
                    if body.direction == .eastAsianVertical && "ー（）「」『』【】".contains(ch) {
                        position.append(("transform", "rotate(90 \(number(x)) \(number(y + size / 2)))"))
                    }
                    glyphs.append(SwiftOfficeCore.XMLElement("text", position + attributes, text: String(ch)))
                    y += size + (run.style.characterSpacingPoints ?? 0)
                }
            }
            right -= advance + (paragraph.style.spaceAfterPoints ?? 0)
        }
        return SwiftOfficeCore.XMLElement("g", elements: glyphs)
    }

    private func spanAttributes(_ style: TextStyle, size: Double) -> [(String, String)] {
        let defaults = theme.fonts.minor
        let names = [style.fonts.latin ?? defaults.latin, style.fonts.eastAsian ?? defaults.eastAsian]
        let families = names.compactMap { name -> String? in
            guard let name, !name.isEmpty, !name.hasPrefix("+") else { return nil }
            let cleaned = name.filter { $0.isLetter || $0.isNumber || " -_.".contains($0) }
            return "'\(cleaned)'"
        } + ["sans-serif"]
        var attributes = color(style.color ?? .scheme(.tx1), property: "fill")
        attributes += [("font-family", families.joined(separator: ", ")), ("font-size", number(size))]
        if style.isBold == true { attributes.append(("font-weight", "bold")) }
        if style.isItalic == true { attributes.append(("font-style", "italic")) }
        var decorations: [String] = []
        if style.isUnderlined == true { decorations.append("underline") }
        if style.isStrikethrough == true { decorations.append("line-through") }
        if !decorations.isEmpty { attributes.append(("text-decoration", decorations.joined(separator: " "))) }
        if let tracking = style.characterSpacingPoints { attributes.append(("letter-spacing", number(tracking))) }
        if let offset = style.baselineOffsetPercent { attributes.append(("baseline-shift", number(offset) + "%")) }
        return attributes
    }

    private func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let text = String(value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
