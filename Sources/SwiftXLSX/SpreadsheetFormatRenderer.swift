import Foundation

// MARK: - Section Selection and Rendering Dispatch

extension SpreadsheetFormat {
    static func formatNumericValue(
        _ value: Double,
        parsed: ParsedFormat,
        epoch1904: Bool,
        fillWidth: Int?
    ) -> FormattedDisplay {
        let sections = parsed.sections
        guard !sections.isEmpty else {
            return FormattedDisplay(text: formatGeneralNumber(value), colorHex: nil)
        }

        let numericSectionCount = sections.count == 4 ? 3 : sections.count
        let hasExplicitConditions = sections[0..<numericSectionCount].contains { $0.condition != nil }

        let selectedSection: FormatSection
        let effectiveMagnitude: Double
        let prependMinus: Bool

        if hasExplicitConditions {
            var matchedIndex: Int?
            var allPriorExcludedNegatives = true

            for idx in 0..<numericSectionCount {
                if let cond = sections[idx].condition {
                    if cond.matches(value) { matchedIndex = idx; break }
                    if !cond.excludesAllNegatives { allPriorExcludedNegatives = false }
                } else {
                    matchedIndex = idx; break
                }
            }

            guard let chosenIdx = matchedIndex else {
                if numericSectionCount == 1 {
                    return FormattedDisplay(text: formatGeneralNumber(value), colorHex: nil)
                }
                return FormattedDisplay(text: "#####", colorHex: nil)
            }

            selectedSection = sections[chosenIdx]
            if value < 0 {
                let sectionHasExplicitMinus = sectionContainsExplicitMinus(selectedSection)
                let isDedicatedNegativeBranch = selectedSection.condition?.isExclusivelyNegative
                    ?? (chosenIdx >= 1 && allPriorExcludedNegatives)
                effectiveMagnitude = abs(value)
                prependMinus = !(isDedicatedNegativeBranch || sectionHasExplicitMinus)
            } else {
                effectiveMagnitude = value
                prependMinus = false
            }
        } else {
            switch sections.count {
            case 1:
                selectedSection = sections[0]
                effectiveMagnitude = abs(value)
                prependMinus = (value < 0)
            case 2:
                selectedSection = value >= 0 ? sections[0] : sections[1]
                effectiveMagnitude = abs(value)
                prependMinus = false
            default:
                if value > 0 {
                    selectedSection = sections[0]; effectiveMagnitude = value
                } else if value < 0 {
                    selectedSection = sections[1]; effectiveMagnitude = abs(value)
                } else {
                    selectedSection = sections[2]; effectiveMagnitude = 0.0
                }
                prependMinus = false
            }
        }

        if case .dateTime(let tokens, let is12Hour, let fracDigits) = selectedSection.kind {
            let elapsed = tokens.contains { token in
                switch token {
                case .elapsedHours, .elapsedMinutes, .elapsedSeconds: return true
                default: return false
                }
            }
            if prependMinus && !elapsed { return FormattedDisplay(text: "#####", colorHex: selectedSection.colorHex) }
            let rendered = renderDateTimeSection(
                serial: effectiveMagnitude,
                tokens: tokens,
                is12Hour: is12Hour,
                fractionalSecondDigits: fracDigits,
                epoch1904: epoch1904,
                useGannen: selectedSection.useJapaneseGannen,
                transliteration: selectedSection.transliteration,
                fillWidth: fillWidth
            )
            return FormattedDisplay(text: (prependMinus ? "-" : "") + rendered, colorHex: selectedSection.colorHex)
        }

        return renderSelectedNumericSection(
            selectedSection,
            effectiveMagnitude: effectiveMagnitude,
            prependMinus: prependMinus,
            fillWidth: fillWidth
        )
    }

    private static func renderSelectedNumericSection(
        _ selectedSection: FormatSection,
        effectiveMagnitude: Double,
        prependMinus: Bool,
        fillWidth: Int?
    ) -> FormattedDisplay {
        switch selectedSection.kind {
        case .general:
            let rawGeneral = formatGeneralNumber(effectiveMagnitude)
            let generalStr = selectedSection.transliteration?.formatPositionalGeneral(
                effectiveMagnitude, fallback: rawGeneral
            ) ?? rawGeneral
            return renderGeneralSection(
                selectedSection,
                renderedValue: generalStr,
                prependMinus: prependMinus,
                fillWidth: fillWidth
            )

        case .decimal(let spec):
            return FormattedDisplay(
                text: renderDecimal(
                    absValue: effectiveMagnitude, spec: spec, prependMinus: prependMinus,
                    transliteration: selectedSection.transliteration, fillWidth: fillWidth
                ),
                colorHex: selectedSection.colorHex
            )

        case .scientific(let spec):
            return FormattedDisplay(
                text: renderScientific(
                    absValue: effectiveMagnitude, spec: spec, prependMinus: prependMinus,
                    transliteration: selectedSection.transliteration, fillWidth: fillWidth
                ),
                colorHex: selectedSection.colorHex
            )

        case .fraction(let spec):
            return FormattedDisplay(
                text: renderFraction(
                    absValue: effectiveMagnitude, spec: spec, prependMinus: prependMinus,
                    transliteration: selectedSection.transliteration, fillWidth: fillWidth
                ),
                colorHex: selectedSection.colorHex
            )

        case .literalOrTextOnly:
            if selectedSection.containsTextPlaceholder {
                let numText = (prependMinus ? "-" : "") + formatGeneralNumber(effectiveMagnitude)
                return renderTextSection(selectedSection, text: numText, fillWidth: fillWidth)
            }
            return renderLiteralOnlySection(selectedSection, prependMinus: prependMinus, fillWidth: fillWidth)

        case .dateTime:
            return FormattedDisplay(text: "#####", colorHex: selectedSection.colorHex)
        }
    }

