import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

private func text(_ package: OPCPackage, _ path: String) throws -> String { try OfficeRepairTests.text(package, path) }

/// Names that a file cannot hold get another one, which no other object has and which every reference uses.
@Suite("Names that Office does not allow")
struct OfficeNameTests {
    @Test("Long bookmark names stay different, and links, tables of contents and fields in every story follow them")
    func longBookmarks() throws {
        let start = String(repeating: "a", count: 40), names = [start + "-first", start + "-second"]
        func run(_ text: String) -> WordInline { .text(WordRun(text)) }
        func paragraph(_ content: WordInline..., bookmarks: [String] = [], style: WordParagraphStyle = .normal) -> WordBlock {
            var paragraph = WordParagraph(content: content, style: style)
            paragraph.bookmarks = bookmarks
            return .paragraph(paragraph)
        }
        let references: [WordInline] = names.flatMap { name -> [WordInline] in
            [.text(WordRun("Link", hyperlink: "#" + name)), .field(.custom("PAGEREF \(name) \\h", cachedResult: "1")),
             .field(.custom("HYPERLINK \\l \"\(name)\"", cachedResult: "Link"))]
        }
        let box = WordShape(width: 90, height: 90, textBlocks: [.paragraph(WordParagraph(content: references))])
        let inTable = WordTable(rows: [WordTableRow(cells: [
            WordTableCell(blocks: [paragraph(run("Cell"), bookmarks: ["_Toc1"])])
        ])])
        let blocks = [
            paragraph(.field(.toc())), paragraph(run("One"), bookmarks: [names[0]], style: .heading(1)),
            paragraph(run("Two"), bookmarks: [names[1]], style: .heading(1)), paragraph(run("Three"), style: .heading(1)),
            paragraph(run("Short"), bookmarks: [start.uppercased()]), .table(inTable), paragraph(.shape(box), .footnoteReference(1))
        ]
        let note = WordNote(id: 1, blocks: [.paragraph(WordParagraph(content: references))])
        let data = try WordDocument(blocks: blocks, header: [.paragraph(WordParagraph(content: references))], footnotes: [note]).data()
        let package = try OPCPackage(data: data)
        let body = try text(package, "/word/document.xml")
        let short = [String(repeating: "a", count: 38) + "_2", start.dropLast(2) + "_3"]
        let marks = body.matches(of: /<w:bookmarkStart [^>]*w:name="([^"]*)"/).map { String($0.1) }
        #expect(marks == short + ["_Toc2", start.uppercased(), "_Toc1"])
        #expect(body.matches(of: /w:anchor="([^"]*)"/).prefix(3).map { String($0.1) } == short + ["_Toc2"])
        for story in try [body, text(package, "/word/footnotes.xml"), text(package, "/word/header1.xml")] {
            for name in short {
                #expect(story.contains("w:anchor=\"\(name)\"") && story.contains(" PAGEREF \(name) \\h "))
                #expect(story.contains("HYPERLINK \\l \"\(name)\"") || story.contains("HYPERLINK \\l &quot;\(name)&quot;"))
            }
            #expect(!story.contains("-first") && !story.contains("-second"))
        }

