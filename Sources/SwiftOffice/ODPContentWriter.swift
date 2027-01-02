import Foundation
import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

private typealias XMLElement = SwiftOfficeCore.XMLElement

struct ODPContentWriter {
    func write(_ presentation: Presentation, report: ConversionIssues? = nil, password: String? = nil) throws(OfficeError) -> Data {
        var registry = ODFWriterRegistry(password: password, report: report)
        registry.theme = presentation.theme
        if !presentation.sections.isEmpty { registry.dropped("Slide sections") }
        let dims = ODFPageDimensions(
            widthPt: max(72, presentation.slideSize.width.points),
            heightPt: max(72, presentation.slideSize.height.points)
        )
        var pages: [XMLElement] = []
        for (idx, slide) in presentation.slides.enumerated() {
            report?.location = .slide(idx)
            if presentation.hasModernComments(on: slide) { registry.dropped("Slide comments") }
            if slide.transition != nil { registry.dropped("Slide transitions") }
            if slide.hasAnimationTiming { registry.dropped("Slide animations") }
            if slide.background != nil { registry.dropped("Slide backgrounds") }
            pages.append(try serializeSlide(slide, pageIndex: idx + 1, dims: dims, registry: &registry))
        }
        return try registry.finalizePackage(
            format: .odp,
            properties: presentation.properties,
            pageDims: dims,
            bodyChild: XMLElement(odfName: "office:presentation", [:], elements: pages)
        )
    }

    private func serializeSlide(
        _ slide: Slide,
        pageIndex: Int,
        dims: ODFPageDimensions,
        registry: inout ODFWriterRegistry
    ) throws(OfficeError) -> XMLElement {
        var nodes: [XMLElement] = []
        let contentW = max(120.0, dims.widthPt - 96.0)

        // A title or subtitle with a look of its own is an element and is written as one, in its place.
        let titleIndex = slide.elementIndex(of: .title), subtitleIndex = slide.elementIndex(of: .subtitle)
        if titleIndex == nil, let title = slide.title, !title.isEmpty {
            let tStyle = registry.internTextStyle(WordRunFormat(isBold: true, fontSize: 28))
            nodes.append(makeTextFrame(
                presClass: "title",
                place: ODFPlacement(centerX: 48 + contentW / 2, centerY: 66, width: contentW, height: 68),
                paragraphs: [XMLElement(odfName: "text:p", [:], elements: ODFXML.encodeTextSegments(title, spanStyleName: tStyle))]
            ))
        }
        if subtitleIndex == nil, let subtitle = slide.subtitle, !subtitle.isEmpty {
            let sStyle = registry.internTextStyle(WordRunFormat(fontSize: 20))
            nodes.append(makeTextFrame(
                presClass: "subtitle",
                place: ODFPlacement(centerX: 48 + contentW / 2, centerY: 132, width: contentW, height: 48),
                paragraphs: [XMLElement(odfName: "text:p", [:], elements: ODFXML.encodeTextSegments(subtitle, spanStyleName: sStyle))]
            ))
        }
        for (idx, elem) in slide.elements.enumerated() {
            let role = idx == titleIndex ? "title" : idx == subtitleIndex ? "subtitle" : nil
            let y = idx == titleIndex ? 32 : 164.0 + Double(idx) * 90.0
            nodes.append(contentsOf: try serializeElement(elem, role: role, fallbackY: y, registry: &registry))
        }
        // ODF 1.3 allows office:annotation in paragraph content, not directly under draw:page.
        for comment in slide.comments {
            let place = ODFPlacement(centerX: comment.position.x.points + 0.5, centerY: comment.position.y.points + 0.5,
                                     width: 1, height: 1)
            let paragraph = XMLElement(odfName: "text:p", [:], elements: [ODPGraphics.annotation(comment)])
            nodes.append(makeTextFrame(presClass: nil, place: place, styleName: registry.internGraphicStyle(fill: .none, stroke: nil),
                                       paragraphs: [paragraph]))
        }
        if let notes = slide.notes {
            let noteParas = serializeTextBody(notes.body, registry: &registry)
            if !noteParas.isEmpty {
                nodes.append(XMLElement(odfName: "presentation:notes", [:], elements: [
                    makeTextFrame(
                        presClass: "notes",
                        place: ODFPlacement(centerX: 298, centerY: 460, width: 500, height: 200),
                        paragraphs: noteParas
                    )
                ]))
            }
        }
        var pageAttrs: [String: String] = ["draw:name": "page\(pageIndex)", "draw:master-page-name": "Standard"]
        if slide.isHidden { pageAttrs["presentation:visibility"] = "hidden" }
        return XMLElement(odfName: "draw:page", pageAttrs, elements: nodes)
    }

