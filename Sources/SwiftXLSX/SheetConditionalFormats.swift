import Foundation
import SwiftOfficeCore

extension SheetLayout {
    /// The cell with the format of the conditional formats over its own.
    static func styled(_ cell: Cell, override: CellStyle?) -> Cell {
        guard let override else { return cell }
        var cell = cell
        cell.style = mergeConditionalStyle(base: cell.style, override: override)
        return cell
    }

    private static func mergeConditionalStyle(base: CellStyle, override: CellStyle) -> CellStyle {
        var merged = base
        if let bg = override.backgroundColor { merged.backgroundColor = bg }
        if let fg = override.fontColor { merged.fontColor = fg }
        if override.isBold { merged.isBold = true }
        if override.isItalic { merged.isItalic = true }
        if override.isUnderlined { merged.isUnderlined = true }
        if override.isStrikethrough { merged.isStrikethrough = true }
        if let numFmt = override.numberFormat { merged.numberFormat = numFmt }
        if let borders = override.borders, !borders.isEmpty { merged.borders = borders }
        return merged
    }

    func evaluateConditionalStyleOverrides() -> [CellAddress: CellStyle] {
        guard !sheet.conditionalFormats.isEmpty else { return [:] }
        var overrides: [CellAddress: CellStyle] = [:]
        // Apply lowest priority first (higher priority number -> lower precedence) so priority 1 wins
        let sortedRules = sheet.conditionalFormats.sorted { $0.priority > $1.priority }
        for rule in sortedRules {
            var targetAddrs: [CellAddress] = []
            for addr in sheet.cells.keys where rule.ranges.contains(where: { $0.contains(addr) }) {
                targetAddrs.append(addr)
            }
            guard !targetAddrs.isEmpty else { continue }

            if rule.type == .colorScale, rule.colorScaleColors.count >= 2 {
                let nums: [(CellAddress, Double)] = targetAddrs.compactMap { addr in
                    guard let n = Self.numericValue(of: sheet.cells[addr], epoch1904: epoch1904) else { return nil }
                    return (addr, n)
                }
                guard !nums.isEmpty else { continue }
                let stops = colorScaleValues(of: rule, among: nums.map(\.1).sorted())
                for (addr, val) in nums {
                    var cur = overrides[addr] ?? CellStyle()
                    cur.backgroundColor = Self.color(of: val, stops: stops, colors: rule.colorScaleColors)
                    overrides[addr] = cur
                }
                continue
            }

            guard let ruleStyle = rule.style else { continue }
            let numericMap: [CellAddress: Double] = Dictionary(uniqueKeysWithValues: targetAddrs.compactMap { addr in
                Self.numericValue(of: sheet.cells[addr], epoch1904: epoch1904).map { (addr, $0) }
            })
            let textMap: [CellAddress: String] = Dictionary(uniqueKeysWithValues: targetAddrs.map { addr in
                (addr, sheet.displayText(at: addr, uses1904DateSystem: epoch1904))
            })

            var valueCounts: [String: Int] = [:]
            if rule.type == .duplicateValues || rule.type == .uniqueValues {
                for (_, txt) in textMap where !txt.isEmpty {
                    valueCounts[txt.lowercased(), default: 0] += 1
                }
            }
            let avgValue: Double? = numericMap.isEmpty ? nil : (numericMap.values.reduce(0, +) / Double(numericMap.count))
            let sortedNums = rule.type == .top10 ? numericMap.values.sorted(by: rule.isBottom ? (<) : (>)) : []

            for addr in targetAddrs where evaluateRule(
                rule, at: addr, numericMap: numericMap, textMap: textMap,
                valueCounts: valueCounts, avgValue: avgValue, sortedNums: sortedNums
            ) {
                let existing = overrides[addr] ?? CellStyle()
                overrides[addr] = Self.mergeConditionalStyle(base: existing, override: ruleStyle)
            }
        }
        return overrides
    }

    private func evaluateRule(
        _ rule: ConditionalFormatRule,
        at addr: CellAddress,
        numericMap: [CellAddress: Double],
        textMap: [CellAddress: String],
        valueCounts: [String: Int],
        avgValue: Double?,
        sortedNums: [Double]
    ) -> Bool {
        let cell = sheet.cells[addr]
        let txt = textMap[addr] ?? ""
        switch rule.type {
        case .blanks:
            return cell == nil || cell?.value == .blank || txt.trimmingCharacters(in: .whitespaces).isEmpty
        case .notBlanks:
            return cell != nil && cell?.value != .blank && !txt.trimmingCharacters(in: .whitespaces).isEmpty
        case .containsErrors:
            if case .error? = cell?.value { return true }
            return false
        case .notContainsErrors:
            if case .error? = cell?.value { return false }
            return true
        case .containsText:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && txt.localizedCaseInsensitiveContains(needle)
        case .notContainsText:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && !txt.localizedCaseInsensitiveContains(needle)
        case .beginsWith:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && txt.lowercased().hasPrefix(needle.lowercased())
        case .endsWith:
            let needle = rule.text ?? Self.unquoteLiteral(rule.formulas.first)
            return !needle.isEmpty && txt.lowercased().hasSuffix(needle.lowercased())
        case .duplicateValues:
            return !txt.isEmpty && (valueCounts[txt.lowercased()] ?? 0) > 1
        case .uniqueValues:
            return !txt.isEmpty && (valueCounts[txt.lowercased()] ?? 0) == 1
        case .aboveAverage:
            guard let v = numericMap[addr], let avg = avgValue else { return false }
            return rule.isBottom ? (v < avg) : (v > avg)
        case .top10:
            guard let v = numericMap[addr], !sortedNums.isEmpty else { return false }
            let rawRank = max(1, rule.rank ?? 10)
            let take = rule.isPercent
                ? max(1, min(sortedNums.count, Int((Double(sortedNums.count) * Double(rawRank) / 100.0).rounded(.up))))
                : min(sortedNums.count, rawRank)
            let cutoff = sortedNums[take - 1]
            return rule.isBottom ? (v <= cutoff) : (v >= cutoff)
        case .cellIs:
            let op = rule.operator ?? .equal
            let f1 = rule.formulas.first
            let f2 = rule.formulas.count > 1 ? rule.formulas[1] : nil
            if let v = numericMap[addr], let n1 = resolveLiteralNumber(f1) {
                let n2 = resolveLiteralNumber(f2)
                return Self.compareNumbers(v, op: op, n1: n1, n2: n2)
            }
            let s1 = Self.unquoteLiteral(f1)
            if op == .equal { return txt.caseInsensitiveCompare(s1) == .orderedSame }
            if op == .notEqual { return txt.caseInsensitiveCompare(s1) != .orderedSame }
            return false
        case .expression, .colorScale:
            return false
        }
    }

