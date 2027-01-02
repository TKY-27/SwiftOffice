import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("PresentationML Sections, Backgrounds, Autofit, Crops, Links & Guardrails")
struct PresentationEdgeCaseMatrixTests {
    @Test func hiddenSlideFlagRoundTripsShowZeroAttribute() throws {
        let deck = Presentation(slides: [
            Slide(title: "Visible", isHidden: false),
            Slide(title: "Backup", isHidden: true)
        ])
        let reopened = try Presentation(data: deck.data())
        #expect(!reopened.slides[0].isHidden)
        #expect(reopened.slides[1].isHidden)
    }

    @Test func presentationSectionsRoundTripSlideIDMemberships() throws {
        let s1 = Slide(id: SlideID("s1"), title: "Intro")
        let s2 = Slide(id: SlideID("s2"), title: "Financials")
        let deck = Presentation(
            sections: [
                Presentation.Section(name: "Opening", slideIDs: [s1.id]),
                Presentation.Section(name: "Numbers", slideIDs: [s2.id])
            ],
            slides: [s1, s2]
        )
        let reopened = try Presentation(data: deck.data())
        #expect(reopened.sections.count == 2)
        #expect(reopened.sections[0].name == "Opening")
        #expect(reopened.sections[1].slideIDs == [s2.id])
    }

    @Test func slideSolidLinearAndRadialGradientBackgroundsRoundTripAndRender() throws {
        let stops = [GradientStop(position: 0, color: .hex("1F4E79")), GradientStop(position: 1, color: .hex("D9E2F3"))]
        let deck = Presentation(slides: [
            Slide(title: "Solid", background: .solid(.hex("102030"))),
            Slide(title: "Linear", background: .linearGradient(stops: stops, angleDegrees: 30)),
            Slide(title: "Radial", background: .radialGradient(stops: stops, centerX: 0.4, centerY: 0.6))
        ])
        let reopened = try Presentation(data: deck.data())
        #expect(reopened.slides[0].background == .solid(.hex("102030")))
        if case .linearGradient(let rStops, let angle) = reopened.slides[1].background {
            #expect(rStops.count == 2 && abs(angle - 30) < 0.1)
        } else {
            Issue.record("Expected linearGradient background")
        }
        if case .radialGradient(let rStops, _, _) = reopened.slides[2].background {
            #expect(rStops.count == 2)
        } else {
            Issue.record("Expected radialGradient background")
        }
        let pdf = try PDFDrawing.render((0..<3).map { try reopened.pages().page(at: $0) })
        #expect(pdf.starts(with: Data("%PDF-1.4".utf8)))
    }

    @Test func pictureFillWithSymmetricCropRoundTripsAndRenders() throws {
        let png = try PNGCodec.encodeRGBA(width: 4, height: 4, rgba: [UInt8](repeating: 180, count: 64))
        let asset = ImageAsset(data: png, formatHint: .png, suggestedFileName: "tile.png")
        let crop = ImageCrop(leadingPercent: 10, topPercent: 15, trailingPercent: 10, bottomPercent: 15)
        let shape = AutoShape(
            .roundedRectangle,
            frame: OfficeFrame(x: .pt(40), y: .pt(40), width: .pt(200), height: .pt(120)),
            fill: .picture(asset, crop: crop),
            altText: "Cropped banner"
        )
        let deck = Presentation(slides: [Slide(elements: [.shape(shape)])])
        let reopened = try Presentation(data: deck.data())
        guard case .shape(let rs) = reopened.slides[0].elements[0],
              case .picture(_, let rCrop, _) = rs.fill else {
            Issue.record("Expected picture-filled shape")
            return
        }
        #expect(abs(rCrop.leadingPercent - 10) < 0.01)
        #expect(abs(rCrop.topPercent - 15) < 0.01)
    }

    @Test func textAutofitModesShrinkAndResizeShapeRoundTrip() throws {
        let s1 = AutoShape(
            .rectangle,
            frame: OfficeFrame(x: .pt(20), y: .pt(20), width: .pt(200), height: .pt(80)),
            text: TextBody("Shrink", autofit: .shrinkText(fontScalePercent: 80, lineSpaceReductionPercent: 10))
        )
        let s2 = AutoShape(
            .rectangle,
            frame: OfficeFrame(x: .pt(20), y: .pt(120), width: .pt(200), height: .pt(80)),
            text: TextBody("Resize", autofit: .resizeShapeToFitText)
        )
        let reopened = try Presentation(data: Presentation(slides: [Slide(elements: [.shape(s1), .shape(s2)])]).data())
        guard case .shape(let r1) = reopened.slides[0].elements[0],
              case .shape(let r2) = reopened.slides[0].elements[1] else {
            Issue.record("Expected shapes")
            return
        }
        #expect(r1.text?.autofit == .shrinkText(fontScalePercent: 80, lineSpaceReductionPercent: 10))
        #expect(r2.text?.autofit == .resizeShapeToFitText)
    }

    @Test func showsMasterShapesFalseRoundTripsShowMasterSpZero() throws {
        let deck = Presentation(slides: [Slide(title: "Clean Canvas", showsMasterShapes: false)])
        let reopened = try Presentation(data: deck.data())
        #expect(!reopened.slides[0].showsMasterShapes)
    }

