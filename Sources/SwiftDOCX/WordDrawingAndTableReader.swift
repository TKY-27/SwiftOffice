import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordPartReader Drawings (Inline and Floating Anchor), Tables, Borders and XML Helpers

extension WordPartReader {
    private static func parseBorder(
        _ element: SwiftOfficeCore.XMLElement?,
        theme: WordThemeMap
    ) -> WordBorder? {
        guard let element else { return nil }
        let rawVal = element.attribute(localName: "val") ?? "none"
        if rawVal == "none" || rawVal == "nil" {
            return WordBorder(style: .none, width: 0)
        }
        let style: WordBorderStyle = switch rawVal {
        case "double": .double
        case "dotted": .dotted
        case "dashed", "dashSmallGap": .dashed
        case "thick": .thick
        case "triple": .triple
        case "wave", "wavyDouble": .wave
        default: .single
        }
        let eighths = element.attribute(localName: "sz").flatMap(Double.init) ?? 4
        let space = element.attribute(localName: "space").flatMap(Double.init) ?? 0
        let color = theme.resolveColor(element, valAttribute: "color")
        return WordBorder(style: style, width: max(0.25, eighths / 8), color: color, space: space)
    }

    static func parseBordersStatic(
        _ container: SwiftOfficeCore.XMLElement,
        theme: WordThemeMap
    ) -> WordBorders? {
        let top = parseBorder(container.firstChild(localName: "top"), theme: theme)
        let bottom = parseBorder(container.firstChild(localName: "bottom"), theme: theme)
        let left = parseBorder(
            container.firstChild(localName: "left") ?? container.firstChild(localName: "start"),
            theme: theme
        )
        let right = parseBorder(
            container.firstChild(localName: "right") ?? container.firstChild(localName: "end"),
            theme: theme
        )
        let insideH = parseBorder(container.firstChild(localName: "insideH"), theme: theme)
        let insideV = parseBorder(container.firstChild(localName: "insideV"), theme: theme)
        if top == nil && bottom == nil && left == nil && right == nil && insideH == nil && insideV == nil {
            return nil
        }
        return WordBorders(
            top: top, bottom: bottom, left: left, right: right,
            insideHorizontal: insideH, insideVertical: insideV
        )
    }

    private func isDefaultGridBorders(_ borders: WordBorders) -> Bool {
        let edges = [
            borders.top, borders.bottom, borders.left, borders.right,
            borders.insideHorizontal, borders.insideVertical
        ]
        guard edges.allSatisfy({ $0 != nil }) else { return false }
        return edges.compactMap { $0 }.allSatisfy {
            $0.style == .single && abs($0.width - 0.5) < 0.01 && $0.color == nil && $0.space == 0
        }
    }

    /// Inherited stops that `w:val="clear"` entries remove.
    static func parseClearedTabStops(_ tabs: SwiftOfficeCore.XMLElement) -> [Double] {
        tabs.children(localName: "tab")
            .filter { $0.attribute(localName: "val") == "clear" }
            .compactMap { $0.points("pos") }
    }

    static func parseTabStops(_ tabs: SwiftOfficeCore.XMLElement) -> [WordTabStop] {
        var result: [WordTabStop] = []
        for tab in tabs.children(localName: "tab") {
            let rawAlign = tab.attribute(localName: "val") ?? "left"
            if rawAlign == "clear" || rawAlign == "bar" { continue }
            guard let posPt = tab.points("pos") else { continue }
            let align: WordTabStopAlignment = switch rawAlign {
            case "center": .center
            case "right", "end": .right
            case "decimal": .decimal
            default: .left
            }
            let leader: WordTabLeader = switch tab.attribute(localName: "leader") ?? "none" {
            case "dot": .dot
            case "hyphen", "middleDot": .hyphen
            case "underscore", "heavy": .underscore
            default: .none
            }
            result.append(WordTabStop(position: posPt, alignment: align, leader: leader))
        }
        return result
    }

    // MARK: - Anchor Placement and Drawings (Images, Charts, Shapes and Preserved Diagrams)

    struct ParsedAnchorPlacement {
        var placement: WordImagePlacement = .inline
        var horizontalAnchor: WordHorizontalAnchor = .column
        var verticalAnchor: WordVerticalAnchor = .paragraph
        var preservedWrapPolygon: SwiftOfficeCore.XMLElement?
    }

