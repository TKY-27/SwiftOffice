import Foundation
import SwiftOffice
import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing
#if canImport(CoreText)
import CoreText
#endif
#if canImport(PDFKit)
import PDFKit
#endif

@Suite("Right-to-left text and complex scripts")
struct TextShapingTests {
    private typealias Font = ShapingTestFont

    // MARK: - Unicode bidirectional algorithm

    private static func lines(_ name: String) throws -> [Substring] {
        String(decoding: try fixtureData("Bidi/\(name).txt"), as: UTF8.self).split(separator: "\n").filter { !$0.hasPrefix("#") }
    }

    /// Levels and visual order as the test files write them, without the characters that rule X9 removes.
    private static func result(_ classes: [BidiClass], _ levels: [UInt8]) -> (levels: String, order: String) {
        (
            levels.indices.map { classes[$0].isRemoved ? "x" : String(levels[$0]) }.joined(separator: " "),
            BidirectionalText.visualOrder(of: levels).filter { !classes[$0].isRemoved }.map(String.init).joined(separator: " ")
        )
    }

    @Test func charactersOfTheConformanceTest() throws {
        let lines = try Self.lines("BidiCharacterTest-sample")
        #expect(lines.count > 390)
        for line in lines {
            let fields = line.split(separator: ";", omittingEmptySubsequences: false)
            let scalars = fields[0].split(separator: " ").compactMap { UInt32($0, radix: 16).flatMap(Unicode.Scalar.init) }
            let classes = scalars.map(BidiClass.init)
            let level = UInt8(fields[1]).flatMap { $0 == 2 ? nil : $0 } ?? BidirectionalText.paragraphLevel(of: classes)
            #expect(String(level) == fields[2])
            let levels = BidirectionalText.levels(of: classes, scalars: scalars, paragraphLevel: level)
            let shown = Self.result(classes, levels)
            #expect(shown.levels == fields[3] && shown.order == fields[4], "\(line)")
        }
    }

    @Test func classesOfTheConformanceTest() throws {
        let types = Dictionary(uniqueKeysWithValues: BidiClass.allCases.map { ("\($0)", $0) })
        var (wantedLevels, wantedOrder) = ("", "")
        var count = 0
        for line in try Self.lines("BidiTest-sample") {
            let value = line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if line.hasPrefix("@Levels") { wantedLevels = value; continue }
            if line.hasPrefix("@Reorder") { wantedOrder = line.hasSuffix(":") ? "" : value; continue }
            let fields = line.split(separator: ";")
            let classes = fields[0].split(separator: " ").compactMap { types[String($0)] }
            let directions = Int(fields[1].trimmingCharacters(in: .whitespaces)) ?? 0
            for (bit, level) in [(1, BidirectionalText.paragraphLevel(of: classes)), (2, 0), (4, 1)] where directions & bit != 0 {
                let shown = Self.result(classes, BidirectionalText.levels(of: classes, paragraphLevel: level))
                #expect(shown.levels == wantedLevels && shown.order == wantedOrder, "\(line)")
                count += 1
            }
        }
        #expect(count > 490)
    }

    // MARK: - Lines

    private static func visualTexts(_ runs: [TextRun], isRightToLeft: Bool) -> [String] {
        let paragraph = TextParagraph(runs: runs, style: ParagraphStyle(isRightToLeft: isRightToLeft))
        let lines = KinsokuTextLayout.layoutLines(body: TextBody(paragraphs: [paragraph]), columnWidthPoints: 500, theme: .office)
        return lines.flatMap(\.visualSpans).map(\.text)
    }

    @Test func linesAreReorderedAfterBreaking() {
        #expect(Self.visualTexts([TextRun("abc (def).")], isRightToLeft: false) == ["abc (def)."])
        #expect(Self.visualTexts([TextRun("abc (def).")], isRightToLeft: true) == [".", "abc (def)"])
        #expect(Self.visualTexts([TextRun("שלום (world) 12-34")], isRightToLeft: true) == ["12-34", ") ", "world", "שלום ("])
        #expect(Self.visualTexts([TextRun("one שתיים three")], isRightToLeft: false) == ["one ", "שתיים", " three"])
    }

