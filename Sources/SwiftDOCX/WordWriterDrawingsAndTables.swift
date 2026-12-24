import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Drawings (Inline and Floating Anchor)

struct WordDrawingPlacementSpec {
    var width: Double
    var height: Double
    var altText: String?
    var namePrefix: String
    var placement: WordImagePlacement
    var horizontalAnchor: WordHorizontalAnchor
    var verticalAnchor: WordVerticalAnchor
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?
    var cNvGraphicFramePr: SwiftOfficeCore.XMLElement
    var graphicDataURI: String
    var graphicPayload: SwiftOfficeCore.XMLElement
}

extension WordWriter {
    private static func defaultWrapPolygon() -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("wp:wrapPolygon", [("edited", "0")], elements: [
            SwiftOfficeCore.XMLElement("wp:start", [("x", "0"), ("y", "0")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "0"), ("y", "21600")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "21600"), ("y", "21600")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "21600"), ("y", "0")]),
            SwiftOfficeCore.XMLElement("wp:lineTo", [("x", "0"), ("y", "0")])
        ])
    }

    mutating func drawingContainer(_ spec: WordDrawingPlacementSpec) -> SwiftOfficeCore.XMLElement {
        let id = String(drawingID)
        drawingID += 1
        let cx = String(max(0, WordXML.integer(spec.width * WordXML.emuPerPoint)))
        let cy = String(max(0, WordXML.integer(spec.height * WordXML.emuPerPoint)))
        var docPrAttrs = [("id", id), ("name", "\(spec.namePrefix) \(id)")]
        if let alt = spec.altText, !alt.isEmpty {
            docPrAttrs.append(("descr", alt))
        }
        let graphic = SwiftOfficeCore.XMLElement("a:graphic", elements: [
            SwiftOfficeCore.XMLElement(
                "a:graphicData",
                [("uri", spec.graphicDataURI)],
                elements: [spec.graphicPayload]
            )
        ])

        switch spec.placement {
        case .inline:
            let inline = SwiftOfficeCore.XMLElement(
                "wp:inline",
                [("distT", "0"), ("distB", "0"), ("distL", "0"), ("distR", "0")],
                elements: [
                    SwiftOfficeCore.XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                    SwiftOfficeCore.XMLElement("wp:effectExtent", [("l", "0"), ("t", "0"), ("r", "0"), ("b", "0")]),
                    SwiftOfficeCore.XMLElement("wp:docPr", docPrAttrs),
                    spec.cNvGraphicFramePr,
                    graphic
                ]
            )
            return SwiftOfficeCore.XMLElement("w:drawing", elements: [inline])

        case .floating(let hOffset, let vOffset, let wrap):
            let behindDoc = wrap == .behindText ? "1" : "0"
            let hEmu = String(WordXML.integer(hOffset * WordXML.emuPerPoint))
            let vEmu = String(WordXML.integer(vOffset * WordXML.emuPerPoint))
            let wrapEl: SwiftOfficeCore.XMLElement
            switch wrap {
            case .square:
                wrapEl = SwiftOfficeCore.XMLElement("wp:wrapSquare", [("wrapText", "bothSides")])
            case .tight:
                let poly = spec.preservedWrapPolygon ?? Self.defaultWrapPolygon()
                wrapEl = SwiftOfficeCore.XMLElement("wp:wrapTight", [("wrapText", "bothSides")], elements: [poly])
            case .through:
                let poly = spec.preservedWrapPolygon ?? Self.defaultWrapPolygon()
                wrapEl = SwiftOfficeCore.XMLElement("wp:wrapThrough", [("wrapText", "bothSides")], elements: [poly])
            case .topAndBottom:
                wrapEl = SwiftOfficeCore.XMLElement("wp:wrapTopAndBottom")
            case .behindText, .inFrontOfText, .inline:
                wrapEl = SwiftOfficeCore.XMLElement("wp:wrapNone")
            }

            let anchorAttrs = [
                ("distT", "0"), ("distB", "0"), ("distL", "114300"), ("distR", "114300"),
                ("simplePos", "0"), ("relativeHeight", "251658240"),
                ("behindDoc", behindDoc), ("locked", "0"),
                ("layoutInCell", "1"), ("allowOverlap", "1")
            ]
            let anchor = SwiftOfficeCore.XMLElement("wp:anchor", anchorAttrs, elements: [
                SwiftOfficeCore.XMLElement("wp:simplePos", [("x", "0"), ("y", "0")]),
                SwiftOfficeCore.XMLElement(
                    "wp:positionH",
                    [("relativeFrom", spec.horizontalAnchor.rawValue)],
                    elements: [SwiftOfficeCore.XMLElement("wp:posOffset", text: hEmu)]
                ),
                SwiftOfficeCore.XMLElement(
                    "wp:positionV",
                    [("relativeFrom", spec.verticalAnchor.rawValue)],
                    elements: [SwiftOfficeCore.XMLElement("wp:posOffset", text: vEmu)]
                ),
                SwiftOfficeCore.XMLElement("wp:extent", [("cx", cx), ("cy", cy)]),
                SwiftOfficeCore.XMLElement("wp:effectExtent", [("l", "0"), ("t", "0"), ("r", "0"), ("b", "0")]),
                wrapEl,
                SwiftOfficeCore.XMLElement("wp:docPr", docPrAttrs),
                spec.cNvGraphicFramePr,
                graphic
            ])
            return SwiftOfficeCore.XMLElement("w:drawing", elements: [anchor])
        }
    }

    /// Stores a picture once per package and returns the ID by which `part` refers to it.
    private mutating func relationship(to asset: ImageAsset, from part: String) throws(OfficeError) -> String {
        let metadata = try asset.metadata(limits: limits)
        guard metadata.format != .unknown else {
            throw .unsupportedPicture(asset.suggestedFileName ?? "unknown")
        }
        let mediaPath: String
        let key = MediaKey(asset.data)
        if let reused = mediaPathByDigest[key] {
            mediaPath = reused
        } else {
            var idx = mediaIndex
            let ext = metadata.format.fileExtension
            // Never reuse the path of a source part: unedited content may still refer to it.
            while package.hasPart("/word/media/image\(idx).\(ext)") { idx += 1 }
            mediaPath = "/word/media/image\(idx).\(ext)"
            mediaIndex = idx + 1
            package.setBinaryPart(
                mediaPath,
                defaultExtensionType: (ext: ext, mime: metadata.format.mimeType),
                data: asset.data
            )
            mediaPathByDigest[key] = mediaPath
        }

        return package.addRelationship(
            from: part,
            type: OPCRelationshipTypes.image,
            target: OPCPackage.relativeTarget(to: mediaPath, from: part)
        )
    }

    mutating func drawing(_ image: WordImage, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let relID = try relationship(to: image.image, from: part)
        let cx = String(max(0, WordXML.integer(image.width * WordXML.emuPerPoint)))
        let cy = String(max(0, WordXML.integer(image.height * WordXML.emuPerPoint)))
        let picID = String(drawingID)
        var cNvPrAttrs = [("id", picID), ("name", "Picture \(picID)")]
        if let alt = image.altText, !alt.isEmpty {
            cNvPrAttrs.append(("descr", alt))
        }

        let pic = SwiftOfficeCore.XMLElement("pic:pic", elements: [
            SwiftOfficeCore.XMLElement("pic:nvPicPr", elements: [
                SwiftOfficeCore.XMLElement("pic:cNvPr", cNvPrAttrs),
                SwiftOfficeCore.XMLElement("pic:cNvPicPr")
            ]),
            SwiftOfficeCore.XMLElement("pic:blipFill", elements: [
                SwiftOfficeCore.XMLElement("a:blip", [("r:embed", relID)]),
                SwiftOfficeCore.XMLElement("a:stretch", elements: [
                    SwiftOfficeCore.XMLElement("a:fillRect")
                ])
            ]),
            SwiftOfficeCore.XMLElement("pic:spPr", elements: [
                SwiftOfficeCore.XMLElement("a:xfrm", elements: [
                    SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                    SwiftOfficeCore.XMLElement("a:ext", [("cx", cx), ("cy", cy)])
                ]),
                SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [
                    SwiftOfficeCore.XMLElement("a:avLst")
                ])
            ])
        ])

        let framePr = SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr", elements: [
            SwiftOfficeCore.XMLElement("a:graphicFrameLocks", [("noChangeAspect", "1")])
        ])
        return drawingContainer(WordDrawingPlacementSpec(
            width: image.width,
            height: image.height,
            altText: image.altText,
            namePrefix: "Picture",
            placement: image.placement,
            horizontalAnchor: image.horizontalAnchor,
            verticalAnchor: image.verticalAnchor,
            preservedWrapPolygon: image.preservedWrapPolygon,
            cNvGraphicFramePr: framePr,
            graphicDataURI: WordNamespaces.pic,
            graphicPayload: pic
        ))
    }

    mutating func textBoxContent(_ shape: WordShape, part: String) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        let innerWidth = max(12, shape.width - shape.padding.left - shape.padding.right)
        let content = try blocks(shape.textBlocks, part: part, pageTextWidth: innerWidth)
        // Word cannot open a story that ends with a table.
        return Self.endsWithParagraph(content) ? content : content + [SwiftOfficeCore.XMLElement("w:p")]
    }

    mutating func shapeDrawing(_ shape: WordShape, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cx = String(max(0, WordXML.integer(shape.width * WordXML.emuPerPoint)))
        let cy = String(max(0, WordXML.integer(shape.height * WordXML.emuPerPoint)))
        var xfrmAttrs: [(String, String)] = []
        if shape.rotation != 0 {
            let rotUnits = WordXML.integer(shape.rotation * 60_000)
            xfrmAttrs.append(("rot", String(rotUnits)))
        }
        var spPrChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("a:xfrm", xfrmAttrs, elements: [
                SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                SwiftOfficeCore.XMLElement("a:ext", [("cx", cx), ("cy", cy)])
            ])
        ]
        if let custom = shape.customGeometry {
            spPrChildren.append(custom.toXMLElement(namespacePrefix: "a"))
        } else {
            spPrChildren.append(SwiftOfficeCore.XMLElement(
                "a:prstGeom",
                [("prst", shape.geometry.ooxmlName)],
                elements: [SwiftOfficeCore.XMLElement("a:avLst")]
            ))
        }
        if let fill = shape.fillImage {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:blipFill", elements: [
                SwiftOfficeCore.XMLElement("a:blip", [("r:embed", try relationship(to: fill, from: part))]),
                SwiftOfficeCore.XMLElement("a:stretch", elements: [SwiftOfficeCore.XMLElement("a:fillRect")])
            ]))
        } else if let fillHex = shape.fillColor.flatMap(\.hexString) {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:solidFill", elements: [
                SwiftOfficeCore.XMLElement("a:srgbClr", [("val", fillHex)])
            ]))
        } else {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:noFill"))
        }
        appendShapeStroke(shape, into: &spPrChildren)

        var wspChildren: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("wps:cNvSpPr"),
            SwiftOfficeCore.XMLElement("wps:spPr", elements: spPrChildren)
        ]
        if !shape.textBlocks.isEmpty {
            wspChildren.append(SwiftOfficeCore.XMLElement("wps:txbx", elements: [
                SwiftOfficeCore.XMLElement("w:txbxContent", elements: try textBoxContent(shape, part: part))
            ]))
        }
        let anchorToken: String = switch shape.verticalAlignment {
        case .top: "t"
        case .center: "ctr"
        case .bottom: "b"
        }
        let pad = shape.padding
        wspChildren.append(SwiftOfficeCore.XMLElement("wps:bodyPr", [
            ("rot", "0"),
            ("vert", "horz"),
            ("wrap", "square"),
            ("lIns", String(WordXML.integer(pad.left * WordXML.emuPerPoint))),
            ("tIns", String(WordXML.integer(pad.top * WordXML.emuPerPoint))),
            ("rIns", String(WordXML.integer(pad.right * WordXML.emuPerPoint))),
            ("bIns", String(WordXML.integer(pad.bottom * WordXML.emuPerPoint))),
            ("anchor", anchorToken)
        ]))

        let wsp = SwiftOfficeCore.XMLElement("wps:wsp", elements: wspChildren)
        return drawingContainer(WordDrawingPlacementSpec(
            width: shape.width,
            height: shape.height,
            altText: shape.altText,
            namePrefix: "Shape",
            placement: shape.placement,
            horizontalAnchor: shape.horizontalAnchor,
            verticalAnchor: shape.verticalAnchor,
            preservedWrapPolygon: shape.preservedWrapPolygon,
            cNvGraphicFramePr: SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr"),
            graphicDataURI: WordNamespaces.wps,
            graphicPayload: wsp
        ))
    }

    private func appendShapeStroke(
        _ shape: WordShape,
        into spPrChildren: inout [SwiftOfficeCore.XMLElement]
    ) {
        if let strokeHex = shape.strokeColor.flatMap(\.hexString), shape.strokeWidth > 0 {
            let wEmu = String(max(3_175, WordXML.integer(shape.strokeWidth * WordXML.emuPerPoint)))
            var lnChildren: [SwiftOfficeCore.XMLElement] = [
                SwiftOfficeCore.XMLElement("a:solidFill", elements: [
                    SwiftOfficeCore.XMLElement("a:srgbClr", [("val", strokeHex)])
                ])
            ]
            if shape.isDashed {
                lnChildren.append(SwiftOfficeCore.XMLElement("a:prstDash", [("val", "dash")]))
            }
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:ln", [("w", wEmu)], elements: lnChildren))
        } else {
            spPrChildren.append(SwiftOfficeCore.XMLElement("a:ln", elements: [
                SwiftOfficeCore.XMLElement("a:noFill")
            ]))
        }
    }

    /// The part of an opened chart, if the source holds it for this chart alone.
    func ownPart(of chart: WordChart) -> ChartSource? {
        guard let part = chart.chartSource, let source = chart.source.value, source.token === document.importToken,
              !source.origin.isCopy, package.hasPart(part.path), !claimedPreservedParts.contains(part.path) else { return nil }
        return part
    }

    /// Writes the part for a chart, with its workbook. An opened chart keeps everything that did not change.
    private mutating func chartPart(_ chart: WordChart) throws(OfficeError) -> String {
        if let part = ownPart(of: chart) {
            claimedPreservedParts.insert(part.path)
            protectPartAndDependencies(part.path)
            try package.updateChart(part, to: chart.chart, at: part.path, limits: limits)
            return part.path
        }
        hasNewChart = true
        while package.hasPart("/word/charts/chart\(chartIndex).xml") { chartIndex += 1 }
        let path = "/word/charts/chart\(chartIndex).xml"
        if let source = chart.chartSource {
            try package.copyChart(source, to: path, limits: limits)
            try package.updateChart(source, to: chart.chart, at: path, limits: limits)
            return path
        }
        var number = chartIndex
        while package.hasPart("/word/embeddings/Microsoft_Excel_Worksheet\(number).xlsx") { number += 1 }
        let workbookPath = "/word/embeddings/Microsoft_Excel_Worksheet\(number).xlsx"
        package.setBinaryPart(
            workbookPath, contentType: WordContentTypes.workbook,
            defaultExtensionType: (ext: "xlsx", mime: WordContentTypes.workbook),
            data: try DrawingMLChartWorkbookCodec.buildWorkbookData(for: chart.chart, limits: limits)
        )
        let workbookID = package.addRelationship(
            from: path, type: WordRelationshipTypes.package, target: OPCPackage.relativeTarget(to: workbookPath, from: path)
        )
        let document = DrawingMLChartWriter.buildChartDocument(for: chart.chart, workbookRelId: workbookID)
        try package.setXMLPart(path, contentType: WordContentTypes.chart, document: document)
        return path
    }

    mutating func chartDrawing(
        _ wordChart: WordChart,
        part: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let chartPath = try chartPart(wordChart)
        let chartRelID = package.addRelationship(
            from: part,
            type: WordRelationshipTypes.chart,
            target: OPCPackage.relativeTarget(to: chartPath, from: part)
        )
        let chartEl = SwiftOfficeCore.XMLElement(
            "c:chart",
            [("xmlns:c", WordNamespaces.c), ("xmlns:r", OPCNamespaces.relationships), ("r:id", chartRelID)]
        )
        return drawingContainer(WordDrawingPlacementSpec(
            width: wordChart.width,
            height: wordChart.height,
            altText: wordChart.altText,
            namePrefix: "Chart",
            placement: wordChart.placement,
            horizontalAnchor: wordChart.horizontalAnchor,
            verticalAnchor: wordChart.verticalAnchor,
            preservedWrapPolygon: wordChart.preservedWrapPolygon,
            cNvGraphicFramePr: SwiftOfficeCore.XMLElement("wp:cNvGraphicFramePr"),
            graphicDataURI: WordNamespaces.c,
            graphicPayload: chartEl
        ))
    }
}