    static func parseAnchorPlacement(
        _ container: SwiftOfficeCore.XMLElement,
        isAnchor: Bool
    ) -> ParsedAnchorPlacement {
        guard isAnchor else { return ParsedAnchorPlacement() }
        var out = ParsedAnchorPlacement()
        let posH = container.firstChild(localName: "positionH")
        let posV = container.firstChild(localName: "positionV")
        if let rawHRel = posH?.attribute(localName: "relativeFrom"),
           let parsedH = WordHorizontalAnchor(rawValue: rawHRel) {
            out.horizontalAnchor = parsedH
        }
        if let rawVRel = posV?.attribute(localName: "relativeFrom"),
           let parsedV = WordVerticalAnchor(rawValue: rawVRel) {
            out.verticalAnchor = parsedV
        }
        let hRaw = posH?.firstChild(localName: "posOffset")?.textContent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hOffsetEMU = hRaw.flatMap(Double.init) ?? 0
        let vRaw = posV?.firstChild(localName: "posOffset")?.textContent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let vOffsetEMU = vRaw.flatMap(Double.init) ?? 0

        let behindAttr = container.attribute(localName: "behindDoc")?.lowercased()
        let isBehindDoc = behindAttr == "1" || behindAttr == "true"

        let wrap: WordWrapMode
        if container.firstChild(localName: "wrapSquare") != nil {
            wrap = .square
        } else if let tight = container.firstChild(localName: "wrapTight") {
            wrap = .tight
            out.preservedWrapPolygon = tight.firstChild(localName: "wrapPolygon")
        } else if let through = container.firstChild(localName: "wrapThrough") {
            wrap = .through
            out.preservedWrapPolygon = through.firstChild(localName: "wrapPolygon")
        } else if container.firstChild(localName: "wrapTopAndBottom") != nil {
            wrap = .topAndBottom
        } else if isBehindDoc {
            wrap = .behindText
        } else {
            wrap = .inFrontOfText
        }
        out.placement = .floating(
            horizontalOffset: hOffsetEMU / WordXML.emuPerPoint,
            verticalOffset: vOffsetEMU / WordXML.emuPerPoint,
            wrap: wrap
        )
        return out
    }

