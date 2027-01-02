import Foundation
import SwiftOffice
import Testing

@Suite("Public document API")
struct PublicAPITests {
    private func expectBlocked(_ data: Data) throws {
        do {
            _ = try OfficeDocument(data: data)
            Issue.record("Active content must require opt-in")
        } catch OfficeError.macrosNotAllowed {
            return
        }
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func inspectLocalDocumentHonorsLimits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("example.docx")
        let bytes = try WordDocument(blocks: [.paragraph("Local")]).data()
        try bytes.write(to: url)
        let report = try OfficeDocument.inspect(contentsOf: url)
        #expect(report.detectedFormat == .docx)
        #expect(report.parts.contains { $0.hasSuffix("word/document.xml") })
        do {
            _ = try OfficeDocument.inspect(contentsOf: url, limits: SecurityLimits(maxArchiveSize: bytes.count - 1))
            Issue.record("Expected inspection to enforce the archive size limit")
        } catch OfficeError.limitExceeded {
            return
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func convertingToAFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = OfficeDocument.word(WordDocument(blocks: [.paragraph("Text")]))
        for (name, format, start) in [("a.odt", nil, "PK"), ("a.pdf", nil, "%PDF"), ("a.backup", OfficeSaveFormat.docx, "PK")] {
            let file = folder.appendingPathComponent(name)
            try document.convert(to: file, format: format)
            #expect(try Data(contentsOf: file).starts(with: Data(start.utf8)), "\(name)")
        }
        for name in ["a", "a.xlsx", "a.unknown"] {
            #expect(throws: OfficeError.self) { try document.convert(to: folder.appendingPathComponent(name)) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }
    #endif

    @Test func typedConversionsAndInspection() throws {
        let document = OfficeDocument.word(WordDocument(blocks: [.paragraph("Text")]))
        let bytes = try document.convertData(to: .dotx)
        let report = try OfficeDocument.inspect(data: bytes)
        #expect(report.detectedFormat == .dotx)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        #expect(json["detectedFormat"] as? String == "dotx")
        #expect(try document.convertData(to: "text") == Data("Text".utf8))
        do {
            _ = try document.convertData(to: .xlsx)
            Issue.record("Word cannot be saved as a workbook")
        } catch OfficeError.unsupportedConversion {
            // Expected for a different document family.
        }
        #expect(throws: OfficeError.self) { try Workbook(data: bytes) }
    }

    @Test func templatesCheckThePayloadAsWellAsTheDeclaredFormat() throws {
        let documents: [(OfficeDocument, String, String, String)] = [
            (.word(WordDocument(blocks: [.paragraph("x")])), "dotx", "dotm", "/word/vbaProject.bin"),
            (.spreadsheet(Workbook(sheets: [Worksheet(name: "S")])), "xltx", "xltm", "/xl/macrosheets/sheet1.xml"),
            (.presentation(Presentation(slides: [Slide(title: "x")])), "potx", "potm", "/ppt/vbaProject.bin")
        ]
        for (document, plain, macro, path) in documents {
            let template = try document.convertData(to: plain)
            #expect(try OfficeDocument(data: template).format == document.format)
            var package = try OPCPackage(data: template)
            package.setBinaryPart(path, contentType: "application/octet-stream", data: Data([1]))
            for input in try [document.convertData(to: macro), package.serialize()] {
                try expectBlocked(input)
                #expect(try OfficeDocument(data: input, allowMacros: true).format == document.format)
            }
        }
    }

    @Test func embeddedControlsAreReportedSeparatelyFromMacros() throws {
        let inputs: [(OfficeDocument, String)] = [
            (.word(WordDocument(blocks: [.paragraph("x")])), "/word/activeX/activeX1.bin"),
            (.spreadsheet(Workbook(sheets: [Worksheet(name: "S")])), "/xl/activeX/activeX1.bin")
        ]
        for (document, path) in inputs {
            var package = try OPCPackage(data: document.data())
            package.setBinaryPart(path, contentType: "application/vnd.ms-office.activeX", data: Data([1]))
            let data = try package.serialize()
            #expect(try OfficeDocument(data: data, allowMacros: false).format == document.format)
            let report = try OfficeDocument.inspect(data: data)
            #expect(report.hasActiveXOrOLE && !report.hasVBAMacros)
        }
    }

    @Test func openDocumentScriptsRequireOptInEvenInTemplates() throws {
        let document = OfficeDocument.word(WordDocument(blocks: [.paragraph("Body")]))
        for suffix in ["", "-template"] {
            var zip = try ZIPArchive(data: document.convertData(to: "odt"))
            let index = try #require(zip.entries.firstIndex { $0.path == "mimetype" })
            let mime = "application/vnd.oasis.opendocument.text" + suffix
            zip.entries[index] = ZIPEntry(path: "mimetype", data: Data(mime.utf8), compress: false)
            zip.entries.append(ZIPEntry(path: "Basic/Standard/Module1.xml", data: Data("<module/>".utf8)))
            let input = try zip.serialize()
            try expectBlocked(input)
            #expect(try OfficeDocument(data: input, allowMacros: true).plainText().contains("Body"))
        }
    }

    @Test func commentMetadataAndPreviewJSON() throws {
        let date = Date(timeIntervalSince1970: 1_797_292_800)
        let slide = SlideComment(author: "Ada", initials: "AL", text: "ok", date: date)
        let data = try JSONEncoder().encode(slide)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["author"] as? String == "Ada")
        #expect(json["initials"] as? String == "AL")
        #expect(json["date"] as? String == "2026-12-15T00:00:00Z")
        #expect(try JSONDecoder().decode(SlideComment.self, from: data) == slide)
    }

    @Test(arguments: WorksheetVisibility.allCases) func hiddenSheetsStayHiddenInJSON(visibility: WorksheetVisibility) throws {
        var sheet = Worksheet(name: "S")
        sheet.visibility = visibility
        let data = try JSONEncoder().encode(sheet)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["visibility"] as? String == visibility.rawValue && json["isHidden"] == nil)
        let decoded = try JSONDecoder().decode(Worksheet.self, from: data)
        #expect(decoded == sheet && decoded.visibility == visibility && decoded.isHidden == sheet.isHidden)
    }

    @Test func sanitizeOptionsHaveOneKeyPerProperty() throws {
        let options = try JSONDecoder().decode(SanitizeOptions.self, from: Data(#"{"removesHiddenContent":true}"#.utf8))
        #expect(options == SanitizeOptions(removesHiddenContent: true))
        let flags = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Bool])
        #expect(Set(flags.keys) == Set(Mirror(reflecting: options).children.compactMap(\.label)))
    }
}

extension PublicAPITests {
    @Test func csvOptionsApplyToStringsAndBytes() throws {
        let options = DelimitedTextOptions(separator: "、", writesUTF8BOM: true, lineEnding: .lf)
        let text = "x、42\n=2+2、2026-12-15"
        let book = try Workbook(csv: Data(text.utf8), options: options)
        #expect(book.sheets[0]["B1"]?.value == .number(42))
        #expect(try book.csv(options: options) == "\u{FEFF}x、42\n'=2+2、2026-12-15T00:00:00Z")
        #expect(try Workbook(csv: text, options: options) == book)
        let sjis = Data([0x8E, 0x81, 0x96, 0xBC, 0x2C, 0x33])
        #expect(try Worksheet(csv: sjis)["A1"]?.value == .text("氏名"))
        #expect(throws: OfficeError.invalidCSV) { try book.csv(options: .init(separator: "\"")) }
        #expect(throws: OfficeError.invalidCSV) { try Worksheet(csv: text, options: .init(separator: "\n")) }
    }

