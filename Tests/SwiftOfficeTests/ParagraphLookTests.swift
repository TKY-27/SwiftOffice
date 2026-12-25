import Foundation
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Spacing, margins and bullets of paragraphs as slides say them, in both layouts: the one for PDF and SVG and that of CoreText.
@Suite("Spacing and bullets of slides")
struct ParagraphLookTests {
    private static let letter = "<a:r><a:rPr lang=\"en-US\" sz=\"2000\"/><a:t>Ag</a:t></a:r>"
    private static let lineBreak = "<a:br><a:rPr lang=\"en-US\" sz=\"2000\"/></a:br>"

    /// A slide with one text box of 300 by 300 points without insets.
    private static func deck(_ paragraphs: String, body: String = "", list: String = "") throws -> Presentation {
        var package = try OPCPackage(data: Presentation(slides: [Slide()]).data())
        let shape = """
        <p:sp><p:nvSpPr><p:cNvPr id="7" name="S"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/>\
        <a:ext cx="3810000" cy="3810000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>\
        <p:txBody><a:bodyPr lIns="0" tIns="0" rIns="0" bIns="0"\(body)/><a:lstStyle>\(list)</a:lstStyle>\(paragraphs)</p:txBody></p:sp>
        """
        let slide = String(decoding: try #require(package.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
        let changed = slide.replacingOccurrences(of: "</p:spTree>", with: shape + "</p:spTree>")
        package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(changed.utf8))
        return try Presentation(data: package.serialize())
    }

    private static func paragraph(_ properties: String, attributes: String = "", _ content: String = letter) -> String {
        "<a:p><a:pPr\(attributes)>\(properties)</a:pPr>\(content)</a:p>"
    }