    /// `run` is the element around the drawing.
    func parseDrawing(
        _ drawing: SwiftOfficeCore.XMLElement,
        in run: SwiftOfficeCore.XMLElement
    ) throws(OfficeError) -> WordInline? {
        let isAnchor = drawing.firstChild(localName: "anchor") != nil
        guard let container = drawing.firstChild(localName: "inline") ?? drawing.firstChild(localName: "anchor") else {
            return .preserved(makePreservedElement(from: drawing))
        }
        let extent = container.firstChild(localName: "extent")
        let widthPt = (extent?.attribute(localName: "cx").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        let heightPt = (extent?.attribute(localName: "cy").flatMap(Double.init) ?? 0) / WordXML.emuPerPoint
        let docPr = container.firstChild(localName: "docPr")
        let rawAlt = docPr?.attribute(localName: "descr") ?? docPr?.attribute(localName: "title")
        let altText = (rawAlt?.isEmpty == false) ? rawAlt : nil
        let anchorInfo = Self.parseAnchorPlacement(container, isAnchor: isAnchor)

        let content = container.firstChild(localName: "graphic")?.firstChild(localName: "graphicData")
        if let box = content?.firstChild(localName: "wsp"), Self.isTextBox(box) {
            // What the box contains is part of its text, so it comes before the search for charts and pictures.
            return .shape(try sourcedShape(
                box, drawing: drawing, run: run, widthPt: widthPt, heightPt: heightPt, altText: altText, anchorInfo
            ))
        }

        // 1. ChartML (`c:chart`)
        if let chartEl = container.firstDescendant(localName: "chart"),
           let chartRelID = chartEl.attribute(localName: "id"),
           let rel = relationships[chartRelID], !rel.isExternal {
            let chartPath = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
            if let chartRoot = try package.chartRoot(chartPath, limits: limits) {
                let valueLookup = makeEmbeddedWorkbookLookup(forChartPart: chartPath)
                if let slideChart = DrawingMLChartReader.read(
                    chartRoot,
                    values: valueLookup,
                    preferReferencedValues: false
                ) {
                    var wordChart = WordChart(
                        slideChart,
                        width: widthPt > 0 ? widthPt : 432,
                        height: heightPt > 0 ? heightPt : 252,
                        altText: altText,
                        placement: anchorInfo.placement,
                        horizontalAnchor: anchorInfo.horizontalAnchor,
                        verticalAnchor: anchorInfo.verticalAnchor
                    )
                    wordChart.chartSource = ChartSource(path: chartPath, package: package, chart: slideChart)
                    wordChart.preservedWrapPolygon = anchorInfo.preservedWrapPolygon
                    wordChart.source.value = WordSource(
                        [drawing], original: wordChart, partPath: partPath, origin: origins.next(), run: run
                    )
                    return .chart(wordChart)
                }
            }
        }

        // 2. Group shapes (`wpg:wgp`), SmartArt (`dgm:relIds`), or Canvases (`wpc:wpc`) -> preserve losslessly
        if container.firstDescendant(localName: "relIds") != nil
            || container.firstDescendant(localName: "wgp") != nil
            || container.firstDescendant(localName: "wpc") != nil {
            return .preserved(makePreservedElement(from: drawing, isDrawing: true))
        }

        // 3. Raster / Vector Picture (`a:blip`)
        if let blip = container.firstDescendant(localName: "blip") {
            if let asset = pictureAsset(blip) {
                var img = WordImage(
                    image: asset,
                    width: widthPt,
                    height: heightPt,
                    altText: altText,
                    placement: anchorInfo.placement,
                    horizontalAnchor: anchorInfo.horizontalAnchor,
                    verticalAnchor: anchorInfo.verticalAnchor
                )
                img.preservedWrapPolygon = anchorInfo.preservedWrapPolygon
                img.source.value = WordSource([drawing], original: img, partPath: partPath, origin: origins.next(), run: run)
                return .image(img)
            }
        }

        // 4. WordprocessingShape (`wps:wsp`)
        if let wsp = container.firstDescendant(localName: "wsp") {
            return .shape(try sourcedShape(
                wsp, drawing: drawing, run: run, widthPt: widthPt, heightPt: heightPt, altText: altText, anchorInfo
            ))
        }

        return .preserved(makePreservedElement(from: drawing))
    }

    /// The picture that an `a:blip` or `v:imagedata` shows; `nil` when it is only linked or missing.
    func pictureAsset(_ blip: SwiftOfficeCore.XMLElement) -> ImageAsset? {
        let id = blip.attribute(localName: "embed") ?? blip.firstDescendant(localName: "svgBlip")?.attribute(localName: "embed")
            ?? blip[attribute: "r:id"] ?? blip.attribute(localName: "relid")
        guard let id, let rel = relationships[id], !rel.isExternal else { return nil }
        let path = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
        guard let data = package.partData(path) else { return nil }
        let fileName = (path as NSString).lastPathComponent
        let ext = (fileName as NSString).pathExtension.lowercased()
        let format = ext == "jpg" ? .jpeg : ImageFormat.allCases.first { $0.fileExtension == ext && $0 != .unknown }
        return ImageAsset(data: data, formatHint: format, suggestedFileName: fileName)
    }

    /// Whether `shape` holds text. One that is only filled with a picture reads as that picture.
    private static func isTextBox(_ shape: SwiftOfficeCore.XMLElement) -> Bool {
        guard let text = shape.firstChild(localName: "txbx")?.firstChild(localName: "txbxContent") else { return false }
        return shape.firstChild(localName: "spPr")?.firstChild(localName: "blipFill") == nil
            || text.firstDescendant(localName: "r") != nil
    }

    private func sourcedShape(
        _ wsp: SwiftOfficeCore.XMLElement,
        drawing: SwiftOfficeCore.XMLElement,
        run: SwiftOfficeCore.XMLElement,
        widthPt: Double,
        heightPt: Double,
        altText: String?,
        _ anchorInfo: ParsedAnchorPlacement
    ) throws(OfficeError) -> WordShape {
        var shape = try parseWordShape(wsp, widthPt: widthPt, heightPt: heightPt, altText: altText, anchorInfo: anchorInfo)
        shape.source.value = WordSource([drawing], original: shape, partPath: partPath, origin: origins.next(), run: run)
        return shape
    }

    func parseWordShape(
        _ wsp: SwiftOfficeCore.XMLElement,
        widthPt: Double,
        heightPt: Double,
        altText: String?,
        anchorInfo: ParsedAnchorPlacement
    ) throws(OfficeError) -> WordShape {
        let spPr = wsp.firstChild(localName: "spPr")
        var preset: PresetGeometry = .rectangle
        var customGeom: CustomGeometry?
        if let prstStr = spPr?.firstChild(localName: "prstGeom")?.attribute(localName: "prst") {
            preset = PresetGeometry(prstStr)
        } else if let custEl = spPr?.firstChild(localName: "custGeom") {
            customGeom = try? CustomGeometry(xmlElement: custEl)
        }

        // What the shape does not say comes from its style. Without one, it has no fill and no line.
        let style = wsp.firstChild(localName: "style")
        func styled(_ name: String, _ color: OfficeColor) -> OfficeColor? {
            let reference = style?.firstChild(localName: name)
            let index = reference?.attribute(localName: "idx")
            return index == nil || index == "0" ? nil : resolveDrawingMLColor(reference) ?? color
        }
        var fillColor = styled("fillRef", "4472C4")
        if spPr?.firstChild(localName: "noFill") != nil || spPr?.firstChild(localName: "blipFill") != nil {
            fillColor = nil
        } else if let solid = spPr?.firstChild(localName: "solidFill") {
            fillColor = resolveDrawingMLColor(solid)
        } else if let stops = spPr?.firstChild(localName: "gradFill")?.firstChild(localName: "gsLst")?.children(localName: "gs") {
            // The model has one colour: the one in the middle.
            func distance(_ stop: SwiftOfficeCore.XMLElement) -> Double {
                abs((DrawingMLColorReader.percentageThousandths(stop.attribute(localName: "pos")) ?? 0) - 50_000)
            }
            fillColor = resolveDrawingMLColor(stops.min { distance($0) < distance($1) })
        }

        var strokeColor = styled("lnRef", "2F528F")
        var strokeWidth = 1.0
        var isDashed = false
        if let ln = spPr?.firstChild(localName: "ln") {
            if let wEmu = ln.attribute(localName: "w").flatMap(Double.init) {
                strokeWidth = wEmu / WordXML.emuPerPoint
            }
            if ln.firstChild(localName: "noFill") != nil {
                strokeColor = nil
            } else if let solid = ln.firstChild(localName: "solidFill") {
                strokeColor = resolveDrawingMLColor(solid)
            }
            if let dashVal = ln.firstChild(localName: "prstDash")?.attribute(localName: "val"),
               dashVal != "solid" {
                isDashed = true
            }
        }

        let rotation = (spPr?.firstChild(localName: "xfrm")?.attribute(localName: "rot").flatMap(Double.init) ?? 0)
            / 60_000.0

        var vAlign: WordVerticalAlignment = .top
        var padding = WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2)
        if let bodyPr = wsp.firstChild(localName: "bodyPr") {
            switch bodyPr.attribute(localName: "anchor") {
            case "ctr": vAlign = .center
            case "b": vAlign = .bottom
            default: vAlign = .top
            }
            if let lIns = bodyPr.attribute(localName: "lIns").flatMap(Double.init) {
                padding.left = lIns / WordXML.emuPerPoint
            }
            if let rIns = bodyPr.attribute(localName: "rIns").flatMap(Double.init) {
                padding.right = rIns / WordXML.emuPerPoint
            }
            if let tIns = bodyPr.attribute(localName: "tIns").flatMap(Double.init) {
                padding.top = tIns / WordXML.emuPerPoint
            }
            if let bIns = bodyPr.attribute(localName: "bIns").flatMap(Double.init) {
                padding.bottom = bIns / WordXML.emuPerPoint
            }
        }

        var textBlocks: [WordBlock] = []
        if let txbxContent = wsp.firstDescendant(localName: "txbxContent") {
            textBlocks = try blocks(in: txbxContent.elementChildren)
        }

        // Horizontal and vertical lines have no height or no width, and some connectors have neither.
        let isLine = WordShape.isLine(preset)
        var shape = WordShape(
            geometry: preset,
            customGeometry: customGeom,
            width: widthPt > 0 || isLine ? widthPt : 120,
            height: heightPt > 0 || isLine ? heightPt : 60,
            fillColor: fillColor,
            fillImage: spPr?.firstChild(localName: "blipFill")?.firstChild(localName: "blip").flatMap(pictureAsset),
            strokeColor: strokeColor,
            strokeWidth: strokeWidth,
            isDashed: isDashed,
            rotation: rotation,
            verticalAlignment: vAlign,
            padding: padding,
            textBlocks: textBlocks,
            altText: altText,
            placement: anchorInfo.placement,
            horizontalAnchor: anchorInfo.horizontalAnchor,
            verticalAnchor: anchorInfo.verticalAnchor
        )
        shape.preservedWrapPolygon = anchorInfo.preservedWrapPolygon
        shape.styleTextColor = resolveDrawingMLColor(style?.firstChild(localName: "fontRef"))
        return shape
    }

