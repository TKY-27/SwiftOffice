import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX
@testable import SwiftXLSX
@testable import SwiftPPTX

@Suite("Multi-Producer Real Binary Fixtures, Cross-Platform PDF 1.4 & Unified OfficeDocument")
struct MultiProducerAndCrossPlatformPDFTests {
    private static func fixtureURL(_ name: String) throws -> URL {
        if let bundled = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") {
            return bundled
        }
        let sourceRelative = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: sourceRelative.path) {
            return sourceRelative
        }
        throw OfficeError.fileAccess("Missing test fixture \(name)")
    }

    // MARK: - Files saved by other applications; see Fixtures/README.md

    @Test(arguments: [
        ("ms_word_mac.docx", OfficeFormat.word, 2, "Architecture Overview"),
        ("iwork_pages.docx", OfficeFormat.word, 2, "Architecture Overview"),
        ("python_docx.docx", OfficeFormat.word, 1, "Quarterly Engineering Report"),
        ("ms_excel_mac.xlsx", OfficeFormat.spreadsheet, 2, "APAC"),
        ("iwork_numbers.xlsx", OfficeFormat.spreadsheet, 3, "Formulas"),
        ("openpyxl.xlsx", OfficeFormat.spreadsheet, 1, "Consolidated Summary"),
        ("ms_powerpoint_mac.pptx", OfficeFormat.presentation, 2, "Foo Bar"),
        ("iwork_keynote.pptx", OfficeFormat.presentation, 2, "Multi-Series Analytics"),
        ("python_pptx.pptx", OfficeFormat.presentation, 2, "Python-PPTX Interop")
    ])
    func realProducerFixtureDetectionValidationAndExport(
        fileName: String,
        expectedFormat: OfficeFormat,
        expectedUnits: Int,
        expectedSnippet: String
    ) throws {
        let url = try Self.fixtureURL(fileName)
        let raw = try Data(contentsOf: url)

        #expect(try OfficeFormat.detect(in: raw) == expectedFormat)
        let doc = try OfficeDocument(data: raw)
        #expect(doc.format == expectedFormat)
        #expect(doc.variant.baseFormat == expectedFormat)

        let report = doc.validate()
        #expect(!report.hasErrors, "Fixture \(fileName) failed validation: \(report.description)")

        let sum = doc.summary()
        #expect(sum.format == expectedFormat)
        #expect(sum.unitCount == expectedUnits)

        #expect(doc.plainText().contains(expectedSnippet))
        #expect(doc.markdown().contains(expectedSnippet))
        #expect(try doc.html().contains(expectedSnippet))
        #expect(!doc.search(expectedSnippet).isEmpty)

        let pages = try doc.pages()
        #expect(pages.count >= 1)
        let svg = String(decoding: try pages.page(at: 0).export(.svg), as: UTF8.self)
        #expect(svg.contains("<svg"))
        let pdf = try pages.export(.pdf)
        #expect(pdf.starts(with: Data("%PDF-".utf8)))
        let purePDF = try PDFDrawing.render((0..<pages.count).map { try pages.page(at: $0) })
        #expect(purePDF.starts(with: Data("%PDF-1.4".utf8)))
    }

    @Test(arguments: [
        "ms_word_mac.docx",
        "iwork_pages.docx",
        "python_docx.docx",
        "ms_excel_mac.xlsx",
        "iwork_numbers.xlsx",
        "openpyxl.xlsx",
        "ms_powerpoint_mac.pptx",
        "iwork_keynote.pptx",
        "python_pptx.pptx"
    ])
    func realProducerFixturesRoundTripAndTemplateEdit(fileName: String) throws {
        let raw = try Data(contentsOf: Self.fixtureURL(fileName))
        let doc = try OfficeDocument(data: raw)

        if doc.format == .word {
            // Unedited Word packages return byte-identical archives
            #expect(try doc.data() == raw)
        }

        let target: String = switch fileName {
        case "ms_word_mac.docx", "iwork_pages.docx": "Architecture"
        case "python_docx.docx": "Quarterly"
        case "ms_excel_mac.xlsx", "iwork_numbers.xlsx", "openpyxl.xlsx": "APAC"
        case "ms_powerpoint_mac.pptx": "Foo Bar"
        case "iwork_keynote.pptx": "Multi-Series"
        default: "Interop"
        }

        var edited = doc
        let replaced = edited.replaceText([target: "VERIFIED_TOKEN"])
        #expect(replaced >= 1)
        edited.recalculate()

        let saved = try edited.data()
        let reopened = try OfficeDocument(data: saved)
        #expect(!reopened.validate().hasErrors)
        #expect(reopened.plainText().contains("VERIFIED_TOKEN"))
    }

    @Test func liveMicrosoftExcelDifferentialOracleFixture() throws {
        let raw = try Data(contentsOf: Self.fixtureURL("ms_excel_mac.xlsx"))
        var wb = try Workbook(data: raw)
        let sheet = wb.sheets[0]

        var liveExcelValues: [String: CellValue] = [:]
        for row in 1...34 {
            let ref = "H\(row)"
            liveExcelValues[ref] = try #require(sheet.cell(at: ref)?.value)
        }
        for row in 1...3 {
            let ref = "J\(row)"
            liveExcelValues[ref] = try #require(sheet.cell(at: ref)?.value)
        }

        // Wipe cached values and clear spilled cells J2:J3 so SwiftXLSX computes everything from scratch
        for row in 1...34 {
            let addr = try CellAddress("H\(row)")
            wb.sheets[0].cells[addr]?.value = .blank
        }
        wb.sheets[0].cells[try CellAddress("J1")]?.value = .blank
        wb.sheets[0].cells.removeValue(forKey: try CellAddress("J2"))
        wb.sheets[0].cells.removeValue(forKey: try CellAddress("J3"))

        wb.recalculate()
        let evaluated = wb.sheets[0]

        for (ref, expected) in liveExcelValues.sorted(by: { $0.key < $1.key }) {
            let actual = try #require(evaluated.cell(at: ref)?.value, "Missing evaluated value at \(ref)")
            switch (expected, actual) {
            case (.number(let expNum), .number(let actNum)):
                #expect(abs(expNum - actNum) <= 1e-12, "Mismatch at \(ref): live Excel=\(expNum), SwiftXLSX=\(actNum)")
            default:
                #expect(actual == expected, "Mismatch at \(ref): live Excel=\(expected), SwiftXLSX=\(actual)")
            }
        }
    }

    @Test func openpyxlFixtureFormulaEvaluationAndCSVExport() throws {
        let raw = try Data(contentsOf: Self.fixtureURL("openpyxl.xlsx"))
        var wb = try Workbook(data: raw)
        wb.recalculate()
        #expect(try wb.sheets[0].cell(at: "D2")?.value == .number(260.75))
        #expect(try wb.sheets[0].cell(at: "D3")?.value == .number(205.75))
        #expect(try wb.sheets[0].cell(at: "B4")?.value == .number(107.75))
        let csv = try wb.sheets[0].csv()
        #expect(csv.contains("APAC,120.5,140.25,260.75"))
    }

    // MARK: - Cross-Platform Pure-Swift Vector PDF 1.4 Engine (`PDFDrawing`)

    @Test func pdfDrawingVectorShadingsImagesLinksAndDecompressibleStreams() throws {
        let translucentRGBA: [UInt8] = [
            255, 0, 0, 255, 0, 255, 0, 128,
            0, 0, 255, 64, 255, 255, 0, 0
        ]
        let pngBytes = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: translucentRGBA)
        let pngAsset = ImageAsset(data: pngBytes, formatHint: .png, suggestedFileName: "alpha.png")

        // Minimal valid 1x1 baseline JPEG (SOI + SOF0 + SOS + EOI)
        let jpegBytes = Data([
            0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11, 0x00,
            0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, 0xD2, 0xCF, 0x20, 0xFF, 0xD9
        ])
        let jpegAsset = ImageAsset(data: jpegBytes, formatHint: .jpeg, suggestedFileName: "dot.jpg")

        let p1ID = SlideID("p1")
        let p2ID = SlideID("p2")

        let linearBox = AutoShape(
            .roundedRectangle,
            frame: OfficeFrame(x: .pt(40), y: .pt(40), width: .pt(200), height: .pt(100)),
            fill: .linearGradient(
                stops: [
                    GradientStop(position: 0, color: .hex(0x1F4E79)),
                    GradientStop(position: 0.5, color: .hex(0x4472C4)),
                    GradientStop(position: 1, color: .hex(0xD9E2F3))
                ],
                angleDegrees: 45
            ),
            stroke: OfficeStrokeStyle(width: .pt(2), color: .hex(0x102030), dash: .dash),
            text: TextBody(paragraphs: [
                TextParagraph(runs: [
                    TextRun(
                        "Tokyo 東京本社 令和元年",
                        style: TextStyle(fontSize: 16, isBold: true),
                        hyperlink: .slide(p2ID)
                    )
                ])
            ]),
            hyperlink: .url("https://example.com/docs")
        )

        let radialOrb = AutoShape(
            .ellipse,
            frame: OfficeFrame(x: .pt(280), y: .pt(40), width: .pt(140), height: .pt(140)),
            fill: .radialGradient(
                stops: [
                    GradientStop(position: 0, color: .hex(0xFFD966)),
                    GradientStop(position: 1, color: .hex(0xC55A11))
                ]
            )
        )

        let page1 = OfficePage(
            size: OfficeSize(width: .pt(720), height: .pt(405)),
            elements: [
                .shape(linearBox),
                .shape(radialOrb),
                .picture(Picture(pngAsset, frame: OfficeFrame(x: .pt(40), y: .pt(180), width: .pt(80), height: .pt(80)))),
                .picture(Picture(jpegAsset, frame: OfficeFrame(x: .pt(150), y: .pt(180), width: .pt(60), height: .pt(60))))
            ],
            pageID: p1ID
        )
        let page2 = OfficePage(
            size: OfficeSize(width: .pt(612), height: .pt(792)),
            elements: [
                .shape(AutoShape(
                    .star5,
                    frame: OfficeFrame(x: .pt(100), y: .pt(100), width: .pt(150), height: .pt(150)),
                    fill: .hex("2E75B6")
                ))
            ],
            pageID: p2ID
        )

        let pdf = try PDFDrawing.render([page1, page2])
        let asciiView = String(decoding: pdf, as: UTF8.self)
        #expect(asciiView.hasPrefix("%PDF-1.4\n"))
        #expect(asciiView.contains("%%EOF"))
        #expect(asciiView.contains("/Count 2"))
        #expect(asciiView.contains("/MediaBox [0 0 720 405]"))
        #expect(asciiView.contains("/MediaBox [0 0 612 792]"))
        #expect(asciiView.contains("/ShadingType 2"))
        #expect(asciiView.contains("/ShadingType 3"))
        #expect(asciiView.contains("/FunctionType 3"))
        #expect(asciiView.contains("/SMask"))
        #expect(asciiView.contains("/DCTDecode"))
        #expect(asciiView.contains("/Subtype /Link"))
        #expect(asciiView.contains("https://example.com/docs"))

        // Decompress at least one /FlateDecode stream to verify valid RFC 1950 zlib stream framing
        let marker = Data("stream\n".utf8)
        let endMarker = Data("\nendstream".utf8)
        let rawStreamRange = pdf.range(of: marker)
        let streamRange = try #require(rawStreamRange)
        let rawCloseRange = pdf.range(of: endMarker, in: streamRange.upperBound..<pdf.endIndex)
        let closeRange = try #require(rawCloseRange)
        let compressedPayload = pdf[streamRange.upperBound..<closeRange.lowerBound]
        let inflated = try Compression.zlibDecompress(Data(compressedPayload))
        #expect(!inflated.isEmpty)
    }

    @Test func pdfDrawingRejectsEmptyAndZeroDimensionPages() {
        #expect(throws: OfficeError.emptyDocument) {
            try PDFDrawing.render([])
        }
        let zeroPage = OfficePage(size: OfficeSize(width: .zero, height: .pt(500)), elements: [])
        #expect(throws: OfficeError.invalidPageSize) {
            try PDFDrawing.render([zeroPage])
        }
    }

    // MARK: - Pure-Swift PNGCodec

    @Test func pngCodecRoundTripOpaqueAndTranslucentRGBA() throws {
        let opaque: [UInt8] = [
            10, 20, 30, 255, 40, 50, 60, 255,
            70, 80, 90, 255, 100, 110, 120, 255
        ]
        let opaquePNG = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: opaque, dpiX: 144, dpiY: 144)
        let decodedOpaque = try PNGCodec.decode(opaquePNG)
        #expect(decodedOpaque.width == 2 && decodedOpaque.height == 2)
        #expect(decodedOpaque.colorComponents == 3)
        #expect(decodedOpaque.alphaData == nil)
        #expect(Array(decodedOpaque.colorData) == [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120])

        let translucent: [UInt8] = [
            12, 34, 56, 200, 78, 90, 11, 0
        ]
        let alphaPNG = try PNGCodec.encodeRGBA(width: 2, height: 1, rgba: translucent)
        let decodedAlpha = try PNGCodec.decode(alphaPNG)
        #expect(decodedAlpha.width == 2 && decodedAlpha.height == 1)
        #expect(decodedAlpha.colorComponents == 3)
        #expect(Array(try #require(decodedAlpha.alphaData)) == [200, 0])
        #expect(Array(decodedAlpha.colorData) == [12, 34, 56, 78, 90, 11])

        #expect(throws: OfficeError.self) {
            try PNGCodec.decode(Data([0x89, 0x50, 0x4E, 0x47]))
        }
    }

    // MARK: - Unified OfficeDocument Metadata, Codable & Security Variants

    @Test func officeDocumentPropertiesCodableHashableAndMacroPolicy() throws {
        let props = DocumentProperties(
            title: "Unified Title",
            subject: "Spec",
            author: "SwiftOffice",
            lastModifiedBy: "CI",
            keywords: ["ooxml", "swift6"],
            description: "Unified metadata",
            revision: 4,
            company: "Example Inc",
            created: Date(timeIntervalSince1970: 1_700_000_000),
            customProperties: [
                "BuildNumber": .integer(42),
                "Approved": .boolean(true),
                "Ratio": .double(0.985),
                "Region": .string("JP")
            ]
        )

        let docs: [OfficeDocument] = [
            .word(WordDocument(blocks: [.paragraph("Alpha {{K}}")], properties: props)),
            .spreadsheet(Workbook(sheets: [Worksheet(name: "S1", rows: [["Alpha {{K}}", 10]])], properties: props)),
            .presentation(Presentation(properties: props, slides: [Slide(title: "Alpha {{K}}")]))
        ]

        var seen = Set<OfficeDocument>()
        for var doc in docs {
            #expect(doc.properties.title == "Unified Title")
            #expect(doc.properties.customProperties["BuildNumber"] == .integer(42))
            #expect(doc.replaceText("{{K}}", with: "Omega") == 1)

            let roundTripped = try OfficeDocument(data: try doc.data())
            #expect(roundTripped.properties.title == "Unified Title")
            #expect(roundTripped.properties.company == "Example Inc")
            #expect(roundTripped.properties.customProperties["Approved"] == .boolean(true))
            #expect(roundTripped.properties.customProperties["Ratio"] == .double(0.985))
            #expect(roundTripped.properties.customProperties["Region"] == .string("JP"))

            let json = try JSONEncoder().encode(roundTripped)
            let decoded = try JSONDecoder().decode(OfficeDocument.self, from: json)
            #expect(decoded == roundTripped)
            seen.insert(decoded)
        }
        #expect(seen.count == 3)

        // Macro-enabled variants (.docm, .xlsm, .pptm) must be rejected unless opted in
        let macroVariants: [OfficeDocument] = [
            .word(WordDocument(blocks: [.paragraph("Macro")], variant: .docm)),
            .spreadsheet(Workbook(sheets: [Worksheet(name: "M", rows: [["Macro"]])], variant: .xlsm)),
            .presentation(Presentation(slides: [Slide(title: "Macro")], variant: .pptm))
        ]
        for macroDoc in macroVariants {
            let bytes = try macroDoc.data()
            #expect(throws: OfficeError.self) {
                try OfficeDocument(data: bytes)
            }
            let allowed = try OfficeDocument(data: bytes, allowMacros: true)
            #expect(allowed.variant.isMacroEnabled)
            #expect(allowed.variant == macroDoc.variant)
        }
    }
}
