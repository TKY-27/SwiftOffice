import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - .odp Reader

struct ODPContentReader {
    let pictures: ODFPictures
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private static let shapeTags: Set<String> = [
        "custom-shape", "rect", "ellipse", "circle", "polygon",
        "polyline", "regular-polygon", "path", "caption", "line", "connector", "measure"
    ]

    private struct SlideAccumulator {
        let report: ConversionIssues
        var remainingCells: Int
        var comments: [SlideComment] = []
        var elements: [PageElement] = []
        var notes: TextBody?
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> Presentation {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let presRoot = ODFXML.firstChild(body, local: "presentation") else {
            throw .damaged("Missing <office:presentation> body in .odp content.xml")
        }
        var slides: [Slide] = []
        let report = ConversionIssues()
        var remainingCells = limits.maxXMLNodeCount
        for page in presRoot.elementChildren {
            let isPage = ODFXML.hasLocalName(page, "page")
            report.location = isPage ? .slide(slides.count) : nil
            ODFXML.reportOmissions(in: page, sheet: false, report: report)
            if isPage {
                guard slides.count < limits.maxSlideCount else { throw .limitExceeded("Too many ODP slides") }
                slides.append(try parseSlide(page, report: report, remainingCells: &remainingCells))
            }
        }
        let master = ODFXML.firstChild(presRoot, local: "page").flatMap {
            ODFXML.attr($0, "draw:master-page-name", local: "master-page-name")
        }
        // PowerPoint takes 1 to 56 inches.
        let size = pkg.pageLayouts.page(of: master).map { page in
            OfficeSize.pt(width: max(72, page.width), height: max(72, page.height))
        }
        var deck = Presentation(slideSize: size ?? .widescreen16x9, properties: pkg.properties, slides: slides)
        deck.importIssues = report.issues
        return deck
    }

    private func parseSlide(_ pageElem: XMLElement, report: ConversionIssues, remainingCells: inout Int) throws(OfficeError) -> Slide {
        var acc = SlideAccumulator(report: report, remainingCells: remainingCells)
        try parseSlideChildren(in: pageElem, acc: &acc)
        remainingCells = acc.remainingCells
        var slide = Slide(
            layout: .titleAndContent,
            elements: acc.elements,
            notes: acc.notes.map { SpeakerNotes($0) }, comments: acc.comments
        )
        if ODFXML.attr(pageElem, "presentation:visibility", local: "visibility")?.lowercased() == "hidden" {
            slide.isHidden = true
        }
        return slide
    }

    private func parseSlideChildren(
        in container: XMLElement,
        acc: inout SlideAccumulator
    ) throws(OfficeError) {
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "notes" {
                acc.notes = parseNotesContainer(child)
            } else if local == "annotation" {
                acc.comments.append(ODPGraphics.comment(child))
            } else if local == "frame" {
                try parseFrame(child, acc: &acc)
            } else if local == "table" {
                try appendTableElement(child, frame: ODFPlacement(child).frame, into: &acc)
            } else if local == "a" {
                try parseSlideChildren(in: child, acc: &acc)
            } else if local == "g" {
                try parseGroup(child, acc: &acc)
            } else if Self.shapeTags.contains(local) {
                parseDrawShape(child, localName: local, acc: &acc)
            }
        }
    }

