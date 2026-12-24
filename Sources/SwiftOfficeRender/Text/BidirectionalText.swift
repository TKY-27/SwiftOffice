import Foundation

/// Bidirectional character types (UAX #9, Table 4), in the order of `UnicodeTextData.bidiClassStarts`.
package enum BidiClass: UInt8, Sendable, CaseIterable {
    case L, R, AL, EN, ES, ET, AN, CS, NSM, BN, B, S, WS, ON, LRE, LRO, RLE, RLO, PDF, LRI, RLI, FSI, PDI

    package init(_ scalar: Unicode.Scalar) {
        let value = UnicodeTextData.value(of: scalar.value, in: UnicodeTextData.bidiClassStarts)
        self = BidiClass(rawValue: UInt8(value)) ?? .L
    }

    var isIsolateInitiator: Bool { self == .LRI || self == .RLI || self == .FSI }

    /// Embeddings, overrides and boundary neutrals, which rule X9 removes.
    package var isRemoved: Bool {
        switch self {
        case .LRE, .LRO, .RLE, .RLO, .PDF, .BN: true
        default: false
        }
    }

    /// The direction this type counts as beside neutrals: numbers are right-to-left there.
    fileprivate var strongDirection: BidiClass? {
        switch self {
        case .L: .L
        case .R, .AL, .EN, .AN: .R
        default: nil
        }
    }

    fileprivate var isNeutralOrIsolate: Bool {
        switch self {
        case .B, .S, .WS, .ON, .LRI, .RLI, .FSI, .PDI: true
        default: false
        }
    }
}

extension UnicodeTextData {
    /// The value of the last range that starts at or before `scalar`.
    static func value(of scalar: UInt32, in starts: [UInt32]) -> UInt32 {
        var (low, high) = (0, starts.count)
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] >> 8 <= scalar { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? 0 : starts[low - 1] & 0xFF
    }

    private static func dictionary(_ pairs: [UInt32], bothWays: Bool) -> [UInt32: UInt32] {
        var result: [UInt32: UInt32] = [:]
        for index in stride(from: 0, to: pairs.count, by: 2) {
            result[pairs[index]] = pairs[index + 1]
            if bothWays { result[pairs[index + 1]] = pairs[index] }
        }
        return result
    }

    private static let mirrors = dictionary(mirrorPairs, bothWays: true)
    fileprivate static let closingBrackets = dictionary(bracketPairs, bothWays: false)
    fileprivate static let closers = Set(closingBrackets.values)

    /// The character drawn instead of `scalar` in right-to-left text.
    static func mirrored(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        scalar.properties.isBidiMirrored ? mirrors[scalar.value].flatMap(Unicode.Scalar.init) ?? scalar : scalar
    }

    /// Angle brackets with two code points count as one (BD16).
    fileprivate static func canonicalBracket(_ value: UInt32) -> UInt32 {
        switch value {
        case 0x2329: 0x3008
        case 0x232A: 0x3009
        default: value
        }
    }
}

