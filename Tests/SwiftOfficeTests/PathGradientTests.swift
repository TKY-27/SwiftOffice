import Foundation
import SwiftOffice
import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
import Testing

@Suite("Gradients in shapes")
struct PathGradientTests {
    private static let stops = [GradientStop(position: 0, color: .hex("FF0000")), GradientStop(position: 1, color: .hex("0000FF"))]

    private static func read(_ xml: String) throws -> OfficeFillStyle {
        let list = """
        <a:gsLst><a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs><a:gs pos="100000"><a:srgbClr val="0000FF"/></a:gs></a:gsLst>
        """
        let root = try XMLTreeParser.parse(
            Data("<a:gradFill xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">\(list)\(xml)</a:gradFill>".utf8),
            partName: "slide1.xml", limits: .standard
        ).root
        return ChartShapeReader.parseGradientFill(root)
    }

    @Test(arguments: [
        ("<a:path path=\"circle\"><a:fillToRect l=\"50000\" t=\"50000\" r=\"50000\" b=\"50000\"/></a:path>",
         OfficeFillStyle.radialGradient(stops: stops)),
        // PowerPoint writes only two sides for a corner.
        ("<a:path path=\"circle\"><a:fillToRect l=\"100000\" t=\"100000\"/></a:path>",
            .radialGradient(stops: stops, centerX: 1, centerY: 1)),
        ("<a:path path=\"rect\"><a:fillToRect r=\"100000\" b=\"100000\"/></a:path>", .pathGradient(stops: stops, centerX: 0, centerY: 0)),
        ("<a:path path=\"shape\"/>", .pathGradient(stops: stops, path: .shape)),
        ("<a:lin ang=\"2700000\" scaled=\"0\"/>", .linearGradient(stops: stops, angleDegrees: 45))
    ])
    func pathsAreRead(xml: String, expected: OfficeFillStyle) throws {
        #expect(try Self.read(xml) == expected)
    }

    @Test(arguments: [OfficeFillStyle.pathGradient(stops: stops, centerX: 0.25, centerY: 1), .pathGradient(stops: stops, path: .shape)])
    func aSavedSlideKeepsThePath(fill: OfficeFillStyle) throws {
        let shape = AutoShape(.ellipse, frame: .pt(x: 10, y: 20, width: 200, height: 100), fill: fill)
        let slide = Slide(elements: [.shape(shape)], background: .rectangularGradient(stops: Self.stops, centerX: 0, centerY: 1))
        let saved = try Presentation(data: Presentation(slides: [slide]).data()).slides[0]
        guard case .shape(let again)? = saved.elements.first else { Issue.record("no shape"); return }
        #expect(again.fill == fill && saved.background == slide.background)
    }

    /// The color at a point of a shape of 200 by 100 points that stands far from the corner of its page.
    private static func color(_ geometry: PresetGeometry, _ fill: OfficeFillStyle, x: Double, y: Double) throws -> CanvasRGBA {
        let shape = AutoShape(geometry, frame: .pt(x: 300, y: 200, width: 200, height: 100), fill: fill)
        let slide = Slide(elements: [.shape(shape)])
        let data = try Presentation(slides: [slide]).pages().page(at: 0).export(.png(scale: 1))
        let image = try #require(ImageAsset(data: data).decodedForRendering()), start = ((200 + Int(y)) * image.width + 300 + Int(x)) * 4
        return CanvasRGBA(r: image.rgba[start], g: image.rgba[start + 1], b: image.rgba[start + 2], a: image.rgba[start + 3])
    }

    private static func isNear(_ color: CanvasRGBA, red: Double) -> Bool {
        abs(Double(color.r) / 255 - red) < 0.03 && abs(Double(color.b) / 255 - (1 - red)) < 0.03
    }

    @Test func colorsFollowTheFrameOfTheShape() throws {
        let linear = OfficeFillStyle.linearGradient(stops: Self.stops, angleDegrees: 0)
        #expect(try Self.isNear(Self.color(.rectangle, linear, x: 50, y: 50), red: 0.75), "from the edge of the shape, not of the page")
        let down = OfficeFillStyle.linearGradient(stops: Self.stops, angleDegrees: 90)
        #expect(try Self.isNear(Self.color(.rectangle, down, x: 50, y: 25), red: 0.75))

        let rectangles = OfficeFillStyle.pathGradient(stops: Self.stops)
        // All of these are on the same rectangle, halfway from the center.
        for (x, y) in [(50.0, 50.0), (150, 50), (100, 25), (100, 75), (51, 30), (149, 74)] {
            #expect(try Self.isNear(Self.color(.rectangle, rectangles, x: x, y: y), red: 0.5), "\(x), \(y)")
        }
        let corner = OfficeFillStyle.pathGradient(stops: Self.stops, centerX: 0, centerY: 0)
        #expect(try Self.isNear(Self.color(.rectangle, corner, x: 100, y: 10), red: 0.5))
        #expect(try Self.isNear(Self.color(.rectangle, corner, x: 10, y: 50), red: 0.5))
    }

    @Test func colorsCanFollowTheOutline() throws {
        let fill = OfficeFillStyle.pathGradient(stops: Self.stops, path: .shape), slant = 0.5.squareRoot() / 2
        for (x, y) in [(50.0, 50.0), (100, 75), (100 + 100 * slant, 50 + 50 * slant)] {
            #expect(try Self.isNear(Self.color(.ellipse, fill, x: x, y: y), red: 0.5), "\(x), \(y)")
        }
        let rectangles = try Self.color(.ellipse, .pathGradient(stops: Self.stops), x: 100 + 100 * slant, y: 50 + 50 * slant)
        #expect(Self.isNear(rectangles, red: 0.646))
    }

    /// The same picture goes into every format.
    @Test func allFormatsDrawThem() throws {
        let fill = OfficeFillStyle.pathGradient(stops: Self.stops, path: .shape)
        let slide = Slide(elements: [.shape(AutoShape(.ellipse, frame: .pt(x: 0, y: 0, width: 50, height: 50), fill: fill))])
        let page = try Presentation(slides: [slide]).pages().page(at: 0)
        #expect(String(decoding: try page.export(.svg), as: UTF8.self).contains("data:image/png;base64,"))
        #expect(try page.export(.pdf).range(of: Data("/Subtype /Image".utf8)) != nil)
        let circles = AutoShape(.ellipse, frame: .pt(x: 0, y: 0, width: 50, height: 50), fill: .radialGradient(stops: Self.stops))
        let other = try Presentation(slides: [Slide(elements: [.shape(circles)])]).pages().page(at: 0)
        #expect(String(decoding: try other.export(.svg), as: UTF8.self).contains("<radialGradient"))
        #expect(try other.export(.pdf).range(of: Data("/ShadingType 3".utf8)) != nil)
    }

    @Test func shapesWithoutAnAreaAreHarmless() {
        let fill = OfficeFillStyle.pathGradient(stops: Self.stops, path: .shape)
        #expect(fill.patternPicture(width: 0, height: 10, theme: .office) == .none)
        #expect(fill.patternPicture(width: 10, height: 10, outline: CanvasPath(), theme: .office) != .none, "the frame stands for it")
        #expect(OfficeFillStyle.pathGradient(stops: []).patternPicture(width: 10, height: 10, theme: .office) == .none)
    }
}
