import Foundation
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing

/// Fills, lines and pictures of shapes as files say them.
@Suite("Fills and lines of shapes")
struct ShapeLookTests {
    private static let theme = """
    <a:fmtScheme name="T"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill>\
    <a:gradFill><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"><a:shade val="50000"/></a:schemeClr></a:gs>\
    <a:gs pos="100000"><a:schemeClr val="phClr"/></a:gs></a:gsLst><a:lin ang="5400000" scaled="0"/></a:gradFill>\
    <a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>\
    <a:lnStyleLst><a:ln w="9525"><a:solidFill><a:schemeClr val="phClr"><a:shade val="95000"/><a:satMod val="105000"/></a:schemeClr>\
    </a:solidFill><a:prstDash val="dash"/></a:ln><a:ln w="38100"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>\
    <a:ln w="38100"><a:noFill/></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle>\
    <a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>\
    <a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill>\
    <a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme>
    """

    private static func style(fill: Int = 0, line: Int = 0) -> String {
        let color = "<a:srgbClr val=\"4F81BD\"/>"
        return "<p:style><a:lnRef idx=\"\(line)\">\(color)</a:lnRef><a:fillRef idx=\"\(fill)\">\(color)</a:fillRef>"
            + "<a:effectRef idx=\"0\">\(color)</a:effectRef><a:fontRef idx=\"minor\"/></p:style>"
    }

    /// A shape of 80 by 80 points at (`x`, 0).
    private static func shape(_ properties: String, style: String = "", id: Int = 7, x: Int = 0, attributes: String = "") -> String {
        """
        <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="S\(id)"\(attributes)/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm>\
        <a:off x="\(x * 12_700)" y="0"/><a:ext cx="1016000" cy="1016000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom>\
        \(properties)</p:spPr>\(style)</p:sp>
        """
    }

