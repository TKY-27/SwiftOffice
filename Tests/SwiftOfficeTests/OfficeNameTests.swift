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

    @Test("A bookmark in a control that holds one value goes around it, and is read again")
    func bookmarksInControls() throws {
        let kinds: [WordContentControlKind] = [
            .plainText, .date(format: nil), .dropDownList(options: ["a"]), .checkbox(isChecked: true), .richText
        ]
        for kind in kinds {
            let info = WordContentControlInfo(id: 5, kind: kind)
            var single = WordParagraph(content: [.text(WordRun("One"))], alignment: .center)
            (single.contentControl, single.bookmarks) = (info, ["single"])
            let cell = WordTableCell(blocks: [.paragraph(single)])
            let link = WordParagraph(content: [.text(WordRun("Link", hyperlink: "#single"))])
            let document = WordDocument(blocks: [.table(WordTable(rows: [WordTableRow(cells: [cell])])), .paragraph(link)])
            let xml = try text(OPCPackage(data: document.data()), "/word/document.xml")
            let order = try ["<w:jc ", "<w:bookmarkStart ", "<w:sdt>", "One", "</w:sdt>", "<w:bookmarkEnd "].map {
                try #require(xml.range(of: $0)).lowerBound
            }
            if kind != .richText { #expect(order == order.sorted(), "\(kind)") }
            let read = try WordDocument(data: document.data())
            #expect(read.contentControls.map(\.kind) == [kind])
            #expect(!read.validate().issues.contains { $0.code == "DOCX_UNRESOLVED_BOOKMARK" })
        }

        // Several paragraphs in one control, as other programs write them.
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("End")]).data())
        let control = "<w:sdt><w:sdtPr><w:id w:val=\"9\"/><w:text/></w:sdtPr><w:sdtContent>"
            + "<w:p><w:bookmarkStart w:id=\"3\" w:name=\"both\"/>"
            + "<w:r><w:t>A</w:t></w:r></w:p><w:p><w:r><w:t>B</w:t></w:r><w:bookmarkEnd w:id=\"3\"/><w:bookmarkStart w:id=\"4\" "
            + "w:name=\"empty\"/><w:bookmarkEnd w:id=\"4\"/></w:p></w:sdtContent></w:sdt>"
        let body = try text(package, "/word/document.xml").replacingOccurrences(of: "<w:body>", with: "<w:body>" + control)
        package.parts["/word/document.xml"] = Data(body.utf8)
        var document = try WordDocument(data: package.serialize())
        document.append(.paragraph("New"))
        let saved = try text(OPCPackage(data: document.data()), "/word/document.xml")
        #expect(saved.contains("w:name=\"both\"/><w:sdt>") && saved.contains("</w:sdt><w:bookmarkEnd w:id=\"3\"/>"))
        #expect(saved.contains("w:name=\"empty\"/><w:bookmarkEnd w:id=\"4\"/></w:p></w:sdtContent>"))
    }

    @Test("Each further reference to a note gets a copy of the note")
    func notesWithSeveralReferences() throws {
        var body = WordParagraph("In note")
        body.bookmarks = ["inside"]
        let notes = [WordNote(id: 1, blocks: [.paragraph(body)]), WordNote(id: 2, text: "Other")]
        let deleted = WordInlineRevision(type: .deletion, author: "A", content: [.footnoteReference(1), .endnoteReference(2)])
        var document = WordDocument(
            blocks: [.paragraph(WordParagraph(content: [.footnoteReference(1), .footnoteReference(2), .endnoteReference(2)]))],
            footnotes: notes, endnotes: [WordNote(id: 2, text: "End")]
        )
        document.append(.paragraph(WordParagraph(content: [.revision(deleted), .footnoteReference(1)])))
        #expect(document.validate().errors.isEmpty)
        var read = try WordDocument(data: document.data())
        for paragraph in 0..<2 {
            let package = try OPCPackage(data: read.data()), xml = try text(package, "/word/document.xml")
            for (kind, expected) in [("footnote", 4 + paragraph * 2), ("endnote", 2 + paragraph)] {
                let marks = xml.matches(of: /<w:(foot|end)noteReference w:id="(\d+)"/).filter { $0.1 + "note" == kind }.map { $0.2 }
                #expect(marks.count == expected && Set(marks).count == expected, "\(kind) \(marks)")
            }
            let written = try text(package, "/word/footnotes.xml")
            #expect(written.matches(of: /In note/).count == 3 + paragraph && written.matches(of: /"inside"/).count == 1)
            // A copied paragraph brings its notes along.
            if paragraph == 0 { read.append(read.sections[0].blocks[0]) }
        }
    }

    @Test("A note goes with its reference, and its picture with it")
    func notesWithoutReferences() throws {
        let picture = WordInline.image(WordImage(image: OfficeSamples.png, width: 10, height: 10))
        func note(_ id: Int, _ text: String) -> WordNote {
            WordNote(id: id, blocks: [.paragraph(WordParagraph(content: [.text(WordRun(text)), picture]))])
        }
        func reference(_ id: Int, _ format: WordRunFormat = WordRunFormat()) -> WordBlock {
            .paragraph(WordParagraph(content: [.text(WordRun("Text \(id)", format: format)), .footnoteReference(id)]))
        }
        func saved(_ document: WordDocument) throws -> (notes: [String], pictures: Int) {
            let package = try OPCPackage(data: document.data())
            let notes = package.partData("/word/footnotes.xml").map { String(decoding: $0, as: UTF8.self) } ?? ""
            let found = notes.matches(of: /Note \w+/).map { String($0.0) }
            #expect(try found.count == WordDocument(data: document.data()).footnotes.count)
            return (found, package.partPaths.filter { $0.contains("/media/") }.count)
        }

        let file = try WordDocument(data: WordDocument(blocks: [reference(1), reference(2)], footnotes: [note(1, "Note one")]
            + [WordNote(id: 2, text: "Note two")]).data())
        #expect(try saved(file) == (["Note one", "Note two"], 1))
        for index in 0..<2 {
            var document = file
            document.sections[0].blocks.remove(at: index)
            #expect(try saved(document) == ([index == 0 ? "Note two" : "Note one"], index))
        }

        // A file that has a note without a reference: text stays, a drawing cannot.
        var package = try OPCPackage(data: file.data())
        let body = try text(package, "/word/document.xml").replacing(/<w:footnoteReference [^>]*>/, with: "")
        package.parts["/word/document.xml"] = Data(body.utf8)
        var alone = try WordDocument(data: package.serialize())
        #expect(try saved(alone).notes.count == 2)
        alone.append(.paragraph("New"))
        #expect(try saved(alone) == (["Note two"], 0))

        // The text with the reference is hidden, so sanitizing removes it.
        let hidden = WordRunFormat(isHidden: true)
        let secret = WordParagraph(content: [.revision(WordInlineRevision(
            type: .deletion, author: "A", content: [.text(WordRun("Gone", format: hidden)), .footnoteReference(1)]
        ))])
        let source = WordDocument(blocks: [.paragraph(secret), reference(2)], footnotes: [note(1, "Note one"), note(2, "Note two")])
        for options in [SanitizeOptions.strict, .maximum] {
            guard case .word(let clean) = try OfficeDocument(data: source.data()).sanitized(options: options).document else { return }
            #expect(try saved(clean).notes == ["Note two"])
        }

        // Notes of another document that came without the text that refers to them.
        var merged = file
        let other = try WordDocument(data: source.data())
        merged.footnotes += other.footnotes
        merged.append(other.sections[0].blocks[1])
        #expect(merged.validate().issues.contains { $0.code == "DOCX_UNREFERENCED_NOTE" })
        #expect(try saved(merged).notes.sorted() == ["Note one", "Note two", "Note two"])
    }

    @Test("A picture control without a picture becomes one for any content")
    func pictureControls() throws {
        let control = "<w:sdt><w:sdtPr><w:id w:val=\"9\"/><w:picture/></w:sdtPr><w:sdtContent><w:p><w:r><w:t>No picture</w:t></w:r></w:p>"
            + "</w:sdtContent></w:sdt>"
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("End")]).data())
        for picture in ["", "<w:p><w:r><w:pict/></w:r></w:p>"] {
            let content = control.replacingOccurrences(of: "<w:sdtContent>", with: "<w:sdtContent>" + picture)
            let body = try text(OPCPackage(data: WordDocument(blocks: [.paragraph("End")]).data()), "/word/document.xml")
                .replacingOccurrences(of: "<w:body>", with: "<w:body>" + content)
            package.parts["/word/document.xml"] = Data(body.utf8)
            var document = try WordDocument(data: package.serialize())
            document.append(.paragraph("New"))
            let saved = try text(OPCPackage(data: document.data()), "/word/document.xml")
            #expect(saved.contains("<w:id w:val=\"9\"/>") && saved.contains("<w:picture/>") == !picture.isEmpty)
        }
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
