import Foundation
import Testing
@testable import SwiftPPTX

@Suite("Security Controls, Validation Diagnostics, Accessibility, and Atomic I/O")
struct SecurityAndValidationTests {

    @Test("Validator detects unsafe URI schemes, unresolved slide links, duplicate IDs, and bad table spans")
    func securityAndStructuralValidation() {
        let dupID: SlideID = "dup-id"

        let badTable = SlideTable(
            columnWidths: [.inches(3), .inches(3)],
            rows: [
                SlideTableRow(cells: [
                    SlideTableCell("OverWide", columnSpan: 3)
                ])
            ]
        )

        let s1 = Slide(
            id: dupID,
            layout: .titleOnly,
            title: "Security Check"
        ) {
            TextBox(
                TextBody(paragraphs: [
                    TextParagraph("XSS Link", hyperlink: .url("javascript:alert(1)")),
                    TextParagraph("Broken Internal", hyperlink: .slide("non-existent-slide"))
                ]),
                frame: .inches(x: 1, y: 2, width: 5, height: 1)
            )
            SlideTableElement(badTable, frame: .inches(x: 1, y: 3.5, width: 6, height: 1))
        }
        let s2 = Slide(id: dupID, layout: .blank)

        let deck = Presentation(slides: [s1, s2])
        let report = deck.validate()

        #expect(report.hasErrors)
        let codes = Set(report.issues.map(\.code))
        #expect(codes.contains("PPTX_MODEL_DUPLICATE_SLIDE_ID"))
        #expect(codes.contains("PPTX_UNSAFE_HYPERLINK"))
        #expect(codes.contains("PPTX_LINK_UNRESOLVED_SLIDE"))
        #expect(codes.contains("PPTX_TABLE_GRID_INVALID"))
    }

    @Test("Validation reports a cell that covers more than the table, up to the largest number", arguments: [
        (Int.max, 1), (1, Int.max), (3, 1), (1, 2)
    ])
    func cellSpansBeyondTheTable(columns: Int, rows: Int) {
        let row = SlideTableRow(cells: [SlideTableCell("A"), SlideTableCell("B", columnSpan: columns, rowSpan: rows)])
        let table = SlideTable(columnWidths: [.pt(50), .pt(50), .pt(50)], rows: [row])
        let slide = Slide(layout: .blank) { SlideTableElement(table, frame: .inches(x: 1, y: 1, width: 3, height: 1)) }
        #expect(Presentation(slides: [slide]).validate().issues.contains { $0.code == "PPTX_TABLE_GRID_INVALID" })
    }