    private static func sectionContainsExplicitMinus(_ section: FormatSection) -> Bool {
        switch section.kind {
        case .decimal(let s): return s.hasExplicitMinusInPrefix
        case .scientific(let s): return s.mantissa.hasExplicitMinusInPrefix
        case .fraction(let s): return s.hasExplicitMinusInPrefix
        default:
            return section.rawTokens.contains {
                switch $0 {
                case .literal(let s), .unquoted(let s): return s.contains("-")
                default: return false
                }
            }
        }
    }

    static func renderTextSection(_ section: FormatSection, text: String, fillWidth: Int?) -> FormattedDisplay {
        var out = FillCollector()
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            case .textPlaceholder, .general: out.append(text)
            case .elapsedHours(let n): out.append("[" + String(repeating: "h", count: n) + "]")
            case .elapsedMinutes(let n): out.append("[" + String(repeating: "m", count: n) + "]")
            case .elapsedSeconds(let n): out.append("[" + String(repeating: "s", count: n) + "]")
            }
        }
        let assembled = out.build(fillWidth: fillWidth)
        let finalStr = section.transliteration?.apply(to: assembled) ?? assembled
        return FormattedDisplay(text: finalStr, colorHex: section.colorHex)
    }

    static func renderLiteralOnlySection(_ section: FormatSection, prependMinus: Bool, fillWidth: Int?) -> FormattedDisplay {
        var out = FillCollector()
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            default: break
            }
        }
        var assembled = out.build(fillWidth: fillWidth)
        if prependMinus && !assembled.isEmpty { assembled = "-" + assembled }
        return FormattedDisplay(text: section.transliteration?.apply(to: assembled) ?? assembled, colorHex: section.colorHex)
    }

    static func renderGeneralSection(
        _ section: FormatSection,
        renderedValue: String,
        prependMinus: Bool,
        fillWidth: Int?
    ) -> FormattedDisplay {
        var out = FillCollector()
        var insertedMinus = false
        for tok in section.rawTokens {
            switch tok {
            case .literal(let s), .unquoted(let s): out.append(s)
            case .padding: out.append(" ")
            case .repeatFill(let ch): out.setFill(ch)
            case .general, .textPlaceholder:
                out.append((prependMinus && !insertedMinus ? "-" : "") + renderedValue)
                insertedMinus = true
            default: break
            }
        }
        let assembled = out.build(fillWidth: fillWidth)
        return FormattedDisplay(text: section.transliteration?.apply(to: assembled) ?? assembled, colorHex: section.colorHex)
    }

    package typealias RoundingMode = DecimalRoundingMode
}

// MARK: - Decimals with 15 Digits and the General Format

package enum DecimalRoundingMode: Sendable {
    case halfAwayFromZero
    case awayFromZero
    case towardZero
}

struct DecimalDigits: Sendable, Equatable {
    var digits: [Int]
    var exponent: Int

    var isZero: Bool { digits.count == 1 && digits[0] == 0 }

    init(_ absValue: Double) {
        if absValue == 0.0 || absValue.isNaN || absValue.isInfinite {
            self.digits = [0]; self.exponent = 0; return
        }
        let mag = abs(absValue)
        // If Swift's shortest round-trip decimal has <= 15 significant digits, |mag - d| <= 0.5 ulp(mag)
        // < 0.12 * 10^(e-14) < 0.5 * 10^(e-14), so it is guaranteed identical to %.14e rounding.
        if mag.isNormal, let fast = Self.parseShortDecimal(String(mag)) {
            self.digits = fast.digits
            self.exponent = fast.exponent
            return
        }
        let formatted = String(format: "%.14e", mag)
        var parsedDigits: [Int] = []
        parsedDigits.reserveCapacity(15)
        var exp = 0
        var copy = formatted
        copy.withUTF8 { buf in
            var i = 0
            let count = buf.count
            while i < count && buf[i] != 0x65 && buf[i] != 0x45 {
                let b = buf[i]
                if b >= 0x30 && b <= 0x39 { parsedDigits.append(Int(b - 0x30)) }
                i += 1
            }
            if i < count {
                i += 1
                var neg = false
                if i < count && (buf[i] == 0x2D || buf[i] == 0x2B) {
                    neg = buf[i] == 0x2D
                    i += 1
                }
                while i < count && buf[i] >= 0x30 && buf[i] <= 0x39 {
                    exp = exp * 10 + Int(buf[i] - 0x30)
                    i += 1
                }
                if neg { exp = -exp }
            }
        }
        while parsedDigits.count > 1 && parsedDigits.last == 0 {
            parsedDigits.removeLast()
        }
        if parsedDigits.isEmpty || (parsedDigits.count == 1 && parsedDigits[0] == 0) {
            self.digits = [0]; self.exponent = 0
        } else {
            self.digits = parsedDigits; self.exponent = exp
        }
    }

