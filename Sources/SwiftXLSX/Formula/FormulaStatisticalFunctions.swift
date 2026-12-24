import Foundation

// MARK: - Statistical, Order, Paired Regression and Core Distribution Functions

extension FormulaEvaluationEngine {
    mutating func evaluateStatisticalFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let aggVal = try evaluateAggregateStatFunction(name: name, arguments: arguments, context: context) {
            return aggVal
        }
        if let countVal = try evaluateCountOrCriteriaStatFunction(name: name, arguments: arguments, context: context) {
            return countVal
        }
        if let orderVal = try evaluateOrderOrPairedStatFunction(name: name, arguments: arguments, context: context) {
            return orderVal
        }
        return try evaluateCoreDistributionFunction(name: name, arguments: arguments, context: context)
    }

    // MARK: - Aggregate and Central Tendency Functions

    private mutating func evaluateAggregateStatFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if name == "MODE.MULT" {
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e):
                throw e
            case .success(let nums):
                let modes = Self.computeModesMulti(nums)
                guard !modes.isEmpty else { throw .na }
                return modes.count == 1 ? .scalar(.number(modes[0])) : .array(modes.map { [.number($0)] })
            }
        }

        guard let kernel = Self.aggregateStatKernel(for: name) else { return nil }
        guard !arguments.isEmpty else { throw .value }
        let includeAll = ["AVERAGEA", "MAXA", "MINA", "STDEVA", "STDEVPA", "VARA", "VARPA"].contains(name)
        switch collectAggregateNumbers(
            arguments: arguments,
            context: context,
            includeLogicalAndTextInRefs: includeAll, numericScalarsOnly: name == "MODE" || name == "MODE.SNGL"
        ) {
        case .failure(let e): throw e
        case .success(let nums): return .scalar(kernel(nums))
        }
    }

    private static func aggregateStatKernel(for name: String) -> (([Double]) -> ScalarValue)? {
        switch name {
        case "AVERAGE", "AVERAGEA":
            return { $0.isEmpty ? .error(.div0) : .number($0.reduce(0.0, +) / Double($0.count)) }
        case "MAX", "MAXA":
            return { .number($0.max() ?? 0.0) }
        case "MIN", "MINA":
            return { .number($0.min() ?? 0.0) }
        case "MEDIAN":
            return { computeMedian($0) }
        case "MODE", "MODE.SNGL":
            return { computeModeSingle($0) }
        case "STDEV", "STDEV.S", "STDEVA":
            return { computeVarianceOrStdev($0, sample: true, stdev: true) }
        case "STDEVP", "STDEV.P", "STDEVPA":
            return { computeVarianceOrStdev($0, sample: false, stdev: true) }
        case "VAR", "VAR.S", "VARA":
            return { computeVarianceOrStdev($0, sample: true, stdev: false) }
        case "VARP", "VAR.P", "VARPA":
            return { computeVarianceOrStdev($0, sample: false, stdev: false) }
        case "GEOMEAN":
            return computeGeoMean
        case "HARMEAN":
            return computeHarMean
        case "AVEDEV":
            return computeAveDev
        case "DEVSQ":
            return computeDevSq
        default:
            return nil
        }
    }

    private static func computeGeoMean(_ nums: [Double]) -> ScalarValue {
        guard !nums.isEmpty, nums.allSatisfy({ $0 > 0.0 }) else { return .error(.num) }
        return .number(exp(nums.reduce(0.0) { $0 + Foundation.log($1) } / Double(nums.count)))
    }

    private static func computeHarMean(_ nums: [Double]) -> ScalarValue {
        guard !nums.isEmpty, nums.allSatisfy({ $0 > 0.0 }) else { return .error(.num) }
        return .number(Double(nums.count) / nums.reduce(0.0) { $0 + 1.0 / $1 })
    }

    private static func computeAveDev(_ nums: [Double]) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let mean = nums.reduce(0.0, +) / Double(nums.count)
        return .number(nums.reduce(0.0) { $0 + abs($1 - mean) } / Double(nums.count))
    }

    private static func computeDevSq(_ nums: [Double]) -> ScalarValue {
        if nums.isEmpty { return .error(.num) }
        let mean = nums.reduce(0.0, +) / Double(nums.count)
        return .number(nums.reduce(0.0) { let d = $1 - mean; return $0 + d * d })
    }

    // MARK: - Count and Criteria Statistical Functions

    private mutating func evaluateCountOrCriteriaStatFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "AVERAGEIF":
            try requireArgs(arguments, 2...3)
            return try evalSumIfOrAverageIf(arguments: arguments, context: context, isAverage: true)
        case "AVERAGEIFS", "MAXIFS", "MINIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else { throw .value }
            let mode: MultiCriteriaMode = name == "AVERAGEIFS" ? .average : (name == "MAXIFS" ? .max : .min)
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: mode)
        case "COUNTIF":
            try requireArgs(arguments, 2)
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .count)
        case "COUNTIFS":
            guard arguments.count >= 2 && arguments.count % 2 == 0 else { throw .value }
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .count)
        case "COUNT":
            return try evalCountFunction(arguments: arguments, context: context)
        case "COUNTA":
            return try evalCountAFunction(arguments: arguments, context: context)
        case "COUNTBLANK":
            try requireArgs(arguments, 1)
            let grid = try makeCriteriaGrid(evaluateAST(arguments[0], context: context))
            return evalCountBlankGrid(grid)
        default:
            return nil
        }
    }

    private mutating func evalCountFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        var cnt = 0
        for arg in arguments {
            if arg == .omitted { cnt += 1; continue }
            switch evaluateAST(arg, context: context) {
            case .omitted:
                cnt += 1
            case .lambda:
                break
            case .scalar(let s):
                if s != .blank, case .success = coerceToNumber(s) { cnt += 1 }
            default:
                for s in collectAllScalars(arguments: [arg], context: context, clampToUsedBounds: true) {
                    if case .number = s { cnt += 1 } else if case .date = s { cnt += 1 }
                }
            }
        }
        return .scalar(.number(Double(cnt)))
    }

    private mutating func evalCountAFunction(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        var cnt = 0
        for arg in arguments {
            if arg == .omitted { cnt += 1; continue }
            if case .omitted = evaluateAST(arg, context: context) { cnt += 1; continue }
            let scalars = collectAllScalars(arguments: [arg], context: context, clampToUsedBounds: true)
            for s in scalars where s != .blank { cnt += 1 }
        }
        return .scalar(.number(Double(cnt)))
    }

    // MARK: - Order, Permutations and Paired Linear Regression Functions

    private mutating func evaluateOrderOrPairedStatFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "PERCENTILE", "PERCENTILE.INC", "PERCENTILE.EXC",
             "QUARTILE", "QUARTILE.INC", "QUARTILE.EXC",
             "LARGE", "SMALL":
            return try evalOrderQuantileFunction(name: name, arguments: arguments, context: context)
        case "RANK", "RANK.EQ", "RANK.AVG":
            return try evalRankFunction(name: name, arguments: arguments, context: context)
        case "PERMUT", "PERMUTATIONA":
            return try evalPermutationFunction(name: name, arguments: arguments, context: context)
        case "CORREL", "SLOPE", "INTERCEPT", "RSQ", "STEYX", "COVAR", "COVARIANCE.P", "COVARIANCE.S":
            return try evalPairedLinearStat(name: name, arguments: arguments, context: context)
        case "FORECAST", "FORECAST.LINEAR":
            return try evalForecastLinear(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalOrderQuantileFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
        case .failure(let e):
            throw e
        case .success(let nums):
            let exc = name.hasSuffix(".EXC")
            return try liftArgs([arguments[1]], arity: 1...1, context: context) { a throws(ExcelError) in
                let param = try a.num(0)
                if name == "LARGE" || name == "SMALL" {
                    return Self.computeLargeOrSmall(nums, kRaw: param, largest: name == "LARGE")
                }
                if name.hasPrefix("QUARTILE") {
                    return Self.computeQuartile(nums, quartRaw: param, exclusive: exc)
                }
                return Self.computePercentile(nums, k: param, exclusive: exc)
            }
        }
    }

    private mutating func evalRankFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let target = try argNumber(arguments, 0, context: context)
        let order = try argNumber(arguments, 2, default: 0.0, context: context)
        switch collectAggregateNumbers(arguments: [arguments[1]], context: context) {
        case .failure(let e):
            throw e
        case .success(let nums):
            guard !nums.isEmpty else { throw .na }
            let sorted = (order != 0.0) ? nums.sorted(by: <) : nums.sorted(by: >)
            let matches = sorted.enumerated().compactMap { i, v in
                Self.compareDoublesExcel(v, target) == .orderedSame ? (i + 1) : nil
            }
            guard let first = matches.first else { throw .na }
            let rank = name == "RANK.AVG"
                ? Double(matches.reduce(0, +)) / Double(matches.count)
                : Double(first)
            return .scalar(.number(rank))
        }
    }

    private mutating func evalPermutationFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let withRep = (name == "PERMUTATIONA")
        return try liftBinaryNumber(arguments, context: context) { nRaw, kRaw throws(ExcelError) in
            guard nRaw >= 0, kRaw >= 0,
                  nRaw < Double(Int32.max / 2), kRaw < Double(Int32.max / 2) else { throw .num }
            let n = Int(trunc(nRaw)), k = Int(trunc(kRaw))
            if withRep {
                let p = (n == 0 && k == 0) ? 1.0 : pow(Double(n), Double(k))
                guard p.isFinite else { throw .num }
                return p
            }
            guard k <= n else { throw .num }
            if k == 0 { return 1.0 }
            var prod = 1.0
            for idx in 0..<k {
                prod *= Double(n - idx)
                guard prod.isFinite else { throw .num }
            }
            return prod
        }
    }

    private mutating func evalPairedLinearStat(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let pairs = try extractPairedMatrixNumbers(
            arguments[0],
            arguments[1],
            requireSameShape: false,
            context: context.arrayContext
        )
        let minN = (name == "STEYX") ? 3 : (["COVAR", "COVARIANCE.P"].contains(name) ? 1 : 2)
        guard pairs.count >= minN else { throw .div0 }
        let n = Double(pairs.count)
        let meanY = pairs.reduce(0.0) { $0 + $1.0 } / n
        let meanX = pairs.reduce(0.0) { $0 + $1.1 } / n
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for (yv, xv) in pairs {
            let dx = xv - meanX, dy = yv - meanY
            sxx += dx * dx; syy += dy * dy; sxy += dx * dy
        }
        if name.hasPrefix("COVAR") {
            return .scalar(.number(sxy / (name == "COVARIANCE.S" ? (n - 1.0) : n)))
        }
        if name == "CORREL" || name == "RSQ" {
            let denom = sqrt(sxx * syy)
            guard denom > 0.0 else { throw .div0 }
            let r = max(-1.0, min(1.0, sxy / denom))
            return .scalar(.number(name == "RSQ" ? (r * r) : r))
        }
        guard sxx > 0.0 else { throw .div0 }
        let slope = sxy / sxx
        if name == "SLOPE" { return .scalar(.number(slope)) }
        if name == "INTERCEPT" { return .scalar(.number(meanY - slope * meanX)) }
        return .scalar(.number(sqrt(max(0.0, syy - (sxy * sxy) / sxx) / (n - 2.0))))
    }

    private mutating func evalForecastLinear(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3)
        let pairs = try extractPairedMatrixNumbers(
            arguments[1],
            arguments[2],
            requireSameShape: false,
            context: context.arrayContext
        )
        guard pairs.count >= 2 else { throw .div0 }
        let n = Double(pairs.count)
        let meanY = pairs.reduce(0.0) { $0 + $1.0 } / n
        let meanX = pairs.reduce(0.0) { $0 + $1.1 } / n
        var sxx = 0.0, sxy = 0.0
        for (yv, xv) in pairs {
            let dx = xv - meanX
            sxx += dx * dx; sxy += dx * (yv - meanY)
        }
        guard sxx > 0.0 else { throw .div0 }
        let slope = sxy / sxx, intercept = meanY - slope * meanX
        return try liftUnaryNumber([arguments[0]], context: context) { intercept + slope * $0 }
    }

    // MARK: - Core Normal, Exponential, Binomial and Poisson Distributions

    private mutating func evaluateCoreDistributionFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "NORM.S.DIST", "NORMSDIST":
            let isModern = (name == "NORM.S.DIST")
            let arity = isModern ? 2...2 : 1...1
            return try liftArgs(arguments, arity: arity, defaults: [1: .boolean(true)], context: context) { a throws(ExcelError) in
                let z = try a.num(0), cum = isModern ? try a.bool(1) : true
                return .number(cum ? SpecialMath.standardNormalCDF(z) : SpecialMath.standardNormalPDF(z))
            }
        case "NORM.S.INV", "NORMSINV":
            return try liftUnaryNumber(arguments, context: context) { p throws(ExcelError) in
                guard p > 0.0 && p < 1.0 else { throw .num }
                return SpecialMath.standardNormalInv(p)
            }
        case "NORM.DIST", "NORMDIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let x = try a.num(0), mean = try a.num(1), sd = try a.num(2), cum = try a.bool(3)
                guard sd > 0.0 else { throw .num }
                let z = (x - mean) / sd
                return .number(cum ? SpecialMath.standardNormalCDF(z) : (SpecialMath.standardNormalPDF(z) / sd))
            }
        case "NORM.INV", "NORMINV":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let p = try a.num(0), mean = try a.num(1), sd = try a.num(2)
                guard p > 0.0 && p < 1.0 && sd > 0.0 else { throw .num }
                return .number(mean + sd * SpecialMath.standardNormalInv(p))
            }
        case "CONFIDENCE.NORM", "CONFIDENCE":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let alpha = try a.num(0), sd = try a.num(1), n = trunc(try a.num(2))
                guard alpha > 0.0 && alpha < 1.0 && sd > 0.0 && n >= 1 else { throw .num }
                return .number(SpecialMath.standardNormalInv(1.0 - alpha / 2.0) * sd / sqrt(n))
            }
        case "EXPON.DIST", "EXPONDIST":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let x = try a.num(0), lambda = try a.num(1), cum = try a.bool(2)
                guard x >= 0.0 && lambda > 0.0 else { throw .num }
                return .number(cum ? (1.0 - exp(-lambda * x)) : (lambda * exp(-lambda * x)))
            }
        case "BINOM.DIST", "BINOMDIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                try Self.computeBinomDist(args: a)
            }
        case "POISSON.DIST", "POISSON":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                try Self.computePoissonDist(args: a)
            }
        default:
            return nil
        }
    }

    private static func computeBinomDist(args a: ScalarArgs) throws(ExcelError) -> ScalarValue {
        let s = try a.int(0), n = try a.int(1), p = try a.num(2), cum = try a.bool(3)
        guard s >= 0 && n >= s && p >= 0.0 && p <= 1.0 else { throw .num }
        if p == 0.0 { return .number(cum || s == 0 ? 1.0 : 0.0) }
        if p == 1.0 { return .number(s == n ? 1.0 : 0.0) }
        _ = try stepCount(Double(cum ? s : min(s, n - s)))
        let success = Foundation.log(p), failure = Foundation.log1p(-p)
        if !cum {
            let effK = min(s, n - s)
            var logC = 0.0
            for i in 0..<effK {
                logC += Foundation.log(Double(n - i))
                logC -= Foundation.log(Double(i + 1))
            }
            return .number(exp(logC + Double(s) * success + Double(n - s) * failure))
        }
        // Each term follows from the one before it.
        var logC = 0.0, sum = exp(Double(n) * failure)
        for k in 0..<s {
            logC += Foundation.log(Double(n - k))
            logC -= Foundation.log(Double(k + 1))
            let logPower: Double = Double(k + 1) * success + Double(n - k - 1) * failure
            sum += exp(logC + logPower)
        }
        return .number(min(1.0, sum))
    }

    private static func computePoissonDist(args a: ScalarArgs) throws(ExcelError) -> ScalarValue {
        let k = try a.int(0), mean = try a.num(1), cum = try a.bool(2)
        guard k >= 0 && mean >= 0.0 else { throw .num }
        if mean == 0.0 { return .number(cum || k == 0 ? 1.0 : 0.0) }
        _ = try stepCount(Double(k))
        let logMean = Foundation.log(mean)
        var logF = 0.0, term = exp(-mean), sum = term
        for x in 0..<k {
            logF += Foundation.log(Double(x + 1))
            guard cum || x + 1 == k else { continue }
            term = exp(Double(x + 1) * logMean - mean - logF)
            sum += term
        }
        return .number(cum ? min(1.0, sum) : term)
    }

    // MARK: - Order and Moment Helpers

    static func computeVarianceOrStdev(_ nums: [Double], sample: Bool, stdev: Bool) -> ScalarValue {
        guard nums.count >= (sample ? 2 : 1) else { return .error(.div0) }
        let mean = nums.reduce(0.0, +) / Double(nums.count)
        let sumSq = nums.reduce(0.0) { let d = $1 - mean; return $0 + d * d }
        let denom = Double(sample ? (nums.count - 1) : nums.count)
        let variance = sumSq / denom
        let res = stdev ? sqrt(variance) : variance
        return res.isFinite ? .number(res) : .error(.num)
    }

    static func computeMedian(_ nums: [Double]) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let s = nums.sorted(), mid = s.count / 2
        return .number(s.count % 2 == 1 ? s[mid] : ((s[mid - 1] + s[mid]) / 2.0))
    }

    static func computeModesMulti(_ nums: [Double]) -> [Double] {
        guard nums.count >= 2 else { return [] }
        var counts: [Double: Int] = [:]
        var firstSeen: [Double: Int] = [:]
        for (idx, v) in nums.enumerated() {
            counts[v, default: 0] += 1
            if firstSeen[v] == nil { firstSeen[v] = idx }
        }
        guard let maxCount = counts.values.max(), maxCount >= 2 else { return [] }
        return counts
            .compactMap { k, cnt -> (Int, Double)? in
                guard cnt == maxCount, let info = firstSeen[k] else { return nil }
                return (info, k)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    static func computeModeSingle(_ nums: [Double]) -> ScalarValue {
        computeModesMulti(nums).first.map(ScalarValue.number) ?? .error(.na)
    }

    static func computeLargeOrSmall(_ nums: [Double], kRaw: Double, largest: Bool) -> ScalarValue {
        guard kRaw >= 1, kRaw <= Double(nums.count) else { return .error(.num) }
        let k = Int(largest ? ceil(kRaw) : floor(kRaw))
        let sorted = largest ? nums.sorted(by: >) : nums.sorted(by: <)
        return .number(sorted[k - 1])
    }

    static func computePercentile(_ nums: [Double], k: Double, exclusive: Bool) -> ScalarValue {
        guard !nums.isEmpty else { return .error(.num) }
        let sorted = nums.sorted(), n = sorted.count
        if !exclusive {
            guard k >= 0.0 && k <= 1.0 else { return .error(.num) }
            if n == 1 { return .number(sorted[0]) }
            let pos = k * Double(n - 1), low = Int(floor(pos)), high = min(n - 1, low + 1)
            return .number(sorted[low] + (pos - Double(low)) * (sorted[high] - sorted[low]))
        }
        let minK = 1.0 / Double(n + 1), maxK = Double(n) / Double(n + 1)
        guard k >= minK - 1e-15 && k <= maxK + 1e-15 && k > 0.0 && k < 1.0 else {
            return .error(.num)
        }
        let pos = k * Double(n + 1) - 1.0, low = max(0, Int(floor(pos))), high = min(n - 1, low + 1)
        return .number(sorted[low] + max(0.0, pos - Double(low)) * (sorted[high] - sorted[low]))
    }

    static func computeQuartile(_ nums: [Double], quartRaw: Double, exclusive: Bool) -> ScalarValue {
        guard (0.0..<5.0).contains(quartRaw) else { return .error(.num) }
        let q = Int(trunc(quartRaw))
        let valid = exclusive
            ? (quartRaw >= 1.0 && (1...3).contains(q))
            : (quartRaw >= 0.0 && (0...4).contains(q))
        guard valid else { return .error(.num) }
        return computePercentile(nums, k: Double(q) * 0.25, exclusive: exclusive)
    }

    mutating func computeSubtotalOrAggregate(
        functionCode: Int,
        dataArgs: [FormulaAST],
        kParam: Double?,
        context: EvaluationContext,
        ignoreNestedSubtotal: Bool,
        excludedRows: ExcludedRows,
        ignoreErrors: Bool
    ) -> FormulaValue {
        if functionCode == 2 || functionCode == 3 {
            let scalars = collectAllScalars(
                arguments: dataArgs,
                context: context,
                clampToUsedBounds: true,
                ignoreNestedSubtotal: ignoreNestedSubtotal,
                excludedRows: excludedRows
            )
            var cnt = 0
            for s in scalars {
                if functionCode == 2 {
                    if case .number = s { cnt += 1 } else if case .date = s { cnt += 1 }
                } else {
                    if ignoreErrors, case .error = s { continue }
                    if s != .blank { cnt += 1 }
                }
            }
            return .scalar(.number(Double(cnt)))
        }
        switch collectAggregateNumbers(
            arguments: dataArgs,
            context: context,
            includeLogicalAndTextInRefs: false,
            ignoreNestedSubtotal: ignoreNestedSubtotal,
            excludedRows: excludedRows,
            ignoreErrors: ignoreErrors
        ) {
        case .failure(let e):
            return .scalar(.error(e))
        case .success(let nums):
            return .scalar(Self.evaluateSubtotalNumericCode(functionCode, nums: nums, kParam: kParam))
        }
    }

    private static func evaluateSubtotalNumericCode(
        _ functionCode: Int,
        nums: [Double],
        kParam: Double?
    ) -> ScalarValue {
        if let basic = evaluateSubtotalBasicCode(functionCode, nums: nums) {
            return basic
        }
        switch functionCode {
        case 12: return computeMedian(nums)
        case 13: return computeModeSingle(nums)
        case 14: return computeLargeOrSmall(nums, kRaw: kParam ?? 1.0, largest: true)
        case 15: return computeLargeOrSmall(nums, kRaw: kParam ?? 1.0, largest: false)
        case 16: return computePercentile(nums, k: kParam ?? 0.0, exclusive: false)
        case 17: return computeQuartile(nums, quartRaw: kParam ?? 0.0, exclusive: false)
        case 18: return computePercentile(nums, k: kParam ?? 0.0, exclusive: true)
        case 19: return computeQuartile(nums, quartRaw: kParam ?? 0.0, exclusive: true)
        default: return .error(.value)
        }
    }

    private static func evaluateSubtotalBasicCode(_ functionCode: Int, nums: [Double]) -> ScalarValue? {
        switch functionCode {
        case 1:
            if nums.isEmpty { return .error(.div0) }
            return .number(nums.reduce(0.0, +) / Double(nums.count))
        case 4:
            return .number(nums.max() ?? 0.0)
        case 5:
            return .number(nums.min() ?? 0.0)
        case 6:
            return .number(nums.isEmpty ? 0.0 : nums.reduce(1.0, *))
        case 7:
            return computeVarianceOrStdev(nums, sample: true, stdev: true)
        case 8:
            return computeVarianceOrStdev(nums, sample: false, stdev: true)
        case 9:
            return .number(nums.reduce(0.0, +))
        case 10:
            return computeVarianceOrStdev(nums, sample: true, stdev: false)
        case 11:
            return computeVarianceOrStdev(nums, sample: false, stdev: false)
        default:
            return nil
        }
    }
}
