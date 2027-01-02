import Foundation
import SwiftOfficeRender
import Testing
@testable import SwiftDOCX
@testable import SwiftOfficeCore

/// Charts in Word share the way of saving with those in PowerPoint; see `ChartWorkbookTests`.
@Suite("DOCX chart edits")
struct WordChartEditTests {
    private let chartPath = "/word/charts/chart1.xml", bookPath = "/word/embeddings/Microsoft_Excel_Worksheet1.xlsx"

    private func document() throws -> WordDocument {
        let chart = OfficeChart(.line, title: "Sales", categories: ["Jan", "Feb"], series: [ChartSeries(name: "North", values: [1, 2])])
        var package = try OPCPackage(data: WordDocument(blocks: [
            .paragraph(WordParagraph("Text")), .paragraph(WordParagraph(content: [.chart(WordChart(chart))]))
        ]).data())
        let xml = String(decoding: try #require(package.partData(chartPath)), as: UTF8.self)
            .replacingOccurrences(of: "<c:marker val=\"1\"/>", with: "<c:hiLowLines/><c:marker val=\"1\"/>")
        package.setBinaryPart(chartPath, data: Data(xml.utf8))
        let bytes = try #require(package.partData(bookPath))
        var book = try OPCPackage(data: bytes)
        book.setBinaryPart("/xl/media/note.png", data: Data([1, 2, 3]))
        book.addRelationship(from: "/xl/workbook.xml", type: "urn:note", target: "media/note.png")
        package.setBinaryPart(bookPath, data: try book.serialize())
        let main = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
            .replacingOccurrences(of: "<wp:cNvGraphicFramePr/>", with: "<wp:cNvGraphicFramePr><a:locks/></wp:cNvGraphicFramePr>")
        package.setBinaryPart("/word/document.xml", data: Data(main.utf8))
        return try WordDocument(data: package.serialize())
    }

    private func edit(_ block: WordBlock, _ change: (inout WordChart) -> Void) -> WordBlock {
        guard case .paragraph(var paragraph) = block, case .chart(var chart)? = paragraph.content.first else { return block }
        change(&chart)
        paragraph.content[0] = .chart(chart)
        return .paragraph(paragraph)
    }

    private func charts(_ document: WordDocument) -> [WordChart] {
        document.blocks.compactMap { block in
            if case .paragraph(let paragraph) = block, case .chart(let chart)? = paragraph.content.first { chart } else { nil }
        }
    }

    @Test func aValueChangesInTheChartAndInItsWorkbook() throws {
        var document = try document()
        let source = try OPCPackage(data: document.data())
        document.sections[0].blocks[1] = edit(document.blocks[1]) { $0.chart.series[0].values[1] = 70 }
        #expect(!document.validate().issues.contains { $0.code == "DOCX_CHART_WORKBOOK_NOT_UPDATED" })
        let saved = try OPCPackage(data: document.data())
        #expect(Set(saved.partPaths) == Set(source.partPaths))
        #expect(try saved.xmlPart("/word/document.xml")?.root == source.xmlPart("/word/document.xml")?.root)
        #expect(String(decoding: saved.partData(chartPath) ?? Data(), as: UTF8.self).contains("<c:hiLowLines/>"))
        let bytes = try #require(saved.partData(bookPath))
        let book = try OPCPackage(data: bytes)
        #expect(book.partData("/xl/media/note.png") == Data([1, 2, 3]))
        #expect(String(decoding: book.partData("/xl/worksheets/sheet1.xml") ?? Data(), as: UTF8.self).contains("r=\"B3\"><v>70</v>"))
        #expect(try charts(WordDocument(data: saved.serialize())) == charts(document))
    }

    @Test func aCopyAndAChartFromAnotherDocumentKeepTheirOwnData() throws {
        var document = try document()
        document.append(edit(document.blocks[1]) { $0.chart.title = "Copy"; $0.width = 100 })
        let other = OfficeChart(.pie, categories: ["A"], series: [ChartSeries(name: "Other", values: [9])])
        var second = try WordDocument(data: WordDocument(blocks: [.paragraph(WordParagraph(content: [.chart(WordChart(other))]))]).data())
        second.append(document.blocks[1])
        document.append(second.blocks[0])
        let saved = try OPCPackage(data: document.data())
        let result = try charts(WordDocument(data: saved.serialize()))
        #expect(result.map(\.chart) == charts(document).map(\.chart))
        #expect(Set(result.compactMap(\.chartSource?.path)).count == 3)
        #expect(Set(result.compactMap(\.chartSource?.workbookPath)).count == 3)
        let copyPath = try #require(result[1].chartSource?.workbookPath)
        let copy = try #require(saved.partData(copyPath))
        #expect(try OPCPackage(data: copy).hasPart("/xl/media/note.png"))
        #expect(try charts(WordDocument(data: second.data())).map(\.chart.series[0].name) == ["Other", "North"])
    }

    @Test func aCellWithAFormulaStaysAndIsReported() throws {
        var package = try OPCPackage(data: document().data())
        let bytes = try #require(package.partData(bookPath))
        var book = try OPCPackage(data: bytes)
        let sheet = String(decoding: try #require(book.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        let withFormula = sheet.replacingOccurrences(of: "<v>1</v>", with: "<f>1</f><v>1</v>")
        book.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data(withFormula.utf8))
        package.setBinaryPart(bookPath, data: try book.serialize())
        var document = try WordDocument(data: package.serialize())
        document.sections[0].blocks[1] = edit(document.blocks[1]) { $0.chart.series[0].values[0] = 70 }
        #expect(document.validate().issues.contains { $0.code == "DOCX_CHART_WORKBOOK_NOT_UPDATED" })
        let saved = try OPCPackage(data: document.data())
        #expect(saved.partData(bookPath) == package.partData(bookPath))
        #expect(try charts(WordDocument(data: saved.serialize()))[0].chart.series[0].values == [70, 2])
    }
}
