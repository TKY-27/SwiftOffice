import Foundation
@testable import SwiftDOCX
import SwiftOfficeCore
import SwiftOfficeRender
import Testing

@Suite("Text around pictures and shapes")
struct WordTextWrappingTests {
    private static let text = String(repeating: "Some words that fill the lines of a page. ", count: 30)
    private static let margins = 72.0
    private static let textWidth = 612 - 2 * margins

    /// A box of text on the page.
    private struct Piece {
        let text: String
        let left: Double
        let right: Double
        let top: Double
        let bottom: Double

        init(_ box: TextBox) {
            text = box.text.plainText
            (left, right) = (box.frame.x.points - margins, box.frame.maxX.points - margins)
            (top, bottom) = (box.frame.y.points - margins, box.frame.maxY.points - margins)
        }
    }

    private static func shape(
        width: Double, height: Double, x: Double, y: Double, wrap: WordWrapMode = .square,
        horizontal: WordHorizontalAnchor = .column, vertical: WordVerticalAnchor = .paragraph
    ) -> WordInline {
        .shape(WordShape(
            width: width, height: height, placement: .floating(horizontalOffset: x, verticalOffset: y, wrap: wrap),
            horizontalAnchor: horizontal, verticalAnchor: vertical
        ))
    }

    private static func pieces(of page: OfficePage) -> [Piece] {
        page.elements.compactMap { if case .textBox(let box) = $0 { Piece(box) } else { nil } }
    }

    private static func pages(_ blocks: [WordBlock]) throws -> [[Piece]] {
        let pages = try WordDocument(blocks: blocks, pageSetup: .letter).pages()
        return try (0..<pages.count).map { pieces(of: try pages.page(at: $0)) }
    }

    private static func pieces(_ object: WordInline, isRightToLeft: Bool = false) throws -> [Piece] {
        let content: [WordInline] = [object, .text(WordRun(isRightToLeft ? String(repeating: "מילים בעברית ", count: 90) : text))]
        return try pages([.paragraph(WordParagraph(content: content, isRightToLeft: isRightToLeft))])[0]
    }

    @Test func linesStandBesideTheObjectAndGoOnBelow() throws {
        let pieces = try Self.pieces(Self.shape(width: 150, height: 60, x: 0, y: 0))
        let (beside, below) = (pieces.filter { $0.top < 60 }, pieces.filter { $0.top >= 60 })
        #expect(beside.count >= 4 && beside.allSatisfy { abs($0.left - 159) < 0.1 }, "9 points beside the object, as Word writes it")
        #expect(below.count >= 2 && below.allSatisfy { abs($0.left) < 0.1 })
        #expect(pieces.map(\.text).joined() == Self.text)
    }

    @Test func linesGoOnBehindAnObjectInTheMiddle() throws {
        let pieces = try Self.pieces(Self.shape(width: 120, height: 50, x: 170, y: 0))
        let first = pieces.filter { $0.top < 10 }
        try #require(first.count == 2)
        #expect(first[0].left == 0 && first[0].right <= 161 && abs(first[1].left - 299) < 0.1)
        #expect(first[0].bottom == first[1].bottom && Self.text.hasPrefix(first[0].text + first[1].text))
        #expect(pieces.map(\.text).joined() == Self.text, "in reading order")
    }

    @Test func rightToLeftLinesStartOnTheRight() throws {
        let first = try Self.pieces(Self.shape(width: 120, height: 50, x: 170, y: 0), isRightToLeft: true).filter { $0.top < 10 }
        try #require(first.count == 2)
        #expect(abs(first[0].right - Self.textWidth) < 0.1 && first[0].left >= 298.9 && first[1].right <= 161.1)
    }

    @Test func noTextInTheNarrowestGaps() throws {
        let pieces = try Self.pieces(Self.shape(width: 446, height: 50, x: 0, y: 0))
        #expect(pieces.allSatisfy { $0.top >= 50 }, "13 points are too little")
        let wide = try Self.pieces(Self.shape(width: 400, height: 50, x: 0, y: 0))
        #expect(wide.contains { $0.top < 50 })
    }

    @Test func topAndBottom() throws {
        let pieces = try Self.pieces(Self.shape(width: 100, height: 40, x: 0, y: 20, wrap: .topAndBottom))
        #expect(pieces[0].top == 0 && pieces[0].bottom <= 20)
        #expect(pieces.dropFirst().allSatisfy { $0.top >= 60 && $0.left == 0 })
    }

    @Test func severalObjects() throws {
        let content: [WordInline] = [
            Self.shape(width: 100, height: 40, x: 0, y: 0),
            Self.shape(width: 100, height: 80, x: Self.textWidth - 100, y: 0),
            .text(WordRun(Self.text))
        ]
        let pieces = try Self.pages([.paragraph(WordParagraph(content: content))])[0]
        for piece in pieces {
            #expect(piece.top >= 40 || piece.left >= 108.9)
            #expect(piece.top >= 80 || piece.right <= Self.textWidth - 108.9)
        }
    }

