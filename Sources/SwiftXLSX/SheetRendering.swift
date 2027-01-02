#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
#endif
import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Workbook: OfficeDocumentModel {
    /// The visible sheets as they would be printed, in tab order. A sheet can give several pages, and an empty one
    /// gives none. A workbook without any content gives one empty page. Formulas show the saved result, or are
    /// calculated when the file has none.
    ///
    /// Headers and footers count the pages of all sheets. `&F` prints the name of the file the workbook was opened from
    /// and nothing for other workbooks; `&Z`, the folder, always prints nothing.
    ///
    /// Each print area starts its own set of pages. A print area that cannot be resolved throws
    /// `OfficeError.invalidContent`. More than 5,000 pages or too much on a page throws `OfficeError.limitExceeded`.
    public func pages() throws -> OfficePages {
        let workbook = withMissingResults()
        return try OfficePages(workbook.layout(workbook.sheets.lazy.filter { !$0.isHidden })).describing(properties, language: nil)
    }

    /// The number of pages that `pages()` gives, without drawing them.
    public func pageCount() throws -> Int {
        let workbook = withMissingResults()
        var count = 0
        try workbook.forEachLayout(workbook.sheets.lazy.filter { !$0.isHidden }) { _, grid in
            count += grid.tiles.count
            guard count <= SecurityLimits.standard.maxSlideCount else { throw OfficeError.outputTooLarge }
        }
        return count == 0 && sheets.contains { !$0.isHidden } ? 1 : count
    }

    /// The pages of the sheet with this zero-based index, also when it is hidden. Throws
    /// `OfficeError.invalidArgument`.
    public func pages(ofSheetAt index: Int) throws -> OfficePages {
        guard sheets.indices.contains(index) else { throw OfficeError.sheetOutOfRange(index) }
        let workbook = withMissingResults()
        return try OfficePages(workbook.layout([workbook.sheets[index]])).describing(properties, language: nil)
    }

    var appearance: WorkbookAppearance { source?.appearance ?? importedAppearance ?? WorkbookAppearance() }

    private func layout(_ selected: some Sequence<Worksheet>) throws -> [OfficePage] {
        var grids: [(layout: SheetLayout, grid: SheetLayout.Grid)] = []
        var total = 0
        var blankPage: OfficePage?
        try forEachLayout(selected) { layout, grid in
            blankPage = blankPage ?? OfficePage(size: grid.page.size, elements: [])
            total += grid.tiles.count
            guard total <= SecurityLimits.standard.maxSlideCount else { throw OfficeError.outputTooLarge }
            if !grid.tiles.isEmpty { grids.append((layout, grid)) }
        }
        let references = chartReferences(limits: source?.limits ?? .standard)
        let now = SheetPrintClock.now
        var pages: [OfficePage] = []
        var number = 1
        for (layout, grid) in grids {
            if layout.sheetPageOffset == 0, let first = layout.sheet.printLayout.firstPageNumber { number = first }
            let marginal = SheetLayout.Marginal(
                firstNumber: number, total: total, fileName: fileName, now: now, pictures: headerFooterPictures(of: layout.sheet)
            )
            try layout.appendPages(of: grid, to: &pages, references: references, marginal: marginal)
            number += grid.tiles.count
        }
        // Like Excel, empty sheets print nothing; a workbook without any content still has a page to show.
        return pages.isEmpty ? blankPage.map { [$0] } ?? [] : pages
    }

    private func forEachLayout(
        _ selected: some Sequence<Worksheet>, _ body: (SheetLayout, SheetLayout.Grid) throws -> Void
    ) throws {
        var remaining = SecurityLimits.standard.maxXMLNodeCount
        var work = SecurityLimits.standard.maxXMLNodeCount
        var additions = 0
        let appearance = appearance
        let conditionalFormats = ConditionalFormatEvaluator(self, palette: appearance.palette)
        for sheet in selected {
            guard sheet.cells.count + sheet.drawings.count <= remaining else {
                throw OfficeError.outputTooLarge
            }
            remaining -= sheet.cells.count + sheet.drawings.count
            guard let areas = printAreas(of: sheet) else {
                throw OfficeError.invalidContent("Cannot resolve the print area of '\(sheet.name)'.", code: "XLSX_INVALID_PRINT_AREA")
            }
            let titles = printReferences("_xlnm.print_titles", of: sheet) ?? []
            let tables = tableAreas(of: sheet, styles: appearance.tableStyles)
            let looks = sheets.firstIndex { $0.name == sheet.name }.map { conditionalFormats.looks(ofSheetAt: $0, printed: areas) }
            var appearance = appearance
            appearance.isRightToLeft = sheet.printLayout.isRightToLeft
            let dimensions = sheet.rowHeights.count + sheet.columnWidths.count + sheet.hiddenRows.count + sheet.hiddenColumns.count
            let limits = source?.limits ?? .standard
            let objects = sheet.drawings.count + sheet.preservedDrawingAnchors.reduce(0) { $0 + SheetObject.shapeCount(of: $1) }
            guard objects <= limits.maxElementsPerSlide else {
                throw OfficeError.limitExceeded("'\(sheet.name)' has \(objects) drawings, more than \(limits.maxElementsPerSlide).")
            }
            let perArea = 1 + objects + sheet.preservedDrawingAnchors.count
                + sheet.printLayout.rowBreaks.count + sheet.printLayout.columnBreaks.count
                + sheet.sparklineGroups.reduce(0) { $0 + $1.items.count }
            guard dimensions <= work, max(1, areas.count) <= (work - dimensions) / perArea else {
                throw OfficeError.outputTooLarge
            }
            work -= dimensions + perArea * max(1, areas.count)
            var layout = SheetLayout(
                sheet: sheet, book: self, epoch1904: uses1904DateSystem, appearance: appearance,
                titleRows: titles.first(where: \.isWholeRows).map { $0.start.row...$0.end.row },
                titleColumns: titles.first(where: \.isWholeColumns).map { $0.start.column...$0.end.column },
                tables: tables, looks: looks ?? [:], package: source?.package, limits: limits
            )
            let contents = try layout.visibleCells()
            for index in 0..<max(1, areas.count) {
                layout.printArea = areas.isEmpty ? [] : [areas[index]]
                layout.areaIndex = index
                let grid = try layout.grid(contents, work: &work)
                additions += grid.additions + (index > 0 ? grid.visible.count : 0)
                guard additions <= SheetLayout.maxAdditions else { throw OfficeError.outputTooLarge }
                try body(layout, grid)
                layout.sheetPageOffset += grid.tiles.count
            }
        }
    }

    func printAreas(of sheet: Worksheet) -> [CellRange]? { printReferences("_xlnm.print_area", of: sheet) }

    /// An absent name leaves printing unrestricted. A name that cannot be resolved must never widen the area.
    private func printReferences(_ name: String, of sheet: Worksheet) -> [CellRange]? {
        let formula = sheet.keptNames.first { $0[attribute: "name"]?.lowercased() == name }?.textContent
            ?? sheet.definedNames.first { $0.key.lowercased() == name }?.value
        guard let formula else { return [] }
        return PrintReference.ranges(formula)
    }

    private func headerFooterPictures(of sheet: Worksheet) -> [String: SheetHeaderFooterPicture] {
        guard let source, let path = source.path(of: sheet),
              let relationship = sheet.printLayout.headerFooter?.pictureRelationship else { return [:] }
        return SheetHeaderFooterPicture.read(source.package, sheetPath: path, relationship: relationship, limits: source.limits)
    }
}

