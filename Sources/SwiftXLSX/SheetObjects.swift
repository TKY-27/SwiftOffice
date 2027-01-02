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

    /// The shapes that the sheet shows and prints, from back to front; none for controls and what else is only kept.
    static func shapes(of anchor: PreservedDrawingAnchor) -> [SheetObject] {
        let elements = MarkupCompatibility.unwrap(anchor.element)
        return (elements.isEmpty ? [anchor.element] : elements).flatMap { element -> [SheetObject] in
            let prints = element.firstChild(localName: "clientData")?[attribute: "fPrintsWithSheet"]
            guard prints.map(SpreadsheetXML.flag) != false, let place = try? Worksheet.parseAnchorPlacement(element) else { return [] }
            let shapes = element.elementChildren.filter {
                ["sp", "cxnSp", "grpSp"].contains($0.localName) && !SpreadsheetXML.flag($0.drawingProperties?[attribute: "hidden"])
            }
            return grouped(shapes).map {
                SheetObject(shape: $0, from: place.start, to: place.end, size: place.size, links: anchor.relationships)
            }
        }
    }

    /// How many shapes an anchor has, with those in groups.
    static func shapeCount(of anchor: PreservedDrawingAnchor) -> Int {
        func count(_ element: SwiftOfficeCore.XMLElement) -> Int {
            element.elementChildren.reduce(0) { total, child in
                switch child.localName {
                case "sp", "cxnSp", "pic", "graphicFrame": total + 1
                case "grpSp": total + 1 + count(child)
                default: total
                }
            }
        }
        let elements = MarkupCompatibility.unwrap(anchor.element)
        return (elements.isEmpty ? [anchor.element] : elements).reduce(0) { $0 + count($1) }
    }

    /// Several shapes of one anchor as a group around all of them, so that each keeps its place beside the others. The
    /// schema allows only one, but not every producer knows that.
    private static func grouped(_ shapes: [SwiftOfficeCore.XMLElement]) -> [SwiftOfficeCore.XMLElement] {
        let frames = shapes.map { shape in
            let properties = shape.firstChild(localName: shape.localName == "grpSp" ? "grpSpPr" : "spPr")
            return DrawingPartReader.parseTransform(properties?.firstChild(localName: "xfrm")).frame
        }
        guard shapes.count > 1, let first = frames.first, frames.allSatisfy({ $0.width > .zero || $0.height > .zero })
        else { return shapes }
        let (left, top) = frames.dropFirst().reduce((first.x, first.y)) { (min($0.0, $1.x), min($0.1, $1.y)) }
        let (right, bottom) = frames.dropFirst().reduce((first.maxX, first.maxY)) { (max($0.0, $1.maxX), max($0.1, $1.maxY)) }
        let (x, y) = (String(left.emu), String(top.emu))
        let (width, height) = (String((right - left).emu), String((bottom - top).emu))
        let xfrm = SwiftOfficeCore.XMLElement("a:xfrm", [], elements: [
            .init("a:off", [("x", x), ("y", y)]), .init("a:ext", [("cx", width), ("cy", height)]),
            .init("a:chOff", [("x", x), ("y", y)]), .init("a:chExt", [("cx", width), ("cy", height)])
        ])
        return [.init("xdr:grpSp", [], elements: [.init("xdr:grpSpPr", [], elements: [xfrm])] + shapes)]
    }

    private init(
        shape: SwiftOfficeCore.XMLElement, from start: (CellAddress, OfficePoint), to end: (CellAddress, OfficePoint)?,
        size: OfficeSize?, links: [PreservedPartRelationship]
    ) {
        (from, fromOffset, self.size) = (start.0, start.1, size)
        (to, toOffset) = (end?.0, end?.1 ?? .zero)
        content = .shape(shape, links: links)
    }

    func width(_ axis: SheetAxis, zoom: Double = 1) -> Double {
        if let size { return size.width.points * zoom }
        guard let to else { return 0 }
        return axis.position(to.column) - axis.position(from.column) + (toOffset.x.points - fromOffset.x.points) * zoom
    }

    func height(_ axis: SheetAxis, zoom: Double = 1) -> Double {
        if let size { return size.height.points * zoom }
        guard let to else { return 0 }
        return axis.position(to.row) - axis.position(from.row) + (toOffset.y.points - fromOffset.y.points) * zoom
    }
}

// MARK: - Pages of Objects

extension SheetAxis {
    /// The axis with a place for every row or column under `stretches`, so that a page can end between any two of them.
    mutating func cover(
        _ stretches: [(first: Int, length: Double)], work: inout Int, isPrinted: (Int) -> Bool
    ) throws {
        // shortcut: what lies behind so many rows or columns is cut off; only broken files have objects of this size.
        var budget = 100_000
        for stretch in stretches {
            var (index, rest) = (stretch.first, stretch.length)
            while rest > 0.5, budget > 0, index <= CellAddress.maxRow {
                guard work > 0 else { throw OfficeError.outputTooLarge }
                work -= 1
                if spans[index] == nil, isPrinted(index) { spans[index] = index }
                rest -= size(of: index)
                index += 1
                budget -= 1
            }
        }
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
        let objects = sheet.drawings.map(SheetObject.init) + sheet.preservedDrawingAnchors.flatMap(SheetObject.shapes)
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
            let x = columns.position(object.from.column) + object.fromOffset.x.points * zoom
            let y = rows.position(object.from.row) + object.fromOffset.y.points * zoom
            let across = horizontal.parts(from: x, length: object.width(columns, zoom: zoom))
            for down in vertical.parts(from: y, length: object.height(rows, zoom: zoom)) where result.count <= Self.maxAdditions {
                result += across.map {
                    ObjectPart(object: index, tile: Tile(area: areaIndex, row: down.page, column: $0.page), x: $0.offset, y: down.offset)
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
                width: object.width(grid.columns, zoom: grid.zoom), height: object.height(grid.rows, zoom: grid.zoom)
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
                    xml.flatMap { DrawingPartReader.area(of: $0, frame: frame, zoom: grid.zoom) }.map(append)
                    var scaled = chart
                    scaled.look.zoom = grid.zoom
                    append(.chart(ChartElement(
                        scaled, frame: frame, name: drawing.name, altText: drawing.altText
                    )))
                }
            case .shape(let shape, let links):
                let reader = DrawingPartReader(zoom: grid.zoom, theme: theme) { id in
                    guard let part = links.first(where: { $0.oldId == id && !$0.isExternal })?.part,
                          let data = try? package?.partData(part, limits: limits) else { return nil }
                    return ImageAsset(data: data, suggestedFileName: part.split(separator: "/").last.map(String.init))
                }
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

extension DrawingPartReader {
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
}
