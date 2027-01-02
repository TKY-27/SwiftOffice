import Foundation
import SwiftOffice
import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@Suite("Rendered output looks like the document in Office")
struct RenderingFidelityTests {
    private static let sentence = """
    The quick brown fox jumps over the lazy dog while the committee reviews résumés, budget proposals and schedules for 2024.
    """

    private static func boxes(_ page: OfficePage) -> [TextBox] {
        page.elements.compactMap { if case .textBox(let box) = $0 { box } else { nil } }
    }

    private static func letter(_ runs: [WordRun]) -> WordDocument {
        WordDocument(blocks: [.paragraph(WordParagraph(content: runs.map { .text($0) }))])
    }

    // MARK: - One source of text metrics

    @Test("PDF text ends where line breaking put it", arguments: [
        "Arial Narrow", "Arial", "Times New Roman", "Calibri", "Cambria", "Verdana", "Georgia", "Consolas", "No Such Font"
    ])
    func pdfTextStaysInsideTheMargins(family: String) throws {
        for bold in [false, true] {
            let run = WordRun(
                String(repeating: Self.sentence + " ", count: 4), format: WordRunFormat(isBold: bold, fontName: family)
            )
            let pdf = try PDFText(Self.letter([run]).export(.pdf))
            #expect(pdf.runs.count > 3)
            let right = try #require(pdf.runs.map(\.endX).max())
            #expect(right <= 540.5, "Text of a letter page with 1 inch margins")
            #expect(right > 480, "Lines are filled")
        }
    }

    @Test func calibriKeepsItsWidthWithoutBeingInstalled() throws {
        func lines(_ family: String) throws -> Int {
            let run = WordRun(String(repeating: Self.sentence + " ", count: 20), format: WordRunFormat(fontName: family))
            return try Self.letter([run]).allPages().flatMap(Self.boxes).count
        }
        // Calibri sets 8% more text on a line than Arial.
        #expect(try lines("Calibri") < lines("Arial"))
    }

    @Test func textAfterASuperscriptFollowsDirectly() throws {
        let format = WordRunFormat(fontName: "Arial")
        var raised = format
        raised.verticalPosition = .superscript
        let runs = [WordRun("E", format: format), WordRun("22222", format: raised), WordRun("next", format: format)]
        let pdf = try PDFText(Self.letter(runs).export(.pdf))
        #expect(pdf.runs.count == 3)
        #expect(abs(pdf.runs[1].endX - pdf.runs[2].x) < 0.1)
        #expect(abs(pdf.runs[1].size - pdf.runs[0].size * 2 / 3) < 0.1)
    }

    @Test func noBreakSpaceDoesNotEndALine() throws {
        let text = String(repeating: "word ", count: 17) + "Figure\u{00A0}12 and more text behind it to fill the line"
        let lines = try Self.letter([WordRun(text, format: WordRunFormat(fontName: "Arial"))]).allPages()
            .flatMap(Self.boxes).map(\.text.plainText)
        #expect(lines.count > 1)
        #expect(lines.contains { $0.contains("Figure\u{00A0}12") })
    }

    @Test("The canvas advances characters that no font has as the layout does", arguments: ["漢字", "\u{10FFFD}", "a\u{E000}b"])
    func canvasAdvancesWithoutFonts(text: String) {
        let font = OfficeTextFont.resolve(TextStyle(fonts: FontSet(latin: "Arial", eastAsian: "Arial")), theme: .office)
        let planned = text.reduce(0.0) { $0 + font.advanceFactor($1) * 10 }
        let drawn = SoftwareCanvas.measureTextWidthStatic(text, fontSize: 10, fontFamily: "Arial")
        #expect(abs(drawn - planned) < 0.01)
    }

    @Test func svgLinesKeepTheWidthTheyWereLaidOutWith() throws {
        let run = WordRun("Calibri text", format: WordRunFormat(fontName: "Calibri"))
        let page = try #require(try Self.letter([run]).allPages().first)
        let svg = String(decoding: try page.export(.svg), as: UTF8.self)
        #expect(svg.contains("lengthAdjust=\"spacingAndGlyphs\""))
        let times = try #require(try Self.letter([WordRun("x", format: WordRunFormat(fontName: "Times New Roman"))]).allPages().first)
        #expect(String(decoding: try times.export(.svg), as: UTF8.self).contains("'Times New Roman', serif"))
    }

    // MARK: - Page geometry

