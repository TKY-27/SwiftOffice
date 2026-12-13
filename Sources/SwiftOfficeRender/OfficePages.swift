import Foundation
import SwiftOfficeCore

/// A fixed-layout page in points, shared by word processing, spreadsheets and presentations.
public struct OfficePage: Sendable, Hashable, Codable {
    public var size: SlideSize
    public var elements: [SlideElement]
    public var theme: Theme
    package var pageID: SlideID?

    private enum CodingKeys: String, CodingKey {
        case size, elements, theme
    }

    public init(size: SlideSize, elements: [SlideElement], theme: Theme = .office) {
        self.size = size
        self.elements = elements
        self.theme = theme
        self.pageID = nil
    }

    package init(size: SlideSize, elements: [SlideElement], theme: Theme = .office, pageID: SlideID?) {
        self.size = size
        self.elements = elements
        self.theme = theme
        self.pageID = pageID
    }

    public static func == (lhs: OfficePage, rhs: OfficePage) -> Bool {
        lhs.size == rhs.size && lhs.elements == rhs.elements && lhs.theme == rhs.theme
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(size)
        hasher.combine(elements)
        hasher.combine(theme)
    }

    func drawingElements() throws -> [SlideElement] {
        guard size.width > .zero, size.height > .zero else { throw OfficeExportError.invalidPageSize }
        let frame = SlideFrame(origin: .zero, size: size)
        let background = AutoShape(.rectangle, frame: frame, fill: .scheme(.bg1))
        return [.shape(background)] + (try VisualElements.expand(elements, theme: theme))
    }

    func svg(idPrefix: String) throws -> String {
        try SVGDrawing(theme: theme).render(drawingElements(), size: size, idPrefix: idPrefix)
    }

    public func export(_ format: OfficeExportFormat) throws -> Data {
        try OfficePages([self]).export(format)
    }

    /// Pure-Swift anti-aliased RGBA software rasterizer for Linux, Windows, WASI, and headless tests.
    public func softwareRasterize(scale: Double = 2.0) throws -> SoftwareCanvas {
        guard scale.isFinite, scale > 0 else { throw OfficeExportError.invalidImageSize }
        let elementsToDraw = try drawingElements()
        let pixelWidth = max(1, Int((size.width.points * scale).rounded()))
        let pixelHeight = max(1, Int((size.height.points * scale).rounded()))
        var canvas = try SoftwareCanvas(width: pixelWidth, height: pixelHeight, background: .white)
        canvas.scaleBy(x: scale, y: scale)
        SoftwarePagePainter(theme: theme).paint(elementsToDraw, into: &canvas)
        return canvas
    }

    /// Encodes this page to PNG using the pure-Swift `SoftwareCanvas` rasterizer.
    public func softwarePNGData(scale: Double = 2.0) throws -> Data {
        let canvas = try softwareRasterize(scale: scale)
        let dpi = 72.0 * scale
        return try canvas.exportPNG(dpiX: dpi, dpiY: dpi)
    }

    /// Encodes this page to baseline JPEG using the pure-Swift `SoftwareCanvas` rasterizer.
    public func softwareJPEGData(scale: Double = 2.0, quality: Double = 0.9) throws -> Data {
        guard (0...1).contains(quality) else { throw OfficeExportError.invalidQuality }
        let canvas = try softwareRasterize(scale: scale)
        let dpi = max(1, Int((72.0 * scale).rounded()))
        return try canvas.exportJPEG(quality: quality, dpiX: dpi, dpiY: dpi)
    }
}

private struct SoftwarePagePainter {
    let theme: Theme

    func paint(_ elements: [SlideElement], into canvas: inout SoftwareCanvas) {
        for element in elements {
            switch element {
            case .shape(let shape):
                paintShape(shape, into: &canvas)
            case .textBox(let box):
                paintTextBox(box, into: &canvas)
            case .connector(let conn):
                paintConnector(conn, into: &canvas)
            case .picture(let pic):
                paintPicture(pic, into: &canvas)
            case .group(let grp):
                paintGroup(grp, into: &canvas)
            case .table, .chart, .preserved:
                break
            }
        }
    }

    private func resolveCanvasColor(_ slideColor: SlideColor) -> CanvasRGBA {
        let rgba = theme.resolveRGBA(slideColor)
        return CanvasRGBA(
            r: UInt8((min(1, max(0, rgba.red)) * 255).rounded()),
            g: UInt8((min(1, max(0, rgba.green)) * 255).rounded()),
            b: UInt8((min(1, max(0, rgba.blue)) * 255).rounded()),
            a: UInt8((min(1, max(0, rgba.alpha)) * 255).rounded())
        )
    }