    @Test("A line shows what it would show if the paragraph did not wrap", arguments: [true, false])
    func directionsComeFromTheWholeParagraph(isBrokenByHand: Bool) {
        // Every word on a line of its own.
        func lines(_ text: String, isRightToLeft: Bool) -> [String] {
            let style = TextStyle(fontSize: 14)
            var runs = [TextRun(text, style: style)]
            if isBrokenByHand {
                runs = text.split(separator: " ").flatMap { [TextRun(String($0), style: style), TextRun.lineBreak] }
                runs.removeLast()
            }
            let paragraph = TextParagraph(runs: runs, style: ParagraphStyle(isRightToLeft: isRightToLeft))
            let lines = KinsokuTextLayout.layoutLines(
                body: TextBody(paragraphs: [paragraph]), columnWidthPoints: isBrokenByHand ? 500 : 60, theme: .office
            )
            return lines.map { $0.visualSpans.map(\.text).joined(separator: "|") }
        }
        // A number behind Arabic letters is an Arabic number, whose percent sign follows the text around it.
        #expect(lines("العربية 10%", isRightToLeft: true) == ["العربية", "%|10"])
        #expect(lines("العربية 10%", isRightToLeft: false) == ["العربية", "10|%"])
        #expect(lines("English, 10-20", isRightToLeft: true) == ["English,", "10-20"], "one phrase from left to right")
        #expect(lines("עברית (English,", isRightToLeft: true) == ["עברית", ",|English|("])
    }

    @Test func wordResolvesDirectionsBeforeBreakingLines() throws {
        let page = try Self.word("""
        <w:p><w:pPr><w:bidi/></w:pPr><w:r><w:t>العربية</w:t></w:r><w:r><w:br/><w:t>10-20</w:t></w:r></w:p>\
        <w:p><w:pPr><w:bidi/></w:pPr><w:r><w:t>العربية</w:t></w:r><w:r><w:tab/><w:t>10-20</w:t></w:r></w:p>
        """)
        let texts = Self.boxes(page).map { box in
            KinsokuTextLayout.layoutLines(body: box.text, columnWidthPoints: 500, theme: .office)
                .flatMap(\.visualSpans).map(\.text)
        }
        #expect(texts == [["العربية"], ["20", "-", "10"], ["العربية"], ["20", "-", "10"]])

        // Viewers of SVG see one line at a time and are told the levels.
        let svg = try String(bytes: page.export(.svg), encoding: .utf8) ?? ""
        #expect(svg.contains(#"direction="rtl" unicode-bidi="bidi-override""#))
        #expect(svg.contains(#"direction="ltr" unicode-bidi="bidi-override">10</tspan>"#))
    }

    @Test func numbersThatStartALineKeepTheirDigits() throws {
        func page(_ properties: String, _ text: String) throws -> OfficePage {
            let run = "<w:rPr><w:sz w:val=\"96\"/><w:szCs w:val=\"96\"/></w:rPr><w:t xml:space=\"preserve\">\(text)</w:t>"
            return try Self.word("<w:p><w:pPr>\(properties)</w:pPr><w:r>\(run)</w:r></w:p>")
        }
        let expected = try page("<w:jc w:val=\"right\"/>", "2047")
        let pixels = try expected.softwareRasterize(scale: 1).toRGBABytes()
        // A space at the end stands outside.
        for text in ["2047", "2047 "] {
            let shown = try page("<w:bidi/>", text)
            let differences = try zip(shown.softwareRasterize(scale: 1).toRGBABytes(), pixels).map { abs(Int($0) - Int($1)) }
            #expect(differences.max() ?? 255 <= 2, "rounded positions")
            #if canImport(CoreText)
            // On Apple platforms, CoreText draws the pictures and finds the directions of a line on its own.
            #expect(try shown.export(.png()) == expected.export(.png()))
            #endif
        }
    }

    @Test func linesOfSVGAreAnchoredInTheirMiddle() throws {
        // Browsers disagree about the side on which a line with two directions is anchored.
        let page = try Self.word("<w:p><w:pPr><w:bidi/></w:pPr><w:r><w:t>10 עברית</w:t></w:r></w:p>")
        let box = try #require(Self.boxes(page).first)
        let svg = try String(bytes: page.export(.svg), encoding: .utf8) ?? ""
        let text = try #require(svg.range(of: #"<text x="([\d.]+)"[^>]*text-anchor="middle""#, options: .regularExpression))
        let x = try #require(Double(svg[text].split(separator: "\"")[1]))
        #expect(abs(x - box.frame.width.points / 2) < 0.1, "inside of the group of the text box")
    }

