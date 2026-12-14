import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Drawings, Anchors & Floating Placement

public enum WordWrapMode: String, Sendable, Hashable, Codable, CaseIterable {
    case inline
    case square
    case tight
    case through
    case topAndBottom
    case behindText
    case inFrontOfText
}

public enum WordHorizontalAnchor: String, Sendable, Hashable, Codable, CaseIterable {
    case margin
    case page
    case column
    case character
    case leftMargin
    case rightMargin
    case insideMargin
    case outsideMargin
}

public enum WordVerticalAnchor: String, Sendable, Hashable, Codable, CaseIterable {
    case margin
    case page
    case paragraph
    case line
    case topMargin
    case bottomMargin
    case insideMargin
    case outsideMargin
}

public struct WordFloatingPlacement: Sendable, Hashable, Codable {
    public var horizontalOffset: Double
    public var verticalOffset: Double
    public var wrap: WordWrapMode

    public init(horizontalOffset: Double = 0, verticalOffset: Double = 0, wrap: WordWrapMode = .square) {
        self.horizontalOffset = horizontalOffset
        self.verticalOffset = verticalOffset
        self.wrap = wrap
    }
}

public enum WordImagePlacement: Sendable, Hashable, Codable {
    case inline
    case floating(horizontalOffset: Double, verticalOffset: Double, wrap: WordWrapMode)

    public static func floating(_ placement: WordFloatingPlacement) -> WordImagePlacement {
        .floating(
            horizontalOffset: placement.horizontalOffset,
            verticalOffset: placement.verticalOffset,
            wrap: placement.wrap
        )
    }
}

/// An inline or floating picture. `width`/`height` are the displayed size in points.
public struct WordImage: Sendable, Hashable, Codable {
    public var asset: ImageAsset
    public var width: Double
    public var height: Double
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case asset, width, height, altText, placement, horizontalAnchor, verticalAnchor
    }

    public init(
        asset: ImageAsset,
        width: Double,
        height: Double,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph
    ) {
        self.asset = asset
        self.width = width
        self.height = height
        self.altText = altText
        self.placement = placement
        self.horizontalAnchor = horizontalAnchor
        self.verticalAnchor = verticalAnchor
        self.preservedWrapPolygon = nil
    }

    /// Sizes the image from its pixel dimensions at 96 DPI, scaled down to `maxWidth` points.
    public init(
        asset: ImageAsset,
        maxWidth: Double = 468,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let metadata = try asset.inspectMetadata(limits: limits)
        var width = Double(metadata.pixelWidth) * 0.75
        var height = Double(metadata.pixelHeight) * 0.75
        if width > maxWidth, width > 0 {
            height *= maxWidth / width
            width = maxWidth
        }
        self.init(
            asset: asset,
            width: width,
            height: height,
            altText: altText,
            placement: placement,
            horizontalAnchor: horizontalAnchor,
            verticalAnchor: verticalAnchor
        )
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.asset = try container.decode(ImageAsset.self, forKey: .asset)
        self.width = try container.decode(Double.self, forKey: .width)
        self.height = try container.decode(Double.self, forKey: .height)
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.placement = try container.decode(WordImagePlacement.self, forKey: .placement)
        self.horizontalAnchor = try container.decodeIfPresent(WordHorizontalAnchor.self, forKey: .horizontalAnchor) ?? .column
        self.verticalAnchor = try container.decodeIfPresent(WordVerticalAnchor.self, forKey: .verticalAnchor) ?? .paragraph
        self.preservedWrapPolygon = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(asset, forKey: .asset)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(altText, forKey: .altText)
        try container.encode(placement, forKey: .placement)
        if horizontalAnchor != .column { try container.encode(horizontalAnchor, forKey: .horizontalAnchor) }
        if verticalAnchor != .paragraph { try container.encode(verticalAnchor, forKey: .verticalAnchor) }
    }

    public static func == (lhs: WordImage, rhs: WordImage) -> Bool {
        lhs.asset == rhs.asset
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.altText == rhs.altText
            && lhs.placement == rhs.placement
            && lhs.horizontalAnchor == rhs.horizontalAnchor
            && lhs.verticalAnchor == rhs.verticalAnchor
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(asset)
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(altText)
        hasher.combine(placement)
        hasher.combine(horizontalAnchor)
        hasher.combine(verticalAnchor)
    }
}

