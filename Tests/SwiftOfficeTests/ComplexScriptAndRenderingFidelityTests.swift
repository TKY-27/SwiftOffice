import Foundation
import SwiftOffice
import SwiftOfficeCore
@testable import SwiftDOCX
@testable import SwiftOfficeRender
@testable import SwiftPPTX
@testable import SwiftXLSX
import Testing
#if canImport(PDFKit)
import PDFKit
#endif

// MARK: - Fonts

/// Small fonts for one test each: a glyph for every character, counted from 1, as wide as `ShapingTestFont.advances` says,
/// and behind them glyphs that only substitutions lead to.
private enum TinyFont {
    private typealias Parts = ShapingTestFont

    struct Table {
        /// By script and language, the features with their lookups. The default language is "".
        var scripts: [(tag: String, languages: [(tag: String, features: [(tag: String, lookup: Int)])])]
        var lookups: [[UInt8]] = []

        init(_ scripts: [(tag: String, languages: [(tag: String, features: [(tag: String, lookup: Int)])])], lookups: [[UInt8]]) {
            (self.scripts, self.lookups) = (scripts, lookups)
        }

        init(script: String, _ features: [(tag: String, lookup: Int)] = [], lookups: [[UInt8]] = []) {
            self.init([(script, [("", features)])], lookups: lookups)
        }

        var data: Data {
            let features = scripts.flatMap { $0.languages.flatMap(\.features) }
            var (used, scriptList, offset) = (0, Parts.u16([scripts.count]), 2 + scripts.count * 6)
            var bodies: [UInt8] = []
            for script in scripts {
                let named = script.languages.filter { !$0.tag.isEmpty }
                var (head, systems) = ([UInt8](), [UInt8]())
                let headSize = 4 + named.count * 6
                var standard = 0
                for language in script.languages {
                    let place = headSize + systems.count
                    if language.tag.isEmpty { standard = place } else { head += Array(language.tag.utf8) + Parts.u16([place]) }
                    systems += Parts.u16([0, 0xFFFF, language.features.count] + language.features.indices.map { used + $0 })
                    used += language.features.count
                }
                let body = Parts.u16([standard, named.count]) + head + systems
                scriptList += Array(script.tag.utf8) + Parts.u16([offset + bodies.count])
                bodies += body
            }
            offset = 2 + features.count * 6
            var featureList = Parts.u16([features.count])
            for (index, feature) in features.enumerated() { featureList += Array(feature.tag.utf8) + Parts.u16([offset + index * 6]) }
            for feature in features { featureList += Parts.u16([0, 1, feature.lookup]) }
            var place = 2 + lookups.count * 2
            var lookupList = Parts.u16([lookups.count])
            for lookup in lookups {
                lookupList += Parts.u16([place])
                place += lookup.count
            }
            let scriptPart = scriptList + bodies
            let head = Parts.u16([1, 0, 10, 10 + scriptPart.count, 10 + scriptPart.count + featureList.count])
            return Data(head + scriptPart + featureList + lookupList + lookups.flatMap { $0 })
        }
    }

    static func data(_ characters: [UInt32], substitution: Table? = nil, positioning: Table? = nil) -> Data {
        let sorted = characters.indices.sorted { characters[$0] < characters[$1] }
        let map = Parts.u16([0, 1, 3, 10]) + Parts.u32([12]) + Parts.u16([12, 0])
            + Parts.u32([16 + characters.count * 12, 0, characters.count])
            + sorted.flatMap { Parts.u32([Int(characters[$0]), Int(characters[$0]), $0 + 1]) }
        return Parts.data(replacing: [
            "cmap": Data(map), "GSUB": substitution?.data ?? Data(), "GPOS": positioning?.data ?? Data(), "GDEF": Data()
        ])
    }

    static func face(_ data: Data) throws -> SFNTFontFace { try #require(SFNTFontFace.parseFaces(from: data).first) }

    /// Moves the glyph behind the first one of each pair, and the second one too for `second`.
    static func pairs(_ values: [(first: Int, second: Int, kern: Int)], movesSecond second: Int? = nil) -> [UInt8] {
        let firsts = Set(values.map(\.first)).sorted()
        let sets = firsts.map { first -> [UInt8] in
            let own = values.filter { $0.first == first }.sorted { $0.second < $1.second }
            return Parts.u16([own.count] + own.flatMap { [$0.second, $0.kern] + (second.map { [$0] } ?? []) })
        }
        let head = 10 + firsts.count * 2
        var (places, offset) = ([Int](), head)
        for set in sets {
            places.append(offset)
            offset += set.count
        }
        return Parts.u16([1, offset, 4, second == nil ? 0 : 4, firsts.count] + places) + sets.flatMap { $0 } + Parts.coverage(firsts)
    }
}

// MARK: - Shaping

@Suite("Syllables, languages and pairs of glyphs")
struct ComplexScriptShapingTests {
    private typealias Parts = ShapingTestFont

    private static func shape(_ text: String, _ font: Data, language: String? = nil) throws -> [ShapedWord.Glyph] {
        let scalars = Array(text.unicodeScalars)
        let script = try #require(scalars.lazy.compactMap { ShapingScript($0.value) ?? ShapingScript(alphabetOf: $0.value) }.first)
        let word = TextShaper.shape(
            scalars, face: try TinyFont.face(font), script: script, language: ShapingScript.languageTag(language), before: nil, after: nil
        )
        return try #require(word).glyphs
    }

    /// The characters in the order they are drawn, in a font that has the script but no forms for it.
    private static func order(_ text: String, script: String, parts: String = "") throws -> String {
        let characters = Array(Set((text + parts).unicodeScalars.map(\.value))).sorted()
        let font = TinyFont.data(characters, substitution: .init(script: script))
        return try shape(text, font).map { glyph in
            Unicode.Scalar(characters[Int(glyph.id) - 1]).map { String($0.value, radix: 16) } ?? "?"
        }.joined(separator: " ")
    }

    /// Checked against HarfBuzz with the same fonts.
    @Test("Vowels stand on the side where they are drawn", arguments: [
        (text: "\u{995}\u{9BF}", script: "bng2", parts: "", drawn: "9bf 995"),
        ("\u{995}\u{9CB}", "bng2", "\u{9C7}\u{9BE}", "9c7 995 9be"),
        ("\u{A15}\u{A3F}", "gur2", "", "a3f a15"),
        ("\u{B15}\u{B4C}", "ory2", "\u{B47}\u{B57}", "b47 b15 b57"),
        ("\u{B95}\u{BCA}", "tml2", "\u{BC6}\u{BBE}", "bc6 b95 bbe"),
        ("\u{C15}\u{C48}", "tel2", "\u{C46}\u{C56}", "c15 c46 c56"),
        ("\u{C95}\u{CCB}", "knd2", "\u{CC6}\u{CC2}\u{CD5}", "c95 cc6 cc2 cd5"),
        ("\u{D15}\u{D4B}", "mlm2", "\u{D47}\u{D3E}", "d47 d15 d3e"),
        ("\u{D9A}\u{DDC}", "sinh", "\u{DD9}\u{DCF}", "dd9 d9a dcf"),
        // Below a visible sign for the missing vowel, the next consonant starts over.
        ("\u{D9A}\u{DCA}\u{DC2}\u{DD9}", "sinh", "", "d9a dca dd9 dc2"),
        ("\u{995}\u{9CD}\u{9B7}\u{9BF}", "bng2", "", "995 9cd 9bf 9b7"),
        ("\u{1780}\u{17C4}", "khmr", "\u{17C1}", "17c1 1780 17c4"),
        // COENG RO goes before the letter it hangs on.
        ("\u{1780}\u{17D2}\u{179A}\u{17C2}", "khmr", "", "17c2 17d2 179a 1780"),
        ("\u{1000}\u{103C}\u{1031}", "mym2", "", "1031 103c 1000"),
        // A kinzi is written first and drawn on the next letter.
        ("\u{1004}\u{103A}\u{1039}\u{1018}\u{1031}", "mym2", "", "1031 1018 1004 103a 1039")
    ])
    func vowelsArePutInPlace(text: String, script: String, parts: String, drawn: String) throws {
        #expect(try Self.order(text, script: script, parts: parts) == drawn)
    }

