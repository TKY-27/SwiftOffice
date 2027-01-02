import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Drawings, Anchors and Floating Placement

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

public enum WordImagePlacement: Sendable, Hashable, Codable {
    case inline
    case floating(horizontalOffset: Double, verticalOffset: Double, wrap: WordWrapMode)
}

/// An inline or floating picture. `width`/`height` are the displayed size in points.
public struct WordImage: Sendable, Hashable, Codable {
    public var image: ImageAsset
    public var width: Double
    public var height: Double
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var source = WordOpaque<WordSource<WordImage>>()
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case image, width, height, altText, placement, horizontalAnchor, verticalAnchor
    }

    public init(
        image: ImageAsset,
        width: Double,
        height: Double,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph
    ) {
        self.image = image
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
        image: ImageAsset,
        maxWidth: Double = 468,
        altText: String? = nil,
        placement: WordImagePlacement = .inline,
        horizontalAnchor: WordHorizontalAnchor = .column,
        verticalAnchor: WordVerticalAnchor = .paragraph,
        limits: SecurityLimits = .standard
    ) throws {
        let metadata = try image.metadata(limits: limits)
        var width = Double(metadata.pixelWidth) * 0.75
        var height = Double(metadata.pixelHeight) * 0.75
        if width > maxWidth, width > 0 {
            height *= maxWidth / width
            width = maxWidth
        }
        self.init(
            image: image,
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
        self.image = try container.decode(ImageAsset.self, forKey: .image)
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
        try container.encode(image, forKey: .image)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(altText, forKey: .altText)
        try container.encode(placement, forKey: .placement)
        if horizontalAnchor != .column { try container.encode(horizontalAnchor, forKey: .horizontalAnchor) }
        if verticalAnchor != .paragraph { try container.encode(verticalAnchor, forKey: .verticalAnchor) }
    }

    public static func == (lhs: WordImage, rhs: WordImage) -> Bool {
        lhs.image == rhs.image
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.altText.isExactly(rhs.altText)
            && lhs.placement == rhs.placement
            && lhs.horizontalAnchor == rhs.horizontalAnchor
            && lhs.verticalAnchor == rhs.verticalAnchor
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(image)
        hasher.combine(width)
        hasher.combine(height)
        hasher.combine(altText)
        hasher.combine(placement)
        hasher.combine(horizontalAnchor)
        hasher.combine(verticalAnchor)
    }
}

/// A shape or text box. Lengths are points.
public struct WordShape: Sendable, Hashable, Codable {
    public var geometry: PresetGeometry
    /// An outline that replaces `geometry`.
    public var customGeometry: CustomGeometry?
    public var width: Double
    public var height: Double
    /// `nil` for no color. A `fillImage` covers it.
    public var fillColor: OfficeColor?
    /// A picture behind the text, stretched to the size of the shape. Files keep the crop and tiling that a shape was read
    /// with, but pages do not show them.
    public var fillImage: ImageAsset?
    /// `nil` draws no line.
    public var strokeColor: OfficeColor?
    public var strokeWidth: Double
    public var isDashed: Bool
    /// Clockwise.
    public var rotation: Double
    public var verticalAlignment: WordVerticalAlignment
    /// Between the edge and the text.
    public var padding: WordCellPadding
    /// The text in the shape. It may contain tables and pictures.
    public var textBlocks: [WordBlock]
    /// Read aloud by screen readers.
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var source = WordOpaque<WordSource<WordShape>>()
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?
    /// Colour that the style of the shape gives to text without one (`a:fontRef`).
    var styleTextColor: OfficeColor?

    private enum CodingKeys: String, CodingKey {
        case geometry, customGeometry, width, height, fillColor, fillImage, strokeColor
        case strokeWidth, isDashed, rotation, verticalAlignment, padding
        case textBlocks, altText, placement, horizontalAnchor, verticalAnchor
    }

