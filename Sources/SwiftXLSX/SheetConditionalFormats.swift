import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// What the conditional formats of a sheet do to one cell. `nil` leaves a part as the cell has it.
struct ConditionalLook {
    var fill: OfficeFillStyle?
    var fontColor: OfficeColor?
    var isBold: Bool?
    var isItalic: Bool?
    var isUnderlined: Bool?
    var isStrikethrough: Bool?
    var numberFormat: String?
    // An edge with the style `none` removes the line of the cell.
    var top: CellBorderEdge?
    var bottom: CellBorderEdge?
    var left: CellBorderEdge?
    var right: CellBorderEdge?
    var bar: DataBar?
    var icon: ConditionalIcon?
    var hidesValue = false
    fileprivate var isStopped = false

    /// Has a fill or a border.
    var isVisibleWhenEmpty: Bool {
        fill.map { $0 != .none } ?? false || [top, bottom, left, right].contains { $0.map { $0.style != .none } ?? false }
    }

    fileprivate init() {}

    /// The look that a rule gives. Its format also says what it turns off, which `CellStyle` cannot.
    fileprivate init(_ style: CellStyle, format: DifferentialFormat?, palette: [String]) {
        // A color that saving refuses leaves the look as it was read.
        let element = format.flatMap { (try? $0.element(for: style)) ?? (try? $0.element(for: $0.baseline)) }
        func isOn(_ name: String, _ value: Bool) -> Bool? {
            value || element?.firstChild(localName: "font")?.firstChild(localName: name) != nil ? value : nil
        }
        (isBold, isItalic) = (isOn("b", style.isBold), isOn("i", style.isItalic))
        (isUnderlined, isStrikethrough) = (isOn("u", style.isUnderlined), isOn("strike", style.isStrikethrough))
        (fontColor, numberFormat) = (style.fontColor, style.numberFormat)
        fill = style.backgroundColor.map(OfficeFillStyle.solid)
        if let special = element?.firstChild(localName: "fill")?.elementChildren.first {
            fill = CellStyle.conditionalFill(special, palette: palette) ?? fill
        }
        func edge(_ name: String, _ own: CellBorderEdge?) -> CellBorderEdge? {
            own ?? element?.firstChild(localName: "border")?.firstChild(localName: name).map { _ in CellBorderEdge(style: .none) }
        }
        (top, bottom) = (edge("top", style.borders?.top), edge("bottom", style.borders?.bottom))
        (left, right) = (edge("left", style.borders?.left), edge("right", style.borders?.right))
    }

    /// Adds what no rule with a higher priority has decided.
    fileprivate mutating func add(_ other: ConditionalLook) {
        fill = fill ?? other.fill
        fontColor = fontColor ?? other.fontColor
        isBold = isBold ?? other.isBold
        isItalic = isItalic ?? other.isItalic
        isUnderlined = isUnderlined ?? other.isUnderlined
        isStrikethrough = isStrikethrough ?? other.isStrikethrough
        numberFormat = numberFormat ?? other.numberFormat
        (top, bottom) = (top ?? other.top, bottom ?? other.bottom)
        (left, right) = (left ?? other.left, right ?? other.right)
    }

    /// The cell with this look, apart from the fill, the bar and the icon.
    func applied(to cell: Cell) -> Cell {
        var cell = cell
        var style = cell.style
        if let fontColor { style.fontColor = fontColor }
        if let isBold { style.isBold = isBold }
        if let isItalic { style.isItalic = isItalic }
        if let isUnderlined { style.isUnderlined = isUnderlined }
        if let isStrikethrough { style.isStrikethrough = isStrikethrough }
        if let numberFormat { style.numberFormat = numberFormat }
        if top != nil || bottom != nil || left != nil || right != nil {
            var borders = style.borders ?? CellBorders()
            (borders.top, borders.bottom) = (top ?? borders.top, bottom ?? borders.bottom)
            (borders.left, borders.right) = (left ?? borders.left, right ?? borders.right)
            style.borders = borders
        }
        cell.style = style
        if hidesValue {
            // Without a value, a cell would show its formula.
            (cell.value, cell.formula, cell.richTextSI) = (.blank, nil, nil)
        }
        return cell
    }
}