// MARK: - Borders, Cell Padding and Tables

extension WordWriter {
    func serializeBorder(name: String, border: WordBorder?) -> SwiftOfficeCore.XMLElement? {
        guard let border else { return nil }
        if border.style == .none || border.width <= 0 {
            return SwiftOfficeCore.XMLElement(name, [("w:val", "none")])
        }
        let eighths = String(max(2, WordXML.integer(border.width * 8)))
        let space = String(max(0, WordXML.integer(border.space)))
        let color = border.color.flatMap(\.hexString) ?? "auto"
        return SwiftOfficeCore.XMLElement(name, [
            ("w:val", border.style.rawValue),
            ("w:sz", eighths),
            ("w:space", space),
            ("w:color", color)
        ])
    }

    func serializeBorders(
        name: String,
        borders: WordBorders,
        includeInside: Bool
    ) -> SwiftOfficeCore.XMLElement? {
        var children: [SwiftOfficeCore.XMLElement] = []
        if let el = serializeBorder(name: "w:top", border: borders.top) { children.append(el) }
        if let el = serializeBorder(name: "w:left", border: borders.left) { children.append(el) }
        if let el = serializeBorder(name: "w:bottom", border: borders.bottom) { children.append(el) }
        if let el = serializeBorder(name: "w:right", border: borders.right) { children.append(el) }
        if includeInside {
            if let el = serializeBorder(name: "w:insideH", border: borders.insideHorizontal) { children.append(el) }
            if let el = serializeBorder(name: "w:insideV", border: borders.insideVertical) { children.append(el) }
        }
        return children.isEmpty ? nil : SwiftOfficeCore.XMLElement(name, elements: children)
    }

