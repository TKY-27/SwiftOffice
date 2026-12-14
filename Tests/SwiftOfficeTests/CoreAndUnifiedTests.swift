import Foundation
import Testing
@testable import SwiftOfficeCore
import SwiftOffice

@Suite("Core Archive, Properties, Variants, Compatibility, Unified API & Fuzzing")
struct CoreAndUnifiedTests {
    @Test func zip64ForcedRoundTripPreservesAllEntries() throws {
        let entries: [ZIPEntry] = [
            ZIPEntry(path: "[Content_Types].xml", data: Data("<Types/>".utf8)),
            ZIPEntry(path: "word/document.xml", data: Data(repeating: 0x41, count: 4096)),
            ZIPEntry(path: "docProps/カスタム.xml", data: Data("日本語UTF-8".utf8), compress: false),
            ZIPEntry(path: "empty.bin", data: Data())
        ]
        let archiveBytes = try ZIPArchive(entries: entries).serialize(forceZIP64: true)
        // Verify ZIP64 End of Central Directory signature 0x06064b50 is present
        let sig = Data([0x50, 0x4B, 0x06, 0x06])
        #expect(archiveBytes.range(of: sig) != nil)

        let parsed = try ZIPArchive(data: archiveBytes)
        let byPath = Dictionary(uniqueKeysWithValues: parsed.entries.map { ($0.path, $0.data) })
        #expect(byPath.count == 4)
        #expect(byPath["[Content_Types].xml"] == Data("<Types/>".utf8))
        #expect(byPath["word/document.xml"] == Data(repeating: 0x41, count: 4096))
        #expect(byPath["docProps/カスタム.xml"] == Data("日本語UTF-8".utf8))
        #expect(byPath["empty.bin"] == Data())
    }

    @Test func ole2ContainerDistinguishesEncryptedFromLegacyBinary() {
        func makeSyntheticCFB(streamName: String) -> Data {
            var bytes = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
            bytes.append(Data(repeating: 0, count: 504))
            for scalar in streamName.utf16 {
                bytes.append(UInt8(scalar & 0xFF))
                bytes.append(UInt8((scalar >> 8) & 0xFF))
            }
            bytes.append(Data(repeating: 0, count: 128))
            return bytes
        }

        let encrypted = makeSyntheticCFB(streamName: "EncryptedPackage")
        do {
            _ = try ZIPArchive(data: encrypted)
            Issue.record("Expected encryptedDocument error")
        } catch let err {
            if case .encryptedDocument = err {
                // expected
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        let legacyWord = makeSyntheticCFB(streamName: "WordDocument")
        do {
            _ = try ZIPArchive(data: legacyWord)
            Issue.record("Expected legacyBinaryFormat error")
        } catch let err {
            if case .legacyBinaryFormat = err {
                // expected
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }
    }

    @Test func documentPropertiesRoundTripAcrossAllFormats() throws {
        let createdDate = Date(timeIntervalSince1970: 1_700_000_000)
        let props = DocumentProperties(
            title: "FY2026 Global Strategy",
            subject: "Executive Briefing",
            author: "SwiftOffice SDK",
            lastModifiedBy: "CI Runner",
            keywords: ["Swift", "OOXML", "ECMA-376"],
            description: "Cross-format metadata verification",
            category: "Engineering",
            revision: 4,
            company: "Open Source",
            manager: "Architecture Team",
            created: createdDate,
            modified: createdDate,
            customProperties: [
                "Department": .string("Platform"),
                "FiscalYear": .integer(2026),
                "TargetMargin": .double(0.425),
                "Approved": .boolean(true),
                "ReviewDate": .date(createdDate)
            ]
        )

        var docs: [OfficeDocument] = [
            .word(WordDocument(blocks: [.paragraph("Hello")])),
            .spreadsheet(Workbook(sheets: [Worksheet(name: "Sheet1", rows: [["A", 1]])])),
            .presentation(Presentation(slides: [Slide(title: "Hello")]))
        ]

        for idx in docs.indices {
            docs[idx].properties = props
            let data = try docs[idx].data()
            let reopened = try OfficeDocument(data: data)
            #expect(reopened.properties.title == "FY2026 Global Strategy")
            #expect(reopened.properties.author == "SwiftOffice SDK")
            #expect(reopened.properties.company == "Open Source")
            #expect(reopened.properties.keywords == ["Swift", "OOXML", "ECMA-376"])
            #expect(reopened.properties.customProperties["Department"] == .string("Platform"))
            #expect(reopened.properties.customProperties["FiscalYear"] == .integer(2026))
            #expect(reopened.properties.customProperties["Approved"] == .boolean(true))
            if case .double(let margin)? = reopened.properties.customProperties["TargetMargin"] {
                #expect(abs(margin - 0.425) < 1e-9)
            } else {
                Issue.record("Missing custom double property")
            }
        }
    }

    @Test func packageVariantsRespectMacroAndTemplatePolicy() throws {
        let baseDoc = WordDocument(blocks: [.paragraph("Template Body")])
        var pkg = try OPCPackage(data: baseDoc.data())
        pkg.overrideContentTypes["/word/document.xml"] = OfficePackageVariant.dotx.mainContentType
        let dotxData = try pkg.serialize()

        #expect(try pkg.officeVariant() == .dotx)
        #expect(OfficePackageVariant.dotx.isTemplate)
        #expect(!OfficePackageVariant.dotx.isMacroEnabled)
        #expect(OfficePackageVariant.xlsm.isMacroEnabled)

        // Macro-free templates (.dotx) open safely, whereas macro-enabled (.docm) requires opt-in
        let openedTemplate = try OfficeDocument(data: dotxData)
        #expect(openedTemplate.format == .docx)

        pkg.overrideContentTypes["/word/document.xml"] = OfficePackageVariant.docm.mainContentType
        let docmData = try pkg.serialize()
        #expect(try pkg.officeVariant() == .docm)
        #expect(throws: OfficeError.self) {
            _ = try OfficeDocument(data: docmData)
        }
        let allowed = try OfficeDocument(data: docmData, allowMacroAndTemplateVariants: true)
        #expect(allowed.format == .docx)
        #expect(String(decoding: try allowed.export(.plainText()), as: UTF8.self).contains("Template Body"))
    }

    @Test func markupCompatibilitySelectsSupportedChoiceOrFallback() throws {
        let xml = """
        <root xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
              xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
              xmlns:future99="http://example.com/future/2099">
          <mc:AlternateContent>
            <mc:Choice Requires="future99"><modern id="unsupported"/></mc:Choice>
            <mc:Choice Requires="wps"><shape id="drawingml"/></mc:Choice>
            <mc:Fallback><legacy id="vml"/></mc:Fallback>
          </mc:AlternateContent>
          <mc:AlternateContent>
            <mc:Choice Requires="future99"><modern id="only"/></mc:Choice>
            <mc:Fallback><legacy id="fallbackUsed"/></mc:Fallback>
          </mc:AlternateContent>
        </root>
        """
        let doc = try XMLTreeParser.parse(Data(xml.utf8))
        let ns = MarkupCompatibility.collectNamespaces(on: doc.root)
        let unwrapped = doc.root.elementChildren.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: ns)
        }
        #expect(unwrapped.count == 2)
        #expect(unwrapped[0].localName == "shape")
        #expect(unwrapped[0].attribute(localName: "id") == "drawingml")
        #expect(unwrapped[1].localName == "legacy")
        #expect(unwrapped[1].attribute(localName: "id") == "fallbackUsed")
    }