/// Finds the looks that the conditional formats of a workbook give to its cells. The rules of all sheets share a budget.
final class ConditionalFormatEvaluator {
    struct Limits {
        /// How many cells all rules may be tested on.
        var tests = 50_000_000
        /// The work for the formulas of all rules, see `MissingInput.spend`.
        var work = 500_000_000
        /// Cells of a sheet that the file does not store, but a rule paints.
        var emptyCells = 200_000
    }

    private let book: Workbook
    private let palette: [String]
    private let limits: Limits
    private lazy var engine = book.engineForSavedResults(now: SheetPrintClock.now, workLimit: limits.work)
    private var tests = 0
    /// The current rule has a formula that could not be calculated within the limit.
    private var lacksWork = false
    /// Sheets with rules that had no effect, or not on all cells, because of a limit.
    private(set) var incompleteSheets: Set<Int> = []

    init(_ book: Workbook, palette: [String], limits: Limits = Limits()) {
        (self.book, self.palette, self.limits) = (book, palette, limits)
    }

    /// `printed` can reach beyond the cells with content. Empty cells there are painted as well.
    func looks(ofSheetAt index: Int, printed: [CellRange] = []) -> [CellAddress: ConditionalLook] {
        guard !book.sheets[index].conditionalFormats.isEmpty else { return [:] }
        let before = (tests: tests, work: engine.missingInput.remainingWork, incompleteSheets: incompleteSheets)
        let result = calculated(index, printed: printed)
        #if !os(WASI)
        guard engine.ranOutOfStack else { return result }
        func restartEngine(work: Int?, stackLimit: UInt) {
            engine = book.engineForSavedResults(now: SheetPrintClock.now, workLimit: work)
            engine.stackLimit = stackLimit
        }
        // The second attempt counts instead of the first one.
        (tests, incompleteSheets) = (before.tests, before.incompleteSheets)
        restartEngine(work: before.work, stackLimit: FormulaEvaluationEngine.largeStackLimit)
        defer { restartEngine(work: engine.missingInput.remainingWork, stackLimit: FormulaEvaluationEngine.defaultStackLimit) }
        nonisolated(unsafe) let evaluator = self
        return FormulaEvaluationEngine.onLargeStack { evaluator.calculated(index, printed: printed) }
        #else
        return result
        #endif
    }

    private func calculated(_ index: Int, printed: [CellRange]) -> [CellAddress: ConditionalLook] {
        let sheet = book.sheets[index]
        let cells = ConditionalCells(sheet, printed: printed)
        var looks: [CellAddress: ConditionalLook] = [:]
        var emptyCells = limits.emptyCells
        let rules = sheet.conditionalFormats.enumerated().sorted { ($0.element.priority, $0.offset) < ($1.element.priority, $1.offset) }
        for (_, rule) in rules {
            guard let origin = rule.origin else { continue }
            guard let addresses = cells.addresses(in: rule.ranges, visited: &tests, limit: limits.tests) else {
                incompleteSheets.insert(index)
                continue
            }
            guard !addresses.isEmpty else { continue }
            lacksWork = false
            defer { if lacksWork { incompleteSheets.insert(index) } }

            func apply(to address: CellAddress, _ change: (inout ConditionalLook) -> Void) {
                if looks[address] == nil, sheet.cells[address] == nil {
                    guard emptyCells > 0 else {
                        incompleteSheets.insert(index)
                        return
                    }
                    emptyCells -= 1
                }
                var look = looks[address] ?? ConditionalLook()
                guard !look.isStopped else { return }
                change(&look)
                looks[address] = look
            }
            switch rule.type {
            case .colorScale, .dataBar, .iconSet:
                let numbers = numbers(of: sheet, at: addresses)
                let scale = Scale(numbers.map(\.1).sorted(), sheet: index, origin: origin)
                guard !numbers.isEmpty, let format = graphicFormat(of: rule, on: scale), !lacksWork else { continue }
                // The formula hides cells, but their numbers still count for the others.
                var active: Set<CellAddress>?
                if let formula = rule.details?.activeFormula {
                    active = Set(holding(ConditionalFormatRule.clean(formula), origin: origin, among: numbers.map(\.0), sheet: index))
                }
                guard !lacksWork else { continue }
                for (address, number) in numbers where active?.contains(address) ?? true {
                    apply(to: address) {
                        format(number, &$0)
                        if rule.stopsIfTrue { $0.isStopped = true }
                    }
                }
            default:
                let style = rule.style.map { ConditionalLook($0, format: rule.format, palette: palette) }
                let stops = rule.stopsIfTrue
                guard style != nil || stops else { continue }
                for address in matches(of: rule, origin: origin, among: addresses, sheet: index) {
                    apply(to: address) {
                        if let style { $0.add(style) }
                        if stops { $0.isStopped = true }
                    }
                }
            }
        }
        return looks
    }