    @Test func formulaEscapingIsExplicit() throws {
        let sheet = Worksheet(name: "S", rows: [["+10", "-20", "@name", "  =1"]])
        #expect(try sheet.csv() == "'+10,'-20,'@name,'  =1")
        #expect(try sheet.csv(options: .init(formulaEscaping: .formulasOnly)) == "+10,-20,'@name,'  =1")
        #expect(try sheet.csv(options: .init(formulaEscaping: .none)) == "+10,-20,@name,  =1")
        let restored = try Worksheet(csv: sheet.csv(), options: .init(unescapesProtectedFormulas: true))
        #expect(restored.cells == sheet.cells)
    }
}

extension PublicAPITests {
    @Test func rowsCoverTheUsedRangeAndKeepGaps() throws {
        var sheet = Worksheet(name: "S")
        #expect(sheet.rows.isEmpty)
        let header = CellStyle(isBold: true)
        sheet["B3"] = Cell("Item", style: header)
        sheet["D5"] = Cell(12, style: header)
        let values: [CellValue] = ["text", 1, 1.25, true]
        #expect(values == [.text("text"), .number(1), .number(1.25), .boolean(true)])
        let rows = Array(sheet.rows)
        #expect(rows.count == 3)
        #expect(rows[0] == [Cell(.text("Item"), style: header), nil, nil])
        #expect(rows[1] == [nil, nil, nil])
        #expect(rows[2] == [nil, nil, Cell(.number(12), style: header)])
        sheet["XFD1048576"] = true
        #expect(sheet.rows.count == 1_048_574)
    }