public struct WordShape: Sendable, Hashable, Codable {
    public var geometry: PresetGeometry
    public var customGeometry: CustomGeometry?
    public var width: Double
    public var height: Double
    public var fillColor: String?
    public var strokeColor: String?
    public var strokeWidth: Double
    public var isDashed: Bool
    public var rotationDegrees: Double
    public var verticalAlignment: WordVerticalAlignment
    public var padding: WordCellPadding
    public var textBlocks: [WordBlock]
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case geometry, customGeometry, width, height, fillColor, strokeColor
        case strokeWidth, isDashed, rotationDegrees, verticalAlignment, padding
        case textBlocks, altText, placement, horizontalAnchor, verticalAnchor
    }

    public init(
        geometry: PresetGeometry = .rectangle,
        customGeometry: CustomGeometry? = nil,
        width: Double,
        height: Double,
        fillColor: String? = "4472C4",
        strokeColor: String? = "2F528F",
        strokeWidth: Double = 1,
        isDashed: Bool = false,
        rotationDegrees: Double = 0,
        verticalAlignment: WordVerticalAlignment = .center,
        padding: WordCellPadding = WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2),
        textBlocks: [WordBlock] = [],
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph
    ) {
        self.geometry = geometry
        self.customGeometry = customGeometry
        self.width = width
        self.height = height
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.isDashed = isDashed
        self.rotationDegrees = rotationDegrees
        self.verticalAlignment = verticalAlignment
        self.padding = padding
        self.textBlocks = textBlocks
        self.altText = altText
        self.placement = placement
        self.horizontalAnchor = horizontalAnchor
        self.verticalAnchor = verticalAnchor
        self.preservedWrapPolygon = nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.geometry = try container.decode(PresetGeometry.self, forKey: .geometry)
        self.customGeometry = try container.decodeIfPresent(CustomGeometry.self, forKey: .customGeometry)
        self.width = try container.decode(Double.self, forKey: .width)
        self.height = try container.decode(Double.self, forKey: .height)
        self.fillColor = try container.decodeIfPresent(String.self, forKey: .fillColor)
        self.strokeColor = try container.decodeIfPresent(String.self, forKey: .strokeColor)
        self.strokeWidth = try container.decodeIfPresent(Double.self, forKey: .strokeWidth) ?? 1
        self.isDashed = try container.decodeIfPresent(Bool.self, forKey: .isDashed) ?? false
        self.rotationDegrees = try container.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0
        self.verticalAlignment = try container.decodeIfPresent(WordVerticalAlignment.self, forKey: .verticalAlignment) ?? .center
        self.padding = try container.decodeIfPresent(WordCellPadding.self, forKey: .padding)
            ?? WordCellPadding(top: 3.6, bottom: 3.6, left: 7.2, right: 7.2)
        self.textBlocks = try container.decodeIfPresent([WordBlock].self, forKey: .textBlocks) ?? []
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.placement = try container.decodeIfPresent(WordImagePlacement.self, forKey: .placement) ?? .inline
        self.horizontalAnchor = try container.decodeIfPresent(WordHorizontalAnchor.self, forKey: .horizontalAnchor) ?? .column
        self.verticalAnchor = try container.decodeIfPresent(WordVerticalAnchor.self, forKey: .verticalAnchor) ?? .paragraph
        self.preservedWrapPolygon = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(geometry, forKey: .geometry)
        try container.encodeIfPresent(customGeometry, forKey: .customGeometry)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(fillColor, forKey: .fillColor)
        try container.encodeIfPresent(strokeColor, forKey: .strokeColor)
        try container.encode(strokeWidth, forKey: .strokeWidth)
        if isDashed { try container.encode(true, forKey: .isDashed) }
        if rotationDegrees != 0 { try container.encode(rotationDegrees, forKey: .rotationDegrees) }
        try container.encode(verticalAlignment, forKey: .verticalAlignment)
        try container.encode(padding, forKey: .padding)
        if !textBlocks.isEmpty { try container.encode(textBlocks, forKey: .textBlocks) }
        try container.encodeIfPresent(altText, forKey: .altText)
        if placement != .inline { try container.encode(placement, forKey: .placement) }
        if horizontalAnchor != .column { try container.encode(horizontalAnchor, forKey: .horizontalAnchor) }
        if verticalAnchor != .paragraph { try container.encode(verticalAnchor, forKey: .verticalAnchor) }
    }

    public static func == (lhs: WordShape, rhs: WordShape) -> Bool {
        lhs.geometry == rhs.geometry
            && lhs.customGeometry == rhs.customGeometry
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.fillColor == rhs.fillColor
            && lhs.strokeColor == rhs.strokeColor
            && lhs.strokeWidth == rhs.strokeWidth
            && lhs.isDashed == rhs.isDashed
            && lhs.rotationDegrees == rhs.rotationDegrees
            && lhs.verticalAlignment == rhs.verticalAlignment
            && lhs.padding == rhs.padding
            && lhs.textBlocks == rhs.textBlocks
            && lhs.altText == rhs.altText
            && lhs.placement == rhs.placement
            && lhs.horizontalAnchor == rhs.horizontalAnchor
            && lhs.verticalAnchor == rhs.verticalAnchor
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(geometry)
        hasher.combine(customGeometry)
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(fillColor)
        hasher.combine(strokeColor)
        hasher.combine(strokeWidth)
        hasher.combine(isDashed)
        hasher.combine(rotationDegrees)
        hasher.combine(verticalAlignment)
        hasher.combine(padding)
        hasher.combine(textBlocks)
        hasher.combine(altText)
        hasher.combine(placement)
        hasher.combine(horizontalAnchor)
        hasher.combine(verticalAnchor)
    }
}