/// The Unicode bidirectional algorithm (UAX #9) for one paragraph, in linear time.
package enum BidirectionalText {
    /// Right-to-left letters, their numbers and the direction controls. Text without them needs no reordering.
    package static func isTrigger(_ value: UInt32) -> Bool {
        guard value >= 0x590 else { return false }
        return value <= 0x8FF || (0x200E...0x200F).contains(value) || (0x202A...0x202E).contains(value)
            || (0x2066...0x2069).contains(value) || (0xFB1D...0xFDFF).contains(value) || (0xFE70...0xFEFE).contains(value)
            || (0x10800...0x10FFF).contains(value) || (0x1E800...0x1EFFF).contains(value)
    }

    /// Marks, embeddings and isolates that direct the text around them and are never drawn.
    package static func isControl(_ value: UInt32) -> Bool {
        value == 0x61C || (0x200E...0x200F).contains(value) || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
    }

    /// The direction of the first letter of `text`, or `nil` for text without any.
    package static func isRightToLeft(_ text: String) -> Bool? {
        for scalar in text.unicodeScalars {
            switch BidiClass(scalar) {
            case .L: return false
            case .R, .AL: return true
            default: continue
            }
        }
        return nil
    }

    /// Rules P2 and P3: the level of the first letter outside of isolates; 0 without one.
    package static func paragraphLevel(of classes: some Sequence<BidiClass>) -> UInt8 {
        var depth = 0
        for type in classes {
            switch type {
            case .LRI, .RLI, .FSI: depth += 1
            case .PDI: depth = max(0, depth - 1)
            case .L where depth == 0: return 0
            case .R where depth == 0, .AL where depth == 0: return 1
            case .B: return 0
            default: break
            }
        }
        return 0
    }

    /// The embedding level of every character. Those that X9 removes get the level of the one before them.
    /// `scalars` tells which brackets belong together and may be empty for text without any.
    package static func levels(of classes: [BidiClass], scalars: [Unicode.Scalar] = [], paragraphLevel: UInt8) -> [UInt8] {
        var resolver = BidiResolver(original: classes, scalars: scalars, paragraphLevel: paragraphLevel)
        resolver.resolveExplicitLevels()
        for sequence in resolver.isolatingRunSequences() { resolver.resolve(sequence) }
        return resolver.finalLevels()
    }

    /// Rule L2: the indices of the levels from left to right.
    package static func visualOrder(of levels: [UInt8]) -> [Int] {
        var order = Array(levels.indices)
        guard let highest = levels.max(), let lowestOdd = levels.filter({ !$0.isMultiple(of: 2) }).min() else { return order }
        for level in stride(from: highest, through: lowestOdd, by: -1) {
            var index = 0
            while index < order.count {
                guard levels[order[index]] >= level else { index += 1; continue }
                var end = index
                while end < order.count, levels[order[end]] >= level { end += 1 }
                order[index..<end].reverse()
                index = end
            }
        }
        return order
    }
}

private struct BidiResolver {
    /// An isolating run sequence (BD13).
    struct RunSequence {
        /// Characters in order, without those that X9 removes.
        let indices: [Int]
        let level: UInt8
        let start: BidiClass
        let end: BidiClass
    }

    private struct Status {
        let level: UInt8
        let override: BidiClass?
        let isIsolate: Bool
    }

    private static let maxDepth = 125

    private let original: [BidiClass]
    private let scalars: [Unicode.Scalar]
    private let paragraphLevel: UInt8
    private var types: [BidiClass]
    private var levels: [UInt8]
    /// Of every isolate initiator its PDI, and the other way round.
    private var partners: [Int: Int] = [:]

    init(original: [BidiClass], scalars: [Unicode.Scalar], paragraphLevel: UInt8) {
        self.original = original
        self.scalars = scalars
        self.paragraphLevel = paragraphLevel
        types = original
        levels = Array(repeating: paragraphLevel, count: original.count)
        var open: [Int] = []
        for (index, type) in original.enumerated() {
            if type.isIsolateInitiator {
                open.append(index)
            } else if type == .PDI, let start = open.popLast() {
                partners[start] = index
                partners[index] = start
            } else if type == .B {
                open.removeAll()
            }
        }
    }

    private func direction(_ level: UInt8) -> BidiClass { level.isMultiple(of: 2) ? .L : .R }

    // MARK: Rules X1 to X8