        // A file that has a long name keeps it, with everything that leads to it.
        var old = package
        old.parts["/word/document.xml"] = Data(body.replacingOccurrences(of: short[0], with: names[0]).utf8)
        var document = try WordDocument(data: old.serialize())
        document.append(paragraph(.text(WordRun("New", hyperlink: "#" + names[0]))))
        document.append(paragraph(run("New"), bookmarks: [names[0] + "-new"]))
        let saved = try text(OPCPackage(data: document.data()), "/word/document.xml")
        #expect(saved.contains("w:name=\"\(names[0])\"") && saved.contains("w:anchor=\"\(names[0])\"") && !saved.contains("-new"))
    }

    @Test("Style names of OpenDocument that differ in a comma stay different")
    func openDocumentStyleNames() throws {
        let styles = ["Big, red", "big; Red", "Big; red 2"].enumerated().map {
            "<style:style style:name=\"S\($0)\" style:display-name=\"\($1)\" style:family=\"paragraph\"/>"
        }
        let data = try OfficeRepairTests.openDocument(
            "<office:styles>\(styles.joined())</office:styles><office:body><office:text><text:p text:style-name=\"S0\">a</text:p>"
                + "</office:text></office:body>", "text"
        )
        let xml = try text(OPCPackage(data: OfficeDocument(data: data).convertData(to: .docx)), "/word/styles.xml")
        let names = xml.matches(of: /<w:name w:val="([^"]*)"/).map { $0.1.lowercased() }
        #expect(Set(names).count == names.count && names.contains("big; red 3"))
    }

    @Test("Names of OpenDocument that Excel would write alike stay different, in formulas too")
    func openDocumentNamesThatCollide() throws {
        let names = [("a_b", "1"), ("a b", "2"), ("a-b", "3"), ("_TAX2024", "4"), ("tax2024", "5")].map {
            "<table:named-expression table:name=\"\($0)\" table:expression=\"of:=\($1)\"/>"
        }
        let local = "<table:named-expressions><table:named-expression table:name=\"A B\" table:expression=\"of:=TAX2024\"/>"
            + "</table:named-expressions>"
        let formula = "of:=a_b+$$'a b'+$$'a-b'+_TAX2024+TAX2024+$$a_b+RC1"
        let data = try OfficeRepairTests.openDocument(
            "<office:body><office:spreadsheet><table:table table:name=\"S\"><table:table-row>"
                + "<table:table-cell table:formula=\"\(formula)\" office:value-type=\"float\" office:value=\"7\"/>"
                + "</table:table-row>\(local)</table:table><table:named-expressions>"
                + names.joined() + "</table:named-expressions><table:database-ranges><table:database-range table:name=\"a_b\" "
                + "table:target-range-address=\"S.A1:S.A2\"/></table:database-ranges></office:spreadsheet></office:body>", "spreadsheet"
        )
        guard case .spreadsheet(let book) = try OfficeDocument(data: data) else { throw OfficeError.invalidArgument("no workbook") }
        #expect(book.definedNames == ["a_b": "1", "a_b_2": "2", "a_b_3": "3", "_TAX2024": "4", "_tax2024_2": "5"])
        #expect(book.sheets[0].definedNames == ["a_b_2": "_tax2024_2"])
        #expect(book.sheets[0]["A1"]?.formula == "a_b+a_b_2+a_b_3+_TAX2024+_tax2024_2+a_b+_RC1")
    }

    @Test("A document that has a text box inside another one already can be edited, saved and converted")
    func nestedTextBoxesOfAFile() throws {
        func body(_ text: String) throws -> OPCPackage {
            let shape = WordShape(width: 50, height: 50, textBlocks: [.paragraph(WordParagraph(text))])
            let blocks: [WordBlock] = [.paragraph("Text"), .paragraph(WordParagraph(content: [.shape(shape)]))]
            return try OPCPackage(data: WordDocument(blocks: blocks).data())
        }
        func run(_ xml: String) throws -> Substring {
            let text = try #require(xml.range(of: "<w:txbxContent>"))
            let start = try #require(xml.range(of: "<w:r>", options: .backwards, range: xml.startIndex..<text.lowerBound))
            let close = try #require(xml.range(of: "</w:txbxContent>", range: text.upperBound..<xml.endIndex))
            let end = try #require(xml.range(of: "</w:r>", range: close.upperBound..<xml.endIndex))
            return xml[start.lowerBound..<end.upperBound]
        }
        var package = try body("Outer")
        let inner = try run(text(body("Inner"), "/word/document.xml"))
        let xml = try text(package, "/word/document.xml")
        let nested = xml.replacingOccurrences(of: "</w:p></w:txbxContent>", with: inner + "</w:p></w:txbxContent>")
        package.parts["/word/document.xml"] = Data(nested.utf8)
        let file = try WordDocument(data: package.serialize())
        // In another document the box is new, and Word would refuse that document.
        #expect(throws: OfficeError.self) { try WordDocument(blocks: file.sections[0].blocks).data() }
        for step in 0..<4 {
            var document = file
            if step == 1 { document.append(.paragraph("New")) }
            if step == 2 { document.acceptAllRevisions(); document.append(.paragraph("New")) }
            if step == 3 { _ = document.replaceText("Inner", with: "Changed") }
            #expect(try text(OPCPackage(data: document.data()), "/word/document.xml").contains(step == 3 ? "Changed" : "Inner"))
            for format in [OfficeSaveFormat.odt, .dotx] {
                let other = try OfficeDocument(data: OfficeDocument.word(document).convertData(to: format))
                #expect(throws: Never.self) { try other.convertData(to: .docx) }
            }
        }
    }

    @Test("Parts with letters outside ASCII in their names get new names, which types and relationships follow")
    func partNames() throws {
        var package = OPCPackage()
        package.setBinaryPart("/media/画像.png", defaultExtensionType: ("png", "image/png"), data: Data([1]))
        package.setBinaryPart("/media/part.png", data: Data([2]))
        package.setBinaryPart("/フォルダ/Cortázar 1.wav", contentType: "audio/x-wav", data: Data([3]))
        package.setBinaryPart("/media/a.音", defaultExtensionType: ("音", "audio/x"), data: Data([4]))
        package.setBinaryPart("/media/a b.png", data: Data([5]))
        for target in ["media/%E7%94%BB%E5%83%8F.png", "media/part.png", "/フォルダ/Cortázar%201.wav#t=1", "media/a.音", "media/a%20b.png"] {
            package.addRelationship(from: "/", type: "urn:t", target: target)
        }
        package.addRelationship(from: "/フォルダ/Cortázar 1.wav", type: "urn:t", target: "../media/part.png")
        package.addRelationship(from: "/フォルダ/Cortázar 1.wav", type: "urn:t", target: "https://example.com/é", isExternal: true)
        package.overrideContentTypes["/media/_rels/a.xml.rels"] = OPCContentTypes.relationships
        let data = try package.serialize()
        let names = try ZIPArchive(data: data).entries.map(\.path)
        #expect(names.allSatisfy { $0.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F } } && names.contains("media/a%20b.png"))
        let types = String(decoding: try #require(ZIPArchive(data: data)["[Content_Types].xml"]), as: UTF8.self)
        #expect(types.utf8.allSatisfy { $0 < 0x7F } && !types.contains("a.xml.rels"))
        let saved = try OPCPackage(data: data)
        let targets = saved.relationships(for: "/").map(\.target)
        #expect(targets == ["media/part1.png", "media/part.png", "part/Cortzar1.wav#t=1", "media/a", "media/a%20b.png"])
        #expect(targets.map { saved.partData(OPCPackage.resolveTarget($0, relativeTo: "/"))?.first } == [1, 2, 3, 4, 5])
        #expect(saved.contentType(forPart: "/part/Cortzar1.wav") == "audio/x-wav" && saved.contentType(forPart: "/media/a") == "audio/x")
        #expect(saved.relationships(for: "/part/Cortzar1.wav").map(\.target) == ["../media/part.png", "https://example.com/é"])
    }
}