    /// The colour in `container` with its changes such as shades. What is see-through mixes with white paper.
    private func resolveDrawingMLColor(_ container: SwiftOfficeCore.XMLElement?) -> OfficeColor? {
        guard let color = container.flatMap(DrawingMLColorReader.read),
              let rgb = theme.drawingTheme.resolveColor(color), rgb.alpha > 0 else { return nil }
        return OfficeColor(onPaper: rgb)
    }

    private func makeEmbeddedWorkbookLookup(forChartPart chartPath: String) -> (@Sendable (String) -> [String])? {
        let chartRels = package.relationships(for: chartPath)
        guard let wbRel = chartRels.first(where: { !$0.isExternal && $0.target.lowercased().hasSuffix(".xlsx") }) else {
            return nil
        }
        let wbPath = OPCPackage.resolveTarget(wbRel.target, relativeTo: chartPath)
        guard let wbData = package.partData(wbPath) else {
            return nil
        }
        return DrawingMLChartWorkbookCodec.makeLookup(workbookData: wbData, limits: limits)
    }

    // MARK: - Tables

    func table(
        _ element: SwiftOfficeCore.XMLElement,
        activeComments: inout [Int],
        seenOverrideNums: inout Set<Int>
    ) throws(OfficeError) -> WordTable {
        let tblPr = element.firstChild(localName: "tblPr")
        let grid = element.firstChild(localName: "tblGrid")
        var table = tableProperties(tblPr, grid: grid)
        let tableStylePadding = styles.resolved.resolvedTableStyle(
            for: tblPr?.firstChild(localName: "tblStyle")?.attribute(localName: "val")
        )?.cellPadding
        let padding = table.cellPadding ?? tableStylePadding ?? .wordDefault

        for rowItem in tableItems(element.elementChildren, localName: "tr") {
            let row = rowItem.element
            Self.followComments(in: rowItem.leading, active: &activeComments)
            let trPr = row.firstChild(localName: "trPr")
            var tableRow = Self.rowProperties(trPr)
            for cellItem in tableItems(row.elementChildren, localName: "tc") {
                let cell = cellItem.element
                Self.followComments(in: cellItem.leading, active: &activeComments)
                let tcPr = cell.firstChild(localName: "tcPr")
                var tableCell = cellProperties(tcPr, padding: padding)
                tableCell.blocks = try blocks(
                    in: cell.elementChildren,
                    activeComments: &activeComments,
                    seenOverrideNums: &seenOverrideNums
                )
                var previous = tcPr?.firstChild(localName: "tcPrChange").map {
                    cellProperties($0.firstChild(localName: "tcPr"), padding: padding)
                }
                if let revision = tcPr?.firstChild(localName: "cellMerge") {
                    if previous == nil { previous = tableCell }
                    previous?.verticalMerge = WordRevisionMarkup.mergeState(revision.attribute(localName: "vMergeOrig"))
                }
                tableCell.source.value = WordSource(
                    [cell], original: tableCell, partPath: partPath, origin: origins.next(),
                    leading: cellItem.leading, trailing: cellItem.trailing, control: cellItem.control, previous: previous
                )
                tableRow.cells.append(tableCell)
                Self.followComments(in: cellItem.trailing, active: &activeComments)
            }
            let previous = trPr?.firstChild(localName: "trPrChange").map {
                Self.rowProperties($0.firstChild(localName: "trPr"))
            }
            tableRow.source.value = WordSource(
                [row], original: tableRow, partPath: partPath, origin: origins.next(),
                leading: rowItem.leading, trailing: rowItem.trailing, control: rowItem.control, previous: previous
            )
            table.rows.append(tableRow)
            Self.followComments(in: rowItem.trailing, active: &activeComments)
        }
        return table
    }