struct SheetLayout {
    let sheet: Worksheet
    let book: Workbook
    let epoch1904: Bool
    let appearance: WorkbookAppearance
    /// Empty for the whole sheet.
    var printArea: [CellRange] = []
    var areaIndex = 0
    var sheetPageOffset = 0
    let titleRows: ClosedRange<Int>?
    let titleColumns: ClosedRange<Int>?
    let tables: [TableStyleArea]
    /// What conditional formats add.
    let looks: [CellAddress: ConditionalLook]
    /// Where the pictures in shapes come from.
    let package: OPCPackage?
    let limits: SecurityLimits

    /// What all pages of a workbook may show beyond its cells: repeated titles, grid lines, headings and the text of
    /// headers and footers. Enough for 3,000 pages with all of them, at up to 400 MB of memory.
    static let maxAdditions = 600_000

    /// A page by its place in the grid of pages.
    struct Tile: Hashable {
        let area: Int
        let row: Int
        let column: Int
    }

    /// Where everything goes, without what it looks like.
    struct Grid {
        let page: SheetPageMetrics
        /// Print scale; lengths below include it.
        let zoom: Double
        let visible: [(CellAddress, CellAddress)]
        let rowEnds: [Int: Int]
        let columnEnds: [Int: Int]
        let columns: SheetAxis
        let rows: SheetAxis
        let horizontal: SheetAxis.Bands
        let vertical: SheetAxis.Bands
        /// Space for the numbers and letters of rows and columns.
        let headings: (width: Double, height: Double)
        let tableFormats: [CellAddress: CellStyle]
        /// Pages with content, in printing order.
        let tiles: [Tile]
        let objects: [SheetObject]
        let parts: [ObjectPart]
        /// Elements that these pages show beyond one for each cell.
        let additions: Int
    }

    /// What headers and footers need beyond the sheet.
    struct Marginal {
        let firstNumber: Int
        let total: Int
        let fileName: String?
        let now: Date
        let pictures: [String: SheetHeaderFooterPicture]
    }