    @Test("An R before other consonants becomes a hook on them", arguments: [
        (ra: 0x9B0, halant: 0x9CD, script: "bng2", letters: [0x995, 0x9BE], drawn: [3, 5, 4]),
        (0xA30, 0xA4D, "gur2", [0xA15, 0xA3E], [3, 4, 5]),
        (0xB30, 0xB4D, "ory2", [0xB15, 0xB3E], [3, 5, 4]),
        (0xBB0, 0xBCD, "tml2", [0xB95, 0xBBE], [3, 4, 5]),
        (0xCB0, 0xCCD, "knd2", [0xC95, 0xCBE], [3, 4, 5])
    ])
    func hooksGoBehindTheirLetters(ra: UInt32, halant: UInt32, script: String, letters: [UInt32], drawn: [Int]) throws {
        let table = TinyFont.Table(script: script, [("rphf", 0)], lookups: [Parts.lookup(4, Parts.ligature([1, 2], 5))])
        let font = TinyFont.data([ra, halant] + letters, substitution: table)
        let text = String(String.UnicodeScalarView(([ra, halant] + letters).compactMap(Unicode.Scalar.init)))
        #expect(try Self.shape(text, font).map { Int($0.id) } == drawn)
        // Alone, it is an ordinary letter.
        let alone = String(String.UnicodeScalarView([ra, halant].compactMap(Unicode.Scalar.init)))
        #expect(try Self.shape(alone, font).map { Int($0.id) } == [1, 2])
    }

    @Test("The Sinhala repaya, yansaya and rakaransaya need a joiner")
    func sinhalaJoiners() throws {
        // RA, AL-LAKUNA, joiner, MA, YA, E
        let characters: [UInt32] = [0xDBB, 0xDCA, 0x200D, 0xDB8, 0xDBA, 0xDD9]
        let hook = Parts.ligature([1, 2, 3], 7), yansaya = Parts.ligature([2, 3, 5], 8), rakaransaya = Parts.ligature([2, 3, 1], 9)
        let table = TinyFont.Table(
            script: "sinh", [("rphf", 0), ("vatu", 1), ("rkrf", 2)],
            lookups: [hook, yansaya, rakaransaya].map { Parts.lookup(4, $0) }
        )
        let font = TinyFont.data(characters, substitution: table)
        #expect(try Self.shape("\u{DBB}\u{DCA}\u{200D}\u{DB8}", font).map { Int($0.id) } == [4, 7])
        #expect(try Self.shape("\u{DB8}\u{DCA}\u{200D}\u{DBA}", font).map { Int($0.id) } == [4, 8])
        #expect(try Self.shape("\u{DB8}\u{DCA}\u{200D}\u{DBB}\u{DD9}", font).map { Int($0.id) } == [6, 4, 9])
        #expect(try Self.shape("\u{DB8}\u{DCA}\u{DBA}", font).map { Int($0.id) } == [4, 2, 5], "without a joiner, both letters stay")
    }

    @Test func partsOfASyllableThatChangePlacesAreOneUnit() throws {
        let scalars = Array("\u{995}\u{9BF}\u{995}".unicodeScalars)
        let face = try TinyFont.face(TinyFont.data([0x995, 0x9BF], substitution: .init(script: "bng2")))
        let word = try #require(TextShaper.shape(scalars, face: face, script: .bengali, language: nil, before: nil, after: nil))
        #expect(word.clusters == [0..<2, 2..<3])
    }

    /// Texts for Zawgyi are written in the order they are drawn.
    @Test func zawgyiFontsKeepTheOrderOfTheText() throws {
        #expect(try Self.order("\u{1031}\u{1000}", script: "DFLT") == "1031 1000")
        #expect(try Self.order("\u{1000}\u{1031}", script: "DFLT") == "1000 1031")
    }

    /// Selectors for emoji, the grapheme joiner and the like are never drawn, also where the font has no glyph for them.
    @Test(arguments: [
        ("\u{915}", "\u{93F}", "dev2"), ("\u{995}", "\u{9BF}", "bng2"), ("\u{B95}", "\u{BC6}", "tml2"), ("\u{D9A}", "\u{DD9}", "sinh"),
        ("\u{1780}", "\u{17C1}", "khmr"), ("\u{1000}", "\u{1031}", "mym2")
    ])
    func invisibleCharactersHaveNoGlyph(letter: String, vowel: String, script: String) throws {
        let values = (letter + vowel).unicodeScalars.map(\.value)
        let font = TinyFont.data(values, substitution: .init(script: script))
        for sign in ["\u{FE0F}", "\u{34F}", "\u{200B}", "\u{2060}", "\u{200D}", "\u{AD}", "\u{E0100}"] {
            #expect(try Self.shape(letter + sign, font).map { Int($0.id) } == [1])
            #expect(try Self.shape(letter + sign + vowel, font).map { Int($0.id) }.contains(0) == false)
        }
        // They do not come between a letter and its vowel, and their place in the text is kept.
        let scalars = Array((letter + "\u{34F}" + vowel).unicodeScalars)
        let kind = try #require(ShapingScript(values[0]))
        let word = TextShaper.shape(scalars, face: try TinyFont.face(font), script: kind, language: nil, before: nil, after: nil)
        #expect(word?.glyphs.map { Int($0.id) } == [2, 1] && word?.clusters == [0..<3])
    }

    // MARK: Pairs

    @Test func everyPairOfAWordIsKerned() throws {
        let values = [(first: 1, second: 2, kern: -100), (first: 2, second: 1, kern: -80)]
        let (a, v) = (Parts.advances[1], Parts.advances[2])
        func advances(_ pairs: [UInt8]) throws -> [Int] {
            let table = TinyFont.Table(script: "latn", [("kern", 0)], lookups: [Parts.lookup(2, pairs)])
            return try Self.shape("AVA", TinyFont.data([0x41, 0x56], positioning: table)).map(\.advance)
        }
        #expect(try advances(TinyFont.pairs(values)) == [a - 100, v - 80, a])
        // OpenType 1.9.1, GPOS lookup type 2: only a second glyph without a value of its own starts the next pair.
        #expect(try advances(TinyFont.pairs(values, movesSecond: -10)) == [a - 100, v - 10, a])
    }

    // MARK: Languages

