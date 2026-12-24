import Foundation

// MARK: - Day-Count Conventions (Bases 0..4) and Coupon Schedule Engine

enum FixedIncomeDayCount {
    struct CivilTuple: Equatable, Sendable {
        let year: Int, month: Int, day: Int, isoWeekday: Int
    }

    struct CouponSchedule: Sendable {
        let count: Int, pcdSerial: Int, ncdSerial: Int
        let daysBS: Double, daysInPeriod: Double, daysNC: Double
    }

    static func isLeapYear(_ year: Int) -> Bool {
        (year.isMultiple(of: 4) && !year.isMultiple(of: 100)) || year.isMultiple(of: 400)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: return year == 1900 || isLeapYear(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    static func isEndOfMonth(year: Int, month: Int, day: Int) -> Bool {
        day == daysInMonth(year: year, month: month)
    }

    /// Howard Hinnant's civil-from-days algorithm (`1970-01-01 == 0`).
    static func daysSince1970ToCivil(_ zRaw: Int) -> (year: Int, month: Int, day: Int) {
        let z = zRaw + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? (mp + 3) : (mp - 9)
        return (y + (m <= 2 ? 1 : 0), m, d)
    }

    static func civilToDaysSince1970(year yRaw: Int, month m: Int, day d: Int) -> Int {
        let y = yRaw - (m <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromSerial(_ serial: Int, uses1904: Bool) throws(ExcelError) -> CivilTuple {
        guard serial >= 0 else { throw .num }
        if !uses1904 {
            if serial == 0 { return CivilTuple(year: 1900, month: 1, day: 0, isoWeekday: 6) }
            if serial == 60 { return CivilTuple(year: 1900, month: 2, day: 29, isoWeekday: 3) }
        }
        let unixDays: Int
        if uses1904 {
            unixDays = serial - 24107
        } else if serial < 60 {
            unixDays = serial - 25568
        } else {
            unixDays = serial - 25569
        }
        let c = daysSince1970ToCivil(unixDays)
        // Excel counts weekdays straight through its fictitious 1900-02-29.
        let iso = (serial + (uses1904 ? 4 : 5)) % 7 + 1
        return CivilTuple(year: c.year, month: c.month, day: c.day, isoWeekday: iso)
    }

    static func serialFromCivil(year: Int, month: Int, day: Int, uses1904: Bool) throws(ExcelError) -> Int {
        if !uses1904 && year == 1900 && month == 2 && day == 29 { return 60 }
        let unixDays = civilToDaysSince1970(year: year, month: month, day: day)
        let serial: Int
        if uses1904 {
            serial = unixDays + 24107
        } else {
            let candidate = unixDays + 25569
            serial = candidate <= 60 ? (unixDays + 25568) : candidate
        }
        // The last day that Excel knows is 31 December 9999.
        guard serial >= 0, year <= 9_999 else { throw .num }
        return serial
    }

    static func addMonths(
        year: Int, month: Int, day: Int, deltaMonths: Int, forceEndOfMonth: Bool
    ) -> (year: Int, month: Int, day: Int) {
        let total = year * 12 + (month - 1) + deltaMonths
        var targetYear = total / 12, targetMonth = total % 12
        if targetMonth < 0 { targetMonth += 12; targetYear -= 1 }
        targetMonth += 1
        let maxDay = daysInMonth(year: targetYear, month: targetMonth)
        return (targetYear, targetMonth, forceEndOfMonth ? maxDay : min(day, maxDay))
    }

    /// Standalone Excel `DAYS360(start, end, [method])` day count (`FALSE` = US method, `TRUE` = European 30E/360).
    static func days360(
        startSerial: Int, endSerial: Int, european: Bool, uses1904: Bool
    ) throws(ExcelError) -> Int {
        let s = try civilFromSerial(startSerial, uses1904: uses1904)
        let e = try civilFromSerial(endSerial, uses1904: uses1904)
        if european {
            let d1 = min(s.day, 30), d2 = min(e.day, 30)
            return (e.year - s.year) * 360 + (e.month - s.month) * 30 + (d2 - d1)
        }
        var d1 = s.day, d2 = e.day
        let sFebEnd = (s.month == 2 && s.day == daysInMonth(year: s.year, month: 2))
        if d1 == 31 || sFebEnd { d1 = 30 }
        if d2 == 31 && d1 == 30 { d2 = 30 }
        return (e.year - s.year) * 360 + (e.month - s.month) * 30 + (d2 - d1)
    }

    /// NASD/PSA 30/360 day count shared by `YEARFRAC(..., 0)` and Fixed-Income Bond `basis == 0`.
    static func days360NASD(
        startSerial: Int, endSerial: Int, uses1904: Bool
    ) throws(ExcelError) -> Int {
        if startSerial == endSerial { return 0 }
        let s = try civilFromSerial(startSerial, uses1904: uses1904)
        let e = try civilFromSerial(endSerial, uses1904: uses1904)
        var d1 = s.day, d2 = e.day
        let sFebEnd = (s.month == 2 && s.day == daysInMonth(year: s.year, month: 2))
        let eFebEnd = (e.month == 2 && e.day == daysInMonth(year: e.year, month: 2))
        if d1 == 31 { d1 = 30 }
        if d2 == 31 && d1 == 30 { d2 = 30 }
        if sFebEnd && eFebEnd { d2 = 30 }
        if sFebEnd { d1 = 30 }
        return (e.year - s.year) * 360 + (e.month - s.month) * 30 + (d2 - d1)
    }

    /// Official Excel 5-basis `YEARFRAC`.
    static func yearFrac(startSerial: Int, endSerial: Int, basis: Int, uses1904: Bool) throws(ExcelError) -> Double {
        if startSerial == endSerial { return 0.0 }
        let lo = min(startSerial, endSerial), hi = max(startSerial, endSerial)
        let actualDays = Double(hi - lo)
        switch basis {
        case 0:
            return Double(try days360NASD(startSerial: lo, endSerial: hi, uses1904: uses1904)) / 360.0
        case 2: return actualDays / 360.0
        case 3: return actualDays / 365.0
        case 4:
            return Double(try days360(startSerial: lo, endSerial: hi, european: true, uses1904: uses1904)) / 360.0
        case 1:
            let s = try civilFromSerial(lo, uses1904: uses1904), e = try civilFromSerial(hi, uses1904: uses1904)
            let withinOneYear = (s.year == e.year) ||
                (e.year == s.year + 1 && (e.month < s.month || (e.month == s.month && e.day <= s.day)))
            if withinOneYear {
                if s.year == e.year && isLeapYear(s.year) { return actualDays / 366.0 }
                let feb29Start = isLeapYear(s.year) && (s.month < 2 || (s.month == 2 && s.day <= 29))
                let feb29End = isLeapYear(e.year) && (e.month > 2 || (e.month == 2 && e.day == 29))
                let includesFeb29 = s.year == e.year ? false : (feb29Start || feb29End)
                return actualDays / (includesFeb29 ? 366.0 : 365.0)
            }
            var totalYearDays = 0
            for yr in s.year...e.year { totalYearDays += isLeapYear(yr) ? 366 : 365 }
            return actualDays / (Double(totalYearDays) / Double(e.year - s.year + 1))
        default:
            throw .num
        }
    }

    static func couponSchedule(
        settlement: Int, maturity: Int, frequency: Int, basis: Int, uses1904: Bool
    ) throws(ExcelError) -> CouponSchedule {
        guard settlement >= 0, maturity > settlement,
              frequency == 1 || frequency == 2 || frequency == 4,
              (0...4).contains(basis) else { throw .num }
        let mat = try civilFromSerial(maturity, uses1904: uses1904)
        let eom = isEndOfMonth(year: mat.year, month: mat.month, day: mat.day)
        let stepMonths = 12 / frequency

        var k = 1, ncdSerial = maturity, pcdSerial = maturity
        while true {
            let prevCivil = addMonths(
                year: mat.year, month: mat.month, day: mat.day,
                deltaMonths: -k * stepMonths, forceEndOfMonth: eom
            )
            let candidate = try serialFromCivil(
                year: prevCivil.year, month: prevCivil.month, day: prevCivil.day, uses1904: uses1904
            )
            if candidate <= settlement { pcdSerial = candidate; break }
            ncdSerial = candidate
            k += 1
            if k > 2400 { throw .num }
        }

        let daysBS: Double, daysInPeriod: Double, daysNC: Double
        switch basis {
        case 0:
            daysInPeriod = 360.0 / Double(frequency)
            daysBS = Double(try days360NASD(
                startSerial: pcdSerial, endSerial: settlement, uses1904: uses1904
            ))
            daysNC = daysInPeriod - daysBS
        case 1:
            daysInPeriod = Double(ncdSerial - pcdSerial)
            daysBS = Double(settlement - pcdSerial); daysNC = Double(ncdSerial - settlement)
        case 2:
            daysInPeriod = 360.0 / Double(frequency)
            daysBS = Double(settlement - pcdSerial); daysNC = Double(ncdSerial - settlement)
        case 3:
            daysInPeriod = 365.0 / Double(frequency)
            daysBS = Double(settlement - pcdSerial); daysNC = Double(ncdSerial - settlement)
        default:
            daysInPeriod = 360.0 / Double(frequency)
            daysBS = Double(try days360(
                startSerial: pcdSerial, endSerial: settlement, european: true, uses1904: uses1904
            ))
            daysNC = daysInPeriod - daysBS
        }

        return CouponSchedule(
            count: k, pcdSerial: pcdSerial, ncdSerial: ncdSerial,
            daysBS: daysBS, daysInPeriod: daysInPeriod, daysNC: daysNC
        )
    }

    static func quasiPeriodFraction(
        periodStart: Int, periodEnd: Int, accrualStart: Int, accrualEnd: Int,
        frequency: Int, basis: Int, uses1904: Bool
    ) throws(ExcelError) -> Double {
        let ovStart = max(periodStart, accrualStart), ovEnd = min(periodEnd, accrualEnd)
        guard ovEnd > ovStart else { return 0.0 }
        let days: Double, denom: Double
        switch basis {
        case 0:
            days = Double(try days360NASD(
                startSerial: ovStart, endSerial: ovEnd, uses1904: uses1904
            ))
            denom = 360.0 / Double(frequency)
        case 1:
            days = Double(ovEnd - ovStart); denom = Double(periodEnd - periodStart)
        case 2:
            days = Double(ovEnd - ovStart); denom = 360.0 / Double(frequency)
        case 3:
            days = Double(ovEnd - ovStart); denom = 365.0 / Double(frequency)
        default:
            days = Double(try days360(
                startSerial: ovStart, endSerial: ovEnd, european: true, uses1904: uses1904
            ))
            denom = 360.0 / Double(frequency)
        }
        guard denom > 0.0 else { throw .num }
        return days / denom
    }
}

// MARK: - Bond Functions

extension FormulaEvaluationEngine {
    mutating func evaluateFixedIncomeFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let v = try evaluateCouponOrAccrualFunction(name: name, arguments: arguments, context: context) {
            return v
        }
        if let v = try evaluateBondValuationFunction(name: name, arguments: arguments, context: context) {
            return v
        }
        if let v = try evaluateOddOrMaturityBondFunction(name: name, arguments: arguments, context: context) {
            return v
        }
        return try evaluateDiscountOrTBillFunction(name: name, arguments: arguments, context: context)
    }

    private mutating func evaluateCouponOrAccrualFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "COUPDAYBS", "COUPDAYS", "COUPDAYSNC", "COUPNCD", "COUPNUM", "COUPPCD":
            return try liftArgs(
                arguments, arity: 3...4, defaults: [3: .number(0)], context: context
            ) { a throws(ExcelError) in
                let sched = try FixedIncomeDayCount.couponSchedule(
                    settlement: Int(floor(try a.date(0))), maturity: Int(floor(try a.date(1))),
                    frequency: try a.int(2), basis: try a.int(3), uses1904: uses1904
                )
                switch name {
                case "COUPDAYBS": return .number(sched.daysBS)
                case "COUPDAYS": return .number(sched.daysInPeriod)
                case "COUPDAYSNC": return .number(sched.daysNC)
                case "COUPNCD": return .number(Double(sched.ncdSerial))
                case "COUPNUM": return .number(Double(sched.count))
                default: return .number(Double(sched.pcdSerial))
                }
            }
        case "ACCRINTM":
            let opt34: [Int: ScalarValue] = [3: .number(1000.0), 4: .number(0)]
            return try liftArgs(
                arguments, arity: 3...5, defaults: opt34, context: context
            ) { a throws(ExcelError) in
                let issue = Int(floor(try a.date(0))), set = Int(floor(try a.date(1)))
                let rate = try a.num(2), par = try a.num(3), basis = try a.int(4)
                guard issue >= 0, issue < set, rate > 0.0, par > 0.0, (0...4).contains(basis) else { throw .num }
                let yf = try FixedIncomeDayCount.yearFrac(
                    startSerial: issue, endSerial: set, basis: basis, uses1904: uses1904
                )
                let res = par * rate * yf
                guard res.isFinite else { throw .num }
                return .number(res)
            }
        case "ACCRINT":
            let opt467: [Int: ScalarValue] = [4: .number(1000.0), 6: .number(0), 7: .boolean(true)]
            return try liftArgs(arguments, arity: 6...8, defaults: opt467, context: context) { a throws(ExcelError) in
                let issue = Int(floor(try a.date(0))), firstInt = Int(floor(try a.date(1)))
                let set = Int(floor(try a.date(2))), rate = try a.num(3), par = try a.num(4)
                let freq = try a.int(5), basis = try a.int(6)
                let calcMethod: Bool = if case .number(let n) = a.values[7] { n != 0.0 } else { try a.bool(7) }
                guard issue >= 0, firstInt >= 0, issue < set, rate > 0.0, par > 0.0,
                      freq == 1 || freq == 2 || freq == 4, (0...4).contains(basis) else { throw .num }
                return try .number(Self.computeAccrint(
                    issue: issue, firstInterest: firstInt, settlement: set,
                    rate: rate, par: par, frequency: freq, basis: basis,
                    calcMethodFromIssue: calcMethod, uses1904: uses1904
                ))
            }
        default:
            return nil
        }
    }

    private mutating func evaluateBondValuationFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "PRICE":
            return try liftArgs(
                arguments, arity: 6...7, defaults: [6: .number(0)], context: context
            ) { a throws(ExcelError) in
                let set = Int(floor(try a.date(0))), mat = Int(floor(try a.date(1)))
                let rate = try a.num(2), yld = try a.num(3), red = try a.num(4)
                let freq = try a.int(5), basis = try a.int(6)
                guard rate >= 0.0, yld >= 0.0, red > 0.0 else { throw .num }
                let sched = try FixedIncomeDayCount.couponSchedule(
                    settlement: set, maturity: mat, frequency: freq, basis: basis, uses1904: uses1904
                )
                return try .number(Self.bondPrice(
                    schedule: sched, rate: rate, yld: yld, redemption: red, frequency: freq
                ))
            }
        case "YIELD":
            return try liftArgs(
                arguments, arity: 6...7, defaults: [6: .number(0)], context: context
            ) { a throws(ExcelError) in
                let set = Int(floor(try a.date(0))), mat = Int(floor(try a.date(1)))
                let rate = try a.num(2), pr = try a.num(3), red = try a.num(4)
                let freq = try a.int(5), basis = try a.int(6)
                guard rate >= 0.0, pr > 0.0, red > 0.0 else { throw .num }
                let sched = try FixedIncomeDayCount.couponSchedule(
                    settlement: set, maturity: mat, frequency: freq, basis: basis, uses1904: uses1904
                )
                return try .number(Self.bondYield(
                    schedule: sched, rate: rate, price: pr, redemption: red, frequency: freq
                ))
            }
        case "DURATION", "MDURATION":
            let isModified = (name == "MDURATION")
            return try liftArgs(
                arguments, arity: 5...6, defaults: [5: .number(0)], context: context
            ) { a throws(ExcelError) in
                let set = Int(floor(try a.date(0))), mat = Int(floor(try a.date(1)))
                let coupon = try a.num(2), yld = try a.num(3), freq = try a.int(4), basis = try a.int(5)
                guard coupon >= 0.0, yld >= 0.0 else { throw .num }
                let sched = try FixedIncomeDayCount.couponSchedule(
                    settlement: set, maturity: mat, frequency: freq, basis: basis, uses1904: uses1904
                )
                let macDur = try Self.macaulayDuration(schedule: sched, coupon: coupon, yld: yld, frequency: freq)
                let out = isModified ? (macDur / (1.0 + yld / Double(freq))) : macDur
                guard out.isFinite else { throw .num }
                return .number(out)
            }
        default:
            return nil
        }
    }

    private mutating func evaluateDiscountOrTBillFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "DISC", "INTRATE", "RECEIVED", "PRICEDISC", "YIELDDISC":
            return try liftArgs(
                arguments, arity: 4...5, defaults: [4: .number(0)], context: context
            ) { a throws(ExcelError) in
                try Self.computeDiscountInstrument(name: name, args: a, uses1904: uses1904)
            }
        case "TBILLPRICE", "TBILLYIELD", "TBILLEQ":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                try Self.computeTBillInstrument(name: name, args: a, uses1904: uses1904)
            }
        default:
            return nil
        }
    }

    private static func computeDiscountInstrument(
        name: String, args a: ScalarArgs, uses1904: Bool
    ) throws(ExcelError) -> ScalarValue {
        let set = Int(floor(try a.date(0))), mat = Int(floor(try a.date(1)))
        let p3 = try a.num(2), p4 = try a.num(3), basis = try a.int(4)
        guard set >= 0, set < mat, p3 > 0.0, p4 > 0.0, (0...4).contains(basis) else { throw .num }
        let yf = try FixedIncomeDayCount.yearFrac(
            startSerial: set, endSerial: mat, basis: basis, uses1904: uses1904
        )
        guard yf > 0.0 else { throw .num }
        let res: Double
        switch name {
        case "DISC": res = (p4 - p3) / p4 / yf
        case "INTRATE": res = (p4 - p3) / p3 / yf
        case "RECEIVED":
            let denom = 1.0 - p4 * yf
            guard denom > 0.0 else { throw .num }
            res = p3 / denom
        case "PRICEDISC": res = p4 - p3 * p4 * yf
        default: res = (p4 - p3) / p3 / yf
        }
        guard res.isFinite else { throw .num }
        return .number(res)
    }

    private static func computeTBillInstrument(
        name: String, args a: ScalarArgs, uses1904: Bool
    ) throws(ExcelError) -> ScalarValue {
        let set = Int(floor(try a.date(0))), mat = Int(floor(try a.date(1))), p3 = try a.num(2)
        let dsmInt = mat - set
        guard set >= 0, dsmInt > 0, p3 > 0.0 else { throw .num }
        let setCivil = try FixedIncomeDayCount.civilFromSerial(set, uses1904: uses1904)
        let oneYearLater = FixedIncomeDayCount.addMonths(
            year: setCivil.year, month: setCivil.month, day: setCivil.day,
            deltaMonths: 12, forceEndOfMonth: false
        )
        let maxMat = try FixedIncomeDayCount.serialFromCivil(
            year: oneYearLater.year, month: oneYearLater.month, day: oneYearLater.day, uses1904: uses1904
        )
        guard mat <= maxMat else { throw .num }
        let dsm = Double(dsmInt)

        switch name {
        case "TBILLPRICE":
            let pr = 100.0 * (1.0 - (p3 * dsm) / 360.0)
            guard pr > 0.0, pr.isFinite else { throw .num }
            return .number(pr)
        case "TBILLYIELD":
            let y = ((100.0 - p3) / p3) * (360.0 / dsm)
            guard y.isFinite else { throw .num }
            return .number(y)
        default:
            let priceFrac = 1.0 - (p3 * dsm) / 360.0
            guard priceFrac > 0.0 else { throw .num }
            if dsmInt <= 182 {
                let eq = (365.0 * p3) / (360.0 - p3 * dsm)
                guard eq.isFinite else { throw .num }
                return .number(eq)
            }
            let x = dsm / 365.0, twoXMinus1 = 2.0 * x - 1.0
            let disc = x * x - twoXMinus1 * (1.0 - 1.0 / priceFrac)
            guard disc >= 0.0, twoXMinus1 > 0.0 else { throw .num }
            let eq = (-2.0 * x + 2.0 * sqrt(disc)) / twoXMinus1
            guard eq.isFinite else { throw .num }
            return .number(eq)
        }
    }

    // MARK: - Newton-Bisection Fixed-Income Kernels

    private static func bondPrice(
        schedule: FixedIncomeDayCount.CouponSchedule, rate: Double, yld: Double,
        redemption: Double, frequency: Int
    ) throws(ExcelError) -> Double {
        let f = Double(frequency), c = 100.0 * rate / f, e = schedule.daysInPeriod
        guard e > 0.0 else { throw .num }
        let accrued = c * (schedule.daysBS / e)

        if schedule.count == 1 {
            let denom = 1.0 + (e - schedule.daysBS) / e * (yld / f)
            guard denom > 0.0 else { throw .num }
            let res = (redemption + c) / denom - accrued
            guard res.isFinite else { throw .num }
            return res
        }

        let w = (e - schedule.daysBS) / e
        let g = 1.0 + yld / f
        guard g > 0.0 else { throw .num }
        var pv = redemption / pow(g, Double(schedule.count - 1) + w)
        for k in 1...schedule.count { pv += c / pow(g, Double(k - 1) + w) }
        let res = pv - accrued
        guard res.isFinite else { throw .num }
        return res
    }

    private static func bondYield(
        schedule: FixedIncomeDayCount.CouponSchedule, rate: Double, price: Double,
        redemption: Double, frequency: Int
    ) throws(ExcelError) -> Double {
        let f = Double(frequency)
        // For a single coupon YIELD uses the full coupon span, including a leap day.
        let e = schedule.count == 1 ? schedule.daysBS + schedule.daysNC : schedule.daysInPeriod
        let dsc = schedule.daysNC
        guard e > 0.0, dsc > 0.0 else { throw .num }

        if schedule.count == 1 {
            let ratePer = rate / f
            let dirtyOver100 = (price / 100.0) + (schedule.daysBS / e) * ratePer
            guard dirtyOver100 != 0.0 else { throw .num }
            let gain = ((redemption / 100.0) + ratePer) - dirtyOver100
            let y = (gain / dirtyOver100) * ((f * e) / dsc)
            guard y.isFinite else { throw .num }
            return y
        }

        let c = 100.0 * rate / f, w = (e - schedule.daysBS) / e
        let dirtyTarget = price + c * (schedule.daysBS / e), n = schedule.count
        let guess = max(0.0001, rate > 0.0 ? rate : 0.05)

        guard let root = solveRoot1D(
            initialGuess: guess, minBound: -f + 1e-8, maxBound: 1e4, scale: max(dirtyTarget, redemption),
            f: { y in
                let g = 1.0 + y / f
                guard g > 0.0 else { return nil }
                let expN = Double(n - 1) + w
                var pv = redemption / pow(g, expN)
                var dpv = -(expN / f) * redemption / pow(g, expN + 1.0)
                for k in 1...n {
                    let expK = Double(k - 1) + w, term = c / pow(g, expK)
                    pv += term
                    dpv -= (expK / f) * term / g
                }
                return (pv - dirtyTarget, dpv)
            }
        ) else { throw .num }
        return root
    }

    private static func macaulayDuration(
        schedule: FixedIncomeDayCount.CouponSchedule, coupon: Double, yld: Double, frequency: Int
    ) throws(ExcelError) -> Double {
        let f = Double(frequency), e = schedule.daysInPeriod
        guard e > 0.0 else { throw .num }
        let w = schedule.daysNC / e, c = 100.0 * coupon / f, g = 1.0 + yld / f
        guard g > 0.0 else { throw .num }

        let n = schedule.count, expN = Double(n - 1) + w
        var pvSum = 100.0 / pow(g, expN), weightedSum = expN * pvSum
        for k in 1...n {
            let expK = Double(k - 1) + w, cfPV = c / pow(g, expK)
            pvSum += cfPV; weightedSum += expK * cfPV
        }
        guard pvSum > 0.0 else { throw .num }
        return (weightedSum / pvSum) / f
    }

    private static func computeAccrint(
        issue: Int, firstInterest: Int, settlement: Int, rate: Double, par: Double,
        frequency: Int, basis: Int, calcMethodFromIssue: Bool, uses1904: Bool
    ) throws(ExcelError) -> Double {
        // A blank coupon date coerces to serial zero, whose day zero cannot anchor a schedule.
        if firstInterest == 0 && !uses1904 && basis == 0 {
            let days = try FixedIncomeDayCount.days360NASD(startSerial: issue, endSerial: settlement, uses1904: false)
            let result = par * rate * Double(days) / 360
            guard result.isFinite else { throw .num }
            return result
        }
        let fi = try FixedIncomeDayCount.civilFromSerial(firstInterest, uses1904: uses1904)
        let eom = FixedIncomeDayCount.isEndOfMonth(year: fi.year, month: fi.month, day: fi.day)
        let stepMonths = 12 / frequency

        func quasiDate(_ stepIndex: Int) throws(ExcelError) -> Int {
            if stepIndex == 0 { return firstInterest }
            let c = FixedIncomeDayCount.addMonths(
                year: fi.year, month: fi.month, day: fi.day,
                deltaMonths: stepIndex * stepMonths, forceEndOfMonth: eom
            )
            return try FixedIncomeDayCount.serialFromCivil(
                year: c.year, month: c.month, day: c.day, uses1904: uses1904
            )
        }

        // FALSE skips completed coupons, but keeps the issue stub and measures settlement
        // from one period before firstInterest. This can give a negative fraction.
        let referenceStart = try quasiDate(-1)
        let denominator: Double = switch basis {
        case 1: Double(firstInterest - referenceStart)
        case 3: 365 / Double(frequency)
        default: 360 / Double(frequency)
        }
        guard denominator > 0 else { throw .num }
        var k = -1, end = referenceStart
        if calcMethodFromIssue && settlement > firstInterest {
            let date = try FixedIncomeDayCount.civilFromSerial(settlement, uses1904: uses1904)
            k = ((date.year - fi.year) * 12 + date.month - fi.month) / stepMonths
            guard k <= 2400 else { throw .num }
            end = try quasiDate(k)
            if end >= settlement {
                k -= 1
                end = try quasiDate(k)
            }
        }
        let start = max(issue, end)
        let days: Int = switch basis {
        case 0: try FixedIncomeDayCount.days360NASD(startSerial: start, endSerial: settlement, uses1904: uses1904)
        case 4: try FixedIncomeDayCount.days360(startSerial: start, endSerial: settlement, european: true, uses1904: uses1904)
        default: settlement - start
        }
        var totalPeriods = Double(days) / denominator
        while end > issue {
            k -= 1
            guard k >= -2400 else { throw .num }
            let previous = try quasiDate(k)
            if previous >= issue {
                if calcMethodFromIssue { totalPeriods += 1 }
            } else {
                totalPeriods += try FixedIncomeDayCount.quasiPeriodFraction(
                    periodStart: previous, periodEnd: end, accrualStart: issue, accrualEnd: end,
                    frequency: frequency, basis: basis, uses1904: uses1904
                )
            }
            end = previous
        }
        let res = par * (rate / Double(frequency)) * totalPeriods
        guard res.isFinite else { throw .num }
        return res
    }
}