    private static func lines(_ deck: Presentation) throws -> [KinsokuLaidOutLine] {
        let page = try deck.pages().page(at: 0)
        let body = page.elements.lazy.compactMap { if case .textBox(let box) = $0 { box.text } else { nil } }.first
        return KinsokuTextLayout.layoutLines(body: try #require(body), columnWidthPoints: 300, theme: page.theme)
    }

    @Test(arguments: [
        ("", 24.0), ("<a:lnSpc><a:spcPct val=\"100000\"/></a:lnSpc>", 24), ("<a:lnSpc><a:spcPct val=\"90000\"/></a:lnSpc>", 21.6),
        ("<a:lnSpc><a:spcPts val=\"3300\"/></a:lnSpc>", 33)
    ])
    func linesHaveTheirHeight(spacing: String, height: Double) throws {
        let lines = try Self.lines(Self.deck(Self.paragraph(spacing, Self.letter + Self.lineBreak + Self.letter)))
        #expect(lines.count == 2 && lines.allSatisfy { abs($0.lineHeightPoints - height) < 0.01 })
    }

    /// As measured in PowerPoint: a percentage counts from 1.2 times the size, and the ends of a text have no space.
    @Test func paragraphsHaveSpaceBetweenThem() throws {
        let spaced = Self.paragraph("<a:spcBef><a:spcPct val=\"50000\"/></a:spcBef><a:spcAft><a:spcPct val=\"25000\"/></a:spcAft>")
        let lines = try Self.lines(Self.deck(spaced + spaced))
        #expect(lines.map(\.spacingBefore) == [0, 12] && lines.map(\.spacingAfter) == [6, 0])
        let ends = try Self.lines(Self.deck(spaced + spaced, body: " spcFirstLastPara=\"1\""))
        #expect(ends.map(\.spacingBefore) == [12, 12] && ends.map(\.spacingAfter) == [6, 6])
        let list = "<a:lvl1pPr><a:lnSpc><a:spcPts val=\"4000\"/></a:lnSpc><a:spcBef><a:spcPts val=\"700\"/></a:spcBef></a:lvl1pPr>"
        let own = Self.paragraph("<a:lnSpc><a:spcPct val=\"100000\"/></a:lnSpc>")
        let inherited = try Self.lines(Self.deck(Self.paragraph("") + own, list: list))
        #expect(inherited.map(\.lineHeightPoints) == [40, 24] && inherited[1].spacingBefore == 7)
    }

    @Test func bulletsHaveTheirPlaceAndLook() throws {
        let look = "<a:buClr><a:srgbClr val=\"FF0000\"/></a:buClr><a:buSzPct val=\"45000\"/><a:buChar char=\"•\"/>"
        let hanging = try Self.lines(Self.deck(Self.paragraph(look, attributes: " marL=\"360000\" indent=\"-360000\"")))[0]
        let bullet = try #require(hanging.bullet.first)
        #expect(bullet.style.color == .hex("FF0000") && bullet.fontSize == 9 && hanging.bulletOffsetPoints == 0)
        #expect(abs(hanging.indentPoints - 28.346) < 0.01)
        // Without room before the margin, text follows directly behind the bullet.
        let tight = try Self.lines(Self.deck(Self.paragraph(look, attributes: " marL=\"254000\" indent=\"127000\"")))[0]
        #expect(tight.bulletOffsetPoints == 20 && tight.indentPoints == max(30, 20 + tight.bullet[0].widthPoints))
        let close = try Self.lines(Self.deck(Self.paragraph(look, attributes: " marL=\"254000\"")))[0]
        #expect(close.bulletOffsetPoints == 20 && abs(close.indentPoints - 20 - close.bullet[0].widthPoints) < 0.01)
        let right = try Self.lines(Self.deck(Self.paragraph(look, attributes: " marL=\"254000\" indent=\"-254000\" algn=\"r\"")))[0]
        #expect(abs(right.bulletStartPoints - (300 - 20 - right.textWidthPoints)) < 0.01)
        let list = "<a:lvl1pPr marL=\"508000\" indent=\"-254000\"><a:buClr><a:srgbClr val=\"00B050\"/></a:buClr><a:buSzPts val=\"1200\"/>"
            + "<a:buChar char=\"–\"/></a:lvl1pPr>"
        let inherited = try Self.lines(Self.deck(Self.paragraph("<a:buClrTx/>") + Self.paragraph(""), list: list))
        #expect(inherited.map(\.indentPoints) == [40, 40] && inherited.map(\.bulletOffsetPoints) == [20, 20])
        #expect(inherited.map(\.bullet[0].fontSize) == [12, 12] && inherited[0].bullet[0].style.color != .hex("00B050"))
        #expect(inherited[1].bullet[0].style.color == .hex("00B050"))
    }

    /// In PowerPoint, the first line of 16 points ends 21.6 points below the top with 150 %, and 17.6 with 24 points.
    @Test func higherLinesHaveTheirTextFurtherDown() throws {
        for (spacing, baseline) in [("Pct val=\"150000\"", 27.6), ("Pts val=\"3000\"", 23.1), ("Pct val=\"100000\"", 18.6)] {
            let line = try Self.lines(Self.deck(Self.paragraph("<a:lnSpc><a:spc\(spacing)/></a:lnSpc>")))[0]
            #expect(abs(line.baselinePoints - baseline) < 0.01)
        }
    }

    /// A placeholder on a colored shape has the text color of the shape, not that of the master.
    @Test func placeholdersTakeTheColorOfTheirShape() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(layout: .titleOnly, title: "T")]).data())
        let slide = String(decoding: try #require(package.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
        let color = "<a:schemeClr val=\"accent2\"/>"
        let style = "<p:style><a:lnRef idx=\"0\">\(color)</a:lnRef><a:fillRef idx=\"0\">\(color)</a:fillRef>"
            + "<a:effectRef idx=\"0\">\(color)</a:effectRef><a:fontRef idx=\"minor\">\(color)</a:fontRef></p:style>"
        let end = try #require(slide.range(of: "<p:txBody>"))
        package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(slide.replacingCharacters(in: end, with: style + "<p:txBody>").utf8))
        let page = try Presentation(data: package.serialize()).pages().page(at: 0)
        let boxes = page.elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } }
        #expect(boxes.first?.text.paragraphs[0].runs[0].style.color == .scheme(.accent2))
    }

    @Test func onlyTheFirstLineIsIndented() throws {
        let words = "<a:r><a:rPr lang=\"en-US\" sz=\"2000\"/><a:t>\(String(repeating: "word ", count: 30))</a:t></a:r>"
        let lines = try Self.lines(Self.deck(Self.paragraph("", attributes: " marL=\"254000\" indent=\"1270000\"", words)))
        #expect(lines.count > 2 && lines[0].indentPoints == 120 && lines.dropFirst().allSatisfy { $0.indentPoints == 20 })
        #expect(lines[0].availableWidthPoints == 180 && lines[1].availableWidthPoints == 280)
        #expect(lines.allSatisfy { $0.textWidthPoints <= $0.availableWidthPoints })
        let turned = try Self.lines(Self.deck(Self.paragraph("", attributes: " marL=\"254000\" indent=\"1270000\" rtl=\"1\"", words)))
        #expect(turned[0].indentPoints == 0 && turned[0].availableWidthPoints == 180)
    }

    @Test func aNewBulletGetsItsUsualPlace() throws {
        var deck = try Self.deck(Self.paragraph("<a:buNone/>", attributes: " marL=\"0\" indent=\"0\""))
        guard case .textBox(var box) = try #require(deck.slides[0].elements.last) else { return }
        box.text.paragraphs[0].style.bullet = .disc
        deck.slides[0].elements[deck.slides[0].elements.count - 1] = .textBox(box)
        let edited = try Self.lines(deck)[0], saved = try Self.lines(Presentation(data: deck.data()))[0]
        #expect(edited.indentPoints == 18 && edited.bulletOffsetPoints == 0)
        #expect(saved.indentPoints == edited.indentPoints && saved.bulletOffsetPoints == edited.bulletOffsetPoints)
    }

    #if canImport(CoreGraphics)
    /// The first row with ink of each line and the first column with ink, in points, as CoreText draws them.
    private static func ink(_ deck: Presentation) throws -> (rows: [Int], column: Int) {
        let image = try deck.page(at: 0).render(scale: 1)
        let (width, height) = (300, 300)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: height - image.height, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func isDark(_ x: Int, _ y: Int) -> Bool { pixels[y * width + x] < 128 }
        let rows = (0..<height).filter { y in (0..<width).contains { isDark($0, y) } }
        let column = (0..<width).first { x in (0..<height).contains { isDark(x, $0) } }
        return (rows.filter { !rows.contains($0 - 1) }, try #require(column))
    }

    @Test func picturesHaveTheSameSpacing() throws {
        let two = Self.letter + Self.lineBreak + Self.letter
        func gap(_ paragraphs: String) throws -> Int {
            let rows = try Self.ink(Self.deck(paragraphs)).rows
            try #require(rows.count == 2)
            return rows[1] - rows[0]
        }
        #expect(try abs(gap(Self.paragraph("<a:lnSpc><a:spcPts val=\"3300\"/></a:lnSpc>", two)) - 33) <= 1)
        #expect(try abs(gap(Self.paragraph("<a:lnSpc><a:spcPct val=\"150000\"/></a:lnSpc>", two)) - 36) <= 1)
        let spaced = Self.paragraph("<a:spcBef><a:spcPct val=\"50000\"/></a:spcBef>")
        #expect(try abs(gap(spaced + spaced) - 36) <= 1)
        let plain = try Self.ink(Self.deck(Self.paragraph(""))).column
        #expect(try abs(Self.ink(Self.deck(Self.paragraph("", attributes: " marL=\"508000\""))).column - plain - 40) <= 1)
    }
    #endif

    // MARK: Cells

    private static func box(_ angle: Int, _ alignment: CellStyle.Alignment? = nil, height: Double? = 90) throws -> TextBox {
        var sheet = Worksheet(name: "S")
        try sheet.set(Cell(.text("Heading of a column"), style: CellStyle(alignment: alignment, textRotation: angle)), at: "B2")
        if let height { sheet.rowHeights[2] = height }
        let page = try Workbook(sheets: [sheet]).pages(ofSheetAt: 0).page(at: 0)
        return try #require(page.elements.lazy.compactMap { element -> TextBox? in
            if case .textBox(let box) = element, !box.text.plainText.isEmpty { box } else { nil }
        }.first)
    }

    @Test func cellsTurnTheirText() throws {
        #expect(try Self.box(90).text.direction == .rotate270 && Self.box(-90).text.direction == .rotate90)
        #expect(try Self.box(0).rotation == 0 && Self.box(255).text.direction == .stacked)
        let up = try Self.box(45), down = try Self.box(-30)
        #expect(up.rotation == -45 && down.rotation == 30 && up.text.direction == .horizontal)
        // The turned text stands on the bottom of its cell and starts at its left side.
        let cell = try Self.box(90).frame, half = (up.frame.width.points + up.frame.height.points) / 2 * 0.5.squareRoot()
        #expect(abs(up.frame.midY.points + half - cell.maxY.points) < 0.1)
        #expect(up.frame.midX.points - half > cell.x.points && up.frame.midX.points - half < cell.x.points + 3)
        #expect(try abs((Self.box(45, .center).frame.midX - cell.midX).points) < 0.1)
        // A row without a height of its own grows with it.
        let grown = try Self.box(90, height: nil).frame.height.points
        #expect(abs(grown - up.frame.width.points) < 2)
        #expect(try abs(Self.box(255, height: nil).frame.height.points - 19 * 15) < 1)
        // Without an alignment, falling text ends at the right side, and upright text stands on its bottom.
        #expect(try Self.box(-30).text.paragraphs[0].style.alignment == .trailing && Self.box(90).text.verticalAnchor == .bottom)
        #expect(try Self.box(90, .leading).text.verticalAnchor == .top && Self.box(-90, .leading).text.verticalAnchor == .bottom)
        #expect(try Self.box(45, height: nil).frame.midY.points - half >= cell.y.points)
    }
}
