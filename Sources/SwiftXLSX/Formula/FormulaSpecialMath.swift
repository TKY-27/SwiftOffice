import Foundation
#if canImport(WASILibc)
import WASILibc
#elseif canImport(WinSDK)
import ucrt
#endif

// MARK: - Numerical Special Functions

extension SpecialMath {
    static func excelPower(_ base: Double, _ exp: Double) throws(ExcelError) -> Double {
        guard base.isFinite, exp.isFinite else { throw .num }
        if base == 0.0 {
            if exp == 0.0 { throw .num }
            if exp < 0.0 { throw .div0 }
            return 0.0
        }
        if base < 0.0 && Foundation.floor(exp) != exp {
            guard let (numP, denQ) = oddDenominatorRational(abs(exp)), denQ % 2 == 1 else {
                throw .num
            }
            let mag = Foundation.pow(-base, exp)
            guard mag.isFinite else { throw .num }
            return (numP % 2 != 0) ? -mag : mag
        }
        let res = Foundation.pow(base, exp)
        guard res.isFinite else { throw .num }
        return res
    }

    private static func oddDenominatorRational(_ x: Double) -> (Int64, Int64)? {
        let tol = 1.0e-12 * max(1.0, x)
        var rem = x
        var pPrev: Int64 = 0, pCurr: Int64 = 1
        var qPrev: Int64 = 1, qCurr: Int64 = 0
        for _ in 0..<24 {
            let flr = Foundation.floor(rem)
            guard flr <= 1_000_000.0 else { break }
            let a = Int64(flr)
            let pNext = a * pCurr + pPrev
            let qNext = a * qCurr + qPrev
            if qNext > 1024 { break }
            pPrev = pCurr; pCurr = pNext
            qPrev = qCurr; qCurr = qNext
            if abs(x - Double(pCurr) / Double(qCurr)) <= tol {
                return (pCurr, qCurr)
            }
            let frac = rem - flr
            if frac <= 1.0e-15 { break }
            rem = 1.0 / frac
        }
        return nil
    }
}

enum SpecialMath: Sendable {
    private static let lanczosG: Double = 7.0
    private static let sqrtTwoPi: Double = 2.50662827463100050241576528481104525
    private static let sqrtPi: Double = 1.77245385090551602729816748334114518
    private static let sqrtTwo: Double = 1.41421356237309504880168872420969808
    private static let eulerGamma: Double = 0.57721566490153286060651209008240243
    private static let tinyVal: Double = 1.0e-300
    private static let epsilon: Double = 1.0e-15

    private static let lanczosCoeffs: [Double] = [
        0.99999999999980993227684700473478,
        676.520368121885098567009190444019,
        -1259.13921672240287047156078755283,
        771.3234287776530788486528258894,
        -176.61502916214059906584551354,
        12.507343278686904814458936853,
        -0.13857109526572011689554707,
        9.984369578019570859563e-6,
        1.50563273514931155834e-7
    ]

    static func logGamma(_ val: Double) throws(ExcelError) -> Double {
        guard val.isFinite, val > 0.0 else { throw .num }
        if val == 1.0 || val == 2.0 { return 0.0 }
        if val < 0.5 {
            let sinArg = Foundation.sin(Double.pi * val)
            guard sinArg > 0.0 else { throw .num }
            let reflected = try logGamma(1.0 - val)
            let res = Foundation.log(Double.pi) - Foundation.log(sinArg) - reflected
            guard res.isFinite else { throw .num }
            return res
        }
        let shifted = val - 1.0
        var acc = lanczosCoeffs[0]
        for idx in 1..<lanczosCoeffs.count {
            acc += lanczosCoeffs[idx] / (shifted + Double(idx))
        }
        let base = shifted + lanczosG + 0.5
        let res = 0.5 * Foundation.log(2.0 * Double.pi)
            + (shifted + 0.5) * Foundation.log(base)
            - base
            + Foundation.log(acc)
        guard res.isFinite else { throw .num }
        return res
    }

    static func gamma(_ val: Double) throws(ExcelError) -> Double {
        guard val.isFinite else { throw .num }
        if val <= 0.0 && val == Foundation.floor(val) { throw .num }
        if val > 0.0 && val <= 21.0 && val == Foundation.floor(val) {
            let limit = Int(val) - 1
            return limit >= 2 ? (2...limit).reduce(1.0) { $0 * Double($1) } : 1.0
        }
        if val < 0.5 {
            let flr = Foundation.floor(val), frac = val - flr
            let parity = Int(flr.truncatingRemainder(dividingBy: 2.0)) == 0 ? 1.0 : -1.0
            let sinPiX = parity * Foundation.sin(Double.pi * frac)
            guard sinPiX != 0.0 else { throw .num }
            let logDenom = try logGamma(1.0 - val)
            let mag = Foundation.exp(Foundation.log(Double.pi / abs(sinPiX)) - logDenom)
            let res = sinPiX > 0.0 ? mag : -mag
            guard res.isFinite else { throw .num }
            return res
        }
        let res = Foundation.exp(try logGamma(val))
        guard res.isFinite else { throw .num }
        return res
    }

