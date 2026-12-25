import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// A picture, chart or shape on a sheet. It starts in the cell `from` and has a `size` or ends in the cell `to`.
struct SheetObject {
    enum Content {
        case drawing(WorksheetDrawing)
        /// `xdr:sp`, `xdr:cxnSp` or `xdr:grpSp` with the links of its anchor.
        case shape(SwiftOfficeCore.XMLElement, links: [PreservedPartRelationship])
    }

    let from: CellAddress
    let fromOffset: OfficePoint
    let to: CellAddress?
    let toOffset: OfficePoint
    let size: OfficeSize?
    let content: Content

    init(_ drawing: WorksheetDrawing) {
        (from, fromOffset, to, toOffset) = (drawing.from, drawing.fromOffset, drawing.to, drawing.toOffset)
        (size, content) = (drawing.size, .drawing(drawing))
    }

    /// A shape that the sheet shows and prints; `nil` for controls and everything else that is only kept.
    init?(_ anchor: PreservedDrawingAnchor) {
        let element = MarkupCompatibility.unwrap(anchor.element).first ?? anchor.element
        let shapes = element.elementChildren.filter { ["sp", "cxnSp", "grpSp"].contains($0.localName) }
        let prints = element.firstChild(localName: "clientData")?[attribute: "fPrintsWithSheet"]
        guard let shape = shapes.first, prints.map(SpreadsheetXML.flag) != false,
              !SpreadsheetXML.flag(shape.drawingProperties?[attribute: "hidden"]),
              let place = try? Worksheet.parseAnchorPlacement(element) else { return nil }
        (from, fromOffset, size) = (place.start.0, place.start.1, place.size)
        (to, toOffset) = (place.end?.0, place.end?.1 ?? .zero)
        content = .shape(shape, links: anchor.relationships)
    }

    func width(_ positions: [Int: Double], zoom: Double = 1) -> Double {
        if let size { return size.width.points * zoom }
        guard let to, let first = positions[from.column], let last = positions[to.column] else { return 0 }
        return last - first + (toOffset.x.points - fromOffset.x.points) * zoom
    }

    func height(_ positions: [Int: Double], zoom: Double = 1) -> Double {
        if let size { return size.height.points * zoom }
        guard let to, let first = positions[from.row], let last = positions[to.row] else { return 0 }
        return last - first + (toOffset.y.points - fromOffset.y.points) * zoom
    }
}

// MARK: - Pages of Objects

extension SheetAxis {
    /// The axis with a place for every row or column under `stretches`, so that a page can end between any two of them.
    func covering(_ stretches: [(first: Int, length: Double)], isPrinted: (Int) -> Bool) -> SheetAxis {
        var covered: Set<Int> = []
        // shortcut: what lies behind so many rows or columns is cut off; only broken files have objects of this size.
        var budget = 100_000
        for stretch in stretches {
            var (index, rest) = (stretch.first, stretch.length)
            while rest > 0.5, budget > 0, index <= CellAddress.maxRow {
                if spans[index] == nil, isPrinted(index) { covered.insert(index) }
                rest -= size(of: index)
                index += 1
                budget -= 1
            }
        }
        return covered.isEmpty ? self : adding(covered)
    }
}

extension SheetAxis.Bands {
    /// The pages that show a part of a stretch of the axis, with its offset from the start of the page. The offset is
    /// negative where the stretch began on an earlier page.
    func parts(from start: Double, length: Double) -> [(page: Int, offset: Double)] {
        // Pages are in order, so the first one that ends behind `start` can be searched for.
        var (low, high) = (0, pages.count)
        while low < high {
            let middle = (low + high) / 2
            if pages[middle].end > start + 0.5 { high = middle } else { low = middle + 1 }
        }
        return pages[low...].indices.prefix { pages[$0].origin < start + length - 0.5 }.map {
            ($0, start - pages[$0].origin + pages[$0].start)
        }
    }
}

extension SheetAxis.Page {
    /// Where its content ends on the axis.
    var end: Double { origin + length - start }
}

extension SheetLayout {
    /// The part of an object that stands on one page.
    struct ObjectPart {
        let object: Int
        let tile: Tile
        /// Place of the whole object from the corner of the cells.
        let x: Double
        let y: Double
    }