    @Test func paragraphDirectionOfAStyleIsNotThatOfItsRuns() throws {
        #expect(Font.isRegistered)
        let page = try Self.word("""
        <w:p><w:pPr><w:pStyle w:val="Rtl"/></w:pPr><w:r><w:t>Title-Final</w:t></w:r></w:p>
        """, styles: """
        <w:style w:type="paragraph" w:styleId="Rtl"><w:name w:val="Rtl"/><w:pPr><w:bidi/></w:pPr>\
        <w:rPr><w:sz w:val="72"/><w:szCs w:val="144"/></w:rPr></w:style>
        """)
        let box = try #require(Self.boxes(page).first)
        let runs = try #require(box.text.paragraphs.first).runs
        #expect(runs.map(\.plainText) == ["Title-Final"] && runs.map(\.style.fontSize) == [36])
        #expect(box.text.paragraphs[0].style.isRightToLeft)
        #expect(box.frame.maxX.points > page.size.width.points - 73, "still starts on the right")
    }

    @Test func markedRunsKeepTheirSigns() {
        var marked = TextStyle()
        marked.isRightToLeft = true
        func texts(_ style: TextStyle) -> [String] {
            Self.visualTexts([TextRun("v "), TextRun("1 (ב)", style: style), TextRun(" x")], isRightToLeft: false)
        }
        #expect(texts(marked) == ["v ", " (ב)", "1", " x"])
        #expect(texts(TextStyle()) == ["v ", "1 (", "ב", ")", " x"])
    }

    @Test func bulletsAndMarginsStandOnTheRight() throws {
        let style = ParagraphStyle(indentLevel: 1, bullet: .disc, isRightToLeft: true)
        let body = TextBody(paragraphs: [TextParagraph(runs: [TextRun("אבג")], style: style)])
        let line = try #require(KinsokuTextLayout.layoutLines(body: body, columnWidthPoints: 300, theme: .office).first)
        #expect(line.alignment == .trailing && line.indentPoints == 0)
        #expect(line.availableWidthPoints == 300 - 27 - 18)
        let bullet = line.bullet.reduce(0) { $0 + $1.widthPoints }
        #expect(bullet > 0 && abs(line.bulletOffsetPoints + bullet - (300 - 27)) < 0.01)
    }

    // MARK: - Shaping

