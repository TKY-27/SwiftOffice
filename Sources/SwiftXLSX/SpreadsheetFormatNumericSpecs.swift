import Foundation

// MARK: - Numeric Spec Builders (Decimal, Scientific & Fraction)

extension ParsedFormat {
    private enum FlatNumItem: Sendable, Equatable {
        case placeholder(PlaceholderKind)
        case digitLiteral(Character)
        case dot
        case comma
        case percent
        case slash
        case exponent(char: Character, alwaysPlus: Bool)
        case affix(AffixPiece)
    }

    private static func flattenNumericItems(
        _ rawTokens: [RawToken],
        allowFixedDigitsAfterSlash: Bool
    ) -> [FlatNumItem] {
        var items: [FlatNumItem] = []
        var seenSlash = false
        var seenPlaceholderBeforeExp = false

        for raw in rawTokens {
            switch raw {
            case .literal(let s): items.append(.affix(.literal(s)))
            case .padding(let c): items.append(.affix(.padding(c)))
            case .repeatFill(let c): items.append(.affix(.repeatFill(c)))
            case .textPlaceholder: items.append(.affix(.textPlaceholder))
            case .general: items.append(.affix(.literal("General")))
            case .elapsedHours, .elapsedMinutes, .elapsedSeconds: break
            case .unquoted(let str):
                let chars = Array(str)
                var i = 0
                while i < chars.count {
                    let ch = chars[i]
                    switch ch {
                    case "0":
                        if allowFixedDigitsAfterSlash && seenSlash {
                            items.append(.digitLiteral("0"))
                        } else {
                            items.append(.placeholder(.zero)); seenPlaceholderBeforeExp = true
                        }
                        i += 1
                    case "#":
                        items.append(.placeholder(.hash)); seenPlaceholderBeforeExp = true; i += 1
                    case "?":
                        items.append(.placeholder(.question)); seenPlaceholderBeforeExp = true; i += 1
                    case "1"..."9":
                        if allowFixedDigitsAfterSlash && seenSlash {
                            items.append(.digitLiteral(ch))
                        } else {
                            items.append(.affix(.literal(String(ch))))
                        }
                        i += 1
                    case ".": items.append(.dot); i += 1
                    case ",": items.append(.comma); i += 1
                    case "%": items.append(.percent); i += 1
                    case "/": items.append(.slash); seenSlash = true; i += 1
                    case "E", "e":
                        if seenPlaceholderBeforeExp && i + 1 < chars.count &&
                           (chars[i + 1] == "+" || chars[i + 1] == "-") {
                            let hasExpPlaceholder = chars[(i + 2)...].contains {
                                $0 == "0" || $0 == "#" || $0 == "?"
                            }
                            if hasExpPlaceholder {
                                items.append(.exponent(char: ch, alwaysPlus: chars[i + 1] == "+"))
                                i += 2
                                continue
                            }
                        }
                        items.append(.affix(.literal(String(ch)))); i += 1
                    default:
                        items.append(.affix(.literal(String(ch)))); i += 1
                    }
                }
            }
        }
        return items
    }

    private static func appendItemAsAffix(
        _ item: FlatNumItem,
        into target: inout [AffixPiece],
        percentCount: inout Int
    ) {
        switch item {
        case .affix(let piece): target.append(piece)
        case .percent: percentCount += 1; target.append(.percent)
        case .comma: target.append(.literal(","))
        case .slash: target.append(.literal("/"))
        case .dot: target.append(.literal("."))
        case .digitLiteral(let ch): target.append(.literal(String(ch)))
        case .placeholder, .exponent: break
        }
    }

    private static func hasExplicitLeadingMinus(_ prefix: [AffixPiece]) -> Bool {
        for piece in prefix {
            if case .literal(let s) = piece, s.contains("-") { return true }
        }
        return false
    }

    // MARK: Scientific Spec Builder

