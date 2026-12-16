import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordPartReader Drawings (Inline & Floating Anchor), Tables, Borders & XML Helpers

extension WordPartReader {
    private static func parseBorder(
        _ element: SwiftOfficeCore.XMLElement?,
        theme: WordThemeMap
    ) -> WordBorder? {
        guard let element else { return nil }
        let rawVal = element.attribute(localName: "val") ?? "none"
        if rawVal == "none" || rawVal == "nil" {
            return WordBorder(style: .none, widthPt: 0)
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
        return WordBorder(style: style, widthPt: max(0.25, eighths / 8), colorHex: color, spacePt: space)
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
            $0.style == .single && abs($0.widthPt - 0.5) < 0.01 && $0.colorHex == nil && $0.spacePt == 0
        }
    }

    func parseTabStops(_ tabs: SwiftOfficeCore.XMLElement) -> [WordTabStop] {
        var result: [WordTabStop] = []
        for tab in tabs.children(localName: "tab") {
            let rawAlign = tab.attribute(localName: "val") ?? "left"
            if rawAlign == "clear" { continue }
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
            result.append(WordTabStop(positionPt: posPt, alignment: align, leader: leader))
        }
        return result
    }

    // MARK: - Anchor Placement & Drawings (Images, Charts, Shapes & Preserved Diagrams)

    private struct ParsedAnchorPlacement {
        var placement: WordImagePlacement = .inline
        var horizontalAnchor: WordHorizontalAnchor = .column
        var verticalAnchor: WordVerticalAnchor = .paragraph
        var preservedWrapPolygon: SwiftOfficeCore.XMLElement?
    }