    private func applyFill(_ fill: FillStyle, rect: CanvasRect, isEllipse: Bool, into canvas: inout SoftwareCanvas) {
        let color: CanvasRGBA? = switch fill {
        case .none: nil
        case .solid(let sc): resolveCanvasColor(sc)
        case .linearGradient(let stops, _), .radialGradient(let stops, _, _):
            stops.first.map { resolveCanvasColor($0.color) }
        case .picture(let asset, let crop):
            drawAsset(asset, rect: rect, crop: crop, opacity: 1.0, into: &canvas)
        }
        guard let color else { return }
        if isEllipse {
            canvas.fillPolygon(ellipsePoints(in: rect), color: color)
        } else {
            canvas.fillRect(rect, color: color)
        }
    }

    private func drawAsset(
        _ asset: ImageAsset,
        rect: CanvasRect,
        crop: ImageCrop,
        opacity: Double,
        into canvas: inout SoftwareCanvas
    ) -> CanvasRGBA? {
        if MetafileDecoder.isEMF(asset.data) || MetafileDecoder.isWMF(asset.data),
           let cmds = try? MetafileDecoder.decode(
               asset.data,
               targetWidthPt: rect.width,
               targetHeightPt: rect.height
           ) {
            canvas.saveState()
            canvas.translateBy(x: rect.x, y: rect.y)
            canvas.drawMetafile(cmds, opacity: opacity)
            canvas.restoreState()
        } else if let decoded = try? JPEGCodec.decodeToRGBA(asset.data) {
            canvas.drawRGBAImage(
                decoded,
                in: rect,
                cropTop: crop.topPercent / 100.0,
                cropLeft: crop.leadingPercent / 100.0,
                cropBottom: crop.bottomPercent / 100.0,
                cropRight: crop.trailingPercent / 100.0,
                opacity: opacity
            )
        }
        return nil
    }

    private func ellipsePoints(in rect: CanvasRect) -> [CanvasPoint] {
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        return (0..<48).map { idx in
            let theta = (Double(idx) / 48.0) * 2.0 * .pi
            return CanvasPoint(x: rect.midX + cos(theta) * rx, y: rect.midY + sin(theta) * ry)
        }
    }

    private func paintShape(_ shape: AutoShape, into canvas: inout SoftwareCanvas) {
        let rect = CanvasRect(
            x: shape.frame.x.points,
            y: shape.frame.y.points,
            width: max(0, shape.frame.width.points),
            height: max(0, shape.frame.height.points)
        )
        canvas.saveState()
        if shape.rotation != .zero {
            canvas.translateBy(x: rect.midX, y: rect.midY)
            canvas.rotate(byDegrees: shape.rotation.degrees)
            canvas.translateBy(x: -rect.midX, y: -rect.midY)
        }
        let isEllipse = shape.geometry == .ellipse
        applyFill(shape.fill, rect: rect, isEllipse: isEllipse, into: &canvas)
        if let stroke = shape.stroke {
            let st = CanvasStrokeStyle(width: max(0.5, stroke.width.points))
            let col = resolveCanvasColor(stroke.color)
            if isEllipse {
                canvas.strokePolyline(ellipsePoints(in: rect), closed: true, color: col, style: st)
            } else {
                canvas.strokeRect(rect, color: col, style: st)
            }
        }
        if let body = shape.text {
            let txt = body.plainText
            if !txt.isEmpty {
                canvas.drawText(txt, at: CanvasPoint(x: rect.x + 4, y: rect.y + 4), fontSize: 12, color: .black)
            }
        }
        canvas.restoreState()
    }

    private func paintTextBox(_ box: TextBox, into canvas: inout SoftwareCanvas) {
        let rect = CanvasRect(
            x: box.frame.x.points,
            y: box.frame.y.points,
            width: max(0, box.frame.width.points),
            height: max(0, box.frame.height.points)
        )
        canvas.saveState()
        if box.rotation != .zero {
            canvas.translateBy(x: rect.midX, y: rect.midY)
            canvas.rotate(byDegrees: box.rotation.degrees)
            canvas.translateBy(x: -rect.midX, y: -rect.midY)
        }
        applyFill(box.fill, rect: rect, isEllipse: false, into: &canvas)
        if let stroke = box.stroke {
            let st = CanvasStrokeStyle(width: max(0.5, stroke.width.points))
            canvas.strokeRect(rect, color: resolveCanvasColor(stroke.color), style: st)
        }
        let txt = box.text.plainText
        if !txt.isEmpty {
            canvas.drawText(txt, at: CanvasPoint(x: rect.x + 3, y: rect.y + 3), fontSize: 12, color: .black)
        }
        canvas.restoreState()
    }