    var columnUnit: ColumnWidthUnit { appearance.columnWidthUnit }

    private var isFitted: Bool {
        guard let setup = sheet.pageSetup else { return false }
        return sheet.printLayout.fitsToPage
            || (sheet.sourcePath == nil && (setup.fitToWidth != nil || setup.fitToHeight != nil))
    }

    /// `scale`, or what makes the content fit the requested number of pages. Fitting never enlarges.
    private func printScale(contentWidth: Double, contentHeight: Double, page: SheetPageMetrics) -> Double {
        guard isFitted else {
            // Some producers write 0 for a scale they do not set.
            return sheet.pageSetup?.scale.map { (10...400).contains($0) ? Double($0) / 100 : 1 } ?? 1
        }
        func factor(_ pages: Int?, _ available: Double, _ content: Double) -> Double {
            let count = pages ?? 1
            guard count > 0, content > 0 else { return 1 }
            return available * Double(count) / content
        }
        let fitting = min(
            factor(sheet.pageSetup?.fitToWidth, page.width, contentWidth),
            factor(sheet.pageSetup?.fitToHeight, page.height, contentHeight)
        )
        // Whole percentages, as Excel uses; the remainder also covers rows that do not fill a page.
        return min(1, max(0.1, (fitting * 100).rounded(.down) / 100))
    }

    private func isPrinted(row: Int) -> Bool {
        printArea.isEmpty || printArea.contains { ($0.start.row...$0.end.row).contains(row) }
    }

    private func isPrinted(column: Int) -> Bool {
        printArea.isEmpty || printArea.contains { ($0.start.column...$0.end.column).contains(column) }
    }

    private func isPrinted(_ address: CellAddress) -> Bool {
        printArea.isEmpty || printArea.contains { $0.contains(address) }
    }

    private func collectGridSpans(
        visible: [(CellAddress, CellAddress)]
    ) -> (rowEnds: [Int: Int], columnEnds: [Int: Int]) {
        var rowEnds: [Int: Int] = [:]
        var columnEnds: [Int: Int] = [:]
        for (address, end) in visible {
            // Titles outside the print area have a size, but no place of their own.
            if isPrinted(row: address.row) {
                rowEnds[address.row] = max(rowEnds[address.row] ?? 0, end.row)
            }
            if isPrinted(column: address.column) {
                columnEnds[address.column] = max(columnEnds[address.column] ?? 0, end.column)
            }
        }
        for item in visibleSparklines.map(\.item) {
            let loc = item.location
            rowEnds[loc.row] = max(rowEnds[loc.row] ?? 0, loc.row)
            columnEnds[loc.column] = max(columnEnds[loc.column] ?? 0, loc.column)
        }
        return (rowEnds, columnEnds)
    }

    var standardColumnWidth: Double {
        sheet.printLayout.defaultColumnWidth.map(columnUnit.points)
            ?? columnUnit.standardPoints(digits: sheet.printLayout.baseColumnWidth)
    }

    struct Contents {
        let cells: [(CellAddress, CellAddress)]
        let tableFormats: [CellAddress: CellStyle]
        let columns: SheetAxis
        let rows: SheetAxis
    }

    func grid(_ contents: Contents, work: inout Int) throws -> Grid {
        let page = SheetPageMetrics(sheet)
        let visible = try cellsInArea(contents.cells, work: &work)
        let tableFormats = contents.tableFormats
        let objects = printedObjects()
        let spans = collectGridSpans(visible: visible)
        var columns = contents.columns
        var rows = contents.rows
        columns.spans = spans.columnEnds
        rows.spans = spans.rowEnds
        if !objects.isEmpty {
            let widths = objects.map { ($0.from.column, $0.fromOffset.x.points + $0.width(columns)) }
            let heights = objects.map { ($0.from.row, $0.fromOffset.y.points + $0.height(rows)) }
            try columns.cover(widths, work: &work) { $0 <= CellAddress.maxColumn && isPrinted(column: $0) }
            try rows.cover(heights, work: &work, isPrinted: isPrinted(row:))
        }
        let standardHeight = sheet.printLayout.defaultRowHeight ?? 15
        let placed = paginate(columns: columns, rows: rows, page: page, headingHeight: standardHeight)
        let parts = parts(
            of: objects, columns: placed.columns, rows: placed.rows, horizontal: placed.horizontal, vertical: placed.vertical,
            zoom: placed.zoom
        )

        func place(_ address: CellAddress) -> Tile? {
            guard let x = placed.horizontal.places[address.column], let y = placed.vertical.places[address.row],
                  isPrinted(address) else { return nil }
            return Tile(area: areaIndex, row: y.page, column: x.page)
        }
        var tiles: Set<Tile> = []
        for (address, _) in visible { place(address).map { _ = tiles.insert($0) } }
        for sparkline in visibleSparklines { place(sparkline.item.location).map { _ = tiles.insert($0) } }
        tiles.formUnion(parts.map(\.tile))

        // Excel goes down before it goes right.
        let isOverThenDown = sheet.printLayout.isOverThenDown
        let ordered = tiles.sorted {
            isOverThenDown ? ($0.row, $0.column) < ($1.row, $1.column) : ($0.column, $0.row) < ($1.column, $1.row)
        }
        return Grid(
            page: page, zoom: placed.zoom, visible: visible, rowEnds: spans.rowEnds, columnEnds: spans.columnEnds,
            columns: placed.columns, rows: placed.rows, horizontal: placed.horizontal, vertical: placed.vertical,
            headings: placed.headings, tableFormats: tableFormats, tiles: ordered,
            objects: objects, parts: parts,
            additions: try parts.count + additions(of: ordered, visible: visible, placed: placed, page: page, work: &work)
        )
    }