    private static func parseAnchorPlacement(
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

    func parseDrawing(_ drawing: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordInline? {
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

        // 1. ChartML (`c:chart`)
        if let chartEl = container.firstDescendant(localName: "chart"),
           let chartRelID = chartEl.attribute(localName: "id"),
           let rel = relationships[chartRelID], !rel.isExternal {
            let chartPath = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
            if let chartRoot = try package.xmlPart(chartPath, limits: limits)?.root {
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
                    wordChart.preservedChartPart = WordPreservedChartSnapshot(
                        chartPath: chartPath,
                        chart: slideChart
                    )
                    wordChart.preservedWrapPolygon = anchorInfo.preservedWrapPolygon
                    return .chart(wordChart)
                }
            }
        }

        // 2. Group shapes (`wpg:wgp`), SmartArt (`dgm:relIds`), or Canvases (`wpc:wpc`) -> preserve losslessly
        if container.firstDescendant(localName: "relIds") != nil
            || container.firstDescendant(localName: "wgp") != nil
            || container.firstDescendant(localName: "wpc") != nil {
            return .preserved(makePreservedElement(from: drawing))
        }

        // 3. Raster / Vector Picture (`a:blip`)
        if let blip = container.firstDescendant(localName: "blip") {
            let svgEmbed = blip.firstDescendant(localName: "svgBlip")?.attribute(localName: "embed")
            let primaryEmbed = blip.attribute(localName: "embed")
            if let id = primaryEmbed ?? svgEmbed,
               let rel = relationships[id], !rel.isExternal {
                let path = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                if let data = package.partData(path) {
                    let fileName = (path as NSString).lastPathComponent
                    let ext = (fileName as NSString).pathExtension.lowercased()
                    let format = ext == "jpg"
                        ? .jpeg
                        : ImageFormat.allCases.first { $0.fileExtension == ext && $0 != .unknown }
                    var img = WordImage(
                        asset: ImageAsset(data: data, formatHint: format, suggestedFileName: fileName),
                        width: widthPt,
                        height: heightPt,
                        altText: altText,
                        placement: anchorInfo.placement,
                        horizontalAnchor: anchorInfo.horizontalAnchor,
                        verticalAnchor: anchorInfo.verticalAnchor
                    )
                    img.preservedWrapPolygon = anchorInfo.preservedWrapPolygon
                    return .image(img)
                }
            }
        }

        // 4. WordprocessingShape (`wps:wsp`)
        if let wsp = container.firstDescendant(localName: "wsp") {
            return try parseWordShape(
                wsp,
                widthPt: widthPt,
                heightPt: heightPt,
                altText: altText,
                anchorInfo: anchorInfo
            )
        }

        return .preserved(makePreservedElement(from: drawing))
    }

    private func parseWordShape(
        _ wsp: SwiftOfficeCore.XMLElement,
        widthPt: Double,
        heightPt: Double,
        altText: String?,
        anchorInfo: ParsedAnchorPlacement
    ) throws(OfficeError) -> WordInline {
        let spPr = wsp.firstChild(localName: "spPr")
        var preset: PresetGeometry = .rectangle
        var customGeom: CustomGeometry?
        if let prstStr = spPr?.firstChild(localName: "prstGeom")?.attribute(localName: "prst") {
            preset = PresetGeometry(prstStr)
        } else if let custEl = spPr?.firstChild(localName: "custGeom") {
            customGeom = try? CustomGeometry(xmlElement: custEl)
        }

        var fillColor: String? = "4472C4"
        if spPr?.firstChild(localName: "noFill") != nil {
            fillColor = nil
        } else if let solid = spPr?.firstChild(localName: "solidFill") {
            fillColor = resolveDrawingMLColor(solid) ?? fillColor
        }

        var strokeColor: String? = "2F528F"
        var strokeWidth = 1.0
        var isDashed = false
        if let ln = spPr?.firstChild(localName: "ln") {
            if let wEmu = ln.attribute(localName: "w").flatMap(Double.init) {
                strokeWidth = wEmu / WordXML.emuPerPoint
            }
            if ln.firstChild(localName: "noFill") != nil {
                strokeColor = nil
                strokeWidth = 0
            } else if let solid = ln.firstChild(localName: "solidFill") {
                strokeColor = resolveDrawingMLColor(solid) ?? strokeColor
            }
            if let dashVal = ln.firstChild(localName: "prstDash")?.attribute(localName: "val"),
               dashVal != "solid" {
                isDashed = true
            }
        }

        let rotation = (spPr?.firstChild(localName: "xfrm")?.attribute(localName: "rot").flatMap(Double.init) ?? 0)
            / 60_000.0

        var vAlign: WordVerticalAlignment = .center
        var padding = WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2)
        if let bodyPr = wsp.firstChild(localName: "bodyPr") {
            switch bodyPr.attribute(localName: "anchor") {
            case "t": vAlign = .top
            case "b": vAlign = .bottom
            default: vAlign = .center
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

        var shape = WordShape(
            geometry: preset,
            customGeometry: customGeom,
            width: widthPt > 0 ? widthPt : 120,
            height: heightPt > 0 ? heightPt : 60,
            fillColor: fillColor,
            strokeColor: strokeColor,
            strokeWidth: strokeWidth,
            isDashed: isDashed,
            rotationDegrees: rotation,
            verticalAlignment: vAlign,
            padding: padding,
            textBlocks: textBlocks,
            altText: altText,
            placement: anchorInfo.placement,
            horizontalAnchor: anchorInfo.horizontalAnchor,
            verticalAnchor: anchorInfo.verticalAnchor
        )
        shape.preservedWrapPolygon = anchorInfo.preservedWrapPolygon
        return .shape(shape)
    }

    private func resolveDrawingMLColor(_ container: SwiftOfficeCore.XMLElement) -> String? {
        if let srgb = container.firstChild(localName: "srgbClr")?
            .attribute(localName: "val").flatMap(WordXML.hexColor) {
            return srgb
        }
        if let scheme = container.firstChild(localName: "schemeClr")?.attribute(localName: "val") {
            let slot: String = switch scheme {
            case "tx1": "dk1"
            case "bg1": "lt1"
            case "tx2": "dk2"
            case "bg2": "lt2"
            default: scheme
            }
            return theme.colors[slot]
        }
        return nil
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
        var table = WordTable(hasBorders: hasTableBorders(tblPr))
        table.columnWidths = element.firstChild(localName: "tblGrid")?
            .children(localName: "gridCol").map { $0.points("w") ?? 0 } ?? []

        if let tblPr {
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
                ].compactMap { $0 }.contains { $0.style != .none && $0.widthPt > 0 }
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
        }

        for row in Self.unwrapped(element.elementChildren, localName: "tr", inScopeNamespaces: inScopeNamespaces) {
            let trPr = row.firstChild(localName: "trPr")
            var tableRow = WordTableRow(
                isHeader: trPr?.firstChild(localName: "tblHeader").map { WordXML.isOn($0) } ?? false
            )
            if let trHeight = trPr?.firstChild(localName: "trHeight") {
                tableRow.height = trHeight.points("val")
                tableRow.isExactHeight = trHeight.attribute(localName: "hRule") == "exact"
            }
            if let cantSplit = trPr?.firstChild(localName: "cantSplit") {
                tableRow.cantSplit = WordXML.isOn(cantSplit)
            }
            for cell in Self.unwrapped(row.elementChildren, localName: "tc", inScopeNamespaces: inScopeNamespaces) {
                let tcPr = cell.firstChild(localName: "tcPr")
                var tableCell = WordTableCell(
                    blocks: try blocks(
                        in: cell.elementChildren,
                        activeComments: &activeComments,
                        seenOverrideNums: &seenOverrideNums
                    )
                )
                tableCell.columnSpan = max(1, tcPr?.firstChild(localName: "gridSpan")?.intValue ?? 1)
                if let merge = tcPr?.firstChild(localName: "vMerge") {
                    tableCell.verticalMerge = merge.attribute(localName: "val") == "restart" ? .restart : .continue
                }
                if let shd = tcPr?.firstChild(localName: "shd") {
                    tableCell.backgroundColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
                }
                if let tcBorders = tcPr?.firstChild(localName: "tcBorders") {
                    tableCell.borders = Self.parseBordersStatic(tcBorders, theme: theme)
                }
                if let tcMar = tcPr?.firstChild(localName: "tcMar") {
                    tableCell.padding = Self.parseCellPaddingStatic(tcMar)
                }
                if let textDir = tcPr?.firstChild(localName: "textDirection")?.attribute(localName: "val") {
                    tableCell.textDirection = Self.parseTextDirection(textDir)
                }
                if let vAlign = tcPr?.firstChild(localName: "vAlign")?.attribute(localName: "val") {
                    switch vAlign {
                    case "center": tableCell.verticalAlignment = .center
                    case "bottom": tableCell.verticalAlignment = .bottom
                    case "top": tableCell.verticalAlignment = .top
                    default: break
                    }
                }
                tableRow.cells.append(tableCell)
            }
            table.rows.append(tableRow)
        }
        return table
    }

    static func parseCellPaddingStatic(_ container: SwiftOfficeCore.XMLElement) -> WordCellPadding? {
        let top = container.firstChild(localName: "top")?.points("w")
        let bottom = container.firstChild(localName: "bottom")?.points("w")
        let left = (container.firstChild(localName: "left") ?? container.firstChild(localName: "start"))?.points("w")
        let right = (container.firstChild(localName: "right") ?? container.firstChild(localName: "end"))?.points("w")
        guard top != nil || bottom != nil || left != nil || right != nil else { return nil }
        return WordCellPadding(top: top ?? 3, bottom: bottom ?? 3, left: left ?? 5.4, right: right ?? 5.4)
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

    private static func unwrapped(
        _ elements: [SwiftOfficeCore.XMLElement],
        localName: String,
        inScopeNamespaces: [String: String]
    ) -> [SwiftOfficeCore.XMLElement] {
        elements.flatMap { MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces) }
            .flatMap { element -> [SwiftOfficeCore.XMLElement] in
                switch element.localName {
                case localName:
                    return [element]
                case "sdt":
                    return unwrapped(
                        element.firstChild(localName: "sdtContent")?.elementChildren ?? [],
                        localName: localName,
                        inScopeNamespaces: inScopeNamespaces
                    )
                case "customXml":
                    return unwrapped(element.elementChildren, localName: localName, inScopeNamespaces: inScopeNamespaces)
                default:
                    return []
                }
            }
    }
}

// MARK: - Shared WordprocessingML & Scoped Relationship Helpers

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
        let uri = inScopeNamespaces[prefix] ?? WordSchema.knownPrefixURIs[prefix]
        if uri == OPCNamespaces.relationships {
            return opcRelationshipLocalNames.contains(attr.localName)
        }
        if uri == WordSchema.officeNamespace {
            return attr.localName == "relid"
        }
        return false
    }

    static func isOn(_ element: SwiftOfficeCore.XMLElement, attribute: String = "val") -> Bool {
        guard let value = element.attribute(localName: attribute) else { return attribute == "val" }
        return !["0", "false", "off"].contains(value.lowercased())
    }

    static func hexColor(_ value: String) -> String? {
        let hex = value.uppercased()
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return hex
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
    var intValue: Int? { attribute(localName: "val").flatMap { Int($0) } }

    /// A twips attribute converted to points.
    func points(_ attribute: String) -> Double? {
        self.attribute(localName: attribute).flatMap(Double.init).map { $0 / 20 }
    }

    func firstDescendant(localName target: String) -> SwiftOfficeCore.XMLElement? {
        for child in elementChildren {
            if child.localName == target { return child }
            if let found = child.firstDescendant(localName: target) { return found }
        }
        return nil
    }
}
