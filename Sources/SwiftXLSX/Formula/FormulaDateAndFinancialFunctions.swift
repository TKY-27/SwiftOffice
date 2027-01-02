import Foundation

// MARK: - Date and Time Functions and Core Corporate / TVM Financial Functions

extension FormulaEvaluationEngine {
    mutating func evaluateDateTimeFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let v = try evaluateDateConstructorOrField(name: name, arguments: arguments, context: context) { return v }
        if let v = try evaluateWeekOrCalendarSpan(name: name, arguments: arguments, context: context) { return v }
        return try evaluateWorkdayFunction(name: name, arguments: arguments, context: context)
    }

    private mutating func evaluateDateConstructorOrField(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "TODAY", "NOW":
            try requireArgs(arguments, 0)
            let s = ExcelDateConverter.dateToSerial(options.nowProvider(), uses1904: uses1904)
            return .scalar(.number(name == "TODAY" ? floor(s) : s))
        case "DATE":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                switch ExcelDateConverter.makeSerial(
                    year: try a.int(0), month: try a.int(1), day: try a.int(2), uses1904: uses1904
                ) {
                case .success(let s): return .number(s)
                case .failure(let e): throw e
                }
            }
        case "TIME":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let h = try a.int(0), m = try a.int(1), s = try a.int(2)
                guard h >= 0, m >= 0, s >= 0, h <= 32767, m <= 32767, s <= 32767 else { throw .num }
                return .number(Double((h * 3600 + m * 60 + s) % 86400) / 86400.0)
            }
        case "DATEVALUE", "TIMEVALUE":
            let isDate = (name == "DATEVALUE")
            let now = options.nowProvider
            return try liftUnaryString(arguments, context: context) { raw throws(ExcelError) in
                try Self.parseDateOrTimeValue(raw: raw, isDate: isDate, uses1904: uses1904, now: now)
            }
        case "YEAR", "MONTH", "DAY", "HOUR", "MINUTE", "SECOND":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                try Self.extractDateTimeComponent(name: name, serial: try a.date(0), uses1904: uses1904)
            }
        default:
            return nil
        }
    }

    private static func parseDateOrTimeValue(
        raw: String, isDate: Bool, uses1904: Bool, now: () -> Date
    ) throws(ExcelError) -> ScalarValue {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDate {
            if let d = ExcelDateConverter.parseDateString(trimmed, uses1904: uses1904) { return .number(floor(d)) }
            if let t = ExcelDateConverter.parseTimeString(trimmed) { return .number(floor(t)) }
            let year = Calendar(identifier: .gregorian).component(.year, from: now())
            guard let d = ExcelDateEngine.parseDateString(trimmed, uses1904: uses1904, defaultYear: year) else { throw .value }
            return .number(floor(d))
        }
        if let t = ExcelDateConverter.parseTimeString(trimmed) { return .number(t - floor(t)) }
        if let dt = ExcelDateConverter.parseDateString(trimmed, uses1904: uses1904) {
            return .number(dt - floor(dt))
        }
        throw .value
    }

    private static func extractDateTimeComponent(
        name: String, serial: Double, uses1904: Bool
    ) throws(ExcelError) -> ScalarValue {
        guard serial >= 0.0 else { throw .num }
        _ = try Self.dateSerial(serial, uses1904: uses1904)
        switch ExcelDateConverter.components(fromSerial: serial, uses1904: uses1904) {
        case .failure(let e): throw e
        case .success(let c):
            let v: Int = switch name {
            case "YEAR": c.year
            case "MONTH": c.month
            case "DAY": c.day
            case "HOUR": c.hour
            case "MINUTE": c.minute
            default: c.second
            }
            return .number(Double(v))
        }
    }

    private mutating func evaluateWeekOrCalendarSpan(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "WEEKDAY":
            return try liftArgs(
                arguments, arity: 1...2, defaults: [1: .number(1)], context: context
            ) { a throws(ExcelError) in
                let serial = floor(try a.date(0)), retType = try a.int(1)
                guard serial >= 0.0 else { throw .num }
                if !uses1904 && serial == 0.0 {
                    return try .number(Double(Self.mapWeekday(isoMon1Sun7: 6, returnType: retType)))
                }
                let p = try FixedIncomeDayCount.civilFromSerial(Int(serial), uses1904: uses1904)
                return try .number(Double(Self.mapWeekday(isoMon1Sun7: p.isoWeekday, returnType: retType)))
            }
        case "ISOWEEKNUM":
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                let serial = floor(try a.date(0))
                return try Self.computeWeekNum(serial: serial, retType: 21, uses1904: uses1904)
            }
        case "WEEKNUM":
            return try liftArgs(
                arguments, arity: 1...2, defaults: [1: .number(1)], context: context
            ) { a throws(ExcelError) in
                try Self.computeWeekNum(serial: floor(try a.date(0)), retType: try a.int(1), uses1904: uses1904)
            }
        case "DAYS":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                .number(floor(try a.date(0)) - floor(try a.date(1)))
            }
        case "DAYS360":
            return try liftArgs(
                arguments, arity: 2...3, defaults: [2: .boolean(false)], context: context
            ) { a throws(ExcelError) in
                let s1 = Int(floor(try a.date(0))), s2 = Int(floor(try a.date(1))), euro = try a.bool(2)
                let d360 = try FixedIncomeDayCount.days360(
                    startSerial: s1, endSerial: s2, european: euro, uses1904: uses1904
                )
                return .number(Double(d360))
            }
        case "EDATE", "EOMONTH":
            let isEOM = (name == "EOMONTH")
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let s = Int(floor(try a.date(0))), months = try a.int(1)
                // More than all years from 1900 to 9999.
                guard abs(months) <= 100_000 else { throw .num }
                let c = try FixedIncomeDayCount.civilFromSerial(s, uses1904: uses1904)
                let moved = FixedIncomeDayCount.addMonths(
                    year: c.year, month: c.month, day: c.day, deltaMonths: months, forceEndOfMonth: isEOM
                )
                let outSerial = try FixedIncomeDayCount.serialFromCivil(
                    year: moved.year, month: moved.month, day: moved.day, uses1904: uses1904
                )
                return .number(Double(outSerial))
            }
        case "YEARFRAC":
            return try liftArgs(
                arguments, arity: 2...3, defaults: [2: .number(0)], context: context
            ) { a throws(ExcelError) in
                let s1 = Int(floor(try a.date(0))), s2 = Int(floor(try a.date(1))), basis = try a.int(2)
                guard (0...4).contains(basis) else { throw .num }
                let lo = min(s1, s2), hi = max(s1, s2)
                return try .number(
                    FixedIncomeDayCount.yearFrac(startSerial: lo, endSerial: hi, basis: basis, uses1904: uses1904)
                )
            }
        case "DATEDIF":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let d1 = floor(try a.date(0)), d2 = floor(try a.date(1))
                guard d1.isFinite, d2.isFinite, d1 >= 0.0, d2 >= 0.0,
                      d1 <= 4_000_000.0, d2 <= 4_000_000.0, d1 <= d2 else { throw .num }
                let unit = try a.str(2).trimmingCharacters(in: .whitespaces).uppercased()
                return try .number(Double(Self.computeDatedif(
                    startSerial: Int(d1), endSerial: Int(d2), unit: unit, uses1904: uses1904
                )))
            }
        default:
            return nil
        }
    }

    private static func computeDatedif(
        startSerial s1: Int, endSerial s2: Int, unit: String, uses1904: Bool
    ) throws(ExcelError) -> Int {
        if unit == "D" { return s2 - s1 }
        let c1 = try FixedIncomeDayCount.civilFromSerial(s1, uses1904: uses1904)
        let c2 = try FixedIncomeDayCount.civilFromSerial(s2, uses1904: uses1904)
        var months = (c2.year - c1.year) * 12 + (c2.month - c1.month)
        if c2.day < c1.day { months -= 1 }
        switch unit {
        case "Y": return months / 12
        case "M": return months
        case "YM": return months % 12
        case "MD":
            if c2.day >= c1.day { return c2.day - c1.day }
            let prevYear = c2.month == 1 ? (c2.year - 1) : c2.year
            let prevMonth = c2.month == 1 ? 12 : (c2.month - 1)
            return FixedIncomeDayCount.daysInMonth(year: prevYear, month: prevMonth) + c2.day - c1.day
        case "YD":
            let wrap = (c2.month < c1.month) || (c2.month == c1.month && c2.day < c1.day)
            let projMonthStart = try FixedIncomeDayCount.serialFromCivil(
                year: c1.year + (wrap ? 1 : 0), month: c2.month, day: 1, uses1904: uses1904
            )
            return (projMonthStart + c2.day - 1) - s1
        default:
            throw .num
        }
    }

    private static func computeWeekNum(
        serial: Double, retType: Int, uses1904: Bool
    ) throws(ExcelError) -> ScalarValue {
        guard serial >= 0.0 else { throw .num }
        let c = try FixedIncomeDayCount.civilFromSerial(Int(serial), uses1904: uses1904)
        if retType == 21 {
            // Serial 60 is the fictitious leap day. Excel counts weekdays continuously across it.
            let days = Int(serial) - (uses1904 ? 24_107 : 25_569)
            return .number(Double(computeISOWeekNumber(jdn: days)))
        }
        let startDowISO: Int = switch retType {
        case 1, 17: 7
        case 2, 11: 1
        case 12: 2
        case 13: 3
        case 14: 4
        case 15: 5
        case 16: 6
        default: throw ExcelError.num
        }
        let jan1 = try FixedIncomeDayCount.serialFromCivil(year: c.year, month: 1, day: 1, uses1904: uses1904)
        let jan1Dow = try FixedIncomeDayCount.civilFromSerial(jan1, uses1904: uses1904).isoWeekday
        let offset = (jan1Dow - startDowISO + 7) % 7
        return .number(floor((serial - Double(jan1) + Double(offset)) / 7) + 1)
    }

    private mutating func evaluateWorkdayFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "NETWORKDAYS", "NETWORKDAYS.INTL":
            let isIntl = (name == "NETWORKDAYS.INTL")
            try requireArgs(arguments, isIntl ? 2...4 : 2...3)
            let s1 = Int(floor(try argDateSerial(arguments, 0, context: context)))
            let s2 = Int(floor(try argDateSerial(arguments, 1, context: context)))
            let mask = try parseWeekendMask(arguments: arguments, idx: isIntl ? 2 : -1, context: context)
            let holidays = try parseHolidaySet(arguments: arguments, idx: isIntl ? 3 : 2, context: context)
            var cnt = 0
            for d in min(s1, s2)...max(s1, s2) {
                let dow = try FixedIncomeDayCount.civilFromSerial(d, uses1904: uses1904).isoWeekday
                if !mask[dow - 1] && !holidays.contains(d) { cnt += 1 }
            }
            return .scalar(.number(Double((s1 <= s2 ? 1 : -1) * cnt)))
        case "WORKDAY", "WORKDAY.INTL":
            let isIntl = (name == "WORKDAY.INTL")
            try requireArgs(arguments, isIntl ? 2...4 : 2...3)
            var cur = Int(floor(try argDateSerial(arguments, 0, context: context)))
            var rem = try argInt(arguments, 1, context: context)
            let mask = try parseWeekendMask(arguments: arguments, idx: isIntl ? 2 : -1, context: context)
            guard mask.contains(false) else { throw .value }
            let holidays = try parseHolidaySet(arguments: arguments, idx: isIntl ? 3 : 2, context: context)
            let step = rem >= 0 ? 1 : -1
            rem = abs(rem)
            while rem > 0 {
                cur += step
                guard cur >= 0 else { throw .num }
                _ = try Self.dateSerial(Double(cur), uses1904: uses1904)
                let dow = try FixedIncomeDayCount.civilFromSerial(cur, uses1904: uses1904).isoWeekday
                if !mask[dow - 1] && !holidays.contains(cur) { rem -= 1 }
            }
            return .scalar(.number(Double(cur)))
        default:
            return nil
        }
    }

    private static func mapWeekday(isoMon1Sun7: Int, returnType: Int) throws(ExcelError) -> Int {
        switch returnType {
        case 1, 17: return (isoMon1Sun7 % 7) + 1
        case 2, 11: return isoMon1Sun7
        case 3: return isoMon1Sun7 - 1
        case 12: return ((isoMon1Sun7 + 5) % 7) + 1
        case 13: return ((isoMon1Sun7 + 4) % 7) + 1
        case 14: return ((isoMon1Sun7 + 3) % 7) + 1
        case 15: return ((isoMon1Sun7 + 2) % 7) + 1
        case 16: return ((isoMon1Sun7 + 1) % 7) + 1
        default: throw .num
        }
    }

    private static func computeISOWeekNumber(jdn: Int) -> Int {
        let isoDow = ((jdn + 3) % 7 + 7) % 7 + 1
        let thursdayJDN = jdn + (4 - isoDow)
        let thuCivil = FixedIncomeDayCount.daysSince1970ToCivil(thursdayJDN)
        let jan1ThuYear = FixedIncomeDayCount.civilToDaysSince1970(year: thuCivil.year, month: 1, day: 1)
        return (thursdayJDN - jan1ThuYear) / 7 + 1
    }

    private mutating func parseWeekendMask(
        arguments: [FormulaAST], idx: Int, context: EvaluationContext
    ) throws(ExcelError) -> [Bool] {
        guard idx >= 0, idx < arguments.count, arguments[idx] != .omitted else {
            return [false, false, false, false, false, true, true]
        }
        if case .text(let maskStr) = argScalar(arguments, idx, context: context) {
            let chars = Array(maskStr)
            guard chars.count == 7, chars.allSatisfy({ $0 == "0" || $0 == "1" }) else {
                throw .value
            }
            return chars.map { $0 == "1" }
        }
        let code = try argInt(arguments, idx, context: context)
        var mask = Array(repeating: false, count: 7)
        switch code {
        case 1...7: mask[(code + 4) % 7] = true; mask[(code + 5) % 7] = true
        case 11...17: mask[(code - 5) % 7] = true
        default: throw .num
        }
        return mask
    }

    private mutating func parseHolidaySet(
        arguments: [FormulaAST], idx: Int, context: EvaluationContext
    ) throws(ExcelError) -> Set<Int> {
        guard idx >= 0, idx < arguments.count, arguments[idx] != .omitted else { return [] }
        let uses1904 = workbook.uses1904DateSystem
        var set = Set<Int>()
        let cells = collectAllScalars(arguments: [arguments[idx]], context: context, clampToUsedBounds: true)
        for cell in cells where cell != .blank {
            if case .text(let str) = cell,
               let dt = ExcelDateConverter.parseDateString(str, uses1904: uses1904) {
                set.insert(Int(floor(dt)))
            } else {
                switch coerceToNumber(cell) {
                case .success(let n): set.insert(Int(floor(try Self.dateSerial(n, uses1904: uses1904))))
                case .failure(let e): throw e
                }
            }
        }
        return set
    }

    // MARK: - Core Corporate, Time-Value-of-Money, Cashflow and Depreciation Functions

    mutating func evaluateFinancialFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let v = try evaluateTVMFunction(name: name, arguments: arguments, context: context) { return v }
        if let v = try evaluateCashflowFunction(name: name, arguments: arguments, context: context) { return v }
        if let v = try evaluateDepreciationFunction(name: name, arguments: arguments, context: context) { return v }
        return try evaluateRateAndDollarFunction(name: name, arguments: arguments, context: context)
    }

    private mutating func evaluateTVMFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let opt34: [Int: ScalarValue] = [3: .number(0.0), 4: .number(0.0)]
        switch name {
        case "PMT":
            return try liftArgs(arguments, arity: 3...5, defaults: opt34, context: context) { a throws(ExcelError) in
                try .number(Self.computePMT(
                    rate: try a.num(0), nper: try a.num(1), pv: try a.num(2),
                    fv: try a.num(3), type: try Self.finPayType(a, 4)
                ))
            }
        case "PV":
            return try liftArgs(arguments, arity: 3...5, defaults: opt34, context: context) { a throws(ExcelError) in
                let r = try a.num(0), nper = try a.num(1), pmt = try a.num(2)
                let fv = try a.num(3), t = try Self.finPayType(a, 4)
                if r == 0.0 { return .number(-fv - pmt * nper) }
                guard r > -1.0 else { throw .num }
                let (factor, growth) = Self.compound(rate: r, periods: nper)
                return .number((-fv - pmt * (1.0 + r * t) * (growth / r)) / factor)
            }
        case "FV":
            return try liftArgs(arguments, arity: 3...5, defaults: opt34, context: context) { a throws(ExcelError) in
                try .number(Self.computeFV(
                    rate: try a.num(0), nper: try a.num(1), pmt: try a.num(2),
                    pv: try a.num(3), type: try Self.finPayType(a, 4)
                ))
            }
        case "NPER":
            return try liftArgs(arguments, arity: 3...5, defaults: opt34, context: context) { a throws(ExcelError) in
                try .number(Self.computeNPER(
                    rate: try a.num(0), pmt: try a.num(1), pv: try a.num(2),
                    fv: try a.num(3), type: try Self.finPayType(a, 4)
                ))
            }
        case "IPMT", "PPMT":
            let isIPMT = (name == "IPMT")
            let opt45: [Int: ScalarValue] = [4: .number(0.0), 5: .number(0.0)]
            return try liftArgs(arguments, arity: 4...6, defaults: opt45, context: context) { a throws(ExcelError) in
                let r = try a.num(0), per = try a.num(1), nper = try a.num(2)
                let pv = try a.num(3), fv = try a.num(4), t = try Self.finPayType(a, 5)
                guard per >= 1.0 && per <= nper + 1e-12 else { throw .num }
                let pmt = try Self.computePMT(rate: r, nper: nper, pv: pv, fv: fv, type: t)
                let ipmt = try Self.computePeriodInterest(rate: r, per: per, pmt: pmt, pv: pv, type: t)
                return .number(isIPMT ? ipmt : (pmt - ipmt))
            }
        case "ISPMT":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let r = try a.num(0), per = try a.num(1), nper = try a.num(2), pv = try a.num(3)
                guard nper != 0.0 else { throw .div0 }
                return .number(pv * r * (per / nper - 1.0))
            }
        case "CUMIPMT", "CUMPRINC":
            let isInt = (name == "CUMIPMT"), missing = missingInput
            return try liftArgs(arguments, arity: 6...6, context: context) { a throws(ExcelError) in
                try Self.computeCumulativePayment(args: a, isInterest: isInt, missing: missing)
            }
        case "RATE":
            let optRate: [Int: ScalarValue] = [3: .number(0.0), 4: .number(0.0), 5: .number(0.1)]
            return try liftArgs(arguments, arity: 3...6, defaults: optRate, context: context) { a throws(ExcelError) in
                try Self.solveTVMRate(args: a)
            }
        default:
            return nil
        }
    }

    private static func computeNPER(
        rate r: Double, pmt: Double, pv: Double, fv: Double, type t: Double
    ) throws(ExcelError) -> Double {
        if r == 0.0 {
            guard pmt != 0.0 else { throw .num }
            return -(pv + fv) / pmt
        }
        guard r > -1.0 else { throw .num }
        let c = pmt * (1.0 + r * t) / r, num = c - fv, den = pv + c
        guard num / den > 0.0 else { throw .num }
        // Close to 1, the quotient has lost the digits that decide the result.
        let change = -(pv + fv) / den
        let total = abs(change) < 0.5 ? Foundation.log1p(change) : Foundation.log(num / den)
        return total / Foundation.log1p(r)
    }

    /// `(1 + rate)^periods`, and that less 1. Each keeps its digits: `1 + rate` has lost those of a tiny rate, the difference
    /// those that a factor close to 1 has beyond it, and a factor close to 0 would be lost in the difference.
    private static func compound(rate: Double, periods: Double) -> (factor: Double, growth: Double) {
        let base: Double = 1.0 + rate, logarithm: Double = periods * Foundation.log1p(rate)
        let factor: Double = base - 1.0 == rate ? pow(base, periods) : Foundation.exp(logarithm)
        return (factor, abs(logarithm) < 0.5 ? Foundation.expm1(logarithm) : factor - 1.0)
    }

    private static func computePeriodInterest(
        rate r: Double, per: Double, pmt: Double, pv: Double, type t: Double
    ) throws(ExcelError) -> Double {
        if t == 1.0 && per == 1.0 { return 0.0 }
        if t == 1.0 { return (try computeFV(rate: r, nper: per - 2.0, pmt: pmt, pv: pv, type: 1.0) - pmt) * r }
        return try computeFV(rate: r, nper: per - 1.0, pmt: pmt, pv: pv, type: 0.0) * r
    }

    private static func computeCumulativePayment(
        args a: ScalarArgs, isInterest: Bool, missing: MissingInput
    ) throws(ExcelError) -> ScalarValue {
        let r = try a.num(0), nper = try a.num(1), pv = try a.num(2)
        let startP = try a.int(3), endP = try a.int(4), typeInt = try a.int(5)
        guard r > 0.0, nper > 0.0, pv > 0.0, startP >= 1, endP >= startP,
              Double(endP) <= nper, typeInt == 0 || typeInt == 1 else { throw .num }
        _ = try missing.stepCount(Double(endP) - Double(startP))
        let t = Double(typeInt)
        let pmt = try computePMT(rate: r, nper: nper, pv: pv, fv: 0.0, type: t)
        var total = 0.0
        for p in startP...endP {
            let ipmt = try computePeriodInterest(rate: r, per: Double(p), pmt: pmt, pv: pv, type: t)
            total += isInterest ? ipmt : (pmt - ipmt)
        }
        return .number(total)
    }

    private static func solveTVMRate(args a: ScalarArgs) throws(ExcelError) -> ScalarValue {
        let nper = try a.num(0), pmt = try a.num(1), pv = try a.num(2)
        let fv = try a.num(3), t = try finPayType(a, 4), guess = try a.num(5)
        guard nper > 0.0 else { throw .num }
        let scale = max(abs(pv), max(abs(fv), abs(pmt) * nper))
        guard let root = solveRoot1D(
            initialGuess: guess, minBound: -0.999999999, maxBound: 1e6, scale: scale,
            f: { r in
                if abs(r) < 1e-12 {
                    return (pv + pmt * nper + fv, pv * nper + pmt * (t * nper + 0.5 * nper * (nper - 1.0)))
                }
                guard 1.0 + r > 0.0 else { return nil }
                let g = pow(1.0 + r, nper), dg = nper * pow(1.0 + r, nper - 1.0)
                let aTerm = (g - 1.0) / r, daTerm = (dg * r - (g - 1.0)) / (r * r)
                let val = pv * g + pmt * (1.0 + r * t) * aTerm + fv
                let deriv = pv * dg + pmt * t * aTerm + pmt * (1.0 + r * t) * daTerm
                return val.isFinite && deriv.isFinite ? (val, deriv) : nil
            }
        ) else { throw .num }
        return .number(root)
    }

    private mutating func evaluateCashflowFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "NPV":
            guard arguments.count >= 2 else { throw .value }
            let rate = try argNumber(arguments, 0, context: context)
            guard rate > -1.0 else { throw .num }
            switch collectAggregateNumbers(arguments: Array(arguments.dropFirst()), context: context) {
            case .failure(let e): throw e
            case .success(let cfs):
                var npv = 0.0
                for (i, cf) in cfs.enumerated() { npv += cf / pow(1.0 + rate, Double(i + 1)) }
                guard npv.isFinite else { throw .num }
                return .scalar(.number(npv))
            }
        case "IRR":
            try requireArgs(arguments, 1...2)
            let guess = try argNumber(arguments, 1, default: 0.1, context: context)
            return try evaluateIRR(cashflowArg: arguments[0], guess: guess, context: context)
        case "MIRR":
            try requireArgs(arguments, 3)
            return try evaluateMIRR(
                cashflowArg: arguments[0], finRate: try argNumber(arguments, 1, context: context),
                reinvRate: try argNumber(arguments, 2, context: context), context: context
            )
        case "XNPV", "XIRR":
            return try evaluateXNPVOrXIRR(isXIRR: name == "XIRR", arguments: arguments, context: context)
        case "FVSCHEDULE":
            try requireArgs(arguments, 2)
            var fv = try argNumber(arguments, 0, context: context)
            let cells = collectAllScalars(arguments: [arguments[1]], context: context, clampToUsedBounds: true)
            for s in cells where s != .blank {
                switch coerceToNumber(s) {
                case .success(let r): fv *= (1.0 + r)
                case .failure(let e): throw e
                }
            }
            return .scalar(.number(fv))
        default:
            return nil
        }
    }

    private mutating func evaluateIRR(
        cashflowArg: FormulaAST, guess: Double, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch collectAggregateNumbers(arguments: [cashflowArg], context: context) {
        case .failure(let e): throw e
        case .success(let cfs):
            guard cfs.contains(where: { $0 > 0.0 }), cfs.contains(where: { $0 < 0.0 }) else { throw .num }
            let scale = cfs.reduce(0.0) { max($0, abs($1)) }
            guard let root = Self.solveRoot1D(
                initialGuess: guess, minBound: -0.999999999, maxBound: 1e6, scale: scale,
                f: { r in
                    guard 1.0 + r > 0.0 else { return nil }
                    var npv = 0.0, dnpv = 0.0
                    for (i, cf) in cfs.enumerated() {
                        let t = Double(i), disc = pow(1.0 + r, t)
                        npv += cf / disc
                        if i > 0 { dnpv -= t * cf / (disc * (1.0 + r)) }
                    }
                    return npv.isFinite && dnpv.isFinite ? (npv, dnpv) : nil
                }
            ) else { throw .num }
            return .scalar(.number(root))
        }
    }

    private mutating func evaluateMIRR(
        cashflowArg: FormulaAST, finRate: Double, reinvRate: Double, context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard finRate > -1.0 && reinvRate > -1.0 else { throw .div0 }
        switch collectAggregateNumbers(arguments: [cashflowArg], context: context) {
        case .failure(let e): throw e
        case .success(let cfs):
            guard cfs.count >= 2, cfs.contains(where: { $0 > 0.0 }), cfs.contains(where: { $0 < 0.0 }) else {
                throw .div0
            }
            let n = Double(cfs.count)
            var pvNeg = 0.0, fvPos = 0.0
            for (i, cf) in cfs.enumerated() {
                if cf < 0.0 { pvNeg += cf / pow(1.0 + finRate, Double(i)) }
                if cf > 0.0 { fvPos += cf * pow(1.0 + reinvRate, n - 1.0 - Double(i)) }
            }
            guard pvNeg < 0.0 && fvPos > 0.0 else { throw .div0 }
            return .scalar(.number(pow(fvPos / (-pvNeg), 1.0 / (n - 1.0)) - 1.0))
        }
    }

    private mutating func evaluateXNPVOrXIRR(
        isXIRR: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, isXIRR ? 2...3 : 3...3)
        let valIdx = isXIRR ? 0 : 1, dateIdx = isXIRR ? 1 : 2
        let pairs = try extractPairedMatrixNumbers(
            arguments[valIdx], arguments[dateIdx], requireSameShape: false, mismatch: .num, context: context
        )
        guard !pairs.isEmpty else { throw .num }
        let d0 = floor(pairs[0].1)
        if !isXIRR {
            let rate = try argNumber(arguments, 0, context: context)
            guard rate > 0.0 || (rate > -1.0 && pairs.allSatisfy({ floor($0.1) >= d0 })) else { throw .num }
            var xnpv = 0.0
            for (cf, dRaw) in pairs {
                let yrs = (floor(dRaw) - d0) / 365.0
                guard yrs >= 0.0 else { throw .num }
                xnpv += cf / pow(1.0 + rate, yrs)
            }
            return .scalar(.number(xnpv))
        }
        guard pairs.contains(where: { $0.0 > 0.0 }), pairs.contains(where: { $0.0 < 0.0 }) else { throw .num }
        let guess = try argNumber(arguments, 2, default: 0.1, context: context)
        let minD = pairs.map { floor($0.1) }.min() ?? d0
        let scale = pairs.reduce(0.0) { max($0, abs($1.0)) }
        guard let root = Self.solveRoot1D(
            initialGuess: guess, minBound: -0.999999999, maxBound: 1e6, scale: scale,
            f: { r in
                guard 1.0 + r > 0.0 else { return nil }
                var fVal = 0.0, dfVal = 0.0
                for (cf, dRaw) in pairs {
                    let t = (floor(dRaw) - minD) / 365.0, disc = pow(1.0 + r, t)
                    fVal += cf / disc
                    if t != 0.0 { dfVal -= t * cf / (disc * (1.0 + r)) }
                }
                return fVal.isFinite && dfVal.isFinite ? (fVal, dfVal) : nil
            }
        ) else { throw .num }
        return .scalar(.number(root))
    }

    private mutating func evaluateDepreciationFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let missing = missingInput
        switch name {
        case "AMORDEGRC", "AMORLINC":
            return try liftArgs(arguments, arity: 6...7, defaults: [6: .number(0)], context: context) { a throws(ExcelError) in
                try Self.frenchDepreciation(degressive: name == "AMORDEGRC", args: a, missing: missing)
            }
        case "SLN":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2)
                guard life != 0.0 else { throw .div0 }
                return .number((cost - salvage) / life)
            }
        case "SYD":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2), per = try a.num(3)
                guard life > 0.0 && per >= 1.0 && per <= life else { throw .num }
                return .number(((cost - salvage) * (life - per + 1.0) * 2.0) / (life * (life + 1.0)))
            }
        case "DB":
            return try liftArgs(
                arguments, arity: 4...5, defaults: [4: .number(12)], context: context
            ) { a throws(ExcelError) in
                try Self.computeFixedDecliningBalance(args: a, missing: missing)
            }
        case "DDB":
            return try liftArgs(
                arguments, arity: 4...5, defaults: [4: .number(2.0)], context: context
            ) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2)
                let per = try a.num(3), factor = try a.num(4)
                guard cost >= 0.0, salvage >= 0.0, life > 0.0, per > 0.0, per <= life, factor > 0.0 else {
                    throw .num
                }
                return .number(try Self.computeVDBCore(
                    cost: cost, salvage: salvage, life: life,
                    startPeriod: per - 1.0, endPeriod: per, factor: factor, noSwitch: true, missing: missing
                ))
            }
        case "VDB":
            let optVDB: [Int: ScalarValue] = [5: .number(2.0), 6: .boolean(false)]
            return try liftArgs(arguments, arity: 5...7, defaults: optVDB, context: context) { a throws(ExcelError) in
                let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2)
                let startP = try a.num(3), endP = try a.num(4), factor = try a.num(5), noSw = try a.bool(6)
                guard cost >= 0.0, salvage >= 0.0, life > 0.0, factor > 0.0,
                      startP >= 0.0, endP >= startP, endP <= life else { throw .num }
                return .number(try Self.computeVDBCore(
                    cost: cost, salvage: salvage, life: life,
                    startPeriod: startP, endPeriod: endP, factor: factor, noSwitch: noSw, missing: missing
                ))
            }
        default:
            return nil
        }
    }

    private static func computeFixedDecliningBalance(
        args a: ScalarArgs, missing: MissingInput
    ) throws(ExcelError) -> ScalarValue {
        let cost = try a.num(0), salvage = try a.num(1), life = try a.num(2)
        let per = try a.int(3), month = try a.int(4)
        guard cost >= 0.0, salvage >= 0.0, life > 0.0, per >= 1, (1...12).contains(month) else { throw .num }
        let maxPer = try missing.stepCount(ceil(life)) + (month < 12 ? 1 : 0)
        guard per <= maxPer else { throw .num }
        if cost == 0.0 { return .number(0.0) }
        let rate = ExcelMathHelpers.roundHalfAwayFromZero(1.0 - pow(salvage / cost, 1.0 / life), digits: 3)
        var totalDep = cost * rate * Double(month) / 12.0
        if per == 1 { return .number(totalDep) }
        for p in 2...per {
            let dep = (p == maxPer && month < 12)
                ? ((cost - totalDep) * rate * Double(12 - month) / 12.0)
                : ((cost - totalDep) * rate)
            if p == per { return .number(dep) }
            totalDep += dep
        }
        return .number(0.0)
    }

    private mutating func evaluateRateAndDollarFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "EFFECT", "NOMINAL":
            let isEff = (name == "EFFECT")
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let r = try a.num(0), npery = Double(try a.int(1))
                guard r > 0.0 && npery >= 1.0 else { throw .num }
                let res = isEff
                    ? (pow(1.0 + r / npery, npery) - 1.0)
                    : (npery * (pow(1.0 + r, 1.0 / npery) - 1.0))
                return .number(res)
            }
        case "PDURATION":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let r = try a.num(0), pv = try a.num(1), fv = try a.num(2)
                guard r > 0.0 && pv > 0.0 && fv > 0.0 else { throw .num }
                return .number((Foundation.log(fv) - Foundation.log(pv)) / Foundation.log(1.0 + r))
            }
        case "RRI":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let nper = try a.num(0), pv = try a.num(1), fv = try a.num(2)
                guard nper > 0.0 && pv > 0.0 && fv >= 0.0 else { throw .num }
                return .number(pow(fv / pv, 1.0 / nper) - 1.0)
            }
        case "DOLLARDE", "DOLLARFR":
            let isDE = (name == "DOLLARDE")
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let x = try a.num(0), fracInt = try a.int(1)
                guard fracInt >= 0 else { throw .num }
                if fracInt == 0 { throw .div0 }
                let f = Double(fracInt), sign = x < 0 ? -1.0 : 1.0, ax = abs(x)
                let whole = floor(ax), rem = ax - whole
                let digits = pow(10.0, ceil(Foundation.log10(f)))
                return .number(sign * (whole + (isDE ? (rem * digits) / f : (rem * f) / digits)))
            }
        default:
            return nil
        }
    }

    private static func finPayType(_ a: ScalarArgs, _ idx: Int) throws(ExcelError) -> Double {
        (try a.num(idx)) != 0.0 ? 1.0 : 0.0
    }

    private static func computePMT(
        rate r: Double, nper: Double, pv: Double, fv: Double, type t: Double
    ) throws(ExcelError) -> Double {
        if r == 0.0 {
            guard nper != 0.0 else { throw .num }
            return -(pv + fv) / nper
        }
        guard r > -1.0 else { throw .num }
        let (factor, growth) = compound(rate: r, periods: nper), denom = (1.0 + r * t) * growth
        guard denom != 0.0 else { throw .num }
        return -r * (pv * factor + fv) / denom
    }

    private static func computeFV(
        rate r: Double, nper: Double, pmt: Double, pv: Double, type t: Double
    ) throws(ExcelError) -> Double {
        if r == 0.0 { return -pv - pmt * nper }
        guard r > -1.0 else { throw .num }
        let (factor, growth) = compound(rate: r, periods: nper)
        return -pv * factor - pmt * (1.0 + r * t) * (growth / r)
    }

    private static func computeVDBCore(
        cost: Double, salvage: Double, life: Double,
        startPeriod: Double, endPeriod: Double, factor: Double, noSwitch: Bool, missing: MissingInput
    ) throws(ExcelError) -> Double {
        if cost == 0.0 || startPeriod == endPeriod { return 0.0 }
        // Excel aligns the switching schedule to the start, with a fractional first period.
        let stub = noSwitch ? 0 : startPeriod - floor(startPeriod)
        if stub > 0 {
            let first = min(max(0, cost - salvage), max(cost * factor, cost - salvage) * (stub / life))
            let remaining = life - stub
            return try computeVDBCore(
                cost: cost - first, salvage: salvage, life: remaining, startPeriod: floor(startPeriod),
                endPeriod: endPeriod - stub, factor: factor * (remaining / life), noSwitch: false, missing: missing
            )
        }
        let maxIdx = try missing.stepCount(ceil(endPeriod))
        var bookVal = cost, switched = false, slRate = 0.0, totalDep = 0.0
        for idx in 0..<maxIdx {
            let pStart = Double(idx), pEnd = min(Double(idx + 1), life), pLen = pEnd - pStart
            guard pLen > 0.0 else { break }
            let periodDep: Double
            if bookVal <= salvage {
                periodDep = 0.0
            } else if noSwitch {
                periodDep = min(bookVal * (factor / life) * pLen, bookVal - salvage)
            } else {
                if !switched {
                    let remLife = life - pStart
                    let candSL = remLife > 0.0 ? ((bookVal - salvage) / remLife) : 0.0
                    if candSL > bookVal * (factor / life) { switched = true; slRate = candSL }
                }
                let raw = switched ? (slRate * pLen) : (bookVal * (factor / life) * pLen)
                periodDep = min(raw, max(0.0, bookVal - salvage))
            }
            let ovStart = max(startPeriod, pStart), ovEnd = min(endPeriod, pEnd)
            if ovEnd > ovStart { totalDep += periodDep * ((ovEnd - ovStart) / pLen) }
            bookVal = max(salvage, bookVal - periodDep)
        }
        return totalDep
    }

    /// Scale-invariant damped Newton-Raphson + bracketed secant/bisection 1D root solver.
    static func solveRoot1D(
        initialGuess: Double, minBound: Double, maxBound: Double,
        scale: Double = 1.0, maxIterations: Int = 120,
        f: (Double) -> (value: Double, derivative: Double)?
    ) -> Double? {
        let normScale = abs(scale) > 0.0 ? abs(scale) : 1.0
        @inline(__always)
        func evalNorm(_ x: Double) -> (y: Double, dy: Double)? {
            guard x > minBound && x < maxBound, let pair = f(x),
                  pair.value.isFinite, pair.derivative.isFinite else { return nil }
            return (pair.value / normScale, pair.derivative / normScale)
        }

        var x = min(max(initialGuess, minBound + 1e-7), maxBound - 1e-7)
        var bracketLo: Double?, bracketHi: Double?
        var fLo = 0.0, fHi = 0.0

        func recordSample(_ px: Double, _ py: Double) {
            if py < 0.0 {
                if bracketLo == nil || abs(py) < abs(fLo) { bracketLo = px; fLo = py }
            } else if py > 0.0 {
                if bracketHi == nil || abs(py) < abs(fHi) { bracketHi = px; fHi = py }
            }
        }

        for _ in 0..<maxIterations {
            guard let (y, dy) = evalNorm(x) else { break }
            if abs(y) <= 1e-13 { return x }
            recordSample(x, y)

            var next: Double
            if abs(dy) > 1e-18 {
                next = x - y / dy
            } else if let lo = bracketLo, let hi = bracketHi {
                next = 0.5 * (lo + hi)
            } else {
                next = x + (y > 0 ? 0.05 : -0.05)
            }

            if let lo = bracketLo, let hi = bracketHi {
                let bMin = min(lo, hi), bMax = max(lo, hi)
                if next <= bMin || next >= bMax { next = 0.5 * (bMin + bMax) }
            } else if next <= minBound {
                next = 0.5 * (x + minBound)
            } else if next >= maxBound {
                next = min(maxBound * 0.5, max(x * 2.0, x + 1.0))
            }

            if abs(next - x) <= 1e-13 * max(1.0, abs(x)) {
                if let (ny, _) = evalNorm(next), abs(ny) <= 1e-10 { return next }
            }
            x = next
        }

        return solveBracketedFallback(
            minBound: minBound, maxBound: maxBound,
            bracketLo: bracketLo, bracketHi: bracketHi, fLo: fLo, evalNorm: evalNorm
        )
    }

    private static func solveBracketedFallback(
        minBound: Double, maxBound: Double,
        bracketLo: Double?, bracketHi: Double?, fLo: Double,
        evalNorm: (Double) -> (y: Double, dy: Double)?
    ) -> Double? {
        if bracketLo == nil || bracketHi == nil {
            let probes = [-0.9, -0.5, -0.25, -0.1, 0.0, 0.01, 0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0, 50.0]
            var prevP: (Double, Double)?
            for p in probes where p > minBound && p < maxBound {
                guard let (py, _) = evalNorm(p) else { continue }
                if abs(py) <= 1e-13 { return p }
                if let (qx, qy) = prevP, (py < 0.0 && qy > 0.0) || (py > 0.0 && qy < 0.0) {
                    return bisectRoot(a: qx, fa: qy, b: p, evalNorm: evalNorm)
                }
                prevP = (p, py)
            }
            return nil
        }
        if let a = bracketLo, let b = bracketHi {
            return bisectRoot(a: a, fa: fLo, b: b, evalNorm: evalNorm)
        }
        return nil
    }

    private static func bisectRoot(
        a startA: Double, fa startFA: Double, b startB: Double,
        evalNorm: (Double) -> (y: Double, dy: Double)?
    ) -> Double? {
        var a = startA, fa = startFA, b = startB
        for _ in 0..<100 {
            let mid = 0.5 * (a + b)
            guard let (fm, _) = evalNorm(mid) else { break }
            if abs(fm) <= 1e-13 || abs(b - a) <= 1e-13 * max(1.0, abs(mid)) { return mid }
            if (fa < 0.0 && fm > 0.0) || (fa > 0.0 && fm < 0.0) { b = mid } else { a = mid; fa = fm }
        }
        return 0.5 * (a + b)
    }
}