    /// Comments may begin and end between rows and cells.
    private static func followComments(in markers: [SwiftOfficeCore.XMLElement], active: inout [Int]) {
        for marker in markers where marker.localName.hasPrefix("commentRange") {
            guard let id = marker.attribute(localName: "id").flatMap(Int.init) else { continue }
            active.removeAll { $0 == id }
            if marker.localName.hasSuffix("Start") { active.append(id) }
        }
    }

    /// The table properties and column widths that tracked formatting changes replaced.
    func previousTable(_ element: SwiftOfficeCore.XMLElement) -> WordTable? {
        let tblPr = element.firstChild(localName: "tblPr")
        let grid = element.firstChild(localName: "tblGrid")
        let propertyChange = tblPr?.firstChild(localName: "tblPrChange")
        let gridChange = grid?.firstChild(localName: "tblGridChange")
        guard propertyChange != nil || gridChange != nil else { return nil }
        return tableProperties(
            propertyChange.map { $0.firstChild(localName: "tblPr") } ?? tblPr,
            grid: gridChange.map { $0.firstChild(localName: "tblGrid") } ?? grid
        )
    }

    private func tableProperties(_ tblPr: SwiftOfficeCore.XMLElement?, grid: SwiftOfficeCore.XMLElement?) -> WordTable {
        var table = WordTable(hasBorders: hasTableBorders(tblPr))
        table.columnWidths = grid?.children(localName: "gridCol").map { $0.points("w") ?? 0 } ?? []
        guard let tblPr else { return table }
        if let styleVal = tblPr.firstChild(localName: "tblStyle")?.attribute(localName: "val"),
           styleVal != "TableNormal", styleVal != "TableGrid" {
            table.styleID = styleVal
        }
        if let jcVal = tblPr.firstChild(localName: "jc")?.attribute(localName: "val") {
            table.alignment = Self.alignment(jcVal)
        }
        if let bidiVis = tblPr.firstChild(localName: "bidiVisual") {
            table.isRightToLeft = WordXML.isOn(bidiVis)
        }
        if let tblBorders = tblPr.firstChild(localName: "tblBorders"),
           let parsed = Self.parseBordersStatic(tblBorders, theme: theme),
           !isDefaultGridBorders(parsed) {
            let anyVisible = [
                parsed.top, parsed.bottom, parsed.left, parsed.right,
                parsed.insideHorizontal, parsed.insideVertical
            ].compactMap { $0 }.contains { $0.style != .none && $0.width > 0 }
            if anyVisible {
                table.borders = parsed
            }
        }
        if let tblMar = tblPr.firstChild(localName: "tblCellMar") {
            table.cellPadding = Self.parseCellPaddingStatic(tblMar)
        }
        if let lookEl = tblPr.firstChild(localName: "tblLook") {
            table.tableLook = Self.parseTableLook(lookEl)
        }
        return table
    }