    @Test func lookupsComeFromTheNearestLanguageSystem() throws {
        let lookups = (0..<5).map { _ in Parts.lookup(1, Parts.single([1: 2])) }
        func lookup(_ scripts: [(String, [(String, Int)])], language: String?) throws -> Int? {
            let table = TinyFont.Table(
                scripts.map { script in (script.0, script.1.map { ($0.0, [("locl", $0.1)]) }) }, lookups: lookups
            )
            let layout = try #require(OpenTypeLayoutTable(table.data, extensionType: 7))
            let found = layout.features(scripts: ShapingScript.latin.tags, language: ShapingScript.languageTag(language))
            return found[.init(tag: "locl")]?.first
        }
        let all = [("DFLT", [("", 0), ("TRK ", 1)]), ("latn", [("", 2), ("TRK ", 3)])]
        #expect(try lookup(all, language: "tr-TR") == 3)
        #expect(try lookup(all, language: "pl") == 2)
        #expect(try lookup(all, language: nil) == 2)
        // The script has nothing for the language, and no default.
        let partial = [("DFLT", [("", 0), ("TRK ", 1)]), ("latn", [("ROM ", 2)])]
        #expect(try lookup(partial, language: "tr") == 1)
        #expect(try lookup(partial, language: "pl") == 0)
        #expect(try lookup([("DFLT", [("", 4)])], language: "tr") == 4)
        #expect(try lookup([("cyrl", [("", 4)])], language: "tr") == nil)
    }

    @Test(arguments: [
        ("tr-TR", "TRK "), ("nl", "NLD "), ("sr-Cyrl-RS", "SRB "), ("bg-BG", "BGR "), ("ro", "ROM "), ("pl", "PLK "), ("ja-JP", "JAN "),
        ("zh-Hans", "ZHS "), ("zh-CN", "ZHS "), ("zh-Hant", "ZHT "), ("zh_TW", "ZHT "), ("zh-Hans-TW", "ZHS "), ("zh-HK", "ZHH "),
        ("zh-Hans-HK", "ZHS "), ("zh-Hans-MO", "ZHS "), ("zh-Hant-HK", "ZHH "), ("zh-Hant-TW", "ZHT "),
        ("ko", "KOR "), ("hi", "HIN "), ("bn", "BEN "), ("ta", "TAM "), ("te", "TEL "), ("kn", "KAN "), ("ml", "MAL "), ("gu", "GUJ "),
        ("pa", "PAN "), ("or", "ORI "), ("si", "SNH "), ("km", "KHM "), ("my", "BRM "), ("th", "THA "), ("ar-SA", "ARA "), ("ur", "URD "),
        ("fa", "FAR "), ("he", "IWR "), ("AF", "AFK ")
    ])
    func languagesHaveTheirTags(language: String, tag: String) {
        #expect(ShapingScript.languageTag(language) == tag.utf8.reduce(0) { $0 << 8 | UInt32($1) })
    }

    @Test func unknownLanguagesHaveNoTag() {
        #expect(ShapingScript.languageTag("tlh") == nil && ShapingScript.languageTag("") == nil && ShapingScript.languageTag(nil) == nil)
    }

    // MARK: Fonts that lack a letter

    @Test func onlyTheMissingLetterFallsBack() {
        #expect(Parts.isRegistered)
        let style = TextStyle(fontSize: 20, fonts: FontSet(latin: Parts.family, complexScript: Parts.family))
        PDFFontEmbedder.$disableSystemFontFallback.withValue(true) {
            let font = OfficeTextFont.resolve(style, theme: .office)
            // JEEM connects on both sides, so its neighbours keep the forms that reach out to it.
            let pieces = font.pieces(of: Array("ببجبب"), context: TextContext(), language: nil)
            #expect(pieces.map { String($0.characters) } == ["بب", "ج", "بب"])
            #expect(pieces.map { $0.run?.word.glyphs.map { Int($0.id) } } == [
                [Parts.behMedial, Parts.behInitial], nil, [Parts.behFinal, Parts.behMedial]
            ])
            #expect(font.advances(of: "ببجبب", style: style, fontSize: 20).count == 5)
        }
    }

    @Test func aSyllableStaysInOneFont() {
        // The font has no vowel sign, so the letter goes with it and the other syllable does not.
        let family = "SwiftOffice Half Bengali"
        #expect(OfficeFontRegistry.registerFontData(
            TinyFont.data([0x995, 0x996], substitution: .init(script: "bng2")), familyAlias: family
        ))
        let style = TextStyle(fonts: FontSet(latin: family, complexScript: family))
        PDFFontEmbedder.$disableSystemFontFallback.withValue(true) {
            let font = OfficeTextFont.resolve(style, theme: .office)
            let pieces = font.pieces(of: Array("\u{996}\u{995}\u{9BF}\u{996}"), context: TextContext(), language: nil)
            #expect(pieces.map { $0.run != nil } == [true, false, true])
            #expect(pieces.map { $0.characters.reduce(0) { $0 + $1.unicodeScalars.count } } == [1, 2, 1])
        }
    }
}

// MARK: - Latin Text in PDF

@Suite("Pairs and ligatures of Latin letters in PDF")
struct KernedPDFTests {
    private typealias Parts = ShapingTestFont
    private static let family = "SwiftOffice Kerned"
    /// space, A, V, f, i, dotless i for Turkish, and the ligature fi.
    private static let isRegistered: Bool = {
        let substitution = TinyFont.Table([
            ("latn", [("", [("liga", 0)]), ("TRK ", [("locl", 1)])])
        ], lookups: [Parts.lookup(4, Parts.ligature([4, 5], 7)), Parts.lookup(1, Parts.single([5: 6]))])
        let pairs = TinyFont.pairs([(2, 3, -60), (3, 2, -60)])
        let positioning = TinyFont.Table(script: "latn", [("kern", 0)], lookups: [Parts.lookup(2, pairs)])
        return OfficeFontRegistry.registerFontData(
            TinyFont.data([0x20, 0x41, 0x56, 0x66, 0x69, 0x131], substitution: substitution, positioning: positioning), familyAlias: family
        )
    }()

    private static func chunks(_ text: String, language: String? = nil) -> [PDFSegmentedChunk] {
        #expect(isRegistered)
        let font = OfficeTextFont.resolve(TextStyle(fonts: FontSet(latin: family)), theme: .office)
        return PDFFontEmbedder.chunks(of: text, context: TextContext(), language: language, font: font, kerns: true)
    }