    func serializeCellPadding(name: String, padding: WordCellPadding) -> SwiftOfficeCore.XMLElement {
        let side = { (tag: String, pts: Double) -> SwiftOfficeCore.XMLElement in
            SwiftOfficeCore.XMLElement(tag, [("w:w", WordXML.twips(pts)), ("w:type", "dxa")])
        }
        return SwiftOfficeCore.XMLElement(name, elements: [
            side("w:top", padding.top),
            side("w:left", padding.left),
            side("w:bottom", padding.bottom),
            side("w:right", padding.right)
        ])
    }

    mutating func table(
        _ table: WordTable,
        part: String,
        pageTextWidth: Double,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let source = table.source.value
        let columns = max(1, table.columnCount)
        // Rows may cover less than the grid (`w:gridBefore`), so an unedited grid is kept as it is.
        let keepsGrid = source.map {
            $0.original.columnWidths == table.columnWidths && $0.original.columnCount == table.columnCount
                && $0.firstChild("tblGrid") != nil
        } ?? false
        let widths = table.columnWidths.count == columns
            ? table.columnWidths
            : Array(repeating: max(1, pageTextWidth) / Double(columns), count: columns)

        let tblPr = tableProperties(for: table)
        let grid = keepsGrid ? source?.firstChild("tblGrid") : nil
        let gridElement = grid ?? SwiftOfficeCore.XMLElement("w:tblGrid", elements: widths.map {
            SwiftOfficeCore.XMLElement("w:gridCol", [("w:w", WordXML.twips($0))])
        })

        var rows: [ControlledElements] = []
        for row in table.rows where !row.isUnwritable {
            let rowSource = row.source.value.flatMap { $0.token === document.importToken ? $0 : nil }
            let rowBlocks = row.cells.flatMap(\.blocks)
            if keepsGrid,
               let unedited = verbatim(rowSource, of: row, blocks: rowBlocks, part: part, comments: &comments) {
                rows.append(ControlledElements(unedited, in: rowSource?.control, isCopy: rowSource?.origin.isCopy ?? false))
                continue
            }
            let rowAttributes = sourceAttributes(rowSource)
            var rowChildren = rowSource?.firstChild("tblPrEx").map { [$0] } ?? []
            let trPrChildren = WordPropertyPreservation.merged(
                original: row.source.value.map { imported($0.properties("trPr"), from: $0.token) } ?? [],
                current: Self.modeledRowProperties(row),
                baseline: row.source.value.map { Self.modeledRowProperties($0.original) } ?? [],
                order: WordPropertyPreservation.rowOrder
            )
            if !trPrChildren.isEmpty {
                rowChildren.append(SwiftOfficeCore.XMLElement("w:trPr", elements: trPrChildren))
            }

            var column = 0
            var cells: [ControlledElements] = []
            for cell in row.cells {
                let cellSource = cell.source.value.flatMap { $0.token === document.importToken ? $0 : nil }
                let isCopy = cellSource?.origin.isCopy ?? false
                if keepsGrid, let unedited = verbatim(
                    cell.source.value, of: cell, blocks: cell.blocks, part: part, comments: &comments
                ) {
                    cells.append(ControlledElements(unedited, in: cellSource?.control, isCopy: isCopy))
                } else {
                    let element = try serializeTableCell(
                        cell, column: column, widths: widths, keepsGrid: keepsGrid, part: part, comments: &comments
                    )
                    cells.append(ControlledElements(
                        markers(around: element, source: cellSource), in: cell.source.value?.control, isCopy: isCopy
                    ))
                }
                column += cell.columnSpan
            }
            var element = SwiftOfficeCore.XMLElement("w:tr", elements: rowChildren + wrapInContentControls(cells))
            element.attributes = rowAttributes
            rows.append(ControlledElements(
                markers(around: element, source: rowSource), in: row.source.value?.control,
                isCopy: rowSource?.origin.isCopy ?? false
            ))
        }
        return SwiftOfficeCore.XMLElement("w:tbl", elements: [tblPr, gridElement] + wrapInContentControls(rows))
    }