    @Test func unifiedOfficeDocumentReplaceRecalculateAndValidate() throws {
        var sheet = Worksheet(name: "Revenue")
        try sheet.set("{{REGION}}", at: "A1")
        try sheet.set(120, at: "B1")
        try sheet.set(80, at: "B2")
        try sheet.set(Cell(.number(0), formula: "SUM(B1:B2)"), at: "B3")

        var xlsxDoc = OfficeDocument.spreadsheet(Workbook(sheets: [sheet]))
        #expect(xlsxDoc.replaceText(["{{REGION}}": "APAC"]) == 1)
        xlsxDoc.recalculate()
        #expect(!xlsxDoc.validate().hasErrors)
        let text = String(decoding: try xlsxDoc.export(.plainText()), as: UTF8.self)
        #expect(text.contains("APAC"))
        #expect(text.contains("200"))

        var wordDoc = OfficeDocument.word(WordDocument(blocks: [.paragraph("Client: {{CLIENT}}")]))
        #expect(wordDoc.replaceText("{{CLIENT}}", with: "Acme Corp") == 1)
        #expect(!wordDoc.validate().hasErrors)
        #expect(String(decoding: try wordDoc.export(.plainText()), as: UTF8.self) == "Client: Acme Corp")

        var pptxDoc = OfficeDocument.presentation(Presentation(slides: [Slide(title: "Hello {{USER}}")]))
        #expect(pptxDoc.replaceText("{{USER}}", with: "World") == 1)
        #expect(!pptxDoc.validate().hasErrors)
    }

    @Test func deterministicMalformedInputFuzzingNeverCrashes() throws {
        let validDocx = try WordDocument(blocks: [.paragraph("Seed")]).data()
        var state: UInt64 = 0x5357_4946_544F_4646

        func nextRand() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }

        for _ in 0..<60 {
            var mutated = validDocx
            let mutations = Int(nextRand() % 8) + 1
            for _ in 0..<mutations where !mutated.isEmpty {
                let idx = Int(nextRand() % UInt64(mutated.count))
                mutated[idx] = UInt8(truncatingIfNeeded: nextRand())
            }
            if nextRand() % 3 == 0 {
                let cut = Int(nextRand() % UInt64(max(1, mutated.count)))
                mutated = mutated.prefix(cut)
            }
            _ = try? OfficeDocument(data: mutated)
        }