    mutating func resolveExplicitLevels() {
        let base = Status(level: paragraphLevel, override: nil, isIsolate: false)
        var stack = [base]
        var (overflowIsolates, overflowEmbeddings, validIsolates) = (0, 0, 0)

        /// The next level in that direction, if there is one left.
        func nextLevel(isRight: Bool) -> UInt8? {
            let level = stack[stack.count - 1].level
            let next = isRight ? (level + 1) | 1 : (level + 2) & ~1
            return Int(next) <= Self.maxDepth && overflowIsolates == 0 && overflowEmbeddings == 0 ? next : nil
        }

        for index in original.indices {
            let type = original[index]
            let current = stack[stack.count - 1]
            levels[index] = current.level
            switch type {
            case .RLE, .LRE, .RLO, .LRO:
                if let level = nextLevel(isRight: type == .RLE || type == .RLO) {
                    let override: BidiClass? = type == .RLO ? .R : type == .LRO ? .L : nil
                    stack.append(Status(level: level, override: override, isIsolate: false))
                } else if overflowIsolates == 0 {
                    overflowEmbeddings += 1
                }
            case .RLI, .LRI, .FSI:
                if let override = current.override { types[index] = override }
                var isRight = type == .RLI
                if type == .FSI {
                    isRight = BidirectionalText.paragraphLevel(of: original[(index + 1)..<(partners[index] ?? original.count)]) == 1
                }
                if let level = nextLevel(isRight: isRight) {
                    validIsolates += 1
                    stack.append(Status(level: level, override: nil, isIsolate: true))
                } else {
                    overflowIsolates += 1
                }
            case .PDI:
                if overflowIsolates > 0 {
                    overflowIsolates -= 1
                } else if validIsolates > 0 {
                    overflowEmbeddings = 0
                    while !stack[stack.count - 1].isIsolate { stack.removeLast() }
                    stack.removeLast()
                    validIsolates -= 1
                }
                levels[index] = stack[stack.count - 1].level
                if let override = stack[stack.count - 1].override { types[index] = override }
            case .PDF:
                if overflowIsolates > 0 { break }
                if overflowEmbeddings > 0 {
                    overflowEmbeddings -= 1
                } else if !current.isIsolate, stack.count > 1 {
                    stack.removeLast()
                }
            case .B:
                levels[index] = paragraphLevel
                stack = [base]
                (overflowIsolates, overflowEmbeddings, validIsolates) = (0, 0, 0)
            default:
                if type != .BN, let override = current.override { types[index] = override }
            }
        }
    }

    // MARK: Rule X10

    func isolatingRunSequences() -> [RunSequence] {
        var runs: [[Int]] = []
        var last: UInt8?
        for index in original.indices where !original[index].isRemoved {
            if levels[index] == last {
                runs[runs.count - 1].append(index)
            } else {
                runs.append([index])
                last = levels[index]
            }
        }
        var runStarting: [Int: Int] = [:]
        for (number, run) in runs.enumerated() { runStarting[run[0]] = number }
        var sequences: [RunSequence] = []
        for (number, run) in runs.enumerated() {
            // A run that starts with a matched PDI continues the sequence of its initiator.
            if original[run[0]] == .PDI, partners[run[0]] != nil { continue }
            var indices = run
            var (lastRun, isOpen) = (number, false)
            while let end = indices.last, original[end].isIsolateInitiator {
                guard let partner = partners[end], let next = runStarting[partner] else { isOpen = true; break }
                indices += runs[next]
                lastRun = next
            }
            let level = levels[run[0]]
            let before = number > 0 ? levels[runs[number - 1][0]] : paragraphLevel
            let after = !isOpen && lastRun + 1 < runs.count ? levels[runs[lastRun + 1][0]] : paragraphLevel
            sequences.append(RunSequence(
                indices: indices, level: level, start: direction(max(level, before)), end: direction(max(level, after))
            ))
        }
        return sequences
    }

    // MARK: Rules W1 to I2

    mutating func resolve(_ sequence: RunSequence) {
        var resolved = sequence.indices.map { types[$0] }
        Self.resolveWeakTypes(&resolved, start: sequence.start)
        if !scalars.isEmpty { resolveBrackets(&resolved, sequence: sequence) }

        // N1 and N2: neutrals take the direction on both sides, or else that of the embedding.
        var index = 0
        while index < resolved.count {
            guard resolved[index].isNeutralOrIsolate else { index += 1; continue }
            var end = index
            while end < resolved.count, resolved[end].isNeutralOrIsolate { end += 1 }
            let before = index > 0 ? resolved[index - 1].strongDirection : sequence.start
            let after = end < resolved.count ? resolved[end].strongDirection : sequence.end
            let type = before == after ? before ?? direction(sequence.level) : direction(sequence.level)
            for position in index..<end { resolved[position] = type }
            index = end
        }
        for (position, index) in sequence.indices.enumerated() {
            switch (resolved[position], sequence.level.isMultiple(of: 2)) {
            case (.R, true), (.L, false), (.EN, false), (.AN, false): levels[index] += 1
            case (.AN, true), (.EN, true): levels[index] += 2
            default: break
            }
        }
    }

