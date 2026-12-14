import Foundation

// MARK: - Maturity-Interest (`PRICEMAT`, `YIELDMAT`) & Odd-Coupon (`ODDL*`, `ODDF*`) Bond Suite

extension FormulaEvaluationEngine {
    private struct OddLastFactors: Sendable {
        let totalCouponPeriods: Double
        let remainingDiscountPeriods: Double
        let accruedPeriods: Double
    }

    private struct OddFirstSchedule: Sendable {
        let couponCount: Int
        let firstCouponPeriods: Double
        let discountExponent: Double
        let accruedPeriods: Double
    }

    mutating func evaluateOddOrMaturityBondFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let uses1904 = workbook.uses1904DateSystem
        switch name {
        case "PRICEMAT", "YIELDMAT":
            return try evalMaturityBondFunction(
                isYield: name == "YIELDMAT", arguments: arguments, uses1904: uses1904, context: context
            )
        case "ODDLPRICE", "ODDLYIELD":
            return try evalOddLastBondFunction(
                isYield: name == "ODDLYIELD", arguments: arguments, uses1904: uses1904, context: context
            )
        case "ODDFPRICE", "ODDFYIELD":
            return try evalOddFirstBondFunction(
                isYield: name == "ODDFYIELD", arguments: arguments, uses1904: uses1904, context: context
            )
        default:
            return nil
        }
    }

    // MARK: - `PRICEMAT` & `YIELDMAT`

    private mutating func evalMaturityBondFunction(
        isYield: Bool,
        arguments: [FormulaAST],
        uses1904: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(arguments, arity: 5...6, defaults: [5: .number(0)], context: context) { a throws(ExcelError) in
            let settlement = Int(floor(try a.date(0)))
            let maturity = Int(floor(try a.date(1)))
            let issue = Int(floor(try a.date(2)))
            let rate = try a.num(3)
            let fifth = try a.num(4)
            let basis = try a.int(5)

            guard issue >= 0, issue <= settlement, settlement < maturity,
                  rate >= 0.0, (0...4).contains(basis) else {
                throw .num
            }
            if isYield {
                guard fifth > 0.0 else { throw .num }
            } else {
                guard fifth >= 0.0 else { throw .num }
            }

            let (fDIM, fA, fDSM) = try Self.maturityBondYearFractions(
                issue: issue, settlement: settlement, maturity: maturity, basis: basis, uses1904: uses1904
            )
            guard fDSM > 0.0 else { throw .num }

            let redemptionWithInterest = 100.0 + fDIM * rate * 100.0
            let accrued = fA * rate * 100.0
            if !isYield {
                let denom = 1.0 + fDSM * fifth
                guard denom > 0.0 else { throw .num }
                let price = redemptionWithInterest / denom - accrued
                guard price.isFinite else { throw .num }
                return .number(price)
            }
            let dirtyPrice = fifth + accrued
            guard dirtyPrice > 0.0 else { throw .num }
            let yld = ((redemptionWithInterest / dirtyPrice) - 1.0) / fDSM
            guard yld.isFinite else { throw .num }
            return .number(yld)
        }
    }

    private static func maturityBondYearFractions(
        issue: Int,
        settlement: Int,
        maturity: Int,
        basis: Int,
        uses1904: Bool
    ) throws(ExcelError) -> (fDIM: Double, fA: Double, fDSM: Double) {
        switch basis {
        case 0:
            let dim = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: maturity, european: false, uses1904: uses1904, preserveEndFebRule: false
            ))
            let acc = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: settlement, european: false, uses1904: uses1904, preserveEndFebRule: false
            ))
            return (dim / 360.0, acc / 360.0, (dim - acc) / 360.0)
        case 1:
            let yfDIM = try FixedIncomeDayCount.yearFrac(
                startSerial: issue, endSerial: maturity, basis: 1, uses1904: uses1904
            )
            let dimActual = Double(maturity - issue)
            guard yfDIM > 0.0, dimActual > 0.0 else { throw .num }
            let annualBasis = dimActual / yfDIM
            let fA = Double(settlement - issue) / annualBasis
            let fDSM = Double(maturity - settlement) / annualBasis
            return (yfDIM, fA, fDSM)
        case 2:
            let dim = Double(maturity - issue)
            let acc = Double(settlement - issue)
            return (dim / 360.0, acc / 360.0, Double(maturity - settlement) / 360.0)
        case 3:
            let dim = Double(maturity - issue)
            let acc = Double(settlement - issue)
            return (dim / 365.0, acc / 365.0, Double(maturity - settlement) / 365.0)
        default:
            let dim = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: maturity, european: true, uses1904: uses1904
            ))
            let acc = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: settlement, european: true, uses1904: uses1904
            ))
            return (dim / 360.0, acc / 360.0, (dim - acc) / 360.0)
        }
    }

    // MARK: - `ODDLPRICE` & `ODDLYIELD`

    private mutating func evalOddLastBondFunction(
        isYield: Bool,
        arguments: [FormulaAST],
        uses1904: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(arguments, arity: 7...8, defaults: [7: .number(0)], context: context) { a throws(ExcelError) in
            let settlement = Int(floor(try a.date(0)))
            let maturity = Int(floor(try a.date(1)))
            let lastInterest = Int(floor(try a.date(2)))
            let rate = try a.num(3)
            let fifth = try a.num(4)
            let redemption = try a.num(5)
            let frequency = try a.int(6)
            let basis = try a.int(7)

            guard lastInterest >= 0, lastInterest < settlement, settlement < maturity,
                  rate >= 0.0, redemption > 0.0,
                  frequency == 1 || frequency == 2 || frequency == 4,
                  (0...4).contains(basis) else {
                throw .num
            }
            if isYield {
                guard fifth > 0.0 else { throw .num }
            } else {
                guard fifth >= 0.0 else { throw .num }
            }

            let factors = try Self.computeOddLastFactors(
                lastInterest: lastInterest, settlement: settlement, maturity: maturity,
                frequency: frequency, basis: basis, uses1904: uses1904
            )
            guard factors.remainingDiscountPeriods > 0.0 else { throw .num }

            let freqD = Double(frequency)
            let couponPerPeriod = 100.0 * rate / freqD
            let terminalPayoff = redemption + factors.totalCouponPeriods * couponPerPeriod
            let accrued = factors.accruedPeriods * couponPerPeriod

            if !isYield {
                let denom = 1.0 + factors.remainingDiscountPeriods * (fifth / freqD)
                guard denom > 0.0 else { throw .num }
                let price = (terminalPayoff / denom) - accrued
                guard price.isFinite else { throw .num }
                return .number(price)
            }
            let dirtyPrice = fifth + accrued
            guard dirtyPrice > 0.0 else { throw .num }
            let yld = ((terminalPayoff / dirtyPrice) - 1.0) * (freqD / factors.remainingDiscountPeriods)
            guard yld.isFinite else { throw .num }
            return .number(yld)
        }
    }

    private static func computeOddLastFactors(
        lastInterest: Int,
        settlement: Int,
        maturity: Int,
        frequency: Int,
        basis: Int,
        uses1904: Bool
    ) throws(ExcelError) -> OddLastFactors {
        let liCivil = try FixedIncomeDayCount.civilFromSerial(lastInterest, uses1904: uses1904)
        let eom = FixedIncomeDayCount.isEndOfMonth(year: liCivil.year, month: liCivil.month, day: liCivil.day)
        let stepMonths = 12 / frequency

        var x1 = 0.0
        var x2 = 0.0
        var x3 = 0.0
        var k = 0
        var qStart = lastInterest

        while qStart < maturity {
            k += 1
            if k > 2400 { throw .num }
            let nextCivil = FixedIncomeDayCount.addMonths(
                year: liCivil.year, month: liCivil.month, day: liCivil.day,
                deltaMonths: k * stepMonths, forceEndOfMonth: eom
            )
            let qEnd = try FixedIncomeDayCount.serialFromCivil(
                year: nextCivil.year, month: nextCivil.month, day: nextCivil.day, uses1904: uses1904
            )
            x1 += try FixedIncomeDayCount.quasiPeriodFraction(
                periodStart: qStart, periodEnd: qEnd, accrualStart: lastInterest, accrualEnd: maturity,
                frequency: frequency, basis: basis, uses1904: uses1904
            )
            x2 += try FixedIncomeDayCount.quasiPeriodFraction(
                periodStart: qStart, periodEnd: qEnd, accrualStart: settlement, accrualEnd: maturity,
                frequency: frequency, basis: basis, uses1904: uses1904
            )
            x3 += try FixedIncomeDayCount.quasiPeriodFraction(
                periodStart: qStart, periodEnd: qEnd, accrualStart: lastInterest, accrualEnd: settlement,
                frequency: frequency, basis: basis, uses1904: uses1904
            )
            qStart = qEnd
        }

        return OddLastFactors(totalCouponPeriods: x1, remainingDiscountPeriods: x2, accruedPeriods: x3)
    }

    // MARK: - `ODDFPRICE` & `ODDFYIELD`

    private mutating func evalOddFirstBondFunction(
        isYield: Bool,
        arguments: [FormulaAST],
        uses1904: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftArgs(arguments, arity: 8...9, defaults: [8: .number(0)], context: context) { a throws(ExcelError) in
            let settlement = Int(floor(try a.date(0)))
            let maturity = Int(floor(try a.date(1)))
            let issue = Int(floor(try a.date(2)))
            let firstCoupon = Int(floor(try a.date(3)))
            let rate = try a.num(4)
            let fifth = try a.num(5)
            let redemption = try a.num(6)
            let frequency = try a.int(7)
            let basis = try a.int(8)

            guard issue >= 0, issue <= settlement, settlement < firstCoupon, firstCoupon < maturity,
                  rate >= 0.0, redemption > 0.0,
                  frequency == 1 || frequency == 2 || frequency == 4,
                  (0...4).contains(basis) else {
                throw .num
            }
            if isYield {
                guard fifth > 0.0 else { throw .num }
            } else {
                guard fifth >= 0.0 else { throw .num }
            }

            let sched = try Self.buildOddFirstSchedule(
                issue: issue, settlement: settlement, firstCoupon: firstCoupon, maturity: maturity,
                frequency: frequency, basis: basis, uses1904: uses1904
            )

            if !isYield {
                let price = try Self.oddFirstCleanPrice(
                    schedule: sched, rate: rate, yld: fifth, redemption: redemption, frequency: frequency
                )
                return .number(price)
            }
            let yld = try Self.solveOddFirstYield(
                schedule: sched, rate: rate, cleanPrice: fifth, redemption: redemption, frequency: frequency
            )
            return .number(yld)
        }
    }

    private static func buildOddFirstSchedule(
        issue: Int,
        settlement: Int,
        firstCoupon: Int,
        maturity: Int,
        frequency: Int,
        basis: Int,
        uses1904: Bool
    ) throws(ExcelError) -> OddFirstSchedule {
        let fcCivil = try FixedIncomeDayCount.civilFromSerial(firstCoupon, uses1904: uses1904)
        let matCivil = try FixedIncomeDayCount.civilFromSerial(maturity, uses1904: uses1904)
        let fcEOM = FixedIncomeDayCount.isEndOfMonth(year: fcCivil.year, month: fcCivil.month, day: fcCivil.day)
        let matEOM = FixedIncomeDayCount.isEndOfMonth(year: matCivil.year, month: matCivil.month, day: matCivil.day)
        let stepMonths = 12 / frequency

        let (regularAfterFirst, useEOM) = try countAlignedCouponsAfterFirst(
            fcCivil: fcCivil, firstCoupon: firstCoupon, maturity: maturity,
            stepMonths: stepMonths, fcEOM: fcEOM, matEOM: matEOM, uses1904: uses1904
        )
        let totalCoupons = 1 + regularAfterFirst

        let prev1Civil = FixedIncomeDayCount.addMonths(
            year: fcCivil.year, month: fcCivil.month, day: fcCivil.day,
            deltaMonths: -stepMonths, forceEndOfMonth: useEOM
        )
        let qPrev1 = try FixedIncomeDayCount.serialFromCivil(
            year: prev1Civil.year, month: prev1Civil.month, day: prev1Civil.day, uses1904: uses1904
        )

        if issue >= qPrev1 {
            return try buildShortOddFirstSchedule(
                issue: issue, settlement: settlement, firstCoupon: firstCoupon, qPrev1: qPrev1,
                totalCoupons: totalCoupons, frequency: frequency, basis: basis, uses1904: uses1904
            )
        }
        return try buildLongOddFirstSchedule(
            fcCivil: fcCivil, issue: issue, settlement: settlement, firstCoupon: firstCoupon,
            totalCoupons: totalCoupons, stepMonths: stepMonths, forceEOM: useEOM,
            frequency: frequency, basis: basis, uses1904: uses1904
        )
    }

    private static func countAlignedCouponsAfterFirst(
        fcCivil: FixedIncomeDayCount.CivilTuple,
        firstCoupon: Int,
        maturity: Int,
        stepMonths: Int,
        fcEOM: Bool,
        matEOM: Bool,
        uses1904: Bool
    ) throws(ExcelError) -> (count: Int, forceEOM: Bool) {
        let candidates = fcEOM == matEOM ? [fcEOM] : [fcEOM, matEOM]
        for eomFlag in candidates {
            var nReg = 0
            var cur = firstCoupon
            while cur < maturity {
                nReg += 1
                if nReg > 2400 { break }
                let nextC = FixedIncomeDayCount.addMonths(
                    year: fcCivil.year, month: fcCivil.month, day: fcCivil.day,
                    deltaMonths: nReg * stepMonths, forceEndOfMonth: eomFlag
                )
                cur = try FixedIncomeDayCount.serialFromCivil(
                    year: nextC.year, month: nextC.month, day: nextC.day, uses1904: uses1904
                )
            }
            if cur == maturity {
                return (nReg, eomFlag)
            }
        }
        throw .num
    }

    private static func buildShortOddFirstSchedule(
        issue: Int,
        settlement: Int,
        firstCoupon: Int,
        qPrev1: Int,
        totalCoupons: Int,
        frequency: Int,
        basis: Int,
        uses1904: Bool
    ) throws(ExcelError) -> OddFirstSchedule {
        let e: Double
        let dfc: Double
        let a: Double
        let dsc: Double

        switch basis {
        case 0:
            e = 360.0 / Double(frequency)
            dfc = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: firstCoupon, european: false, uses1904: uses1904, preserveEndFebRule: false
            ))
            a = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: settlement, european: false, uses1904: uses1904, preserveEndFebRule: false
            ))
            dsc = Double(try FixedIncomeDayCount.days360(
                startSerial: settlement, endSerial: firstCoupon, european: false, uses1904: uses1904, preserveEndFebRule: false
            ))
        case 1:
            e = Double(firstCoupon - qPrev1)
            dfc = Double(firstCoupon - issue)
            a = Double(settlement - issue)
            dsc = Double(firstCoupon - settlement)
        case 2:
            e = 360.0 / Double(frequency)
            dfc = Double(firstCoupon - issue)
            a = Double(settlement - issue)
            dsc = Double(firstCoupon - settlement)
        case 3:
            e = 365.0 / Double(frequency)
            dfc = Double(firstCoupon - issue)
            a = Double(settlement - issue)
            dsc = Double(firstCoupon - settlement)
        default:
            e = 360.0 / Double(frequency)
            dfc = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: firstCoupon, european: true, uses1904: uses1904
            ))
            a = Double(try FixedIncomeDayCount.days360(
                startSerial: issue, endSerial: settlement, european: true, uses1904: uses1904
            ))
            dsc = Double(try FixedIncomeDayCount.days360(
                startSerial: settlement, endSerial: firstCoupon, european: true, uses1904: uses1904
            ))
        }

        guard e > 0.0, dsc > 0.0 else { throw .num }
        return OddFirstSchedule(
            couponCount: totalCoupons,
            firstCouponPeriods: dfc / e,
            discountExponent: dsc / e,
            accruedPeriods: a / e
        )
    }

    private static func buildLongOddFirstSchedule(
        fcCivil: FixedIncomeDayCount.CivilTuple,
        issue: Int,
        settlement: Int,
        firstCoupon: Int,
        totalCoupons: Int,
        stepMonths: Int,
        forceEOM: Bool,
        frequency: Int,
        basis: Int,
        uses1904: Bool
    ) throws(ExcelError) -> OddFirstSchedule {
        var x1 = 0.0
        var x3 = 0.0
        var yExp = 0.0
        var j = 0
        var qEnd = firstCoupon

        while qEnd > issue {
            j += 1
            if j > 2400 { throw .num }
            let prevC = FixedIncomeDayCount.addMonths(
                year: fcCivil.year, month: fcCivil.month, day: fcCivil.day,
                deltaMonths: -j * stepMonths, forceEndOfMonth: forceEOM
            )
            let qStart = try FixedIncomeDayCount.serialFromCivil(
                year: prevC.year, month: prevC.month, day: prevC.day, uses1904: uses1904
            )
            x1 += try FixedIncomeDayCount.quasiPeriodFraction(
                periodStart: qStart, periodEnd: qEnd, accrualStart: issue, accrualEnd: firstCoupon,
                frequency: frequency, basis: basis, uses1904: uses1904
            )
            x3 += try FixedIncomeDayCount.quasiPeriodFraction(
                periodStart: qStart, periodEnd: qEnd, accrualStart: issue, accrualEnd: settlement,
                frequency: frequency, basis: basis, uses1904: uses1904
            )
            if qEnd > settlement {
                if qStart >= settlement {
                    yExp += 1.0
                } else {
                    yExp += try FixedIncomeDayCount.quasiPeriodFraction(
                        periodStart: qStart, periodEnd: qEnd, accrualStart: settlement, accrualEnd: qEnd,
                        frequency: frequency, basis: basis, uses1904: uses1904
                    )
                }
            }
            qEnd = qStart
        }

        guard yExp > 0.0 else { throw .num }
        return OddFirstSchedule(
            couponCount: totalCoupons,
            firstCouponPeriods: x1,
            discountExponent: yExp,
            accruedPeriods: x3
        )
    }

    private static func oddFirstDirtyPVAndDerivative(
        schedule: OddFirstSchedule,
        rate: Double,
        yld: Double,
        redemption: Double,
        frequency: Int
    ) -> (pv: Double, dpv: Double)? {
        let f = Double(frequency)
        let g = 1.0 + yld / f
        guard g > 0.0 else { return nil }
        let c = 100.0 * rate / f
        let w = schedule.discountExponent
        let n = schedule.couponCount

        let expN = Double(n - 1) + w
        var pv = redemption / pow(g, expN)
        var dpv = -(expN / f) * redemption / pow(g, expN + 1.0)

        let firstCF = c * schedule.firstCouponPeriods
        let firstTerm = firstCF / pow(g, w)
        pv += firstTerm
        dpv -= (w / f) * firstTerm / g

        if n >= 2 {
            for k in 2...n {
                let expK = Double(k - 1) + w
                let term = c / pow(g, expK)
                pv += term
                dpv -= (expK / f) * term / g
            }
        }
        return pv.isFinite && dpv.isFinite ? (pv, dpv) : nil
    }

    private static func oddFirstCleanPrice(
        schedule: OddFirstSchedule,
        rate: Double,
        yld: Double,
        redemption: Double,
        frequency: Int
    ) throws(ExcelError) -> Double {
        guard let (pv, _) = oddFirstDirtyPVAndDerivative(
            schedule: schedule, rate: rate, yld: yld, redemption: redemption, frequency: frequency
        ) else {
            throw .num
        }
        let accrued = (100.0 * rate / Double(frequency)) * schedule.accruedPeriods
        let clean = pv - accrued
        guard clean.isFinite else { throw .num }
        return clean
    }

    private static func solveOddFirstYield(
        schedule: OddFirstSchedule,
        rate: Double,
        cleanPrice: Double,
        redemption: Double,
        frequency: Int
    ) throws(ExcelError) -> Double {
        let f = Double(frequency)
        let accrued = (100.0 * rate / f) * schedule.accruedPeriods
        let dirtyTarget = cleanPrice + accrued
        let guess = max(0.0001, rate > 0.0 ? rate : 0.05)

        guard let root = solveRoot1D(
            initialGuess: guess,
            minBound: -f + 1e-8,
            maxBound: 1e4,
            scale: max(dirtyTarget, redemption),
            f: { y in
                guard let (pv, dpv) = oddFirstDirtyPVAndDerivative(
                    schedule: schedule, rate: rate, yld: y, redemption: redemption, frequency: frequency
                ) else {
                    return nil
                }
                return (pv - dirtyTarget, dpv)
            }
        ) else {
            throw .num
        }
        return root
    }
}