    static func erf(_ val: Double) -> Double {
        if val.isNaN { return Double.nan }
        if !val.isFinite { return val > 0.0 ? 1.0 : -1.0 }
        if val == 0.0 { return 0.0 }
        let absX = abs(val)
        let res = absX <= 1.25 ? erfKummerSeries(absX) : (1.0 - erfcContinuedFraction(absX))
        return val >= 0.0 ? res : -res
    }

    static func erfc(_ val: Double) -> Double {
        if val.isNaN { return Double.nan }
        if !val.isFinite { return val > 0.0 ? 0.0 : 2.0 }
        if val == 0.0 { return 1.0 }
        let absX = abs(val)
        if absX <= 1.25 {
            return val >= 0.0 ? (1.0 - erfKummerSeries(absX)) : (1.0 + erfKummerSeries(absX))
        }
        let tail = erfcContinuedFraction(absX)
        return val >= 0.0 ? tail : (2.0 - tail)
    }

    private static func erfKummerSeries(_ absX: Double) -> Double {
        let twoXSq = 2.0 * absX * absX
        var term = absX, sum = absX
        for step in 1...80 {
            term *= twoXSq / Double(2 * step + 1)
            sum += term
            if term <= sum * 1.0e-16 { break }
        }
        return (2.0 / sqrtPi) * Foundation.exp(-absX * absX) * sum
    }

    private static func erfcContinuedFraction(_ absX: Double) -> Double {
        if absX > 27.3 { return 0.0 }
        let xSq = absX * absX
        var bTerm = xSq + 0.5, cVal = 1.0 / tinyVal, dVal = 1.0 / bTerm, hVal = dVal
        for step in 1...120 {
            let kVal = Double(step), aTerm = -kVal * (kVal - 0.5)
            bTerm += 2.0
            dVal = aTerm * dVal + bTerm
            if abs(dVal) < tinyVal { dVal = tinyVal }
            cVal = bTerm + aTerm / cVal
            if abs(cVal) < tinyVal { cVal = tinyVal }
            dVal = 1.0 / dVal
            let delta = dVal * cVal
            hVal *= delta
            if abs(delta - 1.0) <= 1.0e-16 { break }
        }
        let halfExp = Foundation.exp(-0.5 * xSq)
        return ((halfExp * absX / sqrtPi) * hVal) * halfExp
    }

    static func stdNormalPDF(_ val: Double) -> Double {
        Foundation.exp(-0.5 * val * val) / sqrtTwoPi
    }

    static func stdNormalCDF(_ val: Double) -> Double {
        0.5 * erfc(-val / sqrtTwo)
    }

    static func standardNormalPDF(_ z: Double) -> Double { stdNormalPDF(z) }
    static func standardNormalCDF(_ z: Double) -> Double { stdNormalCDF(z) }

    static func standardNormalInv(_ p: Double) -> Double {
        (try? inverseStdNormal(p: p)) ?? .nan
    }

    static func inverseStdNormal(p prob: Double) throws(ExcelError) -> Double {
        guard prob.isFinite, prob > 0.0, prob < 1.0 else { throw .num }
        if prob == 0.5 { return 0.0 }
        let tail = min(prob, 1.0 - prob)
        let tVal = Foundation.sqrt(-2.0 * Foundation.log(tail))
        let num = 2.515517 + tVal * (0.802853 + tVal * 0.010328)
        let den = 1.0 + tVal * (1.432788 + tVal * (0.189269 + tVal * 0.001308))
        var uVal = max(0.0, tVal - num / den)
        for _ in 0..<4 {
            let pdf = stdNormalPDF(uVal)
            guard pdf > 0.0 else { break }
            let diff = tail > 0.25 ? ((0.5 - tail) - 0.5 * erf(uVal / sqrtTwo)) : (0.5 * erfc(uVal / sqrtTwo) - tail)
            let ratio = -diff / pdf
            let denom = 1.0 + 0.5 * uVal * ratio
            let step = denom > 0.1 ? (ratio / denom) : ratio
            uVal = max(0.0, uVal - step)
            if abs(step) <= 1.0e-16 * max(1.0, uVal) { break }
        }
        return prob < 0.5 ? -uVal : uVal
    }

    /// log(1+x) - x near the mean, where subtraction loses the significant digits.
    private static func log1pMinusX(_ x: Double) -> Double {
        if abs(x) > 0.01 { return Foundation.log1p(x) - x }
        var term = -x * x / 2, sum = term
        for n in 3...10 {
            term *= -x * Double(n - 1) / Double(n)
            sum += term
        }
        return sum
    }

    /// Temme's uniform expansion (DLMF 8.12). Near x = a the series needs order sqrt(a) terms.
    private static func largeGammaTail(shape: Double, val: Double, upper: Bool) -> Double {
        let delta = (val - shape) / shape
        let eta = (delta < 0 ? -1.0 : 1.0) * Foundation.sqrt(-2 * log1pMinusX(delta))
        let z = eta * Foundation.sqrt(shape)
        let c0 = abs(delta) < 1e-5 ? -1.0 / 3 + delta / 12 : 1 / delta - 1 / eta
        let correction = stdNormalPDF(z) * (c0 - 1 / (540 * shape)) / Foundation.sqrt(shape)
        let sign = upper ? 1.0 : -1.0
        return min(1, max(0, 0.5 * Foundation.erfc(sign * z / sqrtTwo) + sign * correction))
    }

