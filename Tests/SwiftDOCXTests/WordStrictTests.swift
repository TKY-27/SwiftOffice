import Foundation
import Testing
@testable import SwiftDOCX
@testable import SwiftOfficeCore

/// ISO/IEC 29500 Strict files bind the usual prefixes to other namespaces.
@Suite("Word strict files")
struct WordStrictTests {
    private static let strict = "http://purl.oclc.org/ooxml/"

    private func strictFile(body: String) throws -> Data {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph(WordParagraph("x"))]).data())
        package.setBinaryPart("/word/document.xml", data: Data("""
        <w:document xmlns:w="\(Self.strict)wordprocessingml/main" xmlns:r="\(Self.strict)officeDocument/relationships"
         xmlns:wp="\(Self.strict)drawingml/wordprocessingDrawing" xmlns:a="\(Self.strict)drawingml/main" w:conformance="strict">
        <w:body>\(body)</w:body></w:document>
        """.utf8))
        for (part, relationships) in package.relationshipsByPart {
            package.relationshipsByPart[part] = relationships.map {
                var copy = $0
                copy.type = $0.type.replacingOccurrences(
                    of: "http://schemas.openxmlformats.org/officeDocument/2006/", with: Self.strict + "officeDocument/"
                ).replacingOccurrences(of: "extended-properties", with: "extendedProperties")
                return copy
            }
        }
        return try package.serialize()
    }

    private let paragraph = """
    <w:p w:rsidR="00E13AB6"><w:bookmarkStart w:id="1" w:name="ABookmark"/><w:r><w:t>This is the bookmark here.</w:t></w:r>\
    <w:bookmarkEnd w:id="1"/><w:r><w:t xml:space="preserve"> Your headings change.</w:t></w:r></w:p>
    """

    @Test func anEditElsewhereKeepsTheRangeOfABookmark() throws {
        let drawing = "<w:p><w:r><w:drawing><wp:inline><a:graphic><a:graphicData uri=\"\(Self.strict)drawingml/lockedCanvas\"/>"
            + "</a:graphic></wp:inline></w:drawing></w:r></w:p>"
        let source = try strictFile(body: paragraph + drawing)
        var document = try WordDocument(data: source)
        #expect(try document.data() == source)
        document.append(.paragraph(WordParagraph("New")))
        let saved = try OPCPackage(data: document.data())
        let xml = String(decoding: try #require(saved.partData("/word/document.xml")), as: UTF8.self)
        #expect(xml.contains(paragraph))
        for path in saved.partPaths {
            #expect(!String(decoding: saved.partData(path) ?? Data(), as: UTF8.self).contains(Self.strict), "\(path)")
        }
        #expect(!xml.contains("conformance"))
        #expect(xml.contains("drawingml/2006/lockedCanvas"))
        #expect(!saved.relationshipsByPart.values.joined().contains { $0.type.hasPrefix(Self.strict) })
        #expect(saved.relationships(for: "/").filter { $0.type.hasSuffix("properties") }.count
            == Set(saved.relationships(for: "/").map(\.target)).count - 1)
        #expect(try WordDocument(data: saved.serialize()).plainText().contains("New"))
    }

    /// `Strict01.docx`: each drawing declares the namespace of relationships again.
    @Test func anEditedChartAndItsNeighboursKeepTheirParts() throws {
        let charts = (1...3).map { number in
            WordBlock.paragraph(WordParagraph(content: [.chart(WordChart(
                OfficeChart(.line, categories: ["A"], series: [ChartSeries(name: "S\(number)", values: [1])])
            ))]))
        }
        var package = try OPCPackage(data: WordDocument(blocks: charts).data())
        let main = "/word/document.xml"
        func strict(_ text: String) -> String {
            text.replacingOccurrences(
                of: "http://schemas\\.openxmlformats\\.org/(\\w+)/2006/", with: Self.strict + "$1/", options: .regularExpression
            )
        }
        let xml = strict(String(decoding: try #require(package.partData(main)), as: UTF8.self))
        #expect(xml.contains("<c:chart") && xml.contains("xmlns:r=\"\(Self.strict)"))
        package.setBinaryPart(main, data: Data(xml.utf8))
        var document = try WordDocument(data: package.serialize())
        guard case .paragraph(var paragraph) = document.blocks[0], case .chart(var chart) = paragraph.content[0] else {
            Issue.record("Expected a chart")
            return
        }
        chart.chart.series[0].name = "New"
        paragraph.content[0] = .chart(chart)
        document.sections[0].blocks[0] = .paragraph(paragraph)
        let saved = try WordDocument(data: document.data())
        let names = saved.blocks.compactMap { block -> String? in
            guard case .paragraph(let paragraph) = block, case .chart(let chart)? = paragraph.content.first else { return nil }
            return chart.chart.series[0].name
        }
        #expect(names == ["New", "S2", "S3"])
        #expect(try OPCPackage(data: saved.data()).partPaths.filter { $0.hasSuffix(".xlsx") }.count == 3)
    }

    @Test(arguments: [
        ("drawingml/main", "drawingml/2006/main"), ("officeDocument/relationships/image", "officeDocument/2006/relationships/image"),
        ("officeDocument/relationships/extendedProperties", "officeDocument/2006/relationships/extended-properties"),
        ("officeDocument/customProperties", "officeDocument/2006/custom-properties")
    ])
    func strictAddressesHaveATransitionalForm(strict: String, transitional: String) {
        #expect(OPCPackage.transitionalAddress(Self.strict + strict) == "http://schemas.openxmlformats.org/" + transitional)
        #expect(OPCPackage.transitionalAddress("urn:other") == "urn:other")
    }
}