    private static func document(
        _ text: String, spacing: Double? = nil, isBold: Bool = false, font: String = family
    ) -> WordDocument {
        #expect(isRegistered)
        var format = WordRunFormat(fontName: font, fontSize: 40)
        format.isBold = isBold
        format.characterSpacing = spacing
        return WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(WordRun(text, format: format))]))], pageSetup: .letter)
    }

    @Test func wordsKeepTheWidthThatLinesWereBrokenWith() throws {
        let chunk = try #require(Self.chunks("AVA").first)
        let (a, v) = (Double(Parts.advances[2]) / 1_000, Double(Parts.advances[3]) / 1_000)
        #expect(chunk.glyphs.map(\.glyphID) == [2, 3, 2] && abs(chunk.advanceFactorSum - (2 * a + v)) < 1e-9)
        // Both pairs are alike, so the room they free spreads evenly and nothing moves.
        for (glyph, x) in zip(chunk.glyphs, [0, a, a + v]) { #expect(abs((glyph.placement?.x ?? -1) - x) < 1e-9) }
        // Only the first pair is kerned here, so V comes nearer to A than to the second V.
        let uneven = try #require(Self.chunks("AVV").first)
        let places = uneven.glyphs.compactMap { $0.placement?.x }
        #expect(places.count == 3 && places[1] - places[0] < a && places[2] - places[1] > v)
        #expect(abs(uneven.advanceFactorSum - (a + 2 * v)) < 1e-9)
    }

    @Test func textIsFoundAsItWasWritten() throws {
        let data = try Self.document("AVV fi AVV").export(.pdf)
        let pdf = try PDFText(data)
        #expect(pdf.content.contains("] TJ"), "pairs")
        #expect(pdf.streams.contains { $0.contains("<00660069>") }, "the ligature stands for both of its letters")
        let widths = [2, 3, 3, 1, 4, 5, 1, 2, 3, 3].reduce(0.0) { $0 + Double(Parts.advances[$1]) / 1_000 * 40 }
        #expect(abs((pdf.runs.map(\.endX).max() ?? 0) - 72 - widths) < 0.1, "the line ends where it did without pairs")
        #if canImport(PDFKit)
        #expect(PDFDocument(data: data)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "AVV fi AVV")
        #endif
    }

    /// The font has no bold face, so its letters get a stroke and more room.
    @Test(arguments: PDFConformance.allCases)
    func boldWordsEndWhereTheNextOnesStart(conformance: PDFConformance) throws {
        let options = PDFExportOptions(conformance: conformance)
        let pdf = try PDFText(Self.document("AVV AVV AA", isBold: true).export(.pdf(options)))
        #expect(pdf.content.contains("] TJ") && pdf.content.contains("1.4 Tc"), "pairs and imitated bold")
        #expect(pdf.runs.count > 3)
        for (run, next) in zip(pdf.runs, pdf.runs.dropFirst()) { #expect(abs(run.endX - next.x) < 0.05, "\(run.endX) and \(next.x)") }
    }

    @Test func lettersThatConnectAreNotPulledApart() throws {
        #expect(Parts.isRegistered)
        let pdf = try PDFText(Self.document("ببب", spacing: 5, font: Parts.family).export(.pdf))
        #expect(!pdf.content.contains(" Tc"))
    }

    @Test func spacedLettersHaveNoLigatures() throws {
        let pdf = try PDFText(Self.document("AVV fi", spacing: 3).export(.pdf))
        #expect(!pdf.content.contains("TJ") && !pdf.streams.contains { $0.contains("<00660069>") })
    }

    @Test func wordsWithoutPairsAreWrittenAsBefore() throws {
        #expect(Self.chunks("AA VV").allSatisfy { !$0.isKerned })
        #expect(try !PDFText(Self.document("AA VV").export(.pdf)).content.contains("TJ"))
    }

    @Test func lettersTakeTheFormOfTheLanguageOfTheirRun() throws {
        #expect(Self.chunks("i", language: "tr-TR").flatMap(\.glyphs).map(\.glyphID) == [6])
        #expect(Self.chunks("i", language: "en").flatMap(\.glyphs).map(\.glyphID) == [5])
    }

    @Test func wordTellsTheLanguageOfItsRuns() throws {
        func languages(_ body: String, styles: String = "") throws -> [String?] {
            var package = try OPCPackage(data: WordDocument(blocks: []).data())
            let namespace = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
            package.setBinaryPart("/word/document.xml", data: Data("<w:document \(namespace)><w:body>\(body)</w:body></w:document>".utf8))
            package.setBinaryPart("/word/styles.xml", data: Data("<w:styles \(namespace)>\(styles)</w:styles>".utf8))
            return try WordDocument(data: package.serialize()).pages().page(at: 0).elements.flatMap { element -> [String?] in
                guard case .textBox(let box) = element else { return [] }
                return box.text.paragraphs.flatMap(\.runs).map(\.style.language)
            }
        }
        let run = "<w:r><w:rPr><w:lang w:val=\"tr-TR\" w:bidi=\"fa-IR\"/></w:rPr><w:t>i</w:t></w:r>"
        #expect(try languages("<w:p>\(run)</w:p>") == ["tr-TR"])
        #expect(try languages("<w:p>\(run.replacingOccurrences(of: ">i<", with: ">ب<"))</w:p>") == ["fa-IR"])
        let defaults = "<w:docDefaults><w:rPrDefault><w:rPr><w:lang w:val=\"sr-Cyrl-RS\"/></w:rPr></w:rPrDefault></w:docDefaults>"
        #expect(try languages("<w:p><w:r><w:t>i</w:t></w:r></w:p>", styles: defaults) == ["sr-Cyrl-RS"])
    }

    @Test func slidesKeepTheLanguageOfTheirTitle() throws {
        let deck = Presentation(slides: [Slide(title: "Iris"), Slide(title: "Iris")])
        var package = try OPCPackage(data: deck.data())
        let path = "/ppt/slides/slide1.xml"
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(source.replacingOccurrences(of: "lang=\"en-US\"", with: "lang=\"tr-TR\"").utf8))
        let read = try Presentation(data: package.serialize())
        #expect(read.slides.map(\.title) == ["Iris", "Iris"])
        #expect(read.slides[1].elements.isEmpty, "the language of the deck needs no element")
        func languages(_ index: Int) throws -> Set<String?> {
            Set(try read.pages().page(at: index).elements.flatMap { element -> [String?] in
                guard case .textBox(let box) = element, box.text.plainText == "Iris" else { return [] }
                return box.text.paragraphs.flatMap(\.runs).map(\.style.language)
            })
        }
        #expect(try languages(0) == ["tr-TR"] && languages(1) == ["en-US"])
        let again = try Presentation(data: read.data())
        #expect(again.slides[0].elements.first.flatMap { if case .textBox(let box) = $0 { box } else { nil } }?
            .text.paragraphs.first?.runs.first?.style.language == "tr-TR")
    }
}

// MARK: - Text of Two Directions in Cells

@Suite("Arabic and Latin text in one cell")
struct MixedCellTextTests {
    private static let text = "السلام عليكم (abc)"

    private static func page(width: Double?, neighbours: [String] = []) throws -> (pdf: Data, page: OfficePage) {
        var sheet = Worksheet(name: "Data")
        sheet["A2"] = Cell(.text(text))
        for address in neighbours { sheet[address] = Cell("x") }
        if let width { sheet.columnWidths = [1: width] }
        let book = Workbook(sheets: [sheet])
        return (try book.export(.pdf), try book.pages().page(at: 0))
    }

    /// The characters that a PDF shows, by their `ToUnicode` maps and WinAnsi strings.
    private static func shownText(_ pdf: Data) throws -> String {
        try PDFText(pdf).decodedText
    }

    /// Columns of pixels with ink, from the left.
    private static func ink(_ page: OfficePage) throws -> ClosedRange<Int> {
        let canvas = try page.softwareRasterize(scale: 1)
        let pixels = canvas.toRGBABytes()
        var (left, right) = (canvas.width, 0)
        for index in 0..<(canvas.width * canvas.height) where pixels[index * 4] < 128 {
            (left, right) = (min(left, index % canvas.width), max(right, index % canvas.width))
        }
        return left...max(left, right)
    }