    private static func resolveWeakTypes(_ types: inout [BidiClass], start: BidiClass) {
        var previous = start
        for index in types.indices { // W1
            if types[index] == .NSM { types[index] = previous.isIsolateInitiator || previous == .PDI ? .ON : previous }
            previous = types[index]
        }
        var strong = start
        for index in types.indices { // W2 and W3
            switch types[index] {
            case .L, .R: strong = types[index]
            case .AL:
                strong = .AL
                types[index] = .R
            case .EN where strong == .AL: types[index] = .AN
            default: break
            }
        }
        for index in types.indices.dropFirst().dropLast() { // W4
            let before = types[index - 1]
            guard before == types[index + 1] else { continue }
            if types[index] == .ES, before == .EN { types[index] = .EN }
            if types[index] == .CS, before == .EN || before == .AN { types[index] = before }
        }
        var index = 0
        while index < types.count { // W5 and W6
            guard types[index] == .ET else {
                if types[index] == .ES || types[index] == .CS { types[index] = .ON }
                index += 1
                continue
            }
            var end = index
            while end < types.count, types[end] == .ET { end += 1 }
            let isNumber = (index > 0 && types[index - 1] == .EN) || (end < types.count && types[end] == .EN)
            for position in index..<end { types[position] = isNumber ? .EN : .ON }
            index = end
        }
        strong = start
        for index in types.indices { // W7
            if types[index] == .L || types[index] == .R { strong = types[index] }
            if types[index] == .EN, strong == .L { types[index] = .L }
        }
    }

    /// Rule N0: brackets take the direction of what they enclose or of what stands before them.
    private func resolveBrackets(_ types: inout [BidiClass], sequence: RunSequence) {
        var open: [(closing: UInt32, position: Int)] = []
        var pairs: [(open: Int, close: Int)] = []
        for (position, index) in sequence.indices.enumerated() where types[position] == .ON {
            let scalar = scalars[index].value
            if let closing = UnicodeTextData.closingBrackets[scalar] {
                guard open.count < 63 else { break }
                open.append((UnicodeTextData.canonicalBracket(closing), position))
            } else if UnicodeTextData.closers.contains(scalar) {
                let closing = UnicodeTextData.canonicalBracket(scalar)
                if let match = open.lastIndex(where: { $0.closing == closing }) {
                    pairs.append((open[match].position, position))
                    open.removeSubrange(match...)
                }
            }
        }
        let embedding = direction(sequence.level)
        for pair in pairs.sorted(by: { $0.open < $1.open }) {
            var (hasEmbedding, hasOpposite) = (false, false)
            for position in (pair.open + 1)..<pair.close {
                guard let strong = types[position].strongDirection else { continue }
                if strong == embedding { hasEmbedding = true; break }
                hasOpposite = true
            }
            guard hasEmbedding || hasOpposite else { continue }
            var type = embedding
            if !hasEmbedding {
                type = types[..<pair.open].reversed().lazy.compactMap(\.strongDirection).first ?? sequence.start
            }
            for bracket in [pair.open, pair.close] {
                types[bracket] = type
                // Marks on a bracket follow it.
                var next = bracket + 1
                while next < types.count, original[sequence.indices[next]] == .NSM {
                    types[next] = type
                    next += 1
                }
            }
        }
    }

    // MARK: Rule L1

    func finalLevels() -> [UInt8] {
        var result = levels
        var isTrailing = true
        for index in original.indices.reversed() {
            switch original[index] {
            case .B, .S:
                result[index] = paragraphLevel
                isTrailing = true
            case .WS, .FSI, .LRI, .RLI, .PDI:
                if isTrailing { result[index] = paragraphLevel }
            case let type where type.isRemoved: break
            default: isTrailing = false
            }
        }
        for index in result.indices where original[index].isRemoved {
            result[index] = index > 0 ? result[index - 1] : paragraphLevel
        }
        return result
    }
}