    static func incompleteGammaP(a shape: Double, x val: Double) throws(ExcelError) -> Double {
        guard shape.isFinite, val.isFinite, shape > 0.0, val >= 0.0 else { throw .num }
        if val == 0.0 { return 0.0 }
        if shape >= 100_000 { return largeGammaTail(shape: shape, val: val, upper: false) }
        if val < shape + 1.0 { return try gammaSeriesP(shape: shape, val: val) }
        return min(1.0, max(0.0, 1.0 - (try gammaContinuedFractionQ(shape: shape, val: val))))
    }

    static func incompleteGammaQ(a shape: Double, x val: Double) throws(ExcelError) -> Double {
        guard shape.isFinite, val.isFinite, shape > 0.0, val >= 0.0 else { throw .num }
        if val == 0.0 { return 1.0 }
        if shape >= 100_000 { return largeGammaTail(shape: shape, val: val, upper: true) }
        if val < shape + 1.0 { return min(1.0, max(0.0, 1.0 - (try gammaSeriesP(shape: shape, val: val)))) }
        // For small odd chi-square degrees of freedom the half-integer recurrence avoids
        // cancellation in log-gamma near decimal rounding boundaries.
        if shape <= 16 && shape - floor(shape) == 0.5 && val < 700 {
            let root = Foundation.sqrt(val)
            var sum = Foundation.erfc(root)
            var term = 2 * root * Foundation.exp(-val) / sqrtPi
            for index in 0..<Int(shape) {
                sum += term
                term *= val / (Double(index) + 1.5)
            }
            return sum
        }
        return try gammaContinuedFractionQ(shape: shape, val: val)
    }

    private static func gammaSeriesP(shape: Double, val: Double) throws(ExcelError) -> Double {
        let lgShape = try logGamma(shape)
        let logPref = -val + shape * Foundation.log(val) - lgShape
        var term = 1.0 / shape, sum = term
        for step in 1...3000 {
            term *= val / (shape + Double(step))
            sum += term
            if abs(term) <= abs(sum) * 1.0e-16 { break }
        }
        guard sum > 0.0 else { return 0.0 }
        let logRes = logPref + Foundation.log(sum)
        return logRes < -745.0 ? 0.0 : min(1.0, max(0.0, Foundation.exp(logRes)))
    }

    private static func gammaContinuedFractionQ(shape: Double, val: Double) throws(ExcelError) -> Double {
        let lgShape = try logGamma(shape)
        let logPref = -val + shape * Foundation.log(val) - lgShape
        var bTerm = val + 1.0 - shape, cVal = 1.0 / tinyVal, dVal = 1.0 / max(bTerm, tinyVal), hVal = dVal
        for step in 1...1000 {
            let kVal = Double(step), aTerm = -kVal * (kVal - shape)
            bTerm += 2.0
            dVal = aTerm * dVal + bTerm
            if abs(dVal) < tinyVal { dVal = tinyVal }
            cVal = bTerm + aTerm / cVal
            if abs(cVal) < tinyVal { cVal = tinyVal }
            dVal = 1.0 / dVal
            let delta = dVal * cVal
            hVal *= delta
            if abs(delta - 1.0) <= 1.0e-16 { break }
        }
        guard hVal > 0.0 else { return 0.0 }
        let logRes = logPref + Foundation.log(hVal)
        return logRes < -745.0 ? 0.0 : min(1.0, max(0.0, Foundation.exp(logRes)))
    }

    static func inverseIncompleteGamma(p prob: Double, q comp: Double, a shape: Double) throws(ExcelError) -> Double {
        guard prob.isFinite, comp.isFinite, shape.isFinite,
              prob >= 0.0, prob <= 1.0, comp >= 0.0, comp <= 1.0, shape > 0.0 else { throw .num }
        if prob == 0.0 { return 0.0 }
        if comp == 0.0 { throw .num }
        let lgShape = try logGamma(shape)
        var curX = try initialGammaGuess(prob: prob, comp: comp, shape: shape, lgShape: lgShape)
        var low = 0.0, high = Double.infinity

        for _ in 0..<maxRootIterations {
            let err = prob <= 0.5
                ? ((try incompleteGammaP(a: shape, x: curX)) - prob)
                : (comp - (try incompleteGammaQ(a: shape, x: curX)))
            if err == 0.0 { return curX }
            if err < 0.0 { low = max(low, curX) } else { high = min(high, curX) }
            let logPdf: Double = -curX + (shape - 1.0) * Foundation.log(curX) - lgShape
            let pdf: Double = logPdf > -745.0 ? Foundation.exp(logPdf) : 0.0
            let slopeRatio: Double = (shape - 1.0) / curX - 1.0
            let cand = safeguardedHalleyStep(
                curX: curX, err: err, pdf: pdf, slopeRatio: slopeRatio, low: low, high: high
            )
            if abs(cand - curX) <= epsilon * max(cand, tinyVal) ||
               (high.isFinite && (high - low) <= epsilon * max(cand, tinyVal)) {
                return cand
            }
            curX = cand
        }
        return curX
    }

