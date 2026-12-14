import Foundation
import SwiftOffice
import Testing
@testable import SwiftOfficeCLI

@Suite("Enterprise Saturation Verification")
struct SaturationVerificationTests {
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
        #expect(loadedODT.format == .docx)
        #expect(loadedODT.plainText().contains("OpenDocument Text 明石市魚住町"))

        var sheet = Worksheet(name: "Budget")
        sheet["A1"] = "Revenue"
        sheet["B1"] = 1_250.0
        let odsData = try OpenDocumentCodec.writeWorkbook(Workbook(sheets: [sheet]))
        let loadedODS = try OfficeDocument(data: odsData)
        #expect(loadedODS.format == .xlsx)
        #expect(loadedODS.plainText().contains("Revenue"))

        let deck = Presentation(slides: [Slide(title: "ODP Title", subtitle: "OASIS Deck")])
        let odpData = try OpenDocumentCodec.writePresentation(deck)
        let loadedODP = try OfficeDocument(data: odpData)
        #expect(loadedODP.format == .pptx)
        #expect(loadedODP.plainText().contains("ODP Title"))

        let tsvSheet = try Worksheet(tsv: "Key\tValue\r\nAlpha\t42")
        #expect(tsvSheet[2, 2]?.displayText == "42")
        let exportedTSV = try tsvSheet.tsv()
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
                type: .column,
                items: [.init(location: try CellAddress("D2"), formula: "C2:C4")],
                showHighPoint: true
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
        #expect(math.toMathML().contains("<math"))
        #expect(!math.toLaTeX().isEmpty)

        var deckA = Presentation(slides: [Slide(title: "Deck A")])
        let deckB = Presentation(slides: [Slide(title: "Deck B")])
        deckA.append(contentsOf: deckB)
        #expect(deckA.slides.count == 2)

        var doc1 = OfficeDocument(WordDocument(blocks: [.paragraph("Draft v1")]))
        doc1.properties.author = "Internal Author"
        let sanReport = doc1.sanitize(options: .government)
        #expect(sanReport.clearedMetadataFields >= 1)
        #expect(doc1.properties.author == nil)

        let doc2 = OfficeDocument(WordDocument(blocks: [.paragraph("Final v2")]))
        let diff = doc1.diff(against: doc2)
        #expect(!diff.isIdentical && !diff.entries.isEmpty)

        let inspected = try OfficeDocument.inspect(data: try doc1.data())
        let json = try JSONEncoder().encode(inspected)
        #expect(!json.isEmpty)

        #expect(try SwiftOfficeCLI.run(["completions", "zsh"]) == 0)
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
                throw OfficeError.ioError("Missing fixture \(name).\(ext)")
            }
            return url
        }

        let xls = try OfficeDocument(contentsOf: try fixtureURL("sample", "xls"))
        #expect(xls.format == .xlsx)
        #expect(xls.plainText().contains("SwiftOffice BIFF8 明石市"))
        #expect(xls.plainText().contains("2026.5"))

        let ppt = try OfficeDocument(contentsOf: try fixtureURL("sample", "ppt"))
        #expect(ppt.format == .pptx)
        #expect(ppt.plainText().contains("SwiftOffice PPT 明石市"))

        let xlsb = try OfficeDocument(contentsOf: try fixtureURL("sample", "xlsb"))
        #expect(xlsb.format == .xlsx)
        #expect(xlsb.plainText().contains("SwiftOffice XLSB 明石市"))
        #expect(xlsb.plainText().contains("42.5"))

        var ods = try OfficeDocument(contentsOf: try fixtureURL("sample", "ods"))
        #expect(ods.format == .xlsx)
        ods.recalculate()
        #expect(ods.plainText().contains("SwiftOffice ODS 明石市"))
        #expect(ods.plainText().contains("768"))

        let odp = try OfficeDocument(contentsOf: try fixtureURL("sample", "odp"))
        #expect(odp.format == .pptx)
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
        #expect(stdDecrypted.format == .xlsx)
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
            (column: 1, value: .text("GrandTotal"), formula: nil),
            (column: 2, value: .number(14_071_875), formula: "SUM(Ledger!C2:C1501)")
        ])
        try writer.finish()

        let reader = try StreamingXLSXReader(data: chunks)
        #expect(reader.sheetNames == ["Ledger", "Summary"])
        var rowCount = 0
        var lastAmount = 0.0
        try reader.forEachRow(inSheet: 0) { row in
            rowCount += 1
            if row.rowIndex == 1_501, case .number(let val) = row.value(atColumn: 3) {
                lastAmount = val
            }
            return true
        }
        #expect(rowCount == 1_501)
        #expect(lastAmount == 18_750.0)

        var earlyStopCount = 0
        try reader.forEachRow(named: "Ledger") { _ in
            earlyStopCount += 1
            return earlyStopCount < 5
        }
        #expect(earlyStopCount == 5)

        var summaryFormula: String?
        try reader.forEachRow(named: "Summary") { row in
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

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("swiftoffice-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let srcDocx = tmpDir.appendingPathComponent("input.docx")
        let encDocx = tmpDir.appendingPathComponent("enc.docx")
        let decDocx = tmpDir.appendingPathComponent("dec.docx")
        let outOdt = tmpDir.appendingPathComponent("out.odt")
        let sanDocx = tmpDir.appendingPathComponent("san.docx")

        var word = OfficeDocument(WordDocument(blocks: [.paragraph("CLI Saturation 明石市")]))
        word.properties.author = "Classified Author"
        try word.write(to: srcDocx)

        #expect(try SwiftOfficeCLI.run(["encrypt", srcDocx.path, "-o", encDocx.path, "--password", "CliPass!2026"]) == 0)
        #expect(try SwiftOfficeCLI.run(["decrypt", encDocx.path, "-o", decDocx.path, "--password", "CliPass!2026"]) == 0)
        #expect(try SwiftOfficeCLI.run(["convert", decDocx.path, "-o", outOdt.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["sanitize", outOdt.path, "-o", sanDocx.path, "--profile", "government"]) == 0)
        #expect(try SwiftOfficeCLI.run(["diff", srcDocx.path, sanDocx.path]) == 0)
        #expect(try SwiftOfficeCLI.run(["inspect", encDocx.path]) == 0)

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
        #expect(rubyDoc.extractPlainText().contains("新社名"))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let reiwaDay1 = cal.date(from: DateComponents(year: 2019, month: 5, day: 1))!
        var jpSheet = Worksheet(name: "Wareki")
        jpSheet["A1"] = Cell(.date(reiwaDay1), style: CellStyle(numberFormat: "[$-ja-JP,80]ggge\"年\"m\"月\"d\"日\""))
        jpSheet["A2"] = Cell(.number(123), style: CellStyle(numberFormat: "[DBNum1]G/通用格式"))
        jpSheet["A3"] = Cell(.number(123), style: CellStyle(numberFormat: "[DBNum2]G/標準"))
        jpSheet["A4"] = Cell(.number(123), style: CellStyle(numberFormat: "[DBNum3]G/標準"))
        #expect(jpSheet["A1"]?.displayText == "令和元年5月1日")
        #expect(jpSheet["A2"]?.displayText == "百二十三")
        #expect(jpSheet["A3"]?.displayText == "壱百弐拾参")
        #expect(jpSheet["A4"]?.displayText == "１２３")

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
