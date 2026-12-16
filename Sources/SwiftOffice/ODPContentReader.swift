import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX

private typealias XMLElement = SwiftOfficeCore.XMLElement

// MARK: - .odp Reader

struct ODPContentReader {
    let archive: ZIPArchive
    let limits: SecurityLimits
    let catalog: ODFStyleCatalog

    private static let shapeTags: Set<String> = [
        "custom-shape", "rect", "ellipse", "circle", "polygon",
        "polyline", "regular-polygon", "path", "caption"
    ]

    private struct SlideAccumulator {
        var title: String?
        var subtitle: String?
        var elements: [SlideElement] = []
        var notes: TextBody?
    }

    func read(pkg: LoadedODFPackage) throws(OfficeError) -> Presentation {
        guard let body = ODFXML.firstChild(pkg.contentRoot, local: "body"),
              let presRoot = ODFXML.firstChild(body, local: "presentation") else {
            throw .invalidArchive("Missing <office:presentation> body in .odp content.xml")
        }
        var slides: [Slide] = []
        for page in presRoot.elementChildren where ODFXML.hasLocalName(page, "page") {
            slides.append(try parseSlide(page))
        }
        return Presentation(properties: pkg.properties, slides: slides)
    }

    private func parseSlide(_ pageElem: XMLElement) throws(OfficeError) -> Slide {
        var acc = SlideAccumulator()
        try parseSlideChildren(in: pageElem, acc: &acc)
        var slide = Slide(
            layout: .titleAndContent,
            title: acc.title,
            subtitle: acc.subtitle,
            elements: acc.elements,
            notes: acc.notes.map { SpeakerNotes($0) }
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
            } else if local == "frame" {
                try parseFrame(child, acc: &acc)
            } else if local == "table" {
                appendTableElement(child, frame: parseElementFrame(child), into: &acc)
            } else if local == "g" {
                try parseGroup(child, acc: &acc)
            } else if Self.shapeTags.contains(local) {
                parseDrawShape(child, localName: local, acc: &acc)
            }
        }
    }

    private func parseElementFrame(_ elem: XMLElement) -> SlideFrame {
        let xPt = ODFXML.parseLengthPoints(ODFXML.attr(elem, "svg:x", local: "x")) ?? 48.0
        let yPt = ODFXML.parseLengthPoints(ODFXML.attr(elem, "svg:y", local: "y")) ?? 96.0
        let wPt = max(1, ODFXML.parseLengthPoints(ODFXML.attr(elem, "svg:width", local: "width")) ?? 600.0)
        let hPt = max(1, ODFXML.parseLengthPoints(ODFXML.attr(elem, "svg:height", local: "height")) ?? 120.0)
        return SlideFrame.pt(x: xPt, y: yPt, width: wPt, height: hPt)
    }

    private func parseFrame(_ frameElem: XMLElement, acc: inout SlideAccumulator) throws(OfficeError) {
        let presClass = ODFXML.attr(frameElem, "presentation:class", local: "class")?.lowercased() ?? ""
        let frame = parseElementFrame(frameElem)

        if presClass == "notes", let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            acc.notes = parseTextBody(txbx)
            return
        }
        if let tblNode = ODFXML.firstChild(frameElem, local: "table") {
            appendTableElement(tblNode, frame: frame, into: &acc)
            return
        }
        if let txbx = ODFXML.firstChild(frameElem, local: "text-box") {
            let plain = extractContainerPlainText(txbx).trimmingCharacters(in: .whitespacesAndNewlines)
            if presClass == "title" && acc.title == nil {
                acc.title = plain
            } else if presClass == "subtitle" && acc.subtitle == nil {
                acc.subtitle = plain
            } else if !plain.isEmpty {
                acc.elements.append(.textBox(TextBox(parseTextBody(txbx), frame: frame)))
            }
            return
        }
        if let imgNode = ODFXML.firstChild(frameElem, local: "image"),
           let href = ODFXML.attr(imgNode, "xlink:href", local: "href"),
           let imgData = try ODFArchiveHelper.extractEntry(href, from: archive, limits: limits),
           !imgData.isEmpty {
            acc.elements.append(.picture(Picture(ImageAsset(data: imgData), frame: frame)))
        }
    }

    private func parseDrawShape(
        _ shapeElem: XMLElement,
        localName: String,
        acc: inout SlideAccumulator
    ) {
        let presClass = ODFXML.attr(shapeElem, "presentation:class", local: "class")?.lowercased() ?? ""
        let frame = parseElementFrame(shapeElem)
        let paras = parseParagraphs(shapeElem)
        let plain = extractContainerPlainText(shapeElem).trimmingCharacters(in: .whitespacesAndNewlines)
        if presClass == "title", acc.title == nil, !plain.isEmpty {
            acc.title = plain
            return
        }
        if presClass == "subtitle", acc.subtitle == nil, !plain.isEmpty {
            acc.subtitle = plain
            return
        }
        let geomNode = ODFXML.firstChild(shapeElem, local: "enhanced-geometry")
        let rawType = (ODFXML.attr(geomNode ?? shapeElem, "draw:type", local: "type") ?? localName).lowercased()
        let preset: PresetGeometry
        if rawType.contains("ellipse") || rawType.contains("circle") {
            preset = .ellipse
        } else if rawType.contains("round") {
            preset = .roundedRectangle
        } else if rawType.contains("diamond") {
            preset = .diamond
        } else if rawType.contains("triangle") {
            preset = .triangle
        } else {
            preset = .rectangle
        }
        let body: TextBody? = (!paras.isEmpty && !plain.isEmpty) ? TextBody(paragraphs: paras) : nil
        acc.elements.append(.shape(AutoShape(preset, frame: frame, text: body)))
    }

    private func parseGroup(_ groupElem: XMLElement, acc: inout SlideAccumulator) throws(OfficeError) {
        var sub = SlideAccumulator()
        try parseSlideChildren(in: groupElem, acc: &sub)
        if let title = sub.title, acc.title == nil { acc.title = title }
        if let subtitle = sub.subtitle, acc.subtitle == nil { acc.subtitle = subtitle }
        guard !sub.elements.isEmpty else { return }
        let frame = computeGroupBoundingFrame(sub.elements, fallback: parseElementFrame(groupElem))
        acc.elements.append(.group(ShapeGroup(frame: frame, elements: sub.elements)))
    }

    private func computeGroupBoundingFrame(_ elements: [SlideElement], fallback: SlideFrame) -> SlideFrame {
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
        return SlideFrame.pt(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func appendTableElement(_ tblNode: XMLElement, frame: SlideFrame, into acc: inout SlideAccumulator) {
        let grid = parseTableGrid(tblNode)
        guard !grid.isEmpty else { return }
        let tbl = SlideTable(
            headers: grid.count > 1 ? grid[0] : [],
            rows: grid.count > 1 ? Array(grid.dropFirst()) : grid,
            totalWidth: frame.size.width
        )
        acc.elements.append(.table(TableElement(tbl, frame: frame)))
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
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "p" || local == "h" {
                let pRes = catalog.resolve(
                    styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                    family: "paragraph"
                )
                var runs: [TextRun] = []
                collectRuns(from: child, base: pRes, hyperlink: nil, into: &runs)
                if runs.isEmpty {
                    let st = TextStyle(fontSize: pRes.fontSize, isBold: pRes.isBold, isItalic: pRes.isItalic)
                    runs.append(TextRun("", style: st))
                }
                paragraphs.append(TextParagraph(runs: runs))
            } else if local == "list" {
                for item in child.elementChildren where ODFXML.hasLocalName(item, "list-item") {
                    paragraphs.append(contentsOf: parseParagraphs(item))
                }
            }
        }
        return paragraphs
    }

    private func collectRuns(
        from elem: XMLElement,
        base: ODFResolvedStyle,
        hyperlink: SlideHyperlink?,
        into runs: inout [TextRun]
    ) {
        let style = TextStyle(fontSize: base.fontSize, isBold: base.isBold, isItalic: base.isItalic)
        for node in elem.children {
            if case .text(let str) = node {
                if !str.isEmpty { runs.append(TextRun(str, style: style, hyperlink: hyperlink)) }
            } else if case .element(let child) = node {
                switch ODFXML.localName(of: child.name) {
                case "span":
                    var merged = catalog.resolve(
                        styleName: ODFXML.attr(child, "text:style-name", local: "style-name"),
                        family: "text"
                    )
                    merged.fontSize = merged.fontSize ?? base.fontSize
                    merged.isBold = merged.explicitBold ?? base.isBold
                    merged.isItalic = merged.explicitItalic ?? base.isItalic
                    collectRuns(from: child, base: merged, hyperlink: hyperlink, into: &runs)
                case "a":
                    let href = ODFXML.attr(child, "xlink:href", local: "href")
                    let nextLink = href.map { SlideHyperlink.url($0) } ?? hyperlink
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
        var lines: [String] = []
        var dummyLink: String?
        for child in container.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "p" || local == "h" {
                lines.append(ODFXML.extractPlainParagraphText(child, firstLink: &dummyLink))
            } else if local == "list" {
                for item in child.elementChildren where ODFXML.hasLocalName(item, "list-item") {
                    lines.append(extractContainerPlainText(item))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func parseTableGrid(_ tableElem: XMLElement) -> [[String]] {
        var grid: [[String]] = []
        var rowElems: [XMLElement] = []
        for child in tableElem.elementChildren {
            let local = ODFXML.localName(of: child.name)
            if local == "table-row" {
                rowElems.append(child)
            } else if local == "table-header-rows" || local == "table-rows" {
                rowElems.append(contentsOf: child.elementChildren.filter { ODFXML.hasLocalName($0, "table-row") })
            }
        }
        var dummyLink: String?
        for rowElem in rowElems {
            var rowVals: [String] = []
            for cellElem in rowElem.elementChildren where ODFXML.hasLocalName(cellElem, "table-cell") {
                let cellLines = cellElem.elementChildren.filter { ODFXML.hasLocalName($0, "p") }.map {
                    ODFXML.extractPlainParagraphText($0, firstLink: &dummyLink)
                }
                rowVals.append(cellLines.joined(separator: "\n"))
            }
            if !rowVals.isEmpty { grid.append(rowVals) }
        }
        return grid
    }
}