    private static func initialGammaGuess(prob: Double, comp: Double, shape: Double, lgShape: Double) throws(ExcelError) -> Double {
        // For a very small upper tail, start near the exponential asymptote instead of the central approximation.
        let negLogQ = -Foundation.log(comp)
        if negLogQ > max(32, 4 * shape) {
            return negLogQ + (shape - 1) * Foundation.log(negLogQ) - lgShape
        }
        if shape >= 1.0 {
            let zVal = prob <= 0.5 ? (try inverseStdNormal(p: prob)) : -(try inverseStdNormal(p: comp))
            let nineA = 9.0 * shape
            let wilson = 1.0 - 1.0 / nineA + zVal * Foundation.sqrt(1.0 / nineA)
            if wilson > 0.15 { return max(tinyVal, shape * wilson * wilson * wilson) }
        }
        let logGammaA1 = lgShape + Foundation.log(shape)
        if prob < 0.5 || shape < 1.0 {
            let logGuess = (Foundation.log(max(prob, tinyVal)) + logGammaA1) / shape
            if logGuess < 20.0 {
                let guess = Foundation.exp(max(-700.0, logGuess))
                if guess > 0.0 && guess < shape + 0.5 { return guess }
            }
        }
        return max(1.0e-12, negLogQ + (shape - 1.0) * Foundation.log(max(1.0, negLogQ)) - lgShape)
    }

    static func inverseChiSquareP(p prob: Double, df deg: Double) throws(ExcelError) -> Double {
        guard deg.isFinite, deg >= 1.0 else { throw .num }
        return 2.0 * (try inverseIncompleteGamma(p: prob, q: 1.0 - prob, a: 0.5 * deg))
    }

    private static func stirlingCorrection(_ x: Double) -> Double {
        let r = 1 / (x * x)
        return (1 / 12.0 - r * (1 / 360.0 - r / 1260.0)) / x
    }

    static func logBeta(_ alpha: Double, _ beta: Double) throws(ExcelError) -> Double {
        let a = min(alpha, beta), b = max(alpha, beta), sum = a + b
        guard sum.isFinite else { throw .num }
        if b < 32 { return try logGamma(a) + logGamma(b) - logGamma(sum) }
        // Subtract the Stirling expansions before evaluating terms of order b log b.
        let difference = a - a * Foundation.log(sum) - (b - 0.5) * Foundation.log1p(a / b)
        return try logGamma(a) + difference + stirlingCorrection(b) - stirlingCorrection(sum)
    }

    /// Log of x^a (1-x)^b / B(a,b). Keep the smaller of x and its complement at full precision.
    static func logBetaKernel(x: Double, y: Double, a: Double, b: Double) throws(ExcelError) -> Double {
        let sum = a + b
        guard sum.isFinite else { throw .num }
        if min(a, b) < 32 {
            let lx = x < y ? Foundation.log(x) : Foundation.log1p(-y)
            let ly = y < x ? Foundation.log(y) : Foundation.log1p(-x)
            return try a * lx + b * ly - logBeta(a, b)
        }
        let delta = x <= y ? (-a).addingProduct(x, sum) : b.addingProduct(-y, sum)
        let scale = 0.5 * Foundation.log(a / sum * b) - Foundation.log(sqrtTwoPi)
        let deviance = a * log1pMinusX(delta / a) + b * log1pMinusX(-delta / b)
        return scale + deviance + stirlingCorrection(sum) - stirlingCorrection(a) - stirlingCorrection(b)
    }

    static func incompleteBeta(x: Double, y complement: Double? = nil, a: Double, b: Double) throws(ExcelError) -> Double {
        let y = complement ?? 1 - x
        guard a.isFinite, b.isFinite, a > 0, b > 0, x >= 0, x <= 1, y >= 0, y <= 1 else { throw .num }
        if x == 0 { return 0 }
        if y == 0 { return 1 }
        if x == y && a == b { return 0.5 }
        if b == 1 { return x <= y ? Foundation.pow(x, a) : Foundation.exp(a * Foundation.log1p(-y)) }
        if a == 1 { return -Foundation.expm1(b * (x <= y ? Foundation.log1p(-x) : Foundation.log(y))) }
        let logBt = try logBetaKernel(x: x, y: y, a: a, b: b)
        let lower = x * (b + 1) < y * (a + 1)
        let cf = try lower ? betaContinuedFraction(x: x, y: y, a: a, b: b) : betaContinuedFraction(x: y, y: x, a: b, b: a)
        let logTail = logBt + Foundation.log(cf) - Foundation.log(lower ? a : b)
        return lower ? min(1, Foundation.exp(logTail)) : max(0, -Foundation.expm1(logTail))
    }

    // Contract consecutive even and odd terms so 1 + odd never subtracts nearly equal values.
    private static func betaContinuedFraction(x: Double, y: Double, a: Double, b: Double) throws(ExcelError) -> Double {
        let distance = x <= y ? a.addingProduct(-x, a + b) : (-b).addingProduct(y, a + b)
        var denominator = (distance + 1) / (a + 1)
        var c = denominator, d = 0.0
        var odd = -x * (a + b) / (a + 1)
        for step in 1...10_000 {
            let m = Double(step), v = a + 2 * m
            let even = m * (b - m) * x / ((v - 1) * v)
            let numerator = -odd * even
            let onePlusOdd = m / v + (a + m) / v * ((distance + 1 + m * (1 + y)) / (v + 1))
            let base = onePlusOdd + even
            d = base + numerator * d
            c = base + numerator / c
            if abs(d) < tinyVal { d = tinyVal }
            if abs(c) < tinyVal { c = tinyVal }
            d = 1 / d
            let delta = c * d
            denominator *= delta
            if abs(delta - 1) <= 2 * Double.ulpOfOne { return 1 / denominator }
            odd = -(a + m) / v * ((a + b + m) * x / (v + 1))
        }
        throw .num
    }

