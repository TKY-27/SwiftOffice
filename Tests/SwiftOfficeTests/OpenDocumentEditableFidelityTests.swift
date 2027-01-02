import Foundation
import SwiftDOCX
@testable import SwiftOffice
import SwiftOfficeCore
import SwiftOfficeRender
import SwiftPPTX
import SwiftXLSX
import Testing

struct OpenDocumentEditableFidelityTests {
    private let red = OfficeColor.hex("FF0000")
    private let blue = OfficeColor.hex("0000FF")
    private let chart = OfficeChart(
        .barStacked, title: "Net & gross", categories: ["North", "South"],
        series: [ChartSeries(name: "Sales", values: [10, 24], color: .hex("EF1400"))],
        legendPosition: .right, valueAxisTitle: "USD",
        valueAxisScale: ChartAxisScale(minimum: 1, maximum: 100, majorUnit: 10, logarithmBase: 10)
    )

    private func check(_ bytes: Data, password: String? = nil) throws -> ZIPArchive {
        var archive = try ZIPArchive(data: bytes)
        let manifest = try XMLTreeParser.parse(#require(archive["META-INF/manifest.xml"])).root
        #expect(manifest[attribute: "manifest:version"] == "1.3")
        var types: [String: String] = [:]
        for entry in manifest.elementChildren {
            let path = try #require(entry[attribute: "manifest:full-path"])
            types[path] = entry[attribute: "manifest:media-type"]
            if password != nil && !path.hasSuffix("/") { #expect(entry.firstChild(localName: "encryption-data") != nil) }
        }
        if let password {
            archive = try ODFEncryption.decrypt(archive, manifest: manifest, password: password, limits: .standard)
        }
        for entry in archive.entries where !["mimetype", "META-INF/manifest.xml"].contains(entry.path) {
            #expect(types[entry.path] != nil)
            if entry.path.hasSuffix(".xml") {
                let root = try XMLTreeParser.parse(entry.decodedData(), partName: entry.path).root
                #expect(root[attribute: "office:version"] == "1.3")
                #expect(types[entry.path] == "text/xml")
            }
        }
        if archive["Object 1/content.xml"] != nil {
            #expect(types["Object 1/"] == "application/vnd.oasis.opendocument.chart")
            #expect(types["ObjectReplacements/Object 1"] == "image/png")
            let preview = try #require(archive["ObjectReplacements/Object 1"])
            #expect(preview.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
            let content = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
            #expect(content.contains("xlink:href=\"./Object 1\"") && content.contains("xlink:href=\"ObjectReplacements/Object 1\""))
            let xml = String(decoding: try #require(archive["Object 1/content.xml"]), as: UTF8.self)
            #expect(xml.contains("<chart:chart ") && xml.contains("<chart:series ") && xml.contains("table:name=\"local-table\""))
        }
        return archive
    }

    private func verify(_ result: OfficeChart) {
        #expect(result.kind == .barStacked)
        #expect(result.title == "Net & gross")
        #expect(result.legendPosition == .right)
        #expect(result.valueAxisTitle == "USD")
        #expect(result.valueAxisScale == chart.valueAxisScale)
        #expect(result.categories == ["North", "South"])
        #expect(result.series.first?.name == "Sales")
        #expect(result.series.first?.values == [10, 24])
        #expect(result.series.first?.color?.hexString == "EF1400")
    }

    @Test func wordSectionsRunsAndTables() throws {
        let format = WordRunFormat(isBold: false, isItalic: false, isStrikethrough: true, eastAsianFontName: "Yu Mincho",
                                   highlightColor: .hex("FFFF00"), verticalPosition: .superscript, isSmallCaps: true, characterSpacing: 2)
        let heading = WordParagraph(content: [.text(WordRun("ABC", format: format)),
                                              .text(WordRun("x", format: WordRunFormat(verticalPosition: .subscript)))], style: .heading(1))
        let border = WordBorder(style: .dashed, width: 1, color: .hex("115599"))
        let cell = WordTableCell(blocks: [.paragraph(WordParagraph(content: [.text(WordRun("Cell"))], alignment: .right))],
                                 backgroundColor: .hex("AABBCC"), borders: WordBorders(top: border), verticalAlignment: .center)
        let table = WordTable(rows: [WordTableRow(cells: [cell, WordTableCell("Two")])], columnWidths: [100, 220])
        let landscape = WordPageSetup(width: 792, height: 612, margins: WordMargins(top: 30, left: 40, bottom: 50, right: 60))
        let word = WordDocument(sections: [
            WordSection(blocks: [.paragraph(heading), .table(table)], pageSetup: .letter, header: [.paragraph("First")]),
            WordSection(blocks: [.paragraph(WordParagraph(content: [.chart(WordChart(chart))]))],
                        pageSetup: landscape, header: [.paragraph("Second")])
        ])
        let original = try OfficeDocument(data: word.data())
        let odt = try original.conversion(to: .odt)
        #expect(!odt.issues.contains { $0.code == "ODF_CHART_AS_PICTURE" })
        let archive = try check(odt.data)
        let xml = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
        #expect(xml.contains("fo:font-weight=\"normal\"") && xml.contains("style:column-width=\"220pt\""))
        let reopened = try OfficeDocument(data: odt.data)
        guard case .word(let doc) = try OfficeDocument(data: reopened.convertData(to: .docx)) else {
            Issue.record("Expected Word")
            return
        }
        try #require(doc.sections.count == 2)
        #expect(doc.sections[0].pageSetup.width == 612)
        #expect(doc.sections[1].pageSetup.width == 792 && doc.sections[1].pageSetup.margins.left == 40)
        guard case .paragraph(let header) = doc.sections[1].header?.first else { Issue.record("Missing second header"); return }
        #expect(header.plainText == "Second")
        let paragraph = try #require(doc.paragraphs.first)
        let runs = paragraph.content.compactMap { if case .text(let run) = $0 { run } else { nil } }
        let run = try #require(runs.first?.format)
        #expect(run.isBold == false && run.isItalic == false && run.isSmallCaps == true)
        #expect(run.isStrikethrough == true && run.characterSpacing == 2)
        #expect(run.verticalPosition == .superscript && runs.last?.format.verticalPosition == .subscript)
        #expect(run.highlightColor?.hexString == "FFFF00" && run.eastAsianFontName == "Yu Mincho")
        let result = try #require(doc.tables.first)
        #expect(result.columnWidths == [100, 220])
        let first = try #require(result.rows.first?.cells.first)
        #expect(first.backgroundColor?.hexString == "AABBCC" && first.borders?.top == border)
        #expect(first.verticalAlignment == .center && first.paragraphs.first?.alignment == .right)
        let charts = doc.paragraphs.flatMap(\.content).compactMap { if case .chart(let item) = $0 { item.chart } else { nil } }
        verify(try #require(charts.first))
    }

    private func worksheet() throws -> Worksheet {
        var sheet = Worksheet(name: "Data Set")
        let style = CellStyle(isUnderlined: true, isStrikethrough: true, wrapsText: true, alignment: .right,
                              verticalAlignment: .center, indent: 2, textRotation: -30, borders: .all(.dashed, color: .hex("887766")),
                              protection: CellProtection(isLocked: false, isHidden: true))
        sheet["A1"] = Cell(10, style: style)
        sheet["A2"] = 24
        var matrix = Cell(1, formula: "{1,2;3,4}")
        matrix.legacyArrayRange = try CellRange("D2:E3")
        sheet["D2"] = matrix
        sheet.freezePane = WorksheetFreezePane(frozenRows: 2, frozenColumns: 1)
        sheet.definedNames["_xlnm.Print_Area"] = "'Data Set'!$A$1:$F$9"
        let range = try CellRange("A1:A8")
        sheet.dataValidations = [
            DataValidation(ranges: [range], type: .whole, operator: .between, allowsBlank: false, errorStyle: .warning,
                           formula1: "1", formula2: "100", promptTitle: "Input", prompt: "Count",
                           errorTitle: "Invalid", error: "Try again"),
            DataValidation(ranges: [try CellRange("C2:C6")], type: .list, formula1: "\"Yes,No\"")
        ]
        sheet.conditionalFormats = [
            ConditionalFormatRule(ranges: [range], type: .cellIs, operator: .greaterThan, formulas: ["12"],
                                  style: CellStyle(backgroundColor: .hex("FF0000"))),
            ConditionalFormatRule(ranges: [range], type: .expression, priority: 2, formulas: ["A1=7"], style: CellStyle(isBold: true)),
            ConditionalFormatRule(ranges: [range], type: .colorScale, priority: 3, colorScaleColors: [red, blue]),
            ConditionalFormatRule(ranges: [range], type: .dataBar, priority: 4)
        ]
        sheet.addChart(chart, at: try CellAddress("F4"), size: .pt(width: 240, height: 150))
        return sheet
    }

    @Test(arguments: [false, true])
    func sheetsAndEncryptedCharts(encrypted: Bool) throws {
        let sheet = try worksheet()
        let password = encrypted ? "鍵123" : nil
        let input = try OfficeDocument(data: Workbook(sheets: [sheet]).data())
        let result = try input.conversion(to: .ods, password: password)
        #expect(!result.issues.contains { $0.code == "ODF_CHART_AS_PICTURE" })
        let archive = try check(result.data, password: password)
        let xml = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
        #expect(xml.contains("table:number-matrix-columns-spanned=\"2\"") && xml.contains("table:number-matrix-rows-spanned=\"2\""))
        #expect(xml.contains("table:print-ranges=") && xml.contains("calcext:conditional-format") && xml.contains("<style:map "))
        #expect(archive["settings.xml"] != nil)
        let opened = try OfficeDocument(data: result.data, password: password)
        guard case .spreadsheet(let book) = try OfficeDocument(data: opened.convertData(to: .xlsx)) else {
            Issue.record("Expected workbook")
            return
        }
        let back = try #require(book.sheets.first)
        let style = try #require(back["A1"]?.style)
        #expect(style.isUnderlined && style.isStrikethrough && style.wrapsText)
        #expect(style.alignment == .right && style.verticalAlignment == .center && style.indent == 2 && style.textRotation == -30)
        #expect(style.borders == sheet["A1"]?.style.borders && style.protection == sheet["A1"]?.style.protection)
        #expect(back["D2"]?.legacyArrayRange == sheet["D2"]?.legacyArrayRange)
        #expect(back.freezePane == sheet.freezePane)
        guard case .spreadsheet(let intermediate) = opened else { Issue.record("Expected ODS workbook"); return }
        #expect(intermediate.sheets.first?.dataValidations == sheet.dataValidations)
        var expected = sheet.dataValidations
        expected[0].operator = nil // OOXML omits its default "between" operator.
        #expect(back.dataValidations == expected)
        #expect(back.conditionalFormats.map(\.type) == [.cellIs, .expression, .colorScale, .dataBar])
        #expect(back.conditionalFormats.first?.style?.backgroundColor?.hexString == "FF0000")
        #expect(back.conditionalFormats.dropFirst().first?.formulas == ["A1=7"])
        #expect(back.conditionalFormats.dropFirst(2).first?.colorScaleColors == [red, blue])
        let printArea = back.definedNames["_xlnm.Print_Area"] ?? back.keptNames.first?.textContent
        #expect(printArea == "'Data Set'!$A$1:$F$9")
        guard case .chart(let chart) = back.drawings.first?.content else { Issue.record("Missing chart"); return }
        verify(chart)
    }

    @Test func slidesKeepEditableObjects() throws {
        let frame = OfficeFrame.pt(x: 15, y: 21, width: 320, height: 56)
        let title = TextBox(TextBody("Review"), frame: frame, placeholder: PlaceholderDescriptor(kind: .title))
        let stroke = OfficeStrokeStyle(width: .pt(2), color: .hex("0022CC"), dash: .dash)
        let presets: [PresetGeometry] = [.rightArrow, .leftArrow, .upArrow, .downArrow, .star5, .ellipse, .roundedRectangle,
                                         .triangle, .diamond, .chevron, .callout, .pentagon, .hexagon]
        var elements: [PageElement] = [.textBox(title)]
        for preset in presets { elements.append(.shape(AutoShape(preset, frame: frame, fill: .hex("FF0000"), stroke: stroke))) }
        let stops = [GradientStop(position: 0, color: red), GradientStop(position: 1, color: blue)]
        let fill = OfficeFillStyle.linearGradient(stops: stops, angleDegrees: 35)
        elements.append(.shape(AutoShape(.ellipse, frame: frame, fill: fill)))
        let line = OfficeStrokeStyle(width: .pt(2), color: red, dash: .dashDot, headArrow: .diamond, tailArrow: .triangle)
        elements.append(.connector(Connector(from: .pt(x: 10, y: 20), to: .pt(x: 200, y: 80), stroke: line)))
        elements.append(.chart(ChartElement(chart, frame: frame)))
        let comment = SlideComment(author: "Aki", initials: "A", text: "Check\nthis", position: .pt(x: 12, y: 32),
                                   date: Date(timeIntervalSince1970: 1_700_000_000))
        let source = Presentation(slides: [Slide(layout: .titleOnly, elements: elements, comments: [comment])])
        let odp = try OfficeDocument(data: source.data()).conversion(to: .odp)
        let archive = try check(odp.data)
        let xml = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
        #expect(xml.contains("draw:type=\"right-arrow\"") && xml.contains("draw:enhanced-path="))
        #expect(xml.contains("presentation:class=\"title\"") && xml.contains("draw:marker-end="))
        let opened = try OfficeDocument(data: odp.data)
        guard case .presentation(let deck) = try OfficeDocument(data: opened.convertData(to: .pptx)) else {
            Issue.record("Expected presentation")
            return
        }
        let slide = try #require(deck.slides.first)
        #expect(slide.comments == [comment])
        #expect(slide.title == "Review")
        let titleIndex = try #require(slide.elementIndex(of: .title))
        #expect(slide.elements[titleIndex].frame == frame)
        let shapes = slide.elements.compactMap { element -> AutoShape? in
            guard case .shape(let shape) = element, shape.placeholder == nil else { return nil }
            return shape
        }
        #expect(shapes.prefix(presets.count).map(\.geometry) == presets)
        #expect(shapes.first?.fill == .hex("FF0000") && shapes.first?.stroke == stroke)
        #expect(shapes.last?.fill == fill)
        let lines = slide.elements.compactMap { if case .connector(let item) = $0 { item.stroke } else { nil } }
        #expect(lines == [line])
        let charts = slide.elements.compactMap { if case .chart(let item) = $0 { item.chart } else { nil } }
        verify(try #require(charts.first))
    }
}

extension OpenDocumentEditableFidelityTests {
    @Test func chartClassesAndLocalData() throws {
        let charts = ChartKind.allCases.filter { ![.bubble, .stock, .surface].contains($0) }.map { kind in
            let x: [Double]? = [.scatter, .scatterLines].contains(kind) ? [3, 7, 10] : nil
            let series = ChartSeries(name: "Distance", values: [2, 0, 4], xValues: x, color: blue, blankPoints: [1])
            return OfficeChart(kind, categories: ["A", "B", "C"], series: [series], legendPosition: .none,
                               showsDataLabels: true, numberFormat: "0.00", primaryAxisCrosses: .max)
        }
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 100, height: 80)
        let slide = Slide(elements: charts.map { .chart(ChartElement($0, frame: frame)) })
        let saved = try OfficeDocument(Presentation(slides: [slide])).conversion(to: .odp)
        #expect(!saved.issues.contains { $0.code == "ODF_CHART_AS_PICTURE" })
        let archive = try check(saved.data)
        #expect(archive.entries.filter { $0.path.hasPrefix("ObjectReplacements/") }.count == charts.count)
        guard case .presentation(let deck) = try OfficeDocument(data: saved.data) else { Issue.record("Missing deck"); return }
        let elements = try #require(deck.slides.first?.elements)
        try #require(elements.count == charts.count)
        for (element, chart) in zip(elements, charts) {
            guard case .chart(let item) = element else { Issue.record("Missing editable chart"); continue }
            #expect(item.chart == chart)
        }
        #expect(deck.importIssues.isEmpty)
    }

    @Test func stockAndSurfaceChartsKeepTheirPreview() throws {
        let series = [[8.0, 9], [2.0, 3], [5.0, 6]].enumerated().map { ChartSeries(name: "S\($0.offset)", values: $0.element) }
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 100, height: 80)
        let slides = [ChartKind.stock, .surface].map { kind in
            let chart = OfficeChart(kind, categories: ["A", "B"], series: series)
            return Slide(elements: [.chart(ChartElement(chart, frame: frame))])
        }
        let saved = try OfficeDocument(Presentation(slides: slides)).conversion(to: .odp)
        _ = try check(saved.data)
        #expect(saved.issues.filter { $0.code == "ODF_CHART_AS_PICTURE" }.count == 2)
        guard case .presentation(let deck) = try OfficeDocument(data: saved.data) else { Issue.record("Missing slides"); return }
        #expect(deck.slides.flatMap(\.elements).filter { if case .picture = $0 { true } else { false } }.count == 2)
    }

    @Test func sheetReferencesAreResolvedAfterReadingAllTables() throws {
        var sheet = Worksheet(name: "Plot")
        sheet.addChart(chart, at: try CellAddress("A1"), size: .pt(width: 100, height: 100))
        let data = Worksheet(name: "Other sheet", rows: [["City", "Actual"], ["Osaka", 2], ["Kyoto", 8]])
        var zip = try check(OfficeDocument(Workbook(sheets: [sheet, data])).convertData(to: .ods))
        let index = try #require(zip.entries.firstIndex { $0.path == "Object 1/content.xml" })
        let xml = """
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" office:version="1.3"
          xmlns:chart="urn:oasis:names:tc:opendocument:xmlns:chart:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0">
          <office:body><office:chart><chart:chart chart:class="chart:line"><chart:plot-area>
            <chart:axis chart:dimension="x" chart:name="x">
              <chart:categories table:cell-range-address="$'Other sheet'.$A$2:.$A$3"/>
            </chart:axis>
            <chart:series chart:label-cell-address="'Other sheet'.B1" chart:values-cell-range-address="'Other sheet'.B2:'Other sheet'.B3"/>
          </chart:plot-area></chart:chart></office:chart></office:body>
        </office:document-content>
        """
        zip.entries[index] = ZIPEntry(path: "Object 1/content.xml", data: Data(xml.utf8))
        guard case .spreadsheet(let back) = try OfficeDocument(data: zip.serialize()),
              case .chart(let item) = back.sheets.first?.drawings.first?.content else { Issue.record("Missing linked chart"); return }
        #expect(item.kind == .line && item.categories == ["Osaka", "Kyoto"])
        #expect(item.series.first?.name == "Actual" && item.series.first?.values == [2, 8])
    }

    @Test func validationRangesAndFormulaOperators() throws {
        var sheet = Worksheet(name: "Test")
        sheet["A1"] = Cell(2, formula: "IF(TRUE,2,FALSE)")
        sheet["A2"] = Cell(2, formula: "A1#")
        sheet["A3"] = Cell(2, formula: "@A1")
        sheet["A4"] = Cell(.text("@#"), formula: "\"@#\"")
        let types: [DataValidation.ValidationType] = [.decimal, .time, .date, .textLength, .custom]
        for (index, type) in types.enumerated() {
            let column = CellAddress.columnName(for: index + 2)
            let range = try CellRange("\(column)2:\(column)1048576")
            let validation = DataValidation(ranges: [range], type: type, operator: type == .custom ? nil : .greaterThanOrEqual,
                                            formula1: type == .custom ? "A1>0" : "0")
            sheet.dataValidations.append(validation)
        }
        let result = try OfficeDocument(Workbook(sheets: [sheet])).conversion(to: .ods)
        let archive = try check(result.data)
        let content = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
        #expect(content.contains("IF(TRUE();2;FALSE())") && content.utf8.count < 20_000)
        #expect(result.issues.filter { $0.code == "ODF_CONTENT_DROPPED" }.count == 1)
        guard case .spreadsheet(let back) = try OfficeDocument(data: result.data) else { Issue.record("Not a spreadsheet"); return }
        let read = try #require(back.sheets.first)
        #expect(read.dataValidations == sheet.dataValidations)
        #expect(read["A2"]?.formula == nil && read["A2"]?.value == 2 && read["A3"]?.formula == nil && read["A3"]?.value == 2)
        #expect(read["A4"]?.formula == "\"@#\"")
    }
}

extension OpenDocumentEditableFidelityTests {
    @Test func standardStyleMapsWithoutCalcExtensions() throws {
        var sheet = Worksheet(name: "S", rows: [[2], [7]])
        let range = try CellRange("A1:A2")
        sheet.conditionalFormats = [
            ConditionalFormatRule(ranges: [range], type: .expression, formulas: ["A1>1"], style: CellStyle(isItalic: true)),
            ConditionalFormatRule(ranges: [range], type: .cellIs, priority: 2, operator: .between, formulas: ["2", "6"],
                                  style: CellStyle(isBold: true))
        ]
        var zip = try check(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods))
        let index = try #require(zip.entries.firstIndex { $0.path == "content.xml" })
        var xml = String(decoding: try zip.entries[index].decodedData(), as: UTF8.self)
        let start = try #require(xml.range(of: "<calcext:conditional-formats>"))
        let end = try #require(xml.range(of: "</calcext:conditional-formats>"))
        xml.removeSubrange(start.lowerBound..<end.upperBound)
        zip.entries[index] = ZIPEntry(path: "content.xml", data: Data(xml.utf8))
        guard case .spreadsheet(let result) = try OfficeDocument(data: zip.serialize()) else { Issue.record("Missing sheet"); return }
        let rules = try #require(result.sheets.first?.conditionalFormats)
        #expect(rules.map(\.type) == [.expression, .cellIs])
        #expect(rules.first?.formulas == ["A1>1"] && rules.first?.style?.isItalic == true)
        #expect(rules.last?.operator == .between && rules.last?.formulas == ["2", "6"])
        #expect(rules.last?.style?.isBold == true && rules.last?.ranges == [range])
    }

    @Test func repeatedUnsupportedFormattingIsReportedOnce() throws {
        let style = CellStyle(alignment: .centerContinuous)
        let sheet = Worksheet(name: "Limits", rows: [[Cell(1, style: style), Cell(2, style: style)]])
        let result = try OfficeDocument(Workbook(sheets: [sheet])).conversion(to: .ods)
        _ = try check(result.data)
        #expect(result.issues.map(\.code) == ["ODF_FORMATTING_DROPPED"])
        #expect(result.issues.first?.location == .sheet(0, name: "Limits"))
    }
}

extension OpenDocumentEditableFidelityTests {
    @Test func embeddedObjectsShareANodeBudgetAndCacheNegativeResults() throws {
        let data = Data("<root><one/><two/></root>".utf8)
        let parts = ["A/content.xml", "B/content.xml", "content.xml"].map { ZIPEntry(path: $0, data: data) }
        var limits = SecurityLimits.standard
        limits.maxXMLNodeCount = 5
        let reader = ODFPictures(archive: ZIPArchive(entries: parts), limits: limits)
        func read(_ link: String) throws -> OfficeChart? {
            let object = SwiftOfficeCore.XMLElement("draw:object", [("xlink:href", link)])
            return try reader.chart(SwiftOfficeCore.XMLElement("draw:frame", [], elements: [object]))
        }
        for href in ["", ".", "./", "./.", "%2E", "././", "A", "./A/", "A"] {
            #expect(try read(href) == nil)
        }
        do {
            _ = try read("B")
            Issue.record("Distinct embedded XML must count against the same node limit")
        } catch OfficeError.limitExceeded { }
    }

    @Test func damagedObjectsCountOnceAcrossEquivalentPaths() throws {
        let broken = ZIPEntry(path: "ABC/content.xml", data: Data("<root><one/><two/>".utf8))
        let valid = ZIPEntry(path: "Other/content.xml", data: Data("<root><one/><two/></root>".utf8))
        var limits = SecurityLimits.standard
        limits.maxXMLNodeCount = 5
        let reader = ODFPictures(archive: ZIPArchive(entries: [broken, valid]), limits: limits)
        func read(_ path: String) throws -> OfficeChart? {
            let object = SwiftOfficeCore.XMLElement("draw:object", [("xlink:href", path)])
            return try reader.chart(SwiftOfficeCore.XMLElement("draw:frame", [], elements: [object]))
        }
        for path in ["./abc", "./ABC", "./aBc", "AbC/", "./%41Bc"] {
            #expect(try read(path) == nil)
        }
        do {
            _ = try read("Other")
            Issue.record("Nodes parsed before a malformed closing tag must count against the remaining limit")
        } catch OfficeError.limitExceeded { }
    }

    private func sheetPackage() throws -> ZIPArchive {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = 42
        sheet.addChart(chart, at: try CellAddress("A1"), size: .pt(width: 120, height: 90))
        return try check(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods))
    }

    @Test func malformedChartUsesReplacementImage() throws {
        var archive = try sheetPackage()
        let index = try #require(archive.entries.firstIndex { $0.path == "Object 1/content.xml" })
        archive.entries[index] = ZIPEntry(path: "Object 1/content.xml", data: Data("<broken>".utf8))
        let opened = try OfficeDocument(data: archive.serialize())
        guard case .spreadsheet(let book) = opened, let sheet = book.sheets.first,
              case .picture(let picture) = sheet.drawings.first?.content else {
            Issue.record("Expected the replacement image")
            return
        }
        #expect(sheet["A1"]?.value == 42)
        #expect(picture.data == archive["ObjectReplacements/Object 1"])
        #expect(opened.importIssues.filter { $0.code == "IMPORT_CONTENT_DROPPED" && $0.message.contains("Embedded objects") }.count == 1)
    }

    @Test func sparseRulesStayWithinTheWorksheetBudget() throws {
        var sheet = Worksheet(name: "Sparse", rows: Array(repeating: [1], count: 5_000))
        for index in 1...1_000 {
            let row = index * 5
            let range = try CellRange("A\(row):A\(row)")
            let rule = ConditionalFormatRule(ranges: [range], type: .cellIs, priority: index, operator: .greaterThan,
                                             formulas: [String(index)], style: CellStyle(isBold: true))
            sheet.conditionalFormats.append(rule)
        }
        let output = try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)
        let archive = try check(output)
        let xml = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
        #expect(xml.components(separatedBy: "<style:map ").count == 1_001)
        let lastRule = xml.contains("style:base-cell-address=\"Sparse.A5000\"")
        #expect(lastRule)
    }