    @Test func headerAndFooterTallerThanThePageLeaveRoomForText() throws {
        let tall = (1...60).map { WordBlock.paragraph("line \($0)") }
        let document = WordDocument(blocks: [.paragraph("Body text")], header: tall, footer: tall)
        let pages = try document.allPages()
        let body = try #require(pages.first.map(Self.boxes)?.first { $0.text.plainText == "Body text" })
        #expect(body.frame.y > .zero && body.frame.maxY <= pages[0].size.height)
    }

    // MARK: - Pictures

    @Test func undecodablePictureFillLeavesAPlaceholder() throws {
        let broken = ImageAsset(data: Data("not an image".utf8))
        let shape = AutoShape(.rectangle, frame: .pt(x: 10, y: 10, width: 80, height: 40), fill: .picture(broken, crop: .none), stroke: nil)
        let page = OfficePage(size: .pt(width: 100, height: 60), elements: [.shape(shape)])
        #expect(try PDFText(page.export(.pdf)).content.contains("0.9 0.9 0.9 rg"))
        let canvas = try page.softwareRasterize(scale: 1)
        #expect(canvas.toRGBABytes()[(30 * 100 + 50) * 4] == 230)
    }

    @Test func gradientKeepsTheOpacityOfEveryStop() throws {
        let stops = [
            GradientStop(position: 0, color: .rgb(255, 0, 0)),
            GradientStop(position: 1, color: .rgb(255, 0, 0).withOpacity(0))
        ]
        let shape = AutoShape(
            .rectangle, frame: .pt(x: 0, y: 0, width: 100, height: 20), fill: .linearGradient(stops: stops, angleDegrees: 0), stroke: nil
        )
        let data = try OfficePage(size: .pt(width: 100, height: 20), elements: [.shape(shape)]).export(.pdf)
        let objects = String(decoding: data, as: UTF8.self)
        #expect(objects.contains("/S /Luminosity"))
        #expect(objects.contains("/C0 [1] /C1 [0]"))
        #if canImport(CoreGraphics)
        let row = try #require(PDFText.pixelRow(of: data, y: 10, width: 100, height: 20))
        #expect(row[2] < 20 && row[97] > 235, "green channel runs from opaque red to white")
        #expect(abs(Int(row[50]) - 127) < 25)
        #endif
    }

    // MARK: - Spreadsheets as Excel prints them

    private static func sheet(_ configure: (inout Worksheet) throws -> Void) throws -> [OfficePage] {
        var sheet = Worksheet(name: "Data")
        try configure(&sheet)
        let layout = try Workbook(sheets: [sheet]).pages()
        return try (0..<layout.count).map { try layout.page(at: $0) }
    }

    private static func text(_ address: String, in pages: [OfficePage]) -> String? {
        pages.flatMap(boxes).first { $0.name == address }?.text.plainText
    }

    @Test func sheetPrintsNeitherItsNameNorGridLines() throws {
        let pages = try Self.sheet { try $0.set("value", at: "A1") }
        let boxes = Self.boxes(pages[0])
        #expect(boxes.map(\.text.plainText) == ["value"])
        #expect(boxes[0].stroke == nil)
        #expect(boxes[0].frame.origin == .pt(x: 50.4, y: 54), "Excel's default margins: 0.7 and 0.75 inches")
    }

    @Test func longTextRunsIntoEmptyCellsAndStopsAtFilledOnes() throws {
        let long = "A heading that is much longer than its column"
        let pages = try Self.sheet {
            try $0.set(Cell(.text(long)), at: "A1")
            try $0.set(Cell(.text(long)), at: "A2")
            try $0.set("stop", at: "B2")
        }
        #expect(Self.text("A1", in: pages) == long)
        let cut = try #require(Self.text("A2", in: pages))
        #expect(!cut.isEmpty && cut.count < 15 && long.hasPrefix(cut))
    }

    @Test("Text finds its room without visiting every hidden column", stopsEndlessLoops, arguments: [true, false])
    func overflowBesideManyHiddenColumns(isHidden: Bool) throws {
        let long = "A heading that is much longer than its column"
        let pages = try Self.sheet { sheet in
            for row in 1...20_000 { sheet[row, 2] = Cell(.text(long)) }
            for column in 3...CellAddress.maxColumn {
                if isHidden { sheet.hiddenColumns.insert(column) } else { sheet.columnWidths[column] = 0 }
            }
        }
        let cut = try #require(Self.text("B1", in: pages))
        #expect(!cut.isEmpty && cut.count < 15 && long.hasPrefix(cut), "nothing right of the column is visible")
    }