    private func numbers(of sheet: Worksheet, at addresses: [CellAddress]) -> [(CellAddress, Double)] {
        addresses.compactMap { address in
            SheetLayout.numericValue(of: sheet.cells[address], epoch1904: book.uses1904DateSystem).map { (address, $0) }
        }
    }

    // MARK: - Rules That Are True or False

    private func matches(
        of rule: ConditionalFormatRule, origin: CellAddress, among addresses: [CellAddress], sheet index: Int
    ) -> [CellAddress] {
        let sheet = book.sheets[index]
        switch rule.type {
        case .duplicateValues, .uniqueValues:
            // Blank cells are neither.
            let keys = addresses.compactMap { address in
                sheet.cells[address].flatMap { key(of: $0.value) }.map { (address, $0) }
            }
            var counts: [LookupKey: Int] = [:]
            for (_, key) in keys { counts[key, default: 0] += 1 }
            return keys.filter { (counts[$0.1] == 1) == (rule.type == .uniqueValues) }.map(\.0)
        case .top10:
            let numbers = numbers(of: sheet, at: addresses)
            guard !numbers.isEmpty else { return [] }
            let rank = max(0, rule.rank ?? 10)
            // Any other share of the cells means at least one.
            guard rank > 0 || !rule.isPercent else { return [] }
            let count = rule.isPercent ? Int(Double(numbers.count) * Double(min(100, rank)) / 100) : rank
            let sorted = numbers.map(\.1).sorted()
            let place = min(numbers.count, max(1, count))
            let limit = rule.isBottom ? sorted[place - 1] : sorted[sorted.count - place]
            return numbers.filter { rule.isBottom ? $0.1 <= limit : $0.1 >= limit }.map(\.0)
        case .aboveAverage:
            return Self.deviating(numbers(of: sheet, at: addresses), rule: rule)
        default:
            return rule.condition.map { holding($0, origin: origin, among: addresses, sheet: index) } ?? []
        }
    }

    /// `COUNTIF`, which Excel compares with here, does not tell a number from the same number as text.
    private func key(of value: CellValue) -> LookupKey? {
        switch value {
        case .error(let error): return .text(error.rawValue.lowercased())
        case .text(let text):
            if text.isEmpty { return nil }
            if let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite {
                return LookupKey(scalar: .number(number), uses1904: book.uses1904DateSystem)
            }
            return .text(text.lowercased())
        default: return LookupKey(scalar: ScalarValue(value), uses1904: book.uses1904DateSystem)
        }
    }

    private static func deviating(_ numbers: [(CellAddress, Double)], rule: ConditionalFormatRule) -> [CellAddress] {
        guard !numbers.isEmpty else { return [] }
        let count = Double(numbers.count)
        let average = numbers.reduce(0) { $0 + $1.1 / count }
        let deviations = Double(rule.details?.attributes["stdDev"].flatMap(Int.init) ?? 0)
        let variance = deviations > 0 ? numbers.reduce(0) { $0 + ($1.1 - average) * ($1.1 - average) / count } : 0
        let distance = deviations * variance.squareRoot()
        let limit = rule.isBottom ? average - distance : average + distance
        let includesLimit = deviations == 0 && SpreadsheetXML.flag(rule.details?.attributes["equalAverage"])
        return numbers.filter { _, value in
            // The average of equal numbers can differ from them in the last bit.
            if abs(value - limit) <= 1e-14 * max(abs(value), abs(limit)) { return includesLimit }
            return rule.isBottom ? value < limit : value > limit
        }.map(\.0)
    }