    @Test func libreOfficeCellAnchorsAndOpenFormulaConditions() throws {
        var archive = try sheetPackage()
        let index = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
        var xml = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        let start = try #require(xml.range(of: "<table:table "))
        let end = try #require(xml.range(of: "</table:table>"))
        let gap = #"<table:table-row table:number-rows-repeated="9"><table:table-cell/></table:table-row>"#
        let row = """
        <table:table-row><table:table-cell table:number-columns-repeated="4"/><table:table-cell>
          <draw:frame svg:x="2pt" svg:y="5pt" svg:width="80pt" svg:height="50pt">
            <draw:object xlink:href="./Object%201"/><draw:image xlink:href="ObjectReplacements/Object 1"/>
          </draw:frame>
        </table:table-cell></table:table-row>
        """
        let picture = row.replacingOccurrences(of: #"<draw:object xlink:href="./Object%201"/>"#, with: "")
        xml.replaceSubrange(start.lowerBound..<end.upperBound, with: """
        <table:table table:name="S">
          <table:shapes><draw:frame svg:width="80pt" svg:height="50pt">
            <draw:image xlink:href="ObjectReplacements/Object 1"/>
          </draw:frame></table:shapes>
          <table:table-row-group>\(gap)\(row)\(gap)\(picture)</table:table-row-group>\(gap)\(row)
          <calcext:conditional-formats><calcext:conditional-format calcext:target-range-address="S.A1:.A3">
            <calcext:condition calcext:base-cell-address="S.A1" calcext:value="formula-is(AND([.A1]&gt;1;[.B1]&lt;5))"/>
          </calcext:conditional-format></calcext:conditional-formats>
        </table:table>
        """)
        archive.entries[index] = ZIPEntry(path: "content.xml", data: Data(xml.utf8))
        let opened = try OfficeDocument(data: archive.serialize())
        guard case .spreadsheet(let book) = opened, let sheet = book.sheets.first else { Issue.record("No sheet"); return }
        #expect(sheet.drawings.map { $0.from.description } == ["A1", "E10", "E20", "E30"])
        #expect(sheet.drawings.dropFirst().allSatisfy { $0.fromOffset == .pt(x: 2, y: 5) })
        #expect(sheet.conditionalFormats.first?.formulas == ["AND(A1>1,B1<5)"])
        let written = try check(opened.convertData(to: .ods))
        let root = try XMLTreeParser.parse(#require(written["content.xml"])).root
        let table = root.firstChild(localName: "body")?.firstChild(localName: "spreadsheet")?.firstChild(localName: "table")
        let formats = table?.firstChild(localName: "conditional-formats")?.firstChild(localName: "conditional-format")
        #expect(formats?.firstChild(localName: "condition")?.attribute(localName: "value") == "formula-is(AND([.A1]>1;[.B1]<5))")
    }

    @Test func booleanArraysRemainFormulas() throws {
        let formula = "SUM({TRUE,FALSE}*1)"
        let sheet = Worksheet(name: "S", rows: [[Cell(1, formula: formula)]])
        var archive = try check(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods))
        let index = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
        let xml = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        #expect(xml.contains("of:=SUM({TRUE;FALSE}*1)"))
        for token in ["{TRUE;FALSE}", "{TRUE();FALSE()}"] {
            let content = xml.replacingOccurrences(of: "{TRUE;FALSE}", with: token)
            archive.entries[index] = ZIPEntry(path: "content.xml", data: Data(content.utf8))
            guard case .spreadsheet(let book) = try OfficeDocument(data: archive.serialize()) else { Issue.record("No sheet"); return }
            #expect(book.sheets.first?["A1"]?.formula == formula)
        }
    }
}

extension OpenDocumentEditableFidelityTests {
    @Test func emptyChartTablesHaveRowsWithoutInventingPoints() throws {
        let empty = ChartSeries(name: "Future", values: [])
        let charts = [OfficeChart(.columnClustered, series: [empty]), OfficeChart(.line, series: [])]
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 180, height: 100)
        let slide = Slide(elements: charts.map { .chart(ChartElement($0, frame: frame)) })
        let data = try OfficeDocument(Presentation(slides: [slide])).convertData(to: .odp)
        let zip = try check(data)
        for index in 1...2 {
            let xml = String(decoding: try #require(zip["Object \(index)/content.xml"]), as: UTF8.self)
            #expect(xml.contains("<table:table-rows><table:table-row>"))
            #expect(!xml.contains("chart:values-cell-range-address"))
        }
        guard case .presentation(let deck) = try OfficeDocument(data: data) else { Issue.record("Missing deck"); return }
        let saved = deck.slides.flatMap(\.elements).compactMap { if case .chart(let item) = $0 { item.chart } else { nil } }
        #expect(saved == charts)
    }

