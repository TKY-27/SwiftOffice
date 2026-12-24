import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

struct SheetPageMetrics {
    let size: OfficeSize
    let leftMargin: Double
    let rightMargin: Double
    let topMargin: Double
    let bottomMargin: Double
    let headerMargin: Double
    let footerMargin: Double

    /// Printable area.
    var width: Double { max(72, size.width.points - leftMargin - rightMargin) }
    var height: Double { max(72, size.height.points - topMargin - bottomMargin) }

    init(_ setup: WorksheetPageSetup?) {
        // ECMA-376-1 §18.3.1.63, the sizes in common use.
        let portrait: OfficeSize = switch setup?.paperSize {
        case 1, 2: .pt(width: 612, height: 792)
        case 3: .pt(width: 792, height: 1_224)
        case 5: .pt(width: 612, height: 1_008)
        case 7: .pt(width: 522, height: 756)
        case 8: .pt(width: 841.9, height: 1_190.55)
        case 11: .pt(width: 419.55, height: 595.3)
        case 12: .pt(width: 728.5, height: 1_031.8)
        case 13: .pt(width: 515.9, height: 728.5)
        default: .a4Portrait
        }
        size = setup?.orientation == .landscape ? OfficeSize(width: portrait.height, height: portrait.width) : portrait
        func points(_ inches: Double?, standard: Double, least: Double) -> Double {
            max(least, min(144, (inches ?? standard) * 72))
        }
        let margins = setup?.margins
        leftMargin = points(margins?.left, standard: 0.7, least: 4)
        rightMargin = points(margins?.right, standard: 0.7, least: 4)
        topMargin = points(margins?.top, standard: 0.75, least: 4)
        bottomMargin = points(margins?.bottom, standard: 0.75, least: 4)
        headerMargin = points(margins?.header, standard: 0.3, least: 0)
        footerMargin = points(margins?.footer, standard: 0.3, least: 0)
    }
}

/// The rows or the columns of a sheet. Only boundaries used by a cell, an explicit dimension or a merge are stored:
/// coordinates such as XFD1048576 must not allocate a rectangular grid.
struct SheetAxis {
    private(set) var positions: [Int: Double]
    /// Last row or column that the cells starting in each one reach.
    let spans: [Int: Int]
    private let sizes: [Int: Double]
    private let hidden: Set<Int>
    private let standard: Double
    private var scale = 1.0

    init(spans: [Int: Int], ends: Set<Int>, sizes: [Int: Double], hidden: Set<Int>, standard: Double) {
        self.spans = spans
        self.sizes = sizes
        self.hidden = hidden
        self.standard = standard
        var boundaries = Set(spans.keys)
        for end in ends { boundaries.insert(end + 1) }
        boundaries.formUnion(sizes.keys)
        boundaries.formUnion(hidden)
        var positions: [Int: Double] = [:]
        positions.reserveCapacity(boundaries.count)
        var cursor = 0.0
        var next = 1
        for index in boundaries.sorted() where index >= 1 && index <= CellAddress.maxRow + 1 {
            cursor += Double(index - next) * standard
            positions[index] = cursor
            if !hidden.contains(index) { cursor += sizes[index] ?? standard }
            next = index + 1
        }
        self.positions = positions
    }

    /// The axis with places for these rows or columns too.
    func adding(_ indexes: Set<Int>) -> SheetAxis {
        SheetAxis(
            spans: spans.merging(indexes.lazy.map { ($0, $0) }) { own, _ in own }, ends: indexes.union(positions.keys.lazy.map { $0 - 1 }),
            sizes: sizes, hidden: hidden, standard: standard
        )
    }

    func scaled(by factor: Double) -> SheetAxis {
        guard factor != 1 else { return self }
        var copy = self
        copy.positions = positions.mapValues { $0 * factor }
        copy.scale = scale * factor
        return copy
    }

    func length(from start: Int, to end: Int) -> Double {
        (positions[end + 1] ?? 0) - (positions[start] ?? 0)
    }