    private static func rowProperties(_ trPr: SwiftOfficeCore.XMLElement?) -> WordTableRow {
        var row = WordTableRow(isHeader: trPr?.firstChild(localName: "tblHeader").map { WordXML.isOn($0) } ?? false)
        if let trHeight = trPr?.firstChild(localName: "trHeight") {
            row.height = trHeight.points("val")
            row.isExactHeight = trHeight.attribute(localName: "hRule") == "exact"
        }
        if let keepsTogether = trPr?.firstChild(localName: "cantSplit") {
            row.keepsTogether = WordXML.isOn(keepsTogether)
        }
        return row
    }

    private func cellProperties(_ tcPr: SwiftOfficeCore.XMLElement?, padding: WordCellPadding) -> WordTableCell {
        var cell = WordTableCell()
        cell.columnSpan = tcPr?.firstChild(localName: "gridSpan")?.intValue ?? 1
        if let merge = tcPr?.firstChild(localName: "vMerge") {
            cell.verticalMerge = merge.attribute(localName: "val") == "restart" ? .restart : .continue
        } else if let revision = tcPr?.firstChild(localName: "cellMerge") {
            cell.verticalMerge = WordRevisionMarkup.mergeState(revision.attribute(localName: "vMerge"))
        }
        if let shd = tcPr?.firstChild(localName: "shd") {
            cell.backgroundColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
        }
        if let tcBorders = tcPr?.firstChild(localName: "tcBorders") {
            cell.borders = Self.parseBordersStatic(tcBorders, theme: theme)
        }
        if let tcMar = tcPr?.firstChild(localName: "tcMar") {
            cell.padding = Self.parseCellPaddingStatic(tcMar, inheriting: padding)
        }
        if let textDir = tcPr?.firstChild(localName: "textDirection")?.attribute(localName: "val") {
            cell.textDirection = Self.parseTextDirection(textDir)
        }
        if let vAlign = tcPr?.firstChild(localName: "vAlign")?.attribute(localName: "val") {
            cell.verticalAlignment = WordVerticalAlignment(rawValue: vAlign)
        }
        return cell
    }

    static func parseCellPaddingStatic(
        _ container: SwiftOfficeCore.XMLElement,
        inheriting base: WordCellPadding = .wordDefault
    ) -> WordCellPadding? {
        let top = container.firstChild(localName: "top")?.points("w")
        let bottom = container.firstChild(localName: "bottom")?.points("w")
        let left = (container.firstChild(localName: "left") ?? container.firstChild(localName: "start"))?.points("w")
        let right = (container.firstChild(localName: "right") ?? container.firstChild(localName: "end"))?.points("w")
        guard top != nil || bottom != nil || left != nil || right != nil else { return nil }
        return WordCellPadding(
            top: top ?? base.top, bottom: bottom ?? base.bottom, left: left ?? base.left, right: right ?? base.right
        )
    }

