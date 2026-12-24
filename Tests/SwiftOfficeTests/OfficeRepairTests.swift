import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
import SwiftPPTX
@testable import SwiftXLSX
import Testing

/// Faults that Microsoft's validator and `Scripts/validate-openxml/office-rules.py` found in saved files.
@Suite("Files that Office opens without a repair")
struct OfficeRepairTests {
    static func text(_ package: OPCPackage, _ path: String) throws -> String {
        String(decoding: try #require(package.partData(path)), as: UTF8.self)
    }

    static func names(of parent: String, in xml: String) throws -> [[String]] {
        var found: [[String]] = []
        func walk(_ element: SwiftOfficeCore.XMLElement) {
            if element.localName == parent { found.append(element.elementChildren.map(\.localName)) }
            element.elementChildren.forEach(walk)
        }
        walk(try XMLTreeParser.parse(Data(xml.utf8), partName: "part").root)
        return found
    }

    // MARK: Excel

    @Test("Fonts of cells and rules have their properties in the order of the schema")
    func fontOrder() throws {
        let style = CellStyle(
            fontName: "Arial", fontSize: 12, fontColor: "#FF0000", isBold: true, isItalic: true, isUnderlined: true, isStrikethrough: true
        )
        var sheet = Worksheet(name: "Data", rows: [[Cell(1, style: style), 2]])
        sheet.conditionalFormats = [ConditionalFormatRule(ranges: [try CellRange("A1:A1")], type: .duplicateValues, style: style)]
        let styles = try Self.text(OPCPackage(data: Workbook(sheets: [sheet]).data()), "/xl/styles.xml")
        let order = ["b", "i", "strike", "u", "sz", "color", "name"]
        let fonts = try Self.names(of: "font", in: styles)
        #expect(fonts.count == 3)
        for font in fonts { #expect(font == order.filter(font.contains)) }
    }

    @Test("Fonts inside alternate content keep their numbers when a cell is edited")
    func alternateFonts() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data", rows: [[1, 2]])]).data())
        let choice = #"<mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">"#
            + #"<mc:Choice xmlns:v="urn:vendor" Requires="v"><font><sz val="9"/></font></mc:Choice>"#
            + #"<mc:Fallback><font><b/><sz val="9"/></font></mc:Fallback></mc:AlternateContent>"#
        let styles = try Self.text(package, "/xl/styles.xml")
            .replacingOccurrences(of: "</fonts>", with: choice + "</fonts>")
            .replacingOccurrences(of: "</cellXfs>", with: #"<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0"/></cellXfs>"#)
        package.parts["/xl/styles.xml"] = Data(styles.utf8)
        let sheet = try Self.text(package, "/xl/worksheets/sheet1.xml").replacingOccurrences(of: #"r="A1""#, with: #"r="A1" s="1""#)
        package.parts["/xl/worksheets/sheet1.xml"] = Data(sheet.utf8)
        var book = try Workbook(data: package.serialize())
        #expect(book.sheets[0]["A1"]?.style.isBold == true)
        book.sheets[0]["B1"]?.style.isItalic = true
        let saved = try book.data()
        #expect(try Self.text(OPCPackage(data: saved), "/xl/styles.xml").contains("urn:vendor"))
        let again = try Workbook(data: saved)
        #expect(again.sheets[0]["A1"]?.style.isBold == true && again.sheets[0]["B1"]?.style.isItalic == true)
        #expect(again.sheets[0]["B1"]?.style.isBold == false)
    }

    /// A workbook whose cell uses the second cell style, and whose table has a format of its own.
    private func styledBook(font: String) throws -> Workbook {
        var sheet = Worksheet(name: "Data", rows: [["Item", "Amount"], ["a", 1]])
        sheet.tables = [SpreadsheetTable(
            name: "Sales", sheetName: "Data", range: try CellRange("A1:B2"), columnNames: ["Item", "Amount"]
        )]
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let xml = #"<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">"#
            + #"<fonts count="1"><font><sz val="11"/><name val="\#(font)"/></font></fonts>"#
            + #"<fills count="1"><fill><patternFill patternType="none"/></fill></fills><borders count="1"><border/></borders>"#
            + #"<cellStyleXfs count="2"><xf/><xf/></cellStyleXfs>"#
            + #"<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="1"/></cellXfs>"#
            + #"<dxfs count="1"><dxf><font><b/></font></dxf></dxfs></styleSheet>"#
        package.parts["/xl/styles.xml"] = Data(xml.utf8)
        let table = try Self.text(package, "/xl/tables/table1.xml")
            .replacingOccurrences(of: #"name="Amount""#, with: #"name="Amount" dataDxfId="0""#)
            .replacing(/<autoFilter ref="A1:B2"\/>/) { _ in
                #"<autoFilter ref="A1:B2"><filterColumn colId="0"><colorFilter dxfId="0"/></filterColumn></autoFilter>"#
            }
        package.parts["/xl/tables/table1.xml"] = Data(table.utf8)
        return try Workbook(data: package.serialize())
    }

    @Test("A rebuilt workbook has no numbers of cell styles and table formats that it left behind")
    func rebuiltStyles() throws {
        let clean = try OfficeDocument(styledBook(font: "Georgia")).sanitized(options: .maximum).document
        let package = try OPCPackage(data: clean.data())
        #expect(!(try Self.text(package, "/xl/styles.xml")).contains(#"xfId="1""#))
        #expect(!(try Self.text(package, "/xl/tables/table1.xml")).contains("dataDxfId"))
        #expect(!(try Self.text(package, "/xl/tables/table1.xml")).contains("filterColumn"))
        guard case .spreadsheet(let book) = clean else { throw OfficeError.invalidArgument("no workbook") }
        #expect(book.sheets[0]["A1"]?.style.fontName == "Georgia")
    }

    @Test("A workbook with an array formula of old can be rebuilt")
    func rebuiltArrayFormula() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data", rows: [[1, 2, 3]])]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let row = #"<row r="3"><c r="A3"><f t="array" ref="A3:B3">A1:B1*2</f><v>2</v></c><c r="B3"><v>4</v></c></row></sheetData>"#
        package.parts[path] = Data(try Self.text(package, path).replacingOccurrences(of: "</sheetData>", with: row).utf8)
        let clean = try OfficeDocument(data: package.serialize()).sanitized(options: .maximum).document
        #expect(try Self.text(OPCPackage(data: clean.data()), path).contains(#"<f t="array" ref="A3:B3">A1:B1*2</f>"#))
    }

    @Test("A cell from another workbook keeps its font, even if both workbooks number their formats alike")
    func foreignCell() throws {
        let source = try styledBook(font: "Georgia")
        var target = try styledBook(font: "Verdana")
        target.sheets[0]["C5"] = source.sheets[0]["A2"]
        let saved = try Workbook(data: target.data())
        #expect(saved.sheets[0]["C5"]?.style.fontName == "Georgia" && saved.sheets[0]["A2"]?.style.fontName == "Verdana")
    }

    @Test("Defined names that Excel deletes are reported and not saved",
        arguments: ["TAX2024", "Tax0001", "R1C1", "c", "two words", "1st", "a-b", ""])
    func invalidNames(name: String) throws {
        let book = Workbook(sheets: [Worksheet(name: "Data")], definedNames: [name: "1"])
        #expect(book.validate().errors.map(\.code) == ["XLSX_INVALID_NAME"])
        #expect(throws: OfficeError.self) { try book.data() }
    }

    @Test("Names with letters of any script, dots and backslashes are saved, and names cannot differ in case only")
    func validNames() throws {
        let names = ["Größe": "1", "税率": "2", "_a.b": "3", "\\x": "4", "Rate2": "5", "TAXES2024": "6"]
        let book = Workbook(sheets: [Worksheet(name: "Data")], definedNames: names)
        #expect(!book.validate().hasErrors)
        #expect(try Workbook(data: book.data()).definedNames == names)
        #expect(Workbook(sheets: [Worksheet(name: "Data")], definedNames: ["Rate": "1", "rate": "2"]).validate().hasErrors)
    }

    @Test("A table cannot be called like a cell in the notation R1C1")
    func tableName() {
        #expect(["R1C1", "rc", "C", "A1"].map { Workbook.sanitizeTableIdentifier($0, fallbackIndex: 1) } == ["_R1C1", "_rc", "_C", "_A1"])
    }

    @Test("A merged range of one cell is not written")
    func singleCellMerge() throws {
        var sheet = Worksheet(name: "Data", rows: [[1]])
        sheet.mergedRanges = [try CellRange("A1:A1"), try CellRange("B2:C3")]
        let xml = try Self.text(OPCPackage(data: Workbook(sheets: [sheet]).data()), "/xl/worksheets/sheet1.xml")
        #expect(xml.contains(#"<mergeCells count="1"><mergeCell ref="B2:C3"/></mergeCells>"#))
    }

    @Test("Texts that Excel would delete are reported and not saved")
    func lengths() throws {
        let long = String(repeating: "x", count: 256)
        func isAccepted(_ change: (inout Worksheet) throws -> Void) throws -> Bool {
            var sheet = Worksheet(name: "Data", rows: [[1]])
            try change(&sheet)
            let book = Workbook(sheets: [sheet])
            let isValid = !book.validate().errors.contains { $0.code == "XLSX_TEXT_TOO_LONG" }
            #expect(isValid == ((try? book.data()) != nil))
            return isValid
        }
        let range = [try CellRange("A1:A1")]
        #expect(try isAccepted { $0.dataValidations = [DataValidation(ranges: range, promptTitle: "a", prompt: String(long.dropLast()))] })
        #expect(try !isAccepted { $0.dataValidations = [DataValidation(ranges: range, promptTitle: String(long.prefix(33)))] })
        #expect(try !isAccepted { $0.dataValidations = [DataValidation(ranges: range, error: long)] })
        #expect(try !isAccepted { $0.dataValidations = [DataValidation(ranges: range, formula1: "\"\(long)\"")] })
        #expect(try !isAccepted { $0.comments = [try CellAddress("A1"): CellComment(text: String(repeating: "x", count: 32_768))] })
        #expect(try !isAccepted {
            $0.tables = [SpreadsheetTable(name: "T", sheetName: "Data", range: try CellRange("A1:A2"), columnNames: [long])]
        })
    }

    @Test("A table with only a header gets an empty data row")
    func headerOnlyTable() throws {
        var sheet = Worksheet(name: "Data", rows: [["a", "b"]])
        sheet.tables = [SpreadsheetTable(name: "T", sheetName: "Data", range: try CellRange("A1:B1"), columnNames: ["a", "b"])]
        let xml = try Self.text(OPCPackage(data: Workbook(sheets: [sheet]).data()), "/xl/tables/table1.xml")
        #expect(xml.matches(of: /ref="A1:B2"/).count == 2)
    }

    @Test("The drawing of notes in alternate content goes with the notes")
    func strictNotes() throws {
        var sheet = Worksheet(name: "Data", rows: [[1]])
        sheet.comments = [try CellAddress("A1"): CellComment(text: "note")]
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let xml = try Self.text(package, path).replacing(/<legacyDrawing [^>]*\/>/) { match in
            "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\" xmlns:v=\"urn:v\">"
                + "<mc:Choice Requires=\"v\">\(match.output)</mc:Choice></mc:AlternateContent>"
        }
        package.parts[path] = Data(xml.utf8)
        var book = try Workbook(data: package.serialize())
        #expect(book.sheets[0].comments.count == 1)
        book.sheets[0].comments = [:]
        #expect(!(try Self.text(OPCPackage(data: book.data()), path)).contains("legacyDrawing"))
    }

    @Test("Line breaks in the messages of a rule are read, counted and written as in cells")
    func validationLineBreaks() throws {
        let message = "a\n" + String(repeating: "x", count: 253)
        var sheet = Worksheet(name: "Data", rows: [[1]])
        sheet.dataValidations = [DataValidation(ranges: [try CellRange("A1:A1")], prompt: message, error: "b\nc_x000a_")]
        let data = try Workbook(sheets: [sheet]).data()
        #expect(try Self.text(OPCPackage(data: data), "/xl/worksheets/sheet1.xml").contains("prompt=\"a_x000a_xxx"))
        let rule = try Workbook(data: data).sheets[0].dataValidations.first
        #expect(rule?.prompt == message && rule?.error == "b\nc_x000a_")
    }

    @Test("Sparklines from right to left stay so")
    func sparklineDirection() throws {
        var sheet = Worksheet(name: "Data", rows: [[1, 2, 3]])
        let item = SparklineGroup.Item(location: try CellAddress("D1"), formula: "Data!A1:C1")
        sheet.sparklineGroups = [SparklineGroup(items: [item], isRightToLeft: true)]
        #expect(try Workbook(data: Workbook(sheets: [sheet]).data()).sheets[0].sparklineGroups.first?.isRightToLeft == true)
    }

    // MARK: OpenDocument

    static func openDocument(_ content: String, _ kind: String) throws -> Data {
        let spaces = ["office", "table", "text", "style"].map { "xmlns:\($0)=\"urn:oasis:names:tc:opendocument:xmlns:\($0):1.0\"" }
        let xml = "<office:document-content \(spaces.joined(separator: " ")) "
            + "xmlns:svg=\"urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0\" office:version=\"1.3\">\(content)"
            + "</office:document-content>"
        let type = "application/vnd.oasis.opendocument.\(kind)"
        let manifest = "<manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\">"
            + "<manifest:file-entry manifest:full-path=\"/\" manifest:media-type=\"\(type)\"/></manifest:manifest>"
        return try ZIPArchive(entries: [
            .init(path: "mimetype", data: Data(type.utf8), compress: false), .init(path: "content.xml", data: Data(xml.utf8)),
            .init(path: "META-INF/manifest.xml", data: Data(manifest.utf8))
        ]).serialize()
    }

    @Test("A name of an OpenDocument sheet that is a cell in Excel gets an underscore, also in formulas")
    func openDocumentNames() throws {
        let cell = { (formula: String) in
            "<table:table-row><table:table-cell table:formula=\"of:=\(formula)\" office:value-type=\"float\" office:value=\"7\"/>"
                + "</table:table-row>"
        }
        let data = try Self.openDocument(
            "<office:body><office:spreadsheet><table:table table:name=\"S\">\(cell("tax2024*2E5+[.B1]"))</table:table>"
                + "<table:named-expressions><table:named-expression table:name=\"tax2024\" table:expression=\"of:=7\"/>"
                + "</table:named-expressions></office:spreadsheet></office:body>", "spreadsheet"
        )
        guard case .spreadsheet(let book) = try OfficeDocument(data: data) else { throw OfficeError.invalidArgument("no workbook") }
        #expect(book.definedNames == ["_tax2024": "7"])
        #expect(book.sheets[0]["A1"]?.formula == "_tax2024*2E5+B1")
        #expect(!book.validate().hasErrors)
    }

    @Test("A cell with control characters is converted without them")
    func controlCharacters() throws {
        let book = Workbook(sheets: [Worksheet(name: "Data", rows: [[Cell(.text("a\u{0}b\u{B}c"))]])])
        guard case .spreadsheet(let again) = try OfficeDocument(data: OfficeDocument(book).convertData(to: .ods)) else {
            throw OfficeError.invalidArgument("no workbook")
        }
        #expect(again.sheets[0]["A1"]?.value == .text("abc"))
    }

    @Test("Text boxes of an OpenDocument note, comment or text box become paragraphs, and this is reported")
    func openDocumentTextBoxes() throws {
        let draw = "xmlns:draw=\"urn:oasis:names:tc:opendocument:xmlns:drawing:1.0\""
        func box(_ content: String) -> String {
            "<draw:frame \(draw) text:anchor-type=\"as-char\"><draw:text-box>\(content)</draw:text-box></draw:frame>"
        }
        let note = "<text:note text:note-class=\"footnote\"><text:note-body><text:p>Note\(box("<text:p>In note</text:p>"))</text:p>"
            + "</text:note-body></text:note>"
        let nested = box("<text:p>Outer\(box("<text:p>Inner</text:p>"))</text:p>")
        let data = try Self.openDocument(
            "<office:body><office:text><text:p>Text\(note)</text:p><text:p>\(nested)</text:p></office:text></office:body>", "text"
        )
        guard case .word(let word) = try OfficeDocument(data: data) else { throw OfficeError.invalidArgument("no text") }
        #expect(word.footnotes.first?.blocks.compactMap { if case .paragraph(let text) = $0 { text.plainText } else { nil } } == ["Note",
            "In note"])
        guard case .shape(let shape)? = word.paragraphs.last?.content.first else { throw OfficeError.invalidArgument("no text box") }
        #expect(shape.textBlocks.compactMap { if case .paragraph(let text) = $0 { text.plainText } else { nil } } == ["Outer", "Inner"])
        let report = word.validate()
        #expect(report.issues.contains { $0.code == "ODT_TEXT_BOX_UNPACKED" } && !report.hasErrors)
        #expect(throws: Never.self) { try word.data() }
    }

    @Test("A style name of OpenDocument does not turn into several names in Word")
    func openDocumentStyleName() throws {
        let data = try Self.openDocument(
            "<office:styles><style:style style:name=\"S\" style:display-name=\"Bulleted, indented\" style:family=\"paragraph\"/>"
                + "</office:styles><office:body><office:text><text:p text:style-name=\"S\">a</text:p></office:text></office:body>", "text"
        )
        let package = try OPCPackage(data: OfficeDocument(data: data).convertData(to: .docx))
        #expect(try Self.text(package, "/word/styles.xml").contains(#"<w:name w:val="Bulleted; indented"/>"#))
    }

    @Test("Of a list of fonts in OpenDocument, the first one is taken")
    func openDocumentFonts() throws {
        let data = try Self.openDocument(
            "<office:font-face-decls><style:font-face style:name=\"F\" svg:font-family=\"'Liberation Serif', 'Times New Roman'\"/>"
                + "</office:font-face-decls><office:automatic-styles><style:style style:name=\"T\" style:family=\"text\">"
                + "<style:text-properties style:font-name=\"F\"/></style:style></office:automatic-styles><office:body><office:text>"
                + "<text:p><text:span text:style-name=\"T\">a</text:span></text:p></office:text></office:body>", "text"
        )
        guard case .word(let word) = try OfficeDocument(data: data), case .text(let run)? = word.paragraphs.first?.content.first else {
            throw OfficeError.invalidArgument("no text")
        }
        #expect(run.format.fontName == "Liberation Serif")
    }

    // MARK: Word

    @Test("Notes, comments and text boxes that end with a table get a paragraph after it")
    func storiesEndWithParagraph() throws {
        let table = [WordBlock.table(WordTable([["a"]]))]
        let shape = WordShape(width: 50, height: 50, textBlocks: table)
        let document = WordDocument(
            blocks: [.paragraph(WordParagraph(content: [.shape(shape), .footnoteReference(1), .commentReference(0)]))],
            footnotes: [WordNote(id: 1, blocks: table)], comments: [WordComment(id: 0, author: "A", blocks: table)]
        )
        let package = try OPCPackage(data: document.data())
        for (part, story) in [("document", "txbxContent"), ("footnotes", "footnote"), ("comments", "comment")] {
            let stories = try Self.names(of: story, in: Self.text(package, "/word/\(part).xml"))
            #expect(!stories.isEmpty && stories.allSatisfy { $0.last == "p" }, "\(part): \(stories)")
        }
    }

    @Test("Every underline style has its name in the file format")
    func underlineNames() {
        let names = ["none", "single", "words", "double", "thick", "dotted", "dash", "dotDash", "dotDotDash", "wave"]
        #expect(WordUnderlineStyle.allCases.map(\.rawValue) == names)
    }

    @Test("A link holds the tracked change, and deleted fields have the names of deleted text")
    func linkInTrackedChange() throws {
        let content: [WordInline] = [
            .text(WordRun("a")), .text(WordRun("b", hyperlink: "https://example.com/")), .field(.page(cachedResult: "1"))
        ]
        for type in [WordRevisionType.insertion, .deletion] {
            let change = WordInlineRevision(type: type, author: "A", content: content)
            let data = try WordDocument(blocks: [.paragraph(WordParagraph(content: [.revision(change)]))]).data()
            let xml = try Self.text(OPCPackage(data: data), "/word/document.xml")
            let tag = type == .insertion ? "ins" : "del"
            #expect(try Self.names(of: "hyperlink", in: xml) == [[tag]])
            #expect(try !Self.names(of: tag, in: xml).contains { $0.contains("hyperlink") })
            #expect(xml.contains("<w:t ") == (type == .insertion) && xml.contains("<w:instrText") == (type == .insertion))
            let ids = xml.matches(of: /<w:(?:ins|del) w:id="(\d+)"/).map { String($0.1) }
            #expect(ids.count == 3 && Set(ids).count == 3)
            let again = try WordDocument(data: data)
            #expect(again.acceptingAllRevisions().plainText().contains("ab") == (type == .insertion))
            #expect(again.rejectingAllRevisions().plainText().contains("ab") == (type == .deletion))
        }
    }

    @Test("Tables and rows without cells are left out")
    func emptyTables() throws {
        let tables = [WordTable(), WordTable(rows: [WordTableRow()]),
            WordTable(rows: [WordTableRow(), WordTableRow(cells: [WordTableCell("a")])])]
        let xml = try Self.text(OPCPackage(data: WordDocument(blocks: tables.map { .table($0) }).data()), "/word/document.xml")
        #expect(try Self.names(of: "tbl", in: xml).map { $0.filter { $0 == "tr" }.count } == [1])
    }

    @Test("A bookmark name is cut to 40 characters, and links still lead to it")
    func longBookmark() throws {
        let name = String(repeating: "long", count: 20)
        var target = WordParagraph("Here")
        target.bookmarks = [name]
        let link = WordParagraph(content: [.text(WordRun("There", hyperlink: "#" + name))])
        let xml = try Self.text(OPCPackage(data: WordDocument(blocks: [.paragraph(target), .paragraph(link)]).data()), "/word/document.xml")
        #expect(xml.contains("w:name=\"\(name.prefix(40))\"") && xml.contains("w:anchor=\"\(name.prefix(40))\""))
    }

    @Test("An item without text in a list control is saved without the text that Word refuses, and read again")
    func emptyListItem() throws {
        let info = WordContentControlInfo(id: 1, kind: .dropDownList(options: ["One", ""]))
        let data = try WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(WordRun("One", contentControl: info))]))]).data()
        #expect(!(try Self.text(OPCPackage(data: data), "/word/document.xml")).contains(#"displayText="""#))
        #expect(try WordDocument(data: data).contentControls.first?.kind == info.kind)
    }

    @Test("A text box in a note, a comment or a text box is reported and not saved, a shape without text is fine")
    func nestedTextBoxes() throws {
        func paragraph(_ text: String?) -> WordBlock {
            let shape = WordShape(width: 50, height: 50, textBlocks: text.map { [.paragraph($0)] } ?? [])
            return .paragraph(WordParagraph(content: [.shape(shape)]))
        }
        let footnote: [WordBlock] = [.paragraph(WordParagraph(content: [.footnoteReference(1)]))]
        for text in ["", "Text", nil] {
            let box = paragraph(text)
            let documents = [
                WordDocument(blocks: footnote, footnotes: [WordNote(id: 1, blocks: [box])]),
                WordDocument(blocks: [.paragraph("a")], endnotes: [WordNote(id: 1, blocks: [.table(WordTable(rows: [
                    WordTableRow(cells: [WordTableCell(blocks: [box])])
                ]))])]),
                WordDocument(blocks: [.paragraph("a")], comments: [WordComment(id: 1, author: "A", blocks: [box])]),
                WordDocument(blocks: [.paragraph(WordParagraph(content: [.shape(WordShape(width: 90, height: 90, textBlocks: [box]))]))])
            ]
            for document in documents {
                #expect(document.validate().errors.map(\.code) == (text == nil ? [] : ["DOCX_NESTED_TEXT_BOX"]))
                #expect(((try? document.data()) != nil) == (text == nil))
            }
            #expect(throws: Never.self) { try WordDocument(blocks: [box], header: [box], footer: [box]).data() }
        }
    }

    @Test("Normal text in a formula is bold like other text, because m:nor excludes m:sty")
    func normalMathText() throws {
        let math = WordMath(nodes: [.run(text: "if",
            style: OMMLRunStyle(isNormalText: true, isBold: true, isItalic: true, script: "roman"))])
        let data = try WordDocument(blocks: [.paragraph(WordParagraph(content: [.math(math)]))]).data()
        let xml = try Self.text(OPCPackage(data: data), "/word/document.xml")
        #expect(xml.contains("<m:r><m:rPr><m:nor/></m:rPr><w:rPr><w:b/><w:i/></w:rPr><m:t"))
        guard case .math(let again)? = try WordDocument(data: data).paragraphs.first?.content.first,
              case .run(_, let style)? = again.nodes.first else { throw OfficeError.invalidArgument("no formula") }
        #expect(style.isNormalText && style.isBold && style.isItalic == true)
    }

    @Test("A section break in a content control loses its header when the document is rebuilt")
    func sectionInContentControl() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("Text")], header: [.paragraph("Header")]).data())
        let xml = try Self.text(package, "/word/document.xml")
        let first = try #require(package.relationships(for: "/word/document.xml").first { $0.type.hasSuffix("/header") })
        package.setBinaryPart(
            "/word/header9.xml", contentType: package.overrideContentTypes["/word/header1.xml"],
            data: try #require(package.partData("/word/header1.xml"))
        )
        package.addRelationship(from: "/word/document.xml", type: first.type, target: "header9.xml", preferredId: "rId77")
        let header = "<w:headerReference w:type=\"default\" r:id=\"rId77\"/>"
        let control = "<w:sdt><w:sdtContent><w:p><w:pPr><w:sectPr>\(header)<w:pgSz w:w=\"9000\" w:h=\"9000\"/></w:sectPr></w:pPr></w:p>"
            + "<w:p><w:r><w:t>In</w:t></w:r></w:p></w:sdtContent></w:sdt>"
        package.parts["/word/document.xml"] = Data(xml.replacingOccurrences(of: "<w:body>", with: "<w:body>" + control).utf8)
        let clean = try OPCPackage(data: OfficeDocument(data: package.serialize()).sanitized(options: .maximum).document.data())
        let saved = try Self.text(clean, "/word/document.xml")
        let known = Set(clean.relationships(for: "/word/document.xml").filter { $0.type.hasSuffix("/header") }.map(\.id))
        for match in saved.matches(of: /<w:headerReference[^>]*r:id="([^"]*)"/) { #expect(known.contains(String(match.1))) }
        #expect(saved.contains("9000"))
    }

    /// The main part of a small document with `body` in front of its text.
    private func document(_ body: String, attributes: String = "") throws -> Data {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("Text")]).data())
        let xml = try Self.text(package, "/word/document.xml")
            .replacingOccurrences(of: "<w:body>", with: "<w:body>" + body)
            .replacingOccurrences(of: "<w:document ", with: "<w:document \(attributes) ")
        package.parts["/word/document.xml"] = Data(xml.utf8)
        return try package.serialize()
    }

    @Test("A document of Word 2007 with ve:Ignorable does not get the attribute a second time")
    func ignorableOfWord2007() throws {
        let spaces = "xmlns:ve=\"http://schemas.openxmlformats.org/markup-compatibility/2006\" xmlns:mv=\"urn:mv\" ve:Ignorable=\"mv\""
        var word = try WordDocument(data: document("", attributes: spaces))
        word.append(.paragraph("More"))
        let xml = try Self.text(OPCPackage(data: word.data()), "/word/document.xml")
        #expect(xml.matches(of: /Ignorable=/).count == 1 && xml.contains(#"Ignorable="mv""#))
    }

    @Test("Bookmarks in a text box are not written a second time outside it")
    func bookmarkInTextBox() throws {
        let box = "<w:p><w:r><w:t>A</w:t></w:r><w:r><w:pict xmlns:v=\"urn:schemas-microsoft-com:vml\"><v:shape><v:textbox><w:txbxContent>"
            + "<w:p><w:bookmarkStart w:id=\"7\" w:name=\"inside\"/><w:r><w:t>B</w:t></w:r><w:bookmarkEnd w:id=\"7\"/></w:p>"
            + "</w:txbxContent></v:textbox></v:shape></w:pict></w:r></w:p>"
        let data = try document(box)
        for index in 0...1 {
            var word = try WordDocument(data: data)
            guard case .paragraph(var paragraph)? = word.sections.first?.blocks.first else { throw OfficeError.invalidArgument("no text") }
            if index == 0 { paragraph.content = [.text(WordRun("New"))] } else { paragraph.content.append(.text(WordRun("New"))) }
            word.sections[0].blocks[0] = .paragraph(paragraph)
            let xml = try Self.text(OPCPackage(data: word.data()), "/word/document.xml")
            #expect(xml.matches(of: /<w:bookmarkStart/).count == index && xml.matches(of: /<w:bookmarkEnd/).count == index)
        }
    }

    @Test("A field that begins in visible text and ends in hidden text keeps its end when hidden text is removed")
    func hiddenFieldEnd() throws {
        func mark(_ kind: String, _ hidden: Bool) -> String {
            "<w:r>\(hidden ? "<w:rPr><w:vanish/></w:rPr>" : "")<w:fldChar w:fldCharType=\"\(kind)\"/></w:r>"
        }
        let secret = "<w:r><w:rPr><w:vanish/></w:rPr><w:t>SECRET</w:t></w:r>"
        let field = "<w:p>\(mark("begin", false))<w:r><w:instrText>PAGE</w:instrText></w:r>\(mark("separate", false))\(secret)"
            + "\(mark("end", true))</w:p>"
        let clean = try OfficeDocument(data: document(field)).sanitized(options: .strict).document
        let xml = try Self.text(OPCPackage(data: clean.data()), "/word/document.xml")
        #expect(xml.contains(#"fldCharType="end""#) && !xml.contains("SECRET") && !xml.contains("vanish"))
    }

    @Test("Strict markup gets the digits that Transitional table regions need, and its custom XML properties are translated")
    func strictMarkup() throws {
        var package = OPCPackage()
        let strict = "http://purl.oclc.org/ooxml/"
        let table = "<w:p xmlns:w=\"\(strict)wordprocessingml/main\"><w:cnfStyle w:firstRow=\"1\" w:evenHBand=\"true\"/></w:p>"
        package.setBinaryPart("/word/document.xml", contentType: "application/xml", data: Data(table.utf8))
        let item = "<ds:datastoreItem xmlns:ds=\"\(strict)officeDocument/customXml\"/>"
        package.setBinaryPart("/customXml/itemProps1.xml", contentType: "application/xml", data: Data(item.utf8))
        let own = "<mine xmlns=\"\(strict)mine/main\"/>"
        package.setBinaryPart("/customXml/item1.xml", contentType: "application/xml", data: Data(own.utf8))
        try package.translateStrictAddresses(limits: .standard)
        #expect(try Self.text(package, "/word/document.xml").contains(#"w:val="100000010000""#))
        #expect(try Self.text(package, "/customXml/itemProps1.xml").contains("schemas.openxmlformats.org/officeDocument/2006/customXml"))
        #expect(try Self.text(package, "/customXml/item1.xml") == own)
    }

    // MARK: PowerPoint and packages

    @Test("A chart does not name the link to a local workbook that was removed")
    func chartLink() throws {
        let chart = OfficeChart(.line, categories: ["a"], series: [ChartSeries(name: "s", values: [1])])
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "T", elements: [.chart(ChartElement(chart))])]).data())
        let path = try #require(package.partPaths.first { $0.hasPrefix("/ppt/charts/chart") })
        package.relationshipsByPart[path] = package.relationships(for: path).map {
            OPCRelationship(id: $0.id, type: $0.type, target: "file:///C:/book.xlsx", isExternal: true)
        }
        var show = try Presentation(data: package.serialize())
        show.slides[0].title = "New"
        let saved = try OPCPackage(data: show.data())
        #expect(saved.relationships(for: path).isEmpty)
        #expect(!(try Self.text(saved, path)).contains("externalData"))
    }

    @Test("The same bytes are stored twice when they serve as video and as audio, also in merged, duplicated and edited decks")
    func mediaKinds() throws {
        func picture(_ kind: MediaKind) -> PageElement {
            .picture(Picture(OfficeSamples.png, frame: OfficeSamples.frame, media: PictureMedia(kind: kind, data: Data([1, 2, 3]))))
        }
        func check(_ show: Presentation) throws -> Presentation {
            let data = try show.data()
            let package = try OPCPackage(data: data)
            var kinds: [String: Set<String>] = [:]
            for (part, links) in package.relationshipsByPart {
                for link in links where link.type.hasSuffix("/video") || link.type.hasSuffix("/audio") {
                    kinds[OPCPackage.resolveTarget(link.target, relativeTo: part), default: []].insert(link.type)
                }
            }
            #expect(kinds.count == 2 && kinds.values.allSatisfy { $0.count == 1 })
            #expect(package.partPaths.filter { $0.hasPrefix("/ppt/media/media") }.count == 2)
            return try Presentation(data: data)
        }
        let video = Presentation(slides: [Slide(elements: [picture(.video), picture(.video)])])
        let audio = Presentation(slides: [Slide(elements: [picture(.audio)])])
        var show = video
        show.appendSlides(of: audio)
        show = try check(show)
        show.append(show.slides[0])
        show.append(Slide(elements: [picture(.audio), picture(.video)]))
        show.slides[0].elements.append(picture(.audio))
        _ = try check(check(show))
        // One of the kinds comes from a file.
        var opened = try Presentation(data: audio.data())
        opened.appendSlides(of: video)
        opened.slides[0].elements.insert(picture(.video), at: 0)
        _ = try check(opened)
        guard case .presentation(let clean) = try OfficeDocument(opened).sanitized(options: .maximum).document else { return }
        _ = try check(clean)
    }

    @Test("A linked video leaves no empty extension when links are removed")
    func removedVideoLink() throws {
        let media = PictureMedia(kind: .video, externalTarget: "https://example.com/film")
        let slide = Slide(elements: [.picture(Picture(OfficeSamples.png, frame: OfficeSamples.frame, media: media))])
        let clean = try OfficeDocument(Presentation(slides: [slide])).sanitized(options: .strict).document
        let xml = try Self.text(OPCPackage(data: clean.data()), "/ppt/slides/slide1.xml")
        #expect(xml.contains("<p:pic>") && !xml.contains("DAA4B4D4") && !xml.contains("videoFile"))
    }

    @Test("New notes use the paragraph properties of the old ones instead of adding their own")
    func notesProperties() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "T", notes: "Old")]).data())
        let path = "/ppt/notesSlides/notesSlide1.xml"
        let xml = try Self.text(package, path)
        let text = try #require(xml.range(of: "Old"))
        let start = try #require(xml.range(of: "<a:p>", options: .backwards, range: xml.startIndex..<text.lowerBound))
        let end = try #require(xml.range(of: "</a:p>", range: text.upperBound..<xml.endIndex))
        let paragraph = "<a:p><a:pPr eaLnBrk=\"1\"/><a:r><a:rPr lang=\"en-US\"/><a:t>Old</a:t></a:r></a:p>"
        package.parts[path] = Data(xml.replacingCharacters(in: start.lowerBound..<end.upperBound, with: paragraph).utf8)
        var show = try Presentation(data: package.serialize())
        show.slides[0].notes = "New"
        let saved = try Self.text(OPCPackage(data: show.data()), path)
        #expect(saved.contains("New") && saved.contains("eaLnBrk"))
        #expect(try Self.names(of: "p", in: saved).allSatisfy { $0.filter { $0 == "pPr" }.count <= 1 })
    }

    @Test("A new layout does not get the number of a slide master of the file")
    func layoutNumbers() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(layout: .blank)]).data())
        let path = "/ppt/presentation.xml"
        let xml = try Self.text(package, path)
        package.parts[path] = Data(xml.replacing(/(<p:sldMasterId [^>]*id=")\d+/) { $0.output.1 + "2147483660" }.utf8)
        var show = try Presentation(data: package.serialize())
        for layout in SlideLayoutKind.allCases { show.append(Slide(layout: layout, title: "New")) }
        let saved = try OPCPackage(data: show.data())
        var numbers: [String] = []
        for part in saved.partPaths where part == path || part.hasPrefix("/ppt/slideMasters/slideMaster") {
            numbers += try Self.text(saved, part).matches(of: /<p:sld(?:Master|Layout)Id [^>]*?\bid="(\d+)"/).map { String($0.1) }
        }
        #expect(numbers.contains("2147483660") && numbers.count > 2 && Set(numbers).count == numbers.count)
    }

    @Test("A link to the next slide has the empty relationship that the schema requires")
    func actionLink() throws {
        let slide = Slide(elements: [.textBox(TextBox("Next", hyperlink: .nextSlide()))])
        let xml = try Self.text(OPCPackage(data: Presentation(slides: [slide]).data()), "/ppt/slides/slide1.xml")
        #expect(xml.contains(#"<a:hlinkClick r:id="" action="ppaction://hlinkshowjump?jump=nextslide""#))
    }

    @Test("Part names with letters outside ASCII are escaped wherever they stand, and types are not declared for relationship parts")
    func partNames() throws {
        var package = OPCPackage()
        package.setBinaryPart("/media/Cortázar 1.wav", contentType: "audio/x-wav", data: Data([1]))
        package.addRelationship(from: "/", type: "urn:t", target: "media/a.wav")
        package.addRelationship(from: "/", type: "urn:t", target: "media/Cortázar%201.wav")
        package.addRelationship(from: "/media/Cortázar 1.wav", type: "urn:t", target: "https://example.com/é", isExternal: true)
        package.overrideContentTypes["/media/_rels/a.xml.rels"] = OPCContentTypes.relationships
        let saved = try OPCPackage(data: package.serialize())
        let archive = try ZIPArchive(data: package.serialize())
        let types = String(decoding: try #require(archive["[Content_Types].xml"]), as: UTF8.self)
        let targets = String(decoding: try #require(archive["_rels/.rels"]), as: UTF8.self)
        #expect(targets.contains(#"Target="media/Cort%C3%A1zar%201.wav""#))
        #expect(archive["media/Cort%C3%A1zar%201.wav"] != nil && archive["media/_rels/Cort%C3%A1zar%201.wav.rels"] != nil)
        #expect(saved.relationships(for: "/media/Cortázar 1.wav").map(\.target) == ["https://example.com/é"])
        #expect(types.contains(#"PartName="/media/Cort%C3%A1zar%201.wav""#) && !types.contains("a.xml.rels"))
        #expect(saved.partData("/media/Cortázar 1.wav") == Data([1]))
    }
}
