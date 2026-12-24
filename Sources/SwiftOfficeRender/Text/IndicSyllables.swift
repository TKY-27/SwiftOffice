import Foundation

/// Reorders the syllables of Devanagari and Gujarati, whose blocks are laid out alike: the short vowel I is drawn before
/// its consonants, and an R before others becomes a hook at the end.
///
/// shortcut: other Indic scripts get their substitutions without reordering; extend `Kind` to them once they are verified.
enum IndicSyllables {
    private static let rephMask: UInt32 = 32
    private static let halfMask: UInt32 = 64
    private static let vowelBefore: UInt32 = 128

    static let masks: [UInt32: UInt32] = [.init(tag: "rphf"): rephMask, .init(tag: "half"): halfMask]

    private static let basicStages: [[UInt32]] = [
        [.init(tag: "nukt")], [.init(tag: "akhn")], [.init(tag: "rphf")], [.init(tag: "rkrf")], [.init(tag: "pref")],
        [.init(tag: "blwf")], [.init(tag: "abvf")], [.init(tag: "half")], [.init(tag: "pstf")], [.init(tag: "vatu")],
        [.init(tag: "cjct")]
    ]

    static let stages: [[UInt32]] = basicStages + [[
        .init(tag: "init"), .init(tag: "pres"), .init(tag: "abvs"), .init(tag: "blws"), .init(tag: "psts"),
        .init(tag: "haln"), .init(tag: "calt"), .init(tag: "clig")
    ]]

    /// Number of stages, with the first one of all scripts, after which the parts of a syllable find their place.
    static let basicStageCount = basicStages.count + 1

    private enum Kind { case consonant, vowel, nukta, halant, matra, joiner, modifier, other }

    private static func kind(_ scalar: Unicode.Scalar) -> Kind {
        if scalar.value == 0x200C || scalar.value == 0x200D { return .joiner }
        return switch scalar.value & 0x7F {
        case 0x15...0x39, 0x58...0x5F, 0x78...0x7F: .consonant
        case 0x04...0x14, 0x60, 0x61, 0x72...0x77: .vowel
        case 0x3C: .nukta
        case 0x4D: .halant
        case 0x3A, 0x3B, 0x3E...0x4C, 0x4E, 0x4F, 0x55...0x57, 0x62, 0x63: .matra
        case 0x00...0x03, 0x51...0x54: .modifier
        default: .other
        }
    }

    private static func isR(_ scalar: Unicode.Scalar) -> Bool { scalar.value & 0x7F == 0x30 }
    private static func isVowelBefore(_ scalar: Unicode.Scalar) -> Bool {
        kind(scalar) == .matra && [0x3F, 0x4E].contains(scalar.value & 0x7F)
    }

    private struct Syllable {
        let range: Range<Int>
        /// The consonant that the others lean on.
        let base: Int
        let hasReph: Bool
    }

    private static func syllables(_ scalars: [Unicode.Scalar]) -> [Syllable] {
        let kinds = scalars.map(kind)
        var result: [Syllable] = []
        var start = 0
        while start < kinds.count {
            var end = start + 1
            var consonants = kinds[start] == .consonant ? [start] : []
            while end < kinds.count {
                switch kinds[end] {
                case .consonant where kinds[end - 1] == .halant || (kinds[end - 1] == .joiner && end > 1 && kinds[end - 2] == .halant):
                    consonants.append(end)
                case .nukta, .halant, .matra, .joiner, .modifier: break
                default:
                    result.append(syllable(start..<end, consonants, scalars, kinds))
                    start = end
                    consonants = kinds[start] == .consonant ? [start] : []
                }
                end += 1
            }
            result.append(syllable(start..<kinds.count, consonants, scalars, kinds))
            start = kinds.count
        }
        return result
    }

    private static func syllable(_ range: Range<Int>, _ consonants: [Int], _ scalars: [Unicode.Scalar], _ kinds: [Kind]) -> Syllable {
        let hasReph = consonants.count > 1 && isR(scalars[range.lowerBound]) && kinds[range.lowerBound + 1] == .halant
            && consonants[1] == range.lowerBound + 2
        // An R behind another consonant hangs below it.
        let base = consonants.last { $0 == consonants[hasReph ? 1 : 0] || !isR(scalars[$0]) } ?? range.lowerBound
        return Syllable(range: range, base: base, hasReph: hasReph)
    }

    /// Puts vowels that are drawn first in front, and marks the letters that become half forms or a hook.
    static func prepare(_ glyphs: inout [ShaperGlyph], scalars: [Unicode.Scalar]) {
        var result: [ShaperGlyph] = []
        result.reserveCapacity(glyphs.count)
        var next = 0
        for syllable in syllables(scalars) {
            var part: [ShaperGlyph] = []
            while next < glyphs.count, glyphs[next].cluster < syllable.range.upperBound {
                part.append(glyphs[next])
                next += 1
            }
            var before: [ShaperGlyph] = []
            for index in part.indices {
                let source = part[index].cluster
                if syllable.hasReph, source < syllable.range.lowerBound + 2 {
                    part[index].mask |= rephMask
                } else if source < syllable.base {
                    part[index].mask |= halfMask
                }
                if isVowelBefore(scalars[source]) {
                    part[index].mask |= vowelBefore
                    before.append(part[index])
                }
            }
            if !before.isEmpty { part = before + part.filter { $0.mask & vowelBefore == 0 } }
            // What changes places can no longer be told apart by its characters.
            if !before.isEmpty || syllable.hasReph {
                for index in part.indices { part[index].cluster = syllable.range.lowerBound }
            }
            result += part
        }
        glyphs = result
    }

    /// Moves the hook behind its syllable, and the vowel behind consonants that kept their stroke.
    static func finish(_ glyphs: inout [ShaperGlyph], scalars: [Unicode.Scalar], halant: UInt16?, isModifier: (UInt16) -> Bool) {
        for syllable in syllables(scalars) {
            guard let start = glyphs.firstIndex(where: { $0.cluster >= syllable.range.lowerBound }) else { return }
            var end = glyphs[start...].firstIndex { $0.cluster >= syllable.range.upperBound } ?? glyphs.count
            guard end - start > 1 else { continue }
            if syllable.hasReph, let hook = glyphs[start..<end].firstIndex(where: { $0.mask & rephMask != 0 }),
               hook + 1 >= end || glyphs[hook + 1].mask & rephMask == 0 {
                let glyph = glyphs.remove(at: hook)
                while end - 1 > start, isModifier(glyphs[end - 2].id) { end -= 1 }
                glyphs.insert(glyph, at: end - 1)
            }
            if glyphs[start].mask & vowelBefore != 0,
               let stroke = glyphs[start..<end].lastIndex(where: { $0.id == halant && $0.mask & halfMask != 0 }) {
                glyphs.insert(glyphs.remove(at: start), at: stroke)
            }
        }
    }
}
