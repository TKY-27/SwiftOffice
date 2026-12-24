import Foundation

// MARK: - Statistical Tests, and Functions That Excel 2010 Renamed

extension FormulaEvaluationEngine {
    /// The functions of today that do the same as one of Excel 2007, with its arguments in their order.
    static func renamedFunction(_ name: String, _ arguments: [FormulaAST]) throws(ExcelError) -> (name: String, arguments: [FormulaAST])? {
        func with(_ flag: Bool, at index: Int, _ counts: ClosedRange<Int>) throws(ExcelError) -> [FormulaAST] {
            guard counts.contains(arguments.count) else { throw .value }
            var result = arguments
            result.insert(.boolean(flag), at: index)
            return result
        }
        switch name {
        case "BETADIST": return ("BETA.DIST", try with(true, at: 3, 3...5))
        case "BETAINV": return ("BETA.INV", arguments)
        case "GAMMADIST": return ("GAMMA.DIST", arguments)
        case "GAMMAINV": return ("GAMMA.INV", arguments)
        case "HYPGEOMDIST": return ("HYPGEOM.DIST", try with(false, at: 4, 4...4))
        case "LOGINV": return ("LOGNORM.INV", arguments)
        case "LOGNORMDIST": return ("LOGNORM.DIST", try with(true, at: 3, 3...3))
        case "NEGBINOMDIST": return ("NEGBINOM.DIST", try with(false, at: 3, 3...3))
        default: return nil
        }
    }