    public init(
        geometry: PresetGeometry = .rectangle,
        customGeometry: CustomGeometry? = nil,
        width: Double,
        height: Double,
        fillColor: OfficeColor? = "4472C4",
        fillImage: ImageAsset? = nil,
        strokeColor: OfficeColor? = "2F528F",
        strokeWidth: Double = 1,
        isDashed: Bool = false,
        rotation: Double = 0,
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
        self.fillImage = fillImage
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.isDashed = isDashed
        self.rotation = rotation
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
        try decoder.checkNesting()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.geometry = try container.decode(PresetGeometry.self, forKey: .geometry)
        self.customGeometry = try container.decodeIfPresent(CustomGeometry.self, forKey: .customGeometry)
        self.width = try container.decode(Double.self, forKey: .width)
        self.height = try container.decode(Double.self, forKey: .height)
        self.fillColor = try container.decodeIfPresent(OfficeColor.self, forKey: .fillColor)
        self.fillImage = try container.decodeIfPresent(ImageAsset.self, forKey: .fillImage)
        self.strokeColor = try container.decodeIfPresent(OfficeColor.self, forKey: .strokeColor)
        self.strokeWidth = try container.decodeIfPresent(Double.self, forKey: .strokeWidth) ?? 1
        self.isDashed = try container.decodeIfPresent(Bool.self, forKey: .isDashed) ?? false
        self.rotation = try container.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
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
        try container.encodeIfPresent(fillImage, forKey: .fillImage)
        try container.encodeIfPresent(strokeColor, forKey: .strokeColor)
        try container.encode(strokeWidth, forKey: .strokeWidth)
        if isDashed { try container.encode(true, forKey: .isDashed) }
        if rotation != 0 { try container.encode(rotation, forKey: .rotation) }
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
            && lhs.fillImage == rhs.fillImage
            && lhs.strokeColor == rhs.strokeColor
            && lhs.strokeWidth == rhs.strokeWidth
            && lhs.isDashed == rhs.isDashed
            && lhs.rotation == rhs.rotation
            && lhs.verticalAlignment == rhs.verticalAlignment
            && lhs.padding == rhs.padding
            && lhs.textBlocks == rhs.textBlocks
            && lhs.altText.isExactly(rhs.altText)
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
        hasher.combine(fillImage)
        hasher.combine(strokeColor)
        hasher.combine(strokeWidth)
        hasher.combine(isDashed)
        hasher.combine(rotation)
        hasher.combine(verticalAlignment)
        hasher.combine(padding)
        hasher.combine(textBlocks)
        hasher.combine(altText)
        hasher.combine(placement)
        hasher.combine(horizontalAnchor)
        hasher.combine(verticalAnchor)
    }
}

/// A chart in a paragraph. Saving also changes the workbook of a chart in an opened file, as described for `ChartElement`.
/// When that is not possible, the workbook stays as it is and `validate()` reports `DOCX_CHART_WORKBOOK_NOT_UPDATED`.
public struct WordChart: Sendable, Hashable, Codable {
    public var chart: OfficeChart
    public var width: Double
    public var height: Double
    public var altText: String?
    public var placement: WordImagePlacement
    public var horizontalAnchor: WordHorizontalAnchor
    public var verticalAnchor: WordVerticalAnchor
    var chartSource: ChartSource?
    var source = WordOpaque<WordSource<WordChart>>()
    var preservedWrapPolygon: SwiftOfficeCore.XMLElement?

    private enum CodingKeys: String, CodingKey {
        case chart, width, height, altText, placement, horizontalAnchor, verticalAnchor
    }

