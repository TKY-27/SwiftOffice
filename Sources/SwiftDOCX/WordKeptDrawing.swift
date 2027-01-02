import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// What pages show of a drawing that the model only keeps as XML: groups, canvases and VML.
///
/// It is read when pages are laid out, from the XML as it is then, because replacing text changes that XML.
final class WordKeptDrawing: Sendable {
    /// What the reader of the part knew, without its counter of origins.
    struct Source: Sendable {
        let package: OPCPackage
        let partPath: String
        let limits: SecurityLimits
        let theme: WordThemeMap
        let styles: WordStyleSheet
        let numbering: WordNumberingMap
        let inScopeNamespaces: [String: String]
        let token: WordImportToken
    }

    /// `nil` for a paragraph frame, which is laid out already.
    let source: Source?
    /// Only set in the inlines that are being laid out.
    let object: WordDrawnObject?

    private init(_ source: Source, object: WordDrawnObject) {
        (self.source, self.object) = (source, object)
    }

    init(_ frame: WordDrawnObject) {
        (source, object) = (nil, frame)
    }

    init(_ reader: WordPartReader) {
        source = Source(
            package: reader.package, partPath: reader.partPath, limits: reader.limits, theme: reader.theme, styles: reader.styles,
            numbering: reader.numbering, inScopeNamespaces: reader.inScopeNamespaces, token: reader.origins.token
        )
        object = nil
    }

    func read(_ element: SwiftOfficeCore.XMLElement) -> WordKeptDrawing? {
        guard let source else { return self }
        let reader = WordPartReader(
            package: source.package, partPath: source.partPath, limits: source.limits, theme: source.theme, styles: source.styles,
            numbering: source.numbering, inScopeNamespaces: source.inScopeNamespaces,
            origins: WordOriginCounter(token: source.token)
        )
        // A drawing that cannot be read is not shown, but its text is.
        return (try? reader.drawnObject(in: element)).flatMap { $0 }.map { WordKeptDrawing(source, object: $0) }
    }
}

/// Parts of a drawing with their places in points.
struct WordDrawnObject: Sendable {
    indirect enum Content: Sendable {
        case shape(WordShape, WordShapeLook)
        case picture(ImageAsset, crop: ImageCrop, opacityPercent: Double)
        /// Text as large as its frame (`v:textpath`).
        case wordArt(String, TextStyle)
        case group([Part])
        /// The paragraphs of a frame.
        case placed([PageElement])
    }

    struct Part: Sendable {
        /// From the corner of the group around it.
        var x = 0.0
        var y = 0.0
        var width: Double
        var height: Double
        var rotation = 0.0
        var isFlippedHorizontally = false
        var isFlippedVertically = false
        var content: Content
    }

    var root: Part
    /// `nil` for a drawing that stands in the line.
    var floating: WordFloatingObject?
    /// `o:hr`: a rule that is as wide as the text.
    var isRule = false
}

/// What a shape has beyond the model.
struct WordShapeLook: Sendable {
    var isFlippedHorizontally = false
    var isFlippedVertically = false
    var headArrow = ArrowHead.none
    var tailArrow = ArrowHead.none
    var adjustments: [String: Int] = [:]
    /// 90 for text that runs down, 270 for text that runs up.
    var textRotation = 0.0
}

extension WordShapeLook {
    init(_ properties: SwiftOfficeCore.XMLElement?) {
        func isFlipped(_ axis: String) -> Bool {
            ["1", "true"].contains(properties?.firstChild(localName: "xfrm")?.attribute(localName: axis))
        }
        func arrow(_ end: String) -> ArrowHead {
            let type = properties?.firstChild(localName: "ln")?.firstChild(localName: end)?.attribute(localName: "type")
            return type.flatMap(ArrowHead.init) ?? .none
        }
        (isFlippedHorizontally, isFlippedVertically) = (isFlipped("flipH"), isFlipped("flipV"))
        (headArrow, tailArrow) = (arrow("headEnd"), arrow("tailEnd"))
        adjustments = WordPartReader.parseAdjustments(properties?.firstChild(localName: "prstGeom")?.firstChild(localName: "avLst"))
    }
}

// MARK: - DrawingML Groups

