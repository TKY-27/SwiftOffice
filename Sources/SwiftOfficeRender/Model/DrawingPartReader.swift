import Foundation
import SwiftOfficeCore

/// Turns shapes of a drawing part, such as those on a sheet or the picture that a file keeps of its SmartArt, into elements
/// of a page.
package struct DrawingPartReader: DrawingMLShapeReader {
    /// The print scale of a sheet.
    let zoom: Double
    /// Fills and lines of the theme, which styles of shapes refer to.
    let theme: SwiftOfficeCore.XMLElement?
    /// The picture with a relationship ID.
    let image: (String) -> ImageAsset?

    package init(zoom: Double = 1, theme: SwiftOfficeCore.XMLElement? = nil, image: @escaping (String) -> ImageAsset?) {
        (self.zoom, self.theme, self.image) = (zoom, theme, image)
    }

    package func element(_ node: SwiftOfficeCore.XMLElement, frame anchor: OfficeFrame, depth: Int = 0) -> PageElement? {
        let properties = node.firstChild(localName: Self.isGroup(node) ? "grpSpPr" : "spPr")
        let transform = Self.parseTransform(properties?.firstChild(localName: "xfrm"))
        // The anchor of a shape that stands on its side goes around the turned shape.
        let turn = abs(transform.rotation.truncatingRemainder(dividingBy: 180))
        var frame = anchor
        if depth == 0, (45..<135).contains(turn) {
            frame.x = anchor.x + (anchor.width - anchor.height) * 0.5
            frame.y = anchor.y + (anchor.height - anchor.width) * 0.5
            (frame.width, frame.height) = (anchor.height, anchor.width)
        }
        let (name, altText) = (node.drawingProperties?[attribute: "name"], node.drawingProperties?[attribute: "descr"])
        if Self.isGroup(node) {
            return depth < 16 ? group(node, transform: transform, frame: frame, name: name, altText: altText, depth: depth) : nil
        }

        let style = node.firstChild(localName: "style")
        let geometry = properties?.firstChild(localName: "prstGeom")
        let preset = geometry?[attribute: "prst"] ?? "rect"
        let adjustments = Self.parseAdjustments(geometry?.firstChild(localName: "avLst"))
        var stroke = Self.parseStroke(properties?.firstChild(localName: "ln"), styleEl: style, theme: theme)
        if let width = stroke?.width.points { stroke?.width = .pt(width * zoom) }
        if node.localName == "cxnSp" || ["line", "straightConnector1"].contains(preset) {
            guard let stroke else { return nil }
            var line = Connector(
                frame: frame, geometry: PresetGeometry(preset), stroke: stroke, rotation: transform.rotation,
                isFlippedHorizontally: transform.flipH, isFlippedVertically: transform.flipV
            )
            (line.name, line.adjustments) = (name, adjustments)
            return .connector(line)
        }
        let picture = properties?.firstChild(localName: "blipFill").flatMap(pictureFill)
        var shape = AutoShape(
            PresetGeometry(preset),
            customGeometry: properties?.firstChild(localName: "custGeom").flatMap { try? CustomGeometry(xmlElement: $0) },
            frame: frame, fill: picture ?? Self.parseFill(in: properties, styleEl: style, theme: theme), stroke: stroke,
            text: node.firstChild(localName: "txBody").flatMap { text($0, style: style) }, rotation: transform.rotation
        )
        (shape.name, shape.altText, shape.adjustments) = (name, altText, adjustments)
        (shape.isFlippedHorizontally, shape.isFlippedVertically) = (transform.flipH, transform.flipV)
        shape.shadow = Self.parseShadow(properties?.firstChild(localName: "effectLst"))
        return .shape(shape)
    }

    private static func isGroup(_ node: SwiftOfficeCore.XMLElement) -> Bool { ["grpSp", "spTree"].contains(node.localName) }

    private func group(
        _ node: SwiftOfficeCore.XMLElement, transform: DrawingMLTransform, frame: OfficeFrame, name: String?, altText: String?, depth: Int
    ) -> PageElement {
        let xfrm = node.firstChild(localName: "grpSpPr")?.firstChild(localName: "xfrm")
        func length(_ child: String, _ attribute: String) -> Length? {
            xfrm?.firstChild(localName: child)?[attribute: attribute].flatMap(Int64.init).map(Length.init(emu:))
        }
        var area = transform.hasExplicit ? transform.frame : frame
        if let x = length("chOff", "x"), let y = length("chOff", "y"),
           let width = length("chExt", "cx"), let height = length("chExt", "cy") {
            area = OfficeFrame(x: x, y: y, width: width, height: height)
        }
        let children = node.elementChildren.compactMap { child -> PageElement? in
            let properties = child.firstChild(localName: Self.isGroup(child) ? "grpSpPr" : "spPr")
            guard ["sp", "cxnSp", "grpSp", "pic"].contains(child.localName),
                  Self.parseOptionalBool(child.drawingProperties?[attribute: "hidden"]) != true else { return nil }
            let place = Self.parseTransform(properties?.firstChild(localName: "xfrm"))
            guard child.localName == "pic" else { return element(child, frame: place.frame, depth: depth + 1) }
            return child.firstChild(localName: "blipFill").flatMap(picture).map {
                .picture(Picture($0, frame: place.frame, placement: .stretch, rotation: place.rotation))
            }
        }
        return .group(ShapeGroup(
            frame: frame, childCoordinateFrame: area, elements: children, rotation: transform.rotation,
            isFlippedHorizontally: transform.flipH, isFlippedVertically: transform.flipV, name: name, altText: altText
        ))
    }

    private func pictureFill(_ fill: SwiftOfficeCore.XMLElement) -> OfficeFillStyle? {
        picture(fill).map { image in
            let opacity = fill.firstChild(localName: "blip").map(Self.parseOpacity) ?? 100
            return .picture(image, crop: Self.parseCrop(of: fill), opacityPercent: opacity)
        }
    }

    private func picture(_ fill: SwiftOfficeCore.XMLElement) -> ImageAsset? {
        fill.firstChild(localName: "blip")?.attribute(localName: "embed").flatMap(image)
    }

    /// The text of a shape in the print scale; `nil` if there is none.
    private func text(_ element: SwiftOfficeCore.XMLElement, style: SwiftOfficeCore.XMLElement?) -> TextBody? {
        var body = Self.parseTextBody(element) { _ in nil }
        guard !body.plainText.isEmpty else { return nil }
        let color = style?.firstChild(localName: "fontRef").flatMap(DrawingMLColorReader.read) ?? .scheme(.text1)
        func scaled(_ style: TextStyle) -> TextStyle {
            var result = style
            result.fontSize = (style.fontSize ?? 11) * zoom
            result.characterSpacing = style.characterSpacing.map { $0 * zoom }
            result.color = style.color ?? color
            return result
        }
        for index in body.paragraphs.indices {
            for run in body.paragraphs[index].runs.indices {
                body.paragraphs[index].runs[run].style = scaled(body.paragraphs[index].runs[run].style)
            }
            body.paragraphs[index].endParagraphStyle = scaled(body.paragraphs[index].endParagraphStyle ?? TextStyle())
            body.paragraphs[index].style.spacingBefore = body.paragraphs[index].style.spacingBefore.map { $0 * zoom }
            body.paragraphs[index].style.spacingAfter = body.paragraphs[index].style.spacingAfter.map { $0 * zoom }
            body.paragraphs[index].style.look = body.paragraphs[index].style.look?.scaled(by: zoom)
        }
        let insets = body.insets
        body.insets = OfficeInsets(
            top: insets.top * zoom, leading: insets.leading * zoom, bottom: insets.bottom * zoom, trailing: insets.trailing * zoom
        )
        // Text that is too long for a shape runs out of it, as in Excel.
        body.autofit = .none
        return body
    }
}

extension SwiftOfficeCore.XMLElement {
    /// `cNvPr`, which has the name of the object.
    package var drawingProperties: SwiftOfficeCore.XMLElement? {
        elementChildren.first { $0.localName.hasPrefix("nv") }?.firstChild(localName: "cNvPr")
    }
}
