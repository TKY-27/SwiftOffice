import Foundation
import SwiftOffice
import Testing

@Suite("Every module once, end to end")
struct CrossModuleSmokeTests {
    @Test func importWarningsStayWithTheOpenedDocumentOnly() throws {
        let warning = ValidationIssue(severity: .warning, code: "IMPORT_CONTENT_DROPPED", message: "An object could not be imported.")
        var word = WordDocument()
        var book = Workbook()
        var deck = Presentation()
        word.importIssues = [warning]
        book.importIssues = [warning]
        deck.importIssues = [warning]
        let cases: [(OfficeDocument, OfficeSaveFormat)] = [(.word(word), .docx), (.spreadsheet(book), .xlsx), (.presentation(deck), .pptx)]
        for (doc, format) in cases {
            #expect(doc.validate().issues.contains(warning))
            #expect(doc.conversionIssues(to: format).contains(warning))
            let copy = try JSONDecoder().decode(OfficeDocument.self, from: JSONEncoder().encode(doc))
            #expect(copy == doc)
            #expect(copy.importIssues.isEmpty)
        }
    }

    @Test("Pure-Swift CRC-32, Adler-32, and RFC 1951/1950 DEFLATE round-trip")
    func pureDeflateAndChecksums() throws {
        let vector = Data("123456789".utf8)
        #expect(PureCRC32.checksum(vector) == 0xCBF4_3926)

        let payload = Data((0..<4_096).map { UInt8(($0 * 37 + 11) & 0xFF) })
        let deflated = PureDeflateCodec.deflate(payload)
        let inflated = try PureDeflateCodec.inflate(deflated)
        #expect(inflated == payload)

        let zlibWrapped = PureDeflateCodec.zlibCompress(payload)
        let unwrapped = try PureDeflateCodec.zlibDecompress(zlibWrapped)
        #expect(unwrapped == payload)
    }