    private func holding(
        _ condition: String, origin: CellAddress, among addresses: [CellAddress], sheet index: Int
    ) -> [CellAddress] {
        guard case .success(let parsed) = SharedFormulaASTCache.shared.parse(condition, using: engine.parser) else { return [] }
        var context = EvaluationContext(sheetIndex: index, currentAddress: origin)
        (context.origin, context.functions) = (origin, parsed.functions)
        let expression = engine.withConstantsCalculated(parsed.ast, context: context)
        var result: [CellAddress] = []
        for address in addresses {
            context = EvaluationContext(sheetIndex: index, currentAddress: address)
            (context.origin, context.functions) = (origin, parsed.functions)
            let value = engine.evaluateAST(expression, context: context)
            switch engine.singleScalar(from: value, context: context) {
            case .boolean(true): result.append(address)
            case .number(let number) where number != 0: result.append(address)
            case .date: result.append(address)
            default: break
            }
            guard !engine.missingInput.isWorkUsedUp else {
                lacksWork = true
                return []
            }
        }
        return result
    }

    // MARK: - Color Scales, Data Bars and Icons

    /// The numbers that a rule places its cells among, in order.
    private struct Scale {
        let numbers: [Double]
        let sheet: Int
        let origin: CellAddress

        init(_ numbers: [Double], sheet: Int, origin: CellAddress) { (self.numbers, self.sheet, self.origin) = (numbers, sheet, origin) }
    }

    /// The value where a color, an end of a bar or an icon stands. `nil` if it is not a number.
    private func value(of stop: ColorScaleStop, on scale: Scale) -> Double? {
        guard let lowest = scale.numbers.first, let highest = scale.numbers.last else { return nil }
        let result: Double?
        switch stop.kind {
        case .min: result = lowest
        case .max: result = highest
        case .autoMin: result = min(0, lowest)
        case .autoMax: result = max(0, highest)
        case .num, .formula: result = number(stop.value, on: scale)
        case .percent: result = number(stop.value, on: scale).map { lowest + (highest - lowest) * $0 / 100 }
        case .percentile:
            result = number(stop.value, on: scale).map {
                let place = min(100, max(0, $0)) / 100 * Double(scale.numbers.count - 1), below = scale.numbers[Int(place)]
                let above = scale.numbers[min(scale.numbers.count - 1, Int(place) + 1)]
                return below + (above - below) * (place - place.rounded(.down))
            }
        }
        return result.flatMap { $0.isFinite ? $0 : nil }
    }

    /// The number of a threshold, which can be a formula whatever its kind.
    private func number(_ text: String?, on scale: Scale) -> Double? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if let number = Double(text) { return number.isFinite ? number : nil }
        let formula = ExcelNameNormalizer.stripXMLQualification(text)
        var context = EvaluationContext(sheetIndex: scale.sheet, currentAddress: scale.origin)
        context.origin = scale.origin
        let value = engine.evaluateFormulaString(formula, context: context)
        if engine.missingInput.isWorkUsedUp { lacksWork = true }
        return SheetLayout.numericValue(
            of: Cell(engine.singleScalar(from: value, context: context).toCellValue(treatBlankAsZero: true)),
            epoch1904: book.uses1904DateSystem
        )
    }

    /// What the rule does to a cell with a number.
    private func graphicFormat(of rule: ConditionalFormatRule, on scale: Scale) -> ((Double, inout ConditionalLook) -> Void)? {
        switch rule.type {
        case .colorScale:
            guard rule.colorScaleColors.count >= 2 else { return nil }
            // Without a value, for example because a formula has an error, a color stands where it usually does.
            let standard = ColorScaleStop.standard(count: min(3, rule.colorScaleColors.count))
            let stops = zip(rule.usedColorScaleStops, standard).map { value(of: $0, on: scale) ?? value(of: $1, on: scale) ?? 0 }
            let colors = rule.colorScaleColors.map(Self.channels)
            return { number, look in
                if look.fill == nil { look.fill = .solid(Self.color(of: number, stops: stops, colors: colors)) }
            }
        case .dataBar:
            let style = DataBarStyle(rule.details, palette: palette)
            let start = value(of: style.start, on: scale) ?? scale.numbers[0]
            let end = value(of: style.end, on: scale) ?? scale.numbers[scale.numbers.count - 1]
            return { number, look in
                guard look.bar == nil else { return }
                look.bar = DataBar(of: number, from: min(start, end), to: max(start, end), style: style)
                if !style.showsValue { look.hidesValue = true }
            }
        case .iconSet:
            let set = IconSetFormat(rule.details)
            let limits = set.thresholds.map { ($0.isIncluded, value(of: $0.stop, on: scale)) }
            return { number, look in
                guard look.icon == nil else { return }
                let place = limits.lastIndex { isIncluded, limit in limit.map { isIncluded ? number >= $0 : number > $0 } ?? false }
                look.icon = set.icon(at: place ?? 0)
                if !set.showsValue { look.hidesValue = true }
            }
        default: return nil
        }
    }

    private static func channels(_ color: OfficeColor) -> [Double] {
        guard let hex = color.hexString, let number = UInt32(hex, radix: 16) else { return [255, 255, 255] }
        return [16, 8, 0].map { Double((number >> $0) & 0xFF) }
    }

    private static func color(of value: Double, stops: [Double], colors: [[Double]]) -> OfficeColor {
        func mixed(_ first: [Double], _ second: [Double], _ position: Double) -> OfficeColor {
            let parts = zip(first, second).map { UInt8(($0 + ($1 - $0) * position).rounded()) }
            return .rgb(parts[0], parts[1], parts[2])
        }
        guard value > stops[0] else { return mixed(colors[0], colors[0], 0) }
        guard let next = stops.firstIndex(where: { value <= $0 }), next > 0 else {
            return mixed(colors[stops.count - 1], colors[stops.count - 1], 0)
        }
        // The distance can be too large for a Double, which leaves nothing to compare.
        let share = (value - stops[next - 1]) / (stops[next] - stops[next - 1])
        return mixed(colors[next - 1], colors[next], share.isFinite ? min(1, max(0, share)) : 0)
    }
}