    @Test func objectsReachAboveTheirParagraph() throws {
        let blocks: [WordBlock] = [
            .paragraph(Self.text),
            .paragraph(WordParagraph(content: [
                Self.shape(width: 150, height: 60, x: 0, y: 0, horizontal: .margin, vertical: .margin), .text(WordRun("Anchor"))
            ]))
        ]
        let pieces = try Self.pages(blocks)[0]
        #expect(pieces.filter { $0.top < 60 }.allSatisfy { $0.left > 158 }, "the paragraph before the anchor goes around it")
        #expect(pieces.contains { $0.top >= 60 && $0.left == 0 })
    }

    @Test func objectsMoveWithTheirParagraphToTheNextPage() throws {
        let filler = (0..<27).map { WordBlock.paragraph("Line \($0)") }
        let content = [Self.shape(width: 150, height: 60, x: 0, y: 0), .text(WordRun(Self.text))]
        let anchored = WordParagraph(content: content, keepsLinesTogether: true)
        let pages = try Self.pages(filler + [.paragraph(anchored)])
        try #require(pages.count == 2)
        #expect(pages[1].filter { $0.top < 60 }.allSatisfy { $0.left > 158 })
        #expect(pages[1].map(\.text).joined() == Self.text)
    }

    @Test func textAboveAnObjectThatLeavesThePageStaysWhereItWas() throws {
        // The object does not fit below the last line. Moved up, it would push its own paragraph to the next page.
        let filler = (0..<40).map { WordBlock.paragraph("Line \($0)") }
        let anchored = WordParagraph(content: [Self.shape(width: 420, height: 300, x: 0, y: 0), .text(WordRun("Anchored paragraph"))])
        let lines = try Self.pages(filler)[0]
        let pages = try Self.pages(filler + [.paragraph(anchored)])
        #expect(pages[0].map(\.top) == lines.map(\.top) && pages[0].allSatisfy { $0.left == 0 })
    }

    @Test func textGoesAroundObjectsInTheHeader() throws {
        let logo = Self.shape(width: 100, height: 150, x: 0, y: 0, horizontal: .margin, vertical: .page)
        let blocks: [WordBlock] = [.paragraph(Self.text), .paragraph(WordParagraph(content: [.pageBreak])), .paragraph(Self.text)]
        let section = WordSection(blocks: blocks, header: [.paragraph(WordParagraph(content: [logo]))])
        let pages = try WordDocument(sections: [section]).pages()
        #expect(pages.count == 2)
        for index in 0..<pages.count {
            let pieces = Self.pieces(of: try pages.page(at: index))
            #expect(pieces.contains { $0.top < 78 } && pieces.contains { $0.top > 78 })
            #expect(pieces.allSatisfy { $0.top < 78 ? $0.left > 108 : $0.left == 0 }, "the object ends 78 points below the margin")
        }
    }

