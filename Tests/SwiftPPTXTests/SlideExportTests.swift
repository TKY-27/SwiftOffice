import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import Testing
#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

@Suite("Offline slide export")
struct OfficeExportTests {
    private func imported() throws -> Presentation {
        let deck = Presentation(slides: [
            Slide(title: "東京 & <script>alert(1)</script>", elements: [
                .shape(AutoShape(.rectangle, frame: .pt(x: 0, y: 0, width: 120, height: 30),
                                 fill: .solid(.rgb(255, 0, 0))))
            ], background: .solid(.rgb(0, 0, 255)), notes: "private note"),
            Slide(title: "Second page", background: .solid(.rgb(0, 255, 0)), isHidden: true)
        ])
        return try Presentation(data: deck.data())
    }

    @Test func documentAndSingleSlide() throws {
        let deck = try imported()
        let html = String(decoding: try deck.export(.html), as: UTF8.self)
        #expect(html.components(separatedBy: "<svg ").count == 3)
        #expect(html.contains("東京"))
        #expect(!html.contains("<script>"))
        #expect(!html.contains("private note"))
        let svg = try deck.page(at: 1).export(.svg)
        let root = try XMLTreeParser.parse(svg).root
        #expect(root[attribute: "viewBox"] == "0 0 960 540")
        #expect(String(decoding: svg, as: UTF8.self).contains("Second page"))
        let json = try deck.slides[1].jsonData()
        let restored = try JSONDecoder().decode(Slide.self, from: json)
        #expect(restored.isHidden)
        #expect(restored.title == "Second page")
        let md = deck.markdown()
        #expect(md.contains("東京") && md.contains("Second page"))
        #expect(!md.contains("private note"))
        let text = deck.slides[0].plainText(options: .everything)
        #expect(text.contains("private note") && !text.contains("Second page"))
    }

    @Test func batchAndErrors() throws {
        let deck = try imported()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try deck.exportPages(.svg, to: dir)
        #expect(urls.map(\.lastPathComponent) == ["slide-0001.svg", "slide-0002.svg"])
        let second = try String(contentsOf: urls[1], encoding: .utf8)
        #expect(second.contains("Second page") && !second.contains("東京"))
        try Data("keep".utf8).write(to: urls[0])
        #expect(throws: OfficeError.self) { try deck.exportPages(.svg, to: dir) }
        #expect(try Data(contentsOf: urls[0]) == Data("keep".utf8))
        #expect(throws: OfficeError.singlePageRequired) { try deck.export(.svg) }
        #expect(throws: OfficeError.pageOutOfRange(-1)) { try deck.page(at: -1).export(.html) }
        #expect(throws: OfficeError.emptyDocument) { try Presentation().export(.pdf) }
    }

    @Test func tableAndChartContent() throws {
        let table = SlideTable(headers: ["City", "Sales"], rows: [["Kyoto", "72"]])
        let chart = OfficeChart(.columnClustered, title: "Forecast", categories: ["May", "June"],
                               series: [ChartSeries(name: "Visits", values: [-1, 3])])
        let slide = Slide(elements: [
            .table(SlideTableElement(table, frame: .pt(x: 10, y: 40, width: 300, height: 120))),
            .chart(ChartElement(chart, frame: .pt(x: 320, y: 40, width: 600, height: 400)))
        ])
        let data = try Presentation(slides: [slide]).data()
        let deck = try Presentation(data: data)
        let svg = String(decoding: try deck.export(.svg), as: UTF8.self)
        #expect(svg.contains("Kyoto"))
        #expect(svg.contains("Forecast"))
        #expect(svg.contains("June"))
    }

    @Test func sparseGridLimit() throws {
        let table = SlideTable(columnWidths: Array(repeating: .pt(2), count: 200),
                               rows: Array(repeating: SlideTableRow(cells: ["Cell"]), count: 200))
        let deck = Presentation(slides: [Slide(elements: [.table(SlideTableElement(table))])])
        #expect(throws: OfficeError.sceneTooComplex) { try deck.export(.svg) }
    }

    #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
    private func sample(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel
    }