    private static func modeledRowProperties(_ row: WordTableRow) -> [SwiftOfficeCore.XMLElement] {
        var properties: [SwiftOfficeCore.XMLElement] = []
        if row.isHeader { properties.append(SwiftOfficeCore.XMLElement("w:tblHeader")) }
        if row.keepsTogether { properties.append(SwiftOfficeCore.XMLElement("w:cantSplit")) }
        if let height = row.height, height > 0 {
            var attributes = [("w:val", WordXML.twips(height))]
            if row.isExactHeight { attributes.append(("w:hRule", "exact")) }
            properties.append(SwiftOfficeCore.XMLElement("w:trHeight", attributes))
        }
        return properties
    }

    private mutating func tableProperties(for table: WordTable) -> SwiftOfficeCore.XMLElement {
        let current = modeledTableProperties(for: table)
        guard let source = table.source.value else {
            return SwiftOfficeCore.XMLElement("w:tblPr", elements: current)
        }
        var original = imported(source.properties("tblPr"), from: source.token)
        var baseline = modeledTableProperties(for: source.original)
        if source.token !== document.importToken, original.contains(where: { $0.localName == "tblStyle" }) {
            // The style can have another ID here.
            original.removeAll { $0.localName == "tblStyle" }
            baseline.removeAll { $0.localName == "tblStyle" }
        }
        return SwiftOfficeCore.XMLElement("w:tblPr", elements: WordPropertyPreservation.merged(
            original: original,
            current: current,
            baseline: baseline,
            order: WordPropertyPreservation.tableOrder
        ))
    }