    /// Counts what `appendPages` adds to the cells; stops soon after `maxAdditions`.
    private func additions(
        of tiles: [Tile], visible: [(CellAddress, CellAddress)], placed: Pagination, page: SheetPageMetrics, work: inout Int
    ) throws -> Int {
        let headerFooter = sheet.printLayout.headerFooter
        var count = tiles.count * (headerFooter?.elementCount(page: page, scale: placed.zoom, appearance: appearance) ?? 0)
        let (rowRepeats, columnRepeats) = (placed.vertical.repeating.count, placed.horizontal.repeating.count)
        if rowRepeats + columnRepeats > 0 {
            for (address, _) in visible where count <= Self.maxAdditions {
                count += (placed.vertical.titles?.contains(address.row) == true ? rowRepeats + 1 : 1)
                    * (placed.horizontal.titles?.contains(address.column) == true ? columnRepeats + 1 : 1) - 1
            }
        }
        let layers = (sheet.printLayout.showsGridLines ? 1 : 0) + (sheet.printLayout.showsHeadings ? 1 : 0)
        guard layers > 0 else { return count }
        // Even hidden or sub-point rows have to be visited before lines can be omitted.
        for tile in tiles {
            let row = placed.vertical.pages[tile.row], column = placed.horizontal.pages[tile.column]
            work -= row.last - row.first + 1 + column.last - column.first + 1
            if row.repeatsTitles { work -= placed.vertical.titles?.count ?? 0 }
            if column.repeatsTitles { work -= placed.horizontal.titles?.count ?? 0 }
            guard work >= 0 else { throw OfficeError.outputTooLarge }
        }
        func lineCounts(_ axis: SheetAxis, _ bands: SheetAxis.Bands, on pages: Set<Int>) -> [Int: Int] {
            Dictionary(uniqueKeysWithValues: pages.map { ($0, axis.lines(on: bands.pages[$0], titles: bands.titles).count) })
        }
        let rows = lineCounts(placed.rows, placed.vertical, on: Set(tiles.map(\.row)))
        let columns = lineCounts(placed.columns, placed.horizontal, on: Set(tiles.map(\.column)))
        for tile in tiles where count <= Self.maxAdditions { count += layers * (1 + (rows[tile.row] ?? 0) + (columns[tile.column] ?? 0)) }
        return count
    }

    private struct Pagination {
        let zoom: Double
        let columns: SheetAxis
        let rows: SheetAxis
        let horizontal: SheetAxis.Bands
        let vertical: SheetAxis.Bands
        let headings: (width: Double, height: Double)
    }