    @Test func doughnutKeepsBackgroundAndSliceDirection() throws {
        let chart = OfficeChart(.doughnut, categories: ["A", "B"],
            series: [ChartSeries(name: "Mix", values: [1, 3], color: .rgb(255, 0, 0))],
            legendPosition: .none)
        let slide = Slide(elements: [
            .chart(ChartElement(chart, frame: .pt(x: 0, y: 0, width: 400, height: 400)))
        ], background: .solid(.rgb(0, 0, 255)))
        let image = try Presentation(slides: [slide]).page(at: 0).render(scale: 1)
        let center = try sample(image, x: 200, y: 200)
        let first = try sample(image, x: 290, y: 110)
        #expect(center[2] > 240 && center[0] < 10)
        #expect(first[0] > 240 && first[2] < 10)
    }

    @Test func embeddedPicture() throws {
        let source = Presentation(slideSize: .pt(width: 20, height: 20),
                                  slides: [Slide(background: .solid(.rgb(0, 255, 0)))])
        let picture = Picture(ImageAsset(data: try source.export(.png())),
                              frame: .pt(x: 100, y: 60, width: 40, height: 40))
        let deck = try Presentation(data: Presentation(slides: [Slide(elements: [.picture(picture)])]).data())
        let image = try deck.page(at: 0).render(scale: 1)
        let pixel = try sample(image, x: 120, y: 80)
        #expect(pixel[1] > 240 && pixel[0] < 10)
        let svg = String(decoding: try deck.export(.svg), as: UTF8.self)
        #expect(svg.contains("data:image/png;base64,"))
    }

    @Test func imageFormatsAndOrientation() throws {
        let deck = try imported()
        for (format, type) in [(OfficeExportFormat.png(scale: 1), "public.png"),
                               (.jpeg(scale: 1, quality: 0.95), "public.jpeg")] {
            let data = try deck.page(at: 0).export(format)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == type)
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 960 && image.height == 540)
            // An asymmetric fixture catches an inverted or missing graphics transform.
            for (y, channel) in [(10, 0), (520, 2)] {
                let pixel = try sample(image, x: 10, y: y)
                #expect(pixel[channel] > 220 && pixel[1] < 30)
            }
        }
        let thumb = try deck.thumbnail(at: 1)
        #expect(thumb.width == 320 && thumb.height == 180)
        #expect(throws: OfficeError.invalidImageSize) { try deck.page(at: 0).render(scale: .infinity) }
        #expect(throws: OfficeError.invalidQuality) { try deck.page(at: 0).export(.jpeg(quality: -1)) }
    }
    #endif

    @Test func pdfPages() throws {
        let deck = try imported()
        for (index, count) in [(nil as Int?, 2), (1, 1)] {
            let bytes = try index.map { try deck.page(at: $0).export(.pdf) } ?? deck.export(.pdf)
            #expect(bytes.starts(with: Data("%PDF-1.".utf8)))
            #if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
            let provider = try #require(CGDataProvider(data: bytes as CFData))
            let pdf = try #require(CGPDFDocument(provider))
            #expect(pdf.numberOfPages == count)
            let page = try #require(pdf.page(at: count))
            #expect(page.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 960, height: 540))
            #else
            let latin1 = String(bytes.map { Character(UnicodeScalar($0)) })
            #expect(latin1.contains("/Count \(count)"))
            #expect(latin1.contains("/MediaBox [0 0 960 540]"))
            #endif
        }
    }
}

@Suite("The layout of slides that name none")
struct DefaultSlideLayoutTests {
    @Test func followsWhatTheSlideHas() throws {
        let box = PageElement.textBox(TextBox("Text", frame: .pt(x: 10, y: 10, width: 100, height: 20)))
        let slides = [
            Slide(title: "Title", subtitle: "Subtitle"), Slide(title: "Title"), Slide(title: "Title", subtitle: "Sub", elements: [box]),
            Slide(elements: [box]), Slide(title: "Title") { TextBox("Text") }, Slide(layout: .blank, title: "Title", subtitle: "Subtitle")
        ]
        #expect(slides.map(\.layout) == [.titleSlide, .titleOnly, .titleOnly, .blank, .titleOnly, .blank])

        let saved = try OPCPackage(data: Presentation(slides: [slides[0]]).data())
        let layout = try #require(saved.relationships(for: "/ppt/slides/slide1.xml").first { $0.type.hasSuffix("/slideLayout") })
        #expect(layout.target.hasSuffix("slideLayout1.xml"), "PowerPoint knows it as a title slide")
        let slide = String(decoding: try #require(saved.partData("/ppt/slides/slide1.xml")), as: UTF8.self)
        #expect(slide.contains("type=\"ctrTitle\"") && slide.contains("type=\"subTitle\""))
    }
}