    private static func parseShortDecimal(_ text: String) -> (digits: [Int], exponent: Int)? {
        var copy = text
        return copy.withUTF8 { buf -> (digits: [Int], exponent: Int)? in
            let count = buf.count
            var digits: [Int] = []
            digits.reserveCapacity(15)
            var seenDot = false
            var seenNonZero = false
            var intSigCount = 0
            var leadingFracZeros = 0
            var i = 0
            while i < count {
                let b = buf[i]
                if b >= 0x30 && b <= 0x39 {
                    let d = Int(b - 0x30)
                    if !seenNonZero {
                        if d != 0 {
                            seenNonZero = true
                            digits.append(d)
                            if !seenDot { intSigCount += 1 }
                        } else if seenDot {
                            leadingFracZeros += 1
                        }
                    } else {
                        if digits.count >= 15 { return nil }
                        digits.append(d)
                        if !seenDot { intSigCount += 1 }
                    }
                } else if b == 0x2E {
                    seenDot = true
                } else if b == 0x65 || b == 0x45 {
                    i += 1
                    break
                } else {
                    return nil
                }
                i += 1
            }
            var rawExp = 0
            if i < count {
                var neg = false
                if buf[i] == 0x2D || buf[i] == 0x2B {
                    neg = buf[i] == 0x2D
                    i += 1
                }
                while i < count && buf[i] >= 0x30 && buf[i] <= 0x39 {
                    rawExp = rawExp * 10 + Int(buf[i] - 0x30)
                    i += 1
                }
                if neg { rawExp = -rawExp }
            }
            while digits.count > 1 && digits.last == 0 { digits.removeLast() }
            guard !digits.isEmpty else { return ([0], 0) }
            let exp = (intSigCount > 0 ? (intSigCount - 1) : (-leadingFracZeros - 1)) + rawExp
            return (digits, exp)
        }
    }

    init(digits: [Int], exponent: Int) {
        self.digits = digits
        self.exponent = exponent
        normalize()
    }

    mutating func shiftExponent(by delta: Int) {
        guard !isZero else { return }
        exponent += delta
    }

    private mutating func normalize() {
        while digits.count > 1 && digits.first == 0 {
            digits.removeFirst(); exponent -= 1
        }
        while digits.count > 1 && digits.last == 0 {
            digits.removeLast()
        }
        if digits.isEmpty || (digits.count == 1 && digits[0] == 0) {
            digits = [0]; exponent = 0
        }
    }

    func roundedToSignificantDigits(
        _ significantDigits: Int,
        mode: DecimalRoundingMode = .halfAwayFromZero
    ) -> DecimalDigits {
        guard !isZero, significantDigits >= 1 else { return self }
        if digits.count <= significantDigits { return self }
        var kept = Array(digits.prefix(significantDigits))
        let shouldIncrement: Bool
        switch mode {
        case .halfAwayFromZero:
            shouldIncrement = digits[significantDigits] >= 5
        case .awayFromZero:
            shouldIncrement = digits[significantDigits...].contains { $0 > 0 }
        case .towardZero:
            shouldIncrement = false
        }
        var exp = exponent
        if shouldIncrement {
            var carry = 1
            for i in stride(from: kept.count - 1, through: 0, by: -1) {
                let sum = kept[i] + carry
                kept[i] = sum % 10
                carry = sum / 10
                if carry == 0 { break }
            }
            if carry > 0 {
                kept.insert(carry, at: 0)
                kept.removeLast()
                exp += 1
            }
        }
        return DecimalDigits(digits: kept, exponent: exp)
    }

    func roundedFixed(
        decimalPlaces: Int,
        mode: DecimalRoundingMode = .halfAwayFromZero
    ) -> (integerDigits: String, fractionalDigits: [Int]) {
        let places = max(0, decimalPlaces)
        if isZero { return ("", Array(repeating: 0, count: places)) }

        let keptCount = exponent + places + 1
        if keptCount <= 0 {
            var frac = Array(repeating: 0, count: places)
            let shouldBump: Bool
            switch mode {
            case .halfAwayFromZero:
                shouldBump = (keptCount == 0 && digits[0] >= 5)
            case .awayFromZero:
                shouldBump = true
            case .towardZero:
                shouldBump = false
            }
            if shouldBump {
                if places == 0 { return ("1", []) }
                frac[places - 1] = 1
            }
            return ("", frac)
        }

        let rounded = keptCount < digits.count ? roundedToSignificantDigits(keptCount, mode: mode) : self
        if rounded.isZero { return ("", Array(repeating: 0, count: places)) }

        func digit(atPower power: Int) -> Int {
            let idx = rounded.exponent - power
            return (idx >= 0 && idx < rounded.digits.count) ? rounded.digits[idx] : 0
        }

        var intStr = String()
        if rounded.exponent >= 0 {
            intStr.reserveCapacity(rounded.exponent + 1)
            for p in stride(from: rounded.exponent, through: 0, by: -1) {
                intStr.append(Character(UnicodeScalar(UInt8(48 + digit(atPower: p)))))
            }
        }
        var frac: [Int] = []
        frac.reserveCapacity(places)
        if places > 0 {
            for p in 1...places { frac.append(digit(atPower: -p)) }
        }
        return (intStr, frac)
    }