    @Test func textStopsAtMergedCellsOnBothSides() throws {
        let long = "A heading that is much longer than its column"
        let pages = try Self.sheet { sheet in
            sheet[1, 4] = Cell(.text(long), style: CellStyle(alignment: .right))
            sheet[2, 1] = Cell(.text(long))
            sheet.mergedRanges = [try CellRange("B1:C1"), try CellRange("C2:D2")]
        }
        let right = try #require(Self.text("D1", in: pages))
        #expect(long.hasSuffix(right) && right.count < 15)
        let left = try #require(Self.text("A2", in: pages))
        #expect(long.hasPrefix(left) && left.count > 15 && left.count < 30)
    }

    @Test func numbersThatDoNotFitLoseDecimalsOrTurnIntoHashes() throws {
        let pages = try Self.sheet {
            try $0.set(1234.56789012, at: "A1")
            $0[2, 1] = Cell(.number(123_456_789), style: CellStyle(numberFormat: "#,##0.00"))
            try $0.set(4.573698186081024E+17, at: "A3")
            $0.columnWidths = [1: 7]
        }
        let general = try #require(Self.text("A1", in: pages))
        #expect(general.hasPrefix("1234.") && general.count < 9)
        #expect(Self.text("A3", in: pages) == "5E+17")
        let formatted = try #require(Self.text("A2", in: pages))
        #expect(!formatted.isEmpty && formatted.allSatisfy { $0 == "#" })
    }

    @Test func fitToPageWidthShrinksTheSheet() throws {
        func pages(_ setup: WorksheetPageSetup?) throws -> [OfficePage] {
            try Self.sheet { sheet in
                for column in 1...20 { sheet[1, column] = Cell(.text("c\(column)")) }
                sheet.pageSetup = setup
            }
        }
        #expect(try pages(nil).count == 2, "20 columns of 48 pt on a portrait page")
        let fitted = try pages(WorksheetPageSetup(fitToWidth: 1, fitToHeight: 0))
        #expect(fitted.count == 1)
        #expect(Self.boxes(fitted[0]).allSatisfy { $0.frame.maxX <= .pt(545.1) })
        let scaled = try pages(WorksheetPageSetup(scale: 50))
        #expect(scaled.count == 1)
        #expect(Self.boxes(scaled[0])[1].frame.width == .pt(24))
        #expect(try pages(WorksheetPageSetup(scale: 0)) == pages(nil))
        #expect(try pages(WorksheetPageSetup(orientation: .landscape))[0].size.width > .pt(800))
    }