    @Test func oneConversionReturnsItsOutputAndWarnings() throws {
        let formula = Cell(.number(3), formula: "1+2")
        let data = Worksheet(name: "Data", rows: [["Sum", formula]])
        let doc = OfficeDocument(Workbook(sheets: [data, Worksheet(name: "Other", rows: [["Omitted"]])]))
        let result: ConversionResult = try doc.conversion(to: .csv)
        let csv = try Worksheet(csv: result.data)
        #expect(csv["A1"]?.value == .text("Sum"))
        #expect(csv["B1"]?.displayText(uses1904DateSystem: false) == "3")
        #expect(csv.cells.count == 2)
        #expect(result.issues.map(\.code).sorted() == ["CSV_FIRST_SHEET_ONLY", "CSV_FORMULAS_AS_VALUES"])
        #expect(result.issues.first { $0.code == "CSV_FORMULAS_AS_VALUES" }?.location == .sheet(0, name: "Data"))
    }

    @Test func strictTemplateRollsBackAndPartialApplicationReportsEveryToken() throws {
        var document = OfficeDocument(WordDocument(blocks: [.paragraph("{{A}} {{B}} {{A}} {{C}} {{B}}")]))
        let original = document
        let values = ["{{A}}": "Done", "{{Z}}": "unused", "{{D}}": "unused"]
        #expect(throws: OfficeError.self) { try document.applyTemplate(values, strict: true) }
        #expect(document == original)
        let result = try document.applyTemplate(values)
        #expect(result.replacements == 2)
        #expect(result.unresolvedTokens == ["{{B}}", "{{C}}"])
        #expect(result.unusedKeys == ["{{D}}", "{{Z}}"])
        #expect(document.plainText() == "Done {{B}} Done {{C}} {{B}}")
        let remaining = try document.applyTemplate(["{{B}}": "B", "{{C}}": "C"], strict: true)
        #expect(remaining.replacements == 3 && remaining.unresolvedTokens.isEmpty)
        #expect(document.plainText() == "Done B Done C B")
    }

    @Test func tokensAreDistinctAndReadyForReplacement() throws {
        var sheet = Worksheet(name: "S", rows: [["{{ A }}", "{{B}}", "{{ A }}"], ["{{split", "here}}"], ["{{bad{{B}}", "{{unclosed"]])
        sheet.comments[try CellAddress("C1")] = CellComment(text: "{{C}}")
        let slide = Slide(title: "{{ A }}", subtitle: "{{B}}", notes: "{{C}}")
        let inputs: [OfficeDocument] = [
            .word(WordDocument(blocks: [.paragraph("{{ A }} {{B}} {{C}}")])),
            .spreadsheet(Workbook(sheets: [sheet])),
            .presentation(Presentation(slides: [slide]))
        ]
        for var document in inputs {
            #expect(document.placeholders() == ["{{ A }}", "{{B}}", "{{C}}"])
            document.replaceText(Dictionary(uniqueKeysWithValues: document.placeholders().map { ($0, "ok") }))
            #expect(document.placeholders().isEmpty)
        }
    }

    @Test func onlySixDigitRGBColorsSave() throws {
        for raw in ["#a0B1c2", "a0B1c2"] {
            #expect(OfficeColor.hex(raw) == .rgb(160, 177, 194))
            let cell = Cell("ok", style: CellStyle(fontColor: .hex(raw)))
            let book = Workbook(sheets: [Worksheet(name: "S", rows: [[cell]])])
            #expect(!book.validate().hasErrors)
            #expect(try Workbook(data: book.data()).sheets[0]["A1"]?.style.fontColor == "A0B1C2")
        }
        for raw in ["red", "", "#abc", "12345678", "##FFFFFF", " FF0000", "+12345", "FF000G", "１２３４５６"] {
            let cell = Cell("bad", style: CellStyle(backgroundColor: .hex(raw)))
            let book = Workbook(sheets: [Worksheet(name: "S", rows: [[cell]])])
            #expect(book.validate().errors.contains { $0.code == "XLSX_INVALID_COLOR" })
            #expect(throws: OfficeError.self) { try book.data() }
            let slide = Slide(title: "Bad", background: .solid(.hex(raw).tinted(10)))
            let deck = Presentation(slides: [slide])
            #expect(deck.validate().errors.contains { $0.code == "PPTX_INVALID_COLOR" })
            #expect(throws: OfficeError.self) { try deck.data() }
        }
    }

    // MARK: What 1.0 promises