    static func inverseIncompleteBeta(p prob: Double, a alpha: Double, b beta: Double) throws(ExcelError) -> (x: Double, y: Double) {
        guard prob.isFinite, alpha.isFinite, beta.isFinite,
              prob >= 0.0, prob <= 1.0, alpha > 0.0, beta > 0.0 else { throw .num }
        if prob == 0.0 { return (0, 1) }
        if prob == 1.0 { return (1, 0) }
        if alpha == beta && (alpha == 1 || prob == 0.5) { return (prob, 1 - prob) }
        if beta == 1.0 { return (Foundation.pow(prob, 1 / alpha), -Foundation.expm1(Foundation.log(prob) / alpha)) }
        if alpha == 1.0 {
            let logY = Foundation.log1p(-prob) / beta
            return (-Foundation.expm1(logY), Foundation.exp(logY))
        }

        let logNormalizer = try logBeta(alpha, beta)
        // Exact 2-term hypergeometric series inversion for extreme lower tails where `x^a` or `pdf` underflows.
        let u0: Double = (Foundation.log(prob) + Foundation.log(alpha) + logNormalizer) / alpha
        if u0 < -38.0 {
            let x0 = u0 < -745.0 ? 0.0 : Foundation.exp(u0)
            if abs(1.0 - beta) * x0 / (alpha + 1.0) <= 1.0e-16 {
                return (Foundation.exp(u0 - ((1.0 - beta) * x0) / (alpha + 1.0)), 1)
            }
        }

        let guess = try initialBetaGuess(prob: prob, alpha: alpha, beta: beta)
        // Iterate on the smaller coordinate without subtracting a tiny target probability from one.
        let reflected = guess > 0.5
        let a = reflected ? beta : alpha, b = reflected ? alpha : beta
        func pair(_ t: Double) -> (x: Double, y: Double) { reflected ? (1 - t, t) : (t, 1 - t) }
        var curX = max(Double.leastNormalMagnitude, reflected ? 1 - guess : guess)
        var low = 0.0, high = 1.0
        for _ in 0..<maxRootIterations {
            let (x, y) = pair(curX)
            let residual = try incompleteBeta(x: x, y: y, a: alpha, b: beta) - prob
            let err = reflected ? -residual : residual
            if err == 0.0 { return pair(curX) }
            if err < 0.0 { low = max(low, curX) } else { high = min(high, curX) }
            let logPdf = try logBetaKernel(x: x, y: y, a: alpha, b: beta) - Foundation.log(x) - Foundation.log(y)
            let slopeRatio: Double = (a - 1.0) / curX - (b - 1.0) / (1.0 - curX)
            let cand = safeguardedBetaHalleyStep(
                curX: curX, err: err, logPdf: logPdf, slopeRatio: slopeRatio, low: low, high: high
            )
            if abs(cand - curX) <= epsilon * max(cand, Double.leastNormalMagnitude)
                || (high - low) <= epsilon * max(cand, Double.leastNormalMagnitude) {
                return pair(cand)
            }
            curX = cand
        }
        return pair(curX)
    }

    /// Upper bound on root-finder iterations; bisection fallbacks can need ~60 halvings before Halley takes over.
    private static let maxRootIterations = 200

    /// Log-PDF-aware Halley step for `inverseIncompleteBeta`, staying accurate even when `pdf` is near subnormal.
    private static func safeguardedBetaHalleyStep(
        curX: Double, err: Double, logPdf: Double, slopeRatio: Double, low: Double, high: Double
    ) -> Double {
        let bisect: Double = low > 0.0 && high < 1.0 && high / low > 16.0
            ? Foundation.sqrt(low * high)
            : 0.5 * (low + high)
        guard logPdf.isFinite, err != 0.0 else { return bisect }
        let logAbsDelta: Double = Foundation.log(abs(err)) - logPdf
        let maxStep: Double = 0.5 * (high - low)
        guard logAbsDelta < 700.0 else { return bisect }
        let delta: Double = (err < 0.0 ? -1.0 : 1.0) * Foundation.exp(logAbsDelta)
        guard delta.isFinite, abs(delta) < maxStep else { return bisect }
        let halleyTerm: Double = 0.5 * delta * slopeRatio
        let cand: Double = abs(halleyTerm) < 0.5 ? curX - delta / (1.0 - halleyTerm) : curX - delta
        if cand == curX { return curX }
        return (cand.isFinite && cand > low && cand < high) ? cand : bisect
    }