        let xxePayloads = [
            "<?xml version=\"1.0\"?><!DOCTYPE lolz [<!ENTITY lol \"lol\">]><root>&lol;</root>",
            "<root><unclosed><tag attr=\"123\"></root>",
            String(repeating: "<a>", count: 80) + String(repeating: "</a>", count: 80)
        ]
        for payload in xxePayloads {
            #expect(throws: OfficeError.self) {
                _ = try XMLTreeParser.parse(Data(payload.utf8), limits: SecurityLimits(maxXMLDepth: 32))
            }
        }
    }

    @Test func endToEndThreeFormatShowcaseBuildsValidatesAndExports() throws {
        let doc = WordDocument(
            blocks: [
                .paragraph("SwiftOffice Enterprise Report", style: .title),
                .heading("1. Executive Summary", level: 1),
                .paragraph(WordParagraph(content: [
                    .ruby(WordRuby(base: "東京", phonetic: "とうきょう")),
                    .text(WordRun("本社向けの自動生成レポートです。", format: WordRunFormat(bold: true))),
                    .footnoteReference(1)
                ])),
                .table(WordTable([
                    ["Module", "Status"],
                    ["SwiftDOCX", "Verified"],
                    ["SwiftXLSX", "Verified"],
                    ["SwiftPPTX", "Verified"]
                ])),
                .paragraph(WordParagraph(content: [
                    .chart(WordChart(
                        SlideChart(
                            .columnClustered,
                            title: "Quarterly Revenue",
                            categories: ["Q1", "Q2", "Q3", "Q4"],
                            series: [ChartSeries(name: "FY26", values: [120, 155, 190, 240])]
                        ),
                        width: 400,
                        height: 220,
                        altText: "Quarterly Revenue Chart"
                    ))
                ]))
            ],
            pageSetup: .a4,
            header: [.paragraph("SwiftOffice SDK")],
            footer: [.paragraph(WordParagraph(
                content: [.text(WordRun("Page ")), .field(.page()), .text(WordRun(" of ")), .field(.numPages())],
                alignment: .center
            ))],
            footnotes: [WordNote(id: 1, blocks: [.paragraph("Verified across macOS and Linux Swift 6.")])],
            properties: DocumentProperties(title: "SwiftOffice Enterprise Report", author: "SwiftOffice")
        )

        var wb = try Self.makeShowcaseWorkbook()
        wb.recalculate()

        let deck = Presentation(
            properties: DocumentProperties(title: "SwiftOffice Presentation", author: "SwiftOffice"),
            slides: [
                Slide(layout: .titleSlide, title: "SwiftOffice SDK", subtitle: "Pure Swift 6 OOXML Engine"),
                Slide(title: "Quarterly Trajectory") {
                    Row(spacing: .pt(20)) {
                        Card(title: "Net Profit", value: "$3,570")
                        ChartElement(
                            SlideChart(
                                .area,
                                title: "Net Profit",
                                categories: ["Q1", "Q2", "Q3", "Q4"],
                                series: [ChartSeries(name: "Profit", values: [500, 730, 990, 1350])]
                            ),
                            altText: "Net profit area chart"
                        )
                    }
                }
            ]
        )

        #expect(!doc.validate().hasErrors)
        #expect(!wb.validate().hasErrors)
        #expect(!deck.validate().hasErrors)

        if let outDir = ProcessInfo.processInfo.environment["SWIFTOFFICE_SHOWCASE_DIR"], !outDir.isEmpty {
            let base = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try doc.write(to: base.appendingPathComponent("showcase.docx"))
            try wb.write(to: base.appendingPathComponent("showcase.xlsx"))
            try deck.write(to: base.appendingPathComponent("showcase.pptx"))
        }
    }

    private static func makeShowcaseWorkbook() throws -> Workbook {
        var sheet = Worksheet(name: "Financials", rows: [
            ["Quarter", "Revenue", "Cost"],
            ["Q1", 1200, 700],
            ["Q2", 1550, 820],
            ["Q3", 1900, 910],
            ["Q4", 2400, 1050]
        ])
        sheet.columnWidths = [1: 12, 2: 14, 3: 14, 4: 16]
        sheet.freezePane = WorksheetFreezePane(frozenRows: 1)
        try sheet.set("Profit", at: "D1")
        for row in 2...5 {
            try sheet.set(
                Cell(.blank, style: CellStyle(numberFormat: "$#,##0.00"), formula: "B\(row)-C\(row)"),
                at: "D\(row)"
            )
        }
        try sheet.set(
            Cell(.blank, style: CellStyle(isBold: true, numberFormat: "$#,##0.00"), formula: "SUM(D2:D5)"),
            at: "D6"
        )
        sheet.addChart(
            SlideChart(
                .line,
                title: "Profit Trajectory",
                categories: ["Q1", "Q2", "Q3", "Q4"],
                series: [ChartSeries(name: "Profit", values: [500, 730, 990, 1350])]
            ),
            from: try CellAddress("F2"),
            size: .pt(width: 340, height: 210),
            altText: "Profit Trajectory Chart"
        )
        return Workbook(
            sheets: [sheet],
            properties: DocumentProperties(title: "SwiftOffice Financials", author: "SwiftOffice")
        )
    }
}