    @Test func anotherKindOfFileIsNamedAsSuch() throws {
        let word = try WordDocument(blocks: [.paragraph("Text")]).data()
        let deck = try Presentation(slides: [Slide(title: "Title")]).data()
        func check(_ open: () throws -> Void) {
            do {
                try open()
                Issue.record("Opened")
            } catch OfficeError.wrongFileType(_) {
            } catch {
                Issue.record(error)
            }
        }
        check { _ = try Workbook(data: word) }
        check { _ = try Workbook(data: deck) }
        check { _ = try StreamingXLSXReader(data: word) }
        check { _ = try StreamingXLSXReader(data: deck) }
        check { _ = try WordDocument(data: deck) }
        check { _ = try Presentation(data: word) }
    }

    @Test func aMissingSheetOrCellThrows() throws {
        let book = Workbook(sheets: [Worksheet(name: "S", rows: [["Text"]])])
        #expect(try book.displayText(at: "A1") == "Text")
        #expect(try book.displayText(onSheetNamed: "s", at: "A1") == "Text")
        func check(_ read: () throws -> String) {
            do {
                Issue.record("Read \(try read())")
            } catch OfficeError.invalidArgument(_) {
            } catch {
                Issue.record(error)
            }
        }
        check { try book.displayText(onSheetAt: 5, at: "A1") }
        check { try book.displayText(onSheetNamed: "None", at: "A1") }
        check { try book.displayText(at: "Z0") }
        check { try book.displayText(onSheetNamed: "S", at: "Z0") }
    }

    @Test func newFilesNameNobody() throws {
        let documents = [
            OfficeDocument(WordDocument(blocks: [.paragraph("Text")])), OfficeDocument(Workbook(sheets: [Worksheet(name: "S")])),
            OfficeDocument(Presentation(slides: [Slide(title: "Title")]))
        ]
        for document in documents {
            for saved in [document, try document.sanitized(options: .strict).document] {
                let properties = try OfficeDocument(data: saved.data()).properties
                #expect(properties.author == nil && properties.lastModifiedBy == nil, "\(document.format)")
                #expect(properties.created == nil && properties.modified == nil, "\(document.format)")
            }
        }
    }

    @Test func theJSONOfAWorkbookIsTheSameEveryTime() throws {
        var sheet = Worksheet(name: "S")
        for row in 1...30 { sheet["B\(row)"] = Cell(.number(Double(row))) }
        sheet.hiddenRows = Set(1...20)
        let first = try sheet.jsonData()
        for _ in 0..<5 { #expect(try JSONDecoder().decode(Worksheet.self, from: first).jsonData() == first) }
        let object = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect((object["cells"] as? [String: Any])?.keys.contains("B30") == true)
        #expect(object["hiddenRows"] as? [Int] == Array(1...20))
    }

    @Test func errorsOfNewerVersionsKeepTheirText() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S", rows: [[Cell(.error(.na)), 1]])]).data())
        let part = "/xl/worksheets/sheet1.xml"
        let xml = String(decoding: try #require(package.partData(part)), as: UTF8.self)
        #expect(xml.contains("#N/A"))
        for (text, expected) in [("#BUSY!", "#BUSY!"), ("banana", "#VALUE!")] {
            package.setBinaryPart(part, data: Data(xml.replacingOccurrences(of: "#N/A", with: text).utf8))
            var book = try Workbook(data: package.serialize())
            #expect(book.sheets[0]["A1"]?.value.errorValue?.rawValue == expected)
            #expect(try StreamingXLSXReader(data: package.serialize()).sheetNames == ["S"])
            book.sheets[0]["A1"]?.style.isBold = true
            #expect(try Workbook(data: book.data()).sheets[0]["A1"]?.value.errorValue?.rawValue == expected)
        }
        // Writers rely on it that the text of an error needs no escaping.
        for text in ["banana", "", "#", "#n/a", "#A</v><v>", "#A!\n", "=1", "#" + String(repeating: "A", count: 40)] {
            #expect(ExcelError(rawValue: text) == nil, "\(text)")
        }
        #expect(ExcelError(rawValue: "#N/A") == .na)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([ExcelError].self, from: Data(#"["banana"]"#.utf8)) }
    }

    @Test func unknownPlaceholdersAreReported() {
        func codes(_ kind: PlaceholderDescriptor.Kind) -> [String] {
            let box = TextBox("Text", frame: .inches(x: 1, y: 1, width: 4, height: 1), placeholder: .init(kind: kind))
            return Presentation(slides: [Slide(elements: [.textBox(box)])]).validate().errors.map(\.code)
        }
        #expect(codes(.init(rawValue: "banana")) == ["PPTX_INVALID_PLACEHOLDER"])
        #expect(codes(.body).isEmpty && codes(.centeredTitle).isEmpty)
    }
}
