import Foundation

// MARK: - High-Precision Numerical Special Functions

enum SpecialMath: Sendable {
    private static let lanczosG: Double = 7.0
    private static let sqrtTwoPi: Double = 2.50662827463100050241576528481104525
    private static let sqrtPi: Double = 1.77245385090551602729816748334114518
    private static let sqrtTwo: Double = 1.41421356237309504880168872420969808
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
        guard val.isFinite, val > 0.0 else {
            throw ExcelError.num
        }
        if val == 1.0 || val == 2.0 {
            return 0.0
        }
        if val < 0.5 {
            let sinArg = Foundation.sin(Double.pi * val)
            guard sinArg > 0.0 else {
                throw ExcelError.num
            }
            let reflected = try logGamma(1.0 - val)
            let res = Foundation.log(Double.pi) - Foundation.log(sinArg) - reflected
            guard res.isFinite else {
                throw ExcelError.num
            }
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
        guard res.isFinite else {
            throw ExcelError.num
        }
        return res
    }

    static func gamma(_ val: Double) throws(ExcelError) -> Double {
        guard val.isFinite else {
            throw ExcelError.num
        }
        if val <= 0.0 && val == Foundation.floor(val) {
            throw ExcelError.num
        }
        if val > 0.0 && val <= 21.0 && val == Foundation.floor(val) {
            var prod = 1.0
            let limit = Int(val) - 1
            if limit >= 2 {
                for step in 2...limit {
                    prod *= Double(step)
                }
            }
            return prod
        }
        if val < 0.5 {
            let flr = Foundation.floor(val)
            let frac = val - flr
            let parity = Int(flr.truncatingRemainder(dividingBy: 2.0)) == 0 ? 1.0 : -1.0
            let sinPiX = parity * Foundation.sin(Double.pi * frac)
            guard sinPiX != 0.0 else {
                throw ExcelError.num
            }
            let logDenom = try logGamma(1.0 - val)
            let mag = Foundation.exp(Foundation.log(Double.pi / abs(sinPiX)) - logDenom)
            let res = sinPiX > 0.0 ? mag : -mag
            guard res.isFinite else {
                throw ExcelError.num
            }
            return res
        }
        let lgVal = try logGamma(val)
        let res = Foundation.exp(lgVal)
        guard res.isFinite else {
            throw ExcelError.num
        }
        return res
    }

    static func erf(_ val: Double) -> Double {
        if val.isNaN {
            return Double.nan
        }
        if !val.isFinite {
            return val > 0.0 ? 1.0 : -1.0
        }
        if val == 0.0 {
            return 0.0
        }
        let absX = abs(val)
        let res: Double
        if absX <= 1.25 {
            res = erfKummerSeries(absX)
        } else {
            res = 1.0 - erfcContinuedFraction(absX)
        }
        return val >= 0.0 ? res : -res
    }

    static func erfc(_ val: Double) -> Double {
        if val.isNaN {
            return Double.nan
        }
        if !val.isFinite {
            return val > 0.0 ? 0.0 : 2.0
        }
        if val == 0.0 {
            return 1.0
        }
        let absX = abs(val)
        if absX <= 1.25 {
            return val >= 0.0 ? (1.0 - erfKummerSeries(absX)) : (1.0 + erfKummerSeries(absX))
        }
        let tail = erfcContinuedFraction(absX)
        return val >= 0.0 ? tail : (2.0 - tail)
    }

    private static func erfKummerSeries(_ absX: Double) -> Double {
        let twoXSq = 2.0 * absX * absX
        var term = absX
        var sum = absX
        for step in 1...80 {
            term *= twoXSq / Double(2 * step + 1)
            sum += term
            if term <= sum * 1.0e-16 {
                break
            }
        }
        return (2.0 / sqrtPi) * Foundation.exp(-absX * absX) * sum
    }

