import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Edits in the Source of Drawings

/// What pictures, shapes and charts have in common: size, description and place.
protocol WordPlacedDrawing {
    var width: Double { get }
    var height: Double { get }
    var altText: String? { get }
    var placement: WordImagePlacement { get }
    var horizontalAnchor: WordHorizontalAnchor { get }
    var verticalAnchor: WordVerticalAnchor { get }
}

extension WordImage: WordPlacedDrawing {}
extension WordShape: WordPlacedDrawing {}
extension WordChart: WordPlacedDrawing {}

extension SwiftOfficeCore.XMLElement {
    /// Changes the element reached by the first child of each name; nothing if there is none.
    fileprivate mutating func update(_ path: [String], _ change: (inout SwiftOfficeCore.XMLElement) -> Void) {
        guard let name = path.first else { return change(&self) }
        for index in children.indices {
            guard case .element(var child) = children[index], child.localName == name else { continue }
            child.update(Array(path.dropFirst()), change)
            children[index] = .element(child)
            return
        }
    }

    /// Puts `new` in the place of the children with these names, or behind the last of those named in `earlier`.
    fileprivate mutating func replace(
        _ names: Set<String>, with new: SwiftOfficeCore.XMLElement?, behind earlier: Set<String> = []
    ) {
        func isNamed(_ child: SwiftOfficeCore.XMLChild, _ names: Set<String>) -> Bool {
            if case .element(let element) = child { names.contains(element.localName) } else { false }
        }
        let place = children.firstIndex { isNamed($0, names) }
            ?? children.lastIndex { isNamed($0, earlier) }.map { $0 + 1 } ?? 0
        children.removeAll { isNamed($0, names) }
        if let new { children.insert(.element(new), at: min(place, children.count)) }
    }

    fileprivate func child(_ path: [String]) -> SwiftOfficeCore.XMLElement? {
        path.reduce(self) { $0?.firstChild(localName: $1) }
    }

    fileprivate func firstChild(in names: Set<String>) -> SwiftOfficeCore.XMLElement? {
        elementChildren.first { names.contains($0.localName) }
    }
}

extension WordSource {
    /// The drawing in the first branch of the wrapper around it. The model may hold another one: applications that know
    /// a new kind of chart show the chart, and the others a picture of it.
    fileprivate var preferredDrawing: SwiftOfficeCore.XMLElement? {
        func find(in element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement? {
            if element.localName == "drawing" { return element }
            return element.elementChildren.lazy.filter { $0.localName != "Fallback" }.compactMap(find).first
        }
        return run.flatMap(find)
    }

    /// Whether the model holds what older applications show.
    fileprivate var isFallback: Bool {
        func kind(_ drawing: SwiftOfficeCore.XMLElement?) -> String? {
            drawing?.firstDescendant(localName: "graphicData")?[attribute: "uri"]
        }
        return kind(preferredDrawing) != kind(core.first)
    }

    /// The drawing to edit. While it stays in its place, it keeps alternatives of its own, such as a position in percent.
    fileprivate func drawing(isInPlace: Bool) -> SwiftOfficeCore.XMLElement? {
        isInPlace && !isFallback ? preferredDrawing ?? core.first : core.first
    }
}

extension WordPlacedDrawing {
    fileprivate func isInPlace(of other: Self) -> Bool {
        placement == other.placement && horizontalAnchor == other.horizontalAnchor && verticalAnchor == other.verticalAnchor
    }
}

extension WordWriter {
    private static let geometries: Set<String> = ["prstGeom", "custGeom"]
    private static let fills: Set<String> = ["noFill", "solidFill", "gradFill", "blipFill", "pattFill", "grpFill"]
    private static let wraps: Set<String> = ["wrapNone", "wrapSquare", "wrapTight", "wrapThrough", "wrapTopAndBottom"]
    private static let boxPath = ["graphic", "graphicData", "wsp"]