public struct WordChart: Sendable, Hashable, Codable {
    public var chart: SlideChart
    public var width: Double
    public var height: Double
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var preservedChartPart: WordPreservedChartSnapshot?
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case chart, width, height, altText, placement, horizontalAnchor, verticalAnchor
    }

    public init(
        _ chart: SlideChart,
        width: Double = 432,
        height: Double = 252,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph
    ) {
        self.chart = chart
        self.width = width
        self.height = height
        self.altText = altText
        self.placement = placement
        self.horizontalAnchor = horizontalAnchor
        self.verticalAnchor = verticalAnchor
        self.preservedChartPart = nil
        self.preservedWrapPolygon = nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.chart = try container.decode(SlideChart.self, forKey: .chart)
        self.width = try container.decode(Double.self, forKey: .width)
        self.height = try container.decode(Double.self, forKey: .height)
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.placement = try container.decodeIfPresent(WordImagePlacement.self, forKey: .placement) ?? .inline
        self.horizontalAnchor = try container.decodeIfPresent(WordHorizontalAnchor.self, forKey: .horizontalAnchor) ?? .column
        self.verticalAnchor = try container.decodeIfPresent(WordVerticalAnchor.self, forKey: .verticalAnchor) ?? .paragraph
        self.preservedChartPart = nil
        self.preservedWrapPolygon = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(chart, forKey: .chart)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(altText, forKey: .altText)
        if placement != .inline { try container.encode(placement, forKey: .placement) }
        if horizontalAnchor != .column { try container.encode(horizontalAnchor, forKey: .horizontalAnchor) }
        if verticalAnchor != .paragraph { try container.encode(verticalAnchor, forKey: .verticalAnchor) }
    }

    public static func == (lhs: WordChart, rhs: WordChart) -> Bool {
        lhs.chart == rhs.chart
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.altText == rhs.altText
            && lhs.placement == rhs.placement
            && lhs.horizontalAnchor == rhs.horizontalAnchor
            && lhs.verticalAnchor == rhs.verticalAnchor
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(chart)
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(altText)
        hasher.combine(placement)
        hasher.combine(horizontalAnchor)
        hasher.combine(verticalAnchor)
    }
}

// MARK: - Tables

struct WordTableLook: Sendable, Hashable {
    var firstRow = true
    var lastRow = false
    var firstColumn = true
    var lastColumn = false
    var noHBand = false
    var noVBand = true
}

public struct WordTable: Sendable, Hashable, Codable {
    public var rows: [WordTableRow]
    /// Grid column widths in points; empty means "split the text width evenly".
    public var columnWidths: [Double]
    public var hasBorders: Bool
    public var borders: WordBorders?
    public var cellPadding: WordCellPadding?
    public var alignment: WordAlignment?
    public var styleID: String?
    public var contentControl: WordContentControlInfo?
    public var isRightToLeft: Bool
    var tableLook = WordTableLook()

    private enum CodingKeys: String, CodingKey {
        case rows, columnWidths, hasBorders, borders, cellPadding
        case alignment, styleID, contentControl, isRightToLeft
    }