    /// Pictures and charts, with the shapes above them.
    func printedObjects() -> [SheetObject] {
        // The order in which they lie on each other is only known within both groups.
        let objects = sheet.drawings.map(SheetObject.init) + sheet.preservedDrawingAnchors.compactMap(SheetObject.init)
        guard !printArea.isEmpty else { return objects }
        return objects.filter { object in
            let end = object.to ?? object.from
            return printArea.contains { area in
                object.from.row <= area.end.row && end.row >= area.start.row
                    && object.from.column <= area.end.column && end.column >= area.start.column
            }
        }
    }

    /// Which pages the objects stand on. An object that crosses the end of a page goes on on the next one.
    func parts(
        of objects: [SheetObject], columns: SheetAxis, rows: SheetAxis, horizontal: SheetAxis.Bands, vertical: SheetAxis.Bands,
        zoom: Double
    ) -> [ObjectPart] {
        var result: [ObjectPart] = []
        for (index, object) in objects.enumerated() where result.count <= Self.maxAdditions {
            let x = (columns.positions[object.from.column] ?? 0) + object.fromOffset.x.points * zoom
            let y = (rows.positions[object.from.row] ?? 0) + object.fromOffset.y.points * zoom
            let across = horizontal.parts(from: x, length: object.width(columns.positions, zoom: zoom))
            for down in vertical.parts(from: y, length: object.height(rows.positions, zoom: zoom)) where result.count <= Self.maxAdditions {
                result += across.map {
                    ObjectPart(object: index, tile: Tile(row: down.page, column: $0.page), x: $0.offset, y: down.offset)
                }
            }
        }
        return result
    }

    func appendObjectElements(in grid: Grid, references: WorksheetReferences, into tiles: inout [Tile: [PageElement]]) throws {
        var charts: [Int: (OfficeChart, SwiftOfficeCore.XMLElement?)] = [:]
        let theme = formatScheme()
        for part in grid.parts {
            let object = grid.objects[part.object]
            let corner = corner(of: part.tile, in: grid)
            let frame = OfficeFrame.pt(
                x: corner.x + part.x, y: corner.y + part.y,
                width: object.width(grid.columns.positions, zoom: grid.zoom), height: object.height(grid.rows.positions, zoom: grid.zoom)
            )
            func append(_ element: PageElement) {
                tiles[part.tile, default: []].append(cut(element, to: part.tile, corner: corner, in: grid))
            }
            switch object.content {
            case .drawing(let drawing):
                switch drawing.content {
                case .picture(let asset):
                    append(.picture(Picture(
                        asset, frame: frame, placement: .stretch, crop: drawing.crop, name: drawing.name, altText: drawing.altText
                    )))
                case .chart(let snapshot):
                    let (chart, xml) = try charts[part.object] ?? {
                        let xml = try references.chartXML(for: drawing, on: sheet)
                        return (try xml.flatMap { try references.chart($0, on: sheet, rendering: true) } ?? snapshot, xml)
                    }()
                    charts[part.object] = (chart, xml)
                    xml.flatMap { SheetShapeReader.area(of: $0, frame: frame, zoom: grid.zoom) }.map(append)
                    var scaled = chart.colored(byStyleOf: xml)
                    scaled.look.zoom = grid.zoom
                    append(.chart(ChartElement(
                        scaled, frame: frame, name: drawing.name, altText: drawing.altText
                    )))
                }
            case .shape(let shape, let links):
                let reader = SheetShapeReader(zoom: grid.zoom, links: links, package: package, limits: limits, theme: theme)
                reader.element(shape, frame: frame).map(append)
            }
        }
    }

    /// Fills and lines of the theme of the workbook.
    private func formatScheme() -> SwiftOfficeCore.XMLElement? {
        guard let package else { return nil }
        func target(_ kind: String, from part: String) -> String? {
            package.relationships(for: part).first { !$0.isExternal && $0.type.hasSuffix("/" + kind) }
                .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
        }
        return target("officeDocument", from: "/").flatMap { target("theme", from: $0) }
            .flatMap { try? package.xmlPart($0, limits: limits) }?.root
            .firstChild(localName: "themeElements")?.firstChild(localName: "fmtScheme")
    }