    /// A workbook whose first sheet, default font and defined names are the given XML.
    private static func workbook(font: String, size: Int, sheet: String, definedNames: String = "") throws -> Workbook {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Data")]).data())
        let namespace = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
        package.setBinaryPart("/xl/styles.xml", data: Data("""
        <styleSheet \(namespace)><fonts><font><sz val="\(size)"/><name val="\(font)"/></font></fonts>\
        <cellXfs><xf/><xf numFmtId="2" applyNumberFormat="1"/></cellXfs></styleSheet>
        """.utf8))
        package.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data("<worksheet \(namespace)>\(sheet)</worksheet>".utf8))
        if !definedNames.isEmpty {
            let main = try #require(try package.partData("/xl/workbook.xml", limits: .standard))
            let names = "</sheets><definedNames>\(definedNames)</definedNames>"
            package.setBinaryPart(
                "/xl/workbook.xml",
                data: Data(String(decoding: main, as: UTF8.self).replacingOccurrences(of: "</sheets>", with: names).utf8)
            )
        }
        return try Workbook(data: package.serialize())
    }

    /// Windows and Excel round a digit to whole pixels: 7 for Calibri 11 and Arial 10, 8 for the larger ones.
    @Test("Column widths count digits of the workbook's default font", arguments: [
        ("Calibri", 11, 7.0, 48.0), ("Arial", 10, 7, 48), ("Times New Roman", 10, 6, 42), ("Verdana", 10, 8, 54),
        ("Arial", 11, 8, 54), ("Calibri", 12, 8, 54), ("ＭＳ Ｐゴシック", 11, 8, 54), ("游ゴシック", 11, 8, 54), ("宋体", 11, 8, 54)
    ])
    func columnWidthUnit(font: String, size: Int, digit: Double, standard: Double) throws {
        let page = try Self.workbook(font: font, size: size, sheet: """
        <cols><col min="1" max="1" width="5"/></cols><sheetData><row r="1"><c r="A1" s="1"><v>5.1</v></c>\
        <c r="B1"><v>1</v></c><c r="C1"><v>2</v></c></row></sheetData>
        """).pages().page(at: 0)
        let boxes = Self.boxes(page)
        #expect(boxes.map(\.frame.width.points) == [5 * digit * 0.75, standard, standard])
        #expect(boxes[0].text.plainText == "5.10")
    }

    @Test func printSettingsAreReadFromTheFile() throws {
        func open(_ properties: String, _ options: String, names: String = "") throws -> [OfficePage] {
            let cells = (0..<20).map { "<c r=\"\(Character(UnicodeScalar(UInt8(65 + $0))))1\"><v>\($0)</v></c>" }.joined()
            let layout = try Self.workbook(
                font: "Calibri", size: 11,
                sheet: properties + "<sheetFormatPr defaultColWidth=\"10\" defaultRowHeight=\"20\"/>"
                    + "<sheetData><row r=\"1\">\(cells)</row></sheetData>" + options,
                definedNames: names
            ).pages()
            return try (0..<layout.count).map { try layout.page(at: $0) }
        }
        let plain = try open("", "")
        #expect(plain.count == 3, "20 columns of 52.5 pt")
        #expect(Self.boxes(plain[0])[0].frame.size == .pt(width: 52.5, height: 20))
        #expect(Self.boxes(plain[0])[0].stroke == nil)

        let options = try open("", "<printOptions gridLines=\"1\"/>")
        let gridLines = options[0].elements.filter { if case .connector = $0 { true } else { false } }
        #expect(gridLines.count == 2 + 10, "above and below the row, and at both sides of the nine columns")

        let fitted = try open(
            "<sheetPr><pageSetUpPr fitToPage=\"1\"/></sheetPr>", "<pageSetup fitToWidth=\"1\" fitToHeight=\"0\"/>"
        )
        #expect(fitted.count == 1)
        #expect(try open("", "<pageSetup fitToWidth=\"1\" fitToHeight=\"0\"/>").count == 3, "fitToPage turns fitting on")

        let area = "<definedName name=\"_xlnm.Print_Area\" localSheetId=\"0\">Data!$B$1:$C$1,Data!$E$1</definedName>"
        #expect(try open("", "", names: area).flatMap(Self.boxes).map(\.name) == ["B1", "C1", "E1"])
    }

    @Test("A column shows a number that is as wide as Excel makes room for", arguments: [("1.7109375", "1"), ("0.85546875", "#")])
    func numberInANarrowColumn(width: String, shown: String) throws {
        // 12 pixels hold one digit of 7 and the padding of 5; 6 pixels do not.
        let layout = try Self.workbook(font: "Calibri", size: 11, sheet: """
        <cols><col min="1" max="1" width="\(width)"/></cols><sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>
        """).pages()
        let pages = try (0..<layout.count).map { try layout.page(at: $0) }
        #expect(Self.text("A1", in: pages) == shown)
    }

    // MARK: - Page count

    @Test func pageCountEqualsTheNumberOfRenderedPages() throws {
        var grid = Worksheet(name: "Grid", rows: (1...400).map { row in (1...14).map { Cell(.number(Double(row * $0))) } })
        grid.hiddenRows = [5]
        grid.hiddenColumns = [3]
        grid.mergedRanges = [try CellRange("A10:C12")]
        var wrapped = Worksheet(name: "Wrapped")
        for row in 1...80 {
            wrapped[row, 1] = Cell(.text(Self.sentence), style: CellStyle(fontSize: Double(8 + row % 12), wrapsText: row % 2 == 0))
        }
        var sparse = Worksheet(name: "Sparse")
        try sparse.set("far", at: "XFD1048576")
        sparse[3, 3] = Cell(.blank, style: CellStyle(isBold: true))
        var fitted = grid
        fitted.name = "Fitted"
        fitted.pageSetup = WorksheetPageSetup(orientation: .landscape, fitToWidth: 1, fitToHeight: 2)
        var hidden = grid
        hidden.name = "Hidden"
        hidden.isHidden = true
        let empty = Worksheet(name: "Empty")

        for sheets in [[grid], [wrapped], [sparse, empty], [empty], [fitted], [grid, hidden, wrapped, sparse, fitted]] {
            let book = Workbook(sheets: sheets)
            #expect(try book.pageCount() == book.pages().count)
        }
        #expect(try Workbook(sheets: [fitted]).pageCount() <= 2)
        #expect(try Workbook(sheets: [empty]).pageCount() == 1)

        let text = WordRun(String(repeating: Self.sentence + " ", count: 200))
        let word = WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(text)])), .pageBreak, .paragraph("End")])
        #expect(try word.pageCount() == word.allPages().count)
        for document in [OfficeDocument(word), OfficeDocument(Workbook(sheets: [grid, wrapped]))] {
            #expect(try document.pageCount() == document.pages().count)
        }
    }
}