    public init(
        rows: [WordTableRow] = [],
        columnWidths: [Double] = [],
        hasBorders: Bool = true,
        borders: WordBorders? = nil,
        cellPadding: WordCellPadding? = nil,
        alignment: WordAlignment? = nil,
        styleID: String? = nil,
        contentControl: WordContentControlInfo? = nil,
        isRightToLeft: Bool = false
    ) {
        self.rows = rows
        self.columnWidths = columnWidths
        self.hasBorders = hasBorders
        self.borders = borders
        self.cellPadding = cellPadding
        self.alignment = alignment
        self.styleID = styleID
        self.contentControl = contentControl
        self.isRightToLeft = isRightToLeft
    }

    /// Builds a plain-text table; the first row becomes a repeating header row when `header` is true.
    public init(_ cells: [[String]], header: Bool = true) {
        self.init(rows: cells.enumerated().map { index, row in
            WordTableRow(cells: row.map { WordTableCell($0) }, isHeader: header && index == 0)
        })
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rows = try container.decodeIfPresent([WordTableRow].self, forKey: .rows) ?? []
        self.columnWidths = try container.decodeIfPresent([Double].self, forKey: .columnWidths) ?? []
        self.hasBorders = try container.decodeIfPresent(Bool.self, forKey: .hasBorders) ?? true
        self.borders = try container.decodeIfPresent(WordBorders.self, forKey: .borders)
        self.cellPadding = try container.decodeIfPresent(WordCellPadding.self, forKey: .cellPadding)
        self.alignment = try container.decodeIfPresent(WordAlignment.self, forKey: .alignment)
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        self.contentControl = try container.decodeIfPresent(WordContentControlInfo.self, forKey: .contentControl)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rows, forKey: .rows)
        if !columnWidths.isEmpty { try container.encode(columnWidths, forKey: .columnWidths) }
        try container.encode(hasBorders, forKey: .hasBorders)
        try container.encodeIfPresent(borders, forKey: .borders)
        try container.encodeIfPresent(cellPadding, forKey: .cellPadding)
        try container.encodeIfPresent(alignment, forKey: .alignment)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        try container.encodeIfPresent(contentControl, forKey: .contentControl)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
    }

    public static func == (lhs: WordTable, rhs: WordTable) -> Bool {
        lhs.rows == rhs.rows
            && lhs.columnWidths == rhs.columnWidths
            && lhs.hasBorders == rhs.hasBorders
            && lhs.borders == rhs.borders
            && lhs.cellPadding == rhs.cellPadding
            && lhs.alignment == rhs.alignment
            && lhs.styleID == rhs.styleID
            && lhs.contentControl == rhs.contentControl
            && lhs.isRightToLeft == rhs.isRightToLeft
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rows)
        hasher.combine(columnWidths)
        hasher.combine(hasBorders)
        hasher.combine(borders)
        hasher.combine(cellPadding)
        hasher.combine(alignment)
        hasher.combine(styleID)
        hasher.combine(contentControl)
        hasher.combine(isRightToLeft)
    }

    public var columnCount: Int {
        rows.map { $0.cells.reduce(0) { $0 + max(1, $1.columnSpan) } }.max() ?? 0
    }
}

public struct WordTableRow: Sendable, Hashable, Codable {
    public var cells: [WordTableCell]
    /// Header rows repeat at the top of each page.
    public var isHeader: Bool
    public var height: Double?
    public var isExactHeight: Bool
    public var cantSplit: Bool

    public init(
        cells: [WordTableCell] = [],
        isHeader: Bool = false,
        height: Double? = nil,
        isExactHeight: Bool = false,
        cantSplit: Bool = false
    ) {
        self.cells = cells
        self.isHeader = isHeader
        self.height = height
        self.isExactHeight = isExactHeight
        self.cantSplit = cantSplit
    }
}

public enum WordVerticalMerge: String, Sendable, Hashable, Codable {
    /// First cell of a vertically merged range.
    case restart
    /// Covered by the `restart` cell above; its content should not be rendered.
    case `continue`
}

public struct WordTableCell: Sendable, Hashable, Codable {
    public var blocks: [WordBlock]
    public var columnSpan: Int
    public var verticalMerge: WordVerticalMerge?
    public var backgroundColor: String?
    public var borders: WordBorders?
    public var padding: WordCellPadding?
    public var verticalAlignment: WordVerticalAlignment?
    public var textDirection: WordTextDirection?

    private enum CodingKeys: String, CodingKey {
        case blocks, columnSpan, verticalMerge, backgroundColor
        case borders, padding, verticalAlignment, textDirection
    }