    /// The element without what lies on other pages.
    private func cut(_ element: PageElement, to tile: Tile, corner: (x: Double, y: Double), in grid: Grid) -> PageElement {
        guard let frame = element.frame else { return element }
        let (columns, rows) = (grid.horizontal.pages[tile.column], grid.vertical.pages[tile.row])
        let page = OfficeFrame.pt(
            x: corner.x + columns.start, y: corner.y + rows.start, width: columns.length - columns.start, height: rows.length - rows.start
        )
        // A turned shape reaches out of its frame.
        let angle = element.sheetRotation * .pi / 180
        let (width, height) = (frame.width.points, frame.height.points)
        let reachX = (abs(width * cos(angle)) + abs(height * sin(angle)) - width) / 2
        let reachY = (abs(width * sin(angle)) + abs(height * cos(angle)) - height) / 2
        let isInside = frame.x.points - reachX > page.x.points - 0.5 && frame.maxX.points + reachX < page.maxX.points + 0.5
            && frame.y.points - reachY > page.y.points - 0.5 && frame.maxY.points + reachY < page.maxY.points + 0.5
        guard !isInside else { return element }
        var group = ShapeGroup(frame: page, elements: [element])
        group.clipsToFrame = true
        return .group(group)
    }
}

private extension PageElement {
    var sheetRotation: Double {
        switch self {
        case .shape(let shape): shape.rotation
        case .connector(let line): line.rotation
        case .group(let group): group.rotation
        default: .zero
        }
    }
}

// MARK: - Shapes

/// Turns shapes of a sheet into elements of a page.
struct SheetShapeReader: DrawingMLShapeReader {
    let zoom: Double
    let links: [PreservedPartRelationship]
    let package: OPCPackage?
    let limits: SecurityLimits
    /// Fills and lines of the theme, which styles of shapes refer to.
    let theme: SwiftOfficeCore.XMLElement?

    func element(_ node: SwiftOfficeCore.XMLElement, frame anchor: OfficeFrame, depth: Int = 0) -> PageElement? {
        let properties = node.firstChild(localName: node.localName == "grpSp" ? "grpSpPr" : "spPr")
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
        if node.localName == "grpSp" {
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

    /// What lies behind a chart: white, unless the file says something else, so that no cells show through. New charts
    /// are saved without a fill.
    static func area(of chart: SwiftOfficeCore.XMLElement, frame: OfficeFrame, zoom: Double) -> PageElement? {
        let properties = chart.firstChild(localName: "spPr")
        var stroke = properties?.firstChild(localName: "ln").flatMap { parseStroke($0, styleEl: nil) }
        if let width = stroke?.width.points { stroke?.width = .pt(width * zoom) }
        let hasFill = ["noFill", "solidFill", "gradFill", "pattFill"].contains { properties?.firstChild(localName: $0) != nil }
        let fill = hasFill ? parseFill(in: properties, styleEl: nil) : .solid(.white)
        return fill == .none && stroke == nil ? nil : .shape(AutoShape(.rectangle, frame: frame, fill: fill, stroke: stroke))
    }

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
            let properties = child.firstChild(localName: child.localName == "grpSp" ? "grpSpPr" : "spPr")
            guard ["sp", "cxnSp", "grpSp", "pic"].contains(child.localName),
                  !SpreadsheetXML.flag(child.drawingProperties?[attribute: "hidden"]) else { return nil }
            let place = Self.parseTransform(properties?.firstChild(localName: "xfrm"))
            guard child.localName == "pic" else { return element(child, frame: place.frame, depth: depth + 1) }
            return child.firstChild(localName: "blipFill").flatMap(image).map {
                .picture(Picture($0, frame: place.frame, placement: .stretch, rotation: place.rotation))
            }
        }
        return .group(ShapeGroup(
            frame: frame, childCoordinateFrame: area, elements: children, rotation: transform.rotation,
            isFlippedHorizontally: transform.flipH, isFlippedVertically: transform.flipV, name: name, altText: altText
        ))
    }

    private func pictureFill(_ fill: SwiftOfficeCore.XMLElement) -> OfficeFillStyle? {
        image(fill).map { image in
            let opacity = fill.firstChild(localName: "blip").map(Self.parseOpacity) ?? 100
            return .picture(image, crop: Self.parseCrop(of: fill), opacityPercent: opacity)
        }
    }

    private func image(_ fill: SwiftOfficeCore.XMLElement) -> ImageAsset? {
        guard let id = fill.firstChild(localName: "blip")?.attribute(localName: "embed"),
              let part = links.first(where: { $0.oldId == id && !$0.isExternal })?.part,
              let data = try? package?.partData(part, limits: limits) else { return nil }
        return ImageAsset(data: data, suggestedFileName: part.split(separator: "/").last.map(String.init))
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

private extension SwiftOfficeCore.XMLElement {
    /// `xdr:cNvPr`, which has the name of the object.
    var drawingProperties: SwiftOfficeCore.XMLElement? {
        elementChildren.first { $0.localName.hasPrefix("nv") }?.firstChild(localName: "cNvPr")
    }
}