    /// The source of a shape in which only the parts of changed properties are new. Everything else stays: effects,
    /// styles, line ends, and how a picture fills the shape.
    mutating func patchedSource(of shape: WordShape, part: String) throws(OfficeError) -> [SwiftOfficeCore.XMLElement]? {
        guard let source = shape.source.value, isReusable(source), source.core.count == 1,
              var drawing = source.drawing(isInPlace: shape.isInPlace(of: source.original)),
              let frame = drawing.firstChild(in: ["inline", "anchor"])?.localName,
              let box = drawing.child([frame] + Self.boxPath) else { return nil }
        let path = [frame] + Self.boxPath
        let old = source.original
        let isRefilled = old.fillColor != shape.fillColor || old.fillImage != shape.fillImage
        let isRewritten = !shape.textBlocks.isAsRead(old.textBlocks)

        // A new shape with the same properties, to take parts from. It must not store a picture that stays.
        var sample = shape
        sample.textBlocks = []
        if !isRefilled { sample.fillImage = nil }
        let new = try shapeDrawing(sample, part: part)
        guard let newFrame = new.elementChildren.first, let newBox = newFrame.child(Self.boxPath) else { return nil }

        // What goes must not take identifiers and relationships along.
        if isRefilled { drawing.update(path + ["spPr"]) { $0.replace(Self.fills, with: nil) } }
        if isRewritten { drawing.update(path + ["txbx", "txbxContent"]) { $0.children = [] } }
        drawing = emitSource(drawing, of: source, part: part)

        if let properties = newBox.firstChild(localName: "spPr") {
            drawing.update(path + ["spPr"]) { Self.patchProperties(&$0, from: old, to: shape, new: properties) }
        }
        if let body = newBox.firstChild(localName: "bodyPr") {
            drawing.update(path + ["bodyPr"]) { Self.patchBody(&$0, from: old, to: shape, new: body) }
        }
        if isRewritten {
            let text = SwiftOfficeCore.XMLElement("w:txbxContent", elements: try textBoxContent(shape, part: part))
            if box.child(["txbx", "txbxContent"]) != nil {
                drawing.update(path + ["txbx", "txbxContent"]) { $0.children = text.children }
            } else {
                let holder = SwiftOfficeCore.XMLElement("wps:txbx", elements: [text])
                drawing.update(path) { $0.replace(["txbx"], with: holder, behind: ["cNvPr", "cNvSpPr", "cNvCnPr", "spPr", "style"]) }
            }
        }
        Self.patchFrame(of: &drawing, from: old, to: shape, new: newFrame)
        return [drawing]
    }

    /// The source of a picture of which only size, description or place changed, with its crop, effects and link.
    mutating func patchedSource(of image: WordImage, part: String) -> [SwiftOfficeCore.XMLElement]? {
        guard let source = image.source.value, isReusable(source), source.core.count == 1,
              let drawing = source.drawing(isInPlace: image.isInPlace(of: source.original)),
              source.original.image == image.image else { return nil }
        return patched(drawing, of: source, to: image, polygon: image.preservedWrapPolygon, part: part).map { [$0] }
    }

    /// The source of a chart, with its data changed in the chart part.
    mutating func patchedSource(of chart: WordChart, part: String) throws(OfficeError) -> [SwiftOfficeCore.XMLElement]? {
        guard let source = chart.source.value, isReusable(source), source.core.count == 1, let chartPart = ownPart(of: chart),
              let drawing = source.drawing(isInPlace: chart.isInPlace(of: source.original)) else { return nil }
        try package.updateChart(chartPart, to: chart.chart, at: chartPart.path, limits: limits)
        protectPartAndDependencies(chartPart.path)
        return patched(drawing, of: source, to: chart, polygon: chart.preservedWrapPolygon, part: part).map { [$0] }
    }

    /// The drawing that applications show instead of the picture in the model, with the same changes.
    mutating func patchedAlternative(to image: WordImage, part: String) -> SwiftOfficeCore.XMLElement? {
        guard let source = image.source.value, isReusable(source), source.isFallback,
              source.original.image == image.image else { return nil }
        return source.preferredDrawing.flatMap {
            patched($0, of: source, to: image, polygon: image.preservedWrapPolygon, part: part)
        }
    }

