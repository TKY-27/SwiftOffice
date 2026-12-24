import Foundation
import Testing
@testable import SwiftDOCX

/// Cover pages and tables of contents often end a section inside a content control that goes on in the next one.
@Suite("Sections that end inside a content control")
struct WordControlledSectionTests {
    private typealias Element = SwiftOfficeCore.XMLElement
    private static let section = "<w:sectPr><w:pgSz w:w=\"6000\" w:h=\"8000\"/></w:sectPr>"

    /// The break has a paragraph to itself or one with text, in one control or in two.
    private static let breaks = ["<w:p><w:pPr>\(section)</w:pPr></w:p>", "<w:p><w:pPr>\(section)</w:pPr><w:r><w:t>last</w:t></w:r></w:p>"]
    private static let documents = breaks.flatMap { ending in
        let content = "<w:p><w:r><w:t>cover</w:t></w:r></w:p>\(ending)"
        let inner = "<w:sdt><w:sdtPr><w:id w:val=\"8\"/></w:sdtPr><w:sdtContent>\(content)</w:sdtContent></w:sdt>"
        return [content, inner].map { content in
            """
            <w:sdt><w:sdtPr><w:id w:val="7"/><w:docPartObj><w:docPartGallery w:val="Cover Pages"/></w:docPartObj></w:sdtPr><w:sdtContent>\
            \(content)<w:p><w:r><w:t>inside</w:t></w:r></w:p></w:sdtContent></w:sdt><w:p><w:r><w:t>outside</w:t></w:r></w:p><w:sectPr/>
            """
        }
    }

    private static func saved(_ document: WordDocument) throws -> [Element] {
        let root = try #require(try OPCPackage(data: document.data()).xmlPart("/word/document.xml")?.root)
        return try #require(root.firstChild(localName: "body")).elementChildren
    }

    @Test(arguments: documents)
    func sectionsAreReadAndSavedInTheirControl(body: String) throws {
        let source = try WordFixtures.package(document: WordFixtures.wrap(body))
        var document = try WordDocument(data: source)
        try #require(document.sections.count == 2)
        #expect(document.sections[0].pageSetup.width == 300)
        #expect(document.sections[1].blocks.map { WordPlainText.blocks([$0]) } == ["inside", "outside"])
        #expect(try document.pageCount() == 2)
        let part = "/word/document.xml"
        #expect(try OPCPackage(data: document.data()).partData(part) == OPCPackage(data: source).partData(part), "untouched")

        guard case .paragraph(var cover) = document.sections[0].blocks[0] else { return }
        cover.content = [.text(WordRun("new cover"))]
        document.sections[0].blocks[0] = .paragraph(cover)
        let elements = try Self.saved(document)
        #expect(elements.map(\.localName) == ["sdt", "p", "sectPr"], "still one control")
        #expect(elements[0].textContent.contains("new cover"))
        let original = try WordStructurePreservationTests.parse(body)
        #expect(Self.shape(elements[0]) == Self.shape(original[0]), "the break stands where it was")
    }

    /// Names of the elements around paragraphs and section breaks, in order.
    private static func shape(_ element: Element) -> [String] {
        let isWanted = ["sdt", "sdtContent", "p", "sectPr", "id"].contains(element.localName)
        return (isWanted ? [element.localName] : []) + element.elementChildren.flatMap(shape)
    }
}
