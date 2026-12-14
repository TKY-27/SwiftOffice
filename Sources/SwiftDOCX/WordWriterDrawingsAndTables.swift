import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Drawings (Inline & Floating Anchor)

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
        let cx = String(max(0, Int((spec.width * WordXML.emuPerPoint).rounded())))
        let cy = String(max(0, Int((spec.height * WordXML.emuPerPoint).rounded())))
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
            let hEmu = String(Int((hOffset * WordXML.emuPerPoint).rounded()))
            let vEmu = String(Int((vOffset * WordXML.emuPerPoint).rounded()))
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

    mutating func drawing(_ image: WordImage, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let metadata = try image.asset.inspectMetadata(limits: limits)
        guard metadata.format != .unknown else {
            throw .unsupportedMediaFormat(image.asset.suggestedFileName ?? "unknown")
        }
        let mediaPath: String
        let key = MediaKey(image.asset.data)
        if let reused = mediaPathByDigest[key] {
            mediaPath = reused
        } else {
            var idx = mediaIndex
            let ext = metadata.format.fileExtension
            while package.hasPart("/word/media/image\(idx).\(ext)")
                && !orphanCandidates.contains("/word/media/image\(idx).\(ext)") {
                idx += 1
            }
            mediaPath = "/word/media/image\(idx).\(ext)"
            mediaIndex = idx + 1
            orphanCandidates.remove(mediaPath)
            package.setBinaryPart(
                mediaPath,
                defaultExtensionType: (ext: ext, mime: metadata.format.mimeType),
                data: image.asset.data
            )
            mediaPathByDigest[key] = mediaPath
        }

        let relID = package.addRelationship(
            from: part,
            type: OPCRelationshipTypes.image,
            target: OPCPackage.relativeTarget(to: mediaPath, from: part)
        )
        let cx = String(max(0, Int((image.width * WordXML.emuPerPoint).rounded())))
        let cy = String(max(0, Int((image.height * WordXML.emuPerPoint).rounded())))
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

    mutating func shapeDrawing(_ shape: WordShape, part: String) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let cx = String(max(0, Int((shape.width * WordXML.emuPerPoint).rounded())))
        let cy = String(max(0, Int((shape.height * WordXML.emuPerPoint).rounded())))
        var xfrmAttrs: [(String, String)] = []
        if shape.rotationDegrees != 0 {
            let rotUnits = Int((shape.rotationDegrees * 60_000).rounded())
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
        if let fillHex = shape.fillColor.flatMap(WordXML.hexColor) {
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
            let innerWidth = max(12, shape.width - shape.padding.left - shape.padding.right)
            var txbxBlocks = try blocks(shape.textBlocks, part: part, pageTextWidth: innerWidth)
            if txbxBlocks.isEmpty { txbxBlocks = [SwiftOfficeCore.XMLElement("w:p")] }
            wspChildren.append(SwiftOfficeCore.XMLElement("wps:txbx", elements: [
                SwiftOfficeCore.XMLElement("w:txbxContent", elements: txbxBlocks)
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
            ("lIns", String(Int((pad.left * WordXML.emuPerPoint).rounded()))),
            ("tIns", String(Int((pad.top * WordXML.emuPerPoint).rounded()))),
            ("rIns", String(Int((pad.right * WordXML.emuPerPoint).rounded()))),
            ("bIns", String(Int((pad.bottom * WordXML.emuPerPoint).rounded()))),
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
        if let strokeHex = shape.strokeColor.flatMap(WordXML.hexColor), shape.strokeWidth > 0 {
            let wEmu = String(max(3_175, Int((shape.strokeWidth * WordXML.emuPerPoint).rounded())))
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

    mutating func chartDrawing(
        _ wordChart: WordChart,
        part: String
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let chartPath: String
        if let preserved = wordChart.preservedChartPart,
           preserved.chart == wordChart.chart,
           package.hasPart(preserved.chartPath),
           !claimedPreservedParts.contains(preserved.chartPath) {
            claimedPreservedParts.insert(preserved.chartPath)
            protectPartAndDependencies(preserved.chartPath)
            chartPath = preserved.chartPath
        } else {
            var cIdx = chartIndex
            while package.hasPart("/word/charts/chart\(cIdx).xml")
                && !orphanCandidates.contains("/word/charts/chart\(cIdx).xml") {
                cIdx += 1
            }
            chartPath = "/word/charts/chart\(cIdx).xml"
            let wbPath = "/word/embeddings/Microsoft_Excel_Worksheet\(cIdx).xlsx"
            chartIndex = cIdx + 1

            orphanCandidates.remove(chartPath)
            orphanCandidates.remove(wbPath)
            package.relationshipsByPart[chartPath] = nil

            let wbData = try DrawingMLChartWorkbookCodec.buildWorkbookData(
                for: wordChart.chart,
                limits: limits
            )
            package.setBinaryPart(
                wbPath,
                contentType: WordContentTypes.workbook,
                defaultExtensionType: (ext: "xlsx", mime: WordContentTypes.workbook),
                data: wbData
            )
            let wbRelID = package.addRelationship(
                from: chartPath,
                type: WordRelationshipTypes.package,
                target: OPCPackage.relativeTarget(to: wbPath, from: chartPath)
            )
            let chartDoc = DrawingMLChartWriter.buildChartDocument(
                for: wordChart.chart,
                workbookRelId: wbRelID
            )
            try package.setXMLPart(chartPath, contentType: WordContentTypes.chart, document: chartDoc)
        }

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

// MARK: - Borders, Cell Padding & Tables

extension WordWriter {
    func serializeBorder(name: String, border: WordBorder?) -> SwiftOfficeCore.XMLElement? {
        guard let border else { return nil }
        if border.style == .none || border.widthPt <= 0 {
            return SwiftOfficeCore.XMLElement(name, [("w:val", "none")])
        }
        let eighths = String(max(2, Int((border.widthPt * 8).rounded())))
        let space = String(max(0, Int(border.spacePt.rounded())))
        let color = border.colorHex.flatMap(WordXML.hexColor) ?? "auto"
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
        let columns = max(1, table.columnCount)
        let widths = table.columnWidths.count == columns
            ? table.columnWidths
            : Array(repeating: max(1, pageTextWidth) / Double(columns), count: columns)

        let tblPr = buildTableProperties(for: table)
        let grid = SwiftOfficeCore.XMLElement("w:tblGrid", elements: widths.map {
            SwiftOfficeCore.XMLElement("w:gridCol", [("w:w", WordXML.twips($0))])
        })

        var rows: [SwiftOfficeCore.XMLElement] = []
        for row in table.rows {
            var rowChildren: [SwiftOfficeCore.XMLElement] = []
            var trPrChildren: [SwiftOfficeCore.XMLElement] = []
            if row.isHeader { trPrChildren.append(SwiftOfficeCore.XMLElement("w:tblHeader")) }
            if row.cantSplit { trPrChildren.append(SwiftOfficeCore.XMLElement("w:cantSplit")) }
            if let h = row.height, h > 0 {
                var hAttrs = [("w:val", WordXML.twips(h))]
                if row.isExactHeight { hAttrs.append(("w:hRule", "exact")) }
                trPrChildren.append(SwiftOfficeCore.XMLElement("w:trHeight", hAttrs))
            }
            if !trPrChildren.isEmpty {
                rowChildren.append(SwiftOfficeCore.XMLElement("w:trPr", elements: trPrChildren))
            }

            var column = 0
            for cell in row.cells {
                let tc = try serializeTableCell(
                    cell,
                    column: column,
                    widths: widths,
                    part: part,
                    comments: &comments
                )
                rowChildren.append(tc)
                column += max(1, cell.columnSpan)
            }
            rows.append(SwiftOfficeCore.XMLElement("w:tr", elements: rowChildren))
        }
        return SwiftOfficeCore.XMLElement("w:tbl", elements: [tblPr, grid] + rows)
    }

    private mutating func buildTableProperties(for table: WordTable) -> SwiftOfficeCore.XMLElement {
        var tblPrChildren: [SwiftOfficeCore.XMLElement] = []
        let hasCustomTableStyle: Bool
        var usesTableGridStyle = false
        if let customStyle = table.styleID, !customStyle.isEmpty, styles.hasStyle(id: customStyle) {
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblStyle", [("w:val", customStyle)]))
            hasCustomTableStyle = styles.hasTableStyle(id: customStyle)
        } else {
            hasCustomTableStyle = false
            if table.hasBorders, styles.isNewPart || styles.hasStyle(id: "TableGrid") {
                tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblStyle", [("w:val", styles.tableGridID())]))
                usesTableGridStyle = true
            }
        }

        if table.isRightToLeft {
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:bidiVisual"))
        }
        tblPrChildren.append(SwiftOfficeCore.XMLElement("w:tblW", [("w:w", "0"), ("w:type", "auto")]))
        if let align = table.alignment {
            let val = align == .justify ? "both" : align.rawValue
            tblPrChildren.append(SwiftOfficeCore.XMLElement("w:jc", [("w:val", val)]))
        }

        if let explicitBorders = table.borders,
           let bdrEl = serializeBorders(name: "w:tblBorders", borders: explicitBorders, includeInside: true) {
            tblPrChildren.append(bdrEl)
        } else if table.hasBorders && !hasCustomTableStyle && !usesTableGridStyle {
            if let bdrEl = serializeBorders(
                name: "w:tblBorders",
                borders: WordBorders.all(WordBorder(style: .single, widthPt: 0.5)),
                includeInside: true
            ) {
                tblPrChildren.append(bdrEl)
            }
        } else if hasCustomTableStyle {
            if !table.hasBorders,
               let customStyle = table.styleID,
               styles.tableStyleHasVisibleBorders(id: customStyle) {
                let noneBorders = WordBorders.all(WordBorder(style: .none, widthPt: 0))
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
        return SwiftOfficeCore.XMLElement("w:tblPr", elements: tblPrChildren)
    }

    private mutating func serializeTableCell(
        _ cell: WordTableCell,
        column: Int,
        widths: [Double],
        part: String,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let span = max(1, cell.columnSpan)
        let cellWidth = (column..<min(column + span, widths.count)).reduce(0.0) { $0 + widths[$1] }
        var properties = [
            SwiftOfficeCore.XMLElement("w:tcW", [("w:w", WordXML.twips(cellWidth)), ("w:type", "dxa")])
        ]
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
        if let fill = cell.backgroundColor.flatMap(WordXML.hexColor) {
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

        let innerPadH = (cell.padding?.left ?? 5.4) + (cell.padding?.right ?? 5.4)
        let innerWidth = max(1, cellWidth - innerPadH)
        var body = try serializeBlocks(
            cell.blocks,
            part: part,
            pageTextWidth: innerWidth,
            comments: &comments
        )
        // WordprocessingML requires every table cell to end with a paragraph.
        if body.last?.localName != "p" {
            body.append(SwiftOfficeCore.XMLElement("w:p"))
        }
        return SwiftOfficeCore.XMLElement(
            "w:tc",
            elements: [SwiftOfficeCore.XMLElement("w:tcPr", elements: properties)] + body
        )
    }
}