    /// Finds the print scale and distributes rows and columns over pages.
    private func paginate(columns: SheetAxis, rows: SheetAxis, page: SheetPageMetrics, headingHeight: Double) -> Pagination {
        let (firstRow, firstColumn) = (printArea.map(\.start.row).min(), printArea.map(\.start.column).min())
        func extent(_ axis: SheetAxis, first: Int?) -> Double {
            (axis.spans.values.max().map { axis.position($0 + 1) } ?? 0) - (first.map(axis.position) ?? 0)
        }
        let digits = String(rows.spans.values.max() ?? 1).count
        let headings = sheet.printLayout.showsHeadings
            ? (width: (Double(max(2, digits)) * columnUnit.digitPixels + 9) * 0.75, height: headingHeight) : (width: 0, height: 0)
        let (contentWidth, contentHeight) = (extent(columns, first: firstColumn), extent(rows, first: firstRow))

        func paginated(at zoom: Double) -> Pagination {
            let (scaledColumns, scaledRows) = (columns.scaled(by: zoom), rows.scaled(by: zoom))
            // Like Excel, fitting to pages ignores manual breaks.
            return Pagination(
                zoom: zoom, columns: scaledColumns, rows: scaledRows,
                horizontal: scaledColumns.bands(
                    limit: page.width - headings.width * zoom,
                    breaks: isFitted ? [] : sheet.printLayout.columnBreaks, titles: titleColumns, firstIndex: firstColumn
                ),
                vertical: scaledRows.bands(
                    limit: page.height - headings.height * zoom,
                    breaks: isFitted ? [] : sheet.printLayout.rowBreaks, titles: titleRows, firstIndex: firstRow
                ),
                headings: (headings.width * zoom, headings.height * zoom)
            )
        }
        var zoom = printScale(
            contentWidth: contentWidth + headings.width, contentHeight: contentHeight + headings.height, page: page
        )
        var result = paginated(at: zoom)
        // Titles, and rows that do not fill a page, can take one page more. Large sheets are not worth another pass.
        func isTooLong(_ pages: Int, _ wanted: Int?) -> Bool { (wanted ?? 1) > 0 && pages > (wanted ?? 1) }
        var attempts = isFitted && rows.spans.count + columns.spans.count <= 20_000 ? 15 : 0
        while attempts > 0, zoom > 0.1,
              isTooLong(result.horizontal.pages.count, sheet.pageSetup?.fitToWidth)
                || isTooLong(result.vertical.pages.count, sheet.pageSetup?.fitToHeight) {
            zoom = max(0.1, ((zoom * 100).rounded() - 1) / 100)
            result = paginated(at: zoom)
            attempts -= 1
        }
        return result
    }

    /// Stored heights, and the heights Excel would fit to the text of the other rows. Only wrapped and turned text is measured.
    private func rowHeights(
        of visible: [(CellAddress, CellAddress)],
        columns: SheetAxis,
        standard: Double,
        page: SheetPageMetrics
    ) -> [Int: Double] {
        var heights = sheet.rowHeights.mapValues { $0.isFinite ? min(410, max(0, $0)) : standard }
        for (address, end) in visible where sheet.rowHeights[address.row] == nil && address.row == end.row {
            guard let cell = sheet.cells[address], cell.value != .blank else { continue }
            let size = cell.style.fontSize ?? 11
            let width = columns.length(from: address.column, to: end.column)
            var needed = size * 1.27
            // No glyph is wider than two em, so short text needs no measuring.
            if cell.style.wrapsText, !cell.isRotated, case .text(let text) = cell.value,
               Double(text.utf16.count) * size * 2 > width - 4 || text.contains(where: \.isNewline) {
                let styled = looks[address]?.applied(to: cell) ?? cell
                let body = styled.renderedBody(width: width, room: (0, 0), zoom: 1, epoch1904: epoch1904, appearance: appearance)
                needed = max(needed, KinsokuTextLayout.size(of: body, width: width, defaultFontSize: 11).height + 1)
            } else if cell.style.textRotation ?? 0 != 0 {
                let styled = looks[address]?.applied(to: cell) ?? cell
                let body = styled.renderedBody(width: width, room: (0, 0), zoom: 1, epoch1904: epoch1904, appearance: appearance)
                needed = max(needed, styled.turnedHeight(of: body) ?? 0)
            }
            if needed > heights[address.row] ?? standard { heights[address.row] = min(page.height, needed) }
        }
        return heights
    }

    func appendPages(
        of grid: Grid, to pages: inout [OfficePage], references: WorksheetReferences, marginal: Marginal
    ) throws {
        var tiles: [Tile: [PageElement]] = [:]
        for tile in grid.tiles { tiles[tile] = gridLineElements(on: tile, in: grid) }
        appendCellAndBorderElements(in: grid, into: &tiles)
        appendSparklineElements(in: grid, into: &tiles)
        try appendObjectElements(in: grid, references: references, into: &tiles)
        let section = SemanticNode(
            .section, id: book.sheets.firstIndex { $0.name == sheet.name } ?? book.sheets.count, title: sheet.name
        )
        for (index, tile) in grid.tiles.enumerated() {
            var elements = mirrored((tiles[tile] ?? []) + headingElements(on: tile, in: grid), page: grid.page).map {
                $0.enclosed(in: [section])
            }
            if let headerFooter = sheet.printLayout.headerFooter {
                let facts = SheetPageFacts(
                    number: marginal.firstNumber + index, total: marginal.total, sheetName: sheet.name,
                    fileName: marginal.fileName, now: marginal.now, epoch1904: epoch1904
                )
                elements += headerFooter.elements(
                    facts: facts, isFirstPage: sheetPageOffset == 0 && index == 0, page: grid.page, scale: grid.zoom,
                    appearance: appearance, pictures: marginal.pictures
                )
            }
            // The theme is for charts. Excel prints on white paper, whatever its window colour is.
            var page = OfficePage(size: grid.page.size, elements: elements, theme: appearance.theme)
            page.paperColor = .white
            pages.append(page)
        }
    }

