import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension SheetLayout {
    /// The elements of a page in the order they are painted.
    private struct Layers {
        var cells: [PageElement] = []
        /// Text that runs over the fills of the empty cells beside it.
        var overflowing: [PageElement] = []
        /// Borders lie over both.
        var borders: [PageElement] = []
    }

    func appendCellAndBorderElements(in grid: Grid, into tiles: inout [Tile: [PageElement]]) {
        var layers: [Tile: Layers] = [:]
        var overflowMap: OverflowMap?
        let printed = Set(grid.tiles)
        let table = SemanticNode(.table(semantics(of: grid)), id: areaIndex)
        let (repeatingRows, repeatingColumns) = (grid.vertical.repeating, grid.horizontal.repeating)
        for (address, end) in grid.visible {
            var cell = sheet.cells[address] ?? Cell()
            if let table = grid.tableFormats[address] {
                cell.style = cell.style.over(table: table, normalFontColor: appearance.fontColor)
            }
            cell = looks[address]?.applied(to: cell) ?? cell
            func draw(on tile: Tile, x: Double, y: Double, isRepeated: Bool) {
                let room = overflowRoom(
                    of: cell, at: address, end: end, x: x, grid: grid, map: &overflowMap
                )
                var path = [table] + SemanticTable.path(row: address.row, column: address.column)
                if isRepeated { path.insert(SemanticNode(.artifact(.repetition), id: tile.row * 65_536 + tile.column + 1), at: 0) }
                append(
                    cell, at: address, end: end, x: x, y: y, room: room, tile: tile, grid: grid, path: path,
                    to: &layers[tile, default: .init()]
                )
            }
            let columns = Self.places(of: address.column, in: grid.horizontal, axis: grid.columns, repeating: repeatingColumns)
            for y in Self.places(of: address.row, in: grid.vertical, axis: grid.rows, repeating: repeatingRows) {
                for x in columns where printed.contains(Tile(area: areaIndex, row: y.page, column: x.page)) {
                    draw(
                        on: Tile(area: areaIndex, row: y.page, column: x.page), x: x.offset, y: y.offset,
                        isRepeated: y.isRepeated || x.isRepeated
                    )
                }
            }
        }
        for (tile, layer) in layers { tiles[tile, default: []] += layer.cells + layer.overflowing + layer.borders }
    }

    /// The cells of a print area as a table. Print titles and the first rows of Excel tables are its headers.
    private func semantics(of grid: Grid) -> SemanticTable {
        SemanticTable {
            let headers = sheet.tables.filter(\.hasHeaderRow).map(\.range.normalized)
            func isHeader(_ cell: CellAddress) -> Bool {
                titleRows?.contains(cell.row) == true
                    || headers.contains { $0.start.row == cell.row && ($0.start.column...$0.end.column).contains(cell.column) }
            }
            // Without a header that the file names, a first row that holds only text is one.
            var textRow: Int?
            if let first = grid.visible.first?.0.row, grid.visible.last?.0.row != first,
               !grid.visible.contains(where: { isHeader($0.0) }),
               grid.visible.prefix(while: { $0.0.row == first }).allSatisfy({
                   if case .text = sheet.cells[$0.0]?.value { true } else { false }
               }) {
                textRow = first
            }
            return grid.visible.map { start, end in
                let scope: SemanticRole.HeaderScope? = isHeader(start) || start.row == textRow ? .column
                    : titleColumns?.contains(start.column) == true ? .row : nil
                return SemanticTable.Cell(rows: start.row...end.row, columns: start.column...end.column, scope: scope)
            }
        }
    }

    /// Where a row or column stands: at its own place and, as a title, on the pages that repeat it.
    private static func places(
        of index: Int, in bands: SheetAxis.Bands, axis: SheetAxis, repeating: [Int]
    ) -> [(page: Int, offset: Double, isRepeated: Bool)] {
        let own = bands.places[index].map { [($0.page, $0.offset, false)] } ?? []
        guard let titles = bands.titles, titles.contains(index) else { return own }
        let offset = axis.length(from: titles.lowerBound, to: index - 1)
        return own + repeating.map { ($0, offset, true) }
    }

    /// Width of the empty cells behind this one that its text is centred across.
    private func selectionWidth(from address: CellAddress, cell: Cell, grid: Grid) -> Double {
        guard cell.style.alignment == .centerContinuous, cell.value != .blank else { return 0 }
        var last = address.column
        while last < CellAddress.maxColumn,
              let next = sheet.cells[CellAddress(uncheckedRow: address.row, column: last + 1)],
              next.value == .blank, next.formula == nil, next.style.alignment == .centerContinuous { last += 1 }
        guard last > address.column else { return 0 }
        return (address.column + 1...last).reduce(0) { $0 + grid.columns.size(of: $1) }
    }

    private func overflowRoom(
        of cell: Cell, at address: CellAddress, end: CellAddress, x: Double, grid: Grid, map: inout OverflowMap?
    ) -> (left: Double, right: Double) {
        let available = grid.page.width - grid.headings.width - x
        let width = min(available, grid.columns.length(from: address.column, to: end.column))
        guard address == end, cell.mayOverflow(width: width, zoom: grid.zoom) else { return (0, 0) }
        let known = map ?? overflowMap(zoom: grid.zoom)
        map = known
        let free = known.room(around: address)
        return (min(free.left, x), min(free.right, max(0, available - width)))
    }

    private func append(
        _ cell: Cell,
        at address: CellAddress,
        end: CellAddress,
        x: Double,
        y: Double,
        room: (left: Double, right: Double),
        tile: Tile,
        grid: Grid,
        path: [SemanticNode],
        to layers: inout Layers
    ) {
        let corner = corner(of: tile, in: grid)
        let (cellX, cellY) = (corner.x + x, corner.y + y)
        let cellW = min(grid.page.width - grid.headings.width - x, grid.columns.length(from: address.column, to: end.column))
        let cellH = min(grid.page.height - grid.headings.height - y, grid.rows.length(from: address.row, to: end.row))
        let frame = OfficeFrame.pt(x: cellX, y: cellY, width: cellW, height: cellH)
        let look = looks[address]
        let iconSize = ConditionalIcon.size(fontSize: min(409, max(1, cell.style.fontSize ?? 11)) * grid.zoom)
        let body = cell.renderedBody(
            width: cellW, room: room, zoom: grid.zoom, epoch1904: epoch1904, appearance: appearance,
            iconWidth: look?.icon == nil ? 0 : iconSize.column,
            isAtSheetEdge: (1..<address.column).allSatisfy(sheet.hiddenColumns.contains)
        )
        var fill = look?.fill ?? cell.style.fill(palette: appearance.palette)
        // Grid lines do not cross a merged cell.
        if fill == .none, address != end, sheet.printLayout.showsGridLines { fill = .solid(.white) }
        var box = TextBox(body, frame: frame, fill: fill, name: address.description)
        if !body.plainText.isEmpty, let address = cell.webAddress { box.hyperlink = .url(address) }
        let selection = selectionWidth(from: address, cell: cell, grid: grid)
        if selection > 0 {
            box.text = cell.renderedBody(
                width: cellW + selection, room: (0, 0), zoom: grid.zoom, epoch1904: epoch1904, appearance: appearance
            )
            box.frame.width = .pt(cellW + selection)
        }
        var graphics = look?.bar?.elements(in: frame, zoom: grid.zoom, isMirrored: appearance.isRightToLeft) ?? []
        if let icon = look?.icon {
            graphics += icon.elements(in: Self.iconFrame(iconSize, in: frame, style: cell.style, isAlone: look?.hidesValue == true))
        }
        if var turned = cell.turnedBox(body, in: frame, zoom: grid.zoom) {
            (turned.name, turned.hyperlink) = (box.name, box.hyperlink)
            layers.cells.append(.shape(AutoShape(.rectangle, frame: frame, fill: fill, stroke: nil)))
            layers.cells += graphics
            layers.overflowing.append(.textBox(turned).enclosed(in: path))
        } else if !graphics.isEmpty {
            if fill != .none { layers.cells.append(.shape(AutoShape(.rectangle, frame: frame, fill: fill, stroke: nil))) }
            box.fill = .none
            layers.cells += graphics + [.textBox(box).enclosed(in: path)]
        } else if room != (0, 0) || selection > 0, !body.plainText.isEmpty {
            if fill != .none {
                layers.cells.append(.shape(AutoShape(.rectangle, frame: frame, fill: fill, stroke: nil)))
                box.fill = .none
            }
            layers.overflowing.append(.textBox(box).enclosed(in: path))
        } else {
            layers.cells.append(body.plainText.isEmpty ? .textBox(box).asDecoration(in: path) : .textBox(box).enclosed(in: path))
        }
        if let borders = cell.style.borders, !borders.isEmpty {
            Self.appendBorderConnectors(borders, x: cellX, y: cellY, width: cellW, height: cellH, into: &layers.borders)
        }
    }

    /// An icon stands at the start of its cell. Only without the value does it follow the alignment.
    private static func iconFrame(
        _ size: (icon: Double, column: Double), in cell: OfficeFrame, style: CellStyle, isAlone: Bool
    ) -> OfficeFrame {
        let side = min(size.icon, cell.width.points, cell.height.points)
        let (width, height) = (cell.width.points - side, cell.height.points - side)
        let margin = min((size.column - size.icon) / 2, width / 2, height / 2)
        let x = switch isAlone ? style.alignment : nil {
        case .center, .centerContinuous, .distributed: width / 2
        case .right: width - margin
        default: margin
        }
        let y = switch style.verticalAlignment {
        case .top: margin
        case .center, .justified, .distributed: height / 2
        case .bottom, nil: height - margin
        }
        return .pt(x: cell.x.points + x, y: cell.y.points + y, width: side, height: side)
    }

    /// What decides how far text runs beside its cell, prepared once per sheet.
    private struct OverflowMap {
        /// Right edges of all columns, starting with 0 for the left edge of the first.
        let edges: [Double]
        /// By row, the columns where text stops: filled cells and both ends of merged ranges, in order.
        let stops: [Int: [Int]]

        func room(around address: CellAddress) -> (left: Double, right: Double) {
            let columns = stops[address.row] ?? []
            var (low, high) = (0, columns.count)
            while low < high {
                let middle = (low + high) / 2
                if columns[middle] < address.column { low = middle + 1 } else { high = middle }
            }
            let previous = low > 0 ? columns[low - 1] : 0
            while low < columns.count, columns[low] == address.column { low += 1 }
            let next = low < columns.count ? columns[low] : edges.count
            return (edges[address.column - 1] - edges[previous], edges[next - 1] - edges[address.column])
        }
    }

    private func overflowMap(zoom: Double) -> OverflowMap {
        var edges = [0.0]
        edges.reserveCapacity(CellAddress.maxColumn + 1)
        for column in 1...CellAddress.maxColumn {
            let width = sheet.hiddenColumns.contains(column)
                ? 0 : sheet.columnWidths[column].map(columnUnit.points) ?? standardColumnWidth
            edges.append(edges[column - 1] + width * zoom)
        }
        var stops: [Int: [Int]] = [:]
        for (address, cell) in sheet.cells where cell.value != .blank || cell.formula != nil {
            stops[address.row, default: []].append(address.column)
        }
        // `visibleCells` has already bounded the number of merged ranges, but not their height.
        var budget = CellAddress.maxRow
        for range in sheet.mergedRanges {
            let rows = range.start.row...min(range.end.row, range.start.row + max(0, budget - 1))
            budget -= rows.count
            guard budget > 0 else { break }
            for row in rows { stops[row, default: []] += [range.start.column, range.end.column] }
        }
        return OverflowMap(edges: edges, stops: stops.mapValues { $0.sorted() })
    }

    private static func appendBorderConnectors(
        _ borders: CellBorders,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        into elements: inout [PageElement]
    ) {
        func addEdge(_ edge: CellBorderEdge?, x1: Double, y1: Double, x2: Double, y2: Double) {
            guard let edge, let stroke = edge.strokeStyle else { return }
            elements.append(.connector(Connector(
                from: OfficePoint(x: .pt(x1), y: .pt(y1)),
                to: OfficePoint(x: .pt(x2), y: .pt(y2)),
                stroke: stroke
            )))
        }
        addEdge(borders.top, x1: x, y1: y, x2: x + width, y2: y)
        addEdge(borders.bottom, x1: x, y1: y + height, x2: x + width, y2: y + height)
        addEdge(borders.left, x1: x, y1: y, x2: x, y2: y + height)
        addEdge(borders.right, x1: x + width, y1: y, x2: x + width, y2: y + height)
        if borders.hasDiagonalDown {
            addEdge(borders.diagonal, x1: x, y1: y, x2: x + width, y2: y + height)
        }
        if borders.hasDiagonalUp {
            addEdge(borders.diagonal, x1: x, y1: y + height, x2: x + width, y2: y)
        }
    }
}

private extension CellBorderEdge {
    var strokeStyle: OfficeStrokeStyle? {
        guard style != .none else { return nil }
        let lineWidth: Double
        let dash: LineDash
        switch style {
        case .none: return nil
        case .hair: (lineWidth, dash) = (0.35, .solid)
        case .dotted: (lineWidth, dash) = (0.75, .dot)
        case .dashed, .dashDot, .dashDotDot: (lineWidth, dash) = (0.75, .dash)
        case .thin: (lineWidth, dash) = (0.75, .solid)
        case .medium: (lineWidth, dash) = (1.5, .solid)
        case .mediumDashed, .mediumDashDot, .mediumDashDotDot, .slantDashDot:
            (lineWidth, dash) = (1.5, .dash)
        case .double: (lineWidth, dash) = (1.75, .solid)
        case .thick: (lineWidth, dash) = (2.25, .solid)
        }
        let col = color ?? .black
        return OfficeStrokeStyle(width: .pt(lineWidth), color: col, dash: dash)
    }
}