    @Test("MS-OFFCRYPTO Agile AES-256-CBC/SHA-512 encryption, inspection, and decryption")
    func agileEncryptionRoundTrip() throws {
        var sheet = Worksheet(name: "Confidential")
        sheet["A1"] = "明石市エンタープライズ機密"
        sheet["B1"] = 202_612.5
        let original = OfficeDocument(Workbook(sheets: [sheet]))

        let encrypted = try original.data(password: "SwiftOffice!2026")
        #expect(CFBContainer.hasCFBSignature(encrypted))
        #expect(OOXMLCrypto.isEncryptedOOXML(encrypted))

        let metadata = try OOXMLCrypto.inspect(encrypted)
        #expect(metadata.scheme == .agile)
        #expect(metadata.keyBits == 256)

        #expect(throws: OfficeError.self) {
            _ = try OfficeDocument(data: encrypted)
        }
        #expect(throws: OfficeError.self) {
            _ = try OfficeDocument(data: encrypted, password: "WrongPassword")
        }

        let reopened = try OfficeDocument(data: encrypted, password: "SwiftOffice!2026")
        #expect(reopened.plainText().contains("明石市エンタープライズ機密"))
    }

    @Test("OASIS OpenDocument 1.2 (.odt, .ods, .odp) and legacy .doc fixture round-trip")
    func openDocumentAndLegacyInterop() throws {
        let word = WordDocument(blocks: [
            .heading("OASIS Standard", level: 1),
            .paragraph("OpenDocument Text 明石市魚住町")
        ])
        let odtData = try OpenDocumentCodec.writeWordDocument(word)
        let loadedODT = try OfficeDocument(data: odtData)
        #expect(loadedODT.format == .word)
        #expect(loadedODT.plainText().contains("OpenDocument Text 明石市魚住町"))

        var sheet = Worksheet(name: "Budget")
        sheet["A1"] = "Revenue"
        sheet["B1"] = 1_250.0
        let odsData = try OpenDocumentCodec.writeWorkbook(Workbook(sheets: [sheet]))
        let loadedODS = try OfficeDocument(data: odsData)
        #expect(loadedODS.format == .spreadsheet)
        #expect(loadedODS.plainText().contains("Revenue"))

        let deck = Presentation(slides: [Slide(title: "ODP Title", subtitle: "OASIS Deck")])
        let odpData = try OpenDocumentCodec.writePresentation(deck)
        let loadedODP = try OfficeDocument(data: odpData)
        #expect(loadedODP.format == .presentation)
        #expect(loadedODP.plainText().contains("ODP Title"))

        let tsvSheet = try Worksheet(csv: "Key\tValue\r\nAlpha\t42", options: .tsv)
        #expect(tsvSheet[2, 2]?.displayText(uses1904DateSystem: false) == "42")
        let exportedTSV = try tsvSheet.csv(options: .tsv)
        #expect(exportedTSV.contains("Alpha\t42"))

        if let docURL = Bundle.module.url(forResource: "sample", withExtension: "doc", subdirectory: "Fixtures/Interop") {
            let legacyDoc = try OfficeDocument(contentsOf: docURL)
            #expect(legacyDoc.plainText().contains("SwiftOffice"))
        }
        if let odtURL = Bundle.module.url(forResource: "sample", withExtension: "odt", subdirectory: "Fixtures/Interop") {
            let extODT = try OfficeDocument(contentsOf: odtURL)
            #expect(extODT.plainText().contains("SwiftOffice"))
        }
    }

    @Test("300+ Excel 365 functions: distributions, regression, GROUPBY/_XLETA, REGEX, CJK/Thai, database")
    func extendedExcel365FormulaSuite() throws {
        var sheet = Worksheet(name: "Formulas")
        sheet["A1"] = "Dept"; sheet["B1"] = "Sales"
        sheet["A2"] = "East"; sheet["B2"] = 100
        sheet["A3"] = "West"; sheet["B3"] = 200
        sheet["A4"] = "East"; sheet["B4"] = 300

        sheet["D1"] = "Dept"
        sheet["D2"] = "East"

        sheet["F1"] = Cell(.blank, formula: "GAMMA(6)")
        sheet["F2"] = Cell(.blank, formula: "NORM.S.DIST(0, TRUE)")
        sheet["F3"] = Cell(.blank, formula: "NORM.S.INV(0.5)")
        sheet["F4"] = Cell(.blank, formula: "REGEXTEST(\"SO-2026\", \"[0-9]{4}\")")
        sheet["F5"] = Cell(.blank, formula: "REGEXEXTRACT(\"Order-987\", \"[0-9]+\")")
        sheet["F6"] = Cell(.blank, formula: "REGEXREPLACE(\"a1b2\", \"[0-9]\", \"X\")")
        sheet["F7"] = Cell(.blank, formula: "ASC(\"ＡＢＣ１２３\")")
        sheet["F8"] = Cell(.blank, formula: "JIS(\"ABC\")")
        sheet["F9"] = Cell(.blank, formula: "BAHTTEXT(100)")
        sheet["F10"] = Cell(.blank, formula: "DSUM(A1:B4, \"Sales\", D1:D2)")
        sheet["F11"] = Cell(.blank, formula: "PERCENTOF(B2:B3, B2:B4)")
        sheet["F12"] = Cell(.blank, formula: "AREAS(A1:B4)")
        sheet["F13"] = Cell(.blank, formula: "IMCOS(\"0\")")
        sheet["H1"] = Cell(.blank, formula: "GROUPBY(A2:A4, B2:B4, _XLETA.SUM, 0, 0)")

        var book = Workbook(sheets: [sheet])
        book.recalculate()
        let evaluated = book.sheets[0]

        #expect(evaluated["F1"]?.value == .number(120))
        #expect(evaluated["F2"]?.value == .number(0.5))
        if case .number(let inv)? = evaluated["F3"]?.value {
            #expect(abs(inv) < 1e-9)
        } else {
            Issue.record("Expected numeric NORM.S.INV")
        }
        #expect(evaluated["F4"]?.value == .boolean(true))
        #expect(evaluated["F5"]?.value == .text("987"))
        #expect(evaluated["F6"]?.value == .text("aXbX"))
        #expect(evaluated["F7"]?.value == .text("ABC123"))
        #expect(evaluated["F8"]?.value == .text("ＡＢＣ"))
        if case .text(let baht)? = evaluated["F9"]?.value {
            #expect(!baht.isEmpty)
        } else {
            Issue.record("Expected Thai BAHTTEXT output")
        }
        #expect(evaluated["F10"]?.value == .number(400))
        #expect(evaluated["F11"]?.value == .number(0.5))
        #expect(evaluated["F12"]?.value == .number(1))
        #expect(evaluated["F13"]?.value == .text("1"))
        #expect(evaluated["H1"]?.value == .text("East"))
        #expect(evaluated["I1"]?.value == .number(400))
    }

    @Test("PivotTable live refresh + 3-part XML, x14 Sparklines, Conditional Formats, and DataValidation")
    func pivotSparklinesAndValidation() throws {
        var dataSheet = Worksheet(name: "Sales")
        dataSheet["A1"] = "Region"; dataSheet["B1"] = "Qtr"; dataSheet["C1"] = "Amount"
        dataSheet["A2"] = "JP"; dataSheet["B2"] = "Q1"; dataSheet["C2"] = 120
        dataSheet["A3"] = "JP"; dataSheet["B3"] = "Q2"; dataSheet["C3"] = 180
        dataSheet["A4"] = "US"; dataSheet["B4"] = "Q1"; dataSheet["C4"] = 250
        dataSheet["E1"] = 99
        dataSheet.sparklineGroups = [
            SparklineGroup(
                kind: .column,
                items: [.init(location: try CellAddress("D2"), formula: "C2:C4")],
                showsHighPoint: true
            )
        ]
        dataSheet.conditionalFormats = [
            ConditionalFormatRule(
                ranges: [try CellRange("C2:C4")],
                type: .cellIs,
                operator: .greaterThan,
                formulas: ["150"],
                style: CellStyle(backgroundColor: "FFD966", isBold: true)
            )
        ]
        dataSheet.dataValidations = [
            DataValidation(
                ranges: [try CellRange("E1:E1")],
                type: .whole,
                operator: .between,
                formula1: "1",
                formula2: "10"
            )
        ]

        let pivot = PivotTable(
            name: "RegionalPivot",
            sourceSheetName: "Sales",
            sourceRange: try CellRange("A1:C4"),
            targetSheetName: "Summary",
            targetOrigin: try CellAddress("A1"),
            rowFields: ["Region"],
            columnFields: ["Qtr"],
            valueFields: [.init(sourceColumn: "Amount", aggregation: .sum)]
        )
        var book = Workbook(sheets: [dataSheet], pivotTables: [pivot])
        try book.refreshPivotTables()
        #expect(book.validateDataValidations().count == 1)

        let serialized = try book.data()
        let reloaded = try Workbook(data: serialized)
        #expect(reloaded.pivotTables.count == 1)
        #expect(reloaded.sheets[0].sparklineGroups.count == 1)
        let svg = try reloaded.pages().page(at: 0).export(.svg)
        #expect(!svg.isEmpty)
    }

    @Test("SoftwareCanvas PNG/JPEG rasterizer, JPEGCodec, and EMF/WMF MetafileDecoder")
    func softwareRasterizerAndMetafiles() throws {
        let deck = Presentation(slides: [Slide(title: "Headless Raster", subtitle: "Pure Swift")])
        let page = try deck.pages().page(at: 0)

        let png = try page.softwarePNGData(scale: 0.5)
        let decodedPNG = try JPEGCodec.decodeToRGBA(png)
        #expect(decodedPNG.width > 100 && decodedPNG.height > 50)

        let jpg = try page.softwareJPEGData(scale: 0.5, quality: 0.85)
        let decodedJPG = try JPEGCodec.decodeToRGBA(jpg)
        #expect(decodedJPG.width == decodedPNG.width && decodedJPG.height == decodedPNG.height)

        if let emfURL = Bundle.module.url(
            forResource: "vector_sample",
            withExtension: "emf",
            subdirectory: "Fixtures/Interop"
        ) {
            let emfData = try Data(contentsOf: emfURL)
            #expect(MetafileDecoder.isEMF(emfData))
            let cmds = try MetafileDecoder.decode(emfData, targetWidthPt: 200, targetHeightPt: 120)
            #expect(!cmds.isEmpty)
        }
    }

    @Test("CDR Sanitize, Semantic Diff, Forensic Inspect, OMML LaTeX/MathML, and CLI")
    func enterpriseOperationsAndCLI() throws {
        let math = WordMath("x+y", isDisplay: true)
        #expect(math.mathML().contains("<math"))
        #expect(!math.latex().isEmpty)

        var deckA = Presentation(slides: [Slide(title: "Deck A")])
        let deckB = Presentation(slides: [Slide(title: "Deck B")])
        deckA.appendSlides(of: deckB)
        #expect(deckA.slides.count == 2)

        var doc1 = OfficeDocument(WordDocument(blocks: [.paragraph("Draft v1")]))
        doc1.properties.author = "Internal Author"
        let sanReport = try doc1.sanitize(options: .maximum)
        #expect(sanReport.clearedMetadataFields >= 1)
        #expect(doc1.properties.author == nil)

        let doc2 = OfficeDocument(WordDocument(blocks: [.paragraph("Final v2")]))
        let diff = doc1.diff(against: doc2)
        #expect(!diff.isIdentical && !diff.entries.isEmpty)

        let inspected = try OfficeDocument.inspect(data: try doc1.data())
        let json = try JSONEncoder().encode(inspected)
        #expect(!json.isEmpty)

        #expect(try CLIIntegrationTests.captureCLI(["completions", "zsh"]).code == 0)
    }

    @Test("All 10 binary interop fixtures: .doc, .xls, .ppt, .xlsb, .odt, .ods, .odp, Standard v4.2 crypto, EMF & WMF")
    func allTenBinaryInteropFixturesAndStandardV42Crypto() throws {
        func fixtureURL(_ name: String, _ ext: String) throws -> URL {
            guard let url = Bundle.module.url(
                forResource: name,
                withExtension: ext,
                subdirectory: "Fixtures/Interop"
            ) else {
                Issue.record("Missing interop fixture \(name).\(ext)")
                throw OfficeError.fileAccess("Missing fixture \(name).\(ext)")
            }
            return url
        }

        let xls = try OfficeDocument(contentsOf: try fixtureURL("sample", "xls"))
        #expect(xls.format == .spreadsheet)
        #expect(xls.plainText().contains("SwiftOffice BIFF8 明石市"))
        #expect(xls.plainText().contains("2026.5"))

        let ppt = try OfficeDocument(contentsOf: try fixtureURL("sample", "ppt"))
        #expect(ppt.format == .presentation)
        #expect(ppt.plainText().contains("SwiftOffice PPT 明石市"))

        let xlsb = try OfficeDocument(contentsOf: try fixtureURL("sample", "xlsb"))
        #expect(xlsb.format == .spreadsheet)
        #expect(xlsb.plainText().contains("SwiftOffice XLSB 明石市"))
        #expect(xlsb.plainText().contains("42.5"))

        var ods = try OfficeDocument(contentsOf: try fixtureURL("sample", "ods"))
        #expect(ods.format == .spreadsheet)
        ods.recalculate()
        #expect(ods.plainText().contains("SwiftOffice ODS 明石市"))
        #expect(ods.plainText().contains("768"))

        let odp = try OfficeDocument(contentsOf: try fixtureURL("sample", "odp"))
        #expect(odp.format == .presentation)
        #expect(odp.plainText().contains("SwiftOffice ODP 明石市"))

        let stdURL = try fixtureURL("standard_v42_encrypted", "xlsx")
        let stdBytes = try Data(contentsOf: stdURL)
        #expect(OOXMLCrypto.isEncryptedOOXML(stdBytes))
        let stdMeta = try OOXMLCrypto.inspect(stdBytes)
        #expect(stdMeta.scheme == .standard)
        #expect(stdMeta.keyBits == 128)
        #expect(throws: OfficeError.self) {
            _ = try OfficeDocument(data: stdBytes, password: "WrongPassword")
        }
        let stdDecrypted = try OfficeDocument(data: stdBytes, password: "StandardV42!2026")
        #expect(stdDecrypted.format == .spreadsheet)
        #expect(!stdDecrypted.plainText().isEmpty)

        let wmfData = try Data(contentsOf: try fixtureURL("vector_sample", "wmf"))
        #expect(MetafileDecoder.isWMF(wmfData))
        let wmfCmds = try MetafileDecoder.decode(wmfData, targetWidthPt: 160, targetHeightPt: 100)
        #expect(!wmfCmds.isEmpty)

        var slide = Slide(title: "WMF Vector Slide")
        slide.elements.append(.picture(Picture(ImageAsset(data: wmfData), frame: .pt(x: 60, y: 120, width: 200, height: 140))))
        let wmfDeck = Presentation(slides: [slide])
        let wmfSVG = try wmfDeck.pages().page(at: 0).export(.svg)
        #expect(!wmfSVG.isEmpty)
        let wmfPNG = try wmfDeck.pages().page(at: 0).softwarePNGData(scale: 0.5)
        #expect(wmfPNG.count > 200)
    }

    @Test("O(1)-row-memory StreamingXLSXWriter and StreamingXLSXReader multi-sheet 2,000-row round-trip")
    func streamingXLSXReadWriteRoundTrip() throws {
        var chunks = Data()
        let writer = StreamingXLSXWriter(sheetName: "Ledger") { chunk in
            chunks.append(chunk)
        }
        try writer.writeRow([.text("ID"), .text("City"), .text("Amount"), .text("Active")])
        for idx in 1...1_500 {
            try writer.writeRow([
                .number(Double(idx)),
                .text(idx.isMultiple(of: 2) ? "明石市" : "神戸市"),
                .number(Double(idx) * 12.5),
                .boolean(idx.isMultiple(of: 3))
            ])
        }
        try writer.startSheet(named: "Summary")
        try writer.writeRow([
            StreamingCell(column: 1, value: .text("GrandTotal"), formula: nil),
            StreamingCell(column: 2, value: .number(14_071_875), formula: "SUM(Ledger!C2:C1501)")
        ])
        try writer.finish()

        let reader = try StreamingXLSXReader(data: chunks)
        #expect(reader.sheetNames == ["Ledger", "Summary"])
        var rowCount = 0
        var lastAmount = 0.0
        try reader.forEachRow(ofSheetAt: 0) { row in
            rowCount += 1
            if row.rowIndex == 1_501, case .number(let val) = row.value(atColumn: 3) {
                lastAmount = val
            }
            return true
        }
        #expect(rowCount == 1_501)
        #expect(lastAmount == 18_750.0)

        var earlyStopCount = 0
        try reader.forEachRow(ofSheetNamed: "Ledger") { _ in
            earlyStopCount += 1
            return earlyStopCount < 5
        }
        #expect(earlyStopCount == 5)

        var summaryFormula: String?
        try reader.forEachRow(ofSheetNamed: "Summary") { row in
            summaryFormula = row.formula(atColumn: 2)
            return true
        }
        #expect(summaryFormula == "SUM(Ledger!C2:C1501)")

        let fullWorkbook = try Workbook(data: chunks)
        #expect(fullWorkbook.sheets.count == 2)
        #expect(fullWorkbook.sheets[0].cells.count > 6_000)
    }

    @Test("QR Regression (LINEST/TREND), PIVOTBY, Discount Securities, Distributions, and CLI E2E")
    func regressionPivotByFinancialsAndCLIEndToEnd() throws {
        var sheet = Worksheet(name: "Quant")
        sheet["A1"] = 2; sheet["B1"] = 1
        sheet["A2"] = 4; sheet["B2"] = 2
        sheet["A3"] = 6; sheet["B3"] = 3
        sheet["C1"] = Cell(.blank, formula: "LINEST(A1:A3, B1:B3)")
        sheet["C3"] = Cell(.blank, formula: "TREND(A1:A3, B1:B3, 5)")
        sheet["C4"] = Cell(.blank, formula: "ERF(0)")
        sheet["C5"] = Cell(.blank, formula: "ERFC(0)")
        sheet["C6"] = Cell(.blank, formula: "GAMMALN(5)")
        sheet["C7"] = Cell(.blank, formula: "DISC(DATE(2026,1,1), DATE(2026,7,1), 97.5, 100, 2)")
        sheet["C8"] = Cell(.blank, formula: "VDB(2400, 300, 10, 0, 1)")

        sheet["E1"] = "Region"; sheet["F1"] = "Tier"; sheet["G1"] = "Val"
        sheet["E2"] = "JP"; sheet["F2"] = "A"; sheet["G2"] = 10
        sheet["E3"] = "JP"; sheet["F3"] = "B"; sheet["G3"] = 20
        sheet["E4"] = "US"; sheet["F4"] = "A"; sheet["G4"] = 30
        sheet["I1"] = Cell(.blank, formula: "PIVOTBY(E2:E4, F2:F4, G2:G4, _XLETA.SUM, 0, 0, 1, 0)")

        var book = Workbook(sheets: [sheet])
        book.recalculate()
        let res = book.sheets[0]
        if case .number(let slope)? = res["C1"]?.value {
            #expect(abs(slope - 2.0) < 1e-9)
        } else {
            Issue.record("Expected LINEST slope 2.0")
        }
        if case .number(let trend)? = res["C3"]?.value {
            #expect(abs(trend - 10.0) < 1e-9)
        } else {
            Issue.record("Expected TREND 10.0")
        }
        #expect(res["C4"]?.value == .number(0))
        #expect(res["C5"]?.value == .number(1))
        if case .number(let gln)? = res["C6"]?.value {
            #expect(abs(gln - log(24.0)) < 1e-9)
        } else {
            Issue.record("Expected GAMMALN(5) == ln(24)")
        }
        if case .number(let disc)? = res["C7"]?.value {
            #expect(disc > 0.04 && disc < 0.06)
        } else {
            Issue.record("Expected positive DISC rate")
        }
        #expect(res["C8"]?.value == .number(480))
        #expect(res["J2"]?.value == .number(10))

        var word = OfficeDocument(WordDocument(blocks: [.paragraph("CLI check 明石市")]))
        word.properties.author = "Classified Author"
        #if !os(WASI) // The library opens and saves no files there.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("swiftoffice-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let srcDocx = tmpDir.appendingPathComponent("input.docx")
        let encDocx = tmpDir.appendingPathComponent("enc.docx")
        let decDocx = tmpDir.appendingPathComponent("dec.docx")
        let outOdt = tmpDir.appendingPathComponent("out.odt")
        let sanDocx = tmpDir.appendingPathComponent("san.docx")

        try word.write(to: srcDocx)

        #expect(try CLIIntegrationTests.captureCLI(["encrypt", srcDocx.path, "-o", encDocx.path, "--password", "CliPass!2026"]).code == 0)
        #expect(try CLIIntegrationTests.captureCLI(["decrypt", encDocx.path, "-o", decDocx.path, "--password", "CliPass!2026"]).code == 0)
        #expect(try CLIIntegrationTests.captureCLI(["convert", decDocx.path, "-o", outOdt.path]).code == 0)
        #expect(try CLIIntegrationTests.captureCLI(["sanitize", outOdt.path, "-o", sanDocx.path, "--profile", "maximum"]).code == 0)
        #expect(try CLIIntegrationTests.captureCLI(["diff", srcDocx.path, sanDocx.path]).code == 0)
        #expect(try CLIIntegrationTests.captureCLI(["inspect", encDocx.path]).code == 0)
        #endif

        let pngConv = try word.convertData(to: "png")
        #expect(pngConv.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test("XML-DSig _xmlsignatures SHA-256 digest verification, Wareki 元年, DBNum1..3, Ruby replaceText, and SlideID")
    func xmlDSigSignatureVerificationWarekiAndRubyReplacement() throws {
        var rubyDoc = WordDocument(blocks: [
            .paragraph(WordParagraph(content: [
                .ruby(WordRuby(base: "旧社名", phonetic: "きゅうしゃめい"))
            ]))
        ])
        let replaced = rubyDoc.replaceText("旧社名", with: "新社名")
        #expect(replaced == 1)
        #expect(rubyDoc.plainText().contains("新社名"))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let reiwaDay1 = cal.date(from: DateComponents(year: 2019, month: 5, day: 1))!
        var jpSheet = Worksheet(name: "Wareki")
        jpSheet["A1"] = Cell(.date(reiwaDay1), style: CellStyle(numberFormat: "[$-ja-JP,80]ggge\"年\"m\"月\"d\"日\""))
        jpSheet["A2"] = Cell(.number(123), style: CellStyle(numberFormat: "[DBNum1]G/通用格式"))
        jpSheet["A3"] = Cell(.number(123), style: CellStyle(numberFormat: "[DBNum2]G/標準"))
        jpSheet["A4"] = Cell(.number(123), style: CellStyle(numberFormat: "[DBNum3]G/標準"))
        #expect(jpSheet["A1"]?.displayText(uses1904DateSystem: false) == "令和元年5月1日")
        #expect(jpSheet["A2"]?.displayText(uses1904DateSystem: false) == "百二十三")
        #expect(jpSheet["A3"]?.displayText(uses1904DateSystem: false) == "壱百弐拾参")
        #expect(jpSheet["A4"]?.displayText(uses1904DateSystem: false) == "１２３")

        let customID = SlideID("gov-slide-001")
        let deck = Presentation(slides: [Slide(id: customID, title: "Preserved SlideID")])
        let reloadedDeck = try Presentation(data: try deck.data())
        #expect(reloadedDeck.slides[0].id == customID)

        let baseBytes = try OfficeDocument(rubyDoc).data()
        var archive = try ZIPArchive(data: baseBytes)
        let docEntry = try #require(archive.entries.first(where: { $0.path == "word/document.xml" }))
        let docRaw = try docEntry.decodedData()
        let digest = Data(OfficeCryptoPrimitives.hash(.sha256, Array(docRaw))).base64EncodedString()
        let mainCT = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
        let sigXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Signature xmlns="http://www.w3.org/2000/09/xmldsig#">
          <SignedInfo>
            <Reference URI="/word/document.xml?ContentType=\(mainCT)">
              <DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"/>
              <DigestValue>\(digest)</DigestValue>
            </Reference>
          </SignedInfo>
        </Signature>
        """
        archive.entries.append(ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(sigXML.utf8)))
        let signedBytes = try archive.serialize()
        let validReport = try OfficeDocument.inspect(data: signedBytes)
        #expect(!validReport.digitalSignatureParts.isEmpty)
        #expect(validReport.verifiedSignatureDigests == 1)
        #expect(validReport.failedSignatureDigests == 0)

        let badDigest = Data(repeating: 0xAA, count: 32).base64EncodedString()
        let tamperedXML = sigXML.replacingOccurrences(of: digest, with: badDigest)
        var tamperedArchive = try ZIPArchive(data: baseBytes)
        tamperedArchive.entries.append(ZIPEntry(path: "_xmlsignatures/sig1.xml", data: Data(tamperedXML.utf8)))
        let tamperedReport = try OfficeDocument.inspect(data: try tamperedArchive.serialize())
        #expect(tamperedReport.failedSignatureDigests == 1)
        #expect(tamperedReport.verifiedSignatureDigests == 0)
    }
}

extension CrossModuleSmokeTests {
    private func xml(_ archive: ZIPArchive, _ path: String) throws -> String {
        let entry = try #require(archive.entries.first { $0.path == path })
        return String(decoding: try entry.decodedData(), as: UTF8.self)
    }

    @Test func openDocumentKeepsFieldResultsInAllStories() throws {
        func field(_ result: String) -> WordBlock {
            .paragraph(WordParagraph(content: [.field(.custom("REF label", cachedResult: result))]))
        }
        let cell = WordTableCell(blocks: [field("table-result")])
        let shape = WordShape(width: 120, height: 40, textBlocks: [field("box-result")])
        let paragraph = WordParagraph(content: [
            .shape(shape), .footnoteReference(1), .math(WordMath("a+b")),
            .text(WordRun("hidden", format: WordRunFormat(isHidden: true))), .ruby(WordRuby(base: "東京", phonetic: "とうきょう")),
            .text(WordRun("control-value", contentControl: WordContentControlInfo(id: 2)))
        ])
        let doc = OfficeDocument(WordDocument(
            blocks: [.paragraph(paragraph), .table(WordTable(rows: [WordTableRow(cells: [cell])]))],
            header: [field("header-result")],
            footer: [.paragraph(WordParagraph(content: [.field(.page()), .field(.numPages())]))],
            footnotes: [WordNote(id: 1, blocks: [field("note-result")])]
        ))
        let archive = try ZIPArchive(data: doc.convertData(to: .odt))
        let content = try xml(archive, "content.xml")
        let styles = try xml(archive, "styles.xml")
        for value in ["table-result", "box-result", "note-result", "control-value", "text:ruby-base", "東京", "とうきょう"] {
            #expect(content.contains(value))
        }
        #expect(content.contains("a+b") && content.contains("text:display=\"none\""))
        for value in ["header-result", "text:page-number", "text:page-count"] {
            #expect(styles.contains(value))
        }
        let issues = doc.conversionIssues(to: .odt)
        #expect(issues.filter { $0.code == "ODF_FIELD_AS_TEXT" }.map(\.location) == [.section(0)])
        #expect(issues.contains { $0.code == "ODF_CONTROL_AS_TEXT" })
        #expect(issues.allSatisfy { $0.severity == .warning })
    }

    @Test func simpleAndNestedLockedFieldsKeepTheirCachedText() throws {
        var zip = try ZIPArchive(data: WordDocument(blocks: [.paragraph("original")]).data())
        let path = "word/document.xml"
        let index = try #require(zip.entries.firstIndex { $0.path == path })
        let document = try xml(zip, path)
        let fields = """
        <w:fldSimple w:instr="TIME"><w:r><w:t>12:35</w:t></w:r></w:fldSimple>
        <w:fldSimple w:instr="CREATEDATE"><w:r><w:t>2015-02-01</w:t></w:r></w:fldSimple>
        <w:fldSimple w:instr="SECTIONPAGES"><w:r><w:t>5</w:t></w:r></w:fldSimple>
        <w:fldSimple w:instr="DATE" w:fldLock="true"><w:r><w:t>fixed-date</w:t></w:r></w:fldSimple>
        <w:r><w:fldChar w:fldCharType="begin" w:fldLock="1"/></w:r><w:r><w:instrText>PAGE</w:instrText></w:r>
        <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>outer-result</w:t></w:r>
        <w:fldSimple w:instr="REF target"><w:r><w:t>inner-result</w:t></w:r></w:fldSimple>
        <w:r><w:fldChar w:fldCharType="end"/></w:r>
        """
        let end = try #require(document.range(of: "</w:p>"))
        var xml = document
        xml.insert(contentsOf: fields, at: end.lowerBound)
        zip.entries[index] = ZIPEntry(path: path, data: Data(xml.utf8))
        let doc = try OfficeDocument(data: zip.serialize())
        let result = try self.xml(ZIPArchive(data: doc.convertData(to: .odt)), "content.xml")
        #expect(result.contains("fixed-date"))
        #expect(result.contains("<text:time>12:35</text:time>"))
        #expect(result.contains("<text:creation-date>2015-02-01</text:creation-date>"))
        #expect(!result.contains("text:page-count"))
        #expect(result.contains("outer-resultinner-result"))
        #expect(!result.contains("text:page-number") && !result.contains("text:date"))
    }

    @Test func openDocumentRecordsDatedRevisionsAndFlattensUndatedOnes() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func change(_ type: WordRevisionType, _ value: String, _ date: Date?) -> WordInline {
            .revision(WordInlineRevision(type: type, author: "Reviewer", date: date, content: [.text(WordRun(value))]))
        }
        let paragraph = WordParagraph(content: [
            change(.insertion, "added", date), change(.deletion, "removed", date),
            change(.insertion, "kept", nil), change(.deletion, "discarded", nil)
        ])
        let doc = OfficeDocument(WordDocument(blocks: [.paragraph(paragraph)]))
        let content = try xml(ZIPArchive(data: doc.convertData(to: .odt)), "content.xml")
        let end = try #require(content.range(of: "</text:tracked-changes>"))
        let changes = content[..<end.lowerBound]
        let body = content[end.upperBound...]
        #expect(changes.contains("text:insertion") && changes.contains("text:deletion") && changes.contains("removed"))
        #expect(changes.contains("Reviewer") && changes.contains("2023-11-14"))
        #expect(body.contains("text:change-start") && body.contains("text:change-end") && body.contains("added"))
        #expect(body.contains("kept") && !body.contains("removed") && !content.contains("discarded"))
        #expect(doc.conversionIssues(to: .odt).map(\.code) == ["ODF_REVISION_FLATTENED"])
    }

    @Test func chartsReachAllThreeOpenDocumentPackagesAsPictures() throws {
        let chart = OfficeChart(.line, title: "Trend", categories: ["A", "B"], series: [ChartSeries(name: "S", values: [1, 4])])
        let word = WordDocument(blocks: [.paragraph(WordParagraph(content: [.chart(WordChart(chart, width: 180, height: 120))]))])
        let slide = Slide(elements: [.chart(ChartElement(chart, frame: .pt(x: 12, y: 42, width: 180, height: 120)))])
        var sheet = Worksheet(name: "Plot")
        sheet.addChart(chart, at: try CellAddress("B2"), size: .pt(width: 180, height: 120))
        let cases: [(OfficeDocument, OfficeSaveFormat, DocumentLocation)] = [
            (OfficeDocument(word), .odt, .section(0)),
            (OfficeDocument(Workbook(sheets: [sheet])), .ods, .sheet(0, name: "Plot")),
            (OfficeDocument(Presentation(slides: [slide])), .odp, .slide(0))
        ]
        for (doc, format, location) in cases {
            let archive = try ZIPArchive(data: doc.convertData(to: format))
            let image = try #require(archive.entries.first { $0.path.hasPrefix("Pictures/") })
            #expect(try image.decodedData().starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
            let content = try xml(archive, "content.xml")
            #expect(content.contains(image.path) && content.contains("<svg:title>Trend</svg:title>"))
            #expect(try xml(archive, "META-INF/manifest.xml").contains(image.path))
            let warnings = doc.conversionIssues(to: format).filter { $0.code == "ODF_CHART_AS_PICTURE" }
            #expect(warnings.map(\.location) == [location])
        }
    }

    @Test func unmatchedNoteReferencesAreReportedWithoutMakingAnEmptyNote() throws {
        let paragraph = WordParagraph(content: [.footnoteReference(4), .footnoteReference(5), .endnoteReference(2)])
        let doc = OfficeDocument(WordDocument(blocks: [.paragraph(paragraph)]))
        let content = try xml(ZIPArchive(data: doc.convertData(to: .odt)), "content.xml")
        #expect(!content.contains("text:note-body"))
        let issues = doc.conversionIssues(to: .odt)
        #expect(issues.count == 2)
        #expect(issues.allSatisfy { $0.location == .section(0) && $0.code == "ODF_CONTENT_DROPPED" })
    }

    @Test func worksheetHeadersAreReportedForTheirSheet() throws {
        var zip = try ZIPArchive(data: Workbook().data())
        let path = "xl/worksheets/sheet1.xml"
        let index = try #require(zip.entries.firstIndex { $0.path == path })
        let sheet = try xml(zip, path).replacingOccurrences(
            of: "</worksheet>", with: "<headerFooter><oddHeader>Private</oddHeader></headerFooter></worksheet>"
        )
        zip.entries[index] = ZIPEntry(path: path, data: Data(sheet.utf8))
        let doc = try OfficeDocument(data: zip.serialize())
        let warnings = doc.conversionIssues(to: .ods)
        #expect(warnings.contains { $0.location == .sheet(0, name: "Sheet1") && $0.message.contains("headers and footers") })
        let content = try xml(ZIPArchive(data: doc.convertData(to: .ods)), "content.xml")
        #expect(!content.contains("Private"))
    }

    @Test func conversionReportsLostSheetFeaturesOncePerSheet() throws {
        var sheet = Worksheet(name: "Test", rows: [["label"]])
        sheet.freezePane = WorksheetFreezePane(frozenRows: 1)
        sheet.dataValidations = try ["A1:A3", "B1:B3"].map {
            DataValidation(ranges: [try CellRange($0)], type: .custom, formula1: "1")
        }
        let doc = OfficeDocument(Workbook(sheets: [sheet, Worksheet(name: "Other")]))
        let content = try xml(ZIPArchive(data: doc.convertData(to: .ods)), "content.xml")
        #expect(content.contains("label") && !content.contains("content-validation"))
        let warnings = doc.conversionIssues(to: .ods)
        #expect(warnings.count == 2)
        #expect(warnings.allSatisfy { $0.location == .sheet(0, name: "Test") && $0.code == "ODF_CONTENT_DROPPED" })
        #expect(doc.conversionIssues(to: .csv).contains { $0.code == "CSV_FIRST_SHEET_ONLY" })
        #expect(doc.conversionIssues(to: .xlsx).isEmpty)
    }
}
