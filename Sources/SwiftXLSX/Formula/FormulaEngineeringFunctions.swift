import Foundation
#if canImport(WASILibc)
import WASILibc
#elseif canImport(WinSDK)
import ucrt
#endif

// MARK: - Engineering, Bessel, Radix, Bitwise, Roman and Complex Number Functions

extension FormulaEvaluationEngine {
    mutating func evaluateEngineeringOrComplexFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        if let res = try evaluateErfBesselOrRoman(name: name, arguments: arguments, context: context) {
            return res
        }
        if let res = try evaluateRadixFunction(name: name, arguments: arguments, context: context) {
            return res
        }
        if let res = try evaluateBitwiseOrUnitFunction(name: name, arguments: arguments, context: context) {
            return res
        }
        if let res = try evaluateMultinomialOrSeriesSum(name: name, arguments: arguments, context: context) {
            return res
        }
        switch name {
        case "COMPLEX", "IMREAL", "IMAGINARY", "IMABS", "IMARGUMENT", "IMCONJUGATE",
             "IMSUM", "IMSUB", "IMPRODUCT", "IMDIV", "IMPOWER", "IMSQRT",
             "IMEXP", "IMLN", "IMLOG10", "IMLOG2", "IMSIN", "IMCOS", "IMTAN",
             "IMSEC", "IMCSC", "IMCOT", "IMSINH", "IMCOSH", "IMCSCH", "IMSECH":
            return try evalComplexEngineeringFunction(name: name, arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private mutating func evaluateErfBesselOrRoman(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "ERF":
            try requireArgs(arguments, 1...2)
            if arguments.count == 1 || arguments[1] == .omitted {
                return try liftUnaryNumber([arguments[0]], context: context) { SpecialMath.erf($0) }
            }
            return try liftBinaryNumber(arguments, context: context) { SpecialMath.erf($1) - SpecialMath.erf($0) }
        case "BESSELJ", "BESSELI", "BESSELY", "BESSELK":
            return try liftBinaryNumber(arguments, context: context) { x, nRaw throws(ExcelError) in
                guard nRaw.isFinite && nRaw >= 0 && nRaw <= 100_000.0 else { throw .num }
                let n = Int(trunc(nRaw))
                return switch name {
                case "BESSELJ": try SpecialMath.besselJ(n: n, x: x)
                case "BESSELI": try SpecialMath.besselI(n: n, x: x)
                case "BESSELY": try SpecialMath.besselY(n: n, x: x)
                default: try SpecialMath.besselK(n: n, x: x)
                }
            }
        case "ROMAN":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(0)], context: context) { a throws(ExcelError) in
                let num = try a.int(0)
                guard num >= 0 && num <= 3999 else { throw .value }
                if num == 0 { return .text("") }
                let form: Int = if case .boolean(let b) = a.values[1] { b ? 0 : 4 } else { try a.int(1) }
                guard (0...4).contains(form) else { throw .value }
                return .text(Self.formatRoman(num, form: form))
            }
        case "ARABIC":
            return try liftUnaryString(arguments, context: context) { raw throws(ExcelError) in
                let s = raw.trimmingCharacters(in: .whitespaces).uppercased()
                guard s.count <= 255 else { throw .value }
                if s.isEmpty { return .number(0.0) }
                let neg = s.hasPrefix("-")
                let body = neg ? String(s.dropFirst()).trimmingCharacters(in: .whitespaces) : s
                guard !body.isEmpty, let val = Self.parseRoman(body) else { throw .value }
                return .number(Double(neg ? -val : val))
            }
        default:
            return nil
        }
    }

    private mutating func evaluateRadixFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "BASE":
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .number(0)], context: context) { a throws(ExcelError) in
                let nRaw = try a.num(0), radix = try a.int(1), minLen = try a.int(2)
                guard nRaw >= 0 && nRaw < 9.007199254740992e15,
                      (2...36).contains(radix), (0...255).contains(minLen) else { throw .num }
                let raw = String(UInt64(trunc(nRaw)), radix: radix, uppercase: true)
                return .text(raw.count < minLen ? String(repeating: "0", count: minLen - raw.count) + raw : raw)
            }
        case "DECIMAL":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                try Self.parseDecimalRadix(text: try a.str(0), radix: try a.int(1))
            }
        case "BIN2DEC", "BIN2HEX", "BIN2OCT", "DEC2BIN", "DEC2HEX", "DEC2OCT",
             "HEX2BIN", "HEX2DEC", "HEX2OCT", "OCT2BIN", "OCT2DEC", "OCT2HEX":
            return try evalRadixEngineeringConversion(name: name, arguments: arguments, context: context)
        default:
            return nil
        }
    }

    private static func parseDecimalRadix(text rawText: String, radix: Int) throws(ExcelError) -> ScalarValue {
        let text = rawText.trimmingCharacters(in: .whitespaces).uppercased()
        guard !text.isEmpty, text.count <= 255, (2...36).contains(radix) else { throw .num }
        var sign = 1.0, slice = text[...]
        if slice.hasPrefix("-") {
            sign = -1.0; slice = slice.dropFirst()
        } else if slice.hasPrefix("+") {
            slice = slice.dropFirst()
        }
        guard !slice.isEmpty else { throw .num }
        var acc = 0.0
        for ch in slice {
            guard let ascii = ch.asciiValue else { throw .num }
            let d = (ascii >= 48 && ascii <= 57)
                ? Int(ascii - 48)
                : ((ascii >= 65 && ascii <= 90) ? Int(ascii - 55) : 99)
            guard d < radix else { throw .num }
            acc = acc * Double(radix) + Double(d)
            guard acc.isFinite else { throw .num }
        }
        return .number(sign * acc)
    }

    private mutating func evaluateBitwiseOrUnitFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "BITAND", "BITOR", "BITXOR":
            return try liftBinaryNumber(arguments, context: context) { aRaw, bRaw throws(ExcelError) in
                let a = try Self.validateBitOperand(aRaw), b = try Self.validateBitOperand(bRaw)
                return Double(name == "BITAND" ? (a & b) : (name == "BITOR" ? (a | b) : (a ^ b)))
            }
        case "BITLSHIFT", "BITRSHIFT":
            return try liftBinaryNumber(arguments, context: context) { nRaw, sRaw throws(ExcelError) in
                let n = try Self.validateBitOperand(nRaw)
                guard sRaw == trunc(sRaw), abs(sRaw) <= 53 else { throw .num }
                let left = (name == "BITLSHIFT") ? Int(sRaw) : -Int(sRaw)
                if left == 0 { return Double(n) }
                if left > 0 {
                    guard left < 48, n <= (((UInt64(1) << 48) - 1) >> left) else { throw .num }
                    return Double(n << left)
                }
                return (-left >= 48) ? 0.0 : Double(n >> (-left))
            }
        case "CONVERT":
            return try liftArgs(arguments, arity: 3...3, context: context) { a throws(ExcelError) in
                .number(try Self.convertEngineeringUnit(try a.num(0), from: try a.str(1), to: try a.str(2)))
            }
        case "DELTA", "GESTEP":
            return try liftArgs(arguments, arity: 1...2, defaults: [1: .number(0.0)], context: context) { a throws(ExcelError) in
                let x = try a.num(0), y = try a.num(1)
                if name == "DELTA" {
                    let eq = SpreadsheetFormat.canonical15DigitBits(x) == SpreadsheetFormat.canonical15DigitBits(y)
                    return .number(eq ? 1.0 : 0.0)
                }
                return .number(x >= y ? 1.0 : 0.0)
            }
        default:
            return nil
        }
    }

    private mutating func evaluateMultinomialOrSeriesSum(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue? {
        switch name {
        case "MULTINOMIAL":
            guard !arguments.isEmpty else { throw .value }
            switch collectAggregateNumbers(arguments: arguments, context: context) {
            case .failure(let e): throw e
            case .success(let nums):
                var sum = 0, logFactSum = 0.0
                for d in nums {
                    guard d >= 0, d <= 170 else { throw .num }
                    let k = Int(trunc(d)); sum += k
                    if k > 1 { for j in 2...k { logFactSum += Foundation.log(Double(j)) } }
                }
                guard sum <= 170 else { throw .num }
                var logTotal = 0.0
                if sum > 1 { for j in 2...sum { logTotal += Foundation.log(Double(j)) } }
                let res = exp(logTotal - logFactSum).rounded()
                guard res.isFinite else { throw .num }
                return .scalar(.number(res))
            }
        case "SERIESSUM":
            try requireArgs(arguments, 4)
            let x = try argNumber(arguments, 0, context: context)
            let n = try argNumber(arguments, 1, context: context)
            let m = try argNumber(arguments, 2, context: context)
            let coeffs = try extractNumericMatrix(arguments[3], context: context).flatMap { $0 }
            guard !coeffs.isEmpty else { throw .value }
            var total = 0.0
            for (idx, c) in coeffs.enumerated() {
                let expVal = n + Double(idx) * m
                if x == 0.0 && expVal < 0.0 { throw .num }
                total += c * pow(x, expVal)
            }
            guard total.isFinite else { throw .num }
            return .scalar(.number(total))
        default:
            return nil
        }
    }

    // MARK: - Complex Number Functions

    private mutating func evalComplexEngineeringFunction(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        switch name {
        case "COMPLEX":
            return try liftArgs(arguments, arity: 2...3, defaults: [2: .text("i")], context: context) { a throws(ExcelError) in
                let re = try a.num(0), im = try a.num(1), sfx = try a.str(2)
                guard sfx == "i" || sfx == "j" else { throw .value }
                return .text(Self.formatComplex(re: re, im: im, suffix: sfx.first ?? "i"))
            }
        case "IMSUM", "IMPRODUCT":
            return try evalImSumOrProduct(isProd: name == "IMPRODUCT", arguments: arguments, context: context)
        case "IMSUB", "IMDIV":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let c1 = try Self.parseComplex(try a.str(0)), c2 = try Self.parseComplex(try a.str(1))
                if let left = c1.suffix, let right = c2.suffix, left != right { throw .num }
                let sfx = c1.suffix ?? c2.suffix ?? "i"
                if name == "IMSUB" {
                    return .text(Self.formatComplex(re: c1.re - c2.re, im: c1.im - c2.im, suffix: sfx))
                }
                let q = try Self.complexReciprocal(real: c2.re, imag: c2.im)
                return .text(Self.formatComplex(
                    re: c1.re * q.0 - c1.im * q.1, im: c1.im * q.0 + c1.re * q.1, suffix: sfx
                ))
            }
        case "IMPOWER":
            return try liftArgs(arguments, arity: 2...2, context: context) { a throws(ExcelError) in
                let c = try Self.parseComplex(try a.str(0)), p = try a.num(1)
                let r = hypot(c.re, c.im)
                if r == 0.0 {
                    if p <= 0.0 { throw .num }
                    return .text("0")
                }
                let theta = atan2(c.im, c.re), rp = pow(r, p)
                guard rp.isFinite else { throw .num }
                return .text(Self.formatComplex(re: rp * cos(p * theta), im: rp * sin(p * theta), suffix: c.suffix ?? "i"))
            }
        default:
            return try liftArgs(arguments, arity: 1...1, context: context) { a throws(ExcelError) in
                if case .boolean = a.values[0] { throw .value }
                let c = try Self.parseComplex(try a.str(0))
                return try Self.evalUnaryComplex(name: name, re: c.re, im: c.im, suffix: c.suffix ?? "i")
            }
        }
    }

    private mutating func evalImSumOrProduct(
        isProd: Bool, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        guard !arguments.isEmpty else { throw .value }
        var accRe = isProd ? 1.0 : 0.0, accIm = 0.0, suffix: Character?
        for arg in arguments {
            for row in valueToMatrix(evaluateAST(arg, context: context)) {
                for cell in row {
                    if case .error(let e) = cell { throw e }
                    if case .blank = cell { continue }
                    let s: String = switch coerceToString(cell) {
                    case .success(let str): str
                    case .failure(let e): throw e
                    }
                    let c = try Self.parseComplex(s)
                    if let unit = c.suffix {
                        if let suffix, suffix != unit { throw .value }
                        suffix = unit
                    }
                    if isProd {
                        (accRe, accIm) = (accRe * c.re - accIm * c.im, accRe * c.im + accIm * c.re)
                    } else {
                        accRe += c.re; accIm += c.im
                    }
                }
            }
        }
        return .scalar(.text(Self.formatComplex(re: accRe, im: accIm, suffix: suffix ?? "i")))
    }

    private static func complexReciprocal(real: Double, imag: Double) throws(ExcelError) -> (Double, Double) {
        guard real.isFinite || imag.isFinite else { throw .num }
        if real == 0.0 && imag == 0.0 { throw .num }
        if abs(real) >= abs(imag) {
            let ratio = imag / real, denom = real + imag * ratio
            return (1.0 / denom, -ratio / denom)
        }
        let ratio = real / imag, denom = real * ratio + imag
        return (ratio / denom, -1.0 / denom)
    }

    private static func evalUnaryComplex(
        name: String, re: Double, im: Double, suffix: Character
    ) throws(ExcelError) -> ScalarValue {
        switch name {
        case "IMREAL": return .number(re)
        case "IMAGINARY": return .number(im)
        case "IMABS": return .number(hypot(re, im))
        case "IMARGUMENT":
            guard re != 0 || im != 0 else { throw .div0 }
            return .number(atan2(im, re))
        case "IMCONJUGATE": return .text(formatComplex(re: re, im: -im, suffix: suffix))
        case "IMSQRT":
            let r = hypot(re, im), theta = atan2(im, re), sr = sqrt(r)
            return .text(formatComplex(re: sr * cos(theta / 2.0), im: sr * sin(theta / 2.0), suffix: suffix))
        case "IMEXP":
            let er = exp(re)
            guard er.isFinite else { throw .num }
            return .text(formatComplex(re: er * cos(im), im: er * sin(im), suffix: suffix))
        case "IMLN", "IMLOG10", "IMLOG2":
            let r = hypot(re, im)
            guard r > 0.0 else { throw .num }
            let scale = name == "IMLN"
                ? 1.0 : (name == "IMLOG10" ? (1.0 / Foundation.log(10.0)) : (1.0 / Foundation.log(2.0)))
            return .text(formatComplex(re: Foundation.log(r) * scale, im: atan2(im, re) * scale, suffix: suffix))
        case "IMSIN": return .text(formatComplex(re: sin(re) * cosh(im), im: cos(re) * sinh(im), suffix: suffix))
        case "IMCOS": return .text(formatComplex(re: cos(re) * cosh(im), im: -sin(re) * sinh(im), suffix: suffix))
        default:
            return try evalUnaryComplexHyperOrReciprocal(name: name, re: re, im: im, suffix: suffix)
        }
    }

    private static func evalUnaryComplexHyperOrReciprocal(
        name: String, re: Double, im: Double, suffix: Character
    ) throws(ExcelError) -> ScalarValue {
        switch name {
        case "IMSINH": return .text(formatComplex(re: sinh(re) * cos(im), im: cosh(re) * sin(im), suffix: suffix))
        case "IMCOSH": return .text(formatComplex(re: cosh(re) * cos(im), im: sinh(re) * sin(im), suffix: suffix))
        case "IMTAN":
            if abs(im) > 40.0 {
                let reLim = 2.0 * exp(-2.0 * abs(im)) * sin(2.0 * re)
                return .text(formatComplex(re: reLim, im: im > 0 ? 1.0 : -1.0, suffix: suffix))
            }
            let d = cos(2.0 * re) + cosh(2.0 * im)
            guard d != 0.0 else { throw .num }
            return .text(formatComplex(re: sin(2.0 * re) / d, im: sinh(2.0 * im) / d, suffix: suffix))
        case "IMCOT":
            if abs(im) > 40.0 {
                let reLim = 2.0 * exp(-2.0 * abs(im)) * sin(2.0 * re)
                return .text(formatComplex(re: reLim, im: im > 0 ? -1.0 : 1.0, suffix: suffix))
            }
            let d = cosh(2.0 * im) - cos(2.0 * re)
            guard d != 0.0 else { throw .num }
            return .text(formatComplex(re: sin(2.0 * re) / d, im: -sinh(2.0 * im) / d, suffix: suffix))
        case "IMSEC":
            let q = try complexReciprocal(real: cos(re) * cosh(im), imag: -sin(re) * sinh(im))
            return .text(formatComplex(re: q.0, im: q.1, suffix: suffix))
        case "IMCSC":
            let q = try complexReciprocal(real: sin(re) * cosh(im), imag: cos(re) * sinh(im))
            return .text(formatComplex(re: q.0, im: q.1, suffix: suffix))
        case "IMSECH":
            let q = try complexReciprocal(real: cosh(re) * cos(im), imag: sinh(re) * sin(im))
            return .text(formatComplex(re: q.0, im: q.1, suffix: suffix))
        default:
            let q = try complexReciprocal(real: sinh(re) * cos(im), imag: cosh(re) * sin(im))
            return .text(formatComplex(re: q.0, im: q.1, suffix: suffix))
        }
    }

    static func parseComplex(_ raw: String) throws(ExcelError) -> (re: Double, im: Double, suffix: Character?) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { throw .num }
        if let pureReal = Double(s), pureReal.isFinite { return (pureReal, 0.0, nil) }
        guard let last = s.last, last == "i" || last == "j" else { throw .num }
        let body = String(s.dropLast())
        if body.isEmpty || body == "+" { return (0.0, 1.0, last) }
        if body == "-" { return (0.0, -1.0, last) }
        let chars = Array(body)
        var splitIdx: Int?
        for idx in stride(from: chars.count - 1, through: 1, by: -1)
            where (chars[idx] == "+" || chars[idx] == "-") && chars[idx - 1] != "e" && chars[idx - 1] != "E" {
            splitIdx = idx
            break
        }
        if let splitIdx {
            let reStr = String(chars[0..<splitIdx]).trimmingCharacters(in: .whitespaces)
            let imStr = String(chars[splitIdx..<chars.count]).replacingOccurrences(of: " ", with: "")
            guard let re = Double(reStr), re.isFinite else { throw .num }
            let im: Double
            if imStr == "+" {
                im = 1.0
            } else if imStr == "-" {
                im = -1.0
            } else {
                guard let parsedIm = Double(imStr), parsedIm.isFinite else { throw .num }
                im = parsedIm
            }
            return (re, im, last)
        }
        guard let pureIm = Double(body), pureIm.isFinite else { throw .num }
        return (0.0, pureIm, last)
    }

    static func formatComplex(re: Double, im: Double, suffix: Character) -> String {
        let r = re == 0.0 ? 0.0 : re, m = im == 0.0 ? 0.0 : im
        if m == 0.0 { return SpreadsheetFormat.canonicalNumberString(r) }
        let signedIm = (m == 1.0)
            ? "\(suffix)"
            : ((m == -1.0) ? "-\(suffix)" : "\(SpreadsheetFormat.canonicalNumberString(m))\(suffix)")
        if r == 0.0 { return signedIm }
        if m > 0 {
            let posIm = (m == 1.0) ? "\(suffix)" : "\(SpreadsheetFormat.canonicalNumberString(m))\(suffix)"
            return "\(SpreadsheetFormat.canonicalNumberString(r))+\(posIm)"
        }
        return "\(SpreadsheetFormat.canonicalNumberString(r))\(signedIm)"
    }

    // MARK: - Roman, Radix and Bitwise Helpers

    private static func validateBitOperand(_ x: Double) throws(ExcelError) -> UInt64 {
        let max48 = Double((UInt64(1) << 48) - 1)
        guard x.isFinite, x >= 0.0, x <= max48, abs(x - x.rounded()) <= 1e-9 else { throw .num }
        return UInt64(x.rounded())
    }

    private static func formatRoman(_ number: Int, form: Int) -> String {
        let tables: [[(Int, String)]] = [
            [
                (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (950, "LM"), (900, "CM"), (500, "D"), (450, "LD"), (400, "CD"),
                (100, "C"), (95, "VC"), (90, "XC"), (50, "L"), (45, "VL"), (40, "XL"),
                (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (990, "XM"), (950, "LM"), (900, "CM"), (500, "D"), (490, "XD"),
                (450, "LD"), (400, "CD"), (100, "C"), (99, "IC"), (95, "VC"), (90, "XC"),
                (50, "L"), (49, "IL"), (45, "VL"), (40, "XL"), (10, "X"), (9, "IX"),
                (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (995, "VM"), (990, "XM"), (950, "LM"), (900, "CM"), (500, "D"),
                (495, "VD"), (490, "XD"), (450, "LD"), (400, "CD"), (100, "C"), (99, "IC"),
                (95, "VC"), (90, "XC"), (50, "L"), (49, "IL"), (45, "VL"), (40, "XL"), (10, "X"),
                (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ],
            [
                (1000, "M"), (999, "IM"), (995, "VM"), (990, "XM"), (950, "LM"), (900, "CM"),
                (500, "D"), (499, "ID"), (495, "VD"), (490, "XD"), (450, "LD"), (400, "CD"),
                (100, "C"), (99, "IC"), (95, "VC"), (90, "XC"), (50, "L"), (49, "IL"),
                (45, "VL"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
            ]
        ]
        var rem = number, out = ""
        for (val, sym) in tables[form] {
            while rem >= val { out += sym; rem -= val }
        }
        return out
    }

    private static func parseRoman(_ s: String) -> Int? {
        let map: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000]
        var vals: [Int] = []
        vals.reserveCapacity(s.count)
        for ch in s {
            guard let v = map[ch] else { return nil }
            vals.append(v)
        }
        var total = 0
        for i in vals.indices {
            total += (i + 1 < vals.count && vals[i] < vals[i + 1]) ? -vals[i] : vals[i]
        }
        return total > 0 ? total : nil
    }

    private static func radixSpec(_ tag: String) -> (radix: Int, bits: Int) {
        switch tag {
        case "BIN": return (2, 10)
        case "OCT": return (8, 30)
        default: return (16, 40)
        }
    }

    private mutating func evalRadixEngineeringConversion(
        name: String, arguments: [FormulaAST], context: EvaluationContext
    ) throws(ExcelError) -> FormulaValue {
        let parts = name.components(separatedBy: "2")
        let src = parts[0], dst = parts[1], hasPlaces = dst != "DEC"
        return try liftArgs(arguments, arity: 1...(hasPlaces ? 2 : 1), context: context) { a throws(ExcelError) in
            let signed: Int64
            if src == "DEC" {
                let d = try a.num(0)
                guard d.isFinite, abs(d) <= 1e15 else { throw .num }
                signed = Int64(trunc(d))
            } else {
                let (radix, bits) = Self.radixSpec(src)
                let s = try a.str(0).trimmingCharacters(in: .whitespaces).uppercased()
                guard !s.isEmpty, s.count <= 10, let u = UInt64(s, radix: radix) else { throw .num }
                let fullMask = (UInt64(1) << bits) - 1
                guard u <= fullMask else { throw .num }
                let signBit = UInt64(1) << (bits - 1)
                signed = (u & signBit) != 0 ? (Int64(u) - Int64(UInt64(1) << bits)) : Int64(u)
            }
            if dst == "DEC" { return .number(Double(signed)) }
            let (radix, bits) = Self.radixSpec(dst)
            let half = Int64(1) << (bits - 1)
            guard signed >= -half && signed < half else { throw .num }
            let places: Int?
            if arguments.count == 2 && arguments[1] != .omitted {
                let p = try a.int(1)
                guard p >= 1 && p <= 10 else { throw .num }
                places = p
            } else {
                places = nil
            }
            if signed < 0 {
                return .text(String(UInt64(Int64(UInt64(1) << bits) + signed), radix: radix, uppercase: true))
            }
            let raw = String(signed, radix: radix, uppercase: true)
            if let p = places {
                guard raw.count <= p else { throw .num }
                return .text(String(repeating: "0", count: p - raw.count) + raw)
            }
            return .text(raw)
        }
    }
}
