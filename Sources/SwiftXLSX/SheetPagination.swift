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

    init(_ sheet: Worksheet) {
        let setup = sheet.pageSetup
        let custom = sheet.printLayout.customPaper.flatMap { setup != nil && $0.code == setup?.paperSize ? $0.size : nil }
        let portrait = custom ?? setup?.paperSize.flatMap { PaperSizes.size(ofCode: $0) } ?? .a4Portrait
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

/// All print areas share the dimensions and cumulative offsets. Only spans and scale vary by area.
struct SheetAxis {
    var spans: [Int: Int] = [:]
    private let sizes: [Int: Double]
    private let hidden: Set<Int>
    private let standard: Double
    private let offsets: [(index: Int, end: Double)]
    private var scale = 1.0

    init(sizes: [Int: Double], hidden: Set<Int>, standard: Double) {
        self.sizes = sizes
        self.hidden = hidden
        self.standard = standard
        var offsets: [(Int, Double)] = []
        var cursor = 0.0
        var next = 1
        for index in Set(sizes.keys).union(hidden).sorted() where (1...CellAddress.maxRow).contains(index) {
            cursor += Double(index - next) * standard
            if !hidden.contains(index) { cursor += sizes[index] ?? standard }
            offsets.append((index, cursor))
            next = index + 1
        }
        self.offsets = offsets
    }

    /// The last nonstandard size before this index determines where the regular spacing resumes.
    func position(_ index: Int) -> Double {
        var low = 0, high = offsets.count
        while low < high {
            let mid = (low + high) / 2
            if offsets[mid].index < index { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return Double(index - 1) * standard * scale }
        let previous = offsets[low - 1]
        return (previous.end + Double(index - previous.index - 1) * standard) * scale
    }

    func scaled(by factor: Double) -> SheetAxis {
        var copy = self
        copy.scale *= factor
        return copy
    }

    func length(from start: Int, to end: Int) -> Double { position(end + 1) - position(start) }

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
            guard let last = spans[index] else { continue }
            let start = position(index)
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
                let origin = result.pages.isEmpty ? min(start, firstIndex.map(position) ?? 0) : start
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

/// The paper codes of ECMA-376-1 §18.3.1.63, and behind 68 those that Windows and Excel have added.
enum PaperSizes {
    static func size(ofCode code: Int) -> OfficeSize? {
        if let (width, height) = inches[code] { return .pt(width: width * 72, height: height * 72) }
        if let (width, height) = millimeters[code] { return .pt(width: width * 72 / 25.4, height: height * 72 / 25.4) }
        return nil
    }

    private static let inches: [Int: (Double, Double)] = [
        1: (8.5, 11), 2: (8.5, 11), 3: (11, 17), 4: (17, 11), 5: (8.5, 14), 6: (5.5, 8.5), 7: (7.25, 10.5), 14: (8.5, 13),
        16: (10, 14), 17: (11, 17), 18: (8.5, 11),
        // Envelopes
        19: (3.875, 8.875), 20: (4.125, 9.5), 21: (4.5, 10.375), 22: (4.75, 11), 23: (5, 11.5), 37: (3.875, 7.5), 38: (3.625, 6.5),
        // C, D and E
        24: (17, 22), 25: (22, 34), 26: (34, 44),
        // Fanfold and others
        39: (14.875, 11), 40: (8.5, 12), 41: (8.5, 13), 44: (9, 11), 45: (10, 11), 46: (15, 11),
        50: (9.275, 12), 51: (9.275, 15), 52: (11.69, 18), 54: (8.275, 11), 56: (9.275, 12), 59: (8.5, 12.69),
        75: (11, 8.5), 90: (12, 11)
    ]

    private static let millimeters: [Int: (Double, Double)] = [
        // Excel takes 12 and 13 for the Japanese B series.
        8: (297, 420), 9: (210, 297), 10: (210, 297), 11: (148, 210), 12: (257, 364), 13: (182, 257), 15: (215, 275),
        // Envelopes
        27: (110, 220), 28: (162, 229), 29: (324, 458), 30: (229, 324), 31: (114, 162), 32: (114, 229), 33: (250, 353),
        34: (176, 250), 35: (176, 125), 36: (110, 230), 47: (220, 220),
        42: (250, 353), 43: (100, 148), 53: (236, 322), 55: (210, 297), 57: (227, 356), 58: (305, 487), 60: (210, 330),
        61: (148, 210), 62: (182, 257), 63: (322, 445), 64: (174, 235), 65: (201, 276), 66: (420, 594), 67: (297, 420),
        68: (322, 445), 69: (200, 148), 70: (105, 148), 76: (420, 297), 77: (297, 210), 78: (210, 148), 79: (364, 257),
        80: (257, 182), 81: (148, 100), 82: (148, 200), 83: (148, 105), 88: (128, 182), 89: (182, 128),
        // Japanese envelopes
        71: (240, 332), 72: (216, 277), 73: (120, 235), 74: (90, 205), 84: (332, 240), 85: (277, 216), 86: (235, 120),
        87: (205, 90), 91: (105, 235), 92: (235, 105),
        // Chinese sizes and envelopes
        93: (146, 215), 94: (97, 151), 95: (97, 151), 96: (102, 165), 97: (102, 176), 98: (125, 176), 99: (110, 208),
        100: (110, 220), 101: (120, 230), 102: (160, 230), 103: (120, 309), 104: (229, 324), 105: (324, 458),
        106: (215, 146), 107: (151, 97), 108: (151, 97), 109: (165, 102), 110: (176, 102), 111: (176, 125), 112: (208, 110),
        113: (220, 110), 114: (230, 120), 115: (230, 160), 116: (309, 120), 117: (324, 229), 118: (458, 324)
    ]
}