/// Text runs of a PDF written by this library, with the widths a viewer gives them.
struct PDFText {
    struct Run {
        let x: Double
        let size: Double
        let endX: Double
    }

    private(set) var runs: [Run] = []
    /// Decompressed page content.
    private(set) var content = ""
    /// Decoded text drawn by `Tj` and `TJ`, resolving both WinAnsi strings and CID `/ToUnicode` maps.
    private(set) var decodedText = ""
    /// All decompressed streams that are text, such as the maps from glyphs to characters.
    private(set) var streams: [String] = []

    init(_ pdf: Data) throws {
        var objects: [Int: (body: String, stream: Data?)] = [:]
        var rest = pdf[...]
        while let head = rest.range(of: Data(" 0 obj\n".utf8)),
              let end = rest[head.upperBound...].range(of: Data("\nendobj\n".utf8)) {
            let id = Int(String(decoding: rest[..<head.lowerBound].reversed().prefix { (48...57).contains($0) }.reversed(), as: UTF8.self))
            let object = rest[head.upperBound..<end.lowerBound]
            if let id {
                if let stream = object.range(of: Data("\nstream\n".utf8)) {
                    let raw = Data(object[stream.upperBound...].dropLast(10))
                    objects[id] = (
                        String(decoding: object[..<stream.lowerBound], as: UTF8.self), (try? Compression.zlibDecompress(raw)) ?? raw
                    )
                } else {
                    objects[id] = (String(decoding: object, as: UTF8.self), nil)
                }
            }
            rest = rest[end.upperBound...]
        }
        streams = objects.values.compactMap { $0.stream.flatMap { String(data: $0, encoding: .utf8) } }
        func reference(_ key: String, in body: String) -> Int? {
            guard let range = body.range(of: "\(key) ") else { return nil }
            return Int(body[range.upperBound...].drop { $0 == "[" || $0 == " " }.prefix { $0.isNumber })
        }
        for page in objects.values where page.body.contains("/Type /Page ") {
            guard let id = reference("/Contents", in: page.body), let stream = objects[id]?.stream else { continue }
            let text = String(decoding: stream, as: UTF8.self)
            content += text
            var (font, size, spacing, scale, x) = ("", 0.0, 0.0, 1.0, 0.0)
            for line in text.split(separator: "\n") {
                let words = line.split(separator: " ")
                switch words.last {
                case "Tf": (font, size) = (String(words[0].dropFirst()), Double(words[1]) ?? 0)
                case "Tc": spacing = Double(words[0]) ?? 0
                case "Tz": scale = (Double(words[0]) ?? 100) / 100
                case "Tm": x = Double(words[4]) ?? 0
                case "Tj", "TJ":
                    let body = reference("/\(font)", in: page.body).flatMap { objects[$0]?.body } ?? ""
                    let widths = reference("/DescendantFonts", in: body).flatMap { objects[$0]?.body }
                    let cmap = reference("/ToUnicode", in: body).flatMap { objects[$0]?.stream }.map {
                        Self.parseToUnicode(String(decoding: $0, as: UTF8.self))
                    }
                    // `[<0001> 20 <0002>] TJ` moves the second string to the left by 0.02 em.
                    let parts = words.last == "Tj"
                        ? [String(line.dropLast(3))] : line.dropFirst().dropLast(4).split(separator: " ").map(String.init)
                    var drawn = ""
                    let width = parts.reduce(0) { width, part in
                        if let step = Double(part) { return width - step / 1_000 * size * scale }
                        drawn += Self.decodeOperand(part, toUnicode: cmap)
                        let advances = Self.advances(of: part, font: body, descendant: widths)
                        return width + advances.reduce(0) { $0 + ($1 * size + spacing) * scale }
                    }
                    decodedText += drawn + "\n"
                    runs.append(Run(x: x, size: size, endX: x + width))
                default: break
                }
            }
        }
    }