    /// Halley step, demoted to Newton when the curvature correction is large and to bisection when the step
    /// is not small relative to the bracket. Without the bracket gate a flat tail (pdf ~ 1e-150) yields
    /// `curX - delta / denom ~ curX + 2 / slopeRatio`, which stays inside the bracket and crawls.
    private static func safeguardedHalleyStep(
        curX: Double, err: Double, pdf: Double, slopeRatio: Double, low: Double, high: Double
    ) -> Double {
        let bisect: Double = high.isFinite ? 0.5 * (low + high) : max(curX * 2.0, low + 1.0)
        guard pdf > Double.leastNormalMagnitude, pdf.isFinite else { return bisect }
        let delta: Double = err / pdf
        let maxStep: Double = high.isFinite ? 0.5 * (high - low) : max(curX, 1.0)
        guard abs(delta) < maxStep else { return bisect }
        let halleyTerm: Double = 0.5 * delta * slopeRatio
        let cand: Double = abs(halleyTerm) < 0.5 ? curX - delta / (1.0 - halleyTerm) : curX - delta
        if cand == curX { return curX }
        return (cand.isFinite && cand > low && cand < high) ? cand : bisect
    }

    private static func initialBetaGuess(prob: Double, alpha: Double, beta: Double) throws(ExcelError) -> Double {
        if beta == 0.5 && alpha >= 2.5 {
            // Student t with df = 2a: P(X <= x) = P(|T| >= t), x = df / (df + t^2); Cornish-Fisher t from z.
            let deg: Double = 2.0 * alpha
            let zVal: Double = -(try inverseStdNormal(p: 0.5 * prob))
            let z3: Double = zVal * zVal * zVal
            let z5: Double = z3 * zVal * zVal
            let tVal: Double = zVal + (z3 + zVal) / (4.0 * deg) + (5.0 * z5 + 16.0 * z3 + 3.0 * zVal) / (96.0 * deg * deg)
            return deg / (deg + tVal * tVal)
        }
        if alpha >= 1.0 && beta >= 1.0 {
            let zVal = try inverseStdNormal(p: prob)
            let alVal = (zVal * zVal - 3.0) / 6.0
            let invA = 1.0 / (2.0 * alpha - 1.0), invB = 1.0 / (2.0 * beta - 1.0)
            let hVal = 2.0 / (invA + invB)
            let wVal = (zVal * Foundation.sqrt(alVal + hVal) / hVal) - (invB - invA) * (alVal + 5.0 / 6.0 - 2.0 / (3.0 * hVal))
            return alpha / (alpha + beta * Foundation.exp(2.0 * wVal))
        }
        let lna = Foundation.log(alpha / (alpha + beta)), lnb = Foundation.log(beta / (alpha + beta))
        let tVal = Foundation.exp(alpha * lna) / alpha, uVal = Foundation.exp(beta * lnb) / beta, wVal = tVal + uVal
        if prob < tVal / wVal { return Foundation.pow(alpha * wVal * prob, 1.0 / alpha) }
        return 1.0 - Foundation.pow(beta * wVal * (1.0 - prob), 1.0 / beta)
    }

    static func studentTProbability(_ t: Double, degrees: Double) throws(ExcelError) -> Double {
        let square = t * t, total = degrees + square
        if square.isInfinite { return 0 }
        return try incompleteBeta(x: degrees / total, y: square / total, a: degrees / 2, b: 0.5)
    }

    static func binomialCDF(_ k: Double, trials: Double, p: Double) throws(ExcelError) -> Double {
        if k < 0 { return 0 }
        if k >= trials { return 1 }
        return try incompleteBeta(x: 1 - p, y: p, a: trials - k, b: k + 1)
    }

    static func binomialMass(_ k: Double, trials: Double, p: Double) throws(ExcelError) -> Double {
        if k == 0 { return Foundation.exp(trials * Foundation.log1p(-p)) }
        if k == trials { return Foundation.pow(p, trials) }
        let rest = trials - k
        let kernel = try logBetaKernel(x: p, y: 1 - p, a: k, b: rest)
        return Foundation.exp(kernel) * (1 / k + 1 / rest)
    }

    static func poissonMass(_ k: Double, mean: Double) throws(ExcelError) -> Double {
        if k < 32 { return try Foundation.exp(k * Foundation.log(mean) - mean - logGamma(k + 1)) }
        let exponent = k * log1pMinusX((mean - k) / k) - stirlingCorrection(k)
        return Foundation.exp(exponent) / (sqrtTwoPi * Foundation.sqrt(k))
    }

    static func logChoose(total: Double, choose: Double) throws(ExcelError) -> Double {
        (try logGamma(total + 1.0)) - (try logGamma(choose + 1.0)) - (try logGamma(total - choose + 1.0))
    }
}

// MARK: - Cylindrical and Modified Bessel Functions (`BESSELJ`, `BESSELI`, `BESSELY`, `BESSELK`)