    private mutating func patched<Drawing: WordPlacedDrawing>(
        _ drawing: SwiftOfficeCore.XMLElement, of source: WordSource<Drawing>, to image: Drawing,
        polygon: SwiftOfficeCore.XMLElement?, part: String
    ) -> SwiftOfficeCore.XMLElement? {
        func resized(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
            var copy = element
            if copy.localName == "ext" { Self.resize(&copy, from: source.original, to: image) }
            copy.children = copy.children.map { child in
                if case .element(let inner) = child { .element(resized(inner)) } else { child }
            }
            return copy
        }
        let new = drawingContainer(WordDrawingPlacementSpec(
            width: image.width,
            height: image.height,
            altText: image.altText,
            namePrefix: "Picture",
            placement: image.placement,
            horizontalAnchor: image.horizontalAnchor,
            verticalAnchor: image.verticalAnchor,
            preservedWrapPolygon: polygon,
            cNvGraphicFramePr: SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr"),
            graphicDataURI: WordNamespaces.pic,
            graphicPayload: SwiftOfficeCore.XMLElement("pic:pic")
        ))
        guard let newFrame = new.elementChildren.first else { return nil }
        var patched = emitSource(resized(drawing), of: source, part: part)
        Self.patchFrame(of: &patched, from: source.original, to: image, new: newFrame)
        return patched
    }

    /// A drawing in its run, which keeps formatting and wrapper. The wrapper's fallback shows the drawing as it was
    /// read, so it goes when the drawing was edited.
    mutating func drawingRun<Model>(
        _ unedited: [SwiftOfficeCore.XMLElement]?,
        edited: [SwiftOfficeCore.XMLElement]?,
        alternative: SwiftOfficeCore.XMLElement? = nil,
        source: WordSource<Model>?,
        part: String
    ) -> SwiftOfficeCore.XMLElement {
        let elements = unedited ?? edited ?? []
        guard let source, isReusable(source), var run = source.run, elements.count == 1 else {
            return SwiftOfficeCore.XMLElement("w:r", elements: elements)
        }
        if isCopied(source) { run = WordRevisionMarkup.withoutTrackedProperties(run) }
        if unedited != nil { return emitSource(run, of: source, part: part) }
        var (first, fallback): (SwiftOfficeCore.XMLElement, SwiftOfficeCore.XMLElement?) = (elements[0], nil)
        if source.isFallback {
            if let alternative {
                (first, fallback) = (alternative, elements[0])
            } else {
                // Without the drawing that it stands in for, it is a drawing like others.
                run.children.removeAll { if case .element(let child) = $0 { child.localName != "rPr" } else { true } }
                run.children.append(.element(SwiftOfficeCore.XMLElement("w:drawing")))
            }
        }
        func putting(
            _ first: SwiftOfficeCore.XMLElement, _ fallback: SwiftOfficeCore.XMLElement?, in element: SwiftOfficeCore.XMLElement
        ) -> SwiftOfficeCore.XMLElement {
            var copy = element
            copy.children = element.children.compactMap { child in
                guard case .element(let inner) = child else { return child }
                return switch inner.localName {
                case "drawing": .element(first)
                case "Fallback": fallback.map { .element(putting($0, nil, in: inner)) }
                default: .element(putting(first, fallback, in: inner))
                }
            }
            return copy
        }
        // The new drawings already have the identifiers and relationships of this part; the old ones must not take any.
        let empty = SwiftOfficeCore.XMLElement("w:drawing")
        let holder = emitSource(putting(empty, fallback == nil ? nil : empty, in: run), of: source, part: part)
        return putting(first, fallback, in: holder)
    }

    private static func resize(
        _ extent: inout SwiftOfficeCore.XMLElement, from old: some WordPlacedDrawing, to drawn: some WordPlacedDrawing
    ) {
        func emu(_ points: Double) -> String { String(max(0, WordXML.integer(points * WordXML.emuPerPoint))) }
        if old.width != drawn.width, extent[attribute: "cx"] != nil { extent[attribute: "cx"] = emu(drawn.width) }
        if old.height != drawn.height, extent[attribute: "cy"] != nil { extent[attribute: "cy"] = emu(drawn.height) }
    }

    private static func patchProperties(
        _ properties: inout SwiftOfficeCore.XMLElement, from old: WordShape, to shape: WordShape, new: SwiftOfficeCore.XMLElement
    ) {
        if old.geometry != shape.geometry || old.customGeometry != shape.customGeometry {
            properties.replace(geometries, with: new.firstChild(in: geometries), behind: ["xfrm"])
        }
        if old.fillColor != shape.fillColor || old.fillImage != shape.fillImage {
            properties.replace(fills, with: new.firstChild(in: fills), behind: geometries.union(["xfrm"]))
        }
        if old.rotation != shape.rotation, properties.firstChild(localName: "xfrm") == nil {
            properties.replace(["xfrm"], with: new.firstChild(localName: "xfrm"))
        }
        properties.update(["xfrm"]) { transform in
            if old.rotation != shape.rotation {
                transform[attribute: "rot"] = new.firstChild(localName: "xfrm")?[attribute: "rot"]
            }
            transform.update(["ext"]) { resize(&$0, from: old, to: shape) }
        }
        if let line = new.firstChild(localName: "ln") { patchLine(in: &properties, from: old, to: shape, new: line) }
    }