    private static func parseTableLook(_ element: SwiftOfficeCore.XMLElement) -> WordTableLook {
        var look = WordTableLook()
        let mask = element.attribute(localName: "val").flatMap { Int($0, radix: 16) }
        func flag(_ attr: String, bit: Int, fallback: Bool) -> Bool {
            if let raw = element.attribute(localName: attr)?.lowercased() {
                return !["0", "false", "off"].contains(raw)
            }
            if let mask { return (mask & bit) != 0 }
            return fallback
        }
        look.firstRow = flag("firstRow", bit: 0x0020, fallback: true)
        look.lastRow = flag("lastRow", bit: 0x0040, fallback: false)
        look.firstColumn = flag("firstColumn", bit: 0x0080, fallback: true)
        look.lastColumn = flag("lastColumn", bit: 0x0100, fallback: false)
        look.noHBand = flag("noHBand", bit: 0x0200, fallback: false)
        look.noVBand = flag("noVBand", bit: 0x0400, fallback: true)
        return look
    }

    private func hasTableBorders(_ tblPr: SwiftOfficeCore.XMLElement?) -> Bool {
        if let borders = tblPr?.firstChild(localName: "tblBorders") {
            return borders.elementChildren.contains {
                !["none", "nil"].contains(($0.attribute(localName: "val") ?? "none").lowercased())
            }
        }
        guard let styleID = tblPr?.firstChild(localName: "tblStyle")?.attribute(localName: "val"),
              !styleID.isEmpty,
              styleID != "TableNormal" else {
            return false
        }
        if let resolved = styles.resolved.resolvedTableStyle(for: styleID) {
            return resolved.hasAnyVisibleBorder
        }
        return styleID == "TableGrid"
    }

    private struct TableItem {
        let element: SwiftOfficeCore.XMLElement
        var leading: [SwiftOfficeCore.XMLElement] = []
        var trailing: [SwiftOfficeCore.XMLElement] = []
        let control: WordContentControlInfo?
    }

    /// The rows or cells in `elements`, with the content controls around them and the range markers next to them.
    private func tableItems(
        _ elements: [SwiftOfficeCore.XMLElement],
        localName: String,
        control: WordContentControlInfo? = nil
    ) -> [TableItem] {
        var items: [TableItem] = []
        var pending: [SwiftOfficeCore.XMLElement] = []
        for element in elements.flatMap({ Self.unwrappedShallowly($0, inScopeNamespaces: inScopeNamespaces) }) {
            var found: [TableItem] = []
            switch element.localName {
            case localName:
                found = [TableItem(element: element, control: control)]
            case "sdt":
                let content = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
                found = tableItems(content, localName: localName, control: parseSDTInfo(element, parent: control))
            case "customXml":
                found = tableItems(element.elementChildren, localName: localName, control: control)
            default:
                guard let (_, edge) = WordRangeMarkup.classify(element) else { continue }
                if edge == .end, pending.isEmpty, let last = items.indices.last {
                    items[last].trailing.append(element)
                } else {
                    pending.append(element)
                }
            }
            guard !found.isEmpty else { continue }
            found[0].leading = pending + found[0].leading
            pending.removeAll()
            items += found
        }
        if let last = items.indices.last { items[last].trailing += pending }
        return items
    }
}

// MARK: - Shared WordprocessingML and Scoped Relationship Helpers

enum WordXML {
    static let emuPerPoint = 12_700.0

    private static let opcRelationshipLocalNames: Set<String> = [
        "id", "embed", "link", "dm", "lo", "qs", "cs", "pict", "blip", "href"
    ]

    static func isRelationshipAttribute(
        _ attr: SwiftOfficeCore.XMLAttribute,
        inScopeNamespaces: [String: String]
    ) -> Bool {
        guard let prefix = attr.prefix, prefix != "xmlns" else { return false }
        // Drawings often declare the namespace again, in Strict files with its Strict address.
        let uri = (inScopeNamespaces[prefix] ?? WordSchema.knownPrefixURIs[prefix]).map(OPCPackage.transitionalAddress)
        if uri == OPCNamespaces.relationships {
            return opcRelationshipLocalNames.contains(attr.localName)
        }
        if uri == WordSchema.officeNamespace {
            return attr.localName == "relid"
        }
        return false
    }

    static func isOn(_ element: SwiftOfficeCore.XMLElement, attribute: String = "val") -> Bool {
        element.attribute(localName: attribute).map(isOn) ?? (attribute == "val")
    }

    static func isOn(_ value: String) -> Bool { !["0", "false", "off"].contains(value.lowercased()) }

    static func hexColor(_ value: String) -> String? {
        OfficeColor.rgbDigits(value)?.uppercased()
    }