    /// The elements of a page of a sheet that runs from right to left: its first column stands at the right margin.
    private func mirrored(_ elements: [PageElement], page: SheetPageMetrics) -> [PageElement] {
        guard appearance.isRightToLeft else { return elements }
        let axis = page.leftMargin + page.size.width.points - page.rightMargin
        return elements.map { element in
            var result = element
            switch element {
            case .textBox(var box):
                (box.text.insets.leading, box.text.insets.trailing) = (box.text.insets.trailing, box.text.insets.leading)
                for index in box.text.paragraphs.indices where !box.text.isTurned {
                    switch box.text.paragraphs[index].style.alignment {
                    case .leading: box.text.paragraphs[index].style.alignment = .trailing
                    case .trailing: box.text.paragraphs[index].style.alignment = .leading
                    default: break
                    }
                }
                result = .textBox(box)
            case .connector(var line):
                line.isFlippedHorizontally.toggle()
                result = .connector(line)
            case .group(var group) where group.clipsToFrame:
                group.elements = mirrored(group.elements, page: page)
                result = .group(group)
            default: break
            }
            guard var frame = result.frame else { return result }
            frame.x = .pt(axis - frame.x.points - frame.width.points)
            result.frame = frame
            return result
        }
    }

    /// Where the cells of a page start: behind the margins and the headings, and centred if the sheet asks for it.
    func corner(of tile: Tile, in grid: Grid) -> (x: Double, y: Double) {
        let width = grid.page.width - grid.headings.width - grid.horizontal.pages[tile.column].length
        let height = grid.page.height - grid.headings.height - grid.vertical.pages[tile.row].length
        return (
            grid.page.leftMargin + grid.headings.width + (sheet.printLayout.isCenteredHorizontally ? max(0, width / 2) : 0),
            grid.page.topMargin + grid.headings.height + (sheet.printLayout.isCenteredVertically ? max(0, height / 2) : 0)
        )
    }

    /// Printed grid lines around all cells of the page, behind everything else.
    private func gridLineElements(on tile: Tile, in grid: Grid) -> [PageElement] {
        guard sheet.printLayout.showsGridLines else { return [] }
        let corner = corner(of: tile, in: grid)
        let (columnPage, rowPage) = (grid.horizontal.pages[tile.column], grid.vertical.pages[tile.row])
        let (right, bottom) = (corner.x + columnPage.length, corner.y + rowPage.length)
        let stroke = OfficeStrokeStyle(width: .pt(0.25), color: .hex("808080"))
        func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> PageElement {
            .connector(Connector(from: OfficePoint(x: .pt(x1), y: .pt(y1)), to: OfficePoint(x: .pt(x2), y: .pt(y2)), stroke: stroke))
        }
        var result = [line(right, corner.y, right, bottom), line(corner.x, bottom, right, bottom)]
        for column in grid.columns.lines(on: columnPage, titles: grid.horizontal.titles) where corner.x + column.offset < right {
            result.append(line(corner.x + column.offset, corner.y, corner.x + column.offset, bottom))
        }
        for row in grid.rows.lines(on: rowPage, titles: grid.vertical.titles) where corner.y + row.offset < bottom {
            result.append(line(corner.x, corner.y + row.offset, right, corner.y + row.offset))
        }
        return result
    }

    /// The letters of the columns and the numbers of the rows.
    private func headingElements(on tile: Tile, in grid: Grid) -> [PageElement] {
        guard sheet.printLayout.showsHeadings else { return [] }
        let corner = corner(of: tile, in: grid)
        let (columnPage, rowPage) = (grid.horizontal.pages[tile.column], grid.vertical.pages[tile.row])
        let style = TextStyle(
            fontSize: appearance.fontSize * grid.zoom, color: .black, fonts: FontSet(latin: appearance.fontName)
        )
        func heading(_ text: String, x: Double, y: Double, width: Double, height: Double) -> PageElement {
            var body = TextBody(text, style: style, alignment: .center, verticalAnchor: .middle, insets: .zero)
            body.wrapsText = false
            let frame = OfficeFrame.pt(x: x, y: y, width: width, height: height)
            return .textBox(TextBox(body, frame: frame, stroke: OfficeStrokeStyle(width: .pt(0.25), color: .hex("808080")))).asArtifact()
        }
        let columns = grid.columns.lines(on: columnPage, titles: grid.horizontal.titles)
        let rows = grid.rows.lines(on: rowPage, titles: grid.vertical.titles)
        return columns.filter { $0.offset < columnPage.length && $0.length >= 1 }.map {
            let letters = CellAddress(uncheckedRow: 1, column: $0.index).description.filter(\.isLetter)
            return heading(
                letters, x: corner.x + $0.offset, y: corner.y - grid.headings.height, width: $0.length, height: grid.headings.height
            )
        } + rows.filter { $0.offset < rowPage.length && $0.length >= 1 }.map {
            heading(
                String($0.index), x: corner.x - grid.headings.width, y: corner.y + $0.offset,
                width: grid.headings.width, height: $0.length
            )
        }
    }