    @Test func piePointsGridlinesAndComboSeries() throws {
        var slices = ChartSeries(name: "Share", values: [2, 3])
        slices[pointColor: 0] = red
        slices[pointColor: 1] = blue
        let pie = OfficeChart(.pie, series: [slices])
        let bars = ChartSeries(name: "Bars", values: [3, 8])
        let line = ChartSeries(name: "Trend", values: [1, 7], seriesKind: .line)
        var combo = OfficeChart(.columnStacked, series: [bars, line])
        combo.look.categoryGrid = OfficeStrokeStyle(width: .pt(1), color: red)
        combo.look.valueGrid = OfficeStrokeStyle(width: .pt(2), color: blue)
        let frame = OfficeFrame.pt(x: 0, y: 0, width: 180, height: 100)
        let slide = Slide(elements: [pie, combo].map { .chart(ChartElement($0, frame: frame)) })
        let data = try OfficeDocument(Presentation(slides: [slide])).convertData(to: .odp)
        let zip = try check(data)
        let pieXML = String(decoding: try #require(zip["Object 1/content.xml"]), as: UTF8.self)
        let comboXML = String(decoding: try #require(zip["Object 2/content.xml"]), as: UTF8.self)
        #expect(pieXML.components(separatedBy: "<chart:data-point ").count == 3)
        #expect(pieXML.contains("#FF0000") && pieXML.contains("#0000FF"))
        #expect(comboXML.components(separatedBy: "<chart:grid ").count == 3)
        let opened = try OfficeDocument(data: data)
        guard case .presentation(let deck) = opened else { Issue.record("Missing deck"); return }
        let saved = deck.slides.flatMap(\.elements).compactMap { if case .chart(let item) = $0 { item.chart } else { nil } }
        try #require(saved.count == 2)
        #expect(saved[1].kind == .columnStacked && saved[1].series.last?.seriesKind == .line)
        #expect(saved[1].look.categoryGrid == combo.look.categoryGrid && saved[1].look.valueGrid == combo.look.valueGrid)
        #expect(saved[0].series.first?[pointColor: 0] == red && saved[0].series.first?[pointColor: 1] == blue)
        let pptx = try ZIPArchive(data: opened.convertData(to: .pptx))
        let parts = try pptx.entries.filter { $0.path.hasPrefix("ppt/charts/chart") && $0.path.hasSuffix(".xml") }
            .map { String(decoding: try $0.decodedData(), as: UTF8.self) }
        #expect(parts.contains { $0.contains("<c:dPt>") && $0.contains("FF0000") && $0.contains("0000FF") })
        #expect(parts.contains { $0.components(separatedBy: "<c:majorGridlines>").count == 3 })
    }

    @Test func tableDefaultsCJKUnderlineAndListSection() throws {
        let style = WordRunFormat(isBold: true, isItalic: true, underlineStyle: .double, underlineColor: red)
        let para = WordParagraph(content: [.text(WordRun("日本語", format: style))])
        let rows = [WordTableRow(cells: [WordTableCell("A")], height: 22, isExactHeight: true),
                    WordTableRow(cells: [WordTableCell("B")], height: 17)]
        let table = WordTable(rows: rows, alignment: .center)
        let plain = WordTable(rows: rows, hasBorders: false, alignment: .right)
        let list = WordParagraph("First list item", list: WordListItem(kind: .numbered))
        let word = WordDocument(sections: [
            WordSection(blocks: [.paragraph(para), .table(table), .table(plain)], pageSetup: .letter),
            WordSection(blocks: [.paragraph(list)], pageSetup: WordPageSetup(width: 792, height: 612))
        ])
        let data = try OfficeDocument(word).convertData(to: .odt)
        let zip = try check(data)
        let xml = String(decoding: try #require(zip["content.xml"]), as: UTF8.self)
        for suffix in ["asian", "complex"] {
            #expect(xml.contains("style:font-weight-\(suffix)=\"bold\""))
            #expect(xml.contains("style:font-style-\(suffix)=\"italic\""))
        }
        #expect(xml.contains("style:text-underline-type=\"double\"") && xml.contains("style:text-underline-color=\"#FF0000\""))
        #expect(xml.contains("fo:border=\"0.5pt solid #000000\"") && xml.contains("table:align=\"center\""))
        #expect(xml.contains("style:row-height=\"22pt\"") && xml.contains("style:min-row-height=\"17pt\""))
        #expect(!xml.contains("StartSection2"))
        guard case .word(let doc) = try OfficeDocument(data: data), case .text(let run) = doc.paragraphs.first?.content.first else {
            Issue.record("Missing run")
            return
        }
        #expect(run.format.underlineStyle == .double && run.format.underlineColor == red)
        #expect(doc.tables.map(\.alignment) == [.center, .right])
        #expect(doc.tables.map(\.hasBorders) == [true, false])
        #expect(doc.tables.first?.rows.map(\.height) == [22, 17])
        #expect(doc.tables.first?.rows.map(\.isExactHeight) == [true, false])
        #expect(doc.sections.count == 2 && doc.sections.last?.pageSetup.width == 792)
        guard case .paragraph(let first) = doc.sections.last?.blocks.first else { Issue.record("Missing list"); return }
        #expect(first.list?.kind == .numbered && first.plainText == "First list item")
    }

    @Test func slideCharacterFormatting() throws {
        let up = TextStyle(isStrikethrough: true, highlightColor: red, characterSpacing: 1.5, baselineOffsetPercent: 30)
        let down = TextStyle(characterSpacing: -0.5, baselineOffsetPercent: -25)
        let paragraph = TextParagraph(runs: [TextRun("up", style: up), TextRun("down", style: down)])
        let box = TextBox(TextBody(paragraphs: [paragraph]), frame: .pt(x: 10, y: 10, width: 240, height: 120))
        let slide = Slide(elements: [.textBox(box)])
        let data = try OfficeDocument(Presentation(slides: [slide])).convertData(to: .odp)
        _ = try check(data)
        guard case .presentation(let deck) = try OfficeDocument(data: data),
              case .textBox(let saved) = deck.slides.first?.elements.first else { Issue.record("Missing box"); return }
        let styles = try #require(saved.text.paragraphs.first?.runs.map(\.style))
        #expect(styles.first?.highlightColor == red && styles.first?.isStrikethrough == true)
        #expect(styles.map(\.characterSpacing) == [1.5, -0.5])
        #expect(styles.map(\.baselineOffsetPercent) == [30, -25])
    }

    @Test func conditionalNumberFormatAndLibreOfficeBorders() throws {
        var sheet = Worksheet(name: "S")
        let style = CellStyle(textRotation: 45, borders: .all(.thick, color: blue))
        sheet["A1"] = Cell(1, style: style)
        let rule = ConditionalFormatRule(ranges: [try CellRange("A1:A2")], type: .expression,
                                         formulas: ["A1>0"], style: CellStyle(numberFormat: "0.00%"))
        sheet.conditionalFormats = [rule]
        var zip = try check(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods))
        let index = try #require(zip.entries.firstIndex { $0.path == "content.xml" })
        let raw = String(decoding: try zip.entries[index].decodedData(), as: UTF8.self)
        #expect(raw.contains("2.25pt solid"))
        for (width, line) in [("1.76pt", CellBorderLineStyle.medium), ("2.25pt", .thick)] {
            let xml = raw.replacingOccurrences(of: "2.25pt", with: width)
                .replacingOccurrences(of: "style:rotation-angle=\"45\"", with: "style:rotation-angle=\"45deg\"")
            #expect(xml.contains("45deg"))
            zip.entries[index] = ZIPEntry(path: "content.xml", data: Data(xml.utf8))
            guard case .spreadsheet(let book) = try OfficeDocument(data: zip.serialize()), let saved = book.sheets.first else {
                Issue.record("Missing sheet")
                return
            }
            #expect(saved["A1"]?.style.textRotation == 45)
            #expect(saved["A1"]?.style.borders?.left?.style == line)
            #expect(saved.conditionalFormats.first?.style?.numberFormat == "0.00%")
        }
    }
}

extension OpenDocumentEditableFidelityTests {
    @Test func denseSheetsReuseConditionalMappingsAcrossRows() throws {
        for (height, count) in [(10_000, 6), (50_000, 8)] {
            let range = try CellRange("A1:J\(height)")
            let rules = (1...count).map { index in
                ConditionalFormatRule(ranges: [range], type: .cellIs, priority: index, operator: .greaterThan,
                                      formulas: [String(index)], style: CellStyle(isBold: true))
            }
            let row: [Cell] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
            let sheet = Worksheet(name: "Dense", rows: Array(repeating: row, count: height), conditionalFormats: rules)
            let saved = try OfficeDocument(Workbook(sheets: [sheet])).conversion(to: .ods)
            #expect(saved.issues.isEmpty)
            let opened = try OfficeDocument(data: saved.data)
            guard case .spreadsheet(let book) = opened, let result = book.sheets.first else { Issue.record("Missing sheet"); return }
            #expect(opened.importIssues.isEmpty)
            #expect(result["A1"]?.value == 1 && result[height, 10]?.value == 10)
            #expect(result.conditionalFormats.map(\.formulas) == rules.map(\.formulas))
            #expect(result.conditionalFormats.allSatisfy { $0.ranges == [range] && $0.style?.isBold == true })
        }
    }

    @Test func manyStyleMapsDeduplicateWithoutMergingDifferentOrigins() throws {
        let count = 40_000
        let map = SwiftOfficeCore.XMLElement("style:map", [("style:condition", "of:cell-content()>0")])
        var maps: [(SwiftOfficeCore.XMLElement, [CellRange])] = []
        for row in 1...count {
            let start = try CellAddress(row: row, column: 1)
            maps.append((map, [try CellRange(start: start, end: start)]))
        }
        let test = SwiftOfficeCore.XMLElement("calcext:condition", [("calcext:value", ">0")])
        let region = SwiftOfficeCore.XMLElement("calcext:conditional-format", [("calcext:target-range-address", "S.A1")], elements: [test])
        let formats = SwiftOfficeCore.XMLElement("calcext:conditional-formats", [], elements: [region])
        let table = SwiftOfficeCore.XMLElement("table:table", [], elements: [formats])
        var sheet = Worksheet(name: "S")
        let report = ConversionIssues()
        ODFSheetRules.readFormats(table, maps: maps, catalog: ODFStyleCatalog(), sheet: &sheet, report: report)
        #expect(report.issues.isEmpty)
        #expect(sheet.conditionalFormats.count == count)
        #expect(sheet.conditionalFormats.first?.ranges.first?.description == "A1:A1")
        #expect(sheet.conditionalFormats.last?.ranges.first?.description == "A40000:A40000")
    }
}

extension OpenDocumentEditableFidelityTests {
    @Test func excessConditionalMappingsDoNotDiscardCells() throws {
        let ranges = try (0..<32).map { index in
            let address = try CellAddress(row: 2 * index + 1, column: 1)
            return try CellRange(start: address, end: address)
        }
        let rules = (1...8).map { index in
            ConditionalFormatRule(ranges: ranges, type: .cellIs, priority: index, operator: .greaterThan,
                                  formulas: [String(index)], style: CellStyle(isBold: true))
        }
        let sheet = Worksheet(name: "S", rows: [[42]], conditionalFormats: rules)
        var zip = try check(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods))
        let index = try #require(zip.entries.firstIndex { $0.path == "content.xml" })
        var xml = String(decoding: try zip.entries[index].decodedData(), as: UTF8.self)
        let start = try #require(xml.range(of: "<calcext:conditional-formats>"))
        let end = try #require(xml.range(of: "</calcext:conditional-formats>"))
        xml.removeSubrange(start.lowerBound..<end.upperBound)
        zip.entries[index] = ZIPEntry(path: "content.xml", data: Data(xml.utf8))
        let opened = try OfficeDocument(data: zip.serialize(), limits: SecurityLimits(maxXMLNodeCount: 512))
        guard case .spreadsheet(let book) = opened, let saved = book.sheets.first else { Issue.record("Missing sheet"); return }
        #expect(saved["A1"]?.value == 42)
        #expect(saved.conditionalFormats.count == 4)
        #expect(saved.conditionalFormats.last?.ranges == ranges)
        #expect(opened.importIssues.map(\.code) == ["IMPORT_CONTENT_DROPPED"])
    }

    @Test func excessiveOverlappingRulesStillSaveTheSheet() throws {
        var sheet = Worksheet(name: "S", rows: [[17]])
        for column in 1...1_001 {
            let end = try CellAddress(row: 1, column: column)
            let range = try CellRange(start: CellAddress("A1"), end: end)
            sheet.conditionalFormats.append(ConditionalFormatRule(
                ranges: [range], type: .cellIs, priority: column, operator: .greaterThan, formulas: [String(column)]
            ))
        }
        let saved = try OfficeDocument(Workbook(sheets: [sheet])).conversion(to: .ods)
        #expect(saved.issues.map(\.code) == ["ODF_CONTENT_DROPPED"])
        guard case .spreadsheet(let book) = try OfficeDocument(data: saved.data) else { Issue.record("Missing sheet"); return }
        #expect(book.sheets.first?["A1"]?.value == 17)
        #expect(book.sheets.first?.conditionalFormats.count == 1_001)
    }
}