    func toDouble() -> Double {
        if isZero { return 0.0 }
        var s = String(digits[0])
        if digits.count > 1 {
            s.append(".")
            for d in digits.dropFirst() {
                s.append(Character(UnicodeScalar(UInt8(48 + d))))
            }
        }
        s.append("e\(exponent)")
        return Double(s) ?? 0.0
    }
}

extension SpreadsheetFormat {
    /// Exact 15-significant-digit base-10 rounding for `ROUND`, `ROUNDUP`, `ROUNDDOWN`, and `TRUNC`.
    package static func roundDecimal(_ value: Double, digits: Int, mode: DecimalRoundingMode) -> Double {
        guard value.isFinite, value != 0.0 else { return value == 0.0 ? 0.0 : value }
        if digits > 15 { return value }
        let sign = value < 0 ? -1.0 : 1.0
        let dec = DecimalDigits(abs(value))
        let keptCount = dec.exponent + digits + 1
        if keptCount <= 0 {
            switch mode {
            case .halfAwayFromZero:
                if keptCount == 0 && dec.digits[0] >= 5 {
                    return sign * DecimalDigits(digits: [1], exponent: -digits).toDouble()
                }
                return 0.0
            case .awayFromZero:
                return sign * DecimalDigits(digits: [1], exponent: -digits).toDouble()
            case .towardZero:
                return 0.0
            }
        }
        if keptCount >= dec.digits.count {
            let quantized = dec.toDouble()
            return quantized == 0.0 ? 0.0 : sign * quantized
        }
        let rounded = dec.roundedToSignificantDigits(keptCount, mode: mode).toDouble()
        return rounded == 0.0 ? 0.0 : sign * rounded
    }

    /// Quantizes a finite `Double` to Excel's 15-significant-digit identity.
    package static func canonical15DigitBits(_ value: Double) -> UInt64 {
        guard value.isFinite, value != 0.0 else { return 0 }
        let mag = abs(value)
        // Exact integers < 1e15 and exact dyadic 16ths (k/16 = k*625/10^4) with |value| < 1e11
        // already have <= 15 significant decimal digits, so 15-digit quantization is the identity.
        if mag < 1e15 && value.rounded(.towardZero) == value {
            return value.bitPattern
        }
        if mag < 1e11 {
            let scaled = value * 16.0
            if scaled.rounded(.towardZero) == scaled {
                return value.bitPattern
            }
        }
        let sign = value < 0 ? -1.0 : 1.0
        let q = sign * DecimalDigits(mag).toDouble()
        return (q == 0.0 ? 0.0 : q).bitPattern
    }

    /// Exact 15-significant-digit string serializer for `<v>`, CSV, chart caches, and formula `coerceToString`.
    package static func canonicalNumberString(_ value: Double) -> String {
        guard value.isFinite else { return "#NUM!" }
        if value == 0.0 { return "0" }
        let sign = value < 0 ? "-" : ""
        let dec = DecimalDigits(abs(value))
        if dec.isZero { return "0" }
        if dec.exponent >= 0 && dec.exponent < 15 {
            let maxFrac = max(0, 14 - dec.exponent)
            let (intStr, frac) = dec.roundedFixed(decimalPlaces: maxFrac)
            let trimmed = trimTrailingZeroDigits(frac)
            let base = intStr.isEmpty ? "0" : intStr
            return trimmed.isEmpty ? (sign + base) : (sign + base + "." + trimmed)
        }
        if dec.exponent >= -4 && dec.exponent < 0 {
            let maxFrac = min(18, 14 - dec.exponent)
            let (_, frac) = dec.roundedFixed(decimalPlaces: maxFrac)
            let trimmed = trimTrailingZeroDigits(frac)
            return trimmed.isEmpty ? "0" : (sign + "0." + trimmed)
        }
        let lead = String(dec.digits[0])
        let rest = trimTrailingZeroDigits(Array(dec.digits.dropFirst()))
        let expSign = dec.exponent >= 0 ? "+" : "-"
        let expDigits = zeroPad(abs(dec.exponent), minDigits: 2)
        return rest.isEmpty
            ? "\(sign)\(lead)E\(expSign)\(expDigits)"
            : "\(sign)\(lead).\(rest)E\(expSign)\(expDigits)"
    }