    static func tryBuildScientificSpec(_ rawTokens: [RawToken]) -> ScientificSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: false)
        guard let expIdx = items.firstIndex(where: {
            if case .exponent = $0 { return true } else { return false }
        }),
        case .exponent(let expChar, let alwaysPlus) = items[expIdx] else {
            return nil
        }

        let beforeExp = Array(items[..<expIdx])
        let afterExp = Array(items[(expIdx + 1)...])

        var prefix: [AffixPiece] = []
        var intPlaceholders: [PlaceholderKind] = []
        var fracPlaceholders: [PlaceholderKind] = []
        var seenDot = false
        var seenMantissaPlaceholder = false
        var useGrouping = false
        var percentCount = 0

        for idx in beforeExp.indices {
            let item = beforeExp[idx]
            switch item {
            case .placeholder(let p):
                seenMantissaPlaceholder = true
                if seenDot { fracPlaceholders.append(p) } else { intPlaceholders.append(p) }
            case .dot:
                seenDot = true
            case .comma where seenMantissaPlaceholder && !seenDot:
                let hasLaterInt = beforeExp[(idx + 1)...].contains {
                    if case .dot = $0 { return false }
                    if case .placeholder = $0 { return true }
                    return false
                }
                if hasLaterInt { useGrouping = true }
            default:
                if !seenMantissaPlaceholder && !seenDot {
                    appendItemAsAffix(item, into: &prefix, percentCount: &percentCount)
                }
            }
        }

        var expPlaceholders: [PlaceholderKind] = []
        var suffix: [AffixPiece] = []
        var finishedExp = false
        for item in afterExp {
            if case .placeholder(let p) = item, !finishedExp {
                expPlaceholders.append(p)
            } else if case .placeholder = item {
                break
            } else {
                if !expPlaceholders.isEmpty { finishedExp = true }
                appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
            }
        }

        guard (!intPlaceholders.isEmpty || !fracPlaceholders.isEmpty) && !expPlaceholders.isEmpty else {
            return nil
        }
        return ScientificSpec(
            prefix: prefix,
            integerPlaceholders: intPlaceholders,
            hasDecimalPoint: seenDot,
            fractionalPlaceholders: fracPlaceholders,
            exponentChar: expChar,
            alwaysShowExponentSign: alwaysPlus,
            exponentPlaceholders: expPlaceholders,
            suffix: suffix,
            useGrouping: useGrouping,
            percentCount: percentCount,
            hasExplicitMinusInPrefix: hasExplicitLeadingMinus(prefix)
        )
    }

    // MARK: Fraction Spec Builder

    private struct FractionDenomParts {
        let postSlashAffix: [AffixPiece]
        let denomPlaceholders: [PlaceholderKind]
        let fixedDenominator: Int?
        let suffix: [AffixPiece]
    }

    private struct FractionPreSlashParts {
        let prefix: [AffixPiece]
        let intPlaceholders: [PlaceholderKind]
        let separator: [AffixPiece]
        let numeratorPlaceholders: [PlaceholderKind]
        let preSlashAffix: [AffixPiece]
        let useGrouping: Bool
    }

    static func tryBuildFractionSpec(_ rawTokens: [RawToken]) -> FractionSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: true)
        guard let slashIdx = items.firstIndex(of: .slash), !items.contains(.dot) else { return nil }

        let beforeSlash = Array(items[..<slashIdx])
        let afterSlash = Array(items[(slashIdx + 1)...])
        let preIndices = beforeSlash.indices.filter {
            if case .placeholder = beforeSlash[$0] { return true } else { return false }
        }
        guard let firstPreIdx = preIndices.first, let lastPreIdx = preIndices.last else { return nil }

        var percentCount = 0
        guard let denom = parseFractionDenominator(afterSlash, percentCount: &percentCount) else {
            return nil
        }
        let pre = parseFractionPreSlash(
            beforeSlash,
            firstPreIdx: firstPreIdx,
            lastPreIdx: lastPreIdx,
            percentCount: &percentCount
        )

        return FractionSpec(
            prefix: pre.prefix,
            integerPlaceholders: pre.intPlaceholders,
            separatorBetweenIntAndNum: pre.separator,
            numeratorPlaceholders: pre.numeratorPlaceholders,
            preSlashAffix: pre.preSlashAffix,
            postSlashAffix: denom.postSlashAffix,
            fixedDenominator: denom.fixedDenominator,
            denominatorPlaceholders: denom.denomPlaceholders,
            suffix: denom.suffix,
            useGrouping: pre.useGrouping,
            percentCount: percentCount,
            hasExplicitMinusInPrefix: hasExplicitLeadingMinus(pre.prefix)
        )
    }

    private static func parseFractionDenominator(
        _ afterSlash: [FlatNumItem],
        percentCount: inout Int
    ) -> FractionDenomParts? {
        var postSlashAffix: [AffixPiece] = []
        var denomPlaceholders: [PlaceholderKind] = []
        var fixedDigits = String()
        var suffix: [AffixPiece] = []

        enum DenomState: Sendable { case beforeDenom, inPlaceholders, inFixedDigits, inSuffix }
        var state: DenomState = .beforeDenom

        for item in afterSlash {
            switch state {
            case .beforeDenom:
                switch item {
                case .placeholder(let p): denomPlaceholders.append(p); state = .inPlaceholders
                case .digitLiteral(let d): fixedDigits.append(d); state = .inFixedDigits
                default: appendItemAsAffix(item, into: &postSlashAffix, percentCount: &percentCount)
                }
            case .inPlaceholders:
                if case .placeholder(let p) = item {
                    denomPlaceholders.append(p)
                } else {
                    state = .inSuffix
                    appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
                }
            case .inFixedDigits:
                if case .digitLiteral(let d) = item {
                    fixedDigits.append(d)
                } else if case .placeholder(let p) = item, fixedDigits.allSatisfy({ $0 == "0" }) {
                    for _ in fixedDigits { denomPlaceholders.append(.zero) }
                    fixedDigits = ""
                    denomPlaceholders.append(p)
                    state = .inPlaceholders
                } else {
                    state = .inSuffix
                    appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
                }
            case .inSuffix:
                appendItemAsAffix(item, into: &suffix, percentCount: &percentCount)
            }
        }

        let fixedDenominator: Int?
        if !fixedDigits.isEmpty {
            if fixedDigits.allSatisfy({ $0 == "0" }) {
                for _ in fixedDigits { denomPlaceholders.append(.zero) }
                fixedDenominator = nil
            } else if let val = Int(fixedDigits), val > 0 {
                fixedDenominator = val
            } else {
                return nil
            }
        } else if !denomPlaceholders.isEmpty {
            fixedDenominator = nil
        } else {
            return nil
        }

        return FractionDenomParts(
            postSlashAffix: postSlashAffix,
            denomPlaceholders: denomPlaceholders,
            fixedDenominator: fixedDenominator,
            suffix: suffix
        )
    }

    private static func parseFractionPreSlash(
        _ beforeSlash: [FlatNumItem],
        firstPreIdx: Int,
        lastPreIdx: Int,
        percentCount: inout Int
    ) -> FractionPreSlashParts {
        var prefix: [AffixPiece] = []
        for idx in 0..<firstPreIdx {
            appendItemAsAffix(beforeSlash[idx], into: &prefix, percentCount: &percentCount)
        }

        var preSlashAffix: [AffixPiece] = []
        if lastPreIdx + 1 < beforeSlash.count {
            for idx in (lastPreIdx + 1)..<beforeSlash.count {
                appendItemAsAffix(beforeSlash[idx], into: &preSlashAffix, percentCount: &percentCount)
            }
        }

        var numStart = lastPreIdx
        while numStart > firstPreIdx {
            if case .placeholder = beforeSlash[numStart - 1] { numStart -= 1 } else { break }
        }

        var numeratorPlaceholders: [PlaceholderKind] = []
        for idx in numStart...lastPreIdx {
            if case .placeholder(let p) = beforeSlash[idx] { numeratorPlaceholders.append(p) }
        }

        var intPlaceholders: [PlaceholderKind] = []
        var separator: [AffixPiece] = []
        var useGrouping = false

        if numStart > firstPreIdx {
            let intIndices = (firstPreIdx..<numStart).filter {
                if case .placeholder = beforeSlash[$0] { return true }
                return false
            }
            if let lastIntIdx = intIndices.last {
                for idx in firstPreIdx...lastIntIdx {
                    switch beforeSlash[idx] {
                    case .placeholder(let p): intPlaceholders.append(p)
                    case .comma: useGrouping = true
                    default: break
                    }
                }
                if lastIntIdx + 1 < numStart {
                    for idx in (lastIntIdx + 1)..<numStart {
                        appendItemAsAffix(beforeSlash[idx], into: &separator, percentCount: &percentCount)
                    }
                }
            }
        }

        return FractionPreSlashParts(
            prefix: prefix,
            intPlaceholders: intPlaceholders,
            separator: separator,
            numeratorPlaceholders: numeratorPlaceholders,
            preSlashAffix: preSlashAffix,
            useGrouping: useGrouping
        )
    }

    // MARK: Standard Decimal Spec Builder

    private struct DecimalIntParts {
        var prefix: [AffixPiece] = []
        var placeholders: [PlaceholderKind] = []
        var interleaved: [[AffixPiece]] = []
        var useGrouping = false
    }

    private struct DecimalFracParts {
        var affixAfterDot: [AffixPiece] = []
        var placeholders: [PlaceholderKind] = []
        var interleaved: [[AffixPiece]] = []
        var suffix: [AffixPiece] = []
    }

    static func tryBuildDecimalSpec(_ rawTokens: [RawToken]) -> DecimalSpec? {
        let items = flattenNumericItems(rawTokens, allowFixedDigitsAfterSlash: false)
        guard items.contains(where: { if case .placeholder = $0 { return true } else { return false } }) else {
            return nil
        }

        let dotIndex = items.firstIndex(of: .dot)
        let intSlice = dotIndex.map { Array(items[..<$0]) } ?? items
        let fracSlice = dotIndex.map { Array(items[($0 + 1)...]) } ?? []

        var thousandScaleCount = 0
        var percentCount = 0
        var intParts = parseDecimalIntegerSlice(
            intSlice,
            thousandScaleCount: &thousandScaleCount,
            percentCount: &percentCount
        )
        var fracParts = DecimalFracParts()
        if dotIndex != nil {
            fracParts = parseDecimalFractionSlice(
                fracSlice,
                thousandScaleCount: &thousandScaleCount,
                percentCount: &percentCount
            )
        } else if !intParts.interleaved.isEmpty {
            fracParts.suffix = intParts.interleaved[intParts.interleaved.count - 1]
            intParts.interleaved[intParts.interleaved.count - 1] = []
        }

        return DecimalSpec(
            prefix: intParts.prefix,
            integerPlaceholders: intParts.placeholders,
            integerInterleavedAfter: intParts.interleaved,
            hasDecimalPoint: dotIndex != nil,
            affixImmediatelyAfterDot: fracParts.affixAfterDot,
            fractionalPlaceholders: fracParts.placeholders,
            fractionalInterleavedAfter: fracParts.interleaved,
            suffix: fracParts.suffix,
            useGrouping: intParts.useGrouping,
            thousandScaleCount: thousandScaleCount,
            percentCount: percentCount,
            hasExplicitMinusInPrefix: hasExplicitLeadingMinus(intParts.prefix)
        )
    }

    private static func parseDecimalIntegerSlice(
        _ intSlice: [FlatNumItem],
        thousandScaleCount: inout Int,
        percentCount: inout Int
    ) -> DecimalIntParts {
        var out = DecimalIntParts()
        let intPositions = intSlice.indices.filter {
            if case .placeholder = intSlice[$0] { return true } else { return false }
        }
        guard let first = intPositions.first, let last = intPositions.last else {
            for item in intSlice { appendItemAsAffix(item, into: &out.prefix, percentCount: &percentCount) }
            return out
        }

        var idx = 0
        while idx < intSlice.count {
            let item = intSlice[idx]
            if idx < first {
                appendItemAsAffix(item, into: &out.prefix, percentCount: &percentCount)
                idx += 1
            } else if idx <= last {
                if case .placeholder(let p) = item {
                    out.placeholders.append(p)
                    out.interleaved.append([])
                } else if item == .comma {
                    out.useGrouping = true
                } else {
                    appendItemAsAffix(
                        item,
                        into: &out.interleaved[out.interleaved.count - 1],
                        percentCount: &percentCount
                    )
                }
                idx += 1
            } else if idx == last + 1 && item == .comma {
                while idx < intSlice.count && intSlice[idx] == .comma {
                    thousandScaleCount += 1; idx += 1
                }
            } else {
                appendItemAsAffix(
                    item,
                    into: &out.interleaved[out.interleaved.count - 1],
                    percentCount: &percentCount
                )
                idx += 1
            }
        }
        return out
    }

    private static func parseDecimalFractionSlice(
        _ fracSlice: [FlatNumItem],
        thousandScaleCount: inout Int,
        percentCount: inout Int
    ) -> DecimalFracParts {
        var out = DecimalFracParts()
        let fracPositions = fracSlice.indices.filter {
            if case .placeholder = fracSlice[$0] { return true } else { return false }
        }
        guard let firstFrac = fracPositions.first, let lastFrac = fracPositions.last else {
            var fIdx = 0
            while fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                thousandScaleCount += 1; fIdx += 1
            }
            while fIdx < fracSlice.count {
                appendItemAsAffix(fracSlice[fIdx], into: &out.suffix, percentCount: &percentCount)
                fIdx += 1
            }
            return out
        }

        var fIdx = 0
        while fIdx < fracSlice.count {
            let item = fracSlice[fIdx]
            if fIdx < firstFrac {
                appendItemAsAffix(item, into: &out.affixAfterDot, percentCount: &percentCount)
                fIdx += 1
            } else if fIdx <= lastFrac {
                if case .placeholder(let p) = item {
                    out.placeholders.append(p)
                    out.interleaved.append([])
                } else {
                    appendItemAsAffix(
                        item,
                        into: &out.interleaved[out.interleaved.count - 1],
                        percentCount: &percentCount
                    )
                }
                fIdx += 1
            } else if fIdx == lastFrac + 1 && item == .comma {
                while fIdx < fracSlice.count && fracSlice[fIdx] == .comma {
                    thousandScaleCount += 1; fIdx += 1
                }
            } else {
                appendItemAsAffix(item, into: &out.suffix, percentCount: &percentCount)
                fIdx += 1
            }
        }
        return out
    }
}