    /// The properties of a table, row or cell that was read. Tracked changes stay in their document.
    private func imported(
        _ properties: [SwiftOfficeCore.XMLElement],
        from token: WordImportToken
    ) -> [SwiftOfficeCore.XMLElement] {
        token === document.importToken ? properties : WordPropertyPreservation.withoutRevisions(properties)
    }

    /// `nil` when the table names no style that exists.
    private mutating func tableStyleID(of table: WordTable) -> String? {
        // The model shows "TableGrid" only as borders.
        if let source = table.source.value, source.token !== document.importToken, source.original.styleID == table.styleID,
           source.original.hasBorders == table.hasBorders,
           let id = source.properties("tblPr").first(where: { $0.localName == "tblStyle" })?.attribute(localName: "val"),
           let adopted = styles.adopt(id, from: source.token) {
            return adopted
        }
        guard let id = table.styleID, !id.isEmpty else { return nil }
        if let source = table.source.value, source.token !== document.importToken {
            if id == source.original.styleID || !styles.hasStyle(id: id) { return styles.adopt(id, from: source.token) }
        }
        return styles.hasStyle(id: id) ? id : nil
    }

    private mutating func modeledTableProperties(for table: WordTable) -> [SwiftOfficeCore.XMLElement] {
        var tblPrChildren: [SwiftOfficeCore.XMLElement] = []
        let hasCustomTableStyle: Bool
        var usesTableGridStyle = false
        let customStyle = tableStyleID(of: table)
        if let customStyle {
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblStyle", [("w:val", customStyle)]))
            hasCustomTableStyle = styles.hasTableStyle(id: customStyle)
        } else {
            hasCustomTableStyle = false
            if styles.isNewPart || styles.hasStyle(id: "TableGrid") {
                tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblStyle", [("w:val", styles.tableGridID())]))
                usesTableGridStyle = true
            }
        }

        if table.isRightToLeft {
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:bidiVisual"))
        }
        tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblW", [("w:w", "0"), ("w:type", "auto")]))
        if let align = table.alignment {
            let val = align == .justified ? "both" : align.rawValue
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:jc", [("w:val", val)]))
        }

        if let explicitBorders = table.borders,
           let bdrEl = serializeBorders(name: "w:tblBorders", borders: explicitBorders, includeInside: true) {
            tblPrChildren.append(bdrEl)
        } else if table.hasBorders && !hasCustomTableStyle && !usesTableGridStyle {
            if let bdrEl = serializeBorders(
                name: "w:tblBorders",
                borders: WordBorders.all(WordBorder(style: .single, width: 0.5)),
                includeInside: true
            ) {
                tblPrChildren.append(bdrEl)
            }
        } else if hasCustomTableStyle {
            if !table.hasBorders,
               let customStyle,
               styles.tableStyleHasVisibleBorders(id: customStyle) {
                let noneBorders = WordBorders.all(WordBorder(style: .none, width: 0))
                if let bdrEl = serializeBorders(name: "w:tblBorders", borders: noneBorders, includeInside: true) {
                    tblPrChildren.append(bdrEl)
                }
            }
        } else if table.hasBorders {
            let single = [("w:val", "single"), ("w:sz", "4"), ("w:space", "0"), ("w:color", "auto")]
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblBorders", elements: [
                "w:top", "w:left", "w:bottom", "w:right", "w:insideH", "w:insideV"
            ].map { SwiftOfficeCore.XMLElement($0, single) }))
        } else {
            let none = [("w:val", "none")]
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblBorders", elements: [
                "w:top", "w:left", "w:bottom", "w:right", "w:insideH", "w:insideV"
            ].map { SwiftOfficeCore.XMLElement($0, none) }))
        }

        if let tblPad = table.cellPadding {
            tblPrChildren.append(serializeCellPadding(name: "w:tblCellMar", padding: tblPad))
        }
        let look = table.tableLook
        tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblLook", [
            ("w:firstRow", look.firstRow ? "1" : "0"),
            ("w:lastRow", look.lastRow ? "1" : "0"),
            ("w:firstColumn", look.firstColumn ? "1" : "0"),
            ("w:lastColumn", look.lastColumn ? "1" : "0"),
            ("w:noHBand", look.noHBand ? "1" : "0"),
            ("w:noVBand", look.noVBand ? "1" : "0")
        ]))
        return tblPrChildren
    }

    private mutating func serializeTableCell(
        _ cell: WordTableCell,
        column: Int,
        widths: [Double],
        keepsGrid: Bool,
        part: String,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let span = cell.columnSpan
        let cellWidth = (column..<max(column, min(column + span, widths.count))).reduce(0.0) { $0 + widths[$1] }
        var properties = modeledCellProperties(cell, width: cellWidth)
        if let source = cell.source.value {
            properties = WordPropertyPreservation.merged(
                original: imported(source.properties("tcPr"), from: source.token),
                current: properties,
                baseline: modeledCellProperties(source.original, width: keepsGrid ? cellWidth : nil),
                order: WordPropertyPreservation.cellOrder
            )
        }

        let innerPadH = (cell.padding?.left ?? 5.4) + (cell.padding?.right ?? 5.4)
        let innerWidth = max(1, cellWidth - innerPadH)
        var body = try serializeBlocks(
            cell.blocks,
            part: part,
            pageTextWidth: innerWidth,
            comments: &comments
        )
        // WordprocessingML requires every table cell to end with a paragraph.
        if !Self.endsWithParagraph(body) {
            body.append(SwiftOfficeCore.XMLElement("w:p"))
        }
        return SwiftOfficeCore.XMLElement(
            "w:tc",
            elements: [SwiftOfficeCore.XMLElement("w:tcPr", elements: properties)] + body
        )
    }

    static func endsWithParagraph(_ elements: [SwiftOfficeCore.XMLElement]) -> Bool {
        guard let last = elements.last(where: { WordRangeMarkup.classify($0) == nil }) else { return false }
        if last.localName == "sdt" { return endsWithParagraph(last.firstChild(localName: "sdtContent")?.elementChildren ?? []) }
        return last.localName == "p"
    }

    /// `width` is `nil` when the grid changed under the cell, which marks its source `w:tcW` as stale.
    private func modeledCellProperties(_ cell: WordTableCell, width: Double?) -> [SwiftOfficeCore.XMLElement] {
        let span = cell.columnSpan
        var properties = width.map {
            [SwiftOfficeCore.XMLElement("w:tcW", [("w:w", WordXML.twips($0)), ("w:type", "dxa")])]
        } ?? [SwiftOfficeCore.XMLElement("w:tcW")]
        if span > 1 {
            properties.append(SwiftOfficeCore.XMLElement("w:gridSpan", [("w:val", String(span))]))
        }
        if let merge = cell.verticalMerge {
            let attrs = merge == .restart ? [("w:val", "restart")] : []
            properties.append(SwiftOfficeCore.XMLElement("w:vMerge", attrs))
        }
        if let cellBdrs = cell.borders,
           let bdrEl = serializeBorders(name: "w:tcBorders", borders: cellBdrs, includeInside: false) {
            properties.append(bdrEl)
        }
        if let fill = cell.backgroundColor.flatMap(\.hexString) {
            properties.append(SwiftOfficeCore.XMLElement(
                "w:shd",
                [("w:val", "clear"), ("w:color", "auto"), ("w:fill", fill)]
            ))
        }
        if let cellPad = cell.padding {
            properties.append(serializeCellPadding(name: "w:tcMar", padding: cellPad))
        }
        if let textDir = cell.textDirection {
            properties.append(SwiftOfficeCore.XMLElement("w:textDirection", [("w:val", textDir.ooxmlValue)]))
        }
        if let vAlign = cell.verticalAlignment {
            properties.append(SwiftOfficeCore.XMLElement("w:vAlign", [("w:val", vAlign.rawValue)]))
        }
        return properties
    }
}

extension WordTableRow {
    /// Made without any cell, unlike a row of a file, which can have cells that the model does not show.
    var isUnwritable: Bool { cells.isEmpty && source.value == nil }
}