    static func formatGeneralNumber(_ value: Double) -> String {
        guard !value.isNaN && !value.isInfinite else { return "#NUM!" }
        if value == 0.0 { return "0" }
        // A short fixed-point spelling already fits General's ten digits and nine decimal places.
        if abs(value) >= 0.0001, abs(value) < 1e10 {
            let text = losslessXMLNumberString(value)
            let width = text.utf8.count - (value < 0 ? 1 : 0)
            if width <= 11, !text.utf8.contains(69) { return text }
        }
        let sign = value < 0 ? "-" : ""
        let dec = DecimalDigits(abs(value))
        if dec.isZero { return "0" }
        let exp = dec.exponent

        if exp >= 0 && exp <= 10 {
            if exp == 10 {
                let rounded = dec.roundedToSignificantDigits(11)
                if rounded.exponent >= 11 { return sign + formatGeneralScientific(rounded) }
                let (intStr, _) = rounded.roundedFixed(decimalPlaces: 0)
                return sign + (intStr.isEmpty ? "0" : intStr)
            } else {
                let rounded = dec.roundedToSignificantDigits(10)
                if rounded.exponent == 10 {
                    let (intStr, _) = rounded.roundedFixed(decimalPlaces: 0)
                    return sign + intStr
                }
                let maxFrac = max(0, 9 - rounded.exponent)
                let (intStr, frac) = rounded.roundedFixed(decimalPlaces: maxFrac)
                let trimmedFrac = trimTrailingZeroDigits(frac)
                let baseInt = intStr.isEmpty ? "0" : intStr
                return trimmedFrac.isEmpty ? (sign + baseInt) : (sign + baseInt + "." + trimmedFrac)
            }
        }

        if exp >= -4 && exp <= -1 {
            let sigDigits = max(1, 10 + exp)
            let rounded = dec.roundedToSignificantDigits(sigDigits)
            if rounded.exponent >= 0 {
                let (intStr, _) = rounded.roundedFixed(decimalPlaces: 0)
                return sign + (intStr.isEmpty ? "1" : intStr)
            }
            let (_, frac) = rounded.roundedFixed(decimalPlaces: 9)
            let trimmedFrac = trimTrailingZeroDigits(frac)
            return trimmedFrac.isEmpty ? "0" : (sign + "0." + trimmedFrac)
        }

        if exp >= -9 && exp <= -5 {
            let maxSigThatFits11Chars = 10 + exp
            if dec.digits.count <= maxSigThatFits11Chars {
                let (_, frac) = dec.roundedFixed(decimalPlaces: 9)
                let trimmedFrac = trimTrailingZeroDigits(frac)
                if !trimmedFrac.isEmpty && (2 + trimmedFrac.count) <= 11 {
                    return sign + "0." + trimmedFrac
                }
            }
        }
        return sign + formatGeneralScientific(dec)
    }

    private static func formatGeneralScientific(_ dec: DecimalDigits) -> String {
        let prelimExpDigits = String(abs(dec.exponent)).count
        let expWidth = max(2, prelimExpDigits) + 2
        let sigBudget = max(1, 11 - expWidth - 1)
        let rounded = dec.roundedToSignificantDigits(sigBudget)
        let lead = String(rounded.digits[0])
        let trimmedFrac = trimTrailingZeroDigits(Array(rounded.digits.dropFirst()))
        let expSign = rounded.exponent >= 0 ? "+" : "-"
        let absExpStr = zeroPad(abs(rounded.exponent), minDigits: 2)
        return trimmedFrac.isEmpty
            ? "\(lead)E\(expSign)\(absExpStr)"
            : "\(lead).\(trimmedFrac)E\(expSign)\(absExpStr)"
    }

    private static func trimTrailingZeroDigits(_ digits: [Int]) -> String {
        var lastNonZero = digits.count - 1
        while lastNonZero >= 0 && digits[lastNonZero] == 0 { lastNonZero -= 1 }
        guard lastNonZero >= 0 else { return "" }
        var out = String()
        out.reserveCapacity(lastNonZero + 1)
        for idx in 0...lastNonZero {
            out.append(Character(UnicodeScalar(UInt8(48 + digits[idx]))))
        }
        return out
    }

    static func zeroPad(_ value: Int, minDigits: Int) -> String {
        let raw = String(abs(value))
        return raw.count >= minDigits ? raw : String(repeating: "0", count: minDigits - raw.count) + raw
    }

    static func zeroPad64(_ value: Int64, minDigits: Int) -> String {
        let raw = String(abs(value))
        return raw.count >= minDigits ? raw : String(repeating: "0", count: minDigits - raw.count) + raw
    }
}

// MARK: - Decimal, Scientific and Fraction Renderers

extension SpreadsheetFormat {
    struct FillCollector: Sendable {
        var before = String()
        var after = String()
        var fillChar: Character?

        mutating func append(_ text: String) {
            if fillChar == nil { before.append(text) } else { after.append(text) }
        }

        mutating func setFill(_ ch: Character) {
            if fillChar == nil { fillChar = ch }
        }