    public init(
        blocks: [WordBlock] = [],
        columnSpan: Int = 1,
        verticalMerge: WordVerticalMerge? = nil,
        backgroundColor: String? = nil,
        borders: WordBorders? = nil,
        padding: WordCellPadding? = nil,
        verticalAlignment: WordVerticalAlignment? = nil,
        textDirection: WordTextDirection? = nil
    ) {
        self.blocks = blocks
        self.columnSpan = columnSpan
        self.verticalMerge = verticalMerge
        self.backgroundColor = backgroundColor
        self.borders = borders
        self.padding = padding
        self.verticalAlignment = verticalAlignment
        self.textDirection = textDirection
    }

    public init(_ text: String) {
        self.init(blocks: [.paragraph(text)])
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.blocks = try container.decodeIfPresent([WordBlock].self, forKey: .blocks) ?? []
        self.columnSpan = max(1, try container.decodeIfPresent(Int.self, forKey: .columnSpan) ?? 1)
        self.verticalMerge = try container.decodeIfPresent(WordVerticalMerge.self, forKey: .verticalMerge)
        self.backgroundColor = try container.decodeIfPresent(String.self, forKey: .backgroundColor)
        self.borders = try container.decodeIfPresent(WordBorders.self, forKey: .borders)
        self.padding = try container.decodeIfPresent(WordCellPadding.self, forKey: .padding)
        self.verticalAlignment = try container.decodeIfPresent(WordVerticalAlignment.self, forKey: .verticalAlignment)
        self.textDirection = try container.decodeIfPresent(WordTextDirection.self, forKey: .textDirection)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(blocks, forKey: .blocks)
        if columnSpan != 1 { try container.encode(columnSpan, forKey: .columnSpan) }
        try container.encodeIfPresent(verticalMerge, forKey: .verticalMerge)
        try container.encodeIfPresent(backgroundColor, forKey: .backgroundColor)
        try container.encodeIfPresent(borders, forKey: .borders)
        try container.encodeIfPresent(padding, forKey: .padding)
        try container.encodeIfPresent(verticalAlignment, forKey: .verticalAlignment)
        try container.encodeIfPresent(textDirection, forKey: .textDirection)
    }

    public var paragraphs: [WordParagraph] {
        blocks.compactMap { block in
            if case .paragraph(let para) = block { return para }
            return nil
        }
    }

    public var tables: [WordTable] {
        blocks.compactMap { block in
            if case .table(let tbl) = block { return tbl }
            return nil
        }
    }
}

// MARK: - Page Geometry

public struct WordMargins: Sendable, Hashable, Codable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double
    /// Distance from the page top to the header.
    public var header: Double
    /// Distance from the page bottom to the footer.
    public var footer: Double
    /// Binding gutter margin in points.
    public var gutter: Double

    private enum CodingKeys: String, CodingKey {
        case top, left, bottom, right, header, footer, gutter
    }

    public init(
        top: Double = 72, left: Double = 72, bottom: Double = 72, right: Double = 72,
        header: Double = 36, footer: Double = 36, gutter: Double = 0
    ) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
        self.header = header
        self.footer = footer
        self.gutter = gutter
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.top = try container.decode(Double.self, forKey: .top)
        self.left = try container.decode(Double.self, forKey: .left)
        self.bottom = try container.decode(Double.self, forKey: .bottom)
        self.right = try container.decode(Double.self, forKey: .right)
        self.header = try container.decode(Double.self, forKey: .header)
        self.footer = try container.decode(Double.self, forKey: .footer)
        self.gutter = try container.decodeIfPresent(Double.self, forKey: .gutter) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(top, forKey: .top)
        try container.encode(left, forKey: .left)
        try container.encode(bottom, forKey: .bottom)
        try container.encode(right, forKey: .right)
        try container.encode(header, forKey: .header)
        try container.encode(footer, forKey: .footer)
        if gutter != 0 { try container.encode(gutter, forKey: .gutter) }
    }
}

public struct WordPageSetup: Sendable, Hashable, Codable {
    public var width: Double
    public var height: Double
    public var margins: WordMargins

    public init(width: Double, height: Double, margins: WordMargins = WordMargins()) {
        self.width = width
        self.height = height
        self.margins = margins
    }

    public static let letter = WordPageSetup(width: 612, height: 792)
    public static let letterLandscape = WordPageSetup(width: 792, height: 612)
    public static let a4 = WordPageSetup(width: 595.3, height: 841.9)
    public static let a4Landscape = WordPageSetup(width: 841.9, height: 595.3)

    public var isLandscape: Bool { width > height }
    /// Width available to body text.
    public var textWidth: Double { max(0, width - margins.left - margins.right - margins.gutter) }
}