    private static func erfcContinuedFraction(_ absX: Double) -> Double {
        if absX > 27.3 {
            return 0.0
        }
        let xSq = absX * absX
        var bTerm = xSq + 0.5
        var cVal = 1.0 / tinyVal
        var dVal = 1.0 / bTerm
        var hVal = dVal
        for step in 1...120 {
            let kVal = Double(step)
            let aTerm = -kVal * (kVal - 0.5)
            bTerm += 2.0
            dVal = aTerm * dVal + bTerm
            if abs(dVal) < tinyVal {
                dVal = tinyVal
            }
            cVal = bTerm + aTerm / cVal
            if abs(cVal) < tinyVal {
                cVal = tinyVal
            }
            dVal = 1.0 / dVal
            let delta = dVal * cVal
            hVal *= delta
            if abs(delta - 1.0) <= 1.0e-16 {
                break
            }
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

    static func inverseStdNormal(p prob: Double) throws(ExcelError) -> Double {
        guard prob.isFinite, prob > 0.0, prob < 1.0 else {
            throw ExcelError.num
        }
        if prob == 0.5 {
            return 0.0
        }
        let tail = min(prob, 1.0 - prob)
        let tVal = Foundation.sqrt(-2.0 * Foundation.log(tail))
        let num = 2.515517 + tVal * (0.802853 + tVal * 0.010328)
        let den = 1.0 + tVal * (1.432788 + tVal * (0.189269 + tVal * 0.001308))
        var uVal = max(0.0, tVal - num / den)

        for _ in 0..<4 {
            let pdf = stdNormalPDF(uVal)
            guard pdf > 0.0 else {
                break
            }
            let diff: Double
            if tail > 0.25 {
                diff = (0.5 - tail) - 0.5 * erf(uVal / sqrtTwo)
            } else {
                diff = 0.5 * erfc(uVal / sqrtTwo) - tail
            }
            let ratio = -diff / pdf
            let denom = 1.0 + 0.5 * uVal * ratio
            let step = denom > 0.1 ? (ratio / denom) : ratio
            uVal = max(0.0, uVal - step)
            if abs(step) <= 1.0e-16 * max(1.0, uVal) {
                break
            }
        }
        return prob < 0.5 ? -uVal : uVal
    }

    static func incompleteGammaP(a shape: Double, x val: Double) throws(ExcelError) -> Double {
        guard shape.isFinite, val.isFinite, shape > 0.0, val >= 0.0 else {
            throw ExcelError.num
        }
        if val == 0.0 {
            return 0.0
        }
        if val < shape + 1.0 {
            return try gammaSeriesP(shape: shape, val: val)
        }
        let upper = try gammaContinuedFractionQ(shape: shape, val: val)
        return min(1.0, max(0.0, 1.0 - upper))
    }

    static func incompleteGammaQ(a shape: Double, x val: Double) throws(ExcelError) -> Double {
        guard shape.isFinite, val.isFinite, shape > 0.0, val >= 0.0 else {
            throw ExcelError.num
        }
        if val == 0.0 {
            return 1.0
        }
        if val < shape + 1.0 {
            let lower = try gammaSeriesP(shape: shape, val: val)
            return min(1.0, max(0.0, 1.0 - lower))
        }
        return try gammaContinuedFractionQ(shape: shape, val: val)
    }

    private static func gammaSeriesP(shape: Double, val: Double) throws(ExcelError) -> Double {
        let lgShape = try logGamma(shape)
        let logPref = -val + shape * Foundation.log(val) - lgShape
        var term = 1.0 / shape
        var sum = term
        for step in 1...1000 {
            term *= val / (shape + Double(step))
            sum += term
            if abs(term) <= abs(sum) * 1.0e-16 {
                break
            }
        }
        guard sum > 0.0 else {
            return 0.0
        }
        let logRes = logPref + Foundation.log(sum)
        if logRes < -745.0 {
            return 0.0
        }
        return min(1.0, max(0.0, Foundation.exp(logRes)))
    }

    private static func gammaContinuedFractionQ(shape: Double, val: Double) throws(ExcelError) -> Double {
        let lgShape = try logGamma(shape)
        let logPref = -val + shape * Foundation.log(val) - lgShape
        var bTerm = val + 1.0 - shape
        var cVal = 1.0 / tinyVal
        var dVal = 1.0 / max(bTerm, tinyVal)
        var hVal = dVal
        for step in 1...1000 {
            let kVal = Double(step)
            let aTerm = -kVal * (kVal - shape)
            bTerm += 2.0
            dVal = aTerm * dVal + bTerm
            if abs(dVal) < tinyVal {
                dVal = tinyVal
            }
            cVal = bTerm + aTerm / cVal
            if abs(cVal) < tinyVal {
                cVal = tinyVal
            }
            dVal = 1.0 / dVal
            let delta = dVal * cVal
            hVal *= delta
            if abs(delta - 1.0) <= 1.0e-16 {
                break
            }
        }
        guard hVal > 0.0 else {
            return 0.0
        }
        let logRes = logPref + Foundation.log(hVal)
        if logRes < -745.0 {
            return 0.0
        }
        return min(1.0, max(0.0, Foundation.exp(logRes)))
    }

    static func inverseIncompleteGamma(p prob: Double, q comp: Double, a shape: Double) throws(ExcelError) -> Double {
        guard prob.isFinite, comp.isFinite, shape.isFinite,
              prob >= 0.0, prob <= 1.0, comp >= 0.0, comp <= 1.0, shape > 0.0 else {
            throw ExcelError.num
        }
        if prob == 0.0 {
            return 0.0
        }
        if comp == 0.0 {
            throw ExcelError.num
        }
        let lgShape = try logGamma(shape)
        var curX = try initialGammaGuess(prob: prob, comp: comp, shape: shape, lgShape: lgShape)
        var low = 0.0
        var high = Double.infinity

        for _ in 0..<80 {
            let err: Double
            if prob <= 0.5 {
                err = try incompleteGammaP(a: shape, x: curX) - prob
            } else {
                err = comp - (try incompleteGammaQ(a: shape, x: curX))
            }
            if err == 0.0 {
                return curX
            }
            if err < 0.0 {
                low = max(low, curX)
            } else {
                high = min(high, curX)
            }
            let logPdf = -curX + (shape - 1.0) * Foundation.log(curX) - lgShape
            let pdf = logPdf > -745.0 ? Foundation.exp(logPdf) : 0.0
            var cand: Double
            if pdf > 0.0 && pdf.isFinite {
                let delta = err / pdf
                let slopeRatio = (shape - 1.0) / curX - 1.0
                let denom = 1.0 - 0.5 * delta * slopeRatio
                let step = denom > 0.1 ? (delta / denom) : delta
                cand = curX - step
            } else {
                cand = Double.nan
            }
            if !cand.isFinite || cand <= low || cand >= high {
                if high.isFinite {
                    cand = low > 0.0 ? (0.5 * (low + high)) : (0.5 * high)
                } else {
                    cand = max(curX * 2.0, low + 1.0)
                }
            }
            if abs(cand - curX) <= epsilon * max(cand, tinyVal)
                || (high.isFinite && (high - low) <= epsilon * max(cand, tinyVal)) {
                return cand
            }
            curX = cand
        }
        return curX
    }

    private static func initialGammaGuess(
        prob: Double,
        comp: Double,
        shape: Double,
        lgShape: Double
    ) throws(ExcelError) -> Double {
        if shape >= 1.0 {
            let zVal = prob <= 0.5
                ? (try inverseStdNormal(p: prob))
                : -(try inverseStdNormal(p: comp))
            let nineA = 9.0 * shape
            let wilson = 1.0 - 1.0 / nineA + zVal * Foundation.sqrt(1.0 / nineA)
            if wilson > 0.15 {
                return max(tinyVal, shape * wilson * wilson * wilson)
            }
        }
        let logGammaA1 = lgShape + Foundation.log(shape)
        if prob < 0.5 || shape < 1.0 {
            let logGuess = (Foundation.log(max(prob, tinyVal)) + logGammaA1) / shape
            if logGuess < 20.0 {
                let guess = Foundation.exp(max(-700.0, logGuess))
                if guess > 0.0 && guess < shape + 0.5 {
                    return guess
                }
            }
        }
        let negLogQ = -Foundation.log(max(comp, tinyVal))
        let est = negLogQ + (shape - 1.0) * Foundation.log(max(1.0, negLogQ)) - lgShape
        return max(1.0e-12, est)
    }

    static func inverseChiSquareP(p prob: Double, df deg: Double) throws(ExcelError) -> Double {
        guard deg.isFinite, deg >= 1.0 else {
            throw ExcelError.num
        }
        return 2.0 * (try inverseIncompleteGamma(p: prob, q: 1.0 - prob, a: 0.5 * deg))
    }

    static func incompleteBeta(x val: Double, a alpha: Double, b beta: Double) throws(ExcelError) -> Double {
        guard val.isFinite, alpha.isFinite, beta.isFinite,
              alpha > 0.0, beta > 0.0, val >= 0.0, val <= 1.0 else {
            throw ExcelError.num
        }
        if val == 0.0 {
            return 0.0
        }
        if val == 1.0 {
            return 1.0
        }
        let logBeta = (try logGamma(alpha)) + (try logGamma(beta)) - (try logGamma(alpha + beta))
        let logBt = alpha * Foundation.log(val) + beta * Foundation.log1p(-val) - logBeta
        let threshold = (alpha + 1.0) / (alpha + beta + 2.0)
        if val < threshold {
            let cfVal = betaContinuedFraction(val: val, alpha: alpha, beta: beta)
            guard cfVal > 0.0 else {
                return 0.0
            }
            let logRes = logBt + Foundation.log(cfVal) - Foundation.log(alpha)
            return logRes < -745.0 ? 0.0 : min(1.0, max(0.0, Foundation.exp(logRes)))
        }
        let cfVal = betaContinuedFraction(val: 1.0 - val, alpha: beta, beta: alpha)
        guard cfVal > 0.0 else {
            return 1.0
        }
        let logRes = logBt + Foundation.log(cfVal) - Foundation.log(beta)
        let tail = logRes < -745.0 ? 0.0 : Foundation.exp(logRes)
        return min(1.0, max(0.0, 1.0 - tail))
    }

    private static func betaContinuedFraction(val: Double, alpha: Double, beta: Double) -> Double {
        let qab = alpha + beta
        let qap = alpha + 1.0
        let qam = alpha - 1.0
        var cVal = 1.0
        var dVal = 1.0 - qab * val / qap
        if abs(dVal) < tinyVal {
            dVal = tinyVal
        }
        dVal = 1.0 / dVal
        var hVal = dVal

        for step in 1...500 {
            let mVal = Double(step)
            let twoM = 2.0 * mVal
            let evenTerm = mVal * (beta - mVal) * val / ((qam + twoM) * (alpha + twoM))
            dVal = 1.0 + evenTerm * dVal
            if abs(dVal) < tinyVal {
                dVal = tinyVal
            }
            cVal = 1.0 + evenTerm / cVal
            if abs(cVal) < tinyVal {
                cVal = tinyVal
            }
            dVal = 1.0 / dVal
            hVal *= dVal * cVal

            let oddTerm = -(alpha + mVal) * (qab + mVal) * val / ((alpha + twoM) * (qap + twoM))
            dVal = 1.0 + oddTerm * dVal
            if abs(dVal) < tinyVal {
                dVal = tinyVal
            }
            cVal = 1.0 + oddTerm / cVal
            if abs(cVal) < tinyVal {
                cVal = tinyVal
            }
            dVal = 1.0 / dVal
            let delta = dVal * cVal
            hVal *= delta
            if abs(delta - 1.0) <= 1.0e-16 {
                break
            }
        }
        return hVal
    }

    static func inverseIncompleteBeta(p prob: Double, a alpha: Double, b beta: Double) throws(ExcelError) -> Double {
        guard prob.isFinite, alpha.isFinite, beta.isFinite,
              prob >= 0.0, prob <= 1.0, alpha > 0.0, beta > 0.0 else {
            throw ExcelError.num
        }
        if prob == 0.0 {
            return 0.0
        }
        if prob == 1.0 {
            return 1.0
        }
        let logBeta = (try logGamma(alpha)) + (try logGamma(beta)) - (try logGamma(alpha + beta))
        var curX = try initialBetaGuess(prob: prob, alpha: alpha, beta: beta)
        curX = min(1.0 - 1.0e-16, max(tinyVal, curX))
        var low = 0.0
        var high = 1.0

        for _ in 0..<80 {
            let err = (try incompleteBeta(x: curX, a: alpha, b: beta)) - prob
            if err == 0.0 {
                return curX
            }
            if err < 0.0 {
                low = max(low, curX)
            } else {
                high = min(high, curX)
            }
            let logPdf = (alpha - 1.0) * Foundation.log(curX)
                + (beta - 1.0) * Foundation.log1p(-curX)
                - logBeta
            let pdf = logPdf > -745.0 ? Foundation.exp(logPdf) : 0.0
            var cand: Double
            if pdf > 0.0 && pdf.isFinite {
                let delta = err / pdf
                let slopeRatio = (alpha - 1.0) / curX - (beta - 1.0) / (1.0 - curX)
                let denom = 1.0 - 0.5 * delta * slopeRatio
                let step = denom > 0.1 ? (delta / denom) : delta
                cand = curX - step
            } else {
                cand = Double.nan
            }
            if !cand.isFinite || cand <= low || cand >= high {
                cand = 0.5 * (low + high)
            }
            if abs(cand - curX) <= epsilon * max(cand, tinyVal)
                || (high - low) <= epsilon * max(cand, tinyVal) {
                return cand
            }
            curX = cand
        }
        return curX
    }

    private static func initialBetaGuess(prob: Double, alpha: Double, beta: Double) throws(ExcelError) -> Double {
        if alpha >= 1.0 && beta >= 1.0 {
            let zVal = try inverseStdNormal(p: prob)
            let alVal = (zVal * zVal - 3.0) / 6.0
            let invA = 1.0 / (2.0 * alpha - 1.0)
            let invB = 1.0 / (2.0 * beta - 1.0)
            let hVal = 2.0 / (invA + invB)
            let wVal = (zVal * Foundation.sqrt(alVal + hVal) / hVal)
                - (invB - invA) * (alVal + 5.0 / 6.0 - 2.0 / (3.0 * hVal))
            return alpha / (alpha + beta * Foundation.exp(2.0 * wVal))
        }
        let lna = Foundation.log(alpha / (alpha + beta))
        let lnb = Foundation.log(beta / (alpha + beta))
        let tVal = Foundation.exp(alpha * lna) / alpha
        let uVal = Foundation.exp(beta * lnb) / beta
        let wVal = tVal + uVal
        if prob < tVal / wVal {
            return Foundation.pow(alpha * wVal * prob, 1.0 / alpha)
        }
        return 1.0 - Foundation.pow(beta * wVal * (1.0 - prob), 1.0 / beta)
    }

    static func logChoose(total: Double, choose: Double) throws(ExcelError) -> Double {
        let lgTotal = try logGamma(total + 1.0)
        let lgChoose = try logGamma(choose + 1.0)
        let lgRem = try logGamma(total - choose + 1.0)
        return lgTotal - lgChoose - lgRem
    }
}

// MARK: - Supporting Value Types

enum CallableAggregator: Sendable {
    case lambda(LambdaClosure)
    case etaFunction(String)
}

private struct CivilDate: Sendable {
    let year: Int
    let month: Int
    let day: Int
}

private struct ComplexValue: Sendable {
    let real: Double
    let imag: Double
    let unit: String
}

private struct OLSFitResult: Sendable {
    let slopes: [Double]
    let intercept: Double
    let slopeSEs: [Double]
    let interceptSE: Double?
    let rSquared: Double
    let seY: Double?
    let fStat: Double?
    let degFreedom: Int
    let ssReg: Double
    let ssResid: Double
}

private struct OLSInputData: Sendable {
    let yVec: [Double]
    let xRows: [[Double]]
    let numObs: Int
    let numPreds: Int
    let rowOriented: Bool
    let rectGrid: Bool
}

private struct GroupKey: Hashable, Sendable {
    let normalized: [NormalizedKeyAtom]
}

private enum NormalizedKeyAtom: Hashable, Sendable {
    case blank
    case number(Int64)
    case text(String)
    case boolean(Bool)
    case error(ExcelError)
}

private struct GroupEntry: Sendable {
    let displayKey: [ScalarValue]
    var rowIndices: [Int]
}

private struct GroupByConfig: Sendable {
    let rowFields: [[ScalarValue]]
    let values: [[ScalarValue]]
    let aggregator: CallableAggregator
    let showHeaders: Bool
    let rowHeaders: [ScalarValue]
    let valHeaders: [ScalarValue]
    let totalDepth: Int
    let sortSpecs: [Int]
}

private struct PivotByConfig: Sendable {
    let rowFields: [[ScalarValue]]
    let colFields: [[ScalarValue]]
    let values: [[ScalarValue]]
    let aggregator: CallableAggregator
    let showHeaders: Bool
    let rowHeaders: [ScalarValue]
    let colHeaders: [ScalarValue]
    let valHeaders: [ScalarValue]
    let rowTotalDepth: Int
    let rowSortSpecs: [Int]
    let colTotalDepth: Int
    let colSortSpecs: [Int]
}

// MARK: - East Asian & Thai Text Tables

private enum EastAsianTextTables {
    static let fullToHalfKatakana: [UInt32: [UInt32]] = [
        0x3002: [0xFF61], 0x300C: [0xFF62], 0x300D: [0xFF63], 0x3001: [0xFF64],
        0x30FB: [0xFF65], 0x30F2: [0xFF66], 0x30A1: [0xFF67], 0x30A3: [0xFF68],
        0x30A5: [0xFF69], 0x30A7: [0xFF6A], 0x30A9: [0xFF6B], 0x30E3: [0xFF6C],
        0x30E5: [0xFF6D], 0x30E7: [0xFF6E], 0x30C3: [0xFF6F], 0x30FC: [0xFF70],
        0x30A2: [0xFF71], 0x30A4: [0xFF72], 0x30A6: [0xFF73], 0x30A8: [0xFF74],
        0x30AA: [0xFF75], 0x30AB: [0xFF76], 0x30AD: [0xFF77], 0x30AF: [0xFF78],
        0x30B1: [0xFF79], 0x30B3: [0xFF7A], 0x30B5: [0xFF7B], 0x30B7: [0xFF7C],
        0x30B9: [0xFF7D], 0x30BB: [0xFF7E], 0x30BD: [0xFF7F], 0x30BF: [0xFF80],
        0x30C1: [0xFF81], 0x30C4: [0xFF82], 0x30C6: [0xFF83], 0x30C8: [0xFF84],
        0x30CA: [0xFF85], 0x30CB: [0xFF86], 0x30CC: [0xFF87], 0x30CD: [0xFF88],
        0x30CE: [0xFF89], 0x30CF: [0xFF8A], 0x30D2: [0xFF8B], 0x30D5: [0xFF8C],
        0x30D8: [0xFF8D], 0x30DB: [0xFF8E], 0x30DE: [0xFF8F], 0x30DF: [0xFF90],
        0x30E0: [0xFF91], 0x30E1: [0xFF92], 0x30E2: [0xFF93], 0x30E4: [0xFF94],
        0x30E6: [0xFF95], 0x30E8: [0xFF96], 0x30E9: [0xFF97], 0x30EA: [0xFF98],
        0x30EB: [0xFF99], 0x30EC: [0xFF9A], 0x30ED: [0xFF9B], 0x30EF: [0xFF9C],
        0x30F3: [0xFF9D], 0x309B: [0xFF9E], 0x3099: [0xFF9E], 0x309C: [0xFF9F],
        0x309A: [0xFF9F],
        // Voiced (dakuten)
        0x30AC: [0xFF76, 0xFF9E], 0x30AE: [0xFF77, 0xFF9E], 0x30B0: [0xFF78, 0xFF9E],
        0x30B2: [0xFF79, 0xFF9E], 0x30B4: [0xFF7A, 0xFF9E], 0x30B6: [0xFF7B, 0xFF9E],
        0x30B8: [0xFF7C, 0xFF9E], 0x30BA: [0xFF7D, 0xFF9E], 0x30BC: [0xFF7E, 0xFF9E],
        0x30BE: [0xFF7F, 0xFF9E], 0x30C0: [0xFF80, 0xFF9E], 0x30C2: [0xFF81, 0xFF9E],
        0x30C5: [0xFF82, 0xFF9E], 0x30C7: [0xFF83, 0xFF9E], 0x30C9: [0xFF84, 0xFF9E],
        0x30D0: [0xFF8A, 0xFF9E], 0x30D3: [0xFF8B, 0xFF9E], 0x30D6: [0xFF8C, 0xFF9E],
        0x30D9: [0xFF8D, 0xFF9E], 0x30DC: [0xFF8E, 0xFF9E], 0x30F4: [0xFF73, 0xFF9E],
        0x30F7: [0xFF9C, 0xFF9E], 0x30FA: [0xFF66, 0xFF9E],
        // Semi-voiced (handakuten)
        0x30D1: [0xFF8A, 0xFF9F], 0x30D4: [0xFF8B, 0xFF9F], 0x30D7: [0xFF8C, 0xFF9F],
        0x30DA: [0xFF8D, 0xFF9F], 0x30DD: [0xFF8E, 0xFF9F]
    ]

    static let halfToFullKatakana: [UInt32: UInt32] = [
        0xFF61: 0x3002, 0xFF62: 0x300C, 0xFF63: 0x300D, 0xFF64: 0x3001,
        0xFF65: 0x30FB, 0xFF66: 0x30F2, 0xFF67: 0x30A1, 0xFF68: 0x30A3,
        0xFF69: 0x30A5, 0xFF6A: 0x30A7, 0xFF6B: 0x30A9, 0xFF6C: 0x30E3,
        0xFF6D: 0x30E5, 0xFF6E: 0x30E7, 0xFF6F: 0x30C3, 0xFF70: 0x30FC,
        0xFF71: 0x30A2, 0xFF72: 0x30A4, 0xFF73: 0x30A6, 0xFF74: 0x30A8,
        0xFF75: 0x30AA, 0xFF76: 0x30AB, 0xFF77: 0x30AD, 0xFF78: 0x30AF,
        0xFF79: 0x30B1, 0xFF7A: 0x30B3, 0xFF7B: 0x30B5, 0xFF7C: 0x30B7,
        0xFF7D: 0x30B9, 0xFF7E: 0x30BB, 0xFF7F: 0x30BD, 0xFF80: 0x30BF,
        0xFF81: 0x30C1, 0xFF82: 0x30C4, 0xFF83: 0x30C6, 0xFF84: 0x30C8,
        0xFF85: 0x30CA, 0xFF86: 0x30CB, 0xFF87: 0x30CC, 0xFF88: 0x30CD,
        0xFF89: 0x30CE, 0xFF8A: 0x30CF, 0xFF8B: 0x30D2, 0xFF8C: 0x30D5,
        0xFF8D: 0x30D8, 0xFF8E: 0x30DB, 0xFF8F: 0x30DE, 0xFF90: 0x30DF,
        0xFF91: 0x30E0, 0xFF92: 0x30E1, 0xFF93: 0x30E2, 0xFF94: 0x30E4,
        0xFF95: 0x30E6, 0xFF96: 0x30E8, 0xFF97: 0x30E9, 0xFF98: 0x30EA,
        0xFF99: 0x30EB, 0xFF9A: 0x30EC, 0x30ED: 0x30ED, 0xFF9C: 0x30EF,
        0xFF9D: 0x30F3, 0xFF9E: 0x309B, 0xFF9F: 0x309C
    ]

    static let dakutenCompose: [UInt32: UInt32] = [
        0xFF76: 0x30AC, 0xFF77: 0x30AE, 0xFF78: 0x30B0, 0xFF79: 0x30B2, 0xFF7A: 0x30B4,
        0xFF7B: 0x30B6, 0xFF7C: 0x30B8, 0xFF7D: 0x30BA, 0xFF7E: 0x30BC, 0xFF7F: 0x30BE,
        0xFF80: 0x30C0, 0xFF81: 0x30C2, 0xFF82: 0x30C5, 0xFF83: 0x30C7, 0xFF84: 0x30C9,
        0xFF8A: 0x30D0, 0xFF8B: 0x30D3, 0xFF8C: 0x30D6, 0xFF8D: 0x30D9, 0xFF8E: 0x30DC,
        0xFF73: 0x30F4, 0xFF9C: 0x30F7, 0xFF66: 0x30FA
    ]

    static let handakutenCompose: [UInt32: UInt32] = [
        0xFF8A: 0x30D1, 0xFF8B: 0x30D4, 0xFF8C: 0x30D7, 0xFF8D: 0x30DA, 0xFF8E: 0x30DD
    ]

    static let thaiDigits: [String] = [
        "ศูนย์", "หนึ่ง", "สอง", "สาม", "สี่", "ห้า", "หก", "เจ็ด", "แปด", "เก้า"
    ]

    static let thaiPositions: [String] = [
        "", "สิบ", "ร้อย", "พัน", "หมื่น", "แสน"
    ]

    static func convertToASC(_ input: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in input.unicodeScalars {
            let code = scalar.value
            if code == 0x3000 {
                if let spc = UnicodeScalar(0x0020) {
                    result.append(spc)
                }
            } else if code >= 0xFF01 && code <= 0xFF5E {
                if let ascii = UnicodeScalar(code - 0xFEE0) {
                    result.append(ascii)
                }
            } else if code == 0xFFE5 {
                if let yen = UnicodeScalar(0x00A5) {
                    result.append(yen)
                }
            } else if let mapped = fullToHalfKatakana[code] {
                for subCode in mapped {
                    if let subScalar = UnicodeScalar(subCode) {
                        result.append(subScalar)
                    }
                }
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    static func convertToJIS(_ input: String) -> String {
        let scalars = Array(input.unicodeScalars)
        var result = String.UnicodeScalarView()
        var idx = 0
        while idx < scalars.count {
            let code = scalars[idx].value
            let nextCode: UInt32? = (idx + 1 < scalars.count) ? scalars[idx + 1].value : nil
            if nextCode == 0xFF9E, let composed = dakutenCompose[code], let out = UnicodeScalar(composed) {
                result.append(out)
                idx += 2
                continue
            }
            if nextCode == 0xFF9F, let composed = handakutenCompose[code], let out = UnicodeScalar(composed) {
                result.append(out)
                idx += 2
                continue
            }
            if code == 0x0020 {
                if let fullSpace = UnicodeScalar(0x3000) {
                    result.append(fullSpace)
                }
            } else if code >= 0x0021 && code <= 0x007E {
                if let fullAscii = UnicodeScalar(code + 0xFEE0) {
                    result.append(fullAscii)
                }
            } else if code == 0x00A5 {
                if let fullYen = UnicodeScalar(0xFFE5) {
                    result.append(fullYen)
                }
            } else if let fullKata = halfToFullKatakana[code], let out = UnicodeScalar(fullKata) {
                result.append(out)
            } else {
                result.append(scalars[idx])
            }
            idx += 1
        }
        return String(result)
    }

    static func formatBahtText(_ number: Double) throws(ExcelError) -> String {
        guard number.isFinite else {
            throw ExcelError.value
        }
        let isNeg = number < 0.0
        let absVal = abs(number)
        guard absVal < 1.0e21 else {
            throw ExcelError.num
        }
        let formatted = String(format: "%.2f", absVal)
        let parts = formatted.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw ExcelError.value
        }
        let intDigitsStr = String(parts[0]).drop(while: { $0 == "0" })
        let bahtStr = intDigitsStr.isEmpty ? "0" : String(intDigitsStr)
        let satangVal = Int(parts[1]) ?? 0

        if bahtStr == "0" && satangVal == 0 {
            return "ศูนย์บาทถ้วน"
        }
        let prefix = isNeg ? "ลบ" : ""
        let satangDigits = String(format: "%d", satangVal)
        if bahtStr == "0" {
            return prefix + spellThaiIntegerDigits(satangDigits) + "สตางค์"
        }
        let bahtWords = spellThaiIntegerDigits(bahtStr)
        if satangVal == 0 {
            return prefix + bahtWords + "บาทถ้วน"
        }
        return prefix + bahtWords + "บาท" + spellThaiIntegerDigits(satangDigits) + "สตางค์"
    }

    private static func spellThaiIntegerDigits(_ digitStr: String) -> String {
        let chars = Array(digitStr)
        let totalLen = chars.count
        if totalLen == 1 && chars[0] == "0" {
            return thaiDigits[0]
        }
        let numGroups = (totalLen + 5) / 6
        var output = ""
        for grp in 0..<numGroups {
            let endIdx = totalLen - (numGroups - 1 - grp) * 6
            let startIdx = max(0, endIdx - 6)
            let slice = Array(chars[startIdx..<endIdx])
            var groupVal = 0
            for ch in slice {
                groupVal = groupVal * 10 + (Int(String(ch)) ?? 0)
            }
            if groupVal > 0 {
                output += spellThaiSixDigitGroup(slice, groupVal: groupVal)
            }
            if grp < numGroups - 1 {
                output += "ล้าน"
            }
        }
        return output
    }

    private static func spellThaiSixDigitGroup(_ slice: [Character], groupVal: Int) -> String {
        var text = ""
        let len = slice.count
        for idx in 0..<len {
            let digit = Int(String(slice[idx])) ?? 0
            if digit == 0 {
                continue
            }
            let pos = len - 1 - idx
            if pos == 1 {
                if digit == 1 {
                    text += "สิบ"
                } else if digit == 2 {
                    text += "ยี่สิบ"
                } else {
                    text += thaiDigits[digit] + "สิบ"
                }
            } else if pos == 0 {
                if digit == 1 && groupVal > 1 {
                    text += "เอ็ด"
                } else {
                    text += thaiDigits[digit]
                }
            } else {
                text += thaiDigits[digit] + thaiPositions[pos]
            }
        }
        return text
    }
}

// MARK: - FormulaEvaluationEngine Extension

extension FormulaEvaluationEngine {
    private static let supportedEtaNames: Set<String> = [
        "SUM", "AVERAGE", "COUNT", "COUNTA", "MAX", "MIN", "PRODUCT", "MEDIAN",
        "STDEV", "STDEV.S", "STDEVP", "STDEV.P", "VAR", "VAR.S", "VARP", "VAR.P",
        "PERCENTOF", "ARRAYTOTEXT", "CONCAT", "SINGLE"
    ]

    mutating func evaluateExtendedExcel365Function(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        let canonical = Self.stripExcelFunctionPrefix(name)
        if let distVal = try evaluateDistributionOrSpecialMath(name: canonical, arguments: arguments, context: context) {
            return distVal
        }
        if let statVal = try evaluateStatsOrRegression(name: canonical, arguments: arguments, context: context) {
            return statVal
        }
        if let dynVal = try evaluateDynamicGrouping(name: canonical, arguments: arguments, context: context) {
            return dynVal
        }
        if let txtVal = try evaluateRegexOrEastAsianText(name: canonical, arguments: arguments, context: context) {
            return txtVal
        }
        if let dbVal = try evaluateDatabaseFunction(name: canonical, arguments: arguments, context: context) {
            return dbVal
        }
        if let finVal = try evaluateFinancialComplexOrRef(name: canonical, arguments: arguments, context: context) {
            return finVal
        }
        return nil
    }

    private static func stripExcelFunctionPrefix(_ rawName: String) -> String {
        var upper = rawName.uppercased()
        if upper.hasPrefix("_XLFN._XLETA.") {
            upper.removeFirst("_XLFN._XLETA.".count)
        } else if upper.hasPrefix("_XLFN.") {
            upper.removeFirst("_XLFN.".count)
        } else if upper.hasPrefix("_XLETA.") {
            upper.removeFirst("_XLETA.".count)
        }
        return upper
    }

    // MARK: - 1. Probability Distributions & Special Math Dispatcher

    private mutating func evaluateDistributionOrSpecialMath(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "GAMMA":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.number(try SpecialMath.gamma(val)))
        case "GAMMALN", "GAMMALN.PRECISE":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.number(try SpecialMath.logGamma(val)))
        case "GAUSS":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            let res = 0.5 * SpecialMath.erf(val / 2.0.squareRoot())
            return FormulaValue.scalar(ScalarValue.number(res))
        case "PHI":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.number(SpecialMath.stdNormalPDF(val)))
        case "ERF":
            return try evalErf(arguments: arguments, context: context)
        case "ERF.PRECISE":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.number(SpecialMath.erf(val)))
        case "ERFC", "ERFC.PRECISE":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.number(SpecialMath.erfc(val)))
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

