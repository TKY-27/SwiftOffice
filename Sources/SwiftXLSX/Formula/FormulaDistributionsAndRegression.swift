import Foundation

// MARK: - Probability Distributions, Higher Moments and Householder QR OLS Regression

private struct OLSFitResult: Sendable {
    let slopes: [Double], intercept: Double, slopeSEs: [Double], interceptSE: Double?
    let rSquared: Double, seY: Double?, fStat: Double?, degFreedom: Int, ssReg: Double, ssResid: Double
    /// The means that the predictors were measured from, and the prediction for these.
    let xMeans: [Double], center: Double

    /// Exact also where `intercept` and the products of large predictors would cancel.
    func prediction(_ xRow: [Double]) -> Double {
        var result: Double = center
        for (index, slope) in slopes.enumerated() { result += slope * (xRow[index] - xMeans[index]) }
        return result
    }
}

private struct OLSInputData: Sendable {
    let yVec: [Double], xRows: [[Double]], numObs: Int, numPreds: Int, rowOriented: Bool, rectGrid: Bool
}

extension FormulaEvaluationEngine {
    mutating func evaluateSpecialDistributionOrStatFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let renamed = try Self.renamedFunction(name, arguments) {
            return try evaluateDistributionOrSpecialMath(name: renamed.name, arguments: renamed.arguments, context: context)
        }
        if let dist = try evaluateDistributionOrSpecialMath(name: name, arguments: arguments, context: context) {
            return dist
        }
        if let test = try evaluateHypothesisTest(name: name, arguments: arguments, context: context.arrayContext) {
            return test
        }
        return try evaluateStatsOrRegression(name: name, arguments: arguments, context: context)
    }

    // MARK: - Probability Distributions

    private mutating func evaluateDistributionOrSpecialMath(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "GAMMA":
            return try liftUnaryNumber(arguments, context: context) { v throws(ExcelError) in
                try SpecialMath.gamma(v)
            }
        case "GAMMALN", "GAMMALN.PRECISE":
            return try liftUnaryNumber(arguments, context: context) { v throws(ExcelError) in
                try SpecialMath.logGamma(v)
            }
        case "GAUSS":
            return try liftUnaryNumber(arguments, context: context) { 0.5 * SpecialMath.erf($0 / 2.0.squareRoot()) }
        case "PHI":
            return try liftUnaryNumber(arguments, context: context) { SpecialMath.stdNormalPDF($0) }
        case "FISHER":
            return try liftUnaryNumber(arguments, context: context) { v throws(ExcelError) in
                guard v.isFinite, v > -1.0, v < 1.0 else { throw .num }
                return Foundation.atanh(v)
            }
        case "FISHERINV":
            return try liftUnaryNumber(arguments, context: context) { Foundation.tanh($0) }
        case "STANDARDIZE":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let x = try a.num(0), m = try a.num(1), sd = try a.num(2)
                guard sd > 0.0 else { throw .num }
                return .number((x - m) / sd)
            }
        case "CHISQ.DIST", "CHISQ.DIST.RT", "CHISQ", "CHIDIST", "CHISQ.INV", "CHISQ.INV.RT", "CHIINV":
            return try evalChiSquareFamily(name: name, arguments: arguments, context: context)
        case "BETA.DIST", "BETA.INV":
            return try evalBetaFamily(name: name, arguments: arguments, context: context)
        case "T.DIST", "T.DIST.2T", "T.DIST.RT", "TDIST", "T.INV", "T.INV.2T", "TINV", "CONFIDENCE.T":
            return try evalStudentTFamily(name: name, arguments: arguments, context: context)
        case "F.DIST", "F.DIST.RT", "FDIST", "F.INV", "F.INV.RT", "FINV":
            return try evalFisherFFamily(name: name, arguments: arguments, context: context)
        case "WEIBULL.DIST", "WEIBULL", "LOGNORM.DIST", "LOGNORM.INV", "GAMMA.DIST", "GAMMA.INV":
            return try evalContinuousDistributions(name: name, arguments: arguments, context: context)
        case "HYPGEOM.DIST", "NEGBINOM.DIST", "BINOM.INV", "CRITBINOM", "BINOM.DIST.RANGE":
            return try evalDiscreteDistributions(name: name, arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalChiSquareFamily(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "CHISQ.DIST":
            return try liftArgs(arguments, arity: 3...3, context: context) { (a: ScalarArgs) throws(ExcelError) -> ScalarValue in
                try Self.evalChiSquareDist(args: a)
            }
        case "CHISQ.DIST.RT", "CHISQ", "CHIDIST":
            return try liftBinaryNumber(arguments, context: context) { val, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard val >= 0.0, deg >= 1.0, deg <= 1.0e10 else { throw .num }
                return try SpecialMath.incompleteGammaQ(a: 0.5 * deg, x: 0.5 * val)
            }
        case "CHISQ.INV":
            return try liftBinaryNumber(arguments, context: context) { prob, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard prob >= 0.0, prob < 1.0, deg >= 1.0, deg <= 1.0e10 else { throw .num }
                return try SpecialMath.inverseChiSquareP(p: prob, df: deg)
            }
        default:
            return try liftBinaryNumber(arguments, context: context) { tailProb, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard tailProb > 0.0, tailProb <= 1.0, deg >= 1.0, deg <= 1.0e10 else { throw .num }
                if tailProb == 1.0 { return 0.0 }
                return 2.0 * (try SpecialMath.inverseIncompleteGamma(p: 1.0 - tailProb, q: tailProb, a: 0.5 * deg))
            }
        }
    }

    // Kept out of the `liftArgs` closure: Swift 6.0 on x86_64 Linux (extra `Float80` overloads of
    // `log`/`exp`/`trunc`) exceeds the solver budget when this chain is inferred inside the closure.
    private static func evalChiSquareDist(args a: ScalarArgs) throws(ExcelError) -> ScalarValue {
        let val: Double = try a.num(0)
        let deg: Double = Foundation.trunc(try a.num(1))
        let cum: Bool = try a.bool(2)
        guard val >= 0.0, deg >= 1.0, deg <= 1.0e10 else { throw .num }
        let halfDf: Double = 0.5 * deg
        if cum { return .number(try SpecialMath.incompleteGammaP(a: halfDf, x: 0.5 * val)) }
        if val == 0.0 {
            if deg < 2.0 { throw .num }
            return .number(deg == 2.0 ? 0.5 : 0.0)
        }
        let lg: Double = try SpecialMath.logGamma(halfDf)
        let logVal: Double = Foundation.log(val), log2: Double = Foundation.log(2.0)
        let logPdf: Double = (halfDf - 1.0) * logVal - 0.5 * val - halfDf * log2 - lg
        return .number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf))
    }

    private mutating func evalBetaFamily(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        if name == "BETA.DIST" {
            let opt45: [Int: ScalarValue] = [4: .number(0.0), 5: .number(1.0)]
            return try liftArgs(arguments, arity: 4...6, defaults: opt45, context: context) { a throws(ExcelError) in
                let val = try a.num(0), alpha = try a.num(1), beta = try a.num(2), cum = try a.bool(3)
                let lowA = try a.num(4), highB = try a.num(5)
                guard alpha > 0.0, beta > 0.0, lowA < highB, val >= lowA, val <= highB else { throw .num }
                let width = highB - lowA, unitX = (val - lowA) / width
                if cum { return .number(try SpecialMath.incompleteBeta(x: unitX, a: alpha, b: beta)) }
                // Excel checks singularities before rescaling x to the supplied interval.
                if (val == 0 && alpha <= 1) || (val == 1 && beta <= 1) { throw .num }
                if unitX == 0 || unitX == 1 { return .number(0) }
                let kernel = try SpecialMath.logBetaKernel(x: unitX, y: 1 - unitX, a: alpha, b: beta)
                let logPdf = kernel - Foundation.log(unitX) - Foundation.log1p(-unitX) - Foundation.log(width)
                return .number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf))
            }
        }
        let opt34: [Int: ScalarValue] = [3: .number(0.0), 4: .number(1.0)]
        return try liftArgs(arguments, arity: 3...5, defaults: opt34, context: context) { a throws(ExcelError) in
            let prob = try a.num(0), alpha = try a.num(1), beta = try a.num(2)
            let lowA = try a.num(3), highB = try a.num(4)
            guard prob > 0.0, prob <= 1.0, alpha > 0.0, beta > 0.0, lowA < highB else { throw .num }
            let unitInv = try SpecialMath.inverseIncompleteBeta(p: prob, a: alpha, b: beta).x
            return .number(lowA + (highB - lowA) * unitInv)
        }
    }

    private mutating func evalStudentTFamily(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "T.DIST":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let val = try a.num(0), deg = Foundation.trunc(try a.num(1)), cum = try a.bool(2)
                guard deg >= 1.0 else { throw .num }
                if !cum {
                    let logScale = try SpecialMath.logBeta(0.5, 0.5 * deg) + 0.5 * Foundation.log(deg)
                    let logPdf = -logScale
                        - 0.5 * (deg + 1.0) * Foundation.log1p((val * val) / deg)
                    return .number(Foundation.exp(logPdf))
                }
                let ib = try SpecialMath.studentTProbability(val, degrees: deg)
                return .number(val >= 0.0 ? (1.0 - 0.5 * ib) : (0.5 * ib))
            }
        case "T.DIST.2T":
            return try liftBinaryNumber(arguments, context: context) { val, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard val >= 0.0, deg >= 1.0 else { throw .num }
                return try SpecialMath.studentTProbability(val, degrees: deg)
            }
        case "T.DIST.RT":
            return try liftBinaryNumber(arguments, context: context) { val, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard deg >= 1.0 else { throw .num }
                let ib = try SpecialMath.studentTProbability(val, degrees: deg)
                return val >= 0.0 ? (0.5 * ib) : (1.0 - 0.5 * ib)
            }
        case "TDIST":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let val = try a.num(0), deg = Foundation.trunc(try a.num(1)), tails = Foundation.trunc(try a.num(2))
                guard val >= 0.0, deg >= 1.0, tails == 1.0 || tails == 2.0 else { throw .num }
                let ib = try SpecialMath.studentTProbability(val, degrees: deg)
                return .number(tails == 1.0 ? 0.5 * ib : ib)
            }
        case "T.INV":
            return try liftBinaryNumber(arguments, context: context) { prob, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard prob > 0.0, prob < 1.0, deg >= 1.0 else { throw .num }
                if prob == 0.5 { return 0.0 }
                let mag = try Self.studentTQuantileTwoTail(prob2T: 2.0 * min(prob, 1.0 - prob), deg: deg)
                return prob < 0.5 ? -mag : mag
            }
        case "T.INV.2T", "TINV":
            return try liftBinaryNumber(arguments, context: context) { prob, degRaw throws(ExcelError) in
                let deg = Foundation.trunc(degRaw)
                guard prob > 0.0, prob <= 1.0, deg >= 1.0 else { throw .num }
                return try Self.studentTQuantileTwoTail(prob2T: prob, deg: deg)
            }
        default: // CONFIDENCE.T
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let alpha = try a.num(0), stdDev = try a.num(1), size = Foundation.trunc(try a.num(2))
                guard alpha > 0.0, alpha < 1.0, stdDev > 0.0, size >= 1.0 else { throw .num }
                if size < 2.0 { throw .div0 }
                let tCrit = try Self.studentTQuantileTwoTail(prob2T: alpha, deg: size - 1.0)
                return .number(tCrit * stdDev / Foundation.sqrt(size))
            }
        }
    }

    private static func studentTQuantileTwoTail(prob2T: Double, deg: Double) throws(ExcelError) -> Double {
        if prob2T == 1.0 { return 0.0 }
        // The Cauchy quantile stays representable long after the squared tail probability underflows.
        if deg == 1 && prob2T <= 0.5 { return 1 / Foundation.tan((Double.pi / 2) * prob2T) }
        if prob2T <= 0.5 {
            let (uVal, vVal) = try SpecialMath.inverseIncompleteBeta(p: prob2T, a: 0.5 * deg, b: 0.5)
            guard uVal > 0.0 else { throw .num }
            return Foundation.sqrt(deg * vVal / uVal)
        }
        let (vVal, uVal) = try SpecialMath.inverseIncompleteBeta(p: 1.0 - prob2T, a: 0.5, b: 0.5 * deg)
        return Foundation.sqrt(deg * vVal / uVal)
    }

    private mutating func evalFisherFFamily(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "F.DIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let val = try a.num(0), deg1 = Foundation.trunc(try a.num(1))
                let deg2 = Foundation.trunc(try a.num(2)), cum = try a.bool(3)
                guard val >= 0.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else { throw .num }
                let total = deg1 * val + deg2
                if total.isInfinite { return .number(cum ? 1 : 0) }
                let x = deg1 * val / total, y = deg2 / total
                let h1 = 0.5 * deg1, h2 = 0.5 * deg2
                if cum { return .number(try SpecialMath.incompleteBeta(x: x, y: y, a: h1, b: h2)) }
                if val == 0.0 {
                    if deg1 < 2.0 { throw .num }
                    return .number(deg1 == 2.0 ? 1.0 : 0.0)
                }
                let kernel = try SpecialMath.logBetaKernel(x: x, y: y, a: h1, b: h2)
                let logPdf = kernel - Foundation.log(val)
                return .number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf))
            }
        case "F.DIST.RT", "FDIST":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let val = try a.num(0), deg1 = Foundation.trunc(try a.num(1)), deg2 = Foundation.trunc(try a.num(2))
                guard val >= 0.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else { throw .num }
                let total = deg1 * val + deg2
                if total.isInfinite { return .number(0) }
                let x = deg2 / total, y = deg1 * val / total
                return .number(try SpecialMath.incompleteBeta(x: x, y: y, a: 0.5 * deg2, b: 0.5 * deg1))
            }
        case "F.INV":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let prob = try a.num(0), deg1 = Foundation.trunc(try a.num(1)), deg2 = Foundation.trunc(try a.num(2))
                guard prob >= 0.0, prob < 1.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else {
                    throw .num
                }
                if prob == 0.0 { return .number(0.0) }
                if prob <= 0.5 {
                    let (u, v) = try SpecialMath.inverseIncompleteBeta(p: prob, a: 0.5 * deg1, b: 0.5 * deg2)
                    return .number((deg2 * u) / (deg1 * v))
                }
                let (v, u) = try SpecialMath.inverseIncompleteBeta(p: 1.0 - prob, a: 0.5 * deg2, b: 0.5 * deg1)
                return .number((deg2 * u) / (deg1 * v))
            }
        default:
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let tailProb = try a.num(0), deg1 = Foundation.trunc(try a.num(1)), deg2 = Foundation.trunc(try a.num(2))
                guard tailProb > 0.0, tailProb <= 1.0,
                      deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else { throw .num }
                if tailProb == 1.0 { return .number(0.0) }
                if tailProb <= 0.5 {
                    let (v, u) = try SpecialMath.inverseIncompleteBeta(p: tailProb, a: 0.5 * deg2, b: 0.5 * deg1)
                    return .number((deg2 * u) / (deg1 * v))
                }
                let (u, v) = try SpecialMath.inverseIncompleteBeta(p: 1.0 - tailProb, a: 0.5 * deg1, b: 0.5 * deg2)
                return .number((deg2 * u) / (deg1 * v))
            }
        }
    }

    private mutating func evalContinuousDistributions(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "WEIBULL.DIST", "WEIBULL":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let val = try a.num(0), alpha = try a.num(1), beta = try a.num(2), cum = try a.bool(3)
                guard val >= 0.0, alpha > 0.0, beta > 0.0 else { throw .num }
                let scaled = val / beta
                if cum { return .number(-Foundation.expm1(-Foundation.pow(scaled, alpha))) }
                if val == 0 { return .number(0) }
                let pdf = (alpha / beta) * Foundation.pow(scaled, alpha - 1.0)
                    * Foundation.exp(-Foundation.pow(scaled, alpha))
                return .number(pdf)
            }
        case "LOGNORM.DIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let val = try a.num(0), mean = try a.num(1), stdDev = try a.num(2), cum = try a.bool(3)
                guard val > 0.0, stdDev > 0.0 else { throw .num }
                let z = (Foundation.log(val) - mean) / stdDev
                return .number(cum ? SpecialMath.stdNormalCDF(z) : (SpecialMath.stdNormalPDF(z) / (val * stdDev)))
            }
        case "LOGNORM.INV":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let prob = try a.num(0), mean = try a.num(1), stdDev = try a.num(2)
                guard prob > 0.0, prob < 1.0, stdDev > 0.0 else { throw .num }
                let res = Foundation.exp(mean + stdDev * (try SpecialMath.inverseStdNormal(p: prob)))
                guard res.isFinite else { throw .num }
                return .number(res)
            }
        case "GAMMA.DIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let val = try a.num(0), alpha = try a.num(1), beta = try a.num(2), cum = try a.bool(3)
                guard val >= 0.0, alpha > 0.0, beta > 0.0 else { throw .num }
                if cum { return .number(try SpecialMath.incompleteGammaP(a: alpha, x: val / beta)) }
                if val == 0.0 {
                    guard alpha > 1 else { throw .num }
                    return .number(0)
                }
                let lg = try SpecialMath.logGamma(alpha)
                let logPdf = (alpha - 1.0) * Foundation.log(val) - (val / beta) - alpha * Foundation.log(beta) - lg
                return .number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf))
            }
        default: // GAMMA.INV
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let prob = try a.num(0), alpha = try a.num(1), beta = try a.num(2)
                guard prob >= 0.0, prob < 1.0, alpha > 0.0, beta > 0.0 else { throw .num }
                return .number(beta * (try SpecialMath.inverseIncompleteGamma(p: prob, q: 1.0 - prob, a: alpha)))
            }
        }
    }

    private mutating func evalDiscreteDistributions(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "HYPGEOM.DIST":
            let missing = missingInput
            return try liftArgs(arguments, arity: 5...5, context: context) { a throws(ExcelError) in
                try Self.evalHypgeomDist(args: a, missing: missing)
            }
        case "NEGBINOM.DIST":
            return try liftArgs(arguments, arity: 4...4, context: context) { a throws(ExcelError) in
                let numFail = Foundation.trunc(try a.num(0)), numSucc = Foundation.trunc(try a.num(1))
                let probS = try a.num(2), cum = try a.bool(3)
                guard numFail >= 0.0, numSucc >= 1.0, probS >= 0.0, probS <= 1.0 else { throw .num }
                if probS == 0.0 { return .number(0.0) }
                if probS == 1.0 { return .number((cum || numFail == 0.0) ? 1.0 : 0.0) }
                if cum { return .number(try SpecialMath.incompleteBeta(x: probS, a: numSucc, b: numFail + 1.0)) }
                if numFail == 0 { return .number(Foundation.pow(probS, numSucc)) }
                let kernel = try SpecialMath.logBetaKernel(x: probS, y: 1 - probS, a: numSucc, b: numFail)
                return .number(Foundation.exp(kernel) / numFail)
            }
        case "BINOM.DIST.RANGE":
            return try liftArgs(arguments, arity: 3...4, context: context) { a throws(ExcelError) in
                let trials = Foundation.trunc(try a.num(0)), probS = try a.num(1), lowS = Foundation.trunc(try a.num(2))
                let highS = (arguments.count >= 4 && arguments[3] != .omitted) ? Foundation.trunc(try a.num(3)) : lowS
                guard trials >= 0.0, probS >= 0.0, probS <= 1.0,
                      lowS >= 0.0, lowS <= trials, highS >= lowS, highS <= trials else { throw .num }
                return .number(
                    try Self.binomialRangeProbability(trials: trials, probS: probS, lowS: lowS, highS: highS)
                )
            }
        default: // BINOM.INV, CRITBINOM
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                let trials = Foundation.trunc(try a.num(0)), probS = try a.num(1), alpha = try a.num(2)
                guard trials >= 0.0, probS >= 0.0, probS <= 1.0, alpha > 0.0, alpha < 1.0 else { throw .num }
                return .number(try Self.inverseBinomialCDF(trials: trials, probS: probS, alpha: alpha))
            }
        }
    }

    private static func evalHypgeomDist(args a: ScalarArgs, missing: MissingInput) throws(ExcelError) -> ScalarValue {
        let sampleS = Foundation.trunc(try a.num(0)), numSample = Foundation.trunc(try a.num(1))
        let popS = Foundation.trunc(try a.num(2)), numPop = Foundation.trunc(try a.num(3)), cum = try a.bool(4)
        let minK = max(0.0, numSample - numPop + popS), maxK = min(numSample, popS)
        guard numPop >= 1.0, numSample >= 0.0, numSample <= numPop,
              popS >= 0.0, popS <= numPop, sampleS >= 0 else { throw .num }
        if sampleS < minK { return .number(0) }
        if sampleS > maxK { return .number(cum ? 1 : 0) }
        let logDenom = try SpecialMath.logChoose(total: numPop, choose: numSample)
        if !cum {
            let logNum = (try SpecialMath.logChoose(total: popS, choose: sampleS))
                + (try SpecialMath.logChoose(total: numPop - popS, choose: numSample - sampleS))
            return .number(Foundation.exp(logNum - logDenom))
        }
        _ = try missing.stepCount((sampleS - minK) * 10) // Each step needs several logarithms.
        var sum = 0.0, cur = minK
        while cur <= sampleS {
            let logNum = (try SpecialMath.logChoose(total: popS, choose: cur))
                + (try SpecialMath.logChoose(total: numPop - popS, choose: numSample - cur))
            sum += Foundation.exp(logNum - logDenom)
            cur += 1.0
        }
        return .number(min(1.0, max(0.0, sum)))
    }

    private static func binomialRangeProbability(
        trials: Double, probS: Double, lowS: Double, highS: Double
    ) throws(ExcelError) -> Double {
        if probS == 0.0 { return lowS == 0.0 ? 1.0 : 0.0 }
        if probS == 1.0 { return highS == trials ? 1.0 : 0.0 }
        if highS - lowS <= 128 {
            var sum = 0.0
            for offset in 0...Int(highS - lowS) {
                sum += try SpecialMath.binomialMass(lowS + Double(offset), trials: trials, p: probS)
            }
            return min(1, sum)
        }
        // Subtract upper tails above the mean to retain small interval probabilities.
        if lowS > trials * probS {
            let start = try SpecialMath.incompleteBeta(x: probS, a: lowS, b: trials - lowS + 1)
            let end = highS == trials ? 0 : try SpecialMath.incompleteBeta(x: probS, a: highS + 1, b: trials - highS)
            return max(0, start - end)
        }
        let end = try SpecialMath.binomialCDF(highS, trials: trials, p: probS)
        let start = try SpecialMath.binomialCDF(lowS - 1, trials: trials, p: probS)
        return max(0, end - start)
    }

    private static func inverseBinomialCDF(
        trials: Double, probS: Double, alpha: Double
    ) throws(ExcelError) -> Double {
        if trials == 0 || probS == 0 { return 0 }
        if probS == 1 { return trials }
        guard trials < 0x1p53 else { throw .num }
        // At a discrete jump, even a few ulps in the beta integral can select the next integer.
        if trials <= 1000 {
            let reverse = alpha > 0.5
            let p = reverse ? 1 - probS : probS, q = reverse ? probS : 1 - probS
            var mass = Foundation.pow(q, trials)
            if mass >= Double.leastNormalMagnitude {
                var sum = mass
                for index in 0..<Int(trials) {
                    let k = Double(index)
                    if reverse ? sum > 1 - alpha : sum >= alpha { return reverse ? trials - k : k }
                    mass *= trials - k
                    mass /= k + 1
                    mass *= p / q
                    sum += mass
                }
                return reverse ? 0 : trials
            }
        }
        var low = 0.0, high = trials
        while low < high {
            let mid = low + Foundation.floor((high - low) / 2)
            let reached: Bool
            if alpha > 0.5 {
                let upper = try SpecialMath.incompleteBeta(x: probS, a: mid + 1, b: trials - mid)
                reached = upper <= 1 - alpha
            } else {
                reached = try SpecialMath.binomialCDF(mid, trials: trials, p: probS) >= alpha
            }
            if reached { high = mid } else { low = mid + 1 }
        }
        return low
    }

    // MARK: - Higher Moments, PercentRank, Frequency and Householder QR OLS (`LINEST`, `TREND`, `LOGEST`, `GROWTH`)

    private mutating func evaluateStatsOrRegression(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let v = try evaluateMomentOrRankStat(name: name, arguments: arguments, context: context) { return v }
        switch name {
        case "PROB": return try evalProb(arguments: arguments, context: context)
        case "FREQUENCY": return try evalFrequency(arguments: arguments, context: context)
        case "LINEST", "LOGEST":
            return try evalLinestOrLogest(isLog: name == "LOGEST", arguments: arguments, context: context)
        case "TREND", "GROWTH":
            return try evalTrendOrGrowth(isLog: name == "GROWTH", arguments: arguments, context: context)
        default: return nil
        }
    }

    private mutating func evaluateMomentOrRankStat(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "PEARSON":
            return try evalPairedLinearStat(name: "CORREL", arguments: arguments, context: context)
        case "TRIMMEAN":
            try requireArgs(arguments, 2)
            switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
            case .failure(let e): throw e
            case .success(var nums):
                nums.sort()
                return try liftArgs([arguments[1]], arity: 1...1, context: context) { a throws(ExcelError) in
                    let pct = try a.num(0)
                    guard pct >= 0.0, pct < 1.0, !nums.isEmpty else { throw .num }
                    let halfTrim = Int(Foundation.floor(Double(nums.count) * pct + 1.0e-12)) / 2
                    let rem = nums.count - 2 * halfTrim
                    guard rem > 0 else { throw .num }
                    return .number(nums[halfTrim..<(nums.count - halfTrim)].reduce(0.0, +) / Double(rem))
                }
            }
        case "SKEW", "SKEW.P", "KURT":
            return try evalSkewOrKurt(name: name, arguments: arguments, context: context)
        case "PERCENTRANK", "PERCENTRANK.INC", "PERCENTRANK.EXC":
            return try evalPercentRank(inclusive: name != "PERCENTRANK.EXC", arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalSkewOrKurt(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...255)
        switch collectAggregateNumbers(arguments: arguments, context: context) {
        case .failure(let e): throw e
        case .success(let nums):
            let count = nums.count
            guard count >= (name == "KURT" ? 4 : 3) else { throw .div0 }
            let nVal = Double(count), deviations = try Deviations(nums)
            guard !deviations.isConstant else { throw .div0 }
            let sumSq = deviations.products(deviations)
            if name == "SKEW.P" {
                let stdP = Foundation.sqrt(sumSq / nVal)
                let m3 = deviations.values.reduce(0.0) { let z = $1 / stdP; return $0 + z * z * z }
                return .scalar(.number(m3 / nVal))
            }
            let stdS = Foundation.sqrt(sumSq / (nVal - 1.0))
            if name == "SKEW" {
                let m3 = deviations.values.reduce(0.0) { let z = $1 / stdS; return $0 + z * z * z }
                return .scalar(.number((nVal / ((nVal - 1.0) * (nVal - 2.0))) * m3))
            }
            let m4 = deviations.values.reduce(0.0) { let z2 = ($1 / stdS) * ($1 / stdS); return $0 + z2 * z2 }
            let lead = (nVal * (nVal + 1.0)) / ((nVal - 1.0) * (nVal - 2.0) * (nVal - 3.0))
            let sub = (3.0 * (nVal - 1.0) * (nVal - 1.0)) / ((nVal - 2.0) * (nVal - 3.0))
            return .scalar(.number(lead * m4 - sub))
        }
    }

    private mutating func evalPercentRank(
        inclusive: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        switch collectAggregateNumbers(arguments: [arguments[0]], context: context) {
        case .failure(let e): throw e
        case .success(var nums):
            guard !nums.isEmpty else { throw .num }
            nums.sort()
            let count = nums.count, tailArgs = Array(arguments.dropFirst())
            return try liftArgs(
                tailArgs, arity: 1...2, defaults: [1: .number(3)], context: context
            ) { a throws(ExcelError) in
                let target = try a.num(0), sig = try a.int(1)
                guard sig >= 1, sig <= 300 else { throw .num }
                guard target >= nums[0], target <= nums[count - 1] else { throw .na }
                let rawRank: Double
                if inclusive && count == 1 {
                    rawRank = 1.0
                } else if let exactIdx = nums.firstIndex(of: target) {
                    rawRank = inclusive
                        ? (Double(exactIdx) / Double(count - 1)) : (Double(exactIdx + 1) / Double(count + 1))
                } else {
                    var lowIdx = 0
                    for idx in 0..<(count - 1) where nums[idx] < target && target < nums[idx + 1] {
                        lowIdx = idx; break
                    }
                    let frac = (target - nums[lowIdx]) / (nums[lowIdx + 1] - nums[lowIdx])
                    rawRank = inclusive
                        ? ((Double(lowIdx) + frac) / Double(count - 1))
                        : ((Double(lowIdx + 1) + frac) / Double(count + 1))
                }
                let scale = Foundation.pow(10.0, Double(sig))
                return .number(Foundation.trunc(rawRank * scale + 1.0e-12) / scale)
            }
        }
    }

    private mutating func evalProb(
        arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...4)
        let xCells = valueToMatrix(evaluateAST(arguments[0], context: context.arrayContext)).flatMap { $0 }
        let pCells = valueToMatrix(evaluateAST(arguments[1], context: context.arrayContext)).flatMap { $0 }
        guard xCells.count == pCells.count else { throw .na }
        let lower = try argNumber(arguments, 2, context: context)
        let upper = (arguments.count >= 4 && arguments[3] != .omitted)
            ? try argNumber(arguments, 3, context: context) : lower
        let uses1904 = workbook.uses1904DateSystem
        var totalProb = 0.0, matchProb = 0.0, numericCount = 0
        for idx in 0..<xCells.count {
            if case .error(let e) = xCells[idx] { throw e }
            if case .error(let e) = pCells[idx] { throw e }
            let xOpt: Double? = switch xCells[idx] {
            case .number(let n): n
            case .date(let d): ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: nil
            }
            let pOpt: Double? = switch pCells[idx] {
            case .number(let n): n
            case .date(let d): ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: nil
            }
            if (xOpt == nil) != (pOpt == nil) { throw .na }
            if let xv = xOpt, let pv = pOpt {
                numericCount += 1; totalProb += pv
                if xv >= lower && xv <= upper { matchProb += pv }
            }
        }
        guard numericCount > 0, SpreadsheetFormat.canonical15DigitBits(totalProb) == Double(1).bitPattern else { throw .num }
        return .scalar(.number(upper < lower ? 0.0 : matchProb))
    }

    private mutating func evalFrequency(
        arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let dataNums: [Double], binNums: [Double]
        switch collectAggregateNumbers(arguments: [arguments[0]], context: context, numericScalarsOnly: true) {
        case .failure(let e): throw e
        case .success(let ns): dataNums = ns
        }
        switch collectAggregateNumbers(arguments: [arguments[1]], context: context, numericScalarsOnly: true) {
        case .failure(let e): throw e
        case .success(let ns): binNums = ns
        }
        var counts = [Int](repeating: 0, count: binNums.count + 1)
        if binNums.isEmpty {
            counts[0] = dataNums.count
        } else {
            let indexedBins = binNums.enumerated().sorted { lhs, rhs in
                lhs.element != rhs.element ? (lhs.element < rhs.element) : (lhs.offset < rhs.offset)
            }
            for item in dataNums {
                var lo = 0, hi = indexedBins.count
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    if indexedBins[mid].element >= item { hi = mid } else { lo = mid + 1 }
                }
                counts[lo < indexedBins.count ? indexedBins[lo].offset : binNums.count] += 1
            }
        }
        return .array(counts.map { [.number(Double($0))] })
    }

    private mutating func evalLinestOrLogest(
        isLog: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...4)
        let hasConst = try argBool(arguments, 2, default: true, context: context)
        let showStats = try argBool(arguments, 3, default: false, context: context)
        let olsData = try parseOLSInputs(
            yAst: arguments[0],
            xAst: (arguments.count >= 2 && arguments[1] != .omitted) ? arguments[1] : nil,
            context: context
        )
        let targetY: [Double]
        if isLog {
            guard olsData.yVec.allSatisfy({ $0 > 0.0 }) else { throw .num }
            targetY = olsData.yVec.map { Foundation.log($0) }
        } else {
            targetY = olsData.yVec
        }
        let fit = try Self.solveHouseholderOLS(
            yVec: targetY, xRows: olsData.xRows, numPreds: olsData.numPreds, hasConst: hasConst
        )
        let width = olsData.numPreds + 1
        var row1: [ScalarValue] = []
        row1.reserveCapacity(width)
        for idx in stride(from: olsData.numPreds - 1, through: 0, by: -1) {
            let coef = isLog ? Foundation.exp(fit.slopes[idx]) : fit.slopes[idx]
            guard coef.isFinite else { throw .num }
            row1.append(.number(coef))
        }
        let bVal = isLog ? Foundation.exp(fit.intercept) : fit.intercept
        guard bVal.isFinite else { throw .num }
        row1.append(.number(bVal))
        if !showStats { return .array([row1]) }

        let row2: [ScalarValue]
        if fit.seY == nil {
            row2 = Array(repeating: .error(.num), count: olsData.numPreds) + [hasConst ? .error(.num) : .error(.na)]
        } else {
            var seRow = stride(from: olsData.numPreds - 1, through: 0, by: -1).map { ScalarValue.number(fit.slopeSEs[$0]) }
            seRow.append(fit.interceptSE.map(ScalarValue.number) ?? .error(.na))
            row2 = seRow
        }
        let padNA = Array(repeating: ScalarValue.error(.na), count: max(0, width - 2))
        let row3 = [.number(fit.rSquared), fit.seY.map(ScalarValue.number) ?? .error(.num)] + padNA
        let fCell: ScalarValue = if let f = fit.fStat {
            .number(f)
        } else if isLog && fit.degFreedom > 0 && fit.ssResid == 0.0 && fit.ssReg > 0.0 {
            .error(.div0)
        } else {
            .error(.num)
        }
        let row4 = [fCell, .number(Double(fit.degFreedom))] + padNA
        let row5 = [ScalarValue.number(fit.ssReg), .number(fit.ssResid)] + padNA
        return .array([row1, row2, row3, row4, row5])
    }

    private mutating func evalTrendOrGrowth(
        isLog: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...4)
        let hasConst = try argBool(arguments, 3, default: true, context: context)
        let xAstOpt: FormulaAST? = (arguments.count >= 2 && arguments[1] != .omitted) ? arguments[1] : nil
        let olsData = try parseOLSInputs(yAst: arguments[0], xAst: xAstOpt, context: context)
        let targetY: [Double]
        if isLog {
            guard olsData.yVec.allSatisfy({ $0 > 0.0 }) else { throw .num }
            targetY = olsData.yVec.map { Foundation.log($0) }
        } else {
            targetY = olsData.yVec
        }
        let fit = try Self.solveHouseholderOLS(
            yVec: targetY, xRows: olsData.xRows, numPreds: olsData.numPreds, hasConst: hasConst
        )
        func evalPred(_ xRow: [Double]) -> ScalarValue {
            let lin = fit.prediction(xRow)
            let out = isLog ? Foundation.exp(lin) : lin
            return out.isFinite ? .number(out) : .error(.num)
        }
        if arguments.count < 3 || arguments[2] == .omitted {
            let preds = olsData.xRows.map(evalPred)
            if olsData.rectGrid {
                let yMat = valueToMatrix(evaluateAST(arguments[0], context: context))
                let cols = yMat[0].count
                return .array((0..<yMat.count).map { r in (0..<cols).map { c in preds[r * cols + c] } })
            }
            return olsData.rowOriented ? .array([preds]) : .array(preds.map { [$0] })
        }
        let newMat = try extractNumericMatrix(arguments[2], context: context)
        if olsData.numPreds == 1 {
            return .array(newMat.map { row in row.map { evalPred([$0]) } })
        }
        if olsData.rowOriented {
            guard newMat.count == olsData.numPreds else { throw .ref }
            let outRow = (0..<newMat[0].count).map { obs in
                evalPred((0..<olsData.numPreds).map { newMat[$0][obs] })
            }
            return .array([outRow])
        }
        guard newMat[0].count == olsData.numPreds else { throw .ref }
        return .array(newMat.map { row in [evalPred(row)] })
    }

    private mutating func parseOLSInputs(
        yAst: FormulaAST, xAst: FormulaAST?, context: EvaluationContext
    ) throws(ExcelError) -> OLSInputData {
        let yMat = try extractNumericMatrix(yAst, context: context)
        let rY = yMat.count, cY = yMat[0].count
        if rY > 1 && cY > 1 {
            let yVec = yMat.flatMap { $0 }, numObs = yVec.count
            if let xNode = xAst {
                let xMat = try extractNumericMatrix(xNode, context: context)
                guard xMat.count == rY, xMat[0].count == cY else { throw .ref }
                return OLSInputData(
                    yVec: yVec, xRows: xMat.flatMap { $0 }.map { [$0] },
                    numObs: numObs, numPreds: 1, rowOriented: false, rectGrid: true
                )
            }
            return OLSInputData(
                yVec: yVec, xRows: (1...numObs).map { [Double($0)] },
                numObs: numObs, numPreds: 1, rowOriented: false, rectGrid: true
            )
        }
        if rY == 1 && cY > 1 {
            let yVec = yMat[0], numObs = cY
            if let xNode = xAst {
                let xMat = try extractNumericMatrix(xNode, context: context)
                guard xMat[0].count == numObs else { throw .ref }
                let numPreds = xMat.count
                let xRows = (0..<numObs).map { obs in (0..<numPreds).map { pred in xMat[pred][obs] } }
                return OLSInputData(
                    yVec: yVec, xRows: xRows,
                    numObs: numObs, numPreds: numPreds, rowOriented: true, rectGrid: false
                )
            }
            return OLSInputData(
                yVec: yVec, xRows: (1...numObs).map { [Double($0)] },
                numObs: numObs, numPreds: 1, rowOriented: true, rectGrid: false
            )
        }
        let yVec = yMat.map { $0[0] }, numObs = rY
        if let xNode = xAst {
            let xMat = try extractNumericMatrix(xNode, context: context)
            if numObs == 1, xMat.count > 1, xMat[0].count == 1 {
                return OLSInputData(
                    yVec: yVec, xRows: [xMat.map { $0[0] }],
                    numObs: 1, numPreds: xMat.count, rowOriented: true, rectGrid: false
                )
            }
            guard xMat.count == numObs else { throw .ref }
            return OLSInputData(
                yVec: yVec, xRows: xMat,
                numObs: numObs, numPreds: xMat[0].count, rowOriented: false, rectGrid: false
            )
        }
        return OLSInputData(
            yVec: yVec, xRows: (1...numObs).map { [Double($0)] },
            numObs: numObs, numPreds: 1, rowOriented: false, rectGrid: false
        )
    }

    private static func householderDecompose(
        yVec: [Double], xRows: [[Double]], numPreds: Int, hasConst: Bool
    ) -> (activeR: [[Double]], qty: [Double], activeCols: [Int], numCols: Int) {
        let numObs = yVec.count, numCols = numPreds + (hasConst ? 1 : 0)
        var design = [[Double]](repeating: [Double](repeating: 0.0, count: numCols), count: numObs)
        for obs in 0..<numObs {
            if hasConst {
                design[obs][0] = 1.0
                for col in 0..<numPreds { design[obs][col + 1] = xRows[obs][col] }
            } else {
                for col in 0..<numPreds { design[obs][col] = xRows[obs][col] }
            }
        }
        let maxColNorm = (0..<numCols).reduce(0.0) { (acc: Double, col: Int) -> Double in
            let sumSq: Double = (0..<numObs).reduce(0.0) { (s: Double, r: Int) -> Double in s + design[r][col] * design[r][col] }
            return max(acc, Foundation.sqrt(sumSq))
        }
        let rankTol = max(1.0e-12 * maxColNorm, 1.0e-30)
        var qty = yVec, activeCols: [Int] = [], rankRow = 0
        // At most one independent column per observation, even for a very wide design.
        let maxRank = min(numObs, numCols)
        var rUpper = [[Double]](repeating: [Double](repeating: 0.0, count: numCols), count: maxRank)

        for col in 0..<numCols {
            if rankRow == maxRank { break }
            if numObs == 1 && !hasConst && abs(design[0][col]) < maxColNorm { continue }
            let colSumSq: Double = (rankRow..<numObs).reduce(0.0) { (s: Double, r: Int) -> Double in
                s + design[r][col] * design[r][col]
            }
            let norm = Foundation.sqrt(colSumSq)
            if norm <= rankTol { continue }
            let pivot = design[rankRow][col], alpha = pivot >= 0.0 ? -norm : norm
            var vVec = [Double](repeating: 0.0, count: numObs - rankRow)
            vVec[0] = pivot - alpha
            var vNormSq = vVec[0] * vVec[0]
            for idx in 1..<vVec.count { vVec[idx] = design[rankRow + idx][col]; vNormSq += vVec[idx] * vVec[idx] }
            rUpper[rankRow][col] = alpha
            if vNormSq > 0.0 {
                let scale = 2.0 / vNormSq
                for nextCol in (col + 1)..<numCols {
                    let dot = (0..<vVec.count).reduce(0.0) { (s: Double, i: Int) -> Double in
                        s + vVec[i] * design[rankRow + i][nextCol]
                    }
                    let factor = scale * dot
                    for idx in 0..<vVec.count { design[rankRow + idx][nextCol] -= factor * vVec[idx] }
                    rUpper[rankRow][nextCol] = design[rankRow][nextCol]
                }
                let dotY: Double = (0..<vVec.count).reduce(0.0) { (s: Double, i: Int) -> Double in s + vVec[i] * qty[rankRow + i] }
                let factorY = scale * dotY
                for idx in 0..<vVec.count { qty[rankRow + idx] -= factorY * vVec[idx] }
            }
            activeCols.append(col); rankRow += 1
        }
        let rank = activeCols.count
        var activeR = [[Double]](repeating: [Double](repeating: 0.0, count: rank), count: rank)
        for rowIdx in 0..<rank {
            for colIdx in rowIdx..<rank { activeR[rowIdx][colIdx] = rUpper[rowIdx][activeCols[colIdx]] }
        }
        return (activeR, qty, activeCols, numCols)
    }

    /// `beta` has a coefficient for every column, which is 0 for those that depend on others.
    private static func solveLeastSquares(
        yVec: [Double], xRows: [[Double]], numPreds: Int, hasConst: Bool
    ) -> (beta: [Double], activeR: [[Double]], activeCols: [Int]) {
        let (activeR, qty, activeCols, numCols) = householderDecompose(
            yVec: yVec, xRows: xRows, numPreds: numPreds, hasConst: hasConst
        )
        let rank = activeCols.count
        var beta = [Double](repeating: 0.0, count: numCols)
        for rowIdx in stride(from: rank - 1, through: 0, by: -1) {
            var rhs = qty[rowIdx]
            for colIdx in (rowIdx + 1)..<rank { rhs -= activeR[rowIdx][colIdx] * beta[activeCols[colIdx]] }
            beta[activeCols[rowIdx]] = rhs / activeR[rowIdx][rowIdx]
        }
        return (beta, activeR, activeCols)
    }

    private static func solveHouseholderOLS(
        yVec: [Double], xRows: [[Double]], numPreds: Int, hasConst: Bool
    ) throws(ExcelError) -> OLSFitResult {
        let numObs = yVec.count, numCols = numPreds + (hasConst ? 1 : 0)
        guard numObs >= 1, numCols >= 1 else { throw .value }
        // Measured from their mean, predictors such as 1E11+1, 1E11+2 keep the digits in which they differ.
        let xMeans: [Double] = (0..<numPreds).map { (pred: Int) -> Double in
            guard hasConst else { return 0.0 }
            let sum: Double = xRows.reduce(0.0) { (s: Double, row: [Double]) -> Double in s + row[pred] }
            return sum / Double(numObs)
        }
        let centered: [[Double]] = xRows.map { (row: [Double]) -> [Double] in
            zip(row, xMeans).map { (x: Double, mean: Double) -> Double in x - mean }
        }
        // In this order, and with the products not rounded, small residuals keep their digits.
        func residuals(_ beta: [Double]) -> [Double] {
            let center = hasConst ? beta[0] : 0.0, first = hasConst ? 1 : 0
            return (0..<numObs).map { (obs: Int) -> Double in
                var rest: Double = yVec[obs] - center
                for pred in 0..<numPreds { rest.addProduct(-beta[first + pred], centered[obs][pred]) }
                return rest
            }
        }
        let (rough, activeR, activeCols) = solveLeastSquares(yVec: yVec, xRows: centered, numPreds: numPreds, hasConst: hasConst)
        // Fitting what is left once more removes the rounding errors of the decomposition.
        let correction = solveLeastSquares(yVec: residuals(rough), xRows: centered, numPreds: numPreds, hasConst: hasConst).beta
        let fullBeta: [Double] = zip(rough, correction).map { (a: Double, b: Double) -> Double in a + b }
        let rank = activeCols.count
        let center = hasConst ? fullBeta[0] : 0.0
        let slopes = hasConst ? Array(fullBeta[1..<numCols]) : fullBeta
        var intercept: Double = center
        for (slope, mean) in zip(slopes, xMeans) { intercept -= slope * mean }

        var ssResid: Double = residuals(fullBeta).reduce(0.0) { (s: Double, d: Double) -> Double in s + d * d }
        let ssTotal: Double
        if hasConst {
            let yMean = yVec.reduce(0.0, +) / Double(numObs)
            ssTotal = yVec.reduce(0.0) { let d = $1 - yMean; return $0 + d * d }
        } else {
            ssTotal = yVec.reduce(0.0) { $0 + $1 * $1 }
        }
        if ssResid <= 1.0e-28 * max(ssTotal, 1.0e-300) { ssResid = 0.0 }
        let ssReg = max(0.0, ssTotal - ssResid)
        let rSquared = (ssTotal == 0.0 || ssResid == 0.0)
            ? (ssResid == 0.0 ? 1.0 : 0.0) : min(1.0, max(0.0, ssReg / ssTotal))

        let degFreedom = numObs - rank
        guard degFreedom > 0 else {
            return OLSFitResult(
                slopes: slopes, intercept: intercept, slopeSEs: Array(repeating: 0.0, count: numPreds),
                interceptSE: nil, rSquared: rSquared, seY: nil, fStat: nil,
                degFreedom: degFreedom, ssReg: ssReg, ssResid: ssResid, xMeans: xMeans, center: center
            )
        }
        let mse = ssResid / Double(degFreedom), seY = Foundation.sqrt(mse)
        let fullSE = computeOLSStandardErrors(
            activeR: activeR, activeCols: activeCols, numCols: numCols, seY: seY, xMeans: hasConst ? xMeans : nil
        )
        let dReg = hasConst ? (rank - 1) : rank
        let fStat: Double? = (dReg > 0 && mse > 0.0) ? ((ssReg / Double(dReg)) / mse) : nil
        return OLSFitResult(
            slopes: slopes, intercept: intercept,
            slopeSEs: hasConst ? Array(fullSE[1..<numCols]) : fullSE,
            interceptSE: hasConst ? fullSE[0] : nil, rSquared: rSquared, seY: seY, fStat: fStat,
            degFreedom: degFreedom, ssReg: ssReg, ssResid: ssResid, xMeans: xMeans, center: center
        )
    }

    /// `xMeans` are those of a fit with an intercept, which is column 0.
    private static func computeOLSStandardErrors(
        activeR: [[Double]], activeCols: [Int], numCols: Int, seY: Double, xMeans: [Double]?
    ) -> [Double] {
        let rank = activeCols.count
        var rInv = [[Double]](repeating: [Double](repeating: 0.0, count: rank), count: rank)
        for colIdx in 0..<rank {
            rInv[colIdx][colIdx] = 1.0 / activeR[colIdx][colIdx]
            for rowIdx in stride(from: colIdx - 1, through: 0, by: -1) {
                let sum = ((rowIdx + 1)...colIdx).reduce(0.0) { (s: Double, k: Int) -> Double in
                    s + activeR[rowIdx][k] * rInv[k][colIdx]
                }
                rInv[rowIdx][colIdx] = -sum / activeR[rowIdx][rowIdx]
            }
        }
        var fullSE = [Double](repeating: 0.0, count: numCols)
        for idx in 0..<rank {
            let rowNormSq = (idx..<rank).reduce(0.0) { $0 + rInv[idx][$1] * rInv[idx][$1] }
            fullSE[activeCols[idx]] = seY * Foundation.sqrt(rowNormSq)
        }
        if let xMeans {
            // The intercept is the value at the means less each slope times its mean.
            let weights: [Double] = activeCols.map { $0 == 0 ? 1.0 : -xMeans[$0 - 1] }
            let sumSq: Double = (0..<rank).reduce(0.0) { (total: Double, col: Int) -> Double in
                let part: Double = (0...col).reduce(0.0) { (s: Double, row: Int) -> Double in s + weights[row] * rInv[row][col] }
                return total + part * part
            }
            fullSE[0] = seY * Foundation.sqrt(sumSq)
        }
        return fullSE
    }
}