    @Test("Nothing of the text is lost", arguments: [nil, 9, 40] as [Double?])
    func allOfTheTextIsShown(width: Double?) throws {
        let (pdf, page) = try Self.page(width: width)
        #expect(try Self.shownText(pdf).contains("abc"), "drawn in the PDF")
        #if canImport(PDFKit)
        let found = try #require(PDFDocument(data: pdf)?.string)
        #expect(found.contains("abc") && found.contains("السلام"), "\(found)")
        #endif
        let svg = String(decoding: try page.export(.svg), as: UTF8.self)
        #expect(svg.contains(">abc<") && svg.contains("السلام عليكم ("))
        // The sheet starts at 50 points, and the narrow column ends 51 points behind it.
        let ink = try Self.ink(page)
        #expect(ink.count > 60 && ink.lowerBound >= 50, "\(ink)")
    }

    @Test func filledCellsStillCutTheText() throws {
        let (pdf, page) = try Self.page(width: 9, neighbours: ["B2"])
        #expect(try !Self.shownText(pdf).contains("abc"))
        #expect(!String(decoding: try page.export(.svg), as: UTF8.self).contains(">abc<"))
    }

    @Test func textRunsToTheLeftWhereItCan() throws {
        var sheet = Worksheet(name: "Data")
        sheet["C2"] = Cell(.text(Self.text))
        let page = try Workbook(sheets: [sheet]).pages().page(at: 0)
        let boxes = page.elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } }
        let box = try #require(boxes.first { $0.name == "C2" })
        #expect(box.text.plainText == Self.text && box.text.paragraphs[0].style.alignment == .trailing)
    }
}

// MARK: - Drawings of Other Parts

/// Parts of a SmartArt object with the entries Plan, its child Draft, and Build.
private enum SmartArtFixture {
    static let diagram = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
    static let drawing = "http://schemas.microsoft.com/office/drawing/2008/diagram"
    static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let drawingLink = "http://schemas.microsoft.com/office/2007/relationships/diagramDrawing"

    static func model(_ texts: [String]) -> String {
        let points = texts.enumerated().map { index, text in
            "<dgm:pt modelId=\"\(index + 2)\"><dgm:t><a:bodyPr/><a:p><a:r><a:t>\(text)</a:t></a:r></a:p></dgm:t></dgm:pt>"
        }.joined()
        func link(_ from: Int, _ to: Int, _ order: Int) -> String {
            "<dgm:cxn modelId=\"\(from)\(to)\" srcId=\"\(from)\" destId=\"\(to)\" srcOrd=\"\(order)\" destOrd=\"0\"/>"
        }
        return """
        <dgm:dataModel xmlns:dgm="\(diagram)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:ptLst><dgm:pt modelId="1" type="doc"/>\(points)\
        </dgm:ptLst><dgm:cxnLst>\(link(1, 2, 0))\(link(2, 3, 0))\(link(1, 4, 1))</dgm:cxnLst><dgm:extLst><a:ext uri="urn:x">\
        <dsp:dataModelExt xmlns:dsp="\(drawing)" relId="rIdDrawing"/></a:ext></dgm:extLst></dgm:dataModel>
        """
    }

    /// A box of 50 x 25 pt at 10, 20 for every paragraph list.
    static func drawn(_ paragraphs: [String]) -> String {
        let shapes = paragraphs.map { """
            <dsp:sp modelId="1"><dsp:nvSpPr><dsp:cNvPr id="0" name=""/><dsp:cNvSpPr/></dsp:nvSpPr><dsp:spPr><a:xfrm>\
            <a:off x="127000" y="254000"/><a:ext cx="635000" cy="317500"/></a:xfrm><a:prstGeom prst="roundRect"/>\
            <a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></dsp:spPr><dsp:txBody><a:bodyPr/>\
            \($0)</dsp:txBody></dsp:sp>
            """ }.joined()
        return """
        <dsp:drawing xmlns:dsp="\(drawing)" xmlns:a="\(OPCNamespaces.drawingML)"><dsp:spTree><dsp:nvGrpSpPr>\
        <dsp:cNvPr id="0" name=""/><dsp:cNvGrpSpPr/></dsp:nvGrpSpPr><dsp:grpSpPr/>\(shapes)</dsp:spTree></dsp:drawing>
        """
    }

    static func add(
        to package: inout OPCPackage, folder: String, owner: String, drawing: String?, texts: [String] = ["Plan", "Draft", "Build"]
    ) {
        package.setBinaryPart(
            folder + "/diagrams/data1.xml", contentType: "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml",
            data: Data(model(texts).utf8)
        )
        package.addRelationship(
            from: owner, type: relationships + "/diagramData", target: folder + "/diagrams/data1.xml", preferredId: "rIdData"
        )
        guard let drawing else { return }
        package.setBinaryPart(
            folder + "/diagrams/drawing1.xml", contentType: "application/vnd.ms-office.drawingml.diagramDrawing+xml",
            data: Data(drawing.utf8)
        )
        package.addRelationship(from: owner, type: drawingLink, target: folder + "/diagrams/drawing1.xml", preferredId: "rIdDrawing")
    }

    static func paragraph(_ text: String) -> String { "<a:p><a:r><a:rPr sz=\"1000\"/><a:t>\(text)</a:t></a:r></a:p>" }
}

/// Shapes of a page with the frame of the page, also those in groups.
private func shapes(_ elements: [PageElement], x: Double = 0, y: Double = 0) -> [AutoShape] {
    elements.flatMap { element -> [AutoShape] in
        switch element {
        case .shape(var shape):
            shape.frame.x = .pt(shape.frame.x.points + x)
            shape.frame.y = .pt(shape.frame.y.points + y)
            return [shape]
        case .group(let group):
            let area = group.childCoordinateFrame ?? .pt(x: 0, y: 0, width: group.frame.width.points, height: group.frame.height.points)
            return shapes(
                group.elements, x: x + group.frame.x.points - area.x.points, y: y + group.frame.y.points - area.y.points
            )
        case .preserved(let preserved): return shapes(preserved.fallbackElements, x: x, y: y)
        default: return []
        }
    }
}

@Suite("SmartArt, anchors, paper and transitions")
struct DrawingFidelityTests {
    private static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let wordDrawing = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    /// A page of 300 x 400 pt with margins of 50 pt.
    private static let section = """
    <w:sectPr>%@<w:pgSz w:w="6000" w:h="8000"/><w:pgMar w:top="1000" w:right="1000" w:bottom="1000" w:left="1000" \
    w:header="300" w:footer="300" w:gutter="0"/></w:sectPr>
    """

    // MARK: Word

    private static func document(
        _ body: String, header: String? = nil, edit: (inout OPCPackage) -> Void = { _ in }
    ) throws -> WordDocument {
        let names = """
        xmlns:w="\(word)" xmlns:r="\(SmartArtFixture.relationships)" xmlns:wp="\(wordDrawing)" xmlns:a="\(OPCNamespaces.drawingML)" \
        xmlns:dgm="\(SmartArtFixture.diagram)" xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
        """
        var package = try OPCPackage(data: WordDocument(blocks: []).data())
        let reference = header == nil ? "" : "<w:headerReference w:type=\"default\" r:id=\"rIdHeader\"/>"
        let section = section.replacingOccurrences(of: "%@", with: reference)
        package.setBinaryPart("/word/document.xml", data: Data("<w:document \(names)><w:body>\(body)\(section)</w:body></w:document>".utf8))
        if let header {
            package.setBinaryPart(
                "/word/header9.xml", contentType: "application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml",
                data: Data("<w:hdr \(names)>\(header)</w:hdr>".utf8)
            )
            package.addRelationship(
                from: "/word/document.xml", type: SmartArtFixture.relationships + "/header", target: "header9.xml", preferredId: "rIdHeader"
            )
        }
        edit(&package)
        return try WordDocument(data: package.serialize())
    }