    private var visibleSparklines: [(group: SparklineGroup, item: SparklineGroup.Item)] {
        sheet.sparklineGroups.flatMap { group in
            group.items.filter {
                !sheet.hiddenRows.contains($0.location.row) && !sheet.hiddenColumns.contains($0.location.column)
                    && isPrinted($0.location)
            }.map { (group, $0) }
        }
    }

    private func appendSparklineElements(
        in grid: Grid,
        into tiles: inout [Tile: [PageElement]]
    ) {
        for (group, item) in visibleSparklines {
            guard let x = grid.horizontal.places[item.location.column],
                  let y = grid.vertical.places[item.location.row] else { continue }
            let tile = Tile(area: areaIndex, row: y.page, column: x.page)
            let corner = corner(of: tile, in: grid)
            let endCol = grid.columnEnds[item.location.column] ?? item.location.column
            let endRow = grid.rowEnds[item.location.row] ?? item.location.row
            let frame = OfficeFrame.pt(
                x: corner.x + x.offset,
                y: corner.y + y.offset,
                width: min(grid.page.width - x.offset, grid.columns.length(from: item.location.column, to: endCol)),
                height: min(grid.page.height - y.offset, grid.rows.length(from: item.location.row, to: endRow))
            )
            let values = resolveSparklineValues(formula: item.formula, includeHidden: group.includesHiddenCells)
            tiles[tile, default: []]
                += renderSparklineElements(group: group, item: item, values: values, cellFrame: frame)
        }
    }

    /// Locate the relevant rows in the sorted worksheet once per area, including repeated titles.
    private func cellsInArea(_ cells: [(CellAddress, CellAddress)], work: inout Int) throws -> [(CellAddress, CellAddress)] {
        guard let area = printArea.first else { return cells }
        func lowerBound(_ row: Int) -> Int {
            var low = 0, high = cells.count
            while low < high {
                let mid = (low + high) / 2
                if cells[mid].0.row < row { low = mid + 1 } else { high = mid }
            }
            return low
        }
        var rows = [area.start.row...area.end.row]
        if let titleRows {
            if titleRows.overlaps(rows[0]) {
                rows = [min(titleRows.lowerBound, area.start.row)...max(titleRows.upperBound, area.end.row)]
            } else {
                rows.append(titleRows)
                rows.sort { $0.lowerBound < $1.lowerBound }
            }
        }
        var result: [(CellAddress, CellAddress)] = []
        for range in rows {
            let candidates = cells[lowerBound(range.lowerBound)..<lowerBound(range.upperBound + 1)]
            guard candidates.count <= work else { throw OfficeError.outputTooLarge }
            work -= candidates.count
            for cell in candidates {
                let col = cell.0.column
                if (area.start.column...area.end.column).contains(col) || titleColumns?.contains(col) == true { result.append(cell) }
            }
        }
        return result
    }

    /// Visible cells and the formats that tables give them. Shared across all print areas of a worksheet.
    func visibleCells() throws -> Contents {
        let ranges = sheet.mergedRanges.sorted { $0.start < $1.start }
        var pending = ranges[...]
        var coveredUntil: [Int: Int] = [:]
        var budget = CellAddress.maxRow
        var cells: [(CellAddress, CellAddress)] = []
        cells.reserveCapacity(sheet.cells.count)
        var tableFormats: [CellAddress: CellStyle] = [:]
        var tableCursor = TableStyleCursor(tables, hiddenRows: sheet.hiddenRows)
        for address in (Array(sheet.cells.keys) + emptyPaintedCells()).sorted() {
            var end = address
            while let range = pending.first, range.start <= address {
                let count = range.end.column - range.start.column + 1
                guard count <= budget else { throw OfficeError.outputTooLarge }
                budget -= count
                if range.start == range.end { pending = pending.dropFirst(); continue }
                if range.start == address { end = range.end }
                for column in range.start.column...range.end.column {
                    coveredUntil[column] = max(coveredUntil[column] ?? 0, range.end.row)
                }
                pending = pending.dropFirst()
            }
            guard !sheet.hiddenRows.contains(address.row), !sheet.hiddenColumns.contains(address.column),
                  end != address || address.row > (coveredUntil[address.column] ?? 0) else { continue }
            let table = tables.isEmpty ? nil : tableCursor.format(at: address)
            let cell = sheet.cells[address]
            if cell.map({ $0.value == .blank && $0.formula == nil && !$0.style.isVisibleWhenEmpty }) ?? true,
               looks[address]?.isVisibleWhenEmpty != true, table?.isVisibleWhenEmpty != true { continue }
            if let table { tableFormats[address] = table }
            cells.append((address, end))
        }
        let columns = SheetAxis(
            sizes: sheet.columnWidths.mapValues { $0.isFinite ? columnUnit.points($0) : standardColumnWidth },
            hidden: sheet.hiddenColumns, standard: standardColumnWidth
        )
        let standard = sheet.printLayout.defaultRowHeight ?? 15
        let rows = SheetAxis(
            sizes: rowHeights(of: cells, columns: columns, standard: standard, page: SheetPageMetrics(sheet)),
            hidden: sheet.hiddenRows, standard: standard
        )
        return Contents(cells: cells, tableFormats: tableFormats, columns: columns, rows: rows)
    }

