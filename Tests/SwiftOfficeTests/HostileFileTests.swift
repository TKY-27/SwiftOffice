import Foundation
@testable import SwiftDOCX
@testable import SwiftOffice
@testable import SwiftOfficeCore
import SwiftOfficeRender
@testable import SwiftXLSX
import Testing

/// Small files that ask for far more work or memory than their size suggests. Each test took minutes, gigabytes or a
/// crash before the limit that it covers. All tests start at the same time and their time limits include the wait for a thread,
/// which was four minutes on a Windows runner.
@Suite("Small files with a large appetite", .timeLimit(.minutes(15)))
struct HostileFileTests {
    private func expectLimit(_ body: () throws -> Void) {
        #expect { try body() } throws: { error in
            if case .limitExceeded? = error as? OfficeError { return true }
            return false
        }
    }

    // MARK: Packages

    @Test("Tens of thousands of content types do not slow down the lookup of parts")
    func contentTypes() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("VISIBLE")]).data())
        for index in 0 ..< 3_000 { package.setBinaryPart("/extra/\(index).zz", data: Data()) }
        var archive = try ZIPArchive(data: package.serialize())
        let index = try #require(archive.entries.firstIndex { $0.path == "[Content_Types].xml" })
        let types = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        let many = (0 ..< 30_000).map {
            "<Override PartName=\"/a\($0 + 100_000)\" ContentType=\"x\"/><Default Extension=\"e\($0 + 100_000)\" ContentType=\"x\"/>"
        }.joined()
        archive.entries[index] = ZIPEntry(
            path: "[Content_Types].xml", data: Data(types.replacingOccurrences(of: "</Types>", with: many + "</Types>").utf8)
        )
        let data = try archive.serialize()
        #expect(try OfficeDocument(data: data).plainText().contains("VISIBLE"))
        #expect(try OfficeDocument.inspect(data: data).partCount > 3_000)
    }

    @Test("Thousands of links in one part get their IDs quickly, and gaps are still filled")
    func manyRelationships() {
        var package = OPCPackage()
        for index in 0 ..< 20_000 {
            package.addRelationship(from: "/a.xml", type: "t", target: "https://example.invalid/\(index)", isExternal: true)
        }
        #expect(Set(package.relationships(for: "/a.xml").map(\.id)).count == 20_000)
        package.relationshipsByPart["/a.xml"] = ["rId1", "rId3", "x"].map { OPCRelationship(id: $0, type: "t", target: "b") }
        #expect(package.addRelationship(from: "/a.xml", type: "t", target: "c") == "rId2")
        #expect(package.addRelationship(from: "/a.xml", type: "t", target: "c", preferredId: "x") == "rId4")
    }

    @Test("Parts are found without regard to case, and the last spelling is kept")
    func partDictionary() {
        var values: PartDictionary<[Int]> = ["/Word/Document.xml": [1]]
        values["/word/document.xml"]?.append(2)
        #expect(values["/WORD/DOCUMENT.XML"] == [1, 2])
        #expect(values.keys == ["/word/document.xml"])
        values["/word/Document.xml"] = nil
        #expect(values.keys.isEmpty)
    }

    @Test("XML with hundreds of namespaces in effect is refused, also when they add up over several elements")
    func namespaces() throws {
        func xml(_ count: Int) -> Data {
            let half = (0 ..< count / 2).map { " xmlns:a\($0)=\"u\"" }.joined()
            let rest = (0 ..< count / 2).map { " xmlns:b\($0)=\"u\"" }.joined()
            return Data("<r\(half)><s\(rest)/></r>".utf8)
        }
        _ = try XMLTreeParser.parse(xml(256))
        _ = try XMLCanonicalizer.parseForCanonicalization(xml(256))
        expectLimit { _ = try XMLTreeParser.parse(xml(258)) }
        expectLimit { _ = try XMLCanonicalizer.parseForCanonicalization(xml(258)) }
    }

    // MARK: Word

    @Test("A header that a thousand sections share is read a limited number of times")
    func sharedHeader() throws {
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("VISIBLE")]).data())
        package.add("/word/header9.xml", OOX.wordType + "header+xml",
                    "<w:hdr xmlns:w=\"\(OOX.word)\"><w:p/></w:hdr><!--\(String(repeating: " ", count: 100_000))-->")
        package.link(WordThreats.main, "header", id: "rIdH", to: "header9.xml")
        func document(sections: Int) throws -> Data {
            var copy = package
            let header = "<w:headerReference w:type=\"default\" r:id=\"rIdH\" xmlns:r=\"\(OOX.rel)\"/>"
            let section = "<w:p><w:pPr><w:sectPr>\(header)</w:sectPr></w:pPr></w:p>"
            try copy.insert(String(repeating: section, count: sections), before: "<w:sectPr", in: WordThreats.main)
            return try copy.serialize(limits: SecurityLimits(maxCompressionRatio: 0))
        }
        let limits = SecurityLimits(maxTotalUncompressedSize: 5_000_000, maxCompressionRatio: 0)
        #expect(try WordDocument(data: document(sections: 20), limits: limits).sections.count == 21)
        let hostile = try document(sections: 1_000)
        expectLimit { _ = try WordDocument(data: hostile, limits: limits) }
    }

    @Test("Comments that never end are refused when they add up over a document")
    func openComments() throws {
        func document(_ count: Int) throws -> Data {
            var package = try Fixture.word()
            let content = (1 ... count).map { "<w:p><w:commentRangeStart w:id=\"\($0)\"/>\(WordThreats.run("x"))</w:p>" }.joined()
            try package.insert(content, before: "<w:sectPr", in: WordThreats.main)
            return try package.serialize()
        }
        _ = try WordDocument(data: document(300))
        let hostile = try document(5_000)
        expectLimit { _ = try WordDocument(data: hostile) }
    }

    @Test("Tracked changes inside each other are read to a depth that every thread has the stack for")
    func nestedRevisions() throws {
        func document(_ depth: Int) throws -> Data {
            var package = try Fixture.word()
            let open = String(repeating: "<w:ins w:id=\"1\" w:author=\"a\">", count: depth)
            let text = "<w:p>\(open)\(WordThreats.run("inner"))\(String(repeating: "</w:ins>", count: depth))</w:p>"
            try package.insert(text, before: "<w:sectPr", in: WordThreats.main)
            return try package.serialize()
        }
        #expect(try WordDocument(data: document(16)).plainText().contains("inner"))
        let hostile = try document(17)
        expectLimit { _ = try WordDocument(data: hostile) }
    }

    /// Style `s0` is based on `s1` and so on. Only the last one hides its text.
    private func styleChain(_ length: Int, paragraphs: Int) throws -> Data {
        var package = try Fixture.word()
        let styles = (0 ..< length).map {
            "<w:style w:type=\"paragraph\" w:styleId=\"s\($0)\"><w:basedOn w:val=\"s\($0 + 1)\"/></w:style>"
        }.joined() + "<w:style w:type=\"paragraph\" w:styleId=\"s\(length)\"><w:rPr><w:vanish/></w:rPr></w:style>"
        try package.insert(styles, before: "</w:styles>", in: "/word/styles.xml")
        let text = (0 ..< paragraphs).map {
            "<w:p><w:pPr><w:pStyle w:val=\"s\($0 % length)\"/></w:pPr>\(WordThreats.run("THREAT"))</w:p>"
        }.joined()
        try package.insert(text, before: "<w:sectPr", in: WordThreats.main)
        return try package.serialize()
    }

    @Test("A chain of ten thousand styles is read, and sanitizing still follows it to the end")
    func longStyleChain() throws {
        let data = try styleChain(10_000, paragraphs: 2_000)
        _ = try WordDocument(data: data)
        let clean = try OfficeDocument(data: data).sanitized(options: .strict).document
        #expect(try !OPCPackage(data: clean.data()).searchableText().contains { $0.text.contains("THREAT") })
    }

    // MARK: Excel

    @Test("Text of a workbook ends its own calculation after a limit; asking for the calculation has none")
    func implicitCalculation() throws {
        var sheet = Worksheet(name: "A")
        for row in 1 ... 100 { sheet[row, 1] = Cell(formula: "SUM(SEQUENCE(100,100))") }
        let book = Workbook(sheets: [sheet])
        let results = book.withMissingResults(workLimit: 100_000).sheets[0].cells.values.map(\.value)
        #expect(results.contains(.number(50_005_000)) && results.contains(.blank))
        #expect(Set(results).count == 2, "a result that is missing stays missing instead of being an error")
        var calculated = book
        calculated.recalculate()
        #expect(calculated.sheets[0].cells.values.allSatisfy { $0.value == .number(50_005_000) })

        var small = Workbook(sheets: [Worksheet(name: "A")])
        small.sheets[0]["A1"] = Cell(formula: "SUM(SEQUENCE(1000,10))")
        #expect(small.plainText().contains("50005000"))
    }

    @Test("Shared formulas shift references and leave names in other scripts alone")
    func sharedFormulas() {
        let anchor = CellAddress(uncheckedRow: 1, column: 1), target = CellAddress(uncheckedRow: 3, column: 2)
        func shifted(_ formula: String) -> String { SpreadsheetXML.shiftSharedFormula(formula, from: anchor, to: target) }
        #expect(shifted("A1+$B$2+C:C+1:2") == "B3+$B$2+D:D+3:4")
        #expect(shifted("\u{E9}A1+e\u{301}A1+\u{8868}A1+Stra\u{DF}e1") == "\u{E9}A1+e\u{301}A1+\u{8868}A1+Stra\u{DF}e1")
        #expect(shifted("\"A1\"&'A1'!A1&T[A1]") == "\"A1\"&'A1'!B3&T[A1]")
    }

    // MARK: OpenDocument

    private func openDocument(_ kind: String, _ body: String, pictures: [String: Data] = [:]) throws -> Data {
        let names = ["office": "office", "text": "text", "table": "table", "draw": "drawing", "svg": "svg-compatible"].map {
            " xmlns:\($0)=\"urn:oasis:names:tc:opendocument:xmlns:\($1):1.0\""
        }.joined()
        let content = "<office:document-content\(names) xmlns:xlink=\"http://www.w3.org/1999/xlink\"><office:body><office:\(kind)>\(body)"
            + "</office:\(kind)></office:body></office:document-content>"
        var archive = ZIPArchive(entries: [
            ZIPEntry(path: "mimetype", data: Data("application/vnd.oasis.opendocument.\(kind)".utf8), compress: false),
            ZIPEntry(path: "content.xml", data: Data(content.utf8), compress: false)
        ])
        for (path, data) in pictures { archive.entries.append(ZIPEntry(path: path, data: data, compress: false)) }
        return try archive.serialize()
    }

    @Test("Repeated cells that hold tables with repeated cells are refused")
    func nestedRepeats() throws {
        func table(_ levels: Int) -> String {
            let inner = levels == 0 ? "<text:p>x</text:p>" : table(levels - 1)
            return "<table:table><table:table-row><table:table-cell table:number-columns-repeated=\"60\">\(inner)</table:table-cell>"
                + "</table:table-row></table:table>"
        }
        #expect(try OfficeDocument(data: openDocument("text", table(0))).plainText().count { $0 == "x" } == 60)
        let hostile = try openDocument("text", table(6))
        expectLimit { _ = try OfficeDocument(data: hostile) }
    }

    @Test("Spaces that are written as a count add up to a limit", arguments: ["text", "spreadsheet"])
    func countedSpaces(kind: String) throws {
        func body(_ count: Int) -> String {
            let text = "<text:p>a\(String(repeating: "<text:s text:c=\"4096\"/>", count: count))b</text:p>"
            return kind == "text" ? text : "<table:table table:name=\"A\"><table:table-row><table:table-cell>\(text)</table:table-cell>"
                + "</table:table-row></table:table>"
        }
        let spaces = String(repeating: " ", count: 8_192)
        #expect(try OfficeDocument(data: openDocument(kind, body(2))).plainText().contains("a\(spaces)b"))
        let hostile = try openDocument(kind, body(40_000))
        expectLimit { _ = try OfficeDocument(data: hostile) }
    }

    @Test("A picture that is shown many times is unpacked once")
    func sharedPicture() throws {
        let archive = ZIPArchive(entries: [ZIPEntry(path: "Pictures/a.png", data: Data(repeating: 7, count: 100_000))])
        let limits = SecurityLimits(maxCompressionRatio: 0)
        let pictures = ODFPictures(archive: try ZIPArchive(data: archive.serialize(limits: limits), limits: limits), limits: limits)
        let first = try #require(try pictures.data("Pictures/a.png")), second = try #require(try pictures.data("Pictures/a.png"))
        #expect(first.withUnsafeBytes { $0.baseAddress } == second.withUnsafeBytes { $0.baseAddress })
        #expect(try pictures.data("Pictures/b.png") == nil)
    }

    @Test("OpenDocument styles in a long chain and with equal names stay cheap")
    func manyTextStyles() throws {
        let urn = "urn:oasis:names:tc:opendocument:xmlns"
        let styles = (0 ..< 10_000).map {
            "<style:style style:name=\"s\($0)\" style:display-name=\"Same\" style:family=\"paragraph\""
                + " style:parent-style-name=\"s\($0 + 1)\"/>"
        }.joined()
        let part = "<office:document-styles xmlns:office=\"\(urn):office:1.0\" xmlns:style=\"\(urn):style:1.0\"><office:styles>\(styles)"
            + "</office:styles></office:document-styles>"
        let text = (0 ..< 2_000).map { "<text:p text:style-name=\"s\($0)\">x</text:p>" }.joined()
        let data = try openDocument("text", text, pictures: ["styles.xml": Data(part.utf8)])
        let saved = try OfficeDocument(data: data).convertData(to: "docx")
        let result = try OPCPackage(data: saved).xmlPart("/word/styles.xml")
        let names = try #require(result).root.children(localName: "style").compactMap {
            $0.firstChild(localName: "name")?.attribute(localName: "val")
        }
        #expect(names.contains("Same") && names.contains("Same (ODF)") && names.contains("Same (ODF 2)"))
        #expect(Set(names).count == names.count)
    }

    @Test("Default styles of columns apply to the right columns")
    func columnDefaultStyles() throws {
        let columns = "<table:table-column/><table:table-column table:number-columns-repeated=\"2\" table:default-cell-style-name=\"b\"/>"
        let cells = (1 ... 4).map { "<table:table-cell><text:p>c\($0)</text:p></table:table-cell>" }.joined()
        let urn = "urn:oasis:names:tc:opendocument:xmlns"
        let style = "<style:style xmlns:style=\"\(urn):style:1.0\" style:name=\"b\" style:family=\"table-cell\">"
            + "<style:text-properties xmlns:fo=\"\(urn):xsl-fo-compatible:1.0\" fo:font-weight=\"bold\"/></style:style>"
        let data = try openDocument(
            "spreadsheet", "<table:table table:name=\"A\">\(columns)<table:table-row>\(cells)</table:table-row></table:table>"
        )
        var archive = try ZIPArchive(data: data)
        let content = String(decoding: try archive.entries[1].decodedData(), as: UTF8.self)
        archive.entries[1] = ZIPEntry(path: "content.xml", data: Data(content.replacingOccurrences(
            of: "<office:body>", with: "<office:automatic-styles>\(style)</office:automatic-styles><office:body>"
        ).utf8))
        guard case .spreadsheet(let book) = try OfficeDocument(data: archive.serialize()) else {
            Issue.record("expected a workbook")
            return
        }
        #expect((1 ... 4).map { book.sheets[0][1, $0]?.style.isBold } == [false, true, true, false])
    }
}
