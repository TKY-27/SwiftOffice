import Foundation
#if canImport(WASILibc)
import WASILibc
#elseif canImport(WinSDK)
import ucrt
#endif

// MARK: - Math, Trig, Rounding, Combinatorics, Aggregates and Matrix Functions

extension FormulaEvaluationEngine {
    mutating func evaluateMathTrigMatrixEngineeringFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let kernel = Self.unaryMathOrTrigKernel(for: name) {
            return try liftUnaryNumber(arguments, context: context, kernel: kernel)
        }
        if let res = try evaluateRandomOrSumAggregate(name: name, arguments: arguments, context: context) {
            return res
        }
        if let res = try evaluateRoundingFunction(name: name, arguments: arguments, context: context) {
            return res
        }
        if let res = try evaluatePowerLogOrCombinatoric(name: name, arguments: arguments, context: context) {
            return res
        }
        if let res = try evaluateMatrixFunction(name: name, arguments: arguments, context: context) {
            return res
        }
        return try evaluateEngineeringOrComplexFunction(name: name, arguments: arguments, context: context)
    }

    private static func unaryMathOrTrigKernel(for name: String) -> ((Double) throws(ExcelError) -> Double)? {
        if let k = unaryTrigOrHyperbolicKernel(for: name) { return k }
        if let k = unaryBasicScalarMathKernel(for: name) { return k }
        return unaryEvenOddFactorialKernel(for: name)
    }

    private static func unaryTrigOrHyperbolicKernel(for name: String) -> ((Double) throws(ExcelError) -> Double)? {
        switch name {
        case "SIN", "COS", "TAN", "COT", "CSC", "SEC":
            return { x throws(ExcelError) in
                guard abs(x) < 134_217_728 else { throw .num }
                let value: Double = switch name {
                case "SIN", "CSC": sin(x)
                case "COS", "SEC": cos(x)
                default: tan(x)
                }
                if name == "SIN" || name == "COS" || name == "TAN" { return value }
                guard value != 0 else { throw .div0 }
                return 1 / value
            }
        case "ASIN": return { x throws(ExcelError) in guard abs(x) <= 1.0 else { throw .num }; return asin(x) }
        case "ACOS": return { x throws(ExcelError) in guard abs(x) <= 1.0 else { throw .num }; return acos(x) }
        case "ATAN": return { atan($0) }
        case "ACOT": return { (.pi / 2.0) - atan($0) }
        default: return unaryHyperbolicKernel(for: name)
        }
    }

    private static func unaryHyperbolicKernel(for name: String) -> ((Double) throws(ExcelError) -> Double)? {
        switch name {
        case "SINH": return { sinh($0) }
        case "COSH": return { cosh($0) }
        case "TANH": return { tanh($0) }
        case "COTH": return { x throws(ExcelError) in guard x != 0 else { throw .div0 }; return 1.0 / tanh(x) }
        case "CSCH": return { x throws(ExcelError) in guard x != 0 else { throw .div0 }; return 1.0 / sinh(x) }
        case "SECH": return { 1.0 / cosh($0) }
        case "ASINH": return { asinh($0) }
        case "ACOSH": return { x throws(ExcelError) in guard x >= 1.0 else { throw .num }; return acosh(x) }
        case "ATANH": return { x throws(ExcelError) in guard x > -1.0 && x < 1.0 else { throw .num }; return atanh(x) }
        case "ACOTH":
            return { x throws(ExcelError) in
                guard abs(x) > 1.0 else { throw .num }
                return 0.5 * Foundation.log((x + 1.0) / (x - 1.0))
            }
        case "RADIANS": return { $0 * .pi / 180.0 }
        case "DEGREES": return { $0 * 180.0 / .pi }
        default: return nil
        }
    }

    private static func unaryBasicScalarMathKernel(for name: String) -> ((Double) throws(ExcelError) -> Double)? {
        switch name {
        case "ABS": return { abs($0) }
        case "SIGN": return { $0 > 0 ? 1.0 : ($0 < 0 ? -1.0 : 0.0) }
        case "INT": return { floor($0) }
        case "SQRT": return { x throws(ExcelError) in guard x >= 0 else { throw .num }; return sqrt(x) }
        case "SQRTPI": return { x throws(ExcelError) in guard x >= 0 else { throw .num }; return sqrt(x * .pi) }
        case "EXP": return { exp($0) }
        case "LN": return { x throws(ExcelError) in guard x > 0 else { throw .num }; return Foundation.log(x) }
        case "LOG10": return { x throws(ExcelError) in guard x > 0 else { throw .num }; return Foundation.log10(x) }
        case "ERF.PRECISE": return { SpecialMath.erf($0) }
        case "ERFC", "ERFC.PRECISE": return { SpecialMath.erfc($0) }
        default: return nil
        }
    }

    private static func unaryEvenOddFactorialKernel(for name: String) -> ((Double) throws(ExcelError) -> Double)? {
        switch name {
        case "EVEN":
            return { x in
                guard x != 0.0 else { return 0.0 }
                let ax = abs(x)
                if ax >= 9_007_199_254_740_992.0 { return x }
                let u = ceil(ax >= 1.0 ? ax * (1.0 - 1e-15) : ax)
                let evenU = u.truncatingRemainder(dividingBy: 2.0) == 0.0 ? u : u + 1.0
                return x < 0 ? -evenU : evenU
            }
        case "ODD":
            return { x in
                guard x != 0.0 else { return 1.0 }
                let ax = abs(x)
                if ax >= 9_007_199_254_740_992.0 { return x }
                let u = ceil(ax >= 1.0 ? ax * (1.0 - 1e-15) : ax)
                let oddU = u.truncatingRemainder(dividingBy: 2.0) == 1.0 ? u : u + 1.0
                return x < 0 ? -oddU : oddU
            }
        case "FACT":
            return { x throws(ExcelError) in
                guard x >= 0 && x < 171.0 else { throw .num }
                let n = Int(trunc(x))
                return n <= 1 ? 1.0 : (2...n).reduce(1.0) { $0 * Double($1) }
            }
        case "FACTDOUBLE":
            return { x throws(ExcelError) in
                guard x >= -1.0 && x < 301.0 else { throw .num }
                let n = Int(trunc(x))
                if n <= 1 { return 1.0 }
                var prod = 1.0
                for k in stride(from: n, through: 2, by: -2) {
                    prod *= Double(k)
                    guard prod.isFinite else { throw .num }
                }
                return prod
            }
        default:
            return nil
        }
    }

    private mutating func evaluateRandomOrSumAggregate(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "PI": try requireArgs(arguments, 0); return .scalar(.number(Double.pi))
        case "RAND": try requireArgs(arguments, 0); return .scalar(.number(Double.random(in: 0.0..<1.0)))
        case "RANDBETWEEN":
            return try liftBinaryNumber(arguments, context: context) { loRaw, hiRaw throws(ExcelError) in
                let loCeil = ceil(loRaw), hiFloor = floor(hiRaw)
                guard loCeil.isFinite, hiFloor.isFinite, loCeil <= hiFloor,
                      loCeil >= -4.611686018427388e18, hiFloor <= 4.611686018427388e18 else { throw .num }
                return Double(Int64.random(in: Int64(loCeil)...Int64(hiFloor)))
            }
        case "RANDARRAY": return try evalRandArray(arguments: arguments, context: context)
        case "SUM", "PRODUCT", "SUMSQ":
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let err): throw err
            case .success(let nums):
                let res: Double
                if name == "SUM" {
                    res = nums.reduce(0.0, +)
                } else if name == "PRODUCT" {
                    res = nums.isEmpty ? 0.0 : nums.reduce(1.0, *)
                } else {
                    res = nums.reduce(0.0) { $0 + $1 * $1 }
                }
                return .scalar(res.isFinite ? .number(res) : .error(.num))
            }
        default:
            return try evaluatePairedSumOrSubtotal(name: name, arguments: arguments, context: context)
        }
    }

    private mutating func evaluatePairedSumOrSubtotal(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "SUMX2MY2", "SUMX2PY2", "SUMXMY2":
            try requireArgs(arguments, 2)
            let pairs = try extractPairedMatrixNumbers(
                arguments[0], arguments[1], requireSameShape: false, context: context
            )
            guard !pairs.isEmpty else { throw .div0 }
            let total = pairs.reduce(0.0) { acc, p in
                switch name {
                case "SUMX2MY2": return acc + (p.0 * p.0 - p.1 * p.1)
                case "SUMX2PY2": return acc + (p.0 * p.0 + p.1 * p.1)
                default: let d = p.0 - p.1; return acc + d * d
                }
            }
            return .scalar(total.isFinite ? .number(total) : .error(.num))
        case "SUMIF":
            try requireArgs(arguments, 2...3)
            return try evalSumIfOrAverageIf(arguments: arguments, context: context, isAverage: false)
        case "SUMIFS":
            guard arguments.count >= 3 && arguments.count % 2 == 1 else { throw .value }
            return try evalMultiCriteriaAggregate(arguments: arguments, context: context, mode: .sum)
        case "SUMPRODUCT": return try evalSumProduct(arguments: arguments, context: context)
        case "SUBTOTAL":
            guard arguments.count >= 2 else { throw .value }
            let code = try argInt(arguments, 0, context: context)
            guard (1...11).contains(code) || (101...111).contains(code) else { throw .value }
            return computeSubtotalOrAggregate(
                functionCode: code > 100 ? code - 100 : code, dataArgs: Array(arguments.dropFirst()), kParam: nil,
                context: context, ignoreNestedSubtotal: true, excludedRows: code > 100 ? .hidden : .filtered, ignoreErrors: false
            )
        case "AGGREGATE":
            guard arguments.count >= 3 else { throw .value }
            let fn = try argInt(arguments, 0, context: context), opt = try argInt(arguments, 1, context: context)
            guard (1...19).contains(fn), (0...7).contains(opt) else { throw .value }
            let kVal: Double? = fn >= 14
                ? (try requireArgs(arguments, 4), try argNumber(arguments, 3, context: context)).1 : nil
            return computeSubtotalOrAggregate(
                functionCode: fn, dataArgs: fn >= 14 ? [arguments[2]] : Array(arguments.dropFirst(2)), kParam: kVal,
                // From LARGE on, the data can be a calculation over ranges, such as A1:A9/(B1:B9=1).
                context: fn >= 14 ? context.arrayContext : context, ignoreNestedSubtotal: opt <= 3,
                excludedRows: opt % 2 == 1 ? .hidden : .none, ignoreErrors: (opt & 2) != 0
            )
        default:
            return nil
        }
    }

    private mutating func evalRandArray(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        try requireArgs(arguments, 0...5)
        let rows = try argInt(arguments, 0, default: 1, context: context)
        let cols = try argInt(arguments, 1, default: 1, context: context)
        let lo = try argNumber(arguments, 2, default: 0.0, context: context)
        let hi = try argNumber(arguments, 3, default: 1.0, context: context)
        let whole = try argBool(arguments, 4, default: false, context: context)
        guard rows >= 1, cols >= 1, lo <= hi else { throw .value }
        guard allowsArray(rows: rows, columns: cols) else { throw .num }
        if whole {
            let loCeil = ceil(lo), hiFloor = floor(hi)
            guard loCeil.isFinite, hiFloor.isFinite,
                  loCeil >= -4.611686018427388e18, hiFloor <= 4.611686018427388e18 else { throw .num }
            let ilo = Int64(loCeil), ihi = Int64(hiFloor)
            guard ilo <= ihi else { throw .value }
            return .array((0..<rows).map { _ in
                (0..<cols).map { _ in .number(Double(Int64.random(in: ilo...ihi))) }
            })
        }
        guard (hi - lo).isFinite else { throw .num }
        return .array((0..<rows).map { _ in
            (0..<cols).map { _ in .number(lo == hi ? lo : Double.random(in: lo..<hi)) }
        })
    }

    private mutating func evalSumProduct(arguments: [FormulaAST], context: EvaluationContext) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        let matrices = arguments.map { valueToMatrix(evaluateAST($0, context: context)) }
        let rows = matrices[0].count, cols = matrices[0][0].count
        for mat in matrices where mat.count != rows || mat[0].count != cols { throw .value }
        let uses1904 = workbook.uses1904DateSystem
        var total = 0.0
        for r in 0..<rows {
            for c in 0..<cols {
                var prod = 1.0
                for mat in matrices {
                    switch mat[r][c] {
                    case .error(let e): throw e
                    case .number(let n): prod *= n
                    case .date(let d): prod *= ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                    case .text where rows == 1 && cols == 1: throw .value
                    default: prod = 0.0
                    }
                }
                total += prod
            }
        }
        return .scalar(total.isFinite ? .number(total) : .error(.num))
    }

    private mutating func evaluateRoundingFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "ROUND", "ROUNDUP", "ROUNDDOWN", "TRUNC":
            let minA = name == "TRUNC" ? 1 : 2
            return try liftBinaryNumber(arguments, minArgs: minA, defaultSecond: 0.0, context: context) { x, dRaw throws(ExcelError) in
                guard abs(dRaw) <= Double(Int32.max / 2) else { throw .num }
                let d = Int(trunc(dRaw))
                if name == "ROUND" { return ExcelMathHelpers.roundHalfAwayFromZero(x, digits: d) }
                if name == "ROUNDUP" { return ExcelMathHelpers.roundAwayFromZero(x, digits: d) }
                return ExcelMathHelpers.roundTowardZero(x, digits: d)
            }
        case "MROUND":
            return try liftBinaryNumber(arguments, context: context) { x, mult throws(ExcelError) in
                if mult == 0.0 || x == 0.0 { return 0.0 }
                if (x > 0 && mult < 0) || (x < 0 && mult > 0) { throw .num }
                return (x / mult).rounded() * mult
            }
        case "CEILING", "FLOOR":
            let isFloor = (name == "FLOOR")
            return try liftBinaryNumber(arguments, context: context) { x, sig throws(ExcelError) in
                if x == 0.0 { return 0.0 }
                if sig == 0.0 { if isFloor { throw .div0 }; return 0.0 }
                if x > 0 && sig < 0 { throw .num }
                let towardZero = isFloor ? !(x < 0 && sig > 0) : (x < 0 && sig > 0)
                let mode: SpreadsheetFormat.RoundingMode = towardZero ? .towardZero : .awayFromZero
                return SpreadsheetFormat.roundDecimal(x / sig, digits: 0, mode: mode) * sig
            }
        case "CEILING.MATH", "CEILING.PRECISE", "ECMA.CEILING", "ISO.CEILING", "FLOOR.MATH", "FLOOR.PRECISE":
            return try evalCeilingFloorMath(name: name, arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evaluatePowerLogOrCombinatoric(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "LOG":
            return try liftBinaryNumber(arguments, minArgs: 1, defaultSecond: 10.0, context: context) { num, base throws(ExcelError) in
                guard num > 0 && base > 0 else { throw .num }
                guard base != 1 else { throw .div0 }
                return Foundation.log(num) / Foundation.log(base)
            }
        case "ATAN2":
            return try liftBinaryNumber(arguments, context: context) { x, y throws(ExcelError) in
                guard x != 0.0 || y != 0.0 else { throw .div0 }
                return atan2(y, x)
            }
        case "MOD":
            return try liftBinaryNumber(arguments, context: context) { n, d throws(ExcelError) in
                guard d != 0.0 else { throw .div0 }
                // shortcut: refine the approximate Excel limit once probes around 2^50 / 1000 are available.
                guard abs(n / d) < 1_125_900_000_000 else { throw .num }
                let remainder = n.truncatingRemainder(dividingBy: d)
                return remainder != 0 && remainder.sign != d.sign ? remainder + d : remainder
            }
        case "QUOTIENT":
            return try liftBinaryNumber(arguments, context: context) { n, d throws(ExcelError) in
                guard d != 0.0 else { throw .div0 }
                return trunc(n / d)
            }
        case "POWER":
            return try liftBinaryNumber(arguments, context: context) { base, exp throws(ExcelError) in
                try SpecialMath.excelPower(base, exp)
            }
        case "COMBIN", "COMBINA":
            return try evalCombin(withRep: name == "COMBINA", arguments: arguments, context: context)
        case "GCD", "LCM":
            return try evalGcdOrLcm(isGCD: name == "GCD", arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evalCeilingFloorMath(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let isPrecise = name.hasSuffix(".PRECISE") || ["ECMA.CEILING", "ISO.CEILING"].contains(name)
        let isFloor = name.hasPrefix("FLOOR")
        let defs: [Int: ScalarValue] = [1: .number(1.0), 2: .number(0.0)]
        return try liftArgs(arguments, arity: 1...(isPrecise ? 2 : 3), defaults: defs, context: context) { a throws(ExcelError) in
            let x = try a.num(0), sig = abs(try a.num(1))
            if x == 0.0 || sig == 0.0 { return .number(0.0) }
            if isPrecise {
                return .number((isFloor ? floor(x / sig + 1e-14) : ceil(x / sig - 1e-14)) * sig)
            }
            let mode = try a.num(2)
            let away: Bool = !isFloor ? (x > 0 || mode != 0.0) : (x < 0 && mode == 0.0)
            let rm: SpreadsheetFormat.RoundingMode = away ? .awayFromZero : .towardZero
            return .number(SpreadsheetFormat.roundDecimal(x / sig, digits: 0, mode: rm) * sig)
        }
    }

    private mutating func evalCombin(
        withRep: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        try liftBinaryNumber(arguments, context: context) { nRaw, kRaw throws(ExcelError) in
            guard nRaw >= 0, kRaw >= 0,
                  nRaw < Double(Int32.max / 2), kRaw < Double(Int32.max / 2) else { throw .num }
            let n0 = Int(trunc(nRaw)), k = Int(trunc(kRaw))
            if withRep && n0 == 0 && k == 0 { return 1.0 }
            let n = withRep ? (n0 + k - 1) : n0
            guard !withRep || n0 >= 1, k <= n else { throw .num }
            let effK = min(k, n - k)
            if effK == 0 { return 1.0 }
            var res = 1.0
            for i in 1...effK {
                res = res * Double(n - effK + i) / Double(i)
                guard res.isFinite else { throw .num }
            }
            return res.rounded()
        }
    }

    private mutating func evalGcdOrLcm(
        isGCD: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        switch collectAggregateNumbers(arguments: arguments, context: context) {
        case .failure(let e): throw e
        case .success(let nums):
            if nums.isEmpty { return .scalar(.number(0.0)) }
            let maxExcelInt = 9_007_199_254_740_992.0
            if isGCD {
                var g: Int64 = 0
                for d in nums {
                    guard d.isFinite && d >= 0 && d <= maxExcelInt else { throw .num }
                    g = Self.gcd64(g, Int64(trunc(d)))
                }
                return .scalar(.number(Double(g)))
            }
            var l = 1.0
            for d in nums {
                guard d.isFinite && d >= 0 && d <= maxExcelInt else { throw .num }
                let v = Int64(trunc(d))
                if v == 0 { return .scalar(.number(0.0)) }
                l = (l / Double(Self.gcd64(Int64(l), v))) * Double(v)
                guard l.isFinite && l <= maxExcelInt else { throw .num }
            }
            return .scalar(.number(l))
        }
    }

    private static func gcd64(_ a: Int64, _ b: Int64) -> Int64 {
        var x = abs(a), y = abs(b)
        while y != 0 { (x, y) = (y, x % y) }
        return x
    }

    // MARK: - Matrix Algebra and Paired Matrix Helpers

    private mutating func evaluateMatrixFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "SEQUENCE":
            try requireArgs(arguments, 1...4)
            let rows = try argInt(arguments, 0, default: 1, context: context)
            let cols = try argInt(arguments, 1, default: 1, context: context)
            var cur = try argNumber(arguments, 2, default: 1.0, context: context)
            let step = try argNumber(arguments, 3, default: 1.0, context: context)
            if rows == 0 || cols == 0 { throw .calc }
            guard rows >= 1 && cols >= 1 && rows <= CellAddress.maxRow && cols <= CellAddress.maxColumn else {
                throw .value
            }
            guard allowsArray(rows: rows, columns: cols) else { throw .num }
            return .array((0..<rows).map { _ in
                (0..<cols).map { _ in defer { cur += step }; return .number(cur) }
            })
        case "MUNIT":
            try requireArgs(arguments, 1)
            let n = try argInt(arguments, 0, context: context)
            guard n >= 1 && n <= 2048 else { throw .value }
            return .array((0..<n).map { r in (0..<n).map { c in .number(r == c ? 1.0 : 0.0) } })
        case "MMULT":
            try requireArgs(arguments, 2)
            let a = try extractNumericMatrix(arguments[0], context: context)
            let b = try extractNumericMatrix(arguments[1], context: context)
            let m = a.count, n = a[0].count, p = b[0].count
            guard b.count == n else { throw .value }
            guard allowsArray(rows: m, columns: p) else { throw .num }
            _ = try Self.stepCount(Double(m) * Double(p) * Double(n) / 100)
            return .array((0..<m).map { i in
                (0..<p).map { j in
                    let s = (0..<n).reduce(0.0) { $0 + a[i][$1] * b[$1][j] }
                    return s.isFinite ? .number(s) : .error(.num)
                }
            })
        case "MDETERM":
            try requireArgs(arguments, 1)
            let mat = try extractNumericMatrix(arguments[0], context: context)
            guard mat.count == mat[0].count else { throw .value }
            guard mat.count <= Self.maxSquareMatrix else { throw .num }
            return .scalar(.number(try Self.matrixDeterminant(mat)))
        case "MINVERSE":
            try requireArgs(arguments, 1)
            let mat = try extractNumericMatrix(arguments[0], context: context)
            guard mat.count == mat[0].count else { throw .value }
            guard mat.count <= Self.maxSquareMatrix else { throw .num }
            return .array((try Self.matrixInverse(mat)).map { $0.map(ScalarValue.number) })
        default:
            return nil
        }
    }

    /// The time grows with the third power of the size.
    private static let maxSquareMatrix = 500

    mutating func extractNumericMatrix(_ ast: FormulaAST, context: EvaluationContext) throws(ExcelError) -> [[Double]] {
        let mat = valueToMatrix(evaluateAST(ast, context: context))
        let uses1904 = workbook.uses1904DateSystem
        return try mat.map { row throws(ExcelError) in
            try row.map { cell throws(ExcelError) in
                switch cell {
                case .error(let e): throw e
                case .number(let v): return v
                case .date(let d): return ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
                default: throw .value
                }
            }
        }
    }

    mutating func extractPairedMatrixNumbers(
        _ astA: FormulaAST, _ astB: FormulaAST, requireSameShape: Bool, context: EvaluationContext
    ) throws(ExcelError) -> [(Double, Double)] {
        let aMat = valueToMatrix(evaluateAST(astA, context: context))
        let bMat = valueToMatrix(evaluateAST(astB, context: context))
        if requireSameShape { guard aMat.count == bMat.count && aMat[0].count == bMat[0].count else { throw .na } }
        let aFlat = aMat.flatMap { $0 }, bFlat = bMat.flatMap { $0 }
        guard aFlat.count == bFlat.count else { throw .na }
        let uses1904 = workbook.uses1904DateSystem
        var pairs: [(Double, Double)] = []
        for idx in aFlat.indices {
            if case .error(let e) = aFlat[idx] { throw e }
            if case .error(let e) = bFlat[idx] { throw e }
            let an: Double? = switch aFlat[idx] {
            case .number(let n): n
            case .date(let d): ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: nil
            }
            let bn: Double? = switch bFlat[idx] {
            case .number(let n): n
            case .date(let d): ExcelDateConverter.dateToSerial(d, uses1904: uses1904)
            default: nil
            }
            if let an, let bn { pairs.append((an, bn)) }
        }
        return pairs
    }

    private static func matrixDeterminant(_ matrix: [[Double]]) throws(ExcelError) -> Double {
        let n = matrix.count
        var a = matrix, sign = 1.0
        for col in 0..<n {
            var pivotRow = col
            for r in (col + 1)..<n where abs(a[r][col]) > abs(a[pivotRow][col]) { pivotRow = r }
            if abs(a[pivotRow][col]) < 1e-15 { return 0.0 }
            if pivotRow != col { a.swapAt(col, pivotRow); sign = -sign }
            let pivot = a[col][col]
            for r in (col + 1)..<n {
                let factor = a[r][col] / pivot
                for c in (col + 1)..<n { a[r][c] -= factor * a[col][c] }
            }
        }
        let det = (0..<n).reduce(sign) { $0 * a[$1][$1] }
        guard det.isFinite else { throw .num }
        return det
    }

    private static func matrixInverse(_ matrix: [[Double]]) throws(ExcelError) -> [[Double]] {
        let n = matrix.count
        var aug = (0..<n).map { r -> [Double] in
            var row = matrix[r] + [Double](repeating: 0.0, count: n)
            row[n + r] = 1.0
            return row
        }
        for col in 0..<n {
            var pivotRow = col
            for r in (col + 1)..<n where abs(aug[r][col]) > abs(aug[pivotRow][col]) { pivotRow = r }
            guard abs(aug[pivotRow][col]) >= 1e-13 else { throw .num }
            if pivotRow != col { aug.swapAt(col, pivotRow) }
            let pivot = aug[col][col]
            for c in col..<(2 * n) { aug[col][c] /= pivot }
            for r in 0..<n where r != col && aug[r][col] != 0.0 {
                let factor = aug[r][col]
                for c in col..<(2 * n) { aug[r][c] -= factor * aug[col][c] }
            }
        }
        return aug.map { Array($0[n..<(2 * n)]) }
    }
}