extension SpecialMath {
    static func besselJ(n: Int, x: Double) throws(ExcelError) -> Double {
        guard n >= 0, x.isFinite else { throw .num }
        if x == 0.0 { return n == 0 ? 1.0 : 0.0 }
        let sign = (x < 0.0 && n % 2 == 1) ? -1.0 : 1.0
        let ax = abs(x)
        if ax <= 8.0 {
            let half = 0.5 * ax
            var term = try Foundation.exp(Double(n) * Foundation.log(half) - logGamma(Double(n + 1)))
            var sum = term
            let negHalfSq = -(half * half)
            for k in 1...120 {
                term *= negHalfSq / (Double(k) * Double(n + k))
                sum += term
                if abs(term) <= 1e-16 * abs(sum) { break }
            }
            return sign * sum
        }
        if ax > max(30.0, Double(n) * Double(n) * 0.5) {
            return sign * besselJYAsymptotic(n: n, x: ax, isY: false)
        }
        // Miller's downward recurrence normalized via Neumann identity `J_0 + 2 * sum_{m>=1} J_{2m} == 1`
        // Here `ax` is at most `n * n / 2`.
        guard ax <= 10_000_000 else { throw .num }
        let startM = 2 * ((max(n, Int(ceil(ax))) + 24) / 2)
        var jNext = 0.0, jCurr = 1e-30, normSum = 0.0, targetVal = 0.0
        for m in stride(from: startM, through: 0, by: -1) {
            if m == n { targetVal = jCurr }
            if m % 2 == 0 { normSum += (m == 0 ? 1.0 : 2.0) * jCurr }
            if m > 0 {
                let jPrev = (2.0 * Double(m) / ax) * jCurr - jNext
                jNext = jCurr; jCurr = jPrev
                if abs(jCurr) > 1e30 {
                    jCurr *= 1e-30; jNext *= 1e-30; normSum *= 1e-30; targetVal *= 1e-30
                }
            }
        }
        guard normSum != 0.0 else { throw .num }
        return sign * (targetVal / normSum)
    }

    static func besselI(n: Int, x: Double) throws(ExcelError) -> Double {
        guard n >= 0, x.isFinite else { throw .num }
        if x == 0.0 { return n == 0 ? 1.0 : 0.0 }
        let sign = (x < 0.0 && n % 2 == 1) ? -1.0 : 1.0
        let ax = abs(x)
        let order = Double(n)
        let orderSq: Double = order * order
        // Hankel's expansion needs 4n^2 / (8x) small; below that, sum the all-positive power series
        // outward from its modal term k_peak = floor((sqrt(n^2 + x^2) - n) / 2) in normalized scale so
        // intermediate terms never underflow when the k=0 lead term is < 1e-322 (e.g. BESSELI(5000, 7500)).
        if ax <= max(40.0, 2.0 * orderSq) {
            let half: Double = 0.5 * ax
            let halfSq: Double = half * half
            let kPeakDouble = Foundation.floor((Foundation.hypot(order, ax) - order) * 0.5)
            guard kPeakDouble <= 5.0e7 else { throw .num }
            let kPeak = max(0, Int(kPeakDouble))
            let logPeak: Double = Double(n + 2 * kPeak) * Foundation.log(half)
                - (try logGamma(Double(kPeak + 1)))
                - (try logGamma(Double(n + kPeak + 1)))
            if logPeak > 710.0 { throw .num }
            let widthBound = 0.5 * Foundation.log(2.0 * .pi * Double(kPeak + 2)) + 2.0
            if logPeak + widthBound < -745.0 { return 0.0 }

            var upSum = 0.0
            var ratio = 1.0
            var kUp = kPeak + 1
            while true {
                ratio *= halfSq / (Double(kUp) * Double(n + kUp))
                upSum += ratio
                if ratio <= 1.0e-17 * (1.0 + upSum) { break }
                kUp += 1
            }
            var downSum = 0.0
            if kPeak > 0 {
                ratio = 1.0
                for kDown in stride(from: kPeak, through: 1, by: -1) {
                    ratio *= (Double(kDown) * Double(n + kDown)) / halfSq
                    downSum += ratio
                    if ratio <= 1.0e-17 * (1.0 + upSum + downSum) { break }
                }
            }
            let logTotal: Double = logPeak + Foundation.log(1.0 + upSum + downSum)
            if logTotal > Foundation.log(Double.greatestFiniteMagnitude) { throw .num }
            if logTotal < -745.0 { return 0.0 }
            let res = Foundation.exp(logTotal)
            guard res.isFinite else { throw .num }
            return sign * res
        }
        let mu: Double = 4.0 * orderSq
        var term = 1.0, sum = 1.0
        for k in 1...40 {
            let twoKMinus1 = Double(2 * k - 1)
            let next: Double = term * -(mu - twoKMinus1 * twoKMinus1) / (Double(k) * 8.0 * ax)
            if abs(next) >= abs(term) { break } // asymptotic series started to diverge
            term = next
            sum += term
            if abs(term) <= 1e-16 * abs(sum) { break }
        }
        let res = (Foundation.exp(ax) / Foundation.sqrt(2.0 * .pi * ax)) * sum
        guard res.isFinite else { throw .num }
        return sign * res
    }