    private static func parseToUnicode(_ text: String) -> [UInt16: [UInt16]] {
        var map: [UInt16: [UInt16]] = [:]
        var mode = 0
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasSuffix("beginbfrange") { mode = 1; continue }
            if line.hasSuffix("beginbfchar") { mode = 2; continue }
            if line == "endbfrange" || line == "endbfchar" { mode = 0; continue }
            let tokens = line.split(separator: " ").map { String($0.dropFirst().dropLast()) }
            if mode == 1, tokens.count == 3,
               let start = UInt16(tokens[0], radix: 16),
               let end = UInt16(tokens[1], radix: 16),
               let first = UInt16(tokens[2], radix: 16),
               start <= end {
                for offset in 0...Int(end - start) {
                    map[start &+ UInt16(offset)] = [first &+ UInt16(offset)]
                }
            } else if mode == 2, tokens.count == 2, let code = UInt16(tokens[0], radix: 16) {
                let chars = Array(tokens[1])
                let units = stride(from: 0, to: chars.count, by: 4).compactMap { idx -> UInt16? in
                    guard idx + 4 <= chars.count else { return nil }
                    return UInt16(String(chars[idx..<(idx + 4)]), radix: 16)
                }
                if !units.isEmpty { map[code] = units }
            }
        }
        return map
    }

    private static func decodeOperand(_ operand: String, toUnicode: [UInt16: [UInt16]]?) -> String {
        if operand.hasPrefix("<"), operand.hasSuffix(">") {
            let hex = Array(operand.dropFirst().dropLast())
            var units: [UInt16] = []
            for start in stride(from: 0, to: hex.count, by: 4) where start + 4 <= hex.count {
                guard let code = UInt16(String(hex[start..<(start + 4)]), radix: 16) else { continue }
                units.append(contentsOf: toUnicode?[code] ?? [code])
            }
            return String(decoding: units, as: UTF16.self)
        }
        guard operand.hasPrefix("("), operand.hasSuffix(")") else { return "" }
        var text = String(operand.dropFirst().dropLast())
        while let escape = text.range(of: "\\\\[0-7]{3}", options: .regularExpression) {
            let byte = UInt8(text[escape].dropFirst(), radix: 8) ?? 0x3F
            text.replaceSubrange(escape, with: String(UnicodeScalar(byte)))
        }
        return text.replacingOccurrences(of: "\\(", with: "(")
            .replacingOccurrences(of: "\\)", with: ")")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func advances(of operand: String, font: String, descendant: String?) -> [Double] {
        if let descendant {
            let hex = Array(operand.dropFirst().dropLast())
            return stride(from: 0, to: hex.count, by: 4).map { start in
                let code = Int(String(hex[start..<(start + 4)]), radix: 16) ?? 0
                guard let entry = descendant.range(of: " \(code) [") else { return 1 }
                return (Double(descendant[entry.upperBound...].prefix { $0.isNumber }) ?? 0) / 1000
            }
        }
        let base = font.range(of: "/BaseFont /").map { String(font[$0.upperBound...].prefix { $0 != " " }) } ?? ""
        var text = String(operand.dropFirst().dropLast())
        // Octal escapes stand for one Windows-1252 byte, here an accented letter.
        while let escape = text.range(of: "\\\\[0-7]{3}", options: .regularExpression) {
            let byte = UInt8(text[escape].dropFirst(), radix: 8) ?? 0x3F
            text.replaceSubrange(escape, with: String(UnicodeScalar(byte)))
        }
        return text.map { PDFFontEmbedder.standard14AdvanceFactor(for: $0, baseFont: base) }
    }

    #if canImport(CoreGraphics)
    /// Green channel of one row of the first page, drawn at 72 dpi on white.
    static func pixelRow(of pdf: Data, y: Int, width: Int, height: Int) -> [UInt8]? {
        guard let provider = CGDataProvider(data: pdf as CFData), let page = CGPDFDocument(provider)?.page(at: 1),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.drawPDFPage(page)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return (0..<width).map { pixels[(y * width + $0) * 4 + 1] }
    }
    #endif
}