    private func makeTextFrame(
        presClass: String?, place: ODFPlacement, styleName: String? = nil, paragraphs: [XMLElement]
    ) -> XMLElement {
        var attrs = place.attributes
        attrs["presentation:class"] = presClass
        attrs["draw:style-name"] = styleName
        return XMLElement(odfName: "draw:frame", attrs, elements: [
            XMLElement(odfName: "draw:text-box", [:], elements: paragraphs)
        ])
    }

    private func place(_ frame: OfficeFrame, rotation: Double = 0, fallbackY: Double) -> ODFPlacement {
        let width = frame.width > .zero ? frame.width.points : 832
        let height = frame.height > .zero ? frame.height.points : 96
        return ODFPlacement(
            centerX: (frame.width > .zero ? frame.x.points : 64) + width / 2,
            centerY: (frame.height > .zero ? frame.y.points : fallbackY) + height / 2,
            width: width, height: height, rotation: rotation
        )
    }

    private func serializeElement(
        _ element: PageElement,
        role: String? = nil,
        fallbackY: Double,
        registry: inout ODFWriterRegistry
    ) throws(OfficeError) -> [XMLElement] {
        guard !element.isHidden else { return [] }
        guard registry.depth < 64 else { registry.tooDeep = true; return [] }
        registry.depth += 1
        defer { registry.depth -= 1 }
        switch element {
        case .textBox(let box):
            if box.hyperlink != nil { registry.dropped("Slide object links") }
            return [makeTextFrame(
                presClass: role, place: place(box.frame, rotation: box.rotation, fallbackY: fallbackY),
                styleName: registry.internGraphicStyle(fill: box.fill, stroke: box.stroke),
                paragraphs: serializeTextBody(box.text, registry: &registry)
            )]

        case .shape(let shape):
            if shape.hyperlink != nil { registry.dropped("Slide object links") }
            var shapeChildren: [XMLElement] = []
            if let body = shape.text, !body.plainText.isEmpty {
                shapeChildren.append(contentsOf: serializeTextBody(body, registry: &registry))
            }
            let position = place(shape.frame, rotation: shape.rotation, fallbackY: fallbackY)
            let style = registry.internGraphicStyle(fill: shape.fill, stroke: shape.stroke)
            if let role {
                if shape.geometry != .rectangle { registry.report?.formatting("Nonrectangular slide placeholders") }
                return [makeTextFrame(presClass: role, place: position, styleName: style, paragraphs: shapeChildren)]
            }
            shapeChildren.append(ODPGraphics.geometry(shape, report: registry.report))
            var attributes = position.attributes
            attributes["draw:style-name"] = style
            return [XMLElement(odfName: "draw:custom-shape", attributes, elements: shapeChildren)]

        case .picture(let pic):
            if pic.hyperlink != nil { registry.dropped("Slide object links") }
            if pic.media != nil { registry.dropped("Audio or video playback") }
            guard !pic.image.data.isEmpty else { registry.dropped("Empty picture"); return [] }
            let attributes = place(pic.frame, rotation: pic.rotation, fallbackY: fallbackY).attributes
            return [registry.imageFrame(pic.image.data, name: pic.altText ?? pic.name, attributes: attributes)]

        case .table(let item):
            guard let table = try serializeTable(item.table) else { return [] }
            return [XMLElement(odfName: "draw:frame", place(item.frame, fallbackY: fallbackY).attributes, elements: [table])]

        case .group(let grp):
            let groupChildren = try serializeChildren(grp.placedElements, fallbackY: fallbackY, registry: &registry)
            guard !groupChildren.isEmpty else { return [] }
            return [XMLElement(odfName: "draw:g", [:], elements: groupChildren)]

        case .chart(let element):
            let place = place(element.frame, fallbackY: fallbackY)
            let frame = registry.chartFrame(
                element.chart, width: place.width, height: place.height, name: element.altText ?? element.name,
                attributes: place.attributes
            )
            return frame.map { [$0] } ?? []
        case .connector(let line):
            return [serializeLine(line, registry: &registry)]

        case .preserved(let pres):
            registry.dropped("Original embedded or unsupported slide objects")
            if pres.fallbackElements.isEmpty, !pres.undrawnText.isEmpty {
                let paragraphs = pres.undrawnText.map {
                    XMLElement(odfName: "text:p", [:], elements: ODFXML.encodeTextSegments($0, spanStyleName: nil))
                }
                return [makeTextFrame(presClass: role, place: place(pres.frame ?? .zero, fallbackY: fallbackY), paragraphs: paragraphs)]
            }
            return try serializeChildren(pres.fallbackElements, fallbackY: fallbackY, registry: &registry)
        }
    }

    private func serializeChildren(
        _ elements: [PageElement], fallbackY: Double, registry: inout ODFWriterRegistry
    ) throws(OfficeError) -> [XMLElement] {
        var nodes: [XMLElement] = []
        for (index, child) in elements.enumerated() {
            nodes += try serializeElement(child, fallbackY: fallbackY + Double(index) * 40, registry: &registry)
        }
        return nodes
    }