    static let highlightHex: [String: String] = [
        "yellow": "FFFF00", "green": "00FF00", "cyan": "00FFFF", "magenta": "FF00FF",
        "blue": "0000FF", "red": "FF0000", "darkBlue": "000080", "darkCyan": "008080", "darkGreen": "008000",
        "darkMagenta": "800080", "darkRed": "800000", "darkYellow": "808000",
        "darkGray": "808080", "lightGray": "C0C0C0", "black": "000000", "white": "FFFFFF"
    ]

    /// Returns `raw` trimmed if it conforms to XML Schema 1.0 `xs:dateTime`, or `nil` for invalid/zero dates.
    static func normalizedXSDateTime(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tIdx = trimmed.firstIndex(of: "T") else { return nil }
        var dateSlice = Substring(trimmed[..<tIdx])
        if dateSlice.first == "-" { dateSlice = dateSlice.dropFirst() }
        let dateParts = dateSlice.split(separator: "-", omittingEmptySubsequences: false)
        guard dateParts.count == 3,
              dateParts[0].count >= 4,
              !(dateParts[0].count > 4 && dateParts[0].first == "0"),
              dateParts[0].allSatisfy(\.isASCIINumber),
              let year = Int(dateParts[0]), year != 0,
              dateParts[1].count == 2, dateParts[1].allSatisfy(\.isASCIINumber),
              let month = Int(dateParts[1]), (1...12).contains(month),
              dateParts[2].count == 2, dateParts[2].allSatisfy(\.isASCIINumber),
              let day = Int(dateParts[2]), (1...daysInMonth(year: year, month: month)).contains(day) else {
            return nil
        }

        var timeRest = Substring(trimmed[trimmed.index(after: tIdx)...])
        if timeRest.last == "Z" {
            timeRest = timeRest.dropLast()
        } else if let tzIdx = timeRest.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            let tz = timeRest[timeRest.index(after: tzIdx)...].split(separator: ":", omittingEmptySubsequences: false)
            guard tz.count == 2,
                  tz[0].count == 2, tz[0].allSatisfy(\.isASCIINumber),
                  tz[1].count == 2, tz[1].allSatisfy(\.isASCIINumber),
                  let tzh = Int(tz[0]), let tzm = Int(tz[1]),
                  (0...14).contains(tzh), (0...59).contains(tzm),
                  !(tzh == 14 && tzm > 0) else {
                return nil
            }
            timeRest = timeRest[..<tzIdx]
        }

        let timeParts = timeRest.split(separator: ":", omittingEmptySubsequences: false)
        guard timeParts.count == 3,
              timeParts[0].count == 2, timeParts[0].allSatisfy(\.isASCIINumber),
              timeParts[1].count == 2, timeParts[1].allSatisfy(\.isASCIINumber),
              let hour = Int(timeParts[0]), let minute = Int(timeParts[1]) else {
            return nil
        }
        let secFrac = timeParts[2].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(secFrac.count),
              secFrac[0].count == 2, secFrac[0].allSatisfy(\.isASCIINumber),
              let second = Int(secFrac[0]) else {
            return nil
        }
        let fracAllZero: Bool
        if secFrac.count == 2 {
            guard !secFrac[1].isEmpty, secFrac[1].allSatisfy(\.isASCIINumber) else { return nil }
            fracAllZero = secFrac[1].allSatisfy { $0 == "0" }
        } else {
            fracAllZero = true
        }
        let validTime = ((0...23).contains(hour) && (0...59).contains(minute) && (0...59).contains(second))
            || (hour == 24 && minute == 0 && second == 0 && fracAllZero)
        return validTime ? trimmed : nil
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 31
        }
    }
}

private extension Character {
    var isASCIINumber: Bool {
        guard let ascii = asciiValue else { return false }
        return ascii >= 0x30 && ascii <= 0x39
    }
}

extension SwiftOfficeCore.XMLElement {
    /// Whole numbers of Word have 32 bits, so later sums cannot overflow.
    var intValue: Int? { attribute(localName: "val").flatMap(Int32.init).map(Int.init) }

    /// A twips attribute converted to points.
    func points(_ attribute: String) -> Double? {
        guard let raw = self.attribute(localName: attribute) else { return nil }
        if raw.hasSuffix("pt") { return Double(raw.dropLast(2)) }
        return Double(raw).map { $0 / 20 }
    }

    func firstDescendant(localName target: String) -> SwiftOfficeCore.XMLElement? {
        for child in elementChildren {
            if child.localName == target { return child }
            if let found = child.firstDescendant(localName: target) { return found }
        }
        return nil
    }
}