        mutating func appendAffixes(_ pieces: [AffixPiece], textReplacement: String = "") {
            for piece in pieces {
                switch piece {
                case .literal(let s): append(s)
                case .padding: append(" ")
                case .repeatFill(let ch): setFill(ch)
                case .percent: append("%")
                case .textPlaceholder: append(textReplacement)
                }
            }
        }

        func build(fillWidth: Int?) -> String {
            guard let fillChar, let width = fillWidth else { return before + after }
            let repeatCount = max(0, width - before.count - after.count)
            return repeatCount == 0
                ? (before + after)
                : (before + String(repeating: fillChar, count: repeatCount) + after)
        }
    }

    private static func renderDecimal(
        absValue: Double,
        spec: DecimalSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var dec = DecimalDigits(absValue)
        if spec.percentCount > 0 { dec.shiftExponent(by: 2 * spec.percentCount) }
        if spec.thousandScaleCount > 0 { dec.shiftExponent(by: -3 * spec.thousandScaleCount) }
        let (intDigitsStr, fracDigits) = dec.roundedFixed(decimalPlaces: spec.fractionalPlaceholders.count)

        var out = FillCollector()
        if prependMinus { out.append("-") }
        out.appendAffixes(spec.prefix)
        // Excel renders grouped `[DBNum1]#,##0` / `[DBNum2]#,##0` integers with positional units (百二十三).
        if spec.useGrouping, let positional = transliteration?.positionalGroupedInteger(intDigitsStr) {
            out.append(positional)
        } else {
            renderIntegerPlaceholders(
                digitsString: intDigitsStr, placeholders: spec.integerPlaceholders,
                interleavedAfter: spec.integerInterleavedAfter, useGrouping: spec.useGrouping, into: &out
            )
        }
        if spec.hasDecimalPoint {
            out.append(".")
            out.appendAffixes(spec.affixImmediatelyAfterDot)
            renderFractionalPlaceholders(
                fracDigits: fracDigits, placeholders: spec.fractionalPlaceholders,
                interleavedAfter: spec.fractionalInterleavedAfter, into: &out
            )
        }
        out.appendAffixes(spec.suffix)
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func renderIntegerPlaceholders(
        digitsString: String,
        placeholders: [PlaceholderKind],
        interleavedAfter: [[AffixPiece]]?,
        useGrouping: Bool,
        into out: inout FillCollector
    ) {
        guard !placeholders.isEmpty else {
            if !digitsString.isEmpty { out.append(useGrouping ? groupDigits3(digitsString) : digitsString) }
            return
        }
        let digitChars = Array(digitsString)
        let pCount = placeholders.count
        let firstForcedZeroIdx = placeholders.firstIndex(of: .zero)
        let forcedZeroDigitsCount = firstForcedZeroIdx.map { pCount - $0 } ?? 0
        let totalActiveDigits = max(digitChars.count, forcedZeroDigitsCount)

        func formatDigit(_ ch: Character, rem: Int) -> String {
            (useGrouping && rem > 0 && rem % 3 == 0) ? (String(ch) + ",") : String(ch)
        }

        if digitChars.count > pCount {
            let overflowCount = digitChars.count - pCount
            for idx in 0..<pCount {
                if idx == 0 {
                    for dIdx in 0...overflowCount {
                        out.append(formatDigit(digitChars[dIdx], rem: digitChars.count - 1 - dIdx))
                    }
                } else {
                    let dIdx = overflowCount + idx
                    out.append(formatDigit(digitChars[dIdx], rem: digitChars.count - 1 - dIdx))
                }
                if let interleaved = interleavedAfter, idx < interleaved.count {
                    out.appendAffixes(interleaved[idx])
                }
            }
        } else {
            let padSlots = pCount - digitChars.count
            for idx in 0..<pCount {
                if idx < padSlots {
                    let dist = pCount - 1 - idx
                    let active = dist < totalActiveDigits
                    switch placeholders[idx] {
                    case .zero: out.append(formatDigit("0", rem: dist))
                    case .question:
                        let space = useGrouping && dist > 0 && dist % 3 == 0 ? "  " : " "
                        out.append(active ? formatDigit("0", rem: dist) : space)
                    case .hash: if active { out.append(formatDigit("0", rem: dist)) }
                    }
                } else {
                    let dIdx = idx - padSlots
                    out.append(formatDigit(digitChars[dIdx], rem: digitChars.count - 1 - dIdx))
                }
                if let interleaved = interleavedAfter, idx < interleaved.count {
                    out.appendAffixes(interleaved[idx])
                }
            }
        }
    }

    private static func renderFractionalPlaceholders(
        fracDigits: [Int],
        placeholders: [PlaceholderKind],
        interleavedAfter: [[AffixPiece]]?,
        into out: inout FillCollector
    ) {
        var lastNonZero = -1
        for i in fracDigits.indices where fracDigits[i] != 0 { lastNonZero = i }
        for idx in placeholders.indices {
            let d = idx < fracDigits.count ? fracDigits[idx] : 0
            if idx <= lastNonZero {
                out.append(String(d))
            } else {
                switch placeholders[idx] {
                case .zero: out.append("0")
                case .question: out.append(" ")
                case .hash: break
                }
            }
            if let interleaved = interleavedAfter, idx < interleaved.count {
                out.appendAffixes(interleaved[idx])
            }
        }
    }

    private static func groupDigits3(_ digits: String) -> String {
        let chars = Array(digits)
        guard chars.count > 3 else { return digits }
        var out = String()
        out.reserveCapacity(chars.count + chars.count / 3)
        for (i, ch) in chars.enumerated() {
            out.append(ch)
            let rem = chars.count - 1 - i
            if rem > 0 && rem % 3 == 0 { out.append(",") }
        }
        return out
    }

    private static func renderScientific(
        absValue: Double,
        spec: ScientificSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        let layout = spec.mantissa
        let intCount = layout.integerPlaceholders.count
        let fracCount = layout.fractionalPlaceholders.count
        var mantissa = DecimalDigits(absValue)
        var exponent = 0
        if !mantissa.isZero {
            // Engineering notation uses the entire integer placeholder group, including mandatory zeros.
            exponent = intCount == 0 ? mantissa.exponent + 1 : floorDiv(mantissa.exponent, intCount) * intCount
            mantissa.shiftExponent(by: -exponent)
            if mantissa.roundedFixed(decimalPlaces: fracCount).0.count > intCount {
                let step = max(1, intCount)
                mantissa.shiftExponent(by: -step)
                exponent += step
            }
        }
        let (digits, fraction) = mantissa.roundedFixed(decimalPlaces: fracCount)
        var out = FillCollector()
        if prependMinus { out.append("-") }
        out.appendAffixes(layout.prefix)
        renderIntegerPlaceholders(
            digitsString: mantissa.isZero ? String(repeating: "0", count: intCount) : digits,
            placeholders: layout.integerPlaceholders,
            interleavedAfter: layout.integerInterleavedAfter, useGrouping: layout.useGrouping, into: &out
        )
        if layout.hasDecimalPoint {
            out.append(".")
            out.appendAffixes(layout.affixImmediatelyAfterDot)
            renderFractionalPlaceholders(
                fracDigits: fraction, placeholders: layout.fractionalPlaceholders,
                interleavedAfter: layout.fractionalInterleavedAfter, into: &out
            )
        }
        out.appendAffixes(layout.suffix)
        out.append(String(spec.exponentChar))
        out.appendAffixes(spec.exponent.prefix)
        if exponent < 0 { out.append("-") } else if spec.alwaysShowExponentSign { out.append("+") }
        renderIntegerPlaceholders(
            digitsString: String(abs(exponent)), placeholders: spec.exponent.integerPlaceholders,
            interleavedAfter: spec.exponent.integerInterleavedAfter, useGrouping: false, into: &out
        )
        out.appendAffixes(spec.exponent.suffix)
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        let r = a % b
        return (r != 0 && ((r < 0) != (b < 0))) ? (q - 1) : q
    }

    private static func renderFraction(
        absValue: Double,
        spec: FractionSpec,
        prependMinus: Bool,
        transliteration: NumeralTransliteration?,
        fillWidth: Int?
    ) -> String {
        var scaled = absValue
        for _ in 0..<spec.percentCount { scaled *= 100.0 }

        // Larger numbers have no fraction, and the parts below would not fit into an integer.
        guard scaled < 1e15 else { return (prependMinus ? "-" : "") + SpreadsheetFormat.canonicalNumberString(scaled) }

        let hasIntegerPart = !spec.integerPlaceholders.isEmpty
        var wholePart: Int64 = 0
        var numerator: Int64 = 0
        var denominator: Int64 = 1

        if let fixedDen = spec.fixedDenominator {
            let d = Int64(fixedDen)
            denominator = d
            if hasIntegerPart {
                let w = scaled.rounded(.down)
                wholePart = Int64(w)
                let fraction: Double = max(0.0, scaled - w)
                let roundedNumerator: Double = (fraction * Double(d) + 0.5 + 1e-11).rounded(.down)
                numerator = Int64(roundedNumerator)
                if numerator >= d { wholePart += 1; numerator -= d }
            } else {
                let roundedNumerator: Double = (scaled * Double(d) + 0.5 + 1e-11).rounded(.down)
                numerator = Int64(roundedNumerator)
            }
        } else {
            let denomDigits = max(1, min(spec.denominatorPlaceholders.count, 7))
            var maxDen = 1
            for _ in 0..<denomDigits { maxDen *= 10 }
            maxDen -= 1
            let w = scaled.rounded(.down)
            let baseWhole = Int64(w)
            let (p, q) = bestRationalApproximation(of: max(0.0, scaled - w), maxDenominator: maxDen)
            if hasIntegerPart {
                if p >= q {
                    wholePart = baseWhole + 1; numerator = 0; denominator = 1
                } else {
                    wholePart = baseWhole; numerator = Int64(p); denominator = Int64(q)
                }
            } else {
                denominator = Int64(q); numerator = baseWhole * Int64(q) + Int64(p)
            }
        }

        var out = FillCollector()
        if prependMinus { out.append("-") }
        out.appendAffixes(spec.prefix)

        if hasIntegerPart {
            let hideFraction = numerator == 0 && !spec.numeratorPlaceholders.contains(.zero)
            let reserveSpace = spec.integerPlaceholders.contains(.question) || spec.numeratorPlaceholders.contains(.question)
                || spec.denominatorPlaceholders.contains(.question)
            let showInteger = wholePart != 0 || spec.integerPlaceholders.contains(.zero)
                || (numerator == 0 && (hideFraction || spec.integerPlaceholders.contains(.question)))
            renderIntegerPlaceholders(
                digitsString: showInteger ? String(wholePart) : "",
                placeholders: spec.integerPlaceholders, interleavedAfter: spec.integerInterleavedAfter,
                useGrouping: spec.useGrouping, into: &out
            )
            if hideFraction {
                if reserveSpace {
                    let denominatorWidth = spec.fixedDenominator.map { String($0).count } ?? spec.denominatorPlaceholders.count
                    let affixes = spec.separatorBetweenIntAndNum + spec.preSlashAffix + spec.postSlashAffix
                    let width = spec.numeratorPlaceholders.count + denominatorWidth + 1 + affixes.displayWidth
                    out.append(String(repeating: " ", count: width))
                }
            } else {
                if showInteger {
                    out.appendAffixes(spec.separatorBetweenIntAndNum)
                } else if spec.integerPlaceholders.contains(.question) || spec.numeratorPlaceholders.contains(.question) {
                    out.append(String(repeating: " ", count: spec.separatorBetweenIntAndNum.displayWidth))
                }
                renderNumeratorAndDenominator(numerator: numerator, denominator: denominator, spec: spec, into: &out)
            }
        } else {
            renderNumeratorAndDenominator(numerator: numerator, denominator: denominator, spec: spec, into: &out)
        }

        out.appendAffixes(spec.suffix)
        let built = out.build(fillWidth: fillWidth)
        return transliteration?.apply(to: built) ?? built
    }

    private static func renderNumeratorAndDenominator(
        numerator: Int64,
        denominator: Int64,
        spec: FractionSpec,
        into out: inout FillCollector
    ) {
        if numerator == 0 && !spec.numeratorPlaceholders.contains(.zero) {
            let leadSpaces = max(0, spec.numeratorPlaceholders.filter { $0 == .question }.count - 1)
            if leadSpaces > 0 { out.append(String(repeating: " ", count: leadSpaces)) }
            out.append("0")
        } else {
            renderIntegerPlaceholders(
                digitsString: numerator == 0 ? "" : String(numerator),
                placeholders: spec.numeratorPlaceholders,
                interleavedAfter: nil, useGrouping: false, into: &out
            )
        }
        out.appendAffixes(spec.preSlashAffix)
        out.append("/")
        out.appendAffixes(spec.postSlashAffix)

        if let fixed = spec.fixedDenominator {
            out.append(String(fixed))
        } else {
            let denStr = String(denominator)
            let pList = spec.denominatorPlaceholders
            if denStr.count >= pList.count {
                out.append(denStr)
            } else {
                var leadingZeros = 0, trailingSpaces = 0
                for idx in 0..<(pList.count - denStr.count) {
                    switch pList[idx] {
                    case .zero: leadingZeros += 1
                    case .question: trailingSpaces += 1
                    case .hash: break
                    }
                }
                if leadingZeros > 0 { out.append(String(repeating: "0", count: leadingZeros)) }
                out.append(denStr)
                if trailingSpaces > 0 { out.append(String(repeating: " ", count: trailingSpaces)) }
            }
        }
    }

    static func bestRationalApproximation(
        of x: Double,
        maxDenominator: Int
    ) -> (numerator: Int, denominator: Int) {
        let maxDen = max(1, maxDenominator)
        if x <= 0.0 { return (0, 1) }
        if x >= 1.0 { return (1, 1) }
        var p0 = 0, q0 = 1, p1 = 1, q1 = 0
        var r = x
        for _ in 0..<64 {
            let aDouble = r.rounded(.down)
            if aDouble > Double(Int.max / 2) { break }
            let a = Int(aDouble)
            if q1 > 0 && a > (maxDen - q0) / q1 {
                let k = (maxDen - q0) / q1
                if k > 0 {
                    let pk = k * p1 + p0, qk = k * q1 + q0
                    if abs(x - Double(pk) / Double(qk)) < abs(x - Double(p1) / Double(q1)) - 1e-15 {
                        return (pk, qk)
                    }
                }
                return (p1, max(1, q1))
            }
            let p2 = a * p1 + p0, q2 = a * q1 + q0
            if q2 > maxDen { break }
            p0 = p1; q0 = q1; p1 = p2; q1 = q2
            let rem = r - Double(a)
            if rem < 1e-12 { break }
            r = 1.0 / rem
        }
        return (p1, max(1, q1))
    }
}

private extension Array where Element == AffixPiece {
    var displayWidth: Int {
        reduce(0) { width, piece in
            if case .literal(let text) = piece { return width + text.count }
            return width + 1
        }
    }
}
