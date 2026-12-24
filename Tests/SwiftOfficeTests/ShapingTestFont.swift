import Foundation
@testable import SwiftOfficeRender

/// A font of a few Arabic letters, made of rectangles, with the layout tables that real fonts have.
/// Glyphs and their advances in thousandths of the size:
enum ShapingTestFont {
    static let space = 1, beh = 2, behInitial = 3, behMedial = 4, behFinal = 5, lam = 6, lamInitial = 7
    static let alef = 8, alefFinal = 9, lamAlef = 10, fatha = 11, open = 12, close = 13, full = 14, letterA = 15

    static let advances = [500, 250, 600, 300, 320, 410, 550, 280, 200, 210, 650, 150, 330, 330, 240, 700]
    static let characters: [(UInt32, Int)] = [
        (0x20, space), (0x28, open), (0x29, close), (0x2E, full), (0x41, letterA), (0x627, alef), (0x628, beh), (0x644, lam), (0x64E, fatha)
    ]

    static let family = "SwiftOffice Shaping Test"

    /// Registers the font once for the process.
    static let isRegistered: Bool = OfficeFontRegistry.registerFontData(data(), familyAlias: family)

    /// The whole font, with some tables replaced.
    static func data(replacing changed: [String: Data] = [:]) -> Data {
        var tables = ["GSUB": substitution, "GPOS": positioning, "GDEF": definitions]
        let count = advances.count
        var head = [UInt8](repeating: 0, count: 54)
        head.replaceSubrange(18..<20, with: u16([1_000]))
        head.replaceSubrange(36..<44, with: u16([0, 0, 700, 700]))
        head.replaceSubrange(50..<52, with: u16([1]))
        var hhea = [UInt8](repeating: 0, count: 36)
        hhea.replaceSubrange(4..<8, with: u16([800, -200]))
        hhea.replaceSubrange(34..<36, with: u16([count]))
        // One rectangle as wide as the glyph; the space is empty.
        let outlines = advances.enumerated().map { index, advance -> [UInt8] in
            guard index != space else { return [] }
            let points = u16([1, 0, 0, advance, 700, 3, 0]) + [1, 1, 1, 1]
            return points + u16([20, advance - 40, 0, 40 - advance]) + u16([0, 0, 600, 0]) + [0]
        }
        var offsets = [0]
        for outline in outlines { offsets.append(offsets[offsets.count - 1] + outline.count) }
        let map = u16([0, 1, 3, 10]) + u32([12]) + u16([12, 0]) + u32([16 + characters.count * 12, 0, characters.count])
            + characters.flatMap { u32([Int($0.0), Int($0.0), $0.1]) }
        tables["head"] = Data(head)
        tables["hhea"] = Data(hhea)
        tables["maxp"] = Data(u16([0, 0x5000, count]))
        tables["hmtx"] = Data(advances.flatMap { u16([$0, 0]) })
        tables["glyf"] = Data(outlines.flatMap { $0 })
        tables["loca"] = Data(u32(offsets))
        tables["cmap"] = Data(map)
        for (name, data) in changed { tables[name] = data }
        return TrueTypeSubsetter.assembleSFNT(tables: tables.map { name, data in
            (tag: name.utf8.reduce(0) { $0 << 8 | UInt32($1) }, data: data)
        })
    }

    static let substitution = layout(
        features: [("fina", [0]), ("init", [1]), ("medi", [2]), ("rlig", [3])],
        lookups: [
            lookup(1, single([beh: behFinal, alef: alefFinal])),
            lookup(1, single([beh: behInitial, lam: lamInitial])),
            lookup(1, single([beh: behMedial])),
            // Marks may stand between the letters of a ligature.
            lookup(4, flag: 8, ligature([lamInitial, alefFinal], lamAlef))
        ]
    )

    /// Puts FATHA over the middle of its letter, 100 units above it.
    static let positioning = layout(features: [("mark", [0])], lookups: [lookup(4, markToBase)])

    static let definitions = Data(u16([1, 0, 12, 0, 0, 0, 2, 2, beh, lamAlef, 1, fatha, fatha, 3]))

    private static var markToBase: [UInt8] {
        let bases = Array(beh...lamAlef)
        let markCoverage = coverage([fatha]), baseCoverage = coverage(bases)
        let markArray = u16([1, 0, 6, 1, 75, 0])
        let anchors = bases.map { u16([1, advances[$0] / 2, 800]) }
        let baseArray = u16([bases.count] + bases.indices.map { 2 + bases.count * 2 + $0 * 6 }) + anchors.flatMap { $0 }
        let start = 12
        let second = start + markCoverage.count
        let third = second + baseCoverage.count
        return u16([1, start, second, 1, third, third + markArray.count]) + markCoverage + baseCoverage + markArray + baseArray
    }

    // MARK: - Table parts

    static func u16(_ values: [Int]) -> [UInt8] {
        values.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] }
    }

    static func u32(_ values: [Int]) -> [UInt8] { values.flatMap { u16([$0 >> 16, $0 & 0xFFFF]) } }

    static func coverage(_ glyphs: [Int]) -> [UInt8] { u16([1, glyphs.count] + glyphs.sorted()) }

    static func single(_ map: [Int: Int]) -> [UInt8] {
        let keys = map.keys.sorted()
        return u16([2, 6 + keys.count * 2, keys.count] + keys.compactMap { map[$0] }) + coverage(keys)
    }

    static func ligature(_ parts: [Int], _ result: Int) -> [UInt8] {
        let rule = u16([1, 4, result, parts.count] + parts.dropFirst())
        return u16([1, 8 + rule.count, 1, 8]) + rule + coverage([parts[0]])
    }

    static func lookup(_ type: Int, flag: Int = 0, _ subtable: [UInt8]) -> [UInt8] { u16([type, flag, 1, 8]) + subtable }

    static func layout(features: [(String, [Int])], lookups: [[UInt8]]) -> Data {
        let script = u16([1]) + Array("arab".utf8) + u16([8, 4, 0, 0, 0xFFFF, features.count] + Array(features.indices))
        var featureList = u16([features.count])
        for (index, feature) in features.enumerated() {
            featureList += Array(feature.0.utf8) + u16([2 + features.count * 6 + index * 6])
        }
        for feature in features { featureList += u16([0, 1, feature.1[0]]) }
        var offset = 2 + lookups.count * 2
        var lookupList = u16([lookups.count])
        for lookup in lookups {
            lookupList += u16([offset])
            offset += lookup.count
        }
        lookupList += lookups.flatMap { $0 }
        let start = 10
        let head = u16([1, 0, start, start + script.count, start + script.count + featureList.count])
        return Data(head + script + featureList + lookupList)
    }
}