extension WordPartReader: DrawingMLShapeReader {
    /// What pages show of `w:pict`, `w:object` or `w:drawing`; `nil` for controls and everything else.
    func drawnObject(in element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordDrawnObject? {
        guard element.localName == "drawing" else { return try vmlObject(in: element) }
        let anchor = element.firstChild(localName: "anchor")
        guard let container = anchor ?? element.firstChild(localName: "inline"),
              let content = container.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")?.elementChildren
                .first(where: { ["wgp", "wpc", "relIds"].contains($0.localName) }) else { return nil }
        let extent = container.firstChild(localName: "extent")
        func points(_ name: String) -> Double {
            (extent?.attribute(localName: name).flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        }
        let size = (width: points("cx"), height: points("cy"))
        let drawn = content.localName == "relIds"
            ? try smartArt(content, width: size.width, height: size.height)
            : try group(content, x: 0, y: 0, width: size.width, height: size.height)
        guard var root = drawn else { return nil }
        guard let anchor else { return WordDrawnObject(root: root) }
        let place = Self.parseAnchorPlacement(anchor, isAnchor: true)
        guard let floating = WordFloatingObject(
            size: (root.width, root.height), rotation: root.rotation, placement: place.placement,
            horizontal: place.horizontalAnchor, vertical: place.verticalAnchor, source: anchor
        ) else { return nil }
        (root.x, root.y) = (0, 0)
        return WordDrawnObject(root: root, floating: floating)
    }

    /// The drawing that Word keeps of a SmartArt object, or else its texts.
    private func smartArt(
        _ ids: SwiftOfficeCore.XMLElement, width: Double, height: Double
    ) throws(OfficeError) -> WordDrawnObject.Part? {
        func target(_ id: String?) -> String? {
            id.flatMap { relationships[$0] }.flatMap { $0.isExternal ? nil : OPCPackage.resolveTarget($0.target, relativeTo: partPath) }
        }
        guard width > 0, height > 0, let path = target(ids.attribute(localName: "dm")),
              let model = try package.xmlPart(path, limits: limits)?.root else { return nil }
        let frame = OfficeFrame.pt(x: 0, y: 0, width: width, height: height)
        let named = target(model.firstDescendant(localName: "dataModelExt")?.attribute(localName: "relId"))
        for path in [named, SmartArtDiagram.pairedDrawing(for: path)].compactMap({ $0 }) {
            let root: SwiftOfficeCore.XMLElement?
            do {
                root = try package.xmlPart(path, limits: limits)?.root
            } catch {
                // The data of the object still has its texts.
                guard case .damaged = error else { throw error }
                continue
            }
            guard let tree = root?.firstChild(localName: "spTree") else { continue }
            let links = Dictionary(package.relationships(for: path).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let reader = DrawingPartReader { id in
                guard let link = links[id], !link.isExternal else { return nil }
                let part = OPCPackage.resolveTarget(link.target, relativeTo: path)
                return package.partData(part).map { ImageAsset(data: $0, suggestedFileName: (part as NSString).lastPathComponent) }
            }
            if case .group(let group)? = reader.element(tree, frame: frame), !group.elements.isEmpty {
                return WordDrawnObject.Part(width: width, height: height, content: .placed([.group(group)]))
            }
        }
        return SmartArtDiagram(model)?.outline(in: frame).map {
            WordDrawnObject.Part(width: width, height: height, content: .placed([$0]))
        }
    }

    /// `wpg:wgp`, `wpg:grpSp` or `wpc:wpc` with its children scaled to the given size.
    private func group(
        _ element: SwiftOfficeCore.XMLElement, x: Double, y: Double, width: Double, height: Double
    ) throws(OfficeError) -> WordDrawnObject.Part? {
        guard [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else { return nil }
        let xfrm = element.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        let transform = Self.parseTransform(xfrm)
        func inner(_ child: String, _ name: String) -> Double? {
            xfrm?.firstChild(localName: child)?.attribute(localName: name).flatMap(Double.init).map { $0 / WordXML.emuPerPoint }
        }
        let (originX, originY) = (inner("chOff", "x") ?? 0, inner("chOff", "y") ?? 0)
        let scaleX = inner("chExt", "cx").map { $0 > 0 ? width / $0 : 1 } ?? 1
        let scaleY = inner("chExt", "cy").map { $0 > 0 ? height / $0 : 1 } ?? 1
        var parts: [WordDrawnObject.Part] = []
        for child in element.elementChildren {
            let isGroup = child.localName == "grpSp" || child.localName == "wgp"
            let properties = child.firstChild(localName: isGroup ? "grpSpPr" : "spPr")
            let place = Self.parseTransform(properties?.firstChild(localName: "xfrm"))
            let (childX, childY) = ((place.frame.x.points - originX) * scaleX, (place.frame.y.points - originY) * scaleY)
            let size = (width: place.frame.width.points * scaleX, height: place.frame.height.points * scaleY)
            let content: WordDrawnObject.Content
            switch child.localName {
            case "grpSp", "wgp":
                if let part = try group(child, x: childX, y: childY, width: size.width, height: size.height) { parts.append(part) }
                continue
            case "wsp":
                let shape = try parseWordShape(
                    child, widthPt: size.width, heightPt: size.height, altText: nil, anchorInfo: ParsedAnchorPlacement()
                )
                content = .shape(shape, WordShapeLook(properties))
            case "pic":
                let fill = child.firstChild(localName: "blipFill")
                guard let asset = fill?.firstChild(localName: "blip").flatMap(pictureAsset) else { continue }
                content = .picture(asset, crop: ImageCrop(srcRect: fill?.firstChild(localName: "srcRect")), opacityPercent: 100)
            default: continue
            }
            parts.append(WordDrawnObject.Part(
                x: childX, y: childY, width: size.width, height: size.height, rotation: place.rotation,
                isFlippedHorizontally: place.flipH, isFlippedVertically: place.flipV, content: content
            ))
        }
        return parts.isEmpty ? nil : WordDrawnObject.Part(
            x: x, y: y, width: width, height: height, rotation: transform.rotation,
            isFlippedHorizontally: transform.flipH, isFlippedVertically: transform.flipV, content: .group(parts)
        )
    }
}

extension ImageCrop {
    /// `a:srcRect`.
    init(srcRect: SwiftOfficeCore.XMLElement?) {
        func percent(_ side: String) -> Double {
            (DrawingMLColorReader.percentageThousandths(srcRect?.attribute(localName: side)) ?? 0) / 1_000
        }
        self.init(leadingPercent: percent("l"), topPercent: percent("t"), trailingPercent: percent("r"), bottomPercent: percent("b"))
    }
}

// MARK: - Layout

extension WordFlow {
    func element(for part: WordDrawnObject.Part, frame: OfficeFrame) throws -> PageElement? {
        if case .shape(let shape, let look) = part.content { return try element(for: shape, look: look, flowsText: true)?(frame) }
        if case .group = part.content { return try groupElement(for: part, frame: frame) }
        return plainElement(for: part, frame: frame)
    }

    private func groupElement(for part: WordDrawnObject.Part, frame: OfficeFrame) throws -> PageElement? {
        guard case .group(let parts) = part.content else { return nil }
        let elements = try parts.compactMap { part in
            try element(for: part, frame: .pt(x: part.x, y: part.y, width: part.width, height: part.height))
        }
        return elements.isEmpty ? nil : .group(ShapeGroup(
            frame: frame, childCoordinateFrame: .pt(x: 0, y: 0, width: part.width, height: part.height), elements: elements,
            rotation: part.rotation,
            isFlippedHorizontally: part.isFlippedHorizontally, isFlippedVertically: part.isFlippedVertically
        ))
    }

    private func plainElement(for part: WordDrawnObject.Part, frame: OfficeFrame) -> PageElement? {
        switch part.content {
        case .shape, .group: return nil
        case .placed(let elements):
            return elements.isEmpty ? nil : .group(ShapeGroup(
                frame: frame, childCoordinateFrame: .pt(x: 0, y: 0, width: part.width, height: part.height), elements: elements
            ))
        case .picture(let asset, let crop, let opacity):
            return .picture(Picture(
                asset, frame: frame, placement: .stretch, crop: crop, opacityPercent: opacity, rotation: part.rotation
            ))
        case .wordArt(let text, var style):
            // shortcut: the letters are not stretched, so the text fills the frame only one way; needs outlines of glyphs.
            style.fontSize = 100
            let whole = TextBody(text, style: style, insets: .zero)
            let size = KinsokuTextLayout.size(of: whole, width: 100_000, defaultFontSize: 100)
            guard size.width > 0, size.height > 0 else { return nil }
            style.fontSize = max(1, 100 * min(part.width / size.width, part.height / size.height))
            var body = TextBody(text, style: style, alignment: .center, verticalAnchor: .middle, insets: .zero)
            body.wrapsText = false
            return .textBox(TextBox(body, frame: frame, rotation: part.rotation))
        }
    }

    func appendDrawnObject(in node: WordPreservedElement, state: inout WordParagraphLayoutState) throws {
        guard let object = node.drawing.value?.object else { return }
        state.flushRuns()
        if let floating = object.floating {
            guard let element = try element(for: object.root, frame: .zero) else { return }
            return placeFloatingDrawing(element.described(by: node), floating, state: &state)
        }
        guard object.isRule else {
            // Equations are lowered so that they are in line with the text (`w:position`).
            let isLowered = node.xml.localName == "object"
            return try placeInline(width: object.root.width, height: object.root.height, isLowered: isLowered, state: &state) {
                try element(for: object.root, frame: $0)?.described(by: node)
            }
        }
        try appendRule(object.root, state: &state)
    }

    private func appendRule(_ part: WordDrawnObject.Part, state: inout WordParagraphLayoutState) throws {
        // A rule stands in the middle of an otherwise empty line of text.
        if !state.line.isEmpty { state.finishLine() }
        let lineHeight = OfficeTextFont.lineHeight(of: state.defaultStyle)
        var root = part
        root.width = max(1, state.line.right - state.line.left)
        if case .shape(var shape, let look) = root.content {
            (shape.width, shape.height) = (root.width, root.height)
            root.content = .shape(shape, look)
        }
        let frame = OfficeFrame.pt(x: 0, y: 0, width: root.width, height: root.height)
        guard let rule = try element(for: root, frame: frame) else { return }
        state.line.appendPositioned(rule, bottomOffset: max(0, lineHeight - root.height) / 2)
        state.line.advance = root.width
        state.line.textHeight = max(root.height, lineHeight)
        state.line.height = state.line.textHeight
    }
}

private extension PageElement {
    /// A group with what its author has written about it.
    func described(by drawing: WordPreservedElement) -> PageElement {
        if drawing.xml.isDecorativeDrawing { return asArtifact() }
        let altText = drawing.xml.drawingProperties?.attribute(localName: "descr") ?? ""
        guard case .group(var group) = self, !altText.isEmpty else { return self }
        group.altText = altText
        return .group(group)
    }
}