    @Test func picturesAreCutAndTurnedAsInTheFile() throws {
        let image = WordImage(image: ImageAsset(data: WordFixtures.png), width: 100, height: 50)
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph(WordParagraph(content: [.image(image)]))]).data())
        let document = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
            .replacingOccurrences(of: "<a:stretch>", with: "<a:srcRect l=\"25000\" b=\"10000\"/><a:stretch>")
            .replacingOccurrences(of: "<a:xfrm>", with: "<a:xfrm rot=\"5400000\">")
        package.setBinaryPart("/word/document.xml", data: Data(document.utf8))
        let page = try WordDocument(data: package.serialize()).pages().page(at: 0)
        let pictures = page.elements.compactMap { if case .picture(let picture) = $0 { picture } else { nil } }
        #expect(pictures.first?.crop == ImageCrop(leadingPercent: 25, bottomPercent: 10))
        #expect(pictures.first?.rotation == 90)
    }

    @Test func objectsPlacedOnThePageIgnoreTheColumn() throws {
        func left(_ horizontal: WordHorizontalAnchor, column: Int) throws -> Double {
            let object = Self.shape(width: 20, height: 5, x: 30, y: 0, wrap: .inFrontOfText, horizontal: horizontal)
            let breaks: [WordInline] = column == 0 ? [] : [.text(WordRun("One")), .columnBreak]
            let section = WordSection(
                blocks: [.paragraph(WordParagraph(content: breaks + [object, .text(WordRun("Two"))]))], pageSetup: .letter,
                columnCount: 2, columnSpacing: 36
            )
            let page = try WordDocument(sections: [section]).pages().page(at: 0)
            let shapes = page.elements.compactMap { if case .shape(let shape) = $0 { shape } else { nil } }
            return try #require(shapes.first).frame.x.points
        }
        #expect(try [WordHorizontalAnchor.margin, .page].map { try left($0, column: 1) } == [102, 30])
        #expect(try [WordHorizontalAnchor.margin, .page].map { try left($0, column: 0) } == [102, 30])
        #expect(try left(.column, column: 1) == 102 + (Self.textWidth + 36) / 2)
    }

    @Test func objectsBehindAPageBreakStandOnTheNextPage() throws {
        let content: [WordInline] = [
            .text(WordRun("Before")), .pageBreak, Self.shape(width: 100, height: 50, x: 0, y: 0), .text(WordRun("After"))
        ]
        let pages = try Self.pages([.paragraph(WordParagraph(content: content))])
        #expect(pages.map { $0.map(\.text) } == [["Before"], ["After"]])
        #expect(pages[0].first?.left == 0 && (pages[1].first?.left ?? 0) > 108)
        let empty = try Self.pages([.paragraph("Before"), .paragraph(WordParagraph(content: Array(content.dropFirst())))])
        #expect(empty.map { $0.map(\.text) } == [["Before"], ["After"]], "no page between them")
    }

    @Test func cellsHoldTheirObjects() throws {
        let content: [WordInline] = [Self.shape(width: 60, height: 90, x: 0, y: 0), .text(WordRun("Short text"))]
        let cell = WordTableCell(blocks: [.paragraph(WordParagraph(content: content))])
        let table = WordTable(rows: [
            WordTableRow(cells: [cell, WordTableCell("Next")]), WordTableRow(cells: [WordTableCell("Below"), WordTableCell("")])
        ])
        let pieces = try Self.pages([.table(table)])[0]
        #expect((pieces.first { $0.text == "Short text" }?.left ?? 0) > 68)
        #expect((pieces.first { $0.text == "Below" }?.top ?? 0) >= 90)
    }

    @Test func aTightWrapFollowsTheOutline() {
        // A triangle that is widest at the bottom.
        var area = WordWrapArea(left: -10, right: 110, top: 0, bottom: 100)
        area.outline = [.init(x: 50, y: 0), .init(x: 100, y: 100), .init(x: 0, y: 100)]
        area.margins = (10, 10)
        let (upper, lower) = (area.span(from: 0, to: 20), area.span(from: 80, to: 100))
        #expect(upper?.left == 30 && upper?.right == 70)
        #expect(lower?.left == -10 && lower?.right == 110)
        #expect(area.span(from: 100, to: 120) == nil)
        let mirrored = area.mirrored(in: 400).span(from: 0, to: 20)
        #expect(mirrored?.left == 330 && mirrored?.right == 370)
    }

    @Test("The side of the text", arguments: [
        ("left", true, false), ("right", false, true), ("largest", false, true), ("bothSides", true, true)
    ])
    func sides(side: String, hasLeft: Bool, hasRight: Bool) throws {
        let object = Self.shape(width: 100, height: 50, x: 120, y: 0)
        var package = try OPCPackage(data: WordDocument(blocks: [
            .paragraph(WordParagraph(content: [object, .text(WordRun(Self.text))]))
        ]).data())
        let document = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        package.setBinaryPart("/word/document.xml", data: Data(document.replacingOccurrences(of: "bothSides", with: side).utf8))
        let page = try WordDocument(data: package.serialize()).pages().page(at: 0)
        let first = Self.pieces(of: page).filter { $0.top < 10 }
        #expect(first.contains { $0.right <= 112 } == hasLeft && first.contains { $0.left >= 228 } == hasRight)
    }

    @Test("Text of a header stays beside or behind its objects", arguments: [
        (12, WordWrapMode.square, 0.0, 109.0), (15, .square, 109, 109), (12, .topAndBottom, 0, 0), (15, .topAndBottom, 0, 0)
    ])
    func headersMakeWay(mode: Int, wrap: WordWrapMode, headerLeft: Double, bodyLeft: Double) throws {
        // The object reaches from the top of the header to 34 points below the margin.
        let object = Self.shape(width: 100, height: 70, x: 0, y: 0, wrap: wrap)
        let header = WordBlock.paragraph(WordParagraph(content: [object, .text(WordRun("Header"))]))
        let source = WordDocument(sections: [WordSection(blocks: [.paragraph("Body")], pageSetup: .letter, header: [header])])
        var package = try OPCPackage(data: source.data())
        package.addRelationship(from: "/word/document.xml", type: WordFixtures.rels + "settings", target: "settings.xml")
        package.setBinaryPart("/word/settings.xml", data: Data("""
        <w:settings xmlns:w="\(WordFixtures.w)"><w:compat><w:compatSetting w:name="compatibilityMode" \
        w:uri="http://schemas.microsoft.com/office/word" w:val="\(mode)"/></w:compat></w:settings>
        """.utf8))
        let pieces = Self.pieces(of: try WordDocument(data: package.serialize()).pages().page(at: 0))
        let (own, body) = (try #require(pieces.first { $0.text == "Header" }), try #require(pieces.first { $0.text == "Body" }))
        #expect(abs(own.left - headerLeft) < 0.1 && own.top == -36, "in the first line of the header")
        #expect(abs(body.left - bodyLeft) < 0.1 && (wrap == .square) == (body.top < 34), "the page goes around the object anyway")
    }

    @Test func aLineThatIsTooHighGoesBelowAnObject() throws {
        let picture = WordInline.image(WordImage(image: ImageAsset(data: WordFixtures.png), width: 40, height: 39))
        let object = Self.shape(width: 400, height: 30, x: 0, y: 20, wrap: .topAndBottom)
        func after(_ content: [WordInline]) throws -> Double {
            let blocks: [WordBlock] = [.paragraph(WordParagraph(content: content, spacingAfter: 0, lineSpacing: 1)), .paragraph("After")]
            return try #require(try Self.pages(blocks)[0].first { $0.text == "After" }).top
        }
        #expect(try after([object, picture]) == 20 + 30 + 39, "there are only 20 points above the object")
        let line = try after([.text(WordRun("Text"))])
        #expect(try after([object, .text(WordRun("Text"))]) == 50 && line < 20, "a line of text fits")
        let small = WordInline.image(WordImage(image: ImageAsset(data: WordFixtures.png), width: 5, height: 5))
        let low = try after([small])
        #expect(abs(low - line) < 0.01, "a line with a small picture is as high as an empty one")
    }

    @Test func theSpaceBelowAHeaderBelongsToIt() throws {
        func top(after space: Double) throws -> Double {
            let header = WordBlock.paragraph(WordParagraph(content: [.text(WordRun("Header"))], spacingAfter: space))
            let section = WordSection(blocks: [.paragraph("Body")], pageSetup: .letter, header: [header])
            let page = try WordDocument(sections: [section]).pages().page(at: 0)
            let boxes = page.elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } }
            return try #require(boxes.first { $0.text.plainText == "Body" }).frame.y.points
        }
        #expect(try top(after: 0) == 72)
        #expect(try abs(top(after: 100) - top(after: 60) - 40) < 0.01)
    }

    @Test("Text in a line of fixed height", arguments: [(WordLineSpacingRule.exact, 40.0), (.exact, 8), (.atLeast, 40), (.atLeast, 8)])
    func fixedLineHeights(rule: WordLineSpacingRule, height: Double) throws {
        func frame(_ paragraph: WordParagraph) throws -> OfficeFrame {
            let page = try WordDocument(blocks: [.paragraph(paragraph)], pageSetup: .letter).pages().page(at: 0)
            return try #require(page.elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } }.first).frame
        }
        let run = WordRun("Text", format: WordRunFormat(fontSize: 12))
        let plain = try frame(WordParagraph(content: [.text(run)], lineSpacing: 1, lineSpacingRule: .multiple))
        let fixed = try frame(WordParagraph(content: [.text(run)], lineSpacing: height, lineSpacingRule: rule))
        let spare = height - plain.height.points
        let above = rule == .exact ? spare * 0.8 : max(0, spare)
        #expect(abs(fixed.y.points - plain.y.points - above) < 0.01, "as LibreOffice places it")
    }

    @Test func theParagraphOfASectionBreakTakesNoLine() throws {
        let page = "<w:pgSz w:w=\"12240\" w:h=\"15840\"/>"
        let properties = "<w:sectPr><w:type w:val=\"continuous\"/>\(page)</w:sectPr>"
        func paragraph(_ text: String, _ properties: String = "") -> String {
            "<w:p><w:pPr>\(properties)</w:pPr>" + (text.isEmpty ? "" : "<w:r><w:t>\(text)</w:t></w:r>") + "</w:p>"
        }
        func top(_ blocks: String) throws -> Double {
            var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("x")]).data())
            package.setBinaryPart("/word/document.xml", data: Data("""
            <w:document xmlns:w="\(WordFixtures.w)"><w:body>\(blocks)\(paragraph("Next"))\(properties)</w:body></w:document>
            """.utf8))
            let first = try WordDocument(data: package.serialize()).pages().page(at: 0)
            return try #require(Self.pieces(of: first).first { $0.text == "Next" }).top
        }
        let carrier = try top(paragraph("One") + paragraph("", "<w:jc w:val=\"center\"/>" + properties))
        #expect(try carrier == top(paragraph("One", properties)), "as if the paragraph with text had the break")
        #expect(try carrier < top(paragraph("One") + paragraph("") + paragraph("", properties)), "other empty paragraphs stay")
    }
}