    public init(
        _ chart: OfficeChart,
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
        self.preservedWrapPolygon = nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.chart = try container.decode(OfficeChart.self, forKey: .chart)
        self.width = try container.decode(Double.self, forKey: .width)
        self.height = try container.decode(Double.self, forKey: .height)
        self.altText = try container.decodeIfPresent(String.self, forKey: .altText)
        self.placement = try container.decodeIfPresent(WordImagePlacement.self, forKey: .placement) ?? .inline
        self.horizontalAnchor = try container.decodeIfPresent(WordHorizontalAnchor.self, forKey: .horizontalAnchor) ?? .column
        self.verticalAnchor = try container.decodeIfPresent(WordVerticalAnchor.self, forKey: .verticalAnchor) ?? .paragraph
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
            && lhs.altText.isExactly(rhs.altText)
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

/// A table. Lengths are points.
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
    var source = WordOpaque<WordSource<WordTable>>()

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

    /// Builds a plain-text table; the first row becomes a repeating header row when `hasHeaderRow` is true.
    public init(_ cells: [[String]], hasHeaderRow: Bool = true) {
        self.init(rows: cells.enumerated().map { index, row in
            WordTableRow(cells: row.map { WordTableCell($0) }, isHeader: hasHeaderRow && index == 0)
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
        max(columnWidths.count, rows.lazy.map { $0.grid.columnCount }.max() ?? 0)
    }
}

public struct WordTableRow: Sendable, Hashable, Codable {
    public var cells: [WordTableCell]
    /// Header rows repeat at the top of each page.
    public var isHeader: Bool
    public var height: Double?
    public var isExactHeight: Bool
    public var keepsTogether: Bool
    var source = WordOpaque<WordSource<WordTableRow>>()

    private enum CodingKeys: String, CodingKey {
        case cells, isHeader, height, isExactHeight, keepsTogether
    }

    public init(
        cells: [WordTableCell] = [],
        isHeader: Bool = false,
        height: Double? = nil,
        isExactHeight: Bool = false,
        keepsTogether: Bool = false
    ) {
        self.cells = cells
        self.isHeader = isHeader
        self.height = height
        self.isExactHeight = isExactHeight
        self.keepsTogether = keepsTogether
    }
}

extension WordTableRow {
    var grid: WordRowGrid { WordRowGrid(self) }

    /// Grid columns skipped before the first cell.
    var gridBefore: Int { skippedColumns("gridBefore") }

    /// Grid columns left out after the last cell.
    var gridAfter: Int { skippedColumns("gridAfter") }

    private func skippedColumns(_ name: String) -> Int {
        guard let value = source.value?.firstChild("trPr")?.firstChild(localName: name)?.intValue else { return 0 }
        return min(256, max(0, value))
    }
}

/// Cell indices and grid columns differ when rows skip columns or cells span more than one.
struct WordRowGrid {
    let before: Int
    let after: Int
    let columns: [Range<Int>]
    var columnCount: Int { (columns.last?.upperBound ?? before) + after }
    /// Keyed by the first column of each restart cell.
    var mergeEnds: [Int: Int] = [:]
    var covered: Set<Int> = []

    init(_ row: WordTableRow) {
        before = row.gridBefore
        after = row.gridAfter
        var start = before
        columns = row.cells.map { cell in
            defer { start += cell.columnSpan }
            return start..<(start + cell.columnSpan)
        }
    }
}

extension WordTable {
    /// A continuation must cover exactly the same grid columns as the cell above.
    var grid: [WordRowGrid] {
        var result = rows.map(\.grid)
        var active: [Range<Int>: Int] = [:]
        for (index, row) in rows.enumerated() {
            var next: [Range<Int>: Int] = [:]
            for (cell, columns) in zip(row.cells, result[index].columns) {
                switch cell.verticalMerge {
                case .restart:
                    next[columns] = index
                    result[index].mergeEnds[columns.lowerBound] = index
                case .continue:
                    guard let first = active[columns] else { continue }
                    next[columns] = first
                    result[first].mergeEnds[columns.lowerBound] = index
                    result[index].covered.insert(columns.lowerBound)
                case nil: break
                }
            }
            active = next
        }
        return result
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
    /// The number of columns that the cell covers, from 1 to 1,000. Values outside become the nearest of the two.
    public var columnSpan: Int {
        didSet { columnSpan = Self.allowedSpan(columnSpan) }
    }
    public var verticalMerge: WordVerticalMerge?
    public var backgroundColor: OfficeColor?
    public var borders: WordBorders?
    public var padding: WordCellPadding?
    public var verticalAlignment: WordVerticalAlignment?
    public var textDirection: WordTextDirection?
    var source = WordOpaque<WordSource<WordTableCell>>()

    private enum CodingKeys: String, CodingKey {
        case blocks, columnSpan, verticalMerge, backgroundColor
        case borders, padding, verticalAlignment, textDirection
    }

    public init(
        blocks: [WordBlock] = [],
        columnSpan: Int = 1,
        verticalMerge: WordVerticalMerge? = nil,
        backgroundColor: OfficeColor? = nil,
        borders: WordBorders? = nil,
        padding: WordCellPadding? = nil,
        verticalAlignment: WordVerticalAlignment? = nil,
        textDirection: WordTextDirection? = nil
    ) {
        self.blocks = blocks
        self.columnSpan = Self.allowedSpan(columnSpan)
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

    private static func allowedSpan(_ columns: Int) -> Int { min(max(columns, 1), 1_000) }

    public init(from decoder: any Decoder) throws {
        try decoder.checkNesting()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.blocks = try container.decodeIfPresent([WordBlock].self, forKey: .blocks) ?? []
        self.columnSpan = Self.allowedSpan(try container.decodeIfPresent(Int.self, forKey: .columnSpan) ?? 1)
        self.verticalMerge = try container.decodeIfPresent(WordVerticalMerge.self, forKey: .verticalMerge)
        self.backgroundColor = try container.decodeIfPresent(OfficeColor.self, forKey: .backgroundColor)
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

/// Distances from the edges of the page in points.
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

/// The size of the page and its margins in points, 72 to an inch.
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