/// Finds the cells of ranges without going through the sheet for each of them.
private struct ConditionalCells {
    /// A range up to this size is also painted where the file stores no cells.
    private static let maxArea = 100_000

    private let cells: [CellAddress: Cell]
    private let sorted: [CellAddress]
    /// From A1 to the last cell that is printed for its own content.
    private let content: CellRange

    init(_ sheet: Worksheet, printed: [CellRange]) {
        cells = sheet.cells
        sorted = sheet.cells.keys.sorted()
        var (row, column) = (1, 1)
        for (address, cell) in sheet.cells where cell.value != .blank || cell.formula != nil || cell.style.isVisibleWhenEmpty {
            (row, column) = (max(row, address.row), max(column, address.column))
        }
        for range in printed + sheet.tables.map(\.range) {
            guard range.end.row < CellAddress.maxRow, range.end.column < CellAddress.maxColumn else { continue }
            (row, column) = (max(row, range.end.row), max(column, range.end.column))
        }
        content = CellRange(
            uncheckedStart: CellAddress(uncheckedRow: 1, column: 1), end: CellAddress(uncheckedRow: row, column: column)
        )
    }

    /// Each cell once, also where ranges overlap. `nil` as soon as `visited` would exceed `limit`.
    func addresses(in ranges: [CellRange], visited: inout Int, limit: Int) -> [CellAddress]? {
        var result: [CellAddress] = []
        var seen: Set<CellAddress> = []
        func add(_ address: CellAddress) {
            if ranges.count == 1 || seen.insert(address).inserted { result.append(address) }
        }
        for range in ranges {
            visited += 1
            guard visited <= limit else { return nil }
            guard let area = range.intersection(with: content) else { continue }
            let size = area.rowCount * area.columnCount
            if size <= max(Self.maxArea, sorted.count) {
                guard size <= limit - visited else { return nil }
                visited += size
                for row in area.start.row...area.end.row {
                    for column in area.start.column...area.end.column {
                        let address = CellAddress(uncheckedRow: row, column: column)
                        if size <= Self.maxArea || cells[address] != nil { add(address) }
                    }
                }
            } else {
                let first = firstIndex(atOrAfter: area.start)
                for address in sorted[first...] {
                    guard address.row <= area.end.row else { break }
                    visited += 1
                    guard visited <= limit else { return nil }
                    if area.contains(address) { add(address) }
                }
            }
        }
        return result
    }