    private mutating func evalErf(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...2)
        let lower = try argNumber(arguments, 0, context: context)
        guard lower.isFinite else {
            throw ExcelError.num
        }
        if arguments.count == 1 || isOmittedArg(arguments, 1) {
            return FormulaValue.scalar(ScalarValue.number(SpecialMath.erf(lower)))
        }
        let upper = try argNumber(arguments, 1, context: context)
        guard upper.isFinite else {
            throw ExcelError.num
        }
        let res: Double
        if lower > 1.0 && upper > 1.0 {
            res = SpecialMath.erfc(lower) - SpecialMath.erfc(upper)
        } else if lower < -1.0 && upper < -1.0 {
            res = SpecialMath.erfc(-upper) - SpecialMath.erfc(-lower)
        } else {
            res = SpecialMath.erf(upper) - SpecialMath.erf(lower)
        }
        return FormulaValue.scalar(ScalarValue.number(res))
    }

    private mutating func evalChiSquareFamily(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "CHISQ.DIST":
            try requireArgs(arguments, 3)
            let val = try argNumber(arguments, 0, context: context)
            let degRaw = try argNumber(arguments, 1, context: context)
            let cumulative = try argBool(arguments, 2, context: context)
            let deg = Foundation.trunc(degRaw)
            guard val.isFinite, deg.isFinite, val >= 0.0, deg >= 1.0, deg <= 1.0e10 else {
                throw ExcelError.num
            }
            if cumulative {
                let cdf = try SpecialMath.incompleteGammaP(a: 0.5 * deg, x: 0.5 * val)
                return FormulaValue.scalar(ScalarValue.number(cdf))
            }
            if val == 0.0 {
                if deg < 2.0 {
                    throw ExcelError.num
                }
                return FormulaValue.scalar(ScalarValue.number(deg == 2.0 ? 0.5 : 0.0))
            }
            let halfDf = 0.5 * deg
            let logPdf = (halfDf - 1.0) * Foundation.log(val)
                - 0.5 * val
                - halfDf * Foundation.log(2.0)
                - (try SpecialMath.logGamma(halfDf))
            return FormulaValue.scalar(ScalarValue.number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf)))

        case "CHISQ.DIST.RT", "CHISQ", "CHIDIST":
            try requireArgs(arguments, 2)
            let val = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard val.isFinite, deg.isFinite, val >= 0.0, deg >= 1.0, deg <= 1.0e10 else {
                throw ExcelError.num
            }
            let tail = try SpecialMath.incompleteGammaQ(a: 0.5 * deg, x: 0.5 * val)
            return FormulaValue.scalar(ScalarValue.number(tail))

        case "CHISQ.INV":
            try requireArgs(arguments, 2)
            let prob = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard prob.isFinite, deg.isFinite, prob >= 0.0, prob < 1.0, deg >= 1.0, deg <= 1.0e10 else {
                throw ExcelError.num
            }
            let inv = try SpecialMath.inverseChiSquareP(p: prob, df: deg)
            return FormulaValue.scalar(ScalarValue.number(inv))

        default: // CHISQ.INV.RT, CHIINV
            try requireArgs(arguments, 2)
            let tailProb = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard tailProb.isFinite, deg.isFinite, tailProb > 0.0, tailProb <= 1.0, deg >= 1.0, deg <= 1.0e10 else {
                throw ExcelError.num
            }
            if tailProb == 1.0 {
                return FormulaValue.scalar(ScalarValue.number(0.0))
            }
            let inv = 2.0 * (try SpecialMath.inverseIncompleteGamma(p: 1.0 - tailProb, q: tailProb, a: 0.5 * deg))
            return FormulaValue.scalar(ScalarValue.number(inv))
        }
    }

    private mutating func evalBetaFamily(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        if name == "BETA.DIST" {
            try requireArgs(arguments, 4...6)
            let val = try argNumber(arguments, 0, context: context)
            let alpha = try argNumber(arguments, 1, context: context)
            let beta = try argNumber(arguments, 2, context: context)
            let cumulative = try argBool(arguments, 3, context: context)
            let lowA = try argNumber(arguments, 4, default: 0.0, context: context)
            let highB = try argNumber(arguments, 5, default: 1.0, context: context)
            guard alpha > 0.0, beta > 0.0, lowA < highB, val >= lowA, val <= highB else {
                throw ExcelError.num
            }
            let width = highB - lowA
            let unitX = (val - lowA) / width
            if cumulative {
                let cdf = try SpecialMath.incompleteBeta(x: unitX, a: alpha, b: beta)
                return FormulaValue.scalar(ScalarValue.number(cdf))
            }
            if unitX == 0.0 {
                if alpha < 1.0 {
                    throw ExcelError.num
                }
                return FormulaValue.scalar(ScalarValue.number(alpha == 1.0 ? (beta / width) : 0.0))
            }
            if unitX == 1.0 {
                if beta < 1.0 {
                    throw ExcelError.num
                }
                return FormulaValue.scalar(ScalarValue.number(beta == 1.0 ? (alpha / width) : 0.0))
            }
            let logBeta = (try SpecialMath.logGamma(alpha))
                + (try SpecialMath.logGamma(beta))
                - (try SpecialMath.logGamma(alpha + beta))
            let logPdf = (alpha - 1.0) * Foundation.log(unitX)
                + (beta - 1.0) * Foundation.log1p(-unitX)
                - logBeta
                - Foundation.log(width)
            return FormulaValue.scalar(ScalarValue.number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf)))
        }
        try requireArgs(arguments, 3...5)
        let prob = try argNumber(arguments, 0, context: context)
        let alpha = try argNumber(arguments, 1, context: context)
        let beta = try argNumber(arguments, 2, context: context)
        let lowA = try argNumber(arguments, 3, default: 0.0, context: context)
        let highB = try argNumber(arguments, 4, default: 1.0, context: context)
        guard prob >= 0.0, prob <= 1.0, alpha > 0.0, beta > 0.0, lowA < highB else {
            throw ExcelError.num
        }
        let unitInv = try SpecialMath.inverseIncompleteBeta(p: prob, a: alpha, b: beta)
        return FormulaValue.scalar(ScalarValue.number(lowA + (highB - lowA) * unitInv))
    }

    private mutating func evalStudentTFamily(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "T.DIST":
            try requireArgs(arguments, 3)
            let val = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let cumulative = try argBool(arguments, 2, context: context)
            guard val.isFinite, deg.isFinite, deg >= 1.0 else {
                throw ExcelError.num
            }
            if !cumulative {
                let logPdf = (try SpecialMath.logGamma(0.5 * (deg + 1.0)))
                    - (try SpecialMath.logGamma(0.5 * deg))
                    - 0.5 * Foundation.log(deg * Double.pi)
                    - 0.5 * (deg + 1.0) * Foundation.log1p((val * val) / deg)
                return FormulaValue.scalar(ScalarValue.number(Foundation.exp(logPdf)))
            }
            let uVal = deg / (deg + val * val)
            let ibVal = try SpecialMath.incompleteBeta(x: uVal, a: 0.5 * deg, b: 0.5)
            let cdf = val >= 0.0 ? (1.0 - 0.5 * ibVal) : (0.5 * ibVal)
            return FormulaValue.scalar(ScalarValue.number(cdf))

        case "T.DIST.2T":
            try requireArgs(arguments, 2)
            let val = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard val.isFinite, deg.isFinite, val >= 0.0, deg >= 1.0 else {
                throw ExcelError.num
            }
            let ibVal = try SpecialMath.incompleteBeta(x: deg / (deg + val * val), a: 0.5 * deg, b: 0.5)
            return FormulaValue.scalar(ScalarValue.number(ibVal))

        case "T.DIST.RT":
            try requireArgs(arguments, 2)
            let val = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard val.isFinite, deg.isFinite, deg >= 1.0 else {
                throw ExcelError.num
            }
            let ibVal = try SpecialMath.incompleteBeta(x: deg / (deg + val * val), a: 0.5 * deg, b: 0.5)
            let rtVal = val >= 0.0 ? (0.5 * ibVal) : (1.0 - 0.5 * ibVal)
            return FormulaValue.scalar(ScalarValue.number(rtVal))

        case "TDIST":
            try requireArgs(arguments, 3)
            let val = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let tails = Foundation.trunc(try argNumber(arguments, 2, context: context))
            guard val.isFinite, deg.isFinite, val >= 0.0, deg >= 1.0, tails == 1.0 || tails == 2.0 else {
                throw ExcelError.num
            }
            let ibVal = try SpecialMath.incompleteBeta(x: deg / (deg + val * val), a: 0.5 * deg, b: 0.5)
            return FormulaValue.scalar(ScalarValue.number(tails == 1.0 ? 0.5 * ibVal : ibVal))

        case "T.INV":
            try requireArgs(arguments, 2)
            let prob = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard prob.isFinite, deg.isFinite, prob > 0.0, prob < 1.0, deg >= 1.0 else {
                throw ExcelError.num
            }
            if prob == 0.5 {
                return FormulaValue.scalar(ScalarValue.number(0.0))
            }
            let twoTail = 2.0 * min(prob, 1.0 - prob)
            let mag = try Self.studentTQuantileTwoTail(prob2T: twoTail, deg: deg)
            return FormulaValue.scalar(ScalarValue.number(prob < 0.5 ? -mag : mag))

        case "T.INV.2T", "TINV":
            try requireArgs(arguments, 2)
            let prob = try argNumber(arguments, 0, context: context)
            let deg = Foundation.trunc(try argNumber(arguments, 1, context: context))
            guard prob.isFinite, deg.isFinite, prob > 0.0, prob <= 1.0, deg >= 1.0 else {
                throw ExcelError.num
            }
            let mag = try Self.studentTQuantileTwoTail(prob2T: prob, deg: deg)
            return FormulaValue.scalar(ScalarValue.number(mag))

        default: // CONFIDENCE.T
            try requireArgs(arguments, 3)
            let alpha = try argNumber(arguments, 0, context: context)
            let stdDev = try argNumber(arguments, 1, context: context)
            let size = Foundation.trunc(try argNumber(arguments, 2, context: context))
            guard alpha.isFinite, stdDev.isFinite, size.isFinite,
                  alpha > 0.0, alpha < 1.0, stdDev > 0.0, size >= 1.0 else {
                throw ExcelError.num
            }
            if size < 2.0 {
                throw ExcelError.div0
            }
            let tCrit = try Self.studentTQuantileTwoTail(prob2T: alpha, deg: size - 1.0)
            return FormulaValue.scalar(ScalarValue.number(tCrit * stdDev / Foundation.sqrt(size)))
        }
    }

    private static func studentTQuantileTwoTail(prob2T: Double, deg: Double) throws(ExcelError) -> Double {
        if prob2T == 1.0 {
            return 0.0
        }
        if prob2T <= 0.5 {
            let uVal = try SpecialMath.inverseIncompleteBeta(p: prob2T, a: 0.5 * deg, b: 0.5)
            guard uVal > 0.0 else {
                throw ExcelError.num
            }
            return Foundation.sqrt(deg * (1.0 - uVal) / uVal)
        }
        let vVal = try SpecialMath.inverseIncompleteBeta(p: 1.0 - prob2T, a: 0.5, b: 0.5 * deg)
        return Foundation.sqrt(deg * vVal / (1.0 - vVal))
    }
    private mutating func evalFisherFFamily(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "F.DIST":
            try requireArgs(arguments, 4)
            let val = try argNumber(arguments, 0, context: context)
            let deg1 = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let deg2 = Foundation.trunc(try argNumber(arguments, 2, context: context))
            let cumulative = try argBool(arguments, 3, context: context)
            guard val.isFinite, deg1.isFinite, deg2.isFinite,
                  val >= 0.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else {
                throw ExcelError.num
            }
            if cumulative {
                let uVal = (deg1 * val) / (deg1 * val + deg2)
                let cdf = try SpecialMath.incompleteBeta(x: uVal, a: 0.5 * deg1, b: 0.5 * deg2)
                return FormulaValue.scalar(ScalarValue.number(cdf))
            }
            if val == 0.0 {
                if deg1 < 2.0 {
                    throw ExcelError.num
                }
                return FormulaValue.scalar(ScalarValue.number(deg1 == 2.0 ? 1.0 : 0.0))
            }
            let half1 = 0.5 * deg1
            let half2 = 0.5 * deg2
            let logBeta = (try SpecialMath.logGamma(half1))
                + (try SpecialMath.logGamma(half2))
                - (try SpecialMath.logGamma(half1 + half2))
            let logPdf = half1 * Foundation.log(deg1 / deg2)
                + (half1 - 1.0) * Foundation.log(val)
                - (half1 + half2) * Foundation.log1p((deg1 / deg2) * val)
                - logBeta
            return FormulaValue.scalar(ScalarValue.number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf)))

        case "F.DIST.RT", "FDIST":
            try requireArgs(arguments, 3)
            let val = try argNumber(arguments, 0, context: context)
            let deg1 = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let deg2 = Foundation.trunc(try argNumber(arguments, 2, context: context))
            guard val.isFinite, deg1.isFinite, deg2.isFinite,
                  val >= 0.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else {
                throw ExcelError.num
            }
            let vVal = deg2 / (deg1 * val + deg2)
            let rtVal = try SpecialMath.incompleteBeta(x: vVal, a: 0.5 * deg2, b: 0.5 * deg1)
            return FormulaValue.scalar(ScalarValue.number(rtVal))

        case "F.INV":
            try requireArgs(arguments, 3)
            let prob = try argNumber(arguments, 0, context: context)
            let deg1 = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let deg2 = Foundation.trunc(try argNumber(arguments, 2, context: context))
            guard prob.isFinite, deg1.isFinite, deg2.isFinite,
                  prob >= 0.0, prob < 1.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else {
                throw ExcelError.num
            }
            if prob == 0.0 {
                return FormulaValue.scalar(ScalarValue.number(0.0))
            }
            let fVal: Double
            if prob <= 0.5 {
                let uVal = try SpecialMath.inverseIncompleteBeta(p: prob, a: 0.5 * deg1, b: 0.5 * deg2)
                fVal = (deg2 * uVal) / (deg1 * (1.0 - uVal))
            } else {
                let vVal = try SpecialMath.inverseIncompleteBeta(p: 1.0 - prob, a: 0.5 * deg2, b: 0.5 * deg1)
                fVal = (deg2 * (1.0 - vVal)) / (deg1 * vVal)
            }
            return FormulaValue.scalar(ScalarValue.number(fVal))

        default: // F.INV.RT, FINV
            try requireArgs(arguments, 3)
            let tailProb = try argNumber(arguments, 0, context: context)
            let deg1 = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let deg2 = Foundation.trunc(try argNumber(arguments, 2, context: context))
            guard tailProb.isFinite, deg1.isFinite, deg2.isFinite,
                  tailProb > 0.0, tailProb <= 1.0, deg1 >= 1.0, deg1 < 1.0e10, deg2 >= 1.0, deg2 < 1.0e10 else {
                throw ExcelError.num
            }
            if tailProb == 1.0 {
                return FormulaValue.scalar(ScalarValue.number(0.0))
            }
            let fVal: Double
            if tailProb <= 0.5 {
                let vVal = try SpecialMath.inverseIncompleteBeta(p: tailProb, a: 0.5 * deg2, b: 0.5 * deg1)
                fVal = (deg2 * (1.0 - vVal)) / (deg1 * vVal)
            } else {
                let uVal = try SpecialMath.inverseIncompleteBeta(p: 1.0 - tailProb, a: 0.5 * deg1, b: 0.5 * deg2)
                fVal = (deg2 * uVal) / (deg1 * (1.0 - uVal))
            }
            return FormulaValue.scalar(ScalarValue.number(fVal))
        }
    }

    private mutating func evalContinuousDistributions(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "WEIBULL.DIST", "WEIBULL":
            try requireArgs(arguments, 4)
            let val = try argNumber(arguments, 0, context: context)
            let alpha = try argNumber(arguments, 1, context: context)
            let beta = try argNumber(arguments, 2, context: context)
            let cumulative = try argBool(arguments, 3, context: context)
            guard val.isFinite, alpha.isFinite, beta.isFinite, val >= 0.0, alpha > 0.0, beta > 0.0 else {
                throw ExcelError.num
            }
            let scaled = val / beta
            if cumulative {
                let cdf = -Foundation.expm1(-Foundation.pow(scaled, alpha))
                return FormulaValue.scalar(ScalarValue.number(cdf))
            }
            if val == 0.0 {
                if alpha < 1.0 {
                    throw ExcelError.num
                }
                return FormulaValue.scalar(ScalarValue.number(alpha == 1.0 ? (1.0 / beta) : 0.0))
            }
            let pdf = (alpha / beta) * Foundation.pow(scaled, alpha - 1.0) * Foundation.exp(-Foundation.pow(scaled, alpha))
            return FormulaValue.scalar(ScalarValue.number(pdf))

        case "LOGNORM.DIST":
            try requireArgs(arguments, 4)
            let val = try argNumber(arguments, 0, context: context)
            let mean = try argNumber(arguments, 1, context: context)
            let stdDev = try argNumber(arguments, 2, context: context)
            let cumulative = try argBool(arguments, 3, context: context)
            guard val.isFinite, mean.isFinite, stdDev.isFinite, val > 0.0, stdDev > 0.0 else {
                throw ExcelError.num
            }
            let zVal = (Foundation.log(val) - mean) / stdDev
            if cumulative {
                return FormulaValue.scalar(ScalarValue.number(SpecialMath.stdNormalCDF(zVal)))
            }
            let pdf = SpecialMath.stdNormalPDF(zVal) / (val * stdDev)
            return FormulaValue.scalar(ScalarValue.number(pdf))

        case "LOGNORM.INV":
            try requireArgs(arguments, 3)
            let prob = try argNumber(arguments, 0, context: context)
            let mean = try argNumber(arguments, 1, context: context)
            let stdDev = try argNumber(arguments, 2, context: context)
            guard prob.isFinite, mean.isFinite, stdDev.isFinite, prob > 0.0, prob < 1.0, stdDev > 0.0 else {
                throw ExcelError.num
            }
            let zVal = try SpecialMath.inverseStdNormal(p: prob)
            let res = Foundation.exp(mean + stdDev * zVal)
            guard res.isFinite else {
                throw ExcelError.num
            }
            return FormulaValue.scalar(ScalarValue.number(res))

        case "GAMMA.DIST":
            try requireArgs(arguments, 4)
            let val = try argNumber(arguments, 0, context: context)
            let alpha = try argNumber(arguments, 1, context: context)
            let beta = try argNumber(arguments, 2, context: context)
            let cumulative = try argBool(arguments, 3, context: context)
            guard val.isFinite, alpha.isFinite, beta.isFinite, val >= 0.0, alpha > 0.0, beta > 0.0 else {
                throw ExcelError.num
            }
            if cumulative {
                let cdf = try SpecialMath.incompleteGammaP(a: alpha, x: val / beta)
                return FormulaValue.scalar(ScalarValue.number(cdf))
            }
            if val == 0.0 {
                if alpha < 1.0 {
                    throw ExcelError.num
                }
                return FormulaValue.scalar(ScalarValue.number(alpha == 1.0 ? (1.0 / beta) : 0.0))
            }
            let logPdf = (alpha - 1.0) * Foundation.log(val)
                - (val / beta)
                - alpha * Foundation.log(beta)
                - (try SpecialMath.logGamma(alpha))
            return FormulaValue.scalar(ScalarValue.number(logPdf < -745.0 ? 0.0 : Foundation.exp(logPdf)))

        default: // GAMMA.INV
            try requireArgs(arguments, 3)
            let prob = try argNumber(arguments, 0, context: context)
            let alpha = try argNumber(arguments, 1, context: context)
            let beta = try argNumber(arguments, 2, context: context)
            guard prob.isFinite, alpha.isFinite, beta.isFinite,
                  prob >= 0.0, prob < 1.0, alpha > 0.0, beta > 0.0 else {
                throw ExcelError.num
            }
            let inv = beta * (try SpecialMath.inverseIncompleteGamma(p: prob, q: 1.0 - prob, a: alpha))
            return FormulaValue.scalar(ScalarValue.number(inv))
        }
    }

    private mutating func evalDiscreteDistributions(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "HYPGEOM.DIST":
            try requireArgs(arguments, 5)
            let sampleS = Foundation.trunc(try argNumber(arguments, 0, context: context))
            let numSample = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let popS = Foundation.trunc(try argNumber(arguments, 2, context: context))
            let numPop = Foundation.trunc(try argNumber(arguments, 3, context: context))
            let cumulative = try argBool(arguments, 4, context: context)
            let minK = max(0.0, numSample - numPop + popS)
            let maxK = min(numSample, popS)
            guard numPop >= 1.0, numSample >= 0.0, numSample <= numPop,
                  popS >= 0.0, popS <= numPop, sampleS >= minK, sampleS <= maxK else {
                throw ExcelError.num
            }
            let logDenom = try SpecialMath.logChoose(total: numPop, choose: numSample)
            if !cumulative {
                let logNum = (try SpecialMath.logChoose(total: popS, choose: sampleS))
                    + (try SpecialMath.logChoose(total: numPop - popS, choose: numSample - sampleS))
                return FormulaValue.scalar(ScalarValue.number(Foundation.exp(logNum - logDenom)))
            }
            var sum = 0.0
            var cur = minK
            while cur <= sampleS {
                let logNum = (try SpecialMath.logChoose(total: popS, choose: cur))
                    + (try SpecialMath.logChoose(total: numPop - popS, choose: numSample - cur))
                sum += Foundation.exp(logNum - logDenom)
                cur += 1.0
            }
            return FormulaValue.scalar(ScalarValue.number(min(1.0, max(0.0, sum))))

        case "NEGBINOM.DIST":
            try requireArgs(arguments, 4)
            let numFail = Foundation.trunc(try argNumber(arguments, 0, context: context))
            let numSucc = Foundation.trunc(try argNumber(arguments, 1, context: context))
            let probS = try argNumber(arguments, 2, context: context)
            let cumulative = try argBool(arguments, 3, context: context)
            guard numFail >= 0.0, numSucc >= 1.0, probS >= 0.0, probS <= 1.0 else {
                throw ExcelError.num
            }
            if probS == 0.0 {
                return FormulaValue.scalar(ScalarValue.number(0.0))
            }
            if probS == 1.0 {
                let val = (cumulative || numFail == 0.0) ? 1.0 : 0.0
                return FormulaValue.scalar(ScalarValue.number(val))
            }
            if cumulative {
                let cdf = try SpecialMath.incompleteBeta(x: probS, a: numSucc, b: numFail + 1.0)
                return FormulaValue.scalar(ScalarValue.number(cdf))
            }
            let logPmf = (try SpecialMath.logChoose(total: numFail + numSucc - 1.0, choose: numFail))
                + numSucc * Foundation.log(probS)
                + numFail * Foundation.log1p(-probS)
            return FormulaValue.scalar(ScalarValue.number(Foundation.exp(logPmf)))

        case "BINOM.DIST.RANGE":
            try requireArgs(arguments, 3...4)
            let trials = Foundation.trunc(try argNumber(arguments, 0, context: context))
            let probS = try argNumber(arguments, 1, context: context)
            let lowS = Foundation.trunc(try argNumber(arguments, 2, context: context))
            let highS = arguments.count >= 4 && !isOmittedArg(arguments, 3)
                ? Foundation.trunc(try argNumber(arguments, 3, context: context))
                : lowS
            guard trials >= 0.0, probS >= 0.0, probS <= 1.0,
                  lowS >= 0.0, lowS <= trials, highS >= lowS, highS <= trials else {
                throw ExcelError.num
            }
            let res = try Self.binomialRangeProbability(trials: trials, probS: probS, lowS: lowS, highS: highS)
            return FormulaValue.scalar(ScalarValue.number(res))

        default: // BINOM.INV, CRITBINOM
            try requireArgs(arguments, 3)
            let trials = Foundation.trunc(try argNumber(arguments, 0, context: context))
            let probS = try argNumber(arguments, 1, context: context)
            let alpha = try argNumber(arguments, 2, context: context)
            guard trials >= 0.0, probS >= 0.0, probS <= 1.0, alpha >= 0.0, alpha <= 1.0 else {
                throw ExcelError.num
            }
            let crit = try Self.inverseBinomialCDF(trials: trials, probS: probS, alpha: alpha)
            return FormulaValue.scalar(ScalarValue.number(crit))
        }
    }

    private static func binomialRangeProbability(
        trials: Double,
        probS: Double,
        lowS: Double,
        highS: Double
    ) throws(ExcelError) -> Double {
        if probS == 0.0 {
            return lowS == 0.0 ? 1.0 : 0.0
        }
        if probS == 1.0 {
            return highS == trials ? 1.0 : 0.0
        }
        if highS - lowS <= 128.0 {
            var sum = 0.0
            var cur = lowS
            while cur <= highS {
                let logPmf = (try SpecialMath.logChoose(total: trials, choose: cur))
                    + cur * Foundation.log(probS)
                    + (trials - cur) * Foundation.log1p(-probS)
                sum += Foundation.exp(logPmf)
                cur += 1.0
            }
            return min(1.0, max(0.0, sum))
        }
        let cdfHigh = highS >= trials
            ? 1.0
            : (try SpecialMath.incompleteBeta(x: 1.0 - probS, a: trials - highS, b: highS + 1.0))
        let cdfBeforeLow = lowS <= 0.0
            ? 0.0
            : (try SpecialMath.incompleteBeta(x: 1.0 - probS, a: trials - lowS + 1.0, b: lowS))
        return min(1.0, max(0.0, cdfHigh - cdfBeforeLow))
    }

    private static func inverseBinomialCDF(trials: Double, probS: Double, alpha: Double) throws(ExcelError) -> Double {
        if alpha == 0.0 || trials == 0.0 || probS == 0.0 {
            return (probS == 0.0 && alpha > 1.0) ? trials : 0.0
        }
        if probS == 1.0 {
            return trials
        }
        if alpha == 1.0 {
            return trials
        }
        let tol = 4.0 * Double.ulpOfOne
        if trials <= 1000.0 {
            var cdf = 0.0
            let nInt = Int(trials)
            for kIdx in 0...nInt {
                let kVal = Double(kIdx)
                let logPmf = (try SpecialMath.logChoose(total: trials, choose: kVal))
                    + kVal * Foundation.log(probS)
                    + (trials - kVal) * Foundation.log1p(-probS)
                cdf += Foundation.exp(logPmf)
                if cdf + tol >= alpha {
                    return kVal
                }
            }
            return trials
        }
        var low = 0.0
        var high = trials
        while low < high {
            let mid = Foundation.floor(0.5 * (low + high))
            let cdf = mid >= trials
                ? 1.0
                : (try SpecialMath.incompleteBeta(x: 1.0 - probS, a: trials - mid, b: mid + 1.0))
            if cdf + tol >= alpha {
                high = mid
            } else {
                low = mid + 1.0
            }
        }
        return low
    }

    // MARK: - 2. Descriptive Stats, Percentrank, Frequency & OLS Regression

    private mutating func evaluateStatsOrRegression(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "PEARSON":
            return try evalPearson(arguments: arguments, context: context)
        case "TRIMMEAN":
            return try evalTrimMean(arguments: arguments, context: context)
        case "SKEW", "SKEW.P", "KURT":
            return try evalSkewOrKurt(name: name, arguments: arguments, context: context)
        case "PERCENTRANK", "PERCENTRANK.INC":
            return try evalPercentRank(inclusive: true, arguments: arguments, context: context)
        case "PERCENTRANK.EXC":
            return try evalPercentRank(inclusive: false, arguments: arguments, context: context)
        case "PROB":
            return try evalProb(arguments: arguments, context: context)
        case "FISHER":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            guard val.isFinite, val > -1.0, val < 1.0 else {
                throw ExcelError.num
            }
            return FormulaValue.scalar(ScalarValue.number(Foundation.atanh(val)))
        case "FISHERINV":
            try requireArgs(arguments, 1)
            let val = try argNumber(arguments, 0, context: context)
            guard val.isFinite else {
                throw ExcelError.num
            }
            return FormulaValue.scalar(ScalarValue.number(Foundation.tanh(val)))
        case "STANDARDIZE":
            try requireArgs(arguments, 3)
            let val = try argNumber(arguments, 0, context: context)
            let mean = try argNumber(arguments, 1, context: context)
            let stdDev = try argNumber(arguments, 2, context: context)
            guard val.isFinite, mean.isFinite, stdDev.isFinite, stdDev > 0.0 else {
                throw ExcelError.num
            }
            return FormulaValue.scalar(ScalarValue.number((val - mean) / stdDev))
        case "FREQUENCY":
            return try evalFrequency(arguments: arguments, context: context)
        case "LINEST":
            return try evalLinest(arguments: arguments, context: context)
        case "TREND":
            return try evalTrend(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalPearson(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let flat1 = flattenMatrix(valueToMatrix(evaluateAST(arguments[0], context: context)))
        let flat2 = flattenMatrix(valueToMatrix(evaluateAST(arguments[1], context: context)))
        guard flat1.count == flat2.count else {
            throw ExcelError.na
        }
        var pairsX: [Double] = []
        var pairsY: [Double] = []
        for idx in 0..<flat1.count {
            if case .error(let err) = flat1[idx] {
                throw err
            }
            if case .error(let err) = flat2[idx] {
                throw err
            }
            if let numX = numericFromMatrixCell(flat1[idx]), let numY = numericFromMatrixCell(flat2[idx]) {
                pairsX.append(numX)
                pairsY.append(numY)
            }
        }
        let count = pairsX.count
        guard count >= 2 else {
            throw ExcelError.div0
        }
        let meanX = pairsX.reduce(0.0, +) / Double(count)
        let meanY = pairsY.reduce(0.0, +) / Double(count)
        var sxx = 0.0
        var syy = 0.0
        var sxy = 0.0
        for idx in 0..<count {
            let dx = pairsX[idx] - meanX
            let dy = pairsY[idx] - meanY
            sxx += dx * dx
            syy += dy * dy
            sxy += dx * dy
        }
        guard sxx > 0.0, syy > 0.0 else {
            throw ExcelError.div0
        }
        let corr = max(-1.0, min(1.0, sxy / (Foundation.sqrt(sxx) * Foundation.sqrt(syy))))
        return FormulaValue.scalar(ScalarValue.number(corr))
    }

    private mutating func evalTrimMean(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        var nums = try collectMatrixNumbers(arguments[0], context: context)
        let percent = try argNumber(arguments, 1, context: context)
        guard percent.isFinite, percent >= 0.0, percent < 1.0, !nums.isEmpty else {
            throw ExcelError.num
        }
        nums.sort()
        let totalTrim = Int(Foundation.floor(Double(nums.count) * percent + 1.0e-12))
        let halfTrim = totalTrim / 2
        let remCount = nums.count - 2 * halfTrim
        guard remCount > 0 else {
            throw ExcelError.num
        }
        var sum = 0.0
        for idx in halfTrim..<(nums.count - halfTrim) {
            sum += nums[idx]
        }
        return FormulaValue.scalar(ScalarValue.number(sum / Double(remCount)))
    }

    private mutating func evalSkewOrKurt(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...255)
        let nums = try collectVariadicStatsNumbers(arguments: arguments, context: context)
        let count = nums.count
        if name == "KURT" {
            guard count >= 4 else {
                throw ExcelError.div0
            }
        } else {
            guard count >= 3 else {
                throw ExcelError.div0
            }
        }
        let nVal = Double(count)
        let mean = nums.reduce(0.0, +) / nVal
        var sumSq = 0.0
        for val in nums {
            let diff = val - mean
            sumSq += diff * diff
        }
        guard sumSq > 0.0 else {
            throw ExcelError.div0
        }
        if name == "SKEW.P" {
            let stdP = Foundation.sqrt(sumSq / nVal)
            var m3Sum = 0.0
            for val in nums {
                let zVal = (val - mean) / stdP
                m3Sum += zVal * zVal * zVal
            }
            return FormulaValue.scalar(ScalarValue.number(m3Sum / nVal))
        }
        let stdS = Foundation.sqrt(sumSq / (nVal - 1.0))
        if name == "SKEW" {
            var m3Sum = 0.0
            for val in nums {
                let zVal = (val - mean) / stdS
                m3Sum += zVal * zVal * zVal
            }
            let factor = nVal / ((nVal - 1.0) * (nVal - 2.0))
            return FormulaValue.scalar(ScalarValue.number(factor * m3Sum))
        }
        var m4Sum = 0.0
        for val in nums {
            let zVal = (val - mean) / stdS
            let zSq = zVal * zVal
            m4Sum += zSq * zSq
        }
        let lead = (nVal * (nVal + 1.0)) / ((nVal - 1.0) * (nVal - 2.0) * (nVal - 3.0))
        let sub = (3.0 * (nVal - 1.0) * (nVal - 1.0)) / ((nVal - 2.0) * (nVal - 3.0))
        return FormulaValue.scalar(ScalarValue.number(lead * m4Sum - sub))
    }

    private mutating func evalPercentRank(
        inclusive: Bool,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        var nums = try collectMatrixNumbers(arguments[0], context: context)
        let target = try argNumber(arguments, 1, context: context)
        let sig = try argInt(arguments, 2, default: 3, context: context)
        guard !nums.isEmpty, sig >= 1, sig <= 300 else {
            throw ExcelError.num
        }
        nums.sort()
        let count = nums.count
        guard target >= nums[0], target <= nums[count - 1] else {
            throw ExcelError.na
        }
        let rawRank: Double
        if inclusive && count == 1 {
            rawRank = 1.0
        } else if let exactIdx = nums.firstIndex(of: target) {
            rawRank = inclusive
                ? (Double(exactIdx) / Double(count - 1))
                : (Double(exactIdx + 1) / Double(count + 1))
        } else {
            var lowIdx = 0
            for idx in 0..<(count - 1) where nums[idx] < target && target < nums[idx + 1] {
                lowIdx = idx
                break
            }
            let frac = (target - nums[lowIdx]) / (nums[lowIdx + 1] - nums[lowIdx])
            rawRank = inclusive
                ? ((Double(lowIdx) + frac) / Double(count - 1))
                : ((Double(lowIdx + 1) + frac) / Double(count + 1))
        }
        let scale = Foundation.pow(10.0, Double(sig))
        let truncated = Foundation.trunc(rawRank * scale + 1.0e-12) / scale
        return FormulaValue.scalar(ScalarValue.number(truncated))
    }

    private mutating func evalProb(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...4)
        let xCells = flattenMatrix(valueToMatrix(evaluateAST(arguments[0], context: context)))
        let pCells = flattenMatrix(valueToMatrix(evaluateAST(arguments[1], context: context)))
        guard xCells.count == pCells.count else {
            throw ExcelError.na
        }
        let lower = try argNumber(arguments, 2, context: context)
        let upper = arguments.count >= 4 && !isOmittedArg(arguments, 3)
            ? (try argNumber(arguments, 3, context: context))
            : lower

        var totalProb = 0.0
        var matchProb = 0.0
        var numericCount = 0
        for idx in 0..<xCells.count {
            if case .error(let err) = xCells[idx] {
                throw err
            }
            if case .error(let err) = pCells[idx] {
                throw err
            }
            let xNumOpt = numericFromMatrixCell(xCells[idx])
            let pNumOpt = numericFromMatrixCell(pCells[idx])
            if (xNumOpt == nil) != (pNumOpt == nil) {
                throw ExcelError.na
            }
            if let xVal = xNumOpt, let pVal = pNumOpt {
                guard pVal >= 0.0, pVal <= 1.0 else {
                    throw ExcelError.num
                }
                numericCount += 1
                totalProb += pVal
                if xVal >= lower && xVal <= upper {
                    matchProb += pVal
                }
            }
        }
        guard numericCount > 0, abs(totalProb - 1.0) <= 1.0e-7 else {
            throw ExcelError.num
        }
        if upper < lower {
            return FormulaValue.scalar(ScalarValue.number(0.0))
        }
        return FormulaValue.scalar(ScalarValue.number(min(1.0, max(0.0, matchProb))))
    }

    private mutating func evalFrequency(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let dataNums = try collectMatrixNumbers(arguments[0], context: context)
        let binNums = try collectMatrixNumbers(arguments[1], context: context)
        var counts = [Int](repeating: 0, count: binNums.count + 1)
        if binNums.isEmpty {
            counts[0] = dataNums.count
        } else {
            var indexedBins: [(idx: Int, val: Double)] = []
            indexedBins.reserveCapacity(binNums.count)
            for idx in 0..<binNums.count {
                indexedBins.append((idx: idx, val: binNums[idx]))
            }
            indexedBins.sort { lhs, rhs in
                if lhs.val != rhs.val {
                    return lhs.val < rhs.val
                }
                return lhs.idx < rhs.idx
            }
            for item in dataNums {
                var lo = 0
                var hi = indexedBins.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if indexedBins[mid].val >= item {
                        hi = mid
                    } else {
                        lo = mid + 1
                    }
                }
                if lo < indexedBins.count {
                    counts[indexedBins[lo].idx] += 1
                } else {
                    counts[binNums.count] += 1
                }
            }
        }
        let rows = counts.map { [ScalarValue.number(Double($0))] }
        return FormulaValue.array(rows)
    }

    // MARK: - Householder QR OLS Regression (LINEST & TREND)

    private mutating func evalLinest(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...4)
        let hasConst = try argBool(arguments, 2, default: true, context: context)
        let showStats = try argBool(arguments, 3, default: false, context: context)
        let olsData = try parseOLSInputs(
            yAst: arguments[0],
            xAst: (arguments.count >= 2 && !isOmittedArg(arguments, 1)) ? arguments[1] : nil,
            context: context
        )
        let fit = try Self.solveHouseholderOLS(
            yVec: olsData.yVec,
            xRows: olsData.xRows,
            numPreds: olsData.numPreds,
            hasConst: hasConst
        )
        let width = olsData.numPreds + 1
        var row1: [ScalarValue] = []
        row1.reserveCapacity(width)
        for idx in stride(from: olsData.numPreds - 1, through: 0, by: -1) {
            row1.append(ScalarValue.number(fit.slopes[idx]))
        }
        row1.append(ScalarValue.number(fit.intercept))

        if !showStats {
            return FormulaValue.array([row1])
        }

        var row2: [ScalarValue] = []
        row2.reserveCapacity(width)
        if fit.seY == nil {
            for _ in 0..<olsData.numPreds {
                row2.append(ScalarValue.error(ExcelError.num))
            }
            row2.append(hasConst ? ScalarValue.error(ExcelError.num) : ScalarValue.error(ExcelError.na))
        } else {
            for idx in stride(from: olsData.numPreds - 1, through: 0, by: -1) {
                row2.append(ScalarValue.number(fit.slopeSEs[idx]))
            }
            if let intSE = fit.interceptSE {
                row2.append(ScalarValue.number(intSE))
            } else {
                row2.append(ScalarValue.error(ExcelError.na))
            }
        }

        let padNA = [ScalarValue](repeating: ScalarValue.error(ExcelError.na), count: max(0, width - 2))
        let seYScalar = fit.seY.map { ScalarValue.number($0) } ?? ScalarValue.error(ExcelError.num)
        let fScalar = fit.fStat.map { ScalarValue.number($0) } ?? ScalarValue.error(ExcelError.num)
        let row3 = [ScalarValue.number(fit.rSquared), seYScalar] + padNA
        let row4 = [fScalar, ScalarValue.number(Double(fit.degFreedom))] + padNA
        let row5 = [ScalarValue.number(fit.ssReg), ScalarValue.number(fit.ssResid)] + padNA
        return FormulaValue.array([row1, row2, row3, row4, row5])
    }

    private mutating func evalTrend(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1...4)
        let hasConst = try argBool(arguments, 3, default: true, context: context)
        let xAstOpt: FormulaAST? = (arguments.count >= 2 && !isOmittedArg(arguments, 1)) ? arguments[1] : nil
        let olsData = try parseOLSInputs(yAst: arguments[0], xAst: xAstOpt, context: context)
        let fit = try Self.solveHouseholderOLS(
            yVec: olsData.yVec,
            xRows: olsData.xRows,
            numPreds: olsData.numPreds,
            hasConst: hasConst
        )

        if arguments.count < 3 || isOmittedArg(arguments, 2) {
            let preds = olsData.xRows.map { row -> Double in
                var acc = fit.intercept
                for col in 0..<olsData.numPreds {
                    acc += fit.slopes[col] * row[col]
                }
                return acc
            }
            if olsData.rectGrid {
                let yMat = valueToMatrix(evaluateAST(arguments[0], context: context))
                let cols = yMat[0].count
                var grid: [[ScalarValue]] = []
                for rIdx in 0..<yMat.count {
                    var outRow: [ScalarValue] = []
                    for cIdx in 0..<cols {
                        outRow.append(ScalarValue.number(preds[rIdx * cols + cIdx]))
                    }
                    grid.append(outRow)
                }
                return FormulaValue.array(grid)
            }
            if olsData.rowOriented {
                return FormulaValue.array([preds.map { ScalarValue.number($0) }])
            }
            return FormulaValue.array(preds.map { [ScalarValue.number($0)] })
        }

        let newMat = try parseStrictNumericMatrix(arguments[2], context: context)
        if olsData.rectGrid {
            var grid: [[ScalarValue]] = []
            for row in newMat {
                grid.append(row.map { ScalarValue.number(fit.intercept + fit.slopes[0] * $0) })
            }
            return FormulaValue.array(grid)
        }
        if olsData.rowOriented {
            guard newMat.count == olsData.numPreds else {
                throw ExcelError.ref
            }
            let newCount = newMat[0].count
            var outRow: [ScalarValue] = []
            for obs in 0..<newCount {
                var acc = fit.intercept
                for pred in 0..<olsData.numPreds {
                    acc += fit.slopes[pred] * newMat[pred][obs]
                }
                outRow.append(ScalarValue.number(acc))
            }
            return FormulaValue.array([outRow])
        }
        guard newMat[0].count == olsData.numPreds else {
            throw ExcelError.ref
        }
        var outRows: [[ScalarValue]] = []
        for row in newMat {
            var acc = fit.intercept
            for pred in 0..<olsData.numPreds {
                acc += fit.slopes[pred] * row[pred]
            }
            outRows.append([ScalarValue.number(acc)])
        }
        return FormulaValue.array(outRows)
    }

    private mutating func parseOLSInputs(
        yAst: FormulaAST,
        xAst: FormulaAST?,
        context: EvaluationContext
    ) throws(ExcelError) -> OLSInputData {
        let yMat = try parseStrictNumericMatrix(yAst, context: context)
        let rY = yMat.count
        let cY = yMat[0].count

        if rY > 1 && cY > 1 {
            let yVec = yMat.flatMap { $0 }
            let numObs = yVec.count
            if let xNode = xAst {
                let xMat = try parseStrictNumericMatrix(xNode, context: context)
                guard xMat.count == rY, xMat[0].count == cY else {
                    throw ExcelError.ref
                }
                let xRows = xMat.flatMap { $0 }.map { [$0] }
                return OLSInputData(
                    yVec: yVec, xRows: xRows, numObs: numObs, numPreds: 1, rowOriented: false, rectGrid: true
                )
            }
            let xRows = (1...numObs).map { [Double($0)] }
            return OLSInputData(
                yVec: yVec, xRows: xRows, numObs: numObs, numPreds: 1, rowOriented: false, rectGrid: true
            )
        }

        if rY == 1 && cY > 1 {
            let yVec = yMat[0]
            let numObs = cY
            if let xNode = xAst {
                let xMat = try parseStrictNumericMatrix(xNode, context: context)
                guard xMat[0].count == numObs else {
                    throw ExcelError.ref
                }
                let numPreds = xMat.count
                var xRows: [[Double]] = []
                xRows.reserveCapacity(numObs)
                for obs in 0..<numObs {
                    var row: [Double] = []
                    row.reserveCapacity(numPreds)
                    for pred in 0..<numPreds {
                        row.append(xMat[pred][obs])
                    }
                    xRows.append(row)
                }
                return OLSInputData(
                    yVec: yVec, xRows: xRows, numObs: numObs, numPreds: numPreds, rowOriented: true, rectGrid: false
                )
            }
            let xRows = (1...numObs).map { [Double($0)] }
            return OLSInputData(
                yVec: yVec, xRows: xRows, numObs: numObs, numPreds: 1, rowOriented: true, rectGrid: false
            )
        }

        let yVec = yMat.map { $0[0] }
        let numObs = rY
        if let xNode = xAst {
            let xMat = try parseStrictNumericMatrix(xNode, context: context)
            guard xMat.count == numObs else {
                throw ExcelError.ref
            }
            let numPreds = xMat[0].count
            return OLSInputData(
                yVec: yVec, xRows: xMat, numObs: numObs, numPreds: numPreds, rowOriented: false, rectGrid: false
            )
        }
        let xRows = (1...numObs).map { [Double($0)] }
        return OLSInputData(
            yVec: yVec, xRows: xRows, numObs: numObs, numPreds: 1, rowOriented: false, rectGrid: false
        )
    }

    private mutating func parseStrictNumericMatrix(
        _ ast: FormulaAST,
        context: EvaluationContext
    ) throws(ExcelError) -> [[Double]] {
        let mat = valueToMatrix(evaluateAST(ast, context: context))
        guard !mat.isEmpty, !mat[0].isEmpty else {
            throw ExcelError.value
        }
        var out: [[Double]] = []
        out.reserveCapacity(mat.count)
        for row in mat {
            var numRow: [Double] = []
            numRow.reserveCapacity(row.count)
            for cell in row {
                if case .error(let err) = cell {
                    throw err
                }
                guard let num = numericFromMatrixCell(cell) else {
                    throw ExcelError.value
                }
                numRow.append(num)
            }
            out.append(numRow)
        }
        return out
    }

    private static func solveHouseholderOLS(
        yVec: [Double],
        xRows: [[Double]],
        numPreds: Int,
        hasConst: Bool
    ) throws(ExcelError) -> OLSFitResult {
        let numObs = yVec.count
        let numCols = numPreds + (hasConst ? 1 : 0)
        guard numObs >= numCols, numCols >= 1 else {
            throw ExcelError.value
        }

        var design = [[Double]](repeating: [Double](repeating: 0.0, count: numCols), count: numObs)
        for obs in 0..<numObs {
            if hasConst {
                design[obs][0] = 1.0
                for col in 0..<numPreds {
                    design[obs][col + 1] = xRows[obs][col]
                }
            } else {
                for col in 0..<numPreds {
                    design[obs][col] = xRows[obs][col]
                }
            }
        }

        var maxColNorm = 0.0
        for col in 0..<numCols {
            var sqSum = 0.0
            for obs in 0..<numObs {
                sqSum += design[obs][col] * design[obs][col]
            }
            maxColNorm = max(maxColNorm, Foundation.sqrt(sqSum))
        }
        let rankTol = max(1.0e-12 * maxColNorm, 1.0e-30)

        var qty = yVec
        var activeCols: [Int] = []
        var rUpper = [[Double]](repeating: [Double](repeating: 0.0, count: numCols), count: numCols)
        var rankRow = 0

        for col in 0..<numCols {
            var normSq = 0.0
            for obs in rankRow..<numObs {
                normSq += design[obs][col] * design[obs][col]
            }
            let norm = Foundation.sqrt(normSq)
            if norm <= rankTol {
                continue
            }
            let pivot = design[rankRow][col]
            let alpha = pivot >= 0.0 ? -norm : norm
            var vVec = [Double](repeating: 0.0, count: numObs - rankRow)
            vVec[0] = pivot - alpha
            var vNormSq = vVec[0] * vVec[0]
            for idx in 1..<vVec.count {
                vVec[idx] = design[rankRow + idx][col]
                vNormSq += vVec[idx] * vVec[idx]
            }
            rUpper[rankRow][col] = alpha
            if vNormSq > 0.0 {
                let scale = 2.0 / vNormSq
                for nextCol in (col + 1)..<numCols {
                    var dot = 0.0
                    for idx in 0..<vVec.count {
                        dot += vVec[idx] * design[rankRow + idx][nextCol]
                    }
                    let factor = scale * dot
                    for idx in 0..<vVec.count {
                        design[rankRow + idx][nextCol] -= factor * vVec[idx]
                    }
                    rUpper[rankRow][nextCol] = design[rankRow][nextCol]
                }
                var dotY = 0.0
                for idx in 0..<vVec.count {
                    dotY += vVec[idx] * qty[rankRow + idx]
                }
                let factorY = scale * dotY
                for idx in 0..<vVec.count {
                    qty[rankRow + idx] -= factorY * vVec[idx]
                }
            }
            activeCols.append(col)
            rankRow += 1
        }

        let rank = activeCols.count
        var activeR = [[Double]](repeating: [Double](repeating: 0.0, count: rank), count: rank)
        for rowIdx in 0..<rank {
            for colIdx in rowIdx..<rank {
                activeR[rowIdx][colIdx] = rUpper[rowIdx][activeCols[colIdx]]
            }
        }

        var betaActive = [Double](repeating: 0.0, count: rank)
        for rowIdx in stride(from: rank - 1, through: 0, by: -1) {
            var rhs = qty[rowIdx]
            for colIdx in (rowIdx + 1)..<rank {
                rhs -= activeR[rowIdx][colIdx] * betaActive[colIdx]
            }
            betaActive[rowIdx] = rhs / activeR[rowIdx][rowIdx]
        }

        var fullBeta = [Double](repeating: 0.0, count: numCols)
        for idx in 0..<rank {
            fullBeta[activeCols[idx]] = betaActive[idx]
        }

        let intercept = hasConst ? fullBeta[0] : 0.0
        let slopes = hasConst ? Array(fullBeta[1..<numCols]) : fullBeta

        var ssResid = 0.0
        for obs in 0..<numObs {
            var yHat = intercept
            for col in 0..<numPreds {
                yHat += slopes[col] * xRows[obs][col]
            }
            let resid = yVec[obs] - yHat
            ssResid += resid * resid
        }

        let ssTotal: Double
        if hasConst {
            let yMean = yVec.reduce(0.0, +) / Double(numObs)
            ssTotal = yVec.reduce(0.0) { acc, val in
                let diff = val - yMean
                return acc + diff * diff
            }
        } else {
            ssTotal = yVec.reduce(0.0) { acc, val in acc + val * val }
        }
        if ssResid <= 1.0e-28 * max(ssTotal, 1.0e-300) {
            ssResid = 0.0
        }
        let ssReg = max(0.0, ssTotal - ssResid)
        let rSquared: Double
        if ssTotal == 0.0 {
            rSquared = ssResid == 0.0 ? 1.0 : 0.0
        } else if ssResid == 0.0 {
            rSquared = 1.0
        } else {
            rSquared = min(1.0, max(0.0, ssReg / ssTotal))
        }

        let degFreedom = numObs - rank
        guard degFreedom > 0 else {
            return OLSFitResult(
                slopes: slopes, intercept: intercept,
                slopeSEs: [Double](repeating: 0.0, count: numPreds), interceptSE: nil,
                rSquared: rSquared, seY: nil, fStat: nil,
                degFreedom: degFreedom, ssReg: ssReg, ssResid: ssResid
            )
        }

        let mse = ssResid / Double(degFreedom)
        let seY = Foundation.sqrt(mse)

        var rInv = [[Double]](repeating: [Double](repeating: 0.0, count: rank), count: rank)
        for colIdx in 0..<rank {
            rInv[colIdx][colIdx] = 1.0 / activeR[colIdx][colIdx]
            for rowIdx in stride(from: colIdx - 1, through: 0, by: -1) {
                var sum = 0.0
                for kIdx in (rowIdx + 1)...colIdx {
                    sum += activeR[rowIdx][kIdx] * rInv[kIdx][colIdx]
                }
                rInv[rowIdx][colIdx] = -sum / activeR[rowIdx][rowIdx]
            }
        }

        var fullSE = [Double](repeating: 0.0, count: numCols)
        for idx in 0..<rank {
            var rowNormSq = 0.0
            for kIdx in idx..<rank {
                rowNormSq += rInv[idx][kIdx] * rInv[idx][kIdx]
            }
            fullSE[activeCols[idx]] = seY * Foundation.sqrt(rowNormSq)
        }

        let interceptSE: Double? = hasConst ? fullSE[0] : nil
        let slopeSEs = hasConst ? Array(fullSE[1..<numCols]) : fullSE
        let dReg = hasConst ? (rank - 1) : rank
        let fStat: Double?
        if dReg > 0 && mse > 0.0 {
            fStat = (ssReg / Double(dReg)) / mse
        } else {
            fStat = nil
        }

        return OLSFitResult(
            slopes: slopes, intercept: intercept,
            slopeSEs: slopeSEs, interceptSE: interceptSE,
            rSquared: rSquared, seY: seY, fStat: fStat,
            degFreedom: degFreedom, ssReg: ssReg, ssResid: ssResid
        )
    }

    // MARK: - 3. Dynamic Array Aggregation (PERCENTOF, GROUPBY, PIVOTBY)

    mutating func resolveCallableOrEta(
        _ ast: FormulaAST,
        context: EvaluationContext
    ) throws(ExcelError) -> CallableAggregator {
        if case .named(let sheet, let rawName) = ast, sheet == nil {
            let hasExplicitEta = rawName.uppercased().contains("_XLETA.")
            let stripped = Self.stripExcelFunctionPrefix(rawName)
            if hasExplicitEta {
                guard Self.supportedEtaNames.contains(stripped) else {
                    throw ExcelError.value
                }
                return CallableAggregator.etaFunction(stripped)
            }
            let evaluated = evaluateAST(ast, context: context)
            if case .lambda(let closure) = evaluated {
                return CallableAggregator.lambda(closure)
            }
            if Self.supportedEtaNames.contains(stripped) {
                return CallableAggregator.etaFunction(stripped)
            }
            throw ExcelError.value
        }
        let evaluated = evaluateAST(ast, context: context)
        switch evaluated {
        case .lambda(let closure):
            return CallableAggregator.lambda(closure)
        case .scalar(.error(let err)):
            throw err
        default:
            throw ExcelError.value
        }
    }

    private mutating func evaluateDynamicGrouping(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "PERCENTOF":
            return try evalPercentOf(arguments: arguments, context: context)
        case "GROUPBY":
            return try evalGroupBy(arguments: arguments, context: context)
        case "PIVOTBY":
            return try evalPivotBy(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalPercentOf(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2)
        let subSum = try sumArgumentValues(arguments[0], context: context)
        let allSum = try sumArgumentValues(arguments[1], context: context)
        guard allSum != 0.0 else {
            throw ExcelError.div0
        }
        return FormulaValue.scalar(ScalarValue.number(subSum / allSum))
    }

    private mutating func sumArgumentValues(
        _ ast: FormulaAST,
        context: EvaluationContext
    ) throws(ExcelError) -> Double {
        let evaluated = evaluateAST(ast, context: context)
        if case .scalar(let scalar) = evaluated, !isReferenceAST(ast) {
            return try coerceToNumber(scalar).get()
        }
        let nums = try collectMatrixNumbersFromValue(evaluated)
        return nums.reduce(0.0, +)
    }

    private mutating func evalGroupBy(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...7)
        let rawRowFields = valueToMatrix(evaluateAST(arguments[0], context: context))
        let rawValues = valueToMatrix(evaluateAST(arguments[1], context: context))
        let totalRows = rawRowFields.count
        guard totalRows >= 1, rawValues.count == totalRows,
              !rawRowFields[0].isEmpty, !rawValues[0].isEmpty else {
            throw ExcelError.value
        }
        let rowWidth = rawRowFields[0].count
        let valWidth = rawValues[0].count
        let aggregator = try resolveCallableOrEta(arguments[2], context: context)

        let headerMode = try resolveFieldHeadersMode(
            args: arguments, idx: 3, values: rawValues, context: context
        )
        let totalDepth = try argInt(arguments, 4, default: 1, context: context)
        guard [-2, -1, 0, 1, 2].contains(totalDepth) else {
            throw ExcelError.value
        }
        if abs(totalDepth) == 2 && rowWidth < 2 {
            throw ExcelError.value
        }

        let sortSpecs = try parseSortOrderSpecs(
            args: arguments, idx: 5, maxColumn: rowWidth + valWidth, defaultCols: rowWidth, context: context
        )
        let filterKeep = try parseFilterMask(
            args: arguments, idx: 6, expectedCount: totalRows, context: context
        )

        let hasInputHeader = (headerMode == 1 || headerMode == 3)
        let showHeaders = (headerMode == 2 || headerMode == 3)
        let startRow = hasInputHeader ? 1 : 0
        guard startRow < totalRows else {
            throw ExcelError.calc
        }

        var filteredRowFields: [[ScalarValue]] = []
        var filteredValues: [[ScalarValue]] = []
        for rIdx in startRow..<totalRows where filterKeep[rIdx] {
            filteredRowFields.append(rawRowFields[rIdx])
            filteredValues.append(rawValues[rIdx])
        }
        guard !filteredRowFields.isEmpty else {
            throw ExcelError.calc
        }

        let rowHeaders = hasInputHeader
            ? rawRowFields[0]
            : (1...rowWidth).map { ScalarValue.text("Row Field \($0)") }
        let valHeaders = hasInputHeader
            ? rawValues[0]
            : (1...valWidth).map { ScalarValue.text("Value \($0)") }

        let config = GroupByConfig(
            rowFields: filteredRowFields,
            values: filteredValues,
            aggregator: aggregator,
            showHeaders: showHeaders,
            rowHeaders: rowHeaders,
            valHeaders: valHeaders,
            totalDepth: totalDepth,
            sortSpecs: sortSpecs
        )
        return FormulaValue.array(buildGroupByMatrix(config: config, context: context))
    }

    private mutating func buildGroupByMatrix(
        config: GroupByConfig,
        context: EvaluationContext
    ) -> [[ScalarValue]] {
        let rowWidth = config.rowFields[0].count
        let valWidth = config.values[0].count
        let allIndices = Array(0..<config.rowFields.count)

        let allCols: [[ScalarValue]] = (0..<valWidth).map { col in
            config.values.map { $0[col] }
        }

        let entries = Self.collectUniqueGroups(fields: config.rowFields)
        var computedRows: [(key: [ScalarValue], vals: [ScalarValue], full: [ScalarValue])] = []
        computedRows.reserveCapacity(entries.count)

        for entry in entries {
            var aggVals: [ScalarValue] = []
            aggVals.reserveCapacity(valWidth)
            for vCol in 0..<valWidth {
                let sub = entry.rowIndices.map { config.values[$0][vCol] }
                let agg = applyAggregator(
                    config.aggregator, subset: sub, allValues: allCols[vCol], context: context
                )
                aggVals.append(agg)
            }
            computedRows.append((
                key: entry.displayKey,
                vals: aggVals,
                full: entry.displayKey + aggVals
            ))
        }

        computedRows.sort { lhs, rhs in
            Self.compareRowsBySpecs(lhs: lhs.full, rhs: rhs.full, specs: config.sortSpecs)
        }

        var output: [[ScalarValue]] = []
        if config.showHeaders {
            output.append(config.rowHeaders + config.valHeaders)
        }

        let grandTotalRow: [ScalarValue]?
        if config.totalDepth != 0 {
            var gtCells = [ScalarValue](repeating: ScalarValue.blank, count: rowWidth)
            gtCells[0] = ScalarValue.text("Total")
            for vCol in 0..<valWidth {
                let agg = applyAggregator(
                    config.aggregator, subset: allCols[vCol], allValues: allCols[vCol], context: context
                )
                gtCells.append(agg)
            }
            grandTotalRow = gtCells
        } else {
            grandTotalRow = nil
        }

        if config.totalDepth < 0, let gtRow = grandTotalRow {
            output.append(gtRow)
        }

        if abs(config.totalDepth) == 2 && rowWidth >= 2 {
            appendGroupedWithSubtotals(
                rows: computedRows,
                config: config,
                allCols: allCols,
                allIndices: allIndices,
                into: &output,
                context: context
            )
        } else {
            for item in computedRows {
                output.append(item.full)
            }
        }

        if config.totalDepth > 0, let gtRow = grandTotalRow {
            output.append(gtRow)
        }
        return output
    }

    private mutating func appendGroupedWithSubtotals(
        rows: [(key: [ScalarValue], vals: [ScalarValue], full: [ScalarValue])],
        config: GroupByConfig,
        allCols: [[ScalarValue]],
        allIndices: [Int],
        into output: inout [[ScalarValue]],
        context: EvaluationContext
    ) {
        let rowWidth = config.rowFields[0].count
        let valWidth = config.values[0].count
        var outerBuckets: [NormalizedKeyAtom: [Int]] = [:]
        for idx in allIndices {
            let atom = Self.normalizeKeyAtom(config.rowFields[idx][0])
            outerBuckets[atom, default: []].append(idx)
        }

        var pos = 0
        while pos < rows.count {
            let outerAtom = Self.normalizeKeyAtom(rows[pos].key[0])
            var endPos = pos + 1
            while endPos < rows.count && Self.normalizeKeyAtom(rows[endPos].key[0]) == outerAtom {
                endPos += 1
            }
            var subRow = [ScalarValue](repeating: ScalarValue.blank, count: rowWidth)
            subRow[0] = rows[pos].key[0]
            subRow[1] = ScalarValue.text("Total")
            let memberIndices = outerBuckets[outerAtom] ?? []
            for vCol in 0..<valWidth {
                let sub = memberIndices.map { config.values[$0][vCol] }
                subRow.append(applyAggregator(
                    config.aggregator, subset: sub, allValues: allCols[vCol], context: context
                ))
            }
            if config.totalDepth < 0 {
                output.append(subRow)
            }
            for idx in pos..<endPos {
                output.append(rows[idx].full)
            }
            if config.totalDepth > 0 {
                output.append(subRow)
            }
            pos = endPos
        }
    }

    private mutating func evalPivotBy(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 4...10)
        let rowOmitted = isOmittedArg(arguments, 0)
        let colOmitted = isOmittedArg(arguments, 1)
        guard !(rowOmitted && colOmitted) else {
            throw ExcelError.value
        }

        let rawValues = valueToMatrix(evaluateAST(arguments[2], context: context))
        let totalRows = rawValues.count
        guard totalRows >= 1, !rawValues[0].isEmpty else {
            throw ExcelError.value
        }

        let rawRowFields: [[ScalarValue]] = rowOmitted
            ? [[ScalarValue]](repeating: [], count: totalRows)
            : valueToMatrix(evaluateAST(arguments[0], context: context))
        let rawColFields: [[ScalarValue]] = colOmitted
            ? [[ScalarValue]](repeating: [], count: totalRows)
            : valueToMatrix(evaluateAST(arguments[1], context: context))

        guard rawRowFields.count == totalRows, rawColFields.count == totalRows else {
            throw ExcelError.value
        }
        let rowWidth = rowOmitted ? 0 : rawRowFields[0].count
        let colWidth = colOmitted ? 0 : rawColFields[0].count
        let valWidth = rawValues[0].count
        let aggregator = try resolveCallableOrEta(arguments[3], context: context)

        let headerMode = try resolveFieldHeadersMode(
            args: arguments, idx: 4, values: rawValues, context: context
        )
        let rowTotalDepth = try argInt(arguments, 5, default: rowWidth > 0 ? 1 : 0, context: context)
        let rowSortSpecs = try parseSortOrderSpecs(
            args: arguments, idx: 6, maxColumn: max(1, rowWidth + valWidth),
            defaultCols: rowWidth, context: context
        )
        let colTotalDepth = try argInt(arguments, 7, default: colWidth > 0 ? 1 : 0, context: context)
        let colSortSpecs = try parseSortOrderSpecs(
            args: arguments, idx: 8, maxColumn: max(1, colWidth + valWidth),
            defaultCols: colWidth, context: context
        )
        guard [-2, -1, 0, 1, 2].contains(rowTotalDepth), [-2, -1, 0, 1, 2].contains(colTotalDepth) else {
            throw ExcelError.value
        }
        let filterKeep = try parseFilterMask(
            args: arguments, idx: 9, expectedCount: totalRows, context: context
        )

        let hasInputHeader = (headerMode == 1 || headerMode == 3)
        let showHeaders = (headerMode == 2 || headerMode == 3)
        let startRow = hasInputHeader ? 1 : 0
        guard startRow < totalRows else {
            throw ExcelError.calc
        }

        var filtRows: [[ScalarValue]] = []
        var filtCols: [[ScalarValue]] = []
        var filtVals: [[ScalarValue]] = []
        for rIdx in startRow..<totalRows where filterKeep[rIdx] {
            filtRows.append(rawRowFields[rIdx])
            filtCols.append(rawColFields[rIdx])
            filtVals.append(rawValues[rIdx])
        }
        guard !filtVals.isEmpty else {
            throw ExcelError.calc
        }

        let rowHeaders = hasInputHeader
            ? rawRowFields[0]
            : (0..<rowWidth).map { ScalarValue.text("Row Field \($0 + 1)") }
        let colHeaders = hasInputHeader
            ? rawColFields[0]
            : (0..<colWidth).map { ScalarValue.text("Col Field \($0 + 1)") }
        let valHeaders = hasInputHeader
            ? rawValues[0]
            : (0..<valWidth).map { ScalarValue.text("Value \($0 + 1)") }

        let config = PivotByConfig(
            rowFields: filtRows, colFields: filtCols, values: filtVals,
            aggregator: aggregator, showHeaders: showHeaders,
            rowHeaders: rowHeaders, colHeaders: colHeaders, valHeaders: valHeaders,
            rowTotalDepth: rowWidth > 0 ? rowTotalDepth : 0, rowSortSpecs: rowSortSpecs,
            colTotalDepth: colWidth > 0 ? colTotalDepth : 0, colSortSpecs: colSortSpecs
        )
        return FormulaValue.array(buildPivotByMatrix(config: config, context: context))
    }

    private mutating func buildPivotByMatrix(
        config: PivotByConfig,
        context: EvaluationContext
    ) -> [[ScalarValue]] {
        let rowWidth = config.rowHeaders.count
        let colWidth = config.colHeaders.count
        let valWidth = config.valHeaders.count
        let numData = config.values.count
        let allCols: [[ScalarValue]] = (0..<valWidth).map { vCol in
            config.values.map { $0[vCol] }
        }

        var rowGroups = rowWidth > 0
            ? Self.collectUniqueGroups(fields: config.rowFields)
            : [GroupEntry(displayKey: [], rowIndices: Array(0..<numData))]
        var colGroups = colWidth > 0
            ? Self.collectUniqueGroups(fields: config.colFields)
            : [GroupEntry(displayKey: [], rowIndices: Array(0..<numData))]

        var rowTotalsByGroup: [[ScalarValue]] = []
        for entry in rowGroups {
            var tots: [ScalarValue] = []
            for vCol in 0..<valWidth {
                let sub = entry.rowIndices.map { config.values[$0][vCol] }
                tots.append(applyAggregator(
                    config.aggregator, subset: sub, allValues: allCols[vCol], context: context
                ))
            }
            rowTotalsByGroup.append(tots)
        }

        var rowIdxOrder = Array(0..<rowGroups.count)
        if rowWidth > 0 {
            rowIdxOrder.sort { lhs, rhs in
                let lhsFull = rowGroups[lhs].displayKey + rowTotalsByGroup[lhs]
                let rhsFull = rowGroups[rhs].displayKey + rowTotalsByGroup[rhs]
                return Self.compareRowsBySpecs(lhs: lhsFull, rhs: rhsFull, specs: config.rowSortSpecs)
            }
            rowGroups = rowIdxOrder.map { rowGroups[$0] }
            rowTotalsByGroup = rowIdxOrder.map { rowTotalsByGroup[$0] }
        }

        if colWidth > 0 {
            var colTotals: [[ScalarValue]] = []
            for entry in colGroups {
                var tots: [ScalarValue] = []
                for vCol in 0..<valWidth {
                    let sub = entry.rowIndices.map { config.values[$0][vCol] }
                    tots.append(applyAggregator(
                        config.aggregator, subset: sub, allValues: allCols[vCol], context: context
                    ))
                }
                colTotals.append(tots)
            }
            var colIdxOrder = Array(0..<colGroups.count)
            colIdxOrder.sort { lhs, rhs in
                let lhsFull = colGroups[lhs].displayKey + colTotals[lhs]
                let rhsFull = colGroups[rhs].displayKey + colTotals[rhs]
                return Self.compareRowsBySpecs(lhs: lhsFull, rhs: rhsFull, specs: config.colSortSpecs)
            }
            colGroups = colIdxOrder.map { colGroups[$0] }
        }

        var cellBuckets: [Int: [Int]] = [:]
        if rowWidth > 0 && colWidth > 0 {
            var rKeyToPos: [GroupKey: Int] = [:]
            for (pos, grp) in rowGroups.enumerated() {
                rKeyToPos[Self.makeGroupKey(grp.displayKey)] = pos
            }
            var cKeyToPos: [GroupKey: Int] = [:]
            for (pos, grp) in colGroups.enumerated() {
                cKeyToPos[Self.makeGroupKey(grp.displayKey)] = pos
            }
            let cCount = colGroups.count
            for idx in 0..<numData {
                if let rPos = rKeyToPos[Self.makeGroupKey(config.rowFields[idx])],
                   let cPos = cKeyToPos[Self.makeGroupKey(config.colFields[idx])] {
                    cellBuckets[rPos * cCount + cPos, default: []].append(idx)
                }
            }
        }

        var output: [[ScalarValue]] = []
        appendPivotHeaders(config: config, colGroups: colGroups, into: &output)

        let makePivotDataRow: (Int?, inout FormulaEvaluationEngine) -> [ScalarValue] = { rPosOpt, engine in
            var line: [ScalarValue] = []
            if let rPos = rPosOpt {
                line.append(contentsOf: rowGroups[rPos].displayKey)
            } else if rowWidth > 0 {
                var gtLabel = [ScalarValue](repeating: ScalarValue.blank, count: rowWidth)
                gtLabel[0] = ScalarValue.text("Total")
                line.append(contentsOf: gtLabel)
            }

            func appendColTotalCells(_ eng: inout FormulaEvaluationEngine, into rowLine: inout [ScalarValue]) {
                for vCol in 0..<valWidth {
                    if let rPos = rPosOpt {
                        rowLine.append(rowTotalsByGroup[rPos][vCol])
                    } else {
                        rowLine.append(eng.applyAggregator(
                            config.aggregator, subset: allCols[vCol], allValues: allCols[vCol], context: context
                        ))
                    }
                }
            }

            if config.colTotalDepth < 0 {
                appendColTotalCells(&engine, into: &line)
            }
            for (cPos, cGrp) in colGroups.enumerated() {
                let indices: [Int]
                if let rPos = rPosOpt {
                    indices = colWidth > 0
                        ? (cellBuckets[rPos * colGroups.count + cPos] ?? [])
                        : rowGroups[rPos].rowIndices
                } else {
                    indices = cGrp.rowIndices
                }
                for vCol in 0..<valWidth {
                    if indices.isEmpty {
                        line.append(ScalarValue.blank)
                    } else {
                        let sub = indices.map { config.values[$0][vCol] }
                        line.append(engine.applyAggregator(
                            config.aggregator, subset: sub, allValues: allCols[vCol], context: context
                        ))
                    }
                }
            }
            if config.colTotalDepth > 0 {
                appendColTotalCells(&engine, into: &line)
            }
            return line
        }

        if config.rowTotalDepth < 0 {
            output.append(makePivotDataRow(nil, &self))
        }
        for rPos in 0..<rowGroups.count {
            output.append(makePivotDataRow(rPos, &self))
        }
        if config.rowTotalDepth > 0 {
            output.append(makePivotDataRow(nil, &self))
        }
        return output
    }

    private func appendPivotHeaders(
        config: PivotByConfig,
        colGroups: [GroupEntry],
        into output: inout [[ScalarValue]]
    ) {
        let rowWidth = config.rowHeaders.count
        let colWidth = config.colHeaders.count
        let valWidth = config.valHeaders.count
        let needValHeaderRow = config.showHeaders && (valWidth > 1 || colWidth == 0)

        if colWidth > 0 {
            for level in 0..<colWidth {
                let isBottomHeader = (level == colWidth - 1) && !needValHeaderRow
                var hRow: [ScalarValue] = isBottomHeader && config.showHeaders
                    ? config.rowHeaders
                    : [ScalarValue](repeating: ScalarValue.blank, count: rowWidth)

                if config.colTotalDepth < 0 {
                    for vIdx in 0..<valWidth {
                        let label = (level == 0 && vIdx == 0) ? ScalarValue.text("Total") : ScalarValue.blank
                        hRow.append(label)
                    }
                }
                for grp in colGroups {
                    for vIdx in 0..<valWidth {
                        hRow.append(vIdx == 0 ? grp.displayKey[level] : ScalarValue.blank)
                    }
                }
                if config.colTotalDepth > 0 {
                    for vIdx in 0..<valWidth {
                        let label = (level == 0 && vIdx == 0) ? ScalarValue.text("Total") : ScalarValue.blank
                        hRow.append(label)
                    }
                }
                output.append(hRow)
            }
        }

        if needValHeaderRow {
            var vRow: [ScalarValue] = config.showHeaders
                ? config.rowHeaders
                : [ScalarValue](repeating: ScalarValue.blank, count: rowWidth)
            let slotCount = colGroups.count + (config.colTotalDepth != 0 ? 1 : 0)
            for _ in 0..<slotCount {
                vRow.append(contentsOf: config.valHeaders)
            }
            output.append(vRow)
        }
    }

    private mutating func applyAggregator(
        _ aggregator: CallableAggregator,
        subset: [ScalarValue],
        allValues: [ScalarValue],
        context: EvaluationContext
    ) -> ScalarValue {
        switch aggregator {
        case .lambda(let closure):
            let subArr = FormulaValue.array(subset.map { [$0] })
            let firstTry = invokeLambda(closure, arguments: [subArr], currentAddress: context.currentAddress)
            if case .scalar(.error(.value)) = firstTry {
                let subHasValueErr = subset.contains { $0 == ScalarValue.error(ExcelError.value) }
                if !subHasValueErr {
                    let allArr = FormulaValue.array(allValues.map { [$0] })
                    let secondTry = invokeLambda(
                        closure,
                        arguments: [subArr, allArr],
                        currentAddress: context.currentAddress
                    )
                    return singleScalar(from: secondTry, context: context)
                }
            }
            return singleScalar(from: firstTry, context: context)

        case .etaFunction(let fnName):
            return evaluateBuiltInEta(fnName: fnName, subset: subset, allValues: allValues)
        }
    }

    private mutating func evaluateBuiltInEta(
        fnName: String,
        subset: [ScalarValue],
        allValues: [ScalarValue]
    ) -> ScalarValue {
        if fnName == "COUNT" {
            let cnt = subset.reduce(0) { acc, item in
                acc + (numericFromMatrixCell(item) != nil ? 1 : 0)
            }
            return ScalarValue.number(Double(cnt))
        }
        if fnName == "COUNTA" {
            let cnt = subset.reduce(0) { acc, item in
                acc + (item != ScalarValue.blank ? 1 : 0)
            }
            return ScalarValue.number(Double(cnt))
        }

        for item in subset {
            if case .error(let err) = item {
                return ScalarValue.error(err)
            }
        }

        if fnName == "ARRAYTOTEXT" || fnName == "CONCAT" {
            let sep = fnName == "ARRAYTOTEXT" ? ", " : ""
            var parts: [String] = []
            parts.reserveCapacity(subset.count)
            for item in subset {
                switch coerceToString(item) {
                case .success(let str):
                    parts.append(str)
                case .failure(let err):
                    return ScalarValue.error(err)
                }
            }
            return ScalarValue.text(parts.joined(separator: sep))
        }

        if fnName == "SINGLE" {
            return subset.count == 1 ? subset[0] : ScalarValue.error(ExcelError.value)
        }

        let nums = subset.compactMap { numericFromMatrixCell($0) }
        switch fnName {
        case "SUM":
            return ScalarValue.number(nums.reduce(0.0, +))
        case "AVERAGE":
            guard !nums.isEmpty else {
                return ScalarValue.error(ExcelError.div0)
            }
            return ScalarValue.number(nums.reduce(0.0, +) / Double(nums.count))
        case "MAX":
            return ScalarValue.number(nums.max() ?? 0.0)
        case "MIN":
            return ScalarValue.number(nums.min() ?? 0.0)
        case "PRODUCT":
            return ScalarValue.number(nums.isEmpty ? 0.0 : nums.reduce(1.0, *))
        case "MEDIAN":
            guard !nums.isEmpty else {
                return ScalarValue.error(ExcelError.num)
            }
            let sorted = nums.sorted()
            let mid = sorted.count / 2
            let med = sorted.count.isMultiple(of: 2)
                ? 0.5 * (sorted[mid - 1] + sorted[mid])
                : sorted[mid]
            return ScalarValue.number(med)
        case "VAR", "VAR.S", "STDEV", "STDEV.S":
            guard nums.count >= 2 else {
                return ScalarValue.error(ExcelError.div0)
            }
            let mean = nums.reduce(0.0, +) / Double(nums.count)
            let sumSq = nums.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            let variance = sumSq / Double(nums.count - 1)
            return ScalarValue.number(fnName.hasPrefix("STDEV") ? Foundation.sqrt(variance) : variance)
        case "VARP", "VAR.P", "STDEVP", "STDEV.P":
            guard !nums.isEmpty else {
                return ScalarValue.error(ExcelError.div0)
            }
            let mean = nums.reduce(0.0, +) / Double(nums.count)
            let sumSq = nums.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            let variance = sumSq / Double(nums.count)
            return ScalarValue.number(fnName.hasPrefix("STDEV") ? Foundation.sqrt(variance) : variance)
        case "PERCENTOF":
            for item in allValues {
                if case .error(let err) = item {
                    return ScalarValue.error(err)
                }
            }
            let allSum = allValues.compactMap { numericFromMatrixCell($0) }.reduce(0.0, +)
            guard allSum != 0.0 else {
                return ScalarValue.error(ExcelError.div0)
            }
            return ScalarValue.number(nums.reduce(0.0, +) / allSum)
        default:
            return ScalarValue.error(ExcelError.value)
        }
    }

    private mutating func resolveFieldHeadersMode(
        args: [FormulaAST],
        idx: Int,
        values: [[ScalarValue]],
        context: EvaluationContext
    ) throws(ExcelError) -> Int {
        if idx < args.count && !isOmittedArg(args, idx) {
            let mode = try argInt(args, idx, context: context)
            guard (0...3).contains(mode) else {
                throw ExcelError.value
            }
            return mode
        }
        if values.count >= 2 {
            let firstHasText = values[0].contains { cell in
                if case .text = cell { return true }
                return false
            }
            let firstHasNum = values[0].contains { numericFromMatrixCell($0) != nil }
            let secondHasNum = values[1].contains { numericFromMatrixCell($0) != nil }
            if firstHasText && !firstHasNum && secondHasNum {
                return 1
            }
        }
        return 0
    }

    private mutating func parseSortOrderSpecs(
        args: [FormulaAST],
        idx: Int,
        maxColumn: Int,
        defaultCols: Int,
        context: EvaluationContext
    ) throws(ExcelError) -> [Int] {
        guard idx < args.count && !isOmittedArg(args, idx) else {
            return defaultCols > 0 ? Array(1...defaultCols) : []
        }
        let cells = flattenMatrix(valueToMatrix(evaluateAST(args[idx], context: context)))
        var specs: [Int] = []
        specs.reserveCapacity(cells.count)
        for cell in cells {
            let num = try coerceToNumber(cell).get()
            let spec = Int(Foundation.trunc(num))
            guard spec != 0, abs(spec) <= maxColumn else {
                throw ExcelError.value
            }
            specs.append(spec)
        }
        return specs
    }

    private mutating func parseFilterMask(
        args: [FormulaAST],
        idx: Int,
        expectedCount: Int,
        context: EvaluationContext
    ) throws(ExcelError) -> [Bool] {
        guard idx < args.count && !isOmittedArg(args, idx) else {
            return [Bool](repeating: true, count: expectedCount)
        }
        let mat = valueToMatrix(evaluateAST(args[idx], context: context))
        let flat = flattenMatrix(mat)
        guard flat.count == expectedCount else {
            throw ExcelError.value
        }
        var mask: [Bool] = []
        mask.reserveCapacity(expectedCount)
        for cell in flat {
            if case .blank = cell {
                mask.append(false)
            } else {
                let flag = try coerceToBoolean(cell).get()
                mask.append(flag)
            }
        }
        return mask
    }

    private static func normalizeKeyAtom(_ val: ScalarValue) -> NormalizedKeyAtom {
        switch val {
        case .blank:
            return NormalizedKeyAtom.blank
        case .number(let num):
            let clean = num == 0.0 ? 0.0 : num
            return NormalizedKeyAtom.number(Int64(bitPattern: clean.bitPattern))
        case .date(let date):
            let clean = date.timeIntervalSinceReferenceDate
            return NormalizedKeyAtom.number(Int64(bitPattern: clean.bitPattern))
        case .text(let str):
            return NormalizedKeyAtom.text(str.lowercased())
        case .boolean(let flag):
            return NormalizedKeyAtom.boolean(flag)
        case .error(let err):
            return NormalizedKeyAtom.error(err)
        }
    }

    private static func makeGroupKey(_ tuple: [ScalarValue]) -> GroupKey {
        GroupKey(normalized: tuple.map { normalizeKeyAtom($0) })
    }

    private static func collectUniqueGroups(fields: [[ScalarValue]]) -> [GroupEntry] {
        var entries: [GroupEntry] = []
        var lookup: [GroupKey: Int] = [:]
        for (rIdx, row) in fields.enumerated() {
            let key = makeGroupKey(row)
            if let existing = lookup[key] {
                entries[existing].rowIndices.append(rIdx)
            } else {
                lookup[key] = entries.count
                entries.append(GroupEntry(displayKey: row, rowIndices: [rIdx]))
            }
        }
        return entries
    }

    private static func compareRowsBySpecs(lhs: [ScalarValue], rhs: [ScalarValue], specs: [Int]) -> Bool {
        for spec in specs {
            let colIdx = abs(spec) - 1
            guard colIdx < lhs.count, colIdx < rhs.count else {
                continue
            }
            let cmp = compareScalarsForSort(lhs[colIdx], rhs[colIdx], ascending: spec > 0)
            if cmp != 0 {
                return cmp < 0
            }
        }
        return false
    }

    private static func compareScalarsForSort(_ lhs: ScalarValue, _ rhs: ScalarValue, ascending: Bool) -> Int {
        if lhs == ScalarValue.blank && rhs == ScalarValue.blank {
            return 0
        }
        if lhs == ScalarValue.blank {
            return 1
        }
        if rhs == ScalarValue.blank {
            return -1
        }
        let rankOf: (ScalarValue) -> Int = { item in
            switch item {
            case .number, .date: return 0
            case .text: return 1
            case .boolean: return 2
            case .error: return 3
            case .blank: return 4
            }
        }
        let rLhs = rankOf(lhs)
        let rRhs = rankOf(rhs)
        let rawCmp: Int
        if rLhs != rRhs {
            rawCmp = rLhs < rRhs ? -1 : 1
        } else {
            switch (lhs, rhs) {
            case (.number(let aVal), .number(let bVal)):
                rawCmp = aVal == bVal ? 0 : (aVal < bVal ? -1 : 1)
            case (.date(let aDate), .date(let bDate)):
                rawCmp = aDate == bDate ? 0 : (aDate < bDate ? -1 : 1)
            case (.text(let aStr), .text(let bStr)):
                let res = aStr.lowercased().compare(bStr.lowercased())
                rawCmp = res == .orderedSame ? 0 : (res == .orderedAscending ? -1 : 1)
            case (.boolean(let aBool), .boolean(let bBool)):
                rawCmp = aBool == bBool ? 0 : (!aBool ? -1 : 1)
            default:
                rawCmp = 0
            }
        }
        return ascending ? rawCmp : -rawCmp
    }

    // MARK: - 4. Regex & East Asian / Thai Text Functions

    private mutating func evaluateRegexOrEastAsianText(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "REGEXTEST":
            return try evalRegexTest(arguments: arguments, context: context)
        case "REGEXEXTRACT":
            return try evalRegexExtract(arguments: arguments, context: context)
        case "REGEXREPLACE":
            return try evalRegexReplace(arguments: arguments, context: context)
        case "ASC":
            try requireArgs(arguments, 1)
            let txt = try argString(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.text(EastAsianTextTables.convertToASC(txt)))
        case "JIS", "DBCS":
            try requireArgs(arguments, 1)
            let txt = try argString(arguments, 0, context: context)
            return FormulaValue.scalar(ScalarValue.text(EastAsianTextTables.convertToJIS(txt)))
        case "BAHTTEXT":
            try requireArgs(arguments, 1)
            let num = try argNumber(arguments, 0, context: context)
            let baht = try EastAsianTextTables.formatBahtText(num)
            return FormulaValue.scalar(ScalarValue.text(baht))
        default:
            return nil
        }
    }

    private mutating func evalRegexTest(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...3)
        let pattern = try argString(arguments, 1, context: context)
        let caseMode = try argInt(arguments, 2, default: 0, context: context)
        guard caseMode == 0 || caseMode == 1 else {
            throw ExcelError.value
        }
        let regex = try Self.compileRegex(pattern: pattern, caseMode: caseMode)
        let textVal = evaluateAST(arguments[0], context: context)
        if case .array(let mat) = textVal {
            var outMat: [[ScalarValue]] = []
            for row in mat {
                var outRow: [ScalarValue] = []
                for cell in row {
                    switch coerceToString(cell) {
                    case .success(let str):
                        outRow.append(ScalarValue.boolean(Self.regexMatches(regex: regex, text: str)))
                    case .failure(let err):
                        outRow.append(ScalarValue.error(err))
                    }
                }
                outMat.append(outRow)
            }
            return FormulaValue.array(outMat)
        }
        let text = try argString(arguments, 0, context: context)
        return FormulaValue.scalar(ScalarValue.boolean(Self.regexMatches(regex: regex, text: text)))
    }

    private mutating func evalRegexExtract(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 2...4)
        let text = try argString(arguments, 0, context: context)
        let pattern = try argString(arguments, 1, context: context)
        let returnMode = try argInt(arguments, 2, default: 0, context: context)
        let caseMode = try argInt(arguments, 3, default: 0, context: context)
        guard (0...2).contains(returnMode), caseMode == 0 || caseMode == 1 else {
            throw ExcelError.value
        }
        if pattern.isEmpty {
            if returnMode == 2 {
                throw ExcelError.na
            }
            return returnMode == 1
                ? FormulaValue.array([[ScalarValue.text("")]])
                : FormulaValue.scalar(ScalarValue.text(""))
        }
        guard let regex = try Self.compileRegex(pattern: pattern, caseMode: caseMode) else {
            return FormulaValue.scalar(ScalarValue.text(""))
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        if returnMode == 0 {
            guard let first = regex.firstMatch(in: text, options: [], range: fullRange),
                  let swiftRange = Range(first.range, in: text) else {
                throw ExcelError.na
            }
            return FormulaValue.scalar(ScalarValue.text(String(text[swiftRange])))
        }

        if returnMode == 1 {
            let matches = regex.matches(in: text, options: [], range: fullRange)
            guard !matches.isEmpty else {
                throw ExcelError.na
            }
            let row = matches.map { match -> ScalarValue in
                if let swiftRange = Range(match.range, in: text) {
                    return ScalarValue.text(String(text[swiftRange]))
                }
                return ScalarValue.text("")
            }
            return FormulaValue.array([row])
        }

        guard regex.numberOfCaptureGroups > 0,
              let first = regex.firstMatch(in: text, options: [], range: fullRange) else {
            throw ExcelError.na
        }
        var captures: [ScalarValue] = []
        captures.reserveCapacity(regex.numberOfCaptureGroups)
        for grp in 1...regex.numberOfCaptureGroups {
            let nsRange = first.range(at: grp)
            if nsRange.location != NSNotFound, let swiftRange = Range(nsRange, in: text) {
                captures.append(ScalarValue.text(String(text[swiftRange])))
            } else {
                captures.append(ScalarValue.text(""))
            }
        }
        return FormulaValue.array([captures])
    }

    private mutating func evalRegexReplace(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 3...5)
        let text = try argString(arguments, 0, context: context)
        let pattern = try argString(arguments, 1, context: context)
        let replacement = try argString(arguments, 2, context: context)
        let occurrence = try argInt(arguments, 3, default: 0, context: context)
        let caseMode = try argInt(arguments, 4, default: 0, context: context)
        guard caseMode == 0 || caseMode == 1 else {
            throw ExcelError.value
        }
        guard let regex = try Self.compileRegex(pattern: pattern, caseMode: caseMode) else {
            return FormulaValue.scalar(ScalarValue.text(text))
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        if occurrence == 0 {
            let replaced = regex.stringByReplacingMatches(
                in: text, options: [], range: fullRange, withTemplate: replacement
            )
            return FormulaValue.scalar(ScalarValue.text(replaced))
        }
        let allMatches = regex.matches(in: text, options: [], range: fullRange)
        let targetIdx = occurrence > 0 ? (occurrence - 1) : (allMatches.count + occurrence)
        guard targetIdx >= 0, targetIdx < allMatches.count else {
            return FormulaValue.scalar(ScalarValue.text(text))
        }
        let targetMatch = allMatches[targetIdx]
        guard let swiftRange = Range(targetMatch.range, in: text) else {
            return FormulaValue.scalar(ScalarValue.text(text))
        }
        let expanded = regex.replacementString(
            for: targetMatch, in: text, offset: 0, template: replacement
        )
        var result = text
        result.replaceSubrange(swiftRange, with: expanded)
        return FormulaValue.scalar(ScalarValue.text(result))
    }

    private static func compileRegex(
        pattern: String,
        caseMode: Int
    ) throws(ExcelError) -> NSRegularExpression? {
        if pattern.isEmpty {
            return nil
        }
        let opts: NSRegularExpression.Options = caseMode == 1 ? [.caseInsensitive] : []
        do {
            return try NSRegularExpression(pattern: pattern, options: opts)
        } catch {
            throw ExcelError.value
        }
    }

    private static func regexMatches(regex: NSRegularExpression?, text: String) -> Bool {
        guard let reg = regex else {
            return true
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return reg.firstMatch(in: text, options: [], range: range) != nil
    }

    // MARK: - 5. Database Functions (DSUM .. DVARP)

    private static let databaseFunctions: Set<String> = [
        "DSUM", "DCOUNT", "DCOUNTA", "DAVERAGE", "DMAX", "DMIN",
        "DGET", "DPRODUCT", "DSTDEV", "DSTDEVP", "DVAR", "DVARP"
    ]

    private mutating func evaluateDatabaseFunction(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        guard Self.databaseFunctions.contains(name) else {
            return nil
        }
        try requireArgs(arguments, 3)
        let dbMat = valueToMatrix(evaluateAST(arguments[0], context: context))
        let critMat = valueToMatrix(evaluateAST(arguments[2], context: context))
        guard !dbMat.isEmpty, !dbMat[0].isEmpty,
              critMat.count >= 2, !critMat[0].isEmpty else {
            throw ExcelError.value
        }

        let dbHeaders = dbMat[0]
        let allowsOmittedField = (name == "DCOUNT" || name == "DCOUNTA")
        let targetCol = try resolveDatabaseFieldColumn(
            arguments: arguments,
            headers: dbHeaders,
            allowOmitted: allowsOmittedField,
            context: context
        )

        var critColMap: [Int?] = []
        critColMap.reserveCapacity(critMat[0].count)
        for critHead in critMat[0] {
            if critHead == ScalarValue.blank {
                critColMap.append(nil)
            } else {
                let headStr = try coerceToString(critHead).get()
                let matchIdx = findHeaderColumnIndex(name: headStr, headers: dbHeaders)
                critColMap.append(matchIdx)
            }
        }

        var matchedRows: [[ScalarValue]] = []
        if dbMat.count >= 2 {
            for rIdx in 1..<dbMat.count {
                let record = dbMat[rIdx]
                if recordMatchesCriteriaTable(record: record, critMat: critMat, colMap: critColMap) {
                    matchedRows.append(record)
                }
            }
        }

        guard let colIdx = targetCol else {
            return FormulaValue.scalar(ScalarValue.number(Double(matchedRows.count)))
        }

        if name == "DGET" {
            if matchedRows.isEmpty {
                throw ExcelError.value
            }
            if matchedRows.count > 1 {
                throw ExcelError.num
            }
            return FormulaValue.scalar(matchedRows[0][colIdx])
        }

        let fieldCells = matchedRows.map { $0[colIdx] }
        switch name {
        case "DSUM":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "SUM", subset: fieldCells, allValues: []))
        case "DCOUNT":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "COUNT", subset: fieldCells, allValues: []))
        case "DCOUNTA":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "COUNTA", subset: fieldCells, allValues: []))
        case "DAVERAGE":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "AVERAGE", subset: fieldCells, allValues: []))
        case "DMAX":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "MAX", subset: fieldCells, allValues: []))
        case "DMIN":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "MIN", subset: fieldCells, allValues: []))
        case "DPRODUCT":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "PRODUCT", subset: fieldCells, allValues: []))
        case "DSTDEV":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "STDEV.S", subset: fieldCells, allValues: []))
        case "DSTDEVP":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "STDEV.P", subset: fieldCells, allValues: []))
        case "DVAR":
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "VAR.S", subset: fieldCells, allValues: []))
        default: // DVARP
            return FormulaValue.scalar(evaluateBuiltInEta(fnName: "VAR.P", subset: fieldCells, allValues: []))
        }
    }

    private mutating func resolveDatabaseFieldColumn(
        arguments: [FormulaAST],
        headers: [ScalarValue],
        allowOmitted: Bool,
        context: EvaluationContext
    ) throws(ExcelError) -> Int? {
        if isOmittedArg(arguments, 1) {
            if allowOmitted {
                return nil
            }
            throw ExcelError.value
        }
        let fieldScalar = argScalar(arguments, 1, context: context)
        switch fieldScalar {
        case .error(let err):
            throw err
        case .blank:
            if allowOmitted {
                return nil
            }
            throw ExcelError.value
        case .number(let num):
            let colIdx = Int(Foundation.trunc(num))
            guard colIdx >= 1, colIdx <= headers.count else {
                throw ExcelError.value
            }
            return colIdx - 1
        case .text(let label):
            if label.isEmpty && allowOmitted {
                return nil
            }
            if let found = findHeaderColumnIndex(name: label, headers: headers) {
                return found
            }
            throw ExcelError.value
        default:
            throw ExcelError.value
        }
    }

    private mutating func findHeaderColumnIndex(name: String, headers: [ScalarValue]) -> Int? {
        let trimmed = name.trimmingCharacters(in: CharacterSet.whitespaces)
        for (idx, cell) in headers.enumerated() {
            if case .success(let hStr) = coerceToString(cell) {
                if hStr.caseInsensitiveCompare(name) == .orderedSame
                    || hStr.trimmingCharacters(in: CharacterSet.whitespaces)
                        .caseInsensitiveCompare(trimmed) == .orderedSame {
                    return idx
                }
            }
        }
        return nil
    }

    private mutating func recordMatchesCriteriaTable(
        record: [ScalarValue],
        critMat: [[ScalarValue]],
        colMap: [Int?]
    ) -> Bool {
        for rIdx in 1..<critMat.count {
            let critRow = critMat[rIdx]
            var rowMatches = true
            for cIdx in 0..<min(critRow.count, colMap.count) {
                let critVal = critRow[cIdx]
                if critVal == ScalarValue.blank {
                    continue
                }
                if let dbCol = colMap[cIdx], dbCol < record.count {
                    if !cellMatchesCriterion(cell: record[dbCol], criterion: critVal) {
                        rowMatches = false
                        break
                    }
                } else {
                    switch critVal {
                    case .boolean(let flag):
                        if !flag { rowMatches = false }
                    case .number(let num):
                        if num == 0.0 { rowMatches = false }
                    default:
                        rowMatches = false
                    }
                    if !rowMatches {
                        break
                    }
                }
            }
            if rowMatches {
                return true
            }
        }
        return false
    }

    private mutating func cellMatchesCriterion(cell: ScalarValue, criterion: ScalarValue) -> Bool {
        if case .error = criterion {
            return cell == criterion
        }
        if case .error = cell {
            return false
        }
        switch criterion {
        case .blank:
            return true
        case .boolean(let flag):
            return cell == ScalarValue.boolean(flag)
        case .number(let target):
            guard let cellNum = numericFromMatrixCell(cell) else {
                return false
            }
            return cellNum == target
        case .date:
            guard let target = numericFromMatrixCell(criterion),
                  let cellNum = numericFromMatrixCell(cell) else {
                return false
            }
            return cellNum == target
        case .text(let rawCrit):
            return evaluateTextCriterion(cell: cell, rawCrit: rawCrit)
        case .error:
            return false
        }
    }

    private mutating func evaluateTextCriterion(cell: ScalarValue, rawCrit: String) -> Bool {
        let opAndRhs = Self.parseComparisonPrefix(rawCrit)
        let opStr = opAndRhs.opStr
        let rhs = opAndRhs.rhs

        if rhs.isEmpty {
            if opStr == "=" {
                return cell == ScalarValue.blank || cell == ScalarValue.text("")
            }
            if opStr == "<>" {
                return cell != ScalarValue.blank && cell != ScalarValue.text("")
            }
        }

        let trimmedRhs = rhs.trimmingCharacters(in: CharacterSet.whitespaces)
        if trimmedRhs.caseInsensitiveCompare("TRUE") == .orderedSame
            || trimmedRhs.caseInsensitiveCompare("FALSE") == .orderedSame {
            let targetBool = trimmedRhs.caseInsensitiveCompare("TRUE") == .orderedSame
            if opStr == "=" {
                return cell == ScalarValue.boolean(targetBool)
            }
            if opStr == "<>" {
                return cell != ScalarValue.boolean(targetBool)
            }
        }

        if !Self.containsWildcards(rhs), let rhsNum = Double(trimmedRhs), rhsNum.isFinite {
            if opStr == "<>" {
                guard let cellNum = numericFromMatrixCell(cell) else {
                    return true
                }
                return cellNum != rhsNum
            }
            guard let cellNum = numericFromMatrixCell(cell) else {
                return false
            }
            switch opStr {
            case "=": return cellNum == rhsNum
            case ">": return cellNum > rhsNum
            case ">=": return cellNum >= rhsNum
            case "<": return cellNum < rhsNum
            case "<=": return cellNum <= rhsNum
            default: return false
            }
        }

        if opStr == "=" || opStr == "<>" {
            let cellStr: String
            switch cell {
            case .text(let str):
                cellStr = str
            case .blank:
                cellStr = ""
            default:
                if opStr == "<>" {
                    return true
                }
                return false
            }
            let matched = Self.wildcardMatch(text: cellStr, pattern: rhs)
            return opStr == "=" ? matched : !matched
        }

        guard case .text(let cellStr) = cell else {
            return false
        }
        let cmp = cellStr.lowercased().compare(rhs.lowercased())
        switch opStr {
        case ">": return cmp == .orderedDescending
        case ">=": return cmp == .orderedDescending || cmp == .orderedSame
        case "<": return cmp == .orderedAscending
        case "<=": return cmp == .orderedAscending || cmp == .orderedSame
        default: return false
        }
    }

    private static func parseComparisonPrefix(_ raw: String) -> (opStr: String, rhs: String) {
        for prefix in [">=", "<=", "<>", ">", "<", "="] where raw.hasPrefix(prefix) {
            return (opStr: prefix, rhs: String(raw.dropFirst(prefix.count)))
        }
        return (opStr: "=", rhs: raw)
    }

    private static func containsWildcards(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?") || pattern.contains("~")
    }

    private static func wildcardMatch(text: String, pattern: String) -> Bool {
        let tChars = Array(text.lowercased())
        let pChars = Array(pattern.lowercased())
        var pTokens: [(char: Character, isWildStar: Bool, isWildQ: Bool)] = []
        var pIdx = 0
        while pIdx < pChars.count {
            let cur = pChars[pIdx]
            if cur == "~" && pIdx + 1 < pChars.count {
                pTokens.append((char: pChars[pIdx + 1], isWildStar: false, isWildQ: false))
                pIdx += 2
            } else if cur == "*" {
                pTokens.append((char: "*", isWildStar: true, isWildQ: false))
                pIdx += 1
            } else if cur == "?" {
                pTokens.append((char: "?", isWildStar: false, isWildQ: true))
                pIdx += 1
            } else {
                pTokens.append((char: cur, isWildStar: false, isWildQ: false))
                pIdx += 1
            }
        }

        var tPos = 0
        var pPos = 0
        var starIdx = -1
        var matchPos = 0

        while tPos < tChars.count {
            if pPos < pTokens.count
                && (pTokens[pPos].isWildQ || (!pTokens[pPos].isWildStar && pTokens[pPos].char == tChars[tPos])) {
                tPos += 1
                pPos += 1
            } else if pPos < pTokens.count && pTokens[pPos].isWildStar {
                starIdx = pPos
                matchPos = tPos
                pPos += 1
            } else if starIdx != -1 {
                pPos = starIdx + 1
                matchPos += 1
                tPos = matchPos
            } else {
                return false
            }
        }
        while pPos < pTokens.count && pTokens[pPos].isWildStar {
            pPos += 1
        }
        return pPos == pTokens.count
    }

    // MARK: - 6. Financial Discount Securities, VDB, Complex Trig & AREAS

    private mutating func evaluateFinancialComplexOrRef(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "VDB":
            return try evalVDB(arguments: arguments, context: context)
        case "DISC", "INTRATE", "RECEIVED", "PRICEDISC", "YIELDDISC":
            return try evalDiscountSecurity(name: name, arguments: arguments, context: context)
        case "IMCOS", "IMSIN", "IMTAN", "IMCSC", "IMSEC", "IMCOT", "IMSINH", "IMCOSH":
            return try evalComplexTrig(name: name, arguments: arguments, context: context)
        case "AREAS":
            return try evalAreas(arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalVDB(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 5...7)
        let cost = try argNumber(arguments, 0, context: context)
        let salvage = try argNumber(arguments, 1, context: context)
        let life = try argNumber(arguments, 2, context: context)
        let startPeriod = try argNumber(arguments, 3, context: context)
        let endPeriod = try argNumber(arguments, 4, context: context)
        let factor = try argNumber(arguments, 5, default: 2.0, context: context)
        let noSwitch = try argBool(arguments, 6, default: false, context: context)

        guard cost >= 0.0, salvage >= 0.0, life > 0.0, factor > 0.0,
            startPeriod >= 0.0, endPeriod >= startPeriod, endPeriod <= life else {
            throw ExcelError.num
        }
        if cost == 0.0 || startPeriod == endPeriod {
            return FormulaValue.scalar(ScalarValue.number(0.0))
        }

        let maxIdx = Int(Foundation.ceil(endPeriod))
        var bookVal = cost
        var switchedToSL = false
        var slRate = 0.0
        var totalDep = 0.0

        for idx in 0..<maxIdx {
            let pStart = Double(idx)
            let pEnd = min(Double(idx + 1), life)
            let pLen = pEnd - pStart
            guard pLen > 0.0 else {
                break
            }
            let periodDep: Double
            if bookVal <= salvage {
                periodDep = 0.0
            } else if noSwitch {
                let rawDdb = bookVal * (factor / life) * pLen
                periodDep = min(rawDdb, bookVal - salvage)
            } else {
                if !switchedToSL {
                    let remLife = life - pStart
                    let candSL = remLife > 0.0 ? ((bookVal - salvage) / remLife) : 0.0
                    let candDDB = bookVal * (factor / life)
                    if candSL > candDDB {
                        switchedToSL = true
                        slRate = candSL
                    }
                }
                if switchedToSL {
                    periodDep = min(slRate * pLen, max(0.0, bookVal - salvage))
                } else {
                    let rawDdb = bookVal * (factor / life) * pLen
                    periodDep = min(rawDdb, max(0.0, bookVal - salvage))
                }
            }

            let ovStart = max(startPeriod, pStart)
            let ovEnd = min(endPeriod, pEnd)
            if ovEnd > ovStart {
                totalDep += periodDep * ((ovEnd - ovStart) / pLen)
            }
            bookVal = max(salvage, bookVal - periodDep)
        }
        return FormulaValue.scalar(ScalarValue.number(totalDep))
    }

    private mutating func evalDiscountSecurity(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 4...5)
        let setSerial = Foundation.floor(try argDateSerial(arguments, 0, context: context))
        let matSerial = Foundation.floor(try argDateSerial(arguments, 1, context: context))
        let param3 = try argNumber(arguments, 2, context: context)
        let param4 = try argNumber(arguments, 3, context: context)
        let basis = try argInt(arguments, 4, default: 0, context: context)

        guard setSerial.isFinite, matSerial.isFinite, setSerial >= 0.0,
              setSerial < matSerial, param3 > 0.0, param4 > 0.0,
              (0...4).contains(basis) else {
            throw ExcelError.num
        }

        let yfVal = Self.yearFraction(
            setSerial: Int(setSerial),
            matSerial: Int(matSerial),
            basis: basis,
            uses1904: workbook.uses1904DateSystem
        )
        guard yfVal > 0.0 else {
            throw ExcelError.num
        }

        let res: Double
        switch name {
        case "DISC":
            res = (param4 - param3) / param4 / yfVal
        case "INTRATE":
            res = (param4 - param3) / param3 / yfVal
        case "RECEIVED":
            let denom = 1.0 - param4 * yfVal
            guard denom > 0.0 else {
                throw ExcelError.num
            }
            res = param3 / denom
        case "PRICEDISC":
            res = param4 - param3 * param4 * yfVal
        default:
            res = (param4 - param3) / param3 / yfVal
        }
        guard res.isFinite else {
            throw ExcelError.num
        }
        return FormulaValue.scalar(ScalarValue.number(res))
    }

    private static func yearFraction(setSerial: Int, matSerial: Int, basis: Int, uses1904: Bool) -> Double {
        let actualDays = Double(matSerial - setSerial)
        switch basis {
        case 2:
            return actualDays / 360.0
        case 3:
            return actualDays / 365.0
        case 0:
            let start = serialToCivilDate(serial: setSerial, uses1904: uses1904)
            let end = serialToCivilDate(serial: matSerial, uses1904: uses1904)
            var d1 = start.day
            var d2 = end.day
            let startFebEnd = start.month == 2 && start.day == daysInMonth(year: start.year, month: 2)
            let endFebEnd = end.month == 2 && end.day == daysInMonth(year: end.year, month: 2)
            if startFebEnd && endFebEnd {
                d2 = 30
            }
            if d1 == 31 || startFebEnd {
                d1 = 30
            }
            if d2 == 31 && d1 == 30 {
                d2 = 30
            }
            let days360 = (end.year - start.year) * 360 + (end.month - start.month) * 30 + (d2 - d1)
            return Double(days360) / 360.0
        case 4:
            let start = serialToCivilDate(serial: setSerial, uses1904: uses1904)
            let end = serialToCivilDate(serial: matSerial, uses1904: uses1904)
            let d1 = min(start.day, 30)
            let d2 = min(end.day, 30)
            let days360 = (end.year - start.year) * 360 + (end.month - start.month) * 30 + (d2 - d1)
            return Double(days360) / 360.0
        default:
            let start = serialToCivilDate(serial: setSerial, uses1904: uses1904)
            let end = serialToCivilDate(serial: matSerial, uses1904: uses1904)
            let withinOneYear = (start.year == end.year)
                || (end.year == start.year + 1
                    && (end.month < start.month || (end.month == start.month && end.day <= start.day)))
            if withinOneYear {
                if start.year == end.year && isLeapYear(start.year) {
                    return actualDays / 366.0
                }
                let startTouchesFeb29 = isLeapYear(start.year)
                    && (start.month < 2 || (start.month == 2 && start.day <= 29))
                let endTouchesFeb29 = isLeapYear(end.year)
                    && (end.month > 2 || (end.month == 2 && end.day == 29))
                return actualDays / ((startTouchesFeb29 || endTouchesFeb29) ? 366.0 : 365.0)
            }
            var totalYearDays = 0
            for yr in start.year...end.year {
                totalYearDays += isLeapYear(yr) ? 366 : 365
            }
            let avgYear = Double(totalYearDays) / Double(end.year - start.year + 1)
            return actualDays / avgYear
        }
    }

    private static func isLeapYear(_ year: Int) -> Bool {
        (year.isMultiple(of: 4) && !year.isMultiple(of: 100)) || year.isMultiple(of: 400)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: return isLeapYear(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    private static func serialToCivilDate(serial: Int, uses1904: Bool) -> CivilDate {
        if !uses1904 && serial == 60 {
            return CivilDate(year: 1900, month: 2, day: 29)
        }
        let unixDays: Int
        if uses1904 {
            unixDays = serial - 24107
        } else if serial < 60 {
            unixDays = serial - 25568
        } else {
            unixDays = serial - 25569
        }
        let shifted = unixDays + 719468
        let era = (shifted >= 0 ? shifted : shifted - 146096) / 146097
        let doe = shifted - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let yr = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? (mp + 3) : (mp - 9)
        let year = yr + (month <= 2 ? 1 : 0)
        return CivilDate(year: year, month: month, day: day)
    }

    // MARK: - Complex Trig / Hyperbolic Functions & AREAS

    private mutating func evalComplexTrig(
        name: String,
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 1)
        let zVal = try parseComplexScalar(argScalar(arguments, 0, context: context))
        let xRe = zVal.real
        let yIm = zVal.imag

        let outRe: Double
        let outIm: Double
        switch name {
        case "IMCOS":
            outRe = Foundation.cos(xRe) * Foundation.cosh(yIm)
            outIm = -Foundation.sin(xRe) * Foundation.sinh(yIm)
        case "IMSIN":
            outRe = Foundation.sin(xRe) * Foundation.cosh(yIm)
            outIm = Foundation.cos(xRe) * Foundation.sinh(yIm)
        case "IMCOSH":
            outRe = Foundation.cosh(xRe) * Foundation.cos(yIm)
            outIm = Foundation.sinh(xRe) * Foundation.sin(yIm)
        case "IMSINH":
            outRe = Foundation.sinh(xRe) * Foundation.cos(yIm)
            outIm = Foundation.cosh(xRe) * Foundation.sin(yIm)
        case "IMTAN":
            if abs(yIm) > 40.0 {
                outRe = 2.0 * Foundation.exp(-2.0 * abs(yIm)) * Foundation.sin(2.0 * xRe)
                outIm = yIm > 0.0 ? 1.0 : -1.0
            } else {
                let denom = Foundation.cos(2.0 * xRe) + Foundation.cosh(2.0 * yIm)
                guard denom != 0.0 else {
                    throw ExcelError.num
                }
                outRe = Foundation.sin(2.0 * xRe) / denom
                outIm = Foundation.sinh(2.0 * yIm) / denom
            }
        case "IMCOT":
            if abs(yIm) > 40.0 {
                outRe = 2.0 * Foundation.exp(-2.0 * abs(yIm)) * Foundation.sin(2.0 * xRe)
                outIm = yIm > 0.0 ? -1.0 : 1.0
            } else {
                let denom = Foundation.cosh(2.0 * yIm) - Foundation.cos(2.0 * xRe)
                guard denom != 0.0 else {
                    throw ExcelError.num
                }
                outRe = Foundation.sin(2.0 * xRe) / denom
                outIm = -Foundation.sinh(2.0 * yIm) / denom
            }
        case "IMSEC":
            let cosRe = Foundation.cos(xRe) * Foundation.cosh(yIm)
            let cosIm = -Foundation.sin(xRe) * Foundation.sinh(yIm)
            let rec = try Self.complexReciprocal(real: cosRe, imag: cosIm)
            outRe = rec.real
            outIm = rec.imag
        default:
            let sinRe = Foundation.sin(xRe) * Foundation.cosh(yIm)
            let sinIm = Foundation.cos(xRe) * Foundation.sinh(yIm)
            let rec = try Self.complexReciprocal(real: sinRe, imag: sinIm)
            outRe = rec.real
            outIm = rec.imag
        }

        let formatted = try formatComplexValue(
            ComplexValue(real: outRe, imag: outIm, unit: zVal.unit)
        )
        return FormulaValue.scalar(ScalarValue.text(formatted))
    }

    private static func complexReciprocal(
        real: Double,
        imag: Double
    ) throws(ExcelError) -> (real: Double, imag: Double) {
        guard real.isFinite || imag.isFinite else {
            throw ExcelError.num
        }
        if real == 0.0 && imag == 0.0 {
            throw ExcelError.num
        }
        if abs(real) >= abs(imag) {
            let ratio = imag / real
            let denom = real + imag * ratio
            return (real: 1.0 / denom, imag: -ratio / denom)
        }
        let ratio = real / imag
        let denom = real * ratio + imag
        return (real: ratio / denom, imag: -1.0 / denom)
    }

    private mutating func parseComplexScalar(_ scalar: ScalarValue) throws(ExcelError) -> ComplexValue {
        switch scalar {
        case .error(let err):
            throw err
        case .boolean:
            throw ExcelError.value
        case .blank:
            return ComplexValue(real: 0.0, imag: 0.0, unit: "i")
        case .number(let num):
            guard num.isFinite else {
                throw ExcelError.num
            }
            return ComplexValue(real: num, imag: 0.0, unit: "i")
        case .date:
            let num = try coerceToNumber(scalar).get()
            return ComplexValue(real: num, imag: 0.0, unit: "i")
        case .text(let raw):
            return try Self.parseComplexText(raw)
        }
    }

    private static func parseComplexText(_ raw: String) throws(ExcelError) -> ComplexValue {
        let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespaces)
        guard !trimmed.isEmpty else {
            throw ExcelError.num
        }
        if !trimmed.hasSuffix("i") && !trimmed.hasSuffix("j") {
            guard let reVal = Double(trimmed), reVal.isFinite else {
                throw ExcelError.num
            }
            return ComplexValue(real: reVal, imag: 0.0, unit: "i")
        }
        let unit = String(trimmed.suffix(1))
        let body = String(trimmed.dropLast())
        if body.isEmpty || body == "+" {
            return ComplexValue(real: 0.0, imag: 1.0, unit: unit)
        }
        if body == "-" {
            return ComplexValue(real: 0.0, imag: -1.0, unit: unit)
        }

        let chars = Array(body)
        var splitPos: Int?
        for idx in stride(from: chars.count - 1, through: 1, by: -1) {
            let cur = chars[idx]
            let prev = chars[idx - 1]
            if (cur == "+" || cur == "-") && prev != "e" && prev != "E" {
                splitPos = idx
                break
            }
        }

        if let pos = splitPos {
            let reStr = String(chars[0..<pos]).trimmingCharacters(in: CharacterSet.whitespaces)
            let imStr = String(chars[pos..<chars.count]).replacingOccurrences(of: " ", with: "")
            guard let reVal = Double(reStr), reVal.isFinite else {
                throw ExcelError.num
            }
            let imVal: Double
            if imStr == "+" {
                imVal = 1.0
            } else if imStr == "-" {
                imVal = -1.0
            } else if let parsedIm = Double(imStr), parsedIm.isFinite {
                imVal = parsedIm
            } else {
                throw ExcelError.num
            }
            return ComplexValue(real: reVal, imag: imVal, unit: unit)
        }

        guard let imOnly = Double(body), imOnly.isFinite else {
            throw ExcelError.num
        }
        return ComplexValue(real: 0.0, imag: imOnly, unit: unit)
    }

    private mutating func formatComplexValue(_ val: ComplexValue) throws(ExcelError) -> String {
        guard val.real.isFinite, val.imag.isFinite else {
            throw ExcelError.num
        }
        let reClean = val.real == 0.0 ? 0.0 : val.real
        let imClean = val.imag == 0.0 ? 0.0 : val.imag
        let reStr = try coerceToString(ScalarValue.number(reClean)).get()
        if imClean == 0.0 {
            return reStr
        }
        let imMagStr: String
        if imClean == 1.0 {
            imMagStr = val.unit
        } else if imClean == -1.0 {
            imMagStr = "-" + val.unit
        } else {
            let numStr = try coerceToString(ScalarValue.number(imClean)).get()
            imMagStr = numStr + val.unit
        }
        if reClean == 0.0 {
            return imMagStr
        }
        return imClean > 0.0 ? "\(reStr)+\(imMagStr)" : "\(reStr)\(imMagStr)"
    }

    private mutating func evalAreas(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else {
            throw ExcelError.value
        }
        if arguments.count > 1 {
            var total = 0
            for arg in arguments {
                total += try countReferenceAreas(arg, context: context)
            }
            return FormulaValue.scalar(ScalarValue.number(Double(total)))
        }
        let count = try countReferenceAreas(arguments[0], context: context)
        return FormulaValue.scalar(ScalarValue.number(Double(count)))
    }

    private mutating func countReferenceAreas(
        _ ast: FormulaAST,
        context: EvaluationContext
    ) throws(ExcelError) -> Int {
        if case .functionCall(let fnName, let subArgs) = ast {
            let upper = fnName.uppercased()
            if upper == "," || upper == "UNION" || upper == "_UNION" {
                var sum = 0
                for sub in subArgs {
                    sum += try countReferenceAreas(sub, context: context)
                }
                return sum
            }
        }
        let evaluated = evaluateAST(ast, context: context)
        if case .scalar(.error(let err)) = evaluated {
            throw err
        }
        if case .reference = evaluated {
            return 1
        }
        if isReferenceAST(ast) {
            return 1
        }
        throw ExcelError.value
    }

    // MARK: - Shared Matrix & Coercion Helpers

    private func isOmittedArg(_ args: [FormulaAST], _ idx: Int) -> Bool {
        guard idx < args.count else {
            return true
        }
        if case .omitted = args[idx] {
            return true
        }
        return false
    }

    private func isReferenceAST(_ ast: FormulaAST) -> Bool {
        switch ast {
        case .cell, .columnRange, .rowRange, .named, .structuredReference, .spillRange:
            return true
        case .functionCall(let fnName, _):
            let upper = Self.stripExcelFunctionPrefix(fnName)
            return ["INDEX", "OFFSET", "INDIRECT", "CHOOSE", "IF", "IFS", "SWITCH", "XLOOKUP"].contains(upper)
        default:
            return false
        }
    }

    private func flattenMatrix(_ mat: [[ScalarValue]]) -> [ScalarValue] {
        var flat: [ScalarValue] = []
        for row in mat {
            flat.append(contentsOf: row)
        }
        return flat
    }

    private mutating func numericFromMatrixCell(_ cell: ScalarValue) -> Double? {
        switch cell {
        case .number(let num):
            return num.isFinite ? num : nil
        case .date:
            if case .success(let serial) = coerceToNumber(cell), serial.isFinite {
                return serial
            }
            return nil
        default:
            return nil
        }
    }

    private mutating func collectMatrixNumbers(
        _ ast: FormulaAST,
        context: EvaluationContext
    ) throws(ExcelError) -> [Double] {
        let evaluated = evaluateAST(ast, context: context)
        return try collectMatrixNumbersFromValue(evaluated)
    }

    private mutating func collectMatrixNumbersFromValue(_ val: FormulaValue) throws(ExcelError) -> [Double] {
        let mat = valueToMatrix(val)
        var nums: [Double] = []
        for row in mat {
            for cell in row {
                if case .error(let err) = cell {
                    throw err
                }
                if let num = numericFromMatrixCell(cell) {
                    nums.append(num)
                }
            }
        }
        return nums
    }

    private mutating func collectVariadicStatsNumbers(
        arguments: [FormulaAST],
        context: EvaluationContext
    ) throws(ExcelError) -> [Double] {
        var nums: [Double] = []
        for ast in arguments {
            if case .omitted = ast {
                continue
            }
            let evaluated = evaluateAST(ast, context: context)
            switch evaluated {
            case .array, .reference:
                let sub = try collectMatrixNumbersFromValue(evaluated)
                nums.append(contentsOf: sub)
            case .scalar(let scalar):
                if isReferenceAST(ast) {
                    if case .error(let err) = scalar {
                        throw err
                    }
                    if let num = numericFromMatrixCell(scalar) {
                        nums.append(num)
                    }
                } else {
                    let coerced = try coerceToNumber(scalar).get()
                    nums.append(coerced)
                }
            case .omitted:
                continue
            case .lambda:
                throw ExcelError.value
            }
        }
        return nums
    }
}