    private static func shape(
        _ text: String, font: Data = ShapingTestFont.data(), before: Unicode.Scalar? = nil, after: Unicode.Scalar? = nil
    ) throws -> ShapedWord {
        let face = try #require(SFNTFontFace.parseFaces(from: font, familyAlias: "Shaping").first)
        return try #require(TextShaper.shape(
            Array(text.unicodeScalars), face: face, script: .arabic, language: nil, before: before, after: after
        ))
    }

    @Test func lettersTakeTheFormThatConnects() throws {
        func glyphs(_ text: String, before: Unicode.Scalar? = nil, after: Unicode.Scalar? = nil) throws -> [Int] {
            try Self.shape(text, before: before, after: after).glyphs.map { Int($0.id) }
        }
        #expect(try glyphs("ب") == [Font.beh])
        #expect(try glyphs("ببب") == [Font.behFinal, Font.behMedial, Font.behInitial], "drawn from left to right")
        #expect(try glyphs("اب") == [Font.beh, Font.alef], "ALEF never connects to what follows")
        #expect(try glyphs("ب", after: "ب") == [Font.behInitial], "across a change of format")
        #expect(try glyphs("ب", before: "ب") == [Font.behFinal])
        #expect(try glyphs("ب", before: "\u{200C}", after: " ") == [Font.beh])
        #expect(try glyphs("ب\u{200D}") == [Font.behInitial], "a joiner connects without a letter")
    }

    @Test func aLetterWithThousandsOfMarksIsCutShort() throws {
        #expect(Font.isRegistered)
        let text = "ب" + String(repeating: "\u{64E}", count: 32_000)
        try #require(text.count == 1)
        let style = TextStyle(fontSize: 20, fonts: FontSet(latin: Font.family, complexScript: Font.family))
        let font = OfficeTextFont.resolve(style, theme: .office)
        let run = try #require(font.pieces(of: Array(text), context: TextContext(), language: nil).first?.run)
        #expect(run.word.glyphs.count == TextShaper.longestWord)
        #expect(font.advances(of: text, style: style, fontSize: 20) == font.advances(of: "ب", style: style, fontSize: 20))
    }

    @Test func ligaturesAndMarks() throws {
        #expect(try Self.shape("لا").glyphs.map { Int($0.id) } == [Font.lamAlef])

        let marked = try Self.shape("لَا")
        #expect(marked.glyphs.map { Int($0.id) } == [Font.fatha, Font.lamAlef])
        #expect(marked.clusters == [0..<3], "the ligature stands for both letters and the mark between them")
        let mark = marked.glyphs[0]
        #expect(mark.advance == 0 && mark.x == Font.advances[Font.lamAlef] / 2 - 75 && mark.y == 800)

        let single = try Self.shape("بَ")
        #expect(single.glyphs.map(\.cluster) == [1, 0])
        #expect(single.glyphs[0].x == Font.advances[Font.beh] / 2 - 75)
    }

    @Test func fontsWithoutLayoutTablesKeepTheirLetters() throws {
        let bare = Font.data(replacing: ["GSUB": Data(), "GPOS": Data(), "GDEF": Data()])
        #expect(try Self.shape("ببا", font: bare).glyphs.map { Int($0.id) } == [Font.alef, Font.beh, Font.beh])
    }

    @Test("Damaged layout tables neither crash nor run away", stopsEndlessLoops)
    func damagedTables() throws {
        var seed: UInt64 = 42
        func random(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % limit
        }
        let originals = ["GSUB": Font.substitution, "GPOS": Font.positioning, "GDEF": Font.definitions]
        for _ in 0..<1_500 {
            var changed: [String: Data] = [:]
            for (name, table) in originals {
                var bytes = [UInt8](table)
                for _ in 0..<(1 + random(4)) { bytes[random(bytes.count)] = [0, 1, 0xFF, UInt8(random(256))][random(4)] }
                if random(8) == 0 { bytes.removeLast(random(bytes.count)) }
                changed[name] = Data(bytes)
            }
            for face in SFNTFontFace.parseFaces(from: Font.data(replacing: changed)) {
                let word = TextShaper.shape(
                    Array("لَاببَبلا".unicodeScalars), face: face, script: .arabic, language: nil, before: nil, after: nil
                )
                #expect((word?.glyphs.count ?? 0) <= 9 * 8 + 32)
            }
        }
        // A context that applies itself, and one letter that becomes a thousand, each a thousand again.
        let context = Font.u16([3, 1, 2, 12, 0, 0, 0, 0]) + Font.coverage([Font.beh])
        let growing = Font.u16([1, 8 + 2_002, 1, 8, 1_000] + Array(repeating: Font.beh, count: 1_000)) + Font.coverage([Font.beh])
        for lookup in [Font.lookup(5, context), Font.lookup(2, growing)] {
            let table = Font.layout(features: [("ccmp", [0]), ("calt", [0]), ("liga", [0])], lookups: [lookup])
            let word = try Self.shape(String(repeating: "ب", count: 200), font: Font.data(replacing: ["GSUB": table]))
            #expect(word.glyphs.count <= 200 * 8 + 32)
        }
    }

    @Test(stopsEndlessLoops)
    func textWithoutSpacesIsShapedInParts() throws {
        #expect(Font.isRegistered)
        let style = TextStyle(fonts: FontSet(latin: Font.family, complexScript: Font.family))
        let text = String(repeating: "ب", count: 20_000)
        let advances = OfficeTextFont.resolve(style, theme: .office).advances(of: text, style: style, fontSize: 1_000)
        #expect(advances.count == 20_000)
        #expect(advances.dropFirst().dropLast().allSatisfy { abs($0 - 320) < 0.01 }, "medial everywhere, also where parts meet")
    }

    // MARK: - Pages

    private static func rightToLeft(_ text: String, size: Double = 20) -> WordDocument {
        let format = WordRunFormat(fontName: ShapingTestFont.family, fontSize: size)
        return WordDocument(blocks: [
            .paragraph(WordParagraph(content: [.text(WordRun(text, format: format))], isRightToLeft: true))
        ], pageSetup: .letter)
    }

    @Test func pdfDrawsLinesWhereTheyWereBroken() throws {
        #expect(Font.isRegistered)
        let pdf = try PDFText(Self.rightToLeft(String(repeating: "ببب لا بَبا ", count: 60)).export(.pdf))
        let (left, right) = (pdf.runs.map(\.x).min() ?? 0, pdf.runs.map(\.endX).max() ?? 0)
        #expect(abs(right - 540) < 0.1, "lines start at the right margin")
        #expect(left >= 72 - 0.1 && left < 140, "and are filled up to the left one")
        // The first word ends at the margin: its letters are drawn from left to right, the initial form last.
        let word = pdf.runs.prefix { $0.endX <= 540.01 }.filter { $0.endX > 540 - 0.01 }
        #expect(!word.isEmpty)
    }

    @Test func pdfTextCanBeFoundInReadingOrder() throws {
        #expect(Font.isRegistered)
        let data = try Self.rightToLeft("ببا (لا) لَا").export(.pdf)
        let pdf = try PDFText(data)
        #expect(pdf.content.contains("/ActualText <FEFF0644064E0627>"), "a ligature with a mark in it")
        #expect(pdf.streams.contains { $0.contains("<06440627>") }, "a ligature maps to its letters")
        #expect(pdf.content.contains("/ActualText <FEFF0028>"), "a mirrored bracket is still the one in the text")
        #if canImport(PDFKit)
        let text = try #require(PDFDocument(data: data)?.string)
        #expect(text.contains("ببا") && text.contains("(لا)"), "\(text)")
        #endif
    }

    /// Dictionaries hand out their keys in another order in every process.
    @Test func embeddedFontsComeInTheOrderOfTheirUse() throws {
        let families = (1...6).map { "SwiftOffice Order Test \($0)" }
        for family in families { #expect(OfficeFontRegistry.registerFontData(Font.data(), familyAlias: family)) }
        let runs = families.map { WordInline.text(WordRun("A", format: WordRunFormat(fontName: $0))) }
        let pdf = String(decoding: try WordDocument(blocks: [.paragraph(WordParagraph(content: runs))]).export(.pdf), as: UTF8.self)
        let parts = pdf.components(separatedBy: "/DescendantFonts [ ").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
        #expect(parts.count == 6 && parts == parts.sorted())
    }

    @Test func bracketsAreMirrored() throws {
        #expect(Font.isRegistered)
        let style = TextStyle(fonts: FontSet(latin: Font.family, complexScript: Font.family))
        let font = OfficeTextFont.resolve(style, theme: .office)
        func glyphs(_ context: TextContext) -> [Int] {
            PDFFontEmbedder.chunks(of: "(ب", context: context, language: nil, font: font).flatMap(\.glyphs).map { Int($0.glyphID) }
        }
        #expect(glyphs(TextContext(isRightToLeft: true)) == [Font.beh, Font.close])
        #expect(glyphs(TextContext()) == [Font.open, Font.beh])
    }

    @Test func canvasAndPDFShowTheSameWord() throws {
        #expect(Font.isRegistered)
        let page = try Self.rightToLeft("بببب", size: 60).pages().page(at: 0)
        let canvas = try page.softwareRasterize(scale: 1)
        let pixels = canvas.toRGBABytes()
        var (left, right) = (canvas.width, 0)
        for y in 0..<canvas.height {
            for x in 0..<canvas.width where pixels[(y * canvas.width + x) * 4] < 128 {
                (left, right) = (min(left, x), max(right, x))
            }
        }
        // Initial, two medial and final form, with 20 units beside each at this size.
        let width: Double = 1_350 * 0.06
        let sides: (left: Double, right: Double) = (540 - width + 1.2, 540 - 1.2)
        #expect(abs(Double(left) - sides.left) < 2)
        #expect(abs(Double(right) - sides.right) < 2)
    }

    @Test func svgKeepsTheTextAndItsDirection() throws {
        let svg = String(decoding: try Self.rightToLeft("שלום עולם").pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("שלום עולם") && svg.contains("direction=\"rtl\""))
        #expect(svg.contains("text-anchor=\"middle\""), "browsers disagree about the sides of a line with two directions")
    }

    private static func boxes(_ page: OfficePage) -> [TextBox] {
        page.elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } }
    }

    private static func word(_ body: String, styles: String? = nil) throws -> OfficePage {
        var package = try OPCPackage(data: WordDocument(blocks: []).data())
        let namespace = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
        package.setBinaryPart("/word/document.xml", data: Data("<w:document \(namespace)><w:body>\(body)</w:body></w:document>".utf8))
        if let styles {
            package.setBinaryPart("/word/styles.xml", data: Data("<w:styles \(namespace)>\(styles)</w:styles>".utf8))
        }
        return try WordDocument(data: package.serialize()).pages().page(at: 0)
    }

    @Test func wordFormatsComplexScriptsOnTheirOwn() throws {
        let page = try Self.word("""
        <w:p><w:r><w:rPr><w:b/><w:sz w:val="20"/><w:szCs w:val="40"/></w:rPr><w:t>Aב</w:t></w:r></w:p>\
        <w:p><w:r><w:rPr><w:bCs/><w:sz w:val="20"/><w:szCs w:val="30"/><w:rtl/></w:rPr><w:t>7 ב</w:t></w:r></w:p>
        """)
        let runs = Self.boxes(page).flatMap(\.text.paragraphs).map(\.runs)
        try #require(runs.count == 2 && runs[0].count == 2)
        #expect(runs[0].map(\.style.fontSize) == [10, 20] && runs[0].map { $0.style.isBold == true } == [true, false])
        #expect(runs[1].allSatisfy { $0.style.fontSize == 15 && $0.style.isBold == true })
    }

    @Test func wordParagraphsListsAndTablesAreMirrored() throws {
        let page = try Self.word("""
        <w:p><w:pPr><w:bidi/><w:jc w:val="left"/><w:ind w:left="720"/></w:pPr><w:r><w:t>start</w:t></w:r></w:p>\
        <w:p><w:pPr><w:bidi/><w:jc w:val="right"/></w:pPr><w:r><w:t>end</w:t></w:r></w:p>\
        <w:tbl><w:tblPr><w:bidiVisual/></w:tblPr><w:tblGrid><w:gridCol w:w="2000"/><w:gridCol w:w="2000"/></w:tblGrid>\
        <w:tr><w:tc><w:p><w:r><w:t>first</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>second</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p/>
        """)
        func frame(_ text: String) throws -> OfficeFrame { try #require(Self.boxes(page).first { $0.text.plainText == text }).frame }
        let right = page.size.width.points - 72
        #expect(abs(try frame("start").maxX.points - (right - 36)) < 0.1, "left is where lines start")
        #expect(abs(try frame("end").x.points - 72) < 0.1)
        #expect(try frame("first").x > frame("second").maxX)

        let item = WordParagraph(content: [.text(WordRun("item"))], list: WordListItem(kind: .numbered), isRightToLeft: true)
        let list = try WordDocument(blocks: [.paragraph(item)]).pages().page(at: 0)
        let (marker, text) = (try #require(Self.boxes(list).first), try #require(Self.boxes(list).last))
        #expect(text.text.plainText == "item" && marker.frame.x > text.frame.maxX)
    }

    @Test("Characters are drawn as wide as w:w says", arguments: ["", "<w:rtl/>"])
    func characterScale(direction: String) throws {
        #expect(Font.isRegistered)
        func page(_ scale: String) throws -> OfficePage {
            let fonts = "<w:rFonts w:ascii=\"\(Font.family)\" w:hAnsi=\"\(Font.family)\" w:cs=\"\(Font.family)\"/>"
            let size = "<w:sz w:val=\"40\"/><w:szCs w:val=\"40\"/>"
            return try Self.word("<w:p><w:r><w:rPr>\(fonts)\(scale)\(size)\(direction)</w:rPr><w:t>بببAAA</w:t></w:r></w:p>")
        }
        func inked(_ page: OfficePage) throws -> ClosedRange<Int> {
            let canvas = try page.softwareRasterize(scale: 2)
            let pixels = canvas.toRGBABytes()
            var (left, right) = (canvas.width, 0)
            for index in 0..<(canvas.width * canvas.height) where pixels[index * 4] < 128 {
                (left, right) = (min(left, index % canvas.width), max(right, index % canvas.width))
            }
            return left...right
        }
        let (plain, wide) = (try page(""), try page("<w:w w:val=\"150\"/>"))
        let (width, wideWidth) = (Self.boxes(plain)[0].frame.width.points, Self.boxes(wide)[0].frame.width.points)
        #expect(abs(wideWidth - width * 1.5) < 0.01)
        #expect(abs(Double(try inked(wide).count) - Double(try inked(plain).count) * 1.5) < 4, "drawn as wide as measured")
        #expect(try PDFText(wide.export(.pdf)).content.contains("1.5 0 0 1 72 0 cm"))
    }

    @Test("Justified lines behind a tab end at the margin", arguments: ["", "<w:bidi/>"])
    func justifiedLineBehindATab(direction: String) throws {
        let page = try Self.word("""
        <w:p><w:pPr>\(direction)<w:jc w:val="both"/></w:pPr><w:r><w:tab/>\
        <w:t>\(String(repeating: "some words ", count: 30))</w:t></w:r></w:p>
        """)
        let first = try #require(Self.boxes(page).first).frame
        #expect(first.width.points < 440, "a tab is missing")
        #expect(abs((direction.isEmpty ? first.maxX.points : first.x.points) - (direction.isEmpty ? 540 : 72)) < 0.1)
    }

    @Test func slidesInheritTheirDirection() throws {
        var deck = Presentation()
        deck.slides = [Slide(elements: [.textBox(TextBox(TextBody("שלום"), frame: .pt(x: 0, y: 0, width: 200, height: 50)))])]
        var package = try OPCPackage(data: deck.data())
        let source = String(decoding: try #require(package.partData("/ppt/presentation.xml")), as: UTF8.self)
        let style = "<p:defaultTextStyle><a:lvl1pPr algn=\"r\" rtl=\"1\"/></p:defaultTextStyle>"
        let changed = source.contains("<p:defaultTextStyle>")
            ? source.replacingOccurrences(of: "<p:defaultTextStyle>.*</p:defaultTextStyle>", with: style, options: .regularExpression)
            : source.replacingOccurrences(of: "</p:presentation>", with: style + "</p:presentation>")
        package.setBinaryPart("/ppt/presentation.xml", data: Data(changed.utf8))
        let page = try Presentation(data: package.serialize()).pages().page(at: 0)
        let paragraph = try #require(Self.boxes(page).first?.text.paragraphs.first)
        #expect(paragraph.style.isRightToLeft && paragraph.style.alignment == .trailing)
    }

    // MARK: - Against Core Text

    #if canImport(CoreText)
    /// Words with every kind of joining, ligature and mark, in fonts that come with macOS.
    @Test("Glyphs and their places are the ones of Core Text", arguments: [
        ("Arial.ttf", "محمد السلام عليكم لا إله إلا الله بِسْمِ ٱلرَّحْمَٰنِ لِأَنَّ مُؤَسَّسَةٌ پاکستان ٹھیک می\u{200C}خواهم"),
        ("Times New Roman.ttf", "الأُسْتَاذُ كُتُبٌ وَٱلْحَمْدُ لِلَّهِ שָׁלוֹם בְּרֵאשִׁית יְרוּשָׁלַיִם וְאֵת"),
        ("Tahoma.ttf", "น้ำ กำลัง ที่ ผู้ใหญ่ ป้ำ ฝั่ง ญี่ปุ่น ฐาน ซ้ำ"),
        ("Kohinoor.ttc", "हिन्दी शक्ति कर्म वर्षों शर्तें मूर्ति विद्यार्थी क्षत्रिय ज्ञान श्री राष्ट्र द्वारा"),
        ("KohinoorBangla.ttc", "বাংলা কি কো কৌ কর্ম র্কি ক্রি স্ত্রী বিশ্ববিদ্যালয় রাষ্ট্র শক্তি মূর্তি জ্ঞান র\u{200D}্যাব পর্যন্ত"),
        ("MuktaMahee.ttc", "ਪੰਜਾਬੀ ਕਿ ਸ੍ਰੀ ਪ੍ਰਿੰਸ ਵਿੱਚ ਪੜ੍ਹਿਆ ਗੁਰਮੁਖੀ ਕ੍ਰਿਪਾ ਧਿਆਨ"),
        ("NotoSansOriya.ttc", "ଓଡ଼ିଆ କି କୋ କୌ କୈ କର୍ମ ରାଷ୍ଟ୍ର ପ୍ରାର୍ଥନା ଶକ୍ତି ଶ୍ରୀ ମୂର୍ତ୍ତି କ୍ଷେତ୍ର"),
        ("KohinoorTelugu.ttc", "తెలుగు కి కై కొ కో క్ష స్త్రీ ప్రార్థన రాష్ట్రం శక్తి కర్మ విద్యార్థి స్వాతంత్ర్యం"),
        ("NotoSansKannada.ttc", "ಕನ್ನಡ ಕಿ ಕೀ ಕೇ ಕೋ ಕರ್ಮ ರ್ಕಿ ಕ್ಷೇತ್ರ ಸ್ತ್ರೀ ರಾಷ್ಟ್ರ ಶಕ್ತಿ ವಿದ್ಯಾರ್ಥಿ ಸ್ವಾತಂತ್ರ್ಯ ಧರ್ಮೋ"),
        ("NotoSansMyanmar.ttc", "မြန်မာ ကျောင်း သင်္ဘော ကြောင့် မြို့ အင်္ဂလိပ် ဖြစ်သည် တက္ကသိုလ် ကို ပြောင်း ကြို ဖွဲ့စည်း"),
        ("NotoNastaliq.ttc", "تمام انسان آزاد اور حقوق عزت کے اعتبار سے برابر پیدا ہوئے")
    ])
    func matchesCoreText(file: String, words: String) throws {
        let folders = ["/System/Library/Fonts/Supplemental/", "/System/Library/Fonts/"]
        guard let path = folders.map({ $0 + file }).first(where: FileManager.default.fileExists) else { return }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let face = try #require(SFNTFontFace.parseFaces(from: data).first)
        let descriptors = try #require(CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor])
        let font = CTFontCreateWithFontDescriptor(descriptors[0], CGFloat(face.unitsPerEm), nil)
        for word in words.split(separator: " ").map(String.init) {
            let scalars = Array(word.precomposedStringWithCanonicalMapping.unicodeScalars)
            let script = try #require(ShapingScript(scalars[0].value))
            let shaped = try #require(TextShaper.shape(scalars, face: face, script: script, language: nil, before: nil, after: nil))
            var pen = 0
            let own = shaped.glyphs.map { glyph in
                defer { pen += glyph.advance }
                return PlacedGlyph(id: glyph.id, x: Double(pen + glyph.x), y: Double(glyph.y))
            }
            #expect(PlacedGlyph.areSame(own, Self.coreTextGlyphs(word, font: font), in: face), "\(word) in \(file)")
        }
    }

    private struct PlacedGlyph {
        let id: UInt16
        let x: Double
        let y: Double

        /// Glyphs without a picture do not count, nor does the order of marks.
        static func areSame(_ one: [PlacedGlyph], _ two: [PlacedGlyph], in face: SFNTFontFace) -> Bool {
            func visible(_ glyphs: [PlacedGlyph]) -> [PlacedGlyph] {
                glyphs.filter { face.outlineSegments(for: $0.id)?.isEmpty == false }.sorted { ($0.id, $0.x) < ($1.id, $1.x) }
            }
            let (one, two) = (visible(one), visible(two))
            return one.count == two.count && zip(one, two).allSatisfy { $0.id == $1.id && abs($0.x - $1.x) < 2.5 && abs($0.y - $1.y) < 2.5 }
        }
    }

    private static func coreTextGlyphs(_ word: String, font: CTFont) -> [PlacedGlyph] {
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: attributes))
        return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).flatMap { run in
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var points = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &points)
            return zip(glyphs, points).map { PlacedGlyph(id: $0, x: $1.x, y: $1.y) }
        }
    }
    #endif
}