    private func paintConnector(_ conn: Connector, into canvas: inout SoftwareCanvas) {
        let fx = conn.frame.x.points
        let fy = conn.frame.y.points
        let fw = max(0, conn.frame.width.points)
        let fh = max(0, conn.frame.height.points)
        let x0 = conn.isFlippedHorizontally ? (fx + fw) : fx
        let y0 = conn.isFlippedVertically ? (fy + fh) : fy
        let x1 = conn.isFlippedHorizontally ? fx : (fx + fw)
        let y1 = conn.isFlippedVertically ? fy : (fy + fh)
        let st = CanvasStrokeStyle(width: max(0.5, conn.stroke.width.points))
        canvas.strokePolyline(
            [CanvasPoint(x: x0, y: y0), CanvasPoint(x: x1, y: y1)],
            closed: false,
            color: resolveCanvasColor(conn.stroke.color),
            style: st
        )
    }

    private func paintPicture(_ pic: Picture, into canvas: inout SoftwareCanvas) {
        let rect = CanvasRect(
            x: pic.frame.x.points,
            y: pic.frame.y.points,
            width: max(0, pic.frame.width.points),
            height: max(0, pic.frame.height.points)
        )
        guard rect.width > 0, rect.height > 0 else { return }
        _ = drawAsset(pic.image, rect: rect, crop: pic.crop, opacity: pic.opacityPercent / 100.0, into: &canvas)
    }

    private func paintGroup(_ grp: ShapeGroup, into canvas: inout SoftwareCanvas) {
        let outer = grp.frame
        let child = grp.childCoordinateFrame ?? outer
        let sx = child.width.points > 0 ? outer.width.points / child.width.points : 1.0
        let sy = child.height.points > 0 ? outer.height.points / child.height.points : 1.0
        canvas.saveState()
        canvas.translateBy(x: outer.x.points, y: outer.y.points)
        canvas.scaleBy(x: sx, y: sy)
        canvas.translateBy(x: -child.x.points, y: -child.y.points)
        paint(grp.elements, into: &canvas)
        canvas.restoreState()
    }
}

/// An ordered, reusable page layout. Generate page images on demand.
public struct OfficePages: Sendable {
    public let count: Int
    private let provider: @Sendable (Int) throws -> OfficePage

    public init(_ pages: [OfficePage]) {
        count = pages.count
        provider = { pages[$0] }
    }

    package init(count: Int, provider: @escaping @Sendable (Int) throws -> OfficePage) {
        self.count = count
        self.provider = provider
    }

    public func page(at index: Int) throws -> OfficePage {
        guard (0..<count).contains(index) else { throw OfficeExportError.pageOutOfRange(index) }
        return try provider(index)
    }

    /// Export the visual layout. Use the original model for semantic text or JSON.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        guard count > 0 else { throw OfficeExportError.emptyDocument }
        switch format {
        case .html:
            var html = """
            <!doctype html>
            <html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <title>Pages</title>
            <style>body{margin:0}svg{width:100%;height:auto;display:block}section{break-inside:avoid}section+section{break-before:page}</style>
            </head><body>
            """
            for i in 0..<count {
                html += "<section aria-label=\"Page \(i + 1)\">"
                html += try page(at: i).svg(idPrefix: "page\(i + 1)")
                html += "</section>"
            }
            return Data((html + "</body></html>").utf8)
        case .svg:
            guard count == 1 else { throw OfficeExportError.singlePageRequired }
            return Data(try page(at: 0).svg(idPrefix: "page1").utf8)
        case .pdf:
            #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
            return try pdfData()
            #else
            let resolvedPages = try (0..<count).map { try page(at: $0) }
            return try PDFDrawing.render(resolvedPages)
            #endif
        case .png(let scale):
            guard count == 1 else { throw OfficeExportError.singlePageRequired }
            #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
            return try page(at: 0).imageData(format: .png(scale: scale))
            #else
            return try page(at: 0).softwarePNGData(scale: scale)
            #endif
        case .jpeg(let scale, let quality):
            guard count == 1 else { throw OfficeExportError.singlePageRequired }
            guard (0...1).contains(quality) else { throw OfficeExportError.invalidQuality }
            #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
            return try page(at: 0).imageData(format: .jpeg(scale: scale, quality: quality))
            #else
            return try page(at: 0).softwareJPEGData(scale: scale, quality: quality)
            #endif
        case .markdown, .plainText, .json:
            throw OfficeExportError.unsupportedFormat
        }
    }

    /// Save one file per page. Never replace an existing file.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try OfficeExportFormat.writePages(count: count, format: format, directory: directory, prefix: "page") {
            try page(at: $0).export(format)
        }
    }
}

extension OfficeExportFormat {
    package static func writePages(
        count: Int, format: Self, directory: URL, prefix: String, data: (Int) throws -> Data
    ) throws -> [URL] {
        guard directory.isFileURL else { throw OfficeExportError.localDirectoryRequired }
        guard count > 0 else { throw OfficeExportError.emptyDocument }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try (0..<count).map { index in
            let name = prefix + String(format: "-%04d", index + 1) + "." + format.fileExtension
            let url = directory.appendingPathComponent(name)
            try data(index).write(to: url, options: .withoutOverwriting)
            return url
        }
    }
}