    private static func smartArtPage(drawing: String?) throws -> OfficePage {
        let body = """
        <w:p><w:r><w:drawing><wp:inline><wp:extent cx="2540000" cy="1270000"/><wp:docPr id="1" name="Diagram"/><a:graphic>\
        <a:graphicData uri="\(SmartArtFixture.diagram)"><dgm:relIds r:dm="rIdData"/></a:graphicData></a:graphic></wp:inline>\
        </w:drawing></w:r></w:p><w:p><w:r><w:t>after</w:t></w:r></w:p>
        """
        return try document(body) {
            SmartArtFixture.add(to: &$0, folder: "/word", owner: "/word/document.xml", drawing: drawing)
        }.pages().page(at: 0)
    }

    private static func top(of text: String, on page: OfficePage) -> Double? {
        page.elements.lazy.compactMap { element -> Double? in
            guard case .textBox(let box) = element, box.text.plainText == text else { return nil }
            return box.frame.y.points
        }.first
    }

    @Test func wordShowsTheDrawingOfItsSmartArt() throws {
        let page = try Self.smartArtPage(drawing: SmartArtFixture.drawn([SmartArtFixture.paragraph("Drawn")]))
        let shape = try #require(shapes(page.elements).first { $0.text?.plainText == "Drawn" })
        #expect(shape.geometry == .roundedRectangle && shape.fill == .hex("FF0000"))
        // From the corner of the object, which stands in its line about a point below the margin.
        #expect(shape.frame.size == .pt(width: 50, height: 25) && shape.frame.x == .pt(60) && abs(shape.frame.y.points - 71) < 0.5)
        #expect(shapes(page.elements).count == 1, "the texts of the data are not shown a second time")
        #expect(try #require(Self.top(of: "after", on: page)) >= 150, "text makes room for it")
        #expect(try PDFText(page.export(.pdf)).content.contains("(Drawn) Tj"))
    }

    @Test(arguments: [nil, SmartArtFixture.drawn([])])
    func wordShowsTheTextsOfSmartArtWithoutADrawing(drawing: String?) throws {
        let page = try Self.smartArtPage(drawing: drawing)
        let outline = try #require(shapes(page.elements).first)
        #expect(outline.frame.size == .pt(width: 200, height: 100) && outline.frame.x == .pt(50))
        #expect(outline.text?.paragraphs.map(\.plainText) == ["Plan", "Draft", "Build"])
        #expect(outline.text?.paragraphs.map(\.style.indentLevel) == [0, 1, 0])
    }

    @Test func aDamagedDrawingOfSmartArtGivesWayToItsTexts() throws {
        let page = try Self.smartArtPage(drawing: "<broken>")
        #expect(shapes(page.elements).first?.text?.plainText == "Plan\nDraft\nBuild")
        // One that exceeds the limits for reading is not replaced by anything.
        let deep = String(repeating: "<a>", count: 100) + String(repeating: "</a>", count: 100)
        #expect(shapes(try Self.smartArtPage(drawing: deep).elements).compactMap(\.text?.plainText) == [])
    }

    /// The object of 40 x 20 pt is 10 pt to the right of and 20 pt below the edge that `relativeFrom` names.
    private static func anchored(_ horizontal: String, _ vertical: String) -> String {
        """
        <w:r><w:drawing><wp:anchor behindDoc="0"><wp:positionH relativeFrom="\(horizontal)"><wp:posOffset>127000</wp:posOffset>\
        </wp:positionH><wp:positionV relativeFrom="\(vertical)"><wp:posOffset>254000</wp:posOffset></wp:positionV>\
        <wp:extent cx="508000" cy="254000"/><wp:wrapNone/><wp:docPr id="1" name="s"/><a:graphic>\
        <a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><wps:wsp><wps:spPr>\
        <a:prstGeom prst="rect"/></wps:spPr><wps:bodyPr/></wps:wsp></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>
        """
    }

    @Test("Objects stand where the page says, wherever their paragraph is", arguments: [
        ("page", "page", 10.0, 20.0), ("margin", "margin", 60, 70), ("leftMargin", "topMargin", 10, 20),
        ("rightMargin", "bottomMargin", 260, 370), ("insideMargin", "insideMargin", 10, 20), ("outsideMargin", "outsideMargin", 260, 370)
    ])
    func anchorsCountFromThePage(horizontal: String, vertical: String, x: Double, y: Double) throws {
        let (object, line) = (Self.anchored(horizontal, vertical), "<w:p><w:r><w:t>line</w:t></w:r></w:p>")
        let own = "<w:p>\(object)<w:r><w:t>own</w:t></w:r></w:p>"
        let breaking = "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
        func frames(_ document: WordDocument, page: Int = 0) throws -> [OfficeFrame] {
            shapes(try document.pages().page(at: page).elements).map(\.frame)
        }
        let expected = [OfficeFrame.pt(x: x, y: y, width: 40, height: 20)]
        #expect(try frames(Self.document(own)) == expected, "in the first paragraph")
        #expect(try frames(Self.document(line + line + line + own)) == expected, "below other text")
        #expect(try frames(Self.document(line + breaking + line + own), page: 1) == expected, "on the second page")
        #expect(try frames(Self.document(line, header: own)) == expected, "in a header")
    }

    // MARK: Slides