    @Test("Validator surfaces WCAG 2.1 low-contrast and missing alt-text accessibility warnings")
    func accessibilityDiagnostics() {
        let lowContrastText = TextBody(
            "Barely readable light gray on white",
            style: TextStyle(fontSize: 14, color: .hex("E2E8F0"))
        )
        let tinyPNG = ImageAsset(data: Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]))

        let deck = Presentation {
            Slide(layout: .titleOnly, title: nil, background: .solid(.white)) {
                TextBox(lowContrastText, frame: .inches(x: 1, y: 2, width: 6, height: 1), fill: .solid(.white))
                Picture(tinyPNG, frame: .inches(x: 1, y: 3.5, width: 2, height: 2), altText: nil, isDecorative: false)
            }
        }

        let report = deck.validate()
        let warningCodes = Set(report.issues.map(\.code))
        #expect(warningCodes.contains("PPTX_A11Y_LOW_CONTRAST"))
        #expect(warningCodes.contains("PPTX_A11Y_MISSING_ALT_TEXT"))
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test("Atomic file write succeeds and rejects missing parent directories without leaving temp artifacts")
    func atomicFileWrite() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("swiftpptx_io_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let deck = Presentation {
            Slide(layout: .titleSlide, title: "Atomic Write Test", subtitle: "Verified")
        }

        let outURL = tempDir.appendingPathComponent("output.pptx")
        try deck.write(to: outURL)
        #expect(FileManager.default.fileExists(atPath: outURL.path))

        try deck.write(to: outURL)
        let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(contents == ["output.pptx"])

        let missingDirURL = tempDir.appendingPathComponent("does_not_exist/output.pptx")
        #expect(throws: OfficeError.self) {
            try deck.write(to: missingDirURL)
        }
    }
    #endif

    @Test("Reader and ZIPArchive safely handle Int.max chart point indices, NaN/Infinity scrgbClr, and aliased local offsets")
    func malformedChartColorAndAliasedZipDefenses() throws {
        // 1. Aliased Central Directory localHeaderOffset rejection
        let twoEntryZip = ZIPArchive(entries: [
            ZIPEntry(path: "a.txt", data: Data(repeating: 0x41, count: 128), compress: true),
            ZIPEntry(path: "b.txt", data: Data(repeating: 0x42, count: 128), compress: true)
        ])
        var zipBytes = Array(try twoEntryZip.serialize())
        let eocdOffset = zipBytes.count - 22
        let cdOffset = Int(UInt32(zipBytes[eocdOffset + 16]))
            | (Int(UInt32(zipBytes[eocdOffset + 17])) << 8)
            | (Int(UInt32(zipBytes[eocdOffset + 18])) << 16)
            | (Int(UInt32(zipBytes[eocdOffset + 19])) << 24)
        let firstNameLen = Int(UInt16(zipBytes[cdOffset + 28]) | (UInt16(zipBytes[cdOffset + 29]) << 8))
        let firstExtraLen = Int(UInt16(zipBytes[cdOffset + 30]) | (UInt16(zipBytes[cdOffset + 31]) << 8))
        let firstCommentLen = Int(UInt16(zipBytes[cdOffset + 32]) | (UInt16(zipBytes[cdOffset + 33]) << 8))
        let secondCDRecord = cdOffset + 46 + firstNameLen + firstExtraLen + firstCommentLen
        // Overwrite second entry's localHeaderOffset (offset +42 in CD header) with 0 (aliasing entry 1)
        zipBytes[secondCDRecord + 42] = 0
        zipBytes[secondCDRecord + 43] = 0
        zipBytes[secondCDRecord + 44] = 0
        zipBytes[secondCDRecord + 45] = 0

        #expect(throws: OfficeError.self) {
            _ = try ZIPArchive(data: Data(zipBytes))
        }

        // 2. Malicious chart <c:pt idx="9223372036854775807"> and <a:scrgbClr r="NaN" g="Infinity" b="-10"/>
        let baseDeck = Presentation {
            Slide(layout: .titleOnly, title: "Fuzz Target") {
                OfficeChart(
                    .columnClustered,
                    title: "Metrics",
                    categories: ["Q1", "Q2"],
                    series: [ChartSeries(name: "S1", values: [10, 20])]
                )
                AutoShape(.rectangle, frame: .inches(x: 1, y: 5, width: 3, height: 1), text: "Color Target")
            }
        }
        var pkg = try OPCPackage(data: try baseDeck.data())

        // Inject Int.max <c:pt idx="9223372036854775807"> into chart1.xml caches
        if let chartBytes = pkg.partData("/ppt/charts/chart1.xml"),
           var chartXML = String(data: chartBytes, encoding: .utf8) {
            chartXML = chartXML.replacingOccurrences(
                of: "<c:pt idx=\"1\">",
                with: "<c:pt idx=\"9223372036854775807\">"
            )
            let mutatedChartDoc = try XMLTreeParser.parse(Data(chartXML.utf8), partName: "chart1.xml")
            try pkg.setXMLPart("/ppt/charts/chart1.xml", contentType: OPCContentTypes.chart, document: mutatedChartDoc)
        }

        // Inject NaN/Infinity scrgbClr and NaN normAutofit into slide1.xml
        if let slideBytes = pkg.partData("/ppt/slides/slide1.xml"),
           var slideXML = String(data: slideBytes, encoding: .utf8) {
            slideXML = slideXML.replacingOccurrences(
                of: "<a:schemeClr val=\"accent1\"/>",
                with: "<a:scrgbClr r=\"NaN\" g=\"Infinity\" b=\"-10\"/>"
            )
            slideXML = slideXML.replacingOccurrences(
                of: "<a:noAutofit/>",
                with: "<a:normAutofit fontScale=\"NaN\" lnSpcReduction=\"Infinity\"/>"
            )
            let mutatedSlideDoc = try XMLTreeParser.parse(Data(slideXML.utf8), partName: "slide1.xml")
            try pkg.setXMLPart("/ppt/slides/slide1.xml", contentType: OPCContentTypes.slide, document: mutatedSlideDoc)
        }

        let fuzzedBytes = try pkg.serialize()
        let parsed = try Presentation(data: fuzzedBytes)
        #expect(parsed.slides.count == 1)

        var foundChart = false
        var foundShapeColor: OfficeColor?
        for element in parsed.slides[0].elements {
            switch element {
            case .chart(let c):
                foundChart = true
                #expect(c.chart.categories == ["Q1", ""])
                #expect(c.chart.series.first?.values == [10.0, 0.0])
            case .shape(let s):
                if case .solid(let color) = s.fill {
                    foundShapeColor = color
                }
            default:
                break
            }
        }
        #expect(foundChart)
        #expect(foundShapeColor == .rgb(0, 0, 0))
    }

    @Test("Deeply nested ShapeGroup exceeds maxXMLDepth safely without stack overflow and validates chart series lengths")
    func deeplyNestedShapeGroupAndChartSeriesLengthValidation() {
        var nested: PageElement = .shape(
            AutoShape(.rectangle, frame: .inches(x: 1, y: 1, width: 2, height: 1), text: "Leaf")
        )
        for level in 0..<20 {
            nested = .group(
                ShapeGroup(
                    frame: .inches(x: 1, y: 1, width: 4, height: 3),
                    elements: [nested],
                    name: "Group \(level)"
                )
            )
        }

        var slide = Slide(layout: .blank) {
            OfficeChart(
                .columnClustered,
                title: "Mismatched Series",
                categories: ["Q1", "Q2", "Q3"],
                series: [ChartSeries(name: "S1", values: [10, 20])]
            )
        }
        slide.elements.append(nested)
        let deck = Presentation(slides: [slide])

        var strictLimits = SecurityLimits.standard
        strictLimits.maxXMLDepth = 10

        let report = deck.validate(limits: strictLimits)
        #expect(report.issues.contains { $0.code == "PPTX_LIMIT_GROUP_DEPTH" && $0.severity == .error })
        #expect(report.issues.contains { $0.code == "PPTX_CHART_SERIES_LENGTH" && $0.severity == .warning })

        let options = PresentationWriteOptions(limits: strictLimits)
        #expect(throws: OfficeError.self) {
            _ = try deck.data(options: options)
        }
        do {
            _ = try deck.data(options: options)
            Issue.record("Expected .limitExceeded to be thrown")
        } catch {
            if case OfficeError.limitExceeded = error {
            } else {
                Issue.record("Expected .limitExceeded, got \(error)")
            }
        }
    }
}