    private func serializeLine(_ line: Connector, registry: inout ODFWriterRegistry) -> XMLElement {
        let (start, end) = line.endpoints
        var attributes = [
            "svg:x1": ODFXML.formatOffset(start.x), "svg:y1": ODFXML.formatOffset(start.y),
            "svg:x2": ODFXML.formatOffset(end.x), "svg:y2": ODFXML.formatOffset(end.y),
            "draw:style-name": registry.internGraphicStyle(fill: .none, stroke: line.stroke)
        ]
        let isCurved = line.geometry.ooxmlName.hasPrefix("curved")
        guard isCurved || line.geometry.ooxmlName.hasPrefix("bent") else { return XMLElement(odfName: "draw:line", attributes) }
        attributes["draw:type"] = isCurved ? "curve" : "standard"
        // Required, though the ends say everything. The unit is 1/100 mm.
        let size = [abs(end.x - start.x), abs(end.y - start.y)].map { String(Int(min(1e6, $0) * 2_540 / 72)) }
        attributes["svg:viewBox"] = "0 0 " + size.joined(separator: " ")
        return XMLElement(odfName: "draw:connector", attributes)
    }

    private func serializeTable(_ table: SlideTable) throws(OfficeError) -> XMLElement? {
        let columnLimit = 1_024
        let columnCount = ResolvedTableGrid.columnCount(of: table, maxColumns: columnLimit + 1)
        guard columnCount <= columnLimit else { throw .limitExceeded("ODP table exceeds the limit of \(columnLimit) columns") }
        guard table.rows.count <= SecurityLimits.standard.maxXMLNodeCount / max(1, columnCount) else {
            throw .limitExceeded("ODP table exceeds the XML node limit")
        }
        let grid = ResolvedTableGrid(table: table, maxColumns: columnLimit)
        guard grid.rowCount > 0, grid.colCount > 0 else { return nil }
        let columnAttrs = grid.colCount > 1 ? ["table:number-columns-repeated": "\(grid.colCount)"] : [:]
        var children = [XMLElement(odfName: "table:table-column", columnAttrs)]
        for row in grid.slots {
            let cells = row.map { slot in
                switch slot {
                case .continuation: return XMLElement(odfName: "table:covered-table-cell", [:])
                case .empty: return XMLElement(odfName: "table:table-cell", [:])
                case .origin(let cell, let columnSpan, let rowSpan):
                    var attributes: [String: String] = [:]
                    if columnSpan > 1 || rowSpan > 1 {
                        attributes["table:number-columns-spanned"] = "\(columnSpan)"
                        attributes["table:number-rows-spanned"] = "\(rowSpan)"
                    }
                    let text = ODFXML.encodeTextSegments(cell.text.plainText, spanStyleName: nil)
                    let paragraph = XMLElement(odfName: "text:p", [:], elements: text)
                    return XMLElement(odfName: "table:table-cell", attributes, elements: [paragraph])
                }
            }
            children.append(XMLElement(odfName: "table:table-row", [:], elements: cells))
        }
        return XMLElement(odfName: "table:table", [:], elements: children)
    }

    private func serializeTextBody(_ body: TextBody, registry: inout ODFWriterRegistry) -> [XMLElement] {
        body.paragraphs.map { para in
            var nodes: [XMLElement] = []
            for run in para.runs {
                let text = run.plainText
                guard !text.isEmpty else { continue }
                let style = run.style
                let styleName = registry.internTextStyle(WordRunFormat(
                    isBold: style.isBold, isItalic: style.isItalic, isUnderlined: style.isUnderlined,
                    isStrikethrough: style.isStrikethrough, fontName: style.fonts.latin, eastAsianFontName: style.fonts.eastAsian,
                    fontSize: style.fontSize, color: style.color, highlightColor: style.highlightColor,
                    characterSpacing: style.characterSpacing, complexScriptFontName: style.fonts.complexScript
                ), baseline: style.baselineOffsetPercent)
                let segs = ODFXML.encodeTextSegments(text, spanStyleName: styleName)
                if case .url(let href, _) = run.hyperlink, !href.isEmpty {
                    nodes.append(XMLElement(odfName: "text:a", ["xlink:type": "simple", "xlink:href": href], elements: segs))
                } else {
                    if run.hyperlink != nil { registry.dropped("Slide navigation links") }
                    nodes.append(contentsOf: segs)
                }
            }
            let alignment: WordAlignment? = switch para.style.alignment {
            case .leading: .left
            case .center: .center
            case .trailing: .right
            case .justified, .distributed: .justified
            case nil: nil
            }
            let style = alignment.map { registry.internParagraphStyle(WordParagraph(alignment: $0), before: .auto) }
            return XMLElement(odfName: "text:p", style.map { ["text:style-name": $0] } ?? [:], elements: nodes)
        }
    }
}
