import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

@Suite("Sanitizing charts")
struct SanitizerChartTests {
    /// The workbook of a chart can have more in it than the chart shows.
    @Test func aCleanRoomRebuildLeavesTheOldWorkbookBehind() throws {
        let chart = OfficeChart(.line, categories: ["A"], series: [ChartSeries(name: "S", values: [1])])
        let group = ShapeGroup(frame: .inches(x: 1, y: 1, width: 3, height: 3), elements: [
            .chart(ChartElement(chart, frame: .inches(x: 1, y: 1, width: 3, height: 3)))
        ])
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [.group(group)])]).data())
        let path = "/ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx"
        let bytes = try #require(package.partData(path))
        var workbook = try OPCPackage(data: bytes)
        workbook.setBinaryPart("/xl/notes.xml", contentType: "application/xml", data: Data("<n/>".utf8))
        workbook.addRelationship(from: "/xl/workbook.xml", type: "urn:notes", target: "notes.xml")
        package.setBinaryPart(path, data: try workbook.serialize())
        var document = try OfficeDocument(data: package.serialize())
        _ = try document.sanitize(options: SanitizeOptions(rebuildsFile: true))
        let saved = try OPCPackage(data: document.data())
        let books = saved.partPaths.filter { $0.hasSuffix(".xlsx") }
        #expect(books.count == 1)
        for book in books {
            let data = try #require(saved.partData(book))
            #expect(!(try OPCPackage(data: data)).hasPart("/xl/notes.xml"))
        }
    }
}