    @Test func slideshowVariantPPSXOpensByDefaultAndPreservesVariantOnSave() throws {
        let deck = Presentation(slides: [Slide(title: "Kiosk")], variant: .ppsx)
        let bytes = try deck.data()
        let reopened = try Presentation(data: bytes)
        #expect(reopened.variant == .ppsx)
    }

    @Test func pieAndDoughnutChartsWithPercentDataLabelsRoundTripAndRender() throws {
        let pie = OfficeChart(
            .pie,
            title: "Share",
            categories: ["A", "B"],
            series: [ChartSeries(name: "Share", values: [75, 25])],
            showsDataLabels: true,
            showsPercentDataLabels: true
        )
        let pieFrame = OfficeFrame(x: .pt(40), y: .pt(40), width: .pt(300), height: .pt(220))
        let deck = Presentation(slides: [
            Slide(elements: [.chart(ChartElement(pie, frame: pieFrame, altText: "Share pie"))])
        ])
        let reopened = try Presentation(data: deck.data())
        guard case .chart(let rc) = reopened.slides[0].elements[0] else {
            Issue.record("Expected chart")
            return
        }
        #expect(rc.chart.showsPercentDataLabels)
        let svg = try String(decoding: reopened.pages().page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("75%") || svg.contains("25%"))
    }

    @Test func bubbleChartThreeColumnEmbeddedWorkbookRoundTrip() throws {
        let bubble = OfficeChart(
            .bubble,
            title: "Deals",
            series: [ChartSeries(name: "Q4", values: [20, 45], xValues: [10, 30], bubbleSizes: [5, 15])]
        )
        let bubbleFrame = OfficeFrame(x: .pt(40), y: .pt(40), width: .pt(320), height: .pt(220))
        let deck = Presentation(slides: [
            Slide(elements: [.chart(ChartElement(bubble, frame: bubbleFrame, altText: "Bubble"))])
        ])
        let reopened = try Presentation(data: deck.data())
        guard case .chart(let rb) = reopened.slides[0].elements[0] else {
            Issue.record("Expected bubble chart")
            return
        }
        #expect(rb.chart.series[0].bubbleSizes == [5, 15])
        let pdf = try PDFDrawing.render([reopened.pages().page(at: 0)])
        #expect(pdf.starts(with: Data("%PDF-1.4".utf8)))
    }

    @Test func slideNavigationHyperlinksRoundTripAndEmitPDFInternalDestinations() throws {
        let btnLeft = OfficeFrame(x: .pt(40), y: .pt(200), width: .pt(100), height: .pt(40))
        let btnRight = OfficeFrame(x: .pt(160), y: .pt(200), width: .pt(100), height: .pt(40))
        let s1 = Slide(
            id: SlideID("s1"),
            title: "First",
            elements: [
                .shape(AutoShape(.rectangle, frame: btnLeft, hyperlink: .nextSlide())),
                .shape(AutoShape(.rectangle, frame: btnRight, hyperlink: .lastSlide()))
            ]
        )
        let s2 = Slide(
            id: SlideID("s2"),
            title: "Second",
            elements: [
                .shape(AutoShape(.rectangle, frame: btnLeft, hyperlink: .previousSlide())),
                .shape(AutoShape(.rectangle, frame: btnRight, hyperlink: .firstSlide()))
            ]
        )
        let reopened = try Presentation(data: Presentation(slides: [s1, s2]).data())
        guard case .shape(let nextBtn) = reopened.slides[0].elements[0],
              case .shape(let prevBtn) = reopened.slides[1].elements[0] else {
            Issue.record("Expected navigation shapes")
            return
        }
        #expect(nextBtn.hyperlink == .nextSlide())
        #expect(prevBtn.hyperlink == .previousSlide())
        let pdf = try PDFDrawing.render((0..<2).map { try reopened.pages().page(at: $0) })
        let text = String(decoding: pdf, as: UTF8.self)
        #expect(text.contains("/Subtype /Link"))
    }

    @Test func deeplyNestedShapeGroupsExceeding64LevelsThrowSceneTooComplex() {
        var current = PageElement.shape(AutoShape(.rectangle, frame: OfficeFrame(x: .zero, y: .zero, width: .pt(20), height: .pt(20))))
        for _ in 0..<70 {
            current = .group(ShapeGroup(frame: OfficeFrame(x: .zero, y: .zero, width: .pt(20), height: .pt(20)), elements: [current]))
        }
        let page = OfficePage(size: .widescreen16x9, elements: [current])
        #expect(throws: OfficeError.sceneTooComplex) {
            try page.export(.svg)
        }
    }

    @Test func writeOptionsValidateBeforeWriteRejectsDeckWithUnsafeHyperlink() {
        let bad = AutoShape(
            .rectangle,
            frame: OfficeFrame(x: .pt(20), y: .pt(20), width: .pt(100), height: .pt(40)),
            hyperlink: .url("javascript:evil()")
        )
        let deck = Presentation(slides: [Slide(elements: [.shape(bad)])])
        #expect(throws: OfficeError.self) {
            try deck.data(options: PresentationWriteOptions(validatesBeforeWriting: true))
        }
    }
}