    private func parseFrame(_ frameElem: XMLElement, acc: inout SlideAccumulator) throws(OfficeError) {
        let presClass = ODFXML.attr(frameElem, "presentation:class", local: "class")?.lowercased() ?? ""
        let place = ODFPlacement(frameElem)
        let frame = place.frame

        if presClass == "notes", let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            acc.notes = parseTextBody(txbx)
            return
        }
        if let tblNode = ODFXML.firstChild(frameElem, local: "table") {
            try appendTableElement(tblNode, frame: frame, into: &acc)
            return
        }
        if let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            for paragraph in ODFXML.paragraphs(in: txbx) {
                for note in paragraph.elementChildren where note.localName == "annotation" {
                    acc.comments.append(ODPGraphics.comment(note))
                }
            }
            let plain = extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines)
            let appearance = catalog.appearance(frameElem, report: acc.report)
            let placeholder = ODPGraphics.placeholder(presClass)
            if !plain.isEmpty || placeholder != nil || appearance.fill != .none || appearance.stroke != nil {
                acc.elements.append(.textBox(TextBox(parseTextBody(txbx), frame: frame, fill: appearance.fill,
                                                    stroke: appearance.stroke, rotation: place.rotation, placeholder: placeholder)))
            }
            return
        }
        if let chart = try pictures.chart(frameElem) {
            acc.elements.append(.chart(ChartElement(chart, frame: frame)))
            return
        }
        if frameElem.firstChild(localName: "object") != nil { acc.report.dropped("Embedded objects") }
        if let imgNode = ODFXML.firstChild(frameElem, local: "image"),
           let href = ODFXML.attr(imgNode, "xlink:href", local: "href"),
           let imgData = try pictures.data(href),
           !imgData.isEmpty {
            let image = ImageAsset(data: imgData)
            acc.elements.append(.picture(Picture(image, frame: frame, placement: .stretch, rotation: place.rotation)))
        } else if ODFXML.firstChild(frameElem, local: "image") != nil {
            acc.report.dropped("Pictures")
        }
    }

    private func parseDrawShape(
        _ shapeElem: XMLElement,
        localName: String,
        acc: inout SlideAccumulator
    ) {
        let presClass = ODFXML.attr(shapeElem, "presentation:class", local: "class")?.lowercased() ?? ""
        let place = ODFPlacement(shapeElem)
        let paras = parseParagraphs(shapeElem)
        let plain = extractContainerPlainText(shapeElem).trimmingCharacters(in: .whitespacesAndNewlines)
        let appearance = catalog.appearance(shapeElem, report: acc.report)
        if plain.isEmpty, let line = parseLine(shapeElem, localName: localName, stroke: appearance.stroke) {
            acc.elements.append(.connector(line))
            return
        }
        let geomNode = ODFXML.firstChild(shapeElem, local: "enhanced-geometry")
        let rawType = geomNode?.attribute(localName: "type") ?? localName
        let preset = ODPGraphics.preset(rawType, report: acc.report)
        let body: TextBody? = (!paras.isEmpty && !plain.isEmpty) ? TextBody(paragraphs: paras) : nil
        acc.elements.append(.shape(AutoShape(
            preset, frame: place.frame, fill: appearance.fill, stroke: appearance.stroke, text: body, rotation: place.rotation,
            isFlippedHorizontally: geomNode?.attribute(localName: "mirror-horizontal") == "true",
            isFlippedVertically: geomNode?.attribute(localName: "mirror-vertical") == "true",
            placeholder: ODPGraphics.placeholder(presClass)
        )))
    }

    private func parseLine(_ element: XMLElement, localName: String, stroke: OfficeStrokeStyle?) -> Connector? {
        guard ["line", "connector", "measure"].contains(localName) else { return nil }
        let ends = ["x1", "y1", "x2", "y2"].compactMap { name in
            ODFXML.parseLengthPoints(ODFXML.attr(element, "svg:" + name, local: name)).map { min(1e6, max(-1e6, $0)) }
        }
        guard ends.count == 4 else { return nil }
        let geometry: PresetGeometry = switch localName == "connector" ? ODFXML.attr(element, "draw:type", local: "type") : "line" {
        case "line", "lines": "line"
        case "curve": "curvedConnector3"
        default: "bentConnector3"
        }
        let (start, end) = (OfficePoint.pt(x: ends[0], y: ends[1]), OfficePoint.pt(x: ends[2], y: ends[3]))
        return Connector(from: start, to: end, geometry: geometry, stroke: stroke ?? OfficeStrokeStyle())
    }

    private func parseGroup(_ groupElem: XMLElement, acc: inout SlideAccumulator) throws(OfficeError) {
        var sub = SlideAccumulator(report: acc.report, remainingCells: acc.remainingCells)
        try parseSlideChildren(in: groupElem, acc: &sub)
        acc.remainingCells = sub.remainingCells
        acc.comments += sub.comments
        guard !sub.elements.isEmpty else { return }
        let frame = computeGroupBoundingFrame(sub.elements, fallback: ODFPlacement(groupElem).frame)
        acc.elements.append(.group(ShapeGroup(frame: frame, elements: sub.elements)))
    }

    private func computeGroupBoundingFrame(_ elements: [PageElement], fallback: OfficeFrame) -> OfficeFrame {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for elem in elements {
            guard let f = elem.frame else { continue }
            minX = min(minX, f.x.points)
            minY = min(minY, f.y.points)
            maxX = max(maxX, f.maxX.points)
            maxY = max(maxY, f.maxY.points)
        }
        guard minX.isFinite, minY.isFinite, maxX > minX, maxY > minY else { return fallback }
        return OfficeFrame.pt(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func appendTableElement(_ node: XMLElement, frame: OfficeFrame, into acc: inout SlideAccumulator) throws(OfficeError) {
        var grid = try parseTableGrid(node)
        guard !grid.isEmpty else { return }
        // SlideTable pads short rows to the widest row.
        let width = grid.map(\.count).max() ?? 1
        guard grid.count <= acc.remainingCells / width else { throw .limitExceeded("ODP tables exceed the XML node limit") }
        acc.remainingCells -= grid.count * width
        let text = grid.map { $0.map(\.text) }
        var table = SlideTable(
            headers: text.count > 1 ? text[0] : [],
            rows: text.count > 1 ? Array(text.dropFirst()) : text,
            totalWidth: frame.size.width
        )
        // Each covered cell belongs to one merged cell. A cell that nothing covers stays, whatever the file calls it.
        for row in grid.indices {
            for column in grid[row].indices where grid[row][column].columnSpan * grid[row][column].rowSpan > 1 {
                func isFree(_ row: Int, _ column: Int) -> Bool {
                    grid.indices.contains(row) && grid[row].indices.contains(column) && grid[row][column].isCovered
                }
                var (width, height) = (1, 1)
                while width < grid[row][column].columnSpan, isFree(row, column + width) { width += 1 }
                while height < grid[row][column].rowSpan, (column..<column + width).allSatisfy({ isFree(row + height, $0) }) {
                    height += 1
                }
                for y in row..<row + height {
                    for x in column..<column + width where (y, x) != (row, column) {
                        grid[y][x].isCovered = false
                        grid[y][x].isMerged = true
                    }
                }
                table.rows[row].cells[column].columnSpan = width
                table.rows[row].cells[column].rowSpan = height
            }
        }
        for row in grid.indices {
            for column in grid[row].indices.reversed() where grid[row][column].isMerged { table.rows[row].cells.remove(at: column) }
        }
        acc.elements.append(.table(SlideTableElement(table, frame: frame)))
    }

    private func parseNotesContainer(_ notesElem: XMLElement) -> TextBody? {
        var paras: [TextParagraph] = []
        for frame in notesElem.elementChildren where ODFXML.hasLocalName(frame, "frame") {
            let cls = ODFXML.attr(frame, "presentation:class", local: "class")?.lowercased() ?? ""
            guard cls == "notes" || cls.isEmpty,
                  let txbx = ODFXML.firstChild(frame, local: "text-box"),
                  !extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            paras.append(contentsOf: parseParagraphs(txbx))
        }
        return paras.isEmpty ? nil : TextBody(paragraphs: paras)
    }

    private func parseTextBody(_ container: XMLElement) -> TextBody {
        let paras = parseParagraphs(container)
        return paras.isEmpty
            ? TextBody(paragraphs: [TextParagraph(runs: [TextRun("", style: TextStyle())])])
            : TextBody(paragraphs: paras)
    }

    private func parseParagraphs(_ container: XMLElement) -> [TextParagraph] {
        var paragraphs: [TextParagraph] = []
        for child in ODFXML.paragraphs(in: container) {
            let pRes = catalog.resolve(
                styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                family: "paragraph"
            )
            var runs: [TextRun] = []
            collectRuns(from: child, base: pRes, hyperlink: nil, into: &runs)
            if runs.isEmpty {
                let st = pRes.slideTextStyle
                runs.append(TextRun("", style: st))
            }
            paragraphs.append(TextParagraph(runs: runs))
        }
        return paragraphs
    }

    private func collectRuns(
        from elem: XMLElement,
        base: ODFResolvedStyle,
        hyperlink: OfficeHyperlink?,
        into runs: inout [TextRun]
    ) {
        let style = base.slideTextStyle
        for node in elem.children {
            if case .text(let str) = node {
                if !str.isEmpty { runs.append(TextRun(str, style: style, hyperlink: hyperlink)) }
            } else if case .element(let child) = node {
                switch ODFXML.localName(of: child.name) {
                case "annotation", "annotation-end", "binary-data", "event-listeners": continue
                case "span":
                    var merged = catalog.resolve(
                        styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                        family: "text"
                    )
                    merged.extra.values.merge(base.extra.values) { current, _ in current }
                    merged.fontColor = merged.fontColor ?? base.fontColor
                    merged.fontName = merged.fontName ?? base.fontName
                    merged.isUnderline = merged.explicitUnderline ?? base.isUnderline
                    merged.fontSize = merged.fontSize ?? base.fontSize
                    merged.isBold = merged.explicitBold ?? base.isBold
                    merged.isItalic = merged.explicitItalic ?? base.isItalic
                    collectRuns(from: child, base: merged, hyperlink: hyperlink, into: &runs)
                case "a":
                    let href = ODFXML.attr(child, "xlink:href", local: "href")
                    let nextLink = href.map { OfficeHyperlink.url($0) } ?? hyperlink
                    collectRuns(from: child, base: base, hyperlink: nextLink, into: &runs)
                case "s":
                    let count = max(1, min(256, Int(ODFXML.attr(child, "text:c", local: "c") ?? "1") ?? 1))
                    runs.append(TextRun(String(repeating: " ", count: count), style: style, hyperlink: hyperlink))
                case "tab":
                    runs.append(TextRun("\t", style: style, hyperlink: hyperlink))
                case "line-break":
                    runs.append(TextRun("\n", style: style, hyperlink: hyperlink))
                default:
                    collectRuns(from: child, base: base, hyperlink: hyperlink, into: &runs)
                }
            }
        }
    }

    private func extractContainerPlainText(_ container: XMLElement) -> String {
        var link: String?
        return ODFXML.paragraphs(in: container).map {
            ODFXML.extractPlainParagraphText($0, firstLink: &link)
        }.joined(separator: "\n")
    }

    private struct GridCell {
        var text: String
        var columnSpan = 1
        var rowSpan = 1
        var isCovered: Bool
        /// Part of the merged cell above or in front of it.
        var isMerged = false
    }

    private func parseTableGrid(_ tableElem: XMLElement) throws(OfficeError) -> [[GridCell]] {
        var grid: [[GridCell]] = []
        var rowElems: [XMLElement] = []
        var pending = Array(tableElem.elementChildren.reversed())
        while let child = pending.popLast() {
            let local = ODFXML.localName(of: child.name)
            if local == "table-row" {
                rowElems.append(child)
            } else if local == "table-header-rows" || local == "table-rows" || local == "table-row-group" {
                pending.append(contentsOf: child.elementChildren.reversed())
            }
        }
        var dummyLink: String?
        for rowElem in rowElems {
            var rowVals: [GridCell] = []
            for cellElem in rowElem.elementChildren {
                guard ["table-cell", "covered-table-cell"].contains(ODFXML.localName(of: cellElem.name)) else { continue }
                let cellLines = ODFXML.paragraphs(in: cellElem).map {
                    ODFXML.extractPlainParagraphText($0, firstLink: &dummyLink)
                }
                func span(_ name: String) -> Int {
                    ODFXML.attr(cellElem, "table:" + name, local: name).flatMap(Int.init).map { min(10_000, max(1, $0)) } ?? 1
                }
                let cell = GridCell(
                    text: cellLines.joined(separator: "\n"),
                    columnSpan: span("number-columns-spanned"), rowSpan: span("number-rows-spanned"),
                    isCovered: ODFXML.hasLocalName(cellElem, "covered-table-cell")
                )
                let columns = try ODFRepeats.tableCopies(cellElem)
                guard columns <= limits.maxXMLNodeCount - rowVals.count else { throw .limitExceeded("Too many ODP table cells") }
                rowVals.append(contentsOf: repeatElement(cell, count: columns))
            }
            if !rowVals.isEmpty {
                let rows = try ODFRepeats.tableCopies(rowElem)
                guard rows <= limits.maxXMLNodeCount - grid.count else { throw .limitExceeded("Too many ODP table rows") }
                grid.append(contentsOf: repeatElement(rowVals, count: rows))
            }
        }
        return grid
    }
}