    static func besselK(n: Int, x: Double) throws(ExcelError) -> Double {
        guard n >= 0, x.isFinite, x > 0.0 else { throw .num }
        let k0: Double, k1: Double
        if x <= 2.0 {
            let i0 = try besselI(n: 0, x: x), i1 = try besselI(n: 1, x: x)
            let half = 0.5 * x, halfSq = half * half, lnHalf = Foundation.log(half)
            var s0 = -(lnHalf + eulerGamma) * i0
            var term0 = 1.0, hk = 0.0
            for k in 1...60 {
                term0 *= halfSq / Double(k * k)
                hk += 1.0 / Double(k)
                let add = hk * term0
                s0 += add
                if abs(add) <= 1e-16 * abs(s0) { break }
            }
            k0 = s0
            var s1 = (1.0 / x) + lnHalf * i1
            var term1 = 0.5 * half, hA = 0.0, hB = 1.0
            s1 -= term1 * (hA + hB - 2.0 * eulerGamma)
            for k in 1...60 {
                term1 *= halfSq / (Double(k) * Double(k + 1))
                hA += 1.0 / Double(k); hB += 1.0 / Double(k + 1)
                let add = term1 * (hA + hB - 2.0 * eulerGamma)
                s1 -= add
                if abs(add) <= 1e-16 * abs(s1) { break }
            }
            k1 = s1
        } else {
            (k0, k1) = besselK01LargeX(x)
        }
        if n == 0 { return k0 }
        if n == 1 { return k1 }
        var km1 = k0, km = k1
        for m in 1..<n {
            let kp1 = km1 + (2.0 * Double(m) / x) * km
            guard kp1.isFinite else { throw .num }
            km1 = km; km = kp1
        }
        return km
    }

    private static func besselK01LargeX(_ x: Double) -> (Double, Double) {
        if x > 708.0 { return (0.0, 0.0) }
        // Temme (1975) Steed CF2 algorithm for K_0(x) and K_1(x) across all x > 2
        var b = 2.0 * (1.0 + x)
        var d = 1.0 / b
        var delh = d
        var h = delh
        var q1 = 0.0, q2 = 1.0
        let a1 = 0.25
        var q = a1, c = a1, a = -a1
        var s = 1.0 + q * delh
        for step in 2...1000 {
            a -= 2.0 * Double(step - 1)
            c = -a * c / Double(step)
            let qNew = (q1 - b * q2) / a
            q1 = q2; q2 = qNew
            q += c * qNew
            b += 2.0
            let denom = b + a * d
            d = 1.0 / (abs(denom) < tinyVal ? tinyVal : denom)
            delh = (b * d - 1.0) * delh
            h += delh
            let dels = q * delh
            s += dels
            if abs(dels) <= 1.0e-16 * abs(s) && abs(delh) <= 1.0e-16 * abs(h) { break }
        }
        h *= a1
        let k0 = Foundation.sqrt(.pi / (2.0 * x)) * Foundation.exp(-x) / s
        let k1 = k0 * (0.5 + x - h) / x
        return (k0, k1)
    }

    static func besselY(n: Int, x: Double) throws(ExcelError) -> Double {
        guard n >= 0, x.isFinite, x > 0.0 else { throw .num }
        let y0: Double, y1: Double
        if x <= 12.0 {
            let j0 = try besselJ(n: 0, x: x), j1 = try besselJ(n: 1, x: x)
            let half = 0.5 * x, negHalfSq = -(half * half), lnHalf = Foundation.log(half)
            var s0 = (lnHalf + eulerGamma) * j0
            var term0 = 1.0, hk = 0.0
            for k in 1...100 {
                term0 *= negHalfSq / Double(k * k)
                hk += 1.0 / Double(k)
                let add = -hk * term0
                s0 += add
                if abs(add) <= 1e-16 * max(1.0, abs(s0)) { break }
            }
            y0 = (2.0 / .pi) * s0

            var s1 = -(1.0 / half) + 2.0 * lnHalf * j1
            var term1 = half, hA = 0.0, hB = 1.0
            s1 -= term1 * (hA + hB - 2.0 * eulerGamma)
            for k in 1...100 {
                term1 *= negHalfSq / (Double(k) * Double(k + 1))
                hA += 1.0 / Double(k); hB += 1.0 / Double(k + 1)
                let add = term1 * (hA + hB - 2.0 * eulerGamma)
                s1 -= add
                if abs(add) <= 1e-16 * max(1.0, abs(s1)) { break }
            }
            y1 = s1 / .pi
        } else {
            y0 = besselJYAsymptotic(n: 0, x: x, isY: true)
            y1 = besselJYAsymptotic(n: 1, x: x, isY: true)
        }
        if n == 0 { return y0 }
        if n == 1 { return y1 }
        var ym1 = y0, ym = y1
        for m in 1..<n {
            let yp1 = (2.0 * Double(m) / x) * ym - ym1
            guard yp1.isFinite else { throw .num }
            ym1 = ym; ym = yp1
        }
        return ym
    }

    private static func besselJYAsymptotic(n: Int, x: Double, isY: Bool) -> Double {
        let mu = 4.0 * Double(n) * Double(n), eightX = 8.0 * x
        var p = 1.0, q = 0.0, term = 1.0
        for k in 1...40 {
            let odd = Double(2 * k - 1)
            term *= (mu - odd * odd) / (Double(k) * eightX)
            if abs(term) <= 1e-16 { break }
            switch k % 4 {
            case 1: q += term
            case 2: p -= term
            case 3: q -= term
            default: p += term
            }
        }
        let chi = x - (0.5 * Double(n) + 0.25) * .pi
        let amp = Foundation.sqrt(2.0 / (.pi * x))
        let c = Foundation.cos(chi), s = Foundation.sin(chi)
        return isY ? (amp * (p * s + q * c)) : (amp * (p * c - q * s))
    }
}