    func size(of index: Int) -> Double { hidden.contains(index) ? 0 : (sizes[index] ?? standard) * scale }

    /// What one page shows of the axis.
    struct Page {
        /// First and last row or column.
        let first: Int
        var last: Int
        let origin: Double
        /// Where the first one starts: behind the titles, where this page repeats them.
        let start: Double
        var repeatsTitles: Bool { start > 0 }
        /// Used length, with the titles.
        var length = 0.0
    }

    struct Bands {
        var pages: [Page] = []
        var places: [Int: (page: Int, offset: Double)] = [:]
        var titles: ClosedRange<Int>?
        /// Pages that repeat the titles.
        var repeating: [Int] { titles == nil ? [] : pages.indices.filter { pages[$0].repeatsTitles } }
    }

    /// Distributes the axis over pages of `limit`. Pages behind the `titles` repeat them.
    func bands(
        limit: Double,
        breaks: Set<Int> = [],
        titles: ClosedRange<Int>? = nil,
        firstIndex: Int? = nil
    ) -> Bands {
        var result = Bands()
        result.places.reserveCapacity(spans.count)
        var titleLength = titles.map { length(from: $0.lowerBound, to: $0.upperBound) } ?? 0
        // Titles that leave no room for anything else are not repeated, nor are endless hidden ones.
        if titleLength > limit * 0.75 || (titles?.count ?? 0) > 1_000 { titleLength = 0 }
        if titleLength > 0 { result.titles = titles }

        var pendingBreaks = breaks.sorted()[...]
        for index in spans.keys.sorted() {
            guard let start = positions[index], let last = spans[index] else { continue }
            let needed = length(from: index, to: last)
            var isBroken = result.pages.isEmpty
            while let next = pendingBreaks.first, next < index {
                isBroken = true
                pendingBreaks = pendingBreaks.dropFirst()
            }
            if let page = result.pages.last, start > page.origin, start + needed > page.origin + limit - page.start {
                isBroken = true
            }
            if isBroken {
                let repeats = titleLength > 0 && index > (titles?.upperBound ?? .max)
                // A print area starts at its own corner, everything else at that of the sheet.
                let origin = result.pages.isEmpty ? min(start, firstIndex.flatMap { positions[$0] } ?? 0) : start
                // Content far from the corner of the sheet moves to the start of its first page.
                let isFar = start + needed > origin + limit && start > origin
                result.pages.append(Page(
                    first: isFar || !result.pages.isEmpty ? index : firstIndex ?? 1, last: last,
                    origin: isFar ? start : origin, start: repeats ? titleLength : 0
                ))
            }
            let current = result.pages.count - 1
            let offset = start - result.pages[current].origin + result.pages[current].start
            result.places[index] = (current, offset)
            result.pages[current].last = max(result.pages[current].last, last)
            result.pages[current].length = max(result.pages[current].length, offset + needed)
        }
        return result
    }

    /// The visible rows or columns of a page in order, for headings and grid lines. Of those that start within a point,
    /// which nobody could tell apart, only the first.
    func lines(on page: Page, titles: ClosedRange<Int>?) -> [(index: Int, offset: Double, length: Double)] {
        var result: [(index: Int, offset: Double, length: Double)] = []
        func append(_ range: ClosedRange<Int>, from start: Double) {
            var offset = start
            for index in range {
                let size = size(of: index)
                guard size > 0 else { continue }
                if result.last.map({ offset - $0.offset >= 1 }) ?? true { result.append((index, offset, size)) }
                offset += size
            }
        }
        if page.repeatsTitles, let titles { append(titles, from: 0) }
        append(page.first...max(page.first, page.last), from: page.start)
        return result
    }
}

extension CellRange {
    /// Rows or columns, for print titles.
    var isWholeRows: Bool { start.column == 1 && end.column == CellAddress.maxColumn }
    var isWholeColumns: Bool { start.row == 1 && end.row == CellAddress.maxRow }
}