    private static func patchLine(
        in properties: inout SwiftOfficeCore.XMLElement, from old: WordShape, to shape: WordShape, new: SwiftOfficeCore.XMLElement
    ) {
        func isDrawn(_ shape: WordShape) -> Bool { shape.strokeColor != nil && shape.strokeWidth > 0 }
        let isRecolored = old.strokeColor != shape.strokeColor || isDrawn(old) != isDrawn(shape)
        guard isRecolored || old.strokeWidth != shape.strokeWidth || old.isDashed != shape.isDashed else { return }
        if properties.firstChild(localName: "ln") == nil {
            let earlier = geometries.union(fills).union(["xfrm"])
            properties.replace(["ln"], with: SwiftOfficeCore.XMLElement("a:ln"), behind: earlier)
        }
        properties.update(["ln"]) { line in
            if old.strokeWidth != shape.strokeWidth, let width = new[attribute: "w"] { line[attribute: "w"] = width }
            if isRecolored { line.replace(fills, with: new.firstChild(in: fills)) }
            if old.isDashed != shape.isDashed {
                line.replace(["prstDash", "custDash"], with: new.firstChild(localName: "prstDash"), behind: fills)
            }
        }
    }

    private static func patchBody(
        _ body: inout SwiftOfficeCore.XMLElement, from old: WordShape, to shape: WordShape, new: SwiftOfficeCore.XMLElement
    ) {
        let changes = [
            ("anchor", old.verticalAlignment != shape.verticalAlignment),
            ("lIns", old.padding.left != shape.padding.left), ("tIns", old.padding.top != shape.padding.top),
            ("rIns", old.padding.right != shape.padding.right), ("bIns", old.padding.bottom != shape.padding.bottom)
        ]
        for (name, isChanged) in changes where isChanged { body[attribute: name] = new[attribute: name] }
    }

    /// Changes the frame of a drawing: its size, description, position and how text flows around it.
    private static func patchFrame(
        of drawing: inout SwiftOfficeCore.XMLElement,
        from old: some WordPlacedDrawing,
        to drawn: some WordPlacedDrawing,
        new: SwiftOfficeCore.XMLElement
    ) {
        guard var frame = drawing.firstChild(in: ["inline", "anchor"]) else { return }
        let name = frame.localName
        if name != new.localName {
            // A drawing in the line has another frame than one beside the text.
            let kept = frame.elementChildren.filter { ["docPr", "cNvGraphicFramePr", "graphic"].contains($0.localName) }
            frame = new
            for child in kept { frame.replace([child.localName], with: child) }
        } else if case .floating(let oldX, let oldY, let oldWrap) = old.placement,
                  case .floating(let newX, let newY, let newWrap) = drawn.placement {
            if oldX != newX || old.horizontalAnchor != drawn.horizontalAnchor {
                frame.replace(["positionH"], with: new.firstChild(localName: "positionH"), behind: ["simplePos"])
            }
            if oldY != newY || old.verticalAnchor != drawn.verticalAnchor {
                frame.replace(["positionV"], with: new.firstChild(localName: "positionV"), behind: ["simplePos", "positionH"])
            }
            if oldWrap != newWrap {
                frame.replace(wraps, with: new.firstChild(in: wraps), behind: ["extent", "effectExtent"])
                frame[attribute: "behindDoc"] = new[attribute: "behindDoc"]
            }
        }
        frame.update(["extent"]) { resize(&$0, from: old, to: drawn) }
        // Word prefers a size in percent of the page, which would undo the change.
        if old.width != drawn.width { frame.replace(["sizeRelH"], with: nil) }
        if old.height != drawn.height { frame.replace(["sizeRelV"], with: nil) }
        if !old.altText.isExactly(drawn.altText) {
            frame.update(["docPr"]) { properties in
                properties[attribute: "descr"] = drawn.altText
                if drawn.altText == nil { properties[attribute: "title"] = nil }
            }
        }
        drawing.replace([name], with: frame)
    }
}