    /// Cells that the file does not store, but a conditional format or the style of a table paints. Very large tables paint
    /// only stored cells.
    private func emptyPaintedCells() -> [CellAddress] {
        var budget = 100_000
        var result = looks.keys.filter { sheet.cells[$0] == nil }
        for range in tables.map(\.range) {
            guard range.cellCount <= budget else { continue }
            budget -= Int(range.cellCount)
            for row in range.start.row...range.end.row {
                for column in range.start.column...range.end.column {
                    let address = CellAddress(uncheckedRow: row, column: column)
                    if sheet.cells[address] == nil, looks[address] == nil { result.append(address) }
                }
            }
        }
        return result
    }

    private func resolveSparklineValues(
        formula: String,
        includeHidden: Bool
    ) -> [Double?] {
        let trimmed = formula.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetSheet: Worksheet
        let refPart: String
        if let bangIdx = trimmed.lastIndex(of: "!") {
            var rawSheet = String(trimmed[..<bangIdx])
            if rawSheet.hasPrefix("'") && rawSheet.hasSuffix("'") && rawSheet.count >= 2 {
                rawSheet = String(rawSheet.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            targetSheet = book.sheets.first { $0.name.caseInsensitiveCompare(rawSheet) == .orderedSame } ?? sheet
            refPart = String(trimmed[trimmed.index(after: bangIdx)...])
        } else {
            targetSheet = sheet
            refPart = trimmed
        }
        let cleanRef = refPart.replacingOccurrences(of: "$", with: "")
        let range: CellRange
        if let r = try? CellRange(cleanRef) {
            range = r.normalized
        } else if let a = try? CellAddress(cleanRef) {
            range = CellRange(uncheckedStart: a, end: a)
        } else {
            return []
        }
        guard range.cellCount <= 4_096 else { return [] }
        var out: [Double?] = []
        for r in range.start.row...range.end.row {
            if !includeHidden && targetSheet.hiddenRows.contains(r) { continue }
            for c in range.start.column...range.end.column {
                if !includeHidden && targetSheet.hiddenColumns.contains(c) { continue }
                let addr = CellAddress(uncheckedRow: r, column: c)
                out.append(Self.numericValue(of: targetSheet.cells[addr], epoch1904: epoch1904))
            }
        }
        return out
    }

    static func numericValue(of cell: Cell?, epoch1904: Bool) -> Double? {
        guard let val = cell?.value else { return nil }
        switch val {
        case .number(let n): return n.isFinite ? n : nil
        case .date(let d): return SpreadsheetFormat.serial(d, epoch1904: epoch1904)
        default: return nil
        }
    }
}

extension Workbook {
    /// Writes the workbook in another format. PDF contains the printed pages, HTML the cells of all sheets.
    ///
    /// SVG, PNG and JPEG throw `OfficeError.invalidArgument` when there are several pages.
    public func export(_ format: OfficeExportFormat) throws -> Data {
        try format == .html ? Data(html().utf8) : pages().export(format)
    }

    /// The page at a zero-based index. Every call lays out the whole workbook, so keep `pages()` when you need several.
    public func page(at index: Int) throws -> OfficePage {
        try pages().page(at: index)
    }

    /// Writes one file for each page and gives their URLs. See `OfficePages.exportPages(_:to:)`.
    @discardableResult
    public func exportPages(_ format: OfficeExportFormat, to directory: URL) throws -> [URL] {
        try pages().exportPages(format, to: directory)
    }

    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    /// Draws the page at a zero-based index. `scale` is in pixels for each point.
    public func renderPage(at index: Int, scale: Double = 2) throws -> CGImage {
        try page(at: index).render(scale: scale)
    }

    /// Draws the page at a zero-based index with `maxPixelSize` pixels on its longer side.
    public func thumbnail(at index: Int, maxPixelSize: Int = 320) throws -> CGImage {
        try page(at: index).thumbnail(maxPixelSize: maxPixelSize)
    }
    #endif
}

private extension TextBody {
    /// Its lines run up or down, where left and right are not the sides of the cell.
    var isTurned: Bool { direction != .horizontal }
}