    private static func deck(_ shapes: String, slide: Slide = Slide()) throws -> Presentation {
        var package = try OPCPackage(data: Presentation(slides: [slide]).data())
        func change(_ part: String, _ change: (String) -> String) throws {
            let old = String(decoding: try #require(package.partData(part)), as: UTF8.self)
            let new = change(old)
            try #require(new != old)
            package.setBinaryPart(part, data: Data(new.utf8))
        }
        try change("/ppt/slides/slide1.xml") { $0.replacingOccurrences(of: "</p:spTree>", with: shapes + "</p:spTree>") }
        try change("/ppt/theme/theme1.xml") {
            guard let start = $0.range(of: "<a:fmtScheme"), let end = $0.range(of: "</a:fmtScheme>") else { return $0 }
            return $0.replacingCharacters(in: start.lowerBound..<end.upperBound, with: theme)
        }
        return try Presentation(data: package.serialize())
    }

    /// Without the background, which has no name.
    private static func shapes(_ deck: Presentation) throws -> [AutoShape] {
        try deck.pages().page(at: 0).elements.compactMap { element in
            if case .shape(let shape) = element, shape.name != nil { shape } else { nil }
        }
    }

    private static func hex(_ color: OfficeColor?) -> String? {
        color.flatMap { Theme.office.resolveColor($0) }.map { rgb in
            [rgb.r, rgb.g, rgb.b].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        }
    }

    /// The colors at points of the slide, drawn without the graphics of the system.
    private static func pixels(_ deck: Presentation, at points: [(Int, Int)]) throws -> [[UInt8]] {
        let image = try JPEGCodec.decodeToRGBA(deck.pages().page(at: 0).softwarePNGData(scale: 1))
        return points.map { x, y in Array(image.rgba[(y * image.width + x) * 4..<(y * image.width + x) * 4 + 3]) }
    }

    // MARK: Colors

    /// The first three are colors that Office itself shows for its blue: line, light table row and darker shade.
    @Test(arguments: [
        ("4472C4", [ColorTransform.shade(50)], "2F528F"), ("4472C4", [.tint(20)], "E9EBF5"),
        ("4472C4", [.luminanceModulation(75)], "2F5597"), ("4F81BD", [.shade(95), .saturationModulation(105)], "4A7EBB"),
        ("4472C4", [.hueModulation(92)], "4497C4"), ("4472C4", [.hueOffset(-60)], "44C496"),
        ("4472C4", [.saturationOffset(-20)], "5D79AB"),
        ("44546A", [.tint(97), .hueModulation(92), .saturationModulation(169), .luminanceModulation(164)], "88ABBB")
    ])
    func colorsChangeAsInOffice(base: String, transforms: [ColorTransform], expected: String) throws {
        #expect(Self.hex(.modified(.hex(base), transforms)) == expected)
        let fill = "<a:solidFill><a:srgbClr val=\"\(base)\">"
            + transforms.map { "<\($0.ooxmlTagName) val=\"\($0.ooxmlThousandthsValue)\"/>" }.joined() + "</a:srgbClr></a:solidFill>"
        #expect(try Self.shapes(Self.deck(Self.shape(fill)))[0].fill == .solid(.modified(.hex(base), transforms)))
    }

    @Test func opacityChanges() {
        let color = OfficeColor.modified(.black, [.alpha(80), .alphaModulation(50), .alphaOffset(10)])
        #expect(abs((Theme.office.resolveColor(color)?.alpha ?? 0) - 0.5) < 0.001)
    }

    /// Swift reads `nan` and `inf` as numbers, and long chains of factors get there by themselves.
    @Test(arguments: ["nan", "inf", "-inf", "1e308", "-1e308", "1e999"])
    func strangeNumbersDoNotStopAnExport(number: String) throws {
        let names = ["tint", "shade", "lumMod", "lumOff", "satMod", "satOff", "hueMod", "hueOff", "alpha", "alphaMod", "alphaOff"]
        let chain = [number, "9e9"].map { String(repeating: "<a:hueMod val=\"\($0)\"/>", count: 50) }.joined()
        let colors = (names.map { "<a:\($0) val=\"\(number)\"/>" } + [chain]).map { "<a:srgbClr val=\"4472C4\">\($0)</a:srgbClr>" }
        let fills = colors.flatMap { color in
            [
                "<a:solidFill>\(color)</a:solidFill>", "<a:pattFill prst=\"pct50\"><a:fgClr>\(color)</a:fgClr></a:pattFill>",
                "<a:gradFill><a:gsLst><a:gs pos=\"\(number)\">\(color)</a:gs><a:gs pos=\"100000\">\(color)</a:gs></a:gsLst>"
                    + "<a:lin ang=\"\(number)\"/></a:gradFill>"
            ]
        }
        let shapes = fills.enumerated().map { index, fill in
            Self.shape(fill + "<a:ln w=\"25400\">\(fill)</a:ln>", id: 40 + index, x: index * 10)
        }.joined()
        let deck = try Self.deck(shapes), page = try deck.pages().page(at: 0)
        for format in [OfficeExportFormat.pdf, .svg, .html, .png(scale: 0.5)] { #expect(try !page.export(format).isEmpty) }
        #expect(try !page.softwarePNGData(scale: 0.5).isEmpty)
    }

    @Test func strangeNumbersOfPicturesDoNotStopAnExport() throws {
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 80, height: 80)
        for number in ["nan", "inf", "-inf", "1e308", "-1e308"] {
            let blip = "<f><blip><alphaModFix amt=\"\(number)\"/></blip><srcRect l=\"\(number)\" t=\"\(number)\"/>"
                + "<stretch><fillRect l=\"\(number)\" b=\"\(number)\"/></stretch></f>"
            let root = try XMLTreeParser.parse(Data(blip.utf8), partName: "f", limits: .standard).root
            let opacity = ShapeReader.parseOpacity(of: try #require(root.firstChild(localName: "blip")))
            #expect((0...100).contains(opacity))
            for percent in [opacity, Double(number) ?? 0] {
                let crop = ShapeReader.parseCrop(of: root), picture = try Self.picture([9, 9, 9])
                let fill = OfficeFillStyle.picture(picture, crop: crop, opacityPercent: percent)
                let page = OfficePage(size: OfficeSize(width: .pt(99), height: .pt(99)), elements: [
                    .shape(AutoShape(.rectangle, frame: frame, fill: fill))
                ])
                for format in [OfficeExportFormat.pdf, .svg, .html, .png(scale: 0.5)] { #expect(try !page.export(format).isEmpty) }
                #expect(try !page.softwarePNGData(scale: 0.5).isEmpty)
            }
        }
    }

    // MARK: Styles of the theme

    @Test func stylesTakeFillsAndLinesOfTheTheme() throws {
        let drawn = try Self.shapes(Self.deck(
            Self.shape("", style: Self.style(fill: 2, line: 1)) + Self.shape("<a:ln/>", style: Self.style(line: 2), id: 8)
                + Self.shape("<a:ln w=\"25400\"><a:prstDash val=\"dot\"/></a:ln>", style: Self.style(line: 1), id: 9)
                + Self.shape("", style: Self.style(fill: 1_002, line: 3), id: 10)
                + Self.shape("<a:noFill/><a:ln><a:noFill/></a:ln>", style: Self.style(fill: 2, line: 1), id: 11)
                + Self.shape("<a:ln w=\"25400\"/>", id: 12)
                + Self.shape("<a:ln><a:gradFill><a:gsLst><a:gs pos=\"0\"><a:srgbClr val=\"FF0000\"/></a:gs>"
                    + "<a:gs pos=\"40000\"><a:srgbClr val=\"00FF00\"/></a:gs></a:gsLst></a:gradFill></a:ln>", id: 13)
        ))
        guard case .linearGradient(let stops, 90) = drawn[0].fill else { return #expect(Bool(false), "no gradient") }
        #expect(stops.map { Self.hex($0.color) } == ["385D8A", "4F81BD"])
        #expect(drawn[0].stroke?.width == .pt(0.75) && drawn[0].stroke?.dash == .dash && Self.hex(drawn[0].stroke?.color) == "4A7EBB")
        #expect(drawn[1].stroke?.width == .pt(3) && Self.hex(drawn[1].stroke?.color) == "4F81BD")
        #expect(drawn[2].stroke?.width == .pt(2) && drawn[2].stroke?.dash == .dot && Self.hex(drawn[2].stroke?.color) == "4A7EBB")
        #expect(Self.hex({ if case .solid(let color) = drawn[3].fill { color } else { nil } }()) == "4F81BD" && drawn[3].stroke == nil)
        #expect(drawn[4].fill == .none && drawn[4].stroke == nil && drawn[5].stroke == nil)
        #expect(Self.hex(drawn[6].stroke?.color) == "00FF00")
    }

    @Test func sheetsUseTheirTheme() throws {
        var book = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S")]).data())
        let main = "http://schemas.openxmlformats.org/drawingml/2006/"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let content = Self.shape("", style: Self.style(fill: 2, line: 2)).replacingOccurrences(of: "p:", with: "xdr:")
        let drawing = "<xdr:wsDr xmlns:xdr=\"\(main)spreadsheetDrawing\" xmlns:a=\"\(main)main\"><xdr:absoluteAnchor>"
            + "<xdr:pos x=\"0\" y=\"0\"/><xdr:ext cx=\"1016000\" cy=\"1016000\"/>"
            + "\(content)<xdr:clientData/></xdr:absoluteAnchor></xdr:wsDr>"
        book.setBinaryPart(
            "/xl/drawings/drawing1.xml", contentType: "application/vnd.openxmlformats-officedocument.drawing+xml",
            data: Data(drawing.utf8)
        )
        let id = book.addRelationship(from: "/xl/worksheets/sheet1.xml", type: office + "/drawing", target: "../drawings/drawing1.xml")
        let sheet = String(decoding: try #require(book.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        book.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data(sheet.replacingOccurrences(
            of: "</worksheet>", with: "<drawing xmlns:r=\"\(office)\" r:id=\"\(id)\"/></worksheet>"
        ).utf8))
        let page = try Workbook(data: book.serialize()).pages(ofSheetAt: 0).page(at: 0)
        let shape = try #require(page.elements.lazy.compactMap { element -> AutoShape? in
            if case .shape(let shape) = element, shape.name == "S7" { shape } else { nil }
        }.first)
        guard case .linearGradient = shape.fill else { return #expect(Bool(false), "no gradient") }
        #expect((shape.stroke?.width.points ?? 0) > 0.4)
    }

    // MARK: Patterns and pictures

    private static let pattern = """
    <a:pattFill prst="lgCheck"><a:fgClr><a:srgbClr val="FF0000"/></a:fgClr><a:bgClr><a:srgbClr val="0000FF"/></a:bgClr></a:pattFill>
    """

    @Test func patternsAreDrawnAndSaved() throws {
        var deck = try Self.deck(Self.shape(Self.pattern))
        #expect(try Self.shapes(deck)[0].fill == .pattern("lgCheck", foreground: .hex("FF0000"), background: .hex("0000FF")))
        // A square has four dots of 0.75 points.
        let colors = try Self.pixels(deck, at: [(1, 1), (4, 1), (1, 4), (4, 4), (7, 1)])
        #expect(colors == [[255, 0, 0], [0, 0, 255], [0, 0, 255], [255, 0, 0], [255, 0, 0]])
        deck.slides[0].elements = [.shape(AutoShape(.rectangle, fill: .pattern("wave", foreground: .hex("00B050"))))]
        let saved = try Presentation(data: deck.data())
        guard case .shape(let shape) = saved.slides[0].elements[0] else { return #expect(Bool(false), "no shape") }
        #expect(shape.fill == .pattern("wave", foreground: .hex("00B050"), background: .white))
    }

    @Test func patternsKeepTheirDotsInAnyArea() throws {
        for (width, height) in [(80.0, 80.0), (3.1, 0.4), (20_000, 20_000)] {
            let fill = OfficeFillStyle.pattern("horz").patternPicture(width: width, height: height, theme: .office)
            guard case .picture(let picture, let crop, 100) = fill else { return #expect(Bool(false), "no picture") }
            let size = try picture.metadata()
            #expect(size.pixelWidth * size.pixelHeight <= 1_100_000 && crop.trailingPercent < 100 && crop.leadingPercent == 0)
        }
        #expect(OfficeFillStyle.pattern("horz").patternPicture(width: 0, height: 9, theme: .office) == .none)
    }

    /// A picture of one color.
    private static func picture(_ color: [UInt8]) throws -> ImageAsset {
        ImageAsset(data: try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: Array(repeating: color + [255], count: 4).flatMap { $0 }))
    }

    @Test func pictureFillsAreTransparent() throws {
        let picture = try Self.picture([0, 0, 0]), fill = OfficeFillStyle.picture(picture, opacityPercent: 40)
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 80, height: 80)
        let slide = Slide(elements: [.shape(AutoShape(.rectangle, frame: frame, fill: fill))], background: .solid(.white))
        let deck = try Presentation(data: Presentation(slides: [slide]).data())
        guard case .picture(let read, .none, 40) = try #require(Self.shapes(deck).first).fill else {
            return #expect(Bool(false), "no picture")
        }
        #expect(read.data == picture.data)
        let gray = try Self.pixels(deck, at: [(40, 40)])[0][0]
        #expect(abs(Int(gray) - 153) <= 1)
        let page = try deck.pages().page(at: 0)
        #expect(try String(decoding: page.export(.svg), as: UTF8.self).contains("opacity=\"0.4\""))
        let direct = try JPEGCodec.decodeToRGBA(page.export(.png(scale: 1)))
        #expect(abs(Int(direct.rgba[(40 * direct.width + 40) * 4]) - 153) <= 2)
    }