    mutating func evaluateHypothesisTest(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "CHISQ.TEST", "CHITEST":
            try requireArgs(arguments, 2)
            return .scalar(.number(try chiSquareTest(arguments, context: context)))
        case "F.TEST", "FTEST":
            try requireArgs(arguments, 2)
            let (first, second) = (try sample(arguments[0], context: context), try sample(arguments[1], context: context))
            guard first.variance > 0, second.variance > 0 else { throw .div0 }
            let (d1, d2) = (first.count - 1, second.count - 1)
            let ratio = first.variance / second.variance
            let lower = try SpecialMath.incompleteBeta(x: d1 * ratio / (d1 * ratio + d2), a: d1 / 2, b: d2 / 2)
            let upper = try SpecialMath.incompleteBeta(x: d2 / (d1 * ratio + d2), a: d2 / 2, b: d1 / 2)
            return .scalar(.number(2 * min(lower, upper)))
        case "T.TEST", "TTEST":
            try requireArgs(arguments, 4)
            return .scalar(.number(try studentTest(arguments, context: context)))
        case "Z.TEST", "ZTEST":
            try requireArgs(arguments, 2...3)
            return .scalar(.number(try normalTest(arguments, context: context)))
        default:
            return nil
        }
    }

    private struct Sample {
        var count = 0.0
        var mean = 0.0
        /// Of a sample, so divided by one less than the count. 0 for a single number.
        var variance = 0.0

        init(_ numbers: [Double]) {
            guard !numbers.isEmpty else { return }
            count = Double(numbers.count)
            let mean = numbers.reduce(0, +) / count
            self.mean = mean
            guard numbers.count > 1 else { return }
            variance = numbers.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / (count - 1)
        }
    }

    private mutating func numbers(_ argument: FormulaAST, context: EvaluationContext) throws(ExcelError) -> [Double] {
        switch collectAggregateNumbers(arguments: [argument], context: context) {
        case .success(let numbers): return numbers
        case .failure(let error): throw error
        }
    }

    private mutating func sample(_ argument: FormulaAST, context: EvaluationContext) throws(ExcelError) -> Sample {
        let result = Sample(try numbers(argument, context: context))
        guard result.count > 1 else { throw .div0 }
        return result
    }

    private mutating func chiSquareTest(_ arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> Double {
        let shape = valueToMatrix(evaluateAST(arguments[0], context: context))
        let pairs = try extractPairedMatrixNumbers(arguments[0], arguments[1], requireSameShape: true, context: context)
        let (rows, columns) = (shape.count, shape[0].count)
        guard rows * columns > 1, !pairs.isEmpty else { throw .na }
        var sum = 0.0
        for (actual, expected) in pairs {
            guard expected != 0 else { throw .div0 }
            guard expected > 0 else { throw .num }
            sum += (actual - expected) * (actual - expected) / expected
        }
        let freedom = rows > 1 && columns > 1 ? (rows - 1) * (columns - 1) : rows * columns - 1
        return try SpecialMath.incompleteGammaQ(a: Double(freedom) / 2, x: sum / 2)
    }

    private mutating func studentTest(_ arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> Double {
        let tails = try argInt(arguments, 2, default: 0, context: context)
        let kind = try argInt(arguments, 3, default: 0, context: context)
        guard (1...2).contains(tails), (1...3).contains(kind) else { throw .num }
        let distance: Double
        let freedom: Double
        if kind == 1 {
            let pairs = try extractPairedMatrixNumbers(arguments[0], arguments[1], requireSameShape: false, context: context)
            let differences = Sample(pairs.map { $0.0 - $0.1 })
            guard differences.count > 1, differences.variance > 0 else { throw .div0 }
            distance = differences.mean / (differences.variance / differences.count).squareRoot()
            freedom = differences.count - 1
        } else {
            let (first, second) = (try sample(arguments[0], context: context), try sample(arguments[1], context: context))
            let (share1, share2) = (first.variance / first.count, second.variance / second.count)
            guard share1 + share2 > 0 else { throw .div0 }
            if kind == 2 {
                freedom = first.count + second.count - 2
                let pooled = ((first.count - 1) * first.variance + (second.count - 1) * second.variance) / freedom
                distance = (first.mean - second.mean) / (pooled * (1 / first.count + 1 / second.count)).squareRoot()
            } else {
                // Welch: the degrees of freedom are not a whole number, and Excel keeps the fraction.
                let spread = share1 * share1 / (first.count - 1) + share2 * share2 / (second.count - 1)
                freedom = (share1 + share2) * (share1 + share2) / spread
                distance = (first.mean - second.mean) / (share1 + share2).squareRoot()
            }
        }
        let bothTails = try SpecialMath.incompleteBeta(x: freedom / (freedom + distance * distance), a: freedom / 2, b: 0.5)
        return tails == 2 ? bothTails : bothTails / 2
    }

    private mutating func normalTest(_ arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> Double {
        let values = Sample(try numbers(arguments[0], context: context))
        guard values.count > 0 else { throw .na }
        let expected = try argNumber(arguments, 1, default: 0, context: context)
        let deviation: Double
        if arguments.count > 2, arguments[2] != .omitted {
            deviation = try argNumber(arguments, 2, default: 0, context: context)
            guard deviation > 0 else { throw .num }
        } else {
            deviation = values.variance.squareRoot()
            guard deviation > 0 else { throw .div0 }
        }
        return SpecialMath.stdNormalCDF((expected - values.mean) * values.count.squareRoot() / deviation)
    }
}

// MARK: - French Depreciation

extension FormulaEvaluationEngine {
    /// `AMORLINC` and `AMORDEGRC`: cost, purchase, end of the first period, salvage, period, rate and basis.
    static func frenchDepreciation(
        degressive: Bool, args a: ScalarArgs
    ) throws(ExcelError) -> ScalarValue {
        let cost = try a.num(0), purchase = floor(try a.date(1)), firstEnd = floor(try a.date(2)), salvage = try a.num(3)
        let period = trunc(try a.num(4)), rate = try a.num(5), basis = try a.int(6)
        guard cost > 0, salvage >= 0, salvage <= cost, purchase <= firstEnd, period >= 0, rate > 0,
              [0, 1, 3, 4].contains(basis) else { throw .num }
        let coefficient: Double
        if degressive {
            let life = 1 / rate
            // As documented: no assets with a life of less than 3 years, or between 4 and 5.
            guard life >= 3, !(life > 4 && life < 5) else { throw .num }
            coefficient = life <= 4 ? 1.5 : life <= 6 ? 2 : 2.5
        } else {
            coefficient = 1
        }
        let share = try FixedIncomeDayCount.yearFrac(
            startSerial: Int(purchase), endSerial: Int(firstEnd), basis: basis, uses1904: a.uses1904
        )
        // Without a part of a year at the beginning, the first period is a whole one.
        let first = min(cost - salvage, cost * rate * coefficient * (share == 0 ? 1 : share))
        if period == 0 { return .number(degressive ? first.rounded() : first) }
        if !degressive { return .number(max(0, min(cost * rate, cost - salvage - first - cost * rate * (period - 1)))) }

        // Half of the rest in the period before the last one, all of it in the last. Only the result is rounded.
        let last = (1 / rate).rounded(.up) - (share == 0 ? 2 : 1)
        guard period <= last else { return .number(0) }
        var (book, amount, index) = (cost - first, 0.0, 1.0)
        while index <= period, book > 0 {
            let part = index == last ? 1 : index == last - 1 ? 0.5 : rate * coefficient
            amount = book < salvage ? 0 : book * part
            book -= amount
            index += 1
        }
        return .number(index > period ? amount.rounded() : 0)
    }
}