    private func firstIndex(atOrAfter address: CellAddress) -> Int {
        var (low, high) = (0, sorted.count)
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < address { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

// MARK: - Constant Parts of Formulas

extension FormulaEvaluationEngine {
    /// Functions whose result can differ although their arguments are the same.
    private static let changingFunctions: Set<String> = [
        "CELL", "COLUMN", "INDIRECT", "INFO", "LAMBDA", "LET", "OFFSET", "RAND", "RANDARRAY", "RANDBETWEEN", "ROW", "SHEET"
    ]

    /// Calculates functions that give the same for all cells, such as `MAX($A$1:$A$100000)`, so that a rule for as many
    /// cells does not go through them each time.
    mutating func withConstantsCalculated(_ ast: FormulaAST, context: EvaluationContext) -> FormulaAST {
        switch ast {
        case .unary(let op, let operand): return .unary(op, withConstantsCalculated(operand, context: context))
        case .percent(let operand): return .percent(withConstantsCalculated(operand, context: context))
        case .binary(let op, let left, let right) where !op.joinsReferences:
            return .binary(op, withConstantsCalculated(left, context: context), withConstantsCalculated(right, context: context))
        case .chain(let first, let links) where !links.contains(where: { $0.op.joinsReferences }):
            return .chain(withConstantsCalculated(first, context: context), links.map {
                FormulaChainLink(op: $0.op, rhs: withConstantsCalculated($0.rhs, context: context))
            })
        case .functionCall(let name, let arguments):
            // Their names can stand for something else inside.
            guard !["LET", "LAMBDA"].contains(ExcelNameNormalizer.normalizeFunctionName(name)) else { return ast }
            if isConstant(ast, sheet: context.sheetIndex, openNames: []),
               case .scalar(let value) = evaluateAST(ast, context: context) {
                switch value {
                case .number(let number): return .number(number)
                case .date(let date): return .number(ExcelDateConverter.dateToSerial(date, uses1904: workbook.uses1904DateSystem))
                case .text(let text): return .string(text)
                case .boolean(let flag): return .boolean(flag)
                case .error(let error): return .error(error)
                case .blank: return ast
                }
            }
            return .functionCall(name: name, arguments: arguments.map { withConstantsCalculated($0, context: context) })
        default: return ast
        }
    }

    private func isConstant(_ ast: FormulaAST, sheet: Int, openNames: Set<String>) -> Bool {
        func isConstant(_ part: FormulaAST) -> Bool { self.isConstant(part, sheet: sheet, openNames: openNames) }
        switch ast {
        case .omitted, .number, .string, .boolean, .error: return true
        case .cell(_, _, let isColumnAbsolute, let isRowAbsolute): return isColumnAbsolute && isRowAbsolute
        case .columnRange(_, _, let start, _, let end), .rowRange(_, _, let start, _, let end): return start && end
        case .structuredReference(let reference): return reference.tableName != nil && !reference.items.contains(.thisRow)
        case .arrayLiteral(let rows): return rows.allSatisfy { $0.allSatisfy(isConstant) }
        case .unary(_, let operand), .percent(let operand), .spillRange(let operand): return isConstant(operand)
        case .binary(_, let left, let right): return isConstant(left) && isConstant(right)
        case .chain(let first, let links): return isConstant(first) && links.allSatisfy { isConstant($0.rhs) }
        case .implicitIntersection, .invocation: return false
        case .named(let qualifier, let name):
            guard let home = resolveSheetQualifier(qualifier, defaultSheet: sheet)?.0 else { return false }
            let key = ExcelNameNormalizer.normalizeIdentifier(name).lowercased()
            guard let expression = lookupDefinedNameFormula(key, scopedSheetIndex: home) else { return tablesByLowerName[key] != nil }
            guard !openNames.contains(key), case .success(let parsed) = parseCached(expression) else { return false }
            return self.isConstant(parsed, sheet: home, openNames: openNames.union([key]))
        case .functionCall(let name, let arguments):
            let function = ExcelNameNormalizer.normalizeFunctionName(name)
            guard !Self.changingFunctions.contains(function),
                  lookupDefinedNameFormula(function, scopedSheetIndex: sheet) == nil else { return false }
            return arguments.allSatisfy(isConstant)
        }
    }
}