    @Test func picturesReachBeyondTheirShape() throws {
        func crop(_ inner: String) throws -> ImageCrop {
            ShapeReader.parseCrop(of: try XMLTreeParser.parse(Data("<f>\(inner)</f>".utf8), partName: "f", limits: .standard).root)
        }
        #expect(try crop("<stretch><fillRect/></stretch>") == .none)
        #expect(try crop("<srcRect l=\"10000\" b=\"20000\"/>") == ImageCrop(leadingPercent: 10, bottomPercent: 20))
        // The picture is twice as wide as the shape and reaches as far beyond its left side as beyond its right one.
        let wide = "<srcRect l=\"20000\"/><stretch><fillRect l=\"-50000\" r=\"-50000\"/></stretch>"
        #expect(try crop(wide) == ImageCrop(leadingPercent: 40, trailingPercent: 20))
    }

    private struct ShapeReader: DrawingMLShapeReader {}

    @Test func aBackgroundIsTransparent() throws {
        let slide = Slide(background: .picture(try Self.picture([0, 0, 0]), opacityPercent: 40))
        let deck = try Presentation(data: Presentation(slides: [slide]).data())
        guard case .picture(_, 40) = deck.slides[0].background else { return #expect(Bool(false), "no picture") }
        #expect(try abs(Int(Self.pixels(deck, at: [(40, 40)])[0][0]) - 153) <= 1)
    }

    @Test func picturesLoseTheirColors() throws {
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 80, height: 80)
        let picture = Picture(try Self.picture([255, 0, 0]), frame: frame, placement: .stretch)
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [.picture(picture)])]).data())
        let slide = String(decoding: try #require(package.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
        let gray = slide.replacingOccurrences(
            of: "(<a:blip [^>]*)/>", with: "$1><a:grayscl/></a:blip>", options: .regularExpression
        )
        try #require(gray != slide)
        package.setBinaryPart("/ppt/slides/slide1.xml", data: Data(gray.utf8))
        let deck = try Presentation(data: package.serialize())
        #expect(try Self.pixels(deck, at: [(40, 40)]) == [[76, 76, 76]])
        guard case .picture(let read) = deck.slides[0].elements[0] else { return #expect(Bool(false), "no picture") }
        #expect(read.image.data == picture.image.data)
    }

    // MARK: Hidden elements

    @Test func hiddenElementsAreNotDrawn() throws {
        let red = "<a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill>", hidden = " hidden=\"1\""
        func group(_ id: Int, _ attributes: String, _ content: String) -> String {
            "<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"\(id)\" name=\"G\"\(attributes)/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>"
                + content + "</p:grpSp>"
        }
        let title = Self.shape(red, id: 30, x: 400, attributes: hidden)
            .replacingOccurrences(of: "<p:nvPr/>", with: "<p:nvPr><p:ph type=\"title\"/></p:nvPr>")
            .replacingOccurrences(
                of: "</p:sp>", with: "<p:txBody><a:bodyPr/><a:p><a:r><a:t>Hidden title</a:t></a:r></a:p></p:txBody></p:sp>"
            )
        let deck = try Self.deck(
            Self.shape(red, id: 20, attributes: hidden) + group(21, hidden, Self.shape(red, id: 22, x: 100))
                + group(23, "", Self.shape(red, id: 24, x: 200, attributes: hidden) + Self.shape(red, id: 25, x: 300)) + title
                // Real files use a number twice. This shape has that of the first one and is not hidden.
                + Self.shape(red, id: 20, x: 500)
        )
        let places = [(40, 40), (140, 40), (240, 40), (340, 40), (440, 40), (540, 40)]
        #expect(try Self.pixels(deck, at: places).map { $0 == [255, 0, 0] } == [false, false, false, true, false, true])
        // Elements that are written anew stay hidden.
        let copy = try Presentation(data: Presentation(slides: [Slide(elements: deck.slides[0].elements)]).data())
        #expect(try Self.pixels(copy, at: places).map { $0 == [255, 0, 0] } == [false, false, false, true, false, true])
        #expect(deck.slides[0].elements.count == 5 && deck.slides[0].title == "Hidden title")
        #expect(try !String(decoding: deck.pages().page(at: 0).export(.svg), as: UTF8.self).contains("Hidden title"))
    }
}