    private func resolveLiteralNumber(_ expr: String?) -> Double? {
        guard var raw = expr?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("=") { raw.removeFirst() }
        if let d = Double(raw), d.isFinite { return d }
        let cleanRef = raw.replacingOccurrences(of: "$", with: "")
        if let addr = try? CellAddress(cleanRef) {
            return Self.numericValue(of: sheet.cells[addr], epoch1904: epoch1904)
        }
        return nil
    }

    private static func unquoteLiteral(_ expr: String?) -> String {
        guard var raw = expr?.trimmingCharacters(in: .whitespacesAndNewlines) else { return "" }
        if raw.hasPrefix("=") { raw.removeFirst() }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
            return String(raw.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
        }
        return raw
    }

    private static func compareNumbers(_ v: Double, op: DataValidation.Operator, n1: Double, n2: Double?) -> Bool {
        switch op {
        case .between:
            guard let n2 else { return false }
            return v >= min(n1, n2) && v <= max(n1, n2)
        case .notBetween:
            guard let n2 else { return false }
            return v < min(n1, n2) || v > max(n1, n2)
        case .equal: return abs(v - n1) <= 1e-12
        case .notEqual: return abs(v - n1) > 1e-12
        case .greaterThan: return v > n1
        case .greaterThanOrEqual: return v >= n1 - 1e-12
        case .lessThan: return v < n1
        case .lessThanOrEqual: return v <= n1 + 1e-12
        }
    }

    /// The value at which each color of a scale stands. `values` are those of all cells, in order.
    private func colorScaleValues(of rule: ConditionalFormatRule, among values: [Double]) -> [Double] {
        func value(of stop: ColorScaleStop) -> Double? {
            let number = resolveLiteralNumber(stop.value)
            switch stop.kind {
            case .min: return values.first
            case .max: return values.last
            case .num: return number
            case .percent: return number.map { values[0] + (values[values.count - 1] - values[0]) * $0 / 100 }
            case .percentile:
                return number.map {
                    let place = min(100, max(0, $0)) / 100 * Double(values.count - 1), below = values[Int(place)]
                    return below + (values[min(values.count - 1, Int(place) + 1)] - below) * (place - place.rounded(.down))
                }
            case .formula:
                guard number == nil, let formula = stop.value, let index = book.sheets.firstIndex(where: { $0.name == sheet.name }) else {
                    return number
                }
                let result = book.evaluate(formula, onSheetAt: index, at: rule.ranges.first?.normalized.start)
                return Self.numericValue(of: Cell(result), epoch1904: epoch1904)
            }
        }
        // Without a value, for example because a formula has an error, a color stands where it usually does.
        let standard = ColorScaleStop.standard(count: min(3, rule.colorScaleColors.count))
        return zip(rule.usedColorScaleStops, standard).map { (value(of: $0) ?? value(of: $1)).flatMap { $0.isFinite ? $0 : nil } ?? 0 }
    }

    private static func color(of value: Double, stops: [Double], colors: [OfficeColor]) -> OfficeColor {
        guard value > stops[0], let next = stops.firstIndex(where: { value <= $0 }), next > 0 else {
            return value > stops[0] ? colors[stops.count - 1] : colors[0]
        }
        func rgb(_ color: OfficeColor) -> [Double] {
            guard let hex = color.hexString, let number = UInt32(hex, radix: 16) else { return [255, 255, 255] }
            return [16, 8, 0].map { Double((number >> $0) & 0xFF) }
        }
        // The distance can be too large for a Double, which leaves nothing to compare.
        let share = (value - stops[next - 1]) / (stops[next] - stops[next - 1])
        let position = share.isFinite ? min(1, max(0, share)) : 0
        let mixed = zip(rgb(colors[next - 1]), rgb(colors[next])).map { UInt8(($0 + ($1 - $0) * position).rounded()) }
        return .rgb(mixed[0], mixed[1], mixed[2])
    }
}