    private static func smartArtDeck(_ paragraphs: [String], texts: [String] = ["Plan", "Draft", "Build"]) throws -> Presentation {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let path = "/ppt/slides/slide1.xml"
        let frame = """
        <p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="4" name="Diagram"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>\
        <p:xfrm><a:off x="0" y="0"/><a:ext cx="2540000" cy="1270000"/></p:xfrm><a:graphic><a:graphicData uri="\(SmartArtFixture.diagram)">\
        <dgm:relIds xmlns:dgm="\(SmartArtFixture.diagram)" r:dm="rIdData"/></a:graphicData></a:graphic></p:graphicFrame></p:spTree>
        """
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(source.replacingOccurrences(of: "</p:spTree>", with: frame).utf8))
        SmartArtFixture.add(to: &package, folder: "/ppt", owner: path, drawing: SmartArtFixture.drawn(paragraphs), texts: texts)
        return try Presentation(data: package.serialize())
    }

    private static func texts(_ deck: Presentation) throws -> [String] {
        shapes(try deck.pages().page(at: 0).drawingElements()).compactMap(\.text?.plainText)
    }

    @Test func replacedSmartArtTextStaysVisible() throws {
        var whole = try Self.smartArtDeck([SmartArtFixture.paragraph("Build")])
        #expect(whole.replaceText("Build", with: "Ship") == 1)
        #expect(try Self.texts(whole) == ["Ship"], "changed in the drawing itself")

        // The drawing splits the text, so PowerPoint has to draw the object anew. Until then its texts are shown.
        var split = try Self.smartArtDeck([SmartArtFixture.paragraph("Bu") + SmartArtFixture.paragraph("ild")])
        #expect(split.replaceText("Build", with: "Ship") == 1)
        #expect(try Self.texts(split) == ["Plan\nDraft\nShip"])
        #expect(try Self.texts(Presentation(data: split.data())) == ["Plan\nDraft\nShip"], "after saving too")
        #expect(try Presentation(data: split.data()).plainText() == split.plainText())
    }

    /// Only some of the texts are split in the drawing, which then shows both the new and the old ones.
    @Test(arguments: [
        (["Build", "Draft", "Build"], [["Build"], ["Draft"], ["Bu", "ild"]], "Ship\nDraft\nShip"),
        (["Build Build", "Draft", "Plan"], [["Build Bu", "ild"], ["Draft"], ["Plan"]], "Ship Ship\nDraft\nPlan")
    ])
    func halfReplacedDrawingsAreNotKept(texts: [String], drawn: [[String]], expected: String) throws {
        var deck = try Self.smartArtDeck(drawn.map { $0.map(SmartArtFixture.paragraph).joined() }, texts: texts)
        // A copy of the slide shows the same parts.
        deck.append(deck.slides[0])
        #expect(deck.replaceText("Build", with: "Ship") == 4)
        for deck in [deck, try Presentation(data: deck.data())] {
            for index in 0..<2 {
                #expect(shapes(try deck.pages().page(at: index).drawingElements()).compactMap(\.text?.plainText) == [expected])
            }
        }
    }

    @Test func aNewTextThatContainsTheOldOneKeepsTheDrawing() throws {
        var deck = try Self.smartArtDeck(["Build", "Build"].map(SmartArtFixture.paragraph), texts: ["Build", "Draft", "Build"])
        #expect(deck.replaceText("Build", with: "Build it") == 2)
        #expect(try Self.texts(deck) == ["Build it", "Build it"])
    }

    private static func deck(transition: String) throws -> Presentation {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "One")]).data())
        let path = "/ppt/slides/slide1.xml"
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(source.replacingOccurrences(of: "</p:clrMapOvr>", with: "</p:clrMapOvr>" + transition).utf8))
        return try Presentation(data: package.serialize())
    }

    private static func slideXML(_ deck: Presentation) throws -> String {
        String(decoding: try #require(OPCPackage(data: deck.data()).partData("/ppt/slides/slide1.xml")), as: UTF8.self)
    }

    private static let vortex = """
    <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Choice \
    xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" Requires="p14"><p:transition spd="slow" p14:dur="4000">\
    <p14:vortex dir="r"/></p:transition></mc:Choice><mc:Fallback><p:transition spd="slow"><p:fade/></p:transition></mc:Fallback>\
    </mc:AlternateContent>
    """

    @Test func transitionsOfNewerVersionsStay() throws {
        let read = try Self.deck(transition: Self.vortex)
        #expect(read.slides[0].transition?.effect == .fade, "what the model knows of it")
        var edited = read
        edited.slides[0].title = "Two"
        // In a deck of its own, the slide is written from the model.
        for deck in [read, edited, Presentation(slides: read.slides), Presentation(slides: edited.slides)] {
            let xml = try Self.slideXML(deck)
            #expect(xml.contains("<p14:vortex dir=\"r\"/>") && xml.components(separatedBy: "<mc:AlternateContent").count == 2)
        }
        var without = Presentation(slides: read.slides)
        without.slides[0].transition = nil
        #expect(try !Self.slideXML(without).contains("transition"))
    }

    @Test func changedTransitionsKeepWhatTheModelDoesNotKnow() throws {
        let sound = "<p:sndAc><p:endSnd/></p:sndAc>"
        let extra = "<p:extLst><p:ext uri=\"{11111111-2222-3333-4444-555555555555}\"/></p:extLst>"
        let read = try Self.deck(transition: "<p:transition spd=\"slow\"><p:push dir=\"u\"/>\(sound)\(extra)</p:transition>")
        for var deck in [read, Presentation(slides: read.slides)] {
            deck.slides[0].transition?.effect = .wipe
            let xml = try Self.slideXML(deck)
            #expect(xml.contains("<p:wipe dir=\"u\"/>\(sound)\(extra)</p:transition>") && !xml.contains("p:push"), "\(xml)")
        }
    }

    /// Extensions may use namespaces that only the elements around them declare.
    @Test(arguments: [
        """
        <p:transition xmlns:q="urn:custom" spd="slow"><p:push dir="u"/><p:extLst><p:ext uri="{1}"><q:thing q:a="1"/></p:ext></p:extLst>\
        </p:transition>
        """, """
        <mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" xmlns:q="urn:outer"><mc:Choice \
        xmlns:q="urn:custom" xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" Requires="p14"><p:transition>\
        <p:push dir="u"/><p:extLst><p:ext uri="{1}"><q:thing q:a="1"/></p:ext></p:extLst></p:transition></mc:Choice><mc:Fallback/>\
        </mc:AlternateContent>
        """
    ])
    func extensionsKeepTheirNamespaces(transition: String) throws {
        let read = try Self.deck(transition: transition)
        for var deck in [read, Presentation(slides: read.slides)] {
            deck.slides[0].transition?.effect = .wipe
            let xml = try Self.slideXML(deck)
            #expect(xml.contains("<p:wipe dir=\"u\"/>") && !xml.contains("urn:outer"))
            let root = try XMLTreeParser.parse(Data(xml.utf8), partName: "slide").root
            #expect(root.unboundPrefix() == nil)
            let list = try #require(root.firstDescendant(localName: "transition")?.firstChild(localName: "extLst"))
            #expect(MarkupCompatibility.collectNamespaces(on: list)["q"] == "urn:custom")
            #if os(macOS)
            _ = try Foundation.XMLDocument(data: Data(xml.utf8))
            #endif
        }
    }

    /// The sound is a part of the other file.
    @Test func aSlideOfAnotherDeckComesWithoutItsSoundFile() throws {
        let read = try Self.deck(transition: """
        <p:transition><p:fade/><p:sndAc><p:stSnd><p:snd r:embed="rId77" name="a.wav"/></p:stSnd></p:sndAc></p:transition>
        """)
        #expect(try Self.slideXML(read).contains("rId77"))
        let moved = try Self.slideXML(Presentation(slides: read.slides))
        #expect(moved.contains("<p:fade/>") && !moved.contains("rId77"))
    }

    // MARK: Sheets

    /// A sheet with four shapes in one anchor, one of them hidden.
    private static func sheetWithShapes(isGrouped: Bool = false) throws -> Data {
        func shape(_ tag: String, _ id: Int, x: Int, hidden: Bool = false) -> String {
            """
            <xdr:\(tag)><xdr:nvSpPr><xdr:cNvPr id="\(id)" name="S\(id)" hidden="\(hidden ? 1 : 0)"/><xdr:cNvSpPr/></xdr:nvSpPr><xdr:spPr>\
            <a:xfrm><a:off x="\(x * 12_700)" y="0"/><a:ext cx="254000" cy="254000"/></a:xfrm><a:prstGeom prst="rect"/>\
            <a:solidFill><a:srgbClr val="00FF00"/></a:solidFill><a:ln><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:ln>\
            </xdr:spPr></xdr:\(tag)>
            """
        }
        var shapes = shape("sp", 2, x: 100) + shape("cxnSp", 3, x: 120) + shape("sp", 4, x: 130, hidden: true) + shape("sp", 5, x: 180)
        if isGrouped { shapes = "<xdr:grpSp><xdr:grpSpPr/>\(shapes)</xdr:grpSp>" }
        var sheet = Worksheet(name: "Data")
        sheet.addChart(
            OfficeChart(.columnClustered, categories: ["a"], series: [ChartSeries(name: "One", values: [1])]),
            at: try CellAddress("A1"), size: .pt(width: 50, height: 50)
        )
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = try #require(package.partPaths.first { $0.hasPrefix("/xl/drawings/drawing") })
        package.setBinaryPart(path, data: Data("""
        <xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" \
        xmlns:a="\(OPCNamespaces.drawingML)"><xdr:oneCellAnchor><xdr:from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff>\
        <xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from><xdr:ext cx="1270000" cy="254000"/>\(shapes)<xdr:clientData/>\
        </xdr:oneCellAnchor></xdr:wsDr>
        """.utf8))
        return try package.serialize()
    }

    @Test(arguments: [(false, 4), (true, 5)])
    func shapesCountTowardsTheLimitOfASheet(isGrouped: Bool, count: Int) throws {
        let data = try Self.sheetWithShapes(isGrouped: isGrouped)
        func pages(_ limit: Int) throws {
            _ = try Workbook(data: data, limits: SecurityLimits(maxElementsPerSlide: limit)).pages().page(at: 0)
        }
        try pages(count)
        do {
            try pages(count - 1)
            Issue.record("Expected limitExceeded for shape count \(count - 1)")
        } catch OfficeError.limitExceeded {
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }

    @Test func everyShapeOfAnAnchorIsPrinted() throws {
        let page = try Workbook(data: Self.sheetWithShapes()).pages().page(at: 0)
        let group = try #require(page.elements.lazy.compactMap { if case .group(let group) = $0 { group } else { nil } }.first)
        let names = group.elements.map { element -> String? in
            switch element {
            case .shape(let shape): shape.name
            case .connector(let line): line.name
            default: nil
            }
        }
        #expect(names == ["S2", "S3", "S5"], "from back to front, without the hidden one")
        #expect(group.frame == .pt(x: 50.4, y: 54, width: 100, height: 20), "together they fill the anchor")
        #expect(group.elements.map { $0.frame?.x } == [.pt(100), .pt(120), .pt(180)])
    }

    private static func paper(_ attributes: String, edit: (inout Worksheet) -> Void = { _ in }) throws -> [OfficeSize] {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = 1
        sheet.pageSetup = WorksheetPageSetup(paperSize: 9)
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let changed = source.replacingOccurrences(of: "<pageSetup paperSize=\"9\"", with: "<pageSetup \(attributes)")
        try #require(changed.contains(attributes))
        package.setBinaryPart(path, data: Data(changed.utf8))
        var book = try Workbook(data: package.serialize())
        edit(&book.sheets[0])
        return try [book, Workbook(data: book.data())].map { try $0.pages().page(at: 0).size }
    }

    private static func isSame(_ sizes: [OfficeSize], _ width: Double, _ height: Double) -> Bool {
        sizes.allSatisfy { abs($0.width.points - width) < 0.1 && abs($0.height.points - height) < 0.1 }
    }

    @Test("Paper codes", arguments: [
        (1, 612, 792), (3, 792, 1_224), (4, 1_224, 792), (5, 612, 1_008), (6, 396, 612), (7, 522, 756), (8, 841.89, 1_190.55),
        (9, 595.28, 841.89), (11, 419.53, 595.28), (12, 728.5, 1_031.81), (13, 515.91, 728.5), (14, 612, 936), (20, 297, 684),
        (27, 311.81, 623.62), (28, 459.21, 649.13), (37, 279, 540), (43, 283.46, 419.53), (66, 1_190.55, 1_683.78), (70, 297.64, 419.53),
        (118, 1_298.27, 918.43)
    ] as [(Int, Double, Double)])
    func paperCodes(code: Int, width: Double, height: Double) throws {
        #expect(Self.isSame(try Self.paper("paperSize=\"\(code)\""), width, height))
    }

    @Test func everyPaperCodeHasASize() {
        #expect((1...118).filter { PaperSizes.size(ofCode: $0) == nil } == [48, 49], "ECMA-376 reserves these two")
        #expect(PaperSizes.size(ofCode: 0) == nil && PaperSizes.size(ofCode: 256) == nil)
    }

    @Test func paperCanHaveItsOwnSize() throws {
        #expect(Self.isSame(try Self.paper("paperWidth=\"100mm\" paperHeight=\"20cm\""), 283.46, 566.93))
        #expect(Self.isSame(try Self.paper("paperSize=\"1\" paperWidth=\"5in\" paperHeight=\"40pc\""), 360, 480))
        #expect(Self.isSame(try Self.paper("paperSize=\"1\" paperWidth=\"5in\" paperHeight=\"400pt\" orientation=\"landscape\""), 400, 360))
        for broken in ["paperWidth=\"-5in\" paperHeight=\"5in\"", "paperWidth=\"1e99mm\" paperHeight=\"5in\"", "paperWidth=\"5in\""] {
            #expect(Self.isSame(try Self.paper("paperSize=\"1\" " + broken), 612, 792), "\(broken)")
        }
    }

    @Test func paperSetInCodeTakesThePlaceOfThatOfTheFile() throws {
        let own = "paperWidth=\"5in\" paperHeight=\"5in\""
        #expect(Self.isSame(try Self.paper(own) { $0.pageSetup = nil }, 595.28, 841.89))
        #expect(Self.isSame(try Self.paper(own) { $0.pageSetup?.paperSize = 1 }, 612, 792))
        #expect(Self.isSame(try Self.paper(own) { $0.pageSetup?.orientation = .landscape }, 360, 360))
    }

    // MARK: SVG

    @Test func svgDrawsElementsThatPagesTakeApart() throws {
        let frame = OfficeFrame.pt(x: 10, y: 10, width: 200, height: 100)
        let table = PageElement.table(SlideTableElement(SlideTable(headers: ["Name"], rows: [["Ada"]]), frame: frame))
        let chart = PageElement.chart(ChartElement(
            OfficeChart(.columnClustered, categories: ["North"], series: [ChartSeries(name: "One", values: [1])]), frame: frame
        ))
        let box = PageElement.textBox(TextBox(TextBody("kept"), frame: frame))
        let kept = PageElement.preserved(PreservedElement(name: "k", frame: frame, xml: .init("p:x"), fallbackElements: [table, box]))
        func svg(_ elements: [PageElement]) throws -> String {
            try SVGDrawing(theme: .office).render(elements, size: .pt(width: 300, height: 200))
        }
        #expect(try svg([table]).contains(">Ada<") && svg([chart]).contains(">North<"))
        let drawn = try svg([.group(ShapeGroup(frame: frame, elements: [kept]))])
        #expect(drawn.contains(">Ada<") && drawn.contains(">kept<"))
        let empty = PageElement.preserved(PreservedElement(name: "k", frame: frame, xml: .init("p:x")))
        #expect(try svg([empty]) == svg([]), "nothing to show")
    }
}
