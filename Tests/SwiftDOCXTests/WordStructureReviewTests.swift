import Foundation
import Testing
@testable import SwiftDOCX

/// Edits next to markup that the model does not show: authors, comment ranges, field ends, bookmark ends.
extension WordStructurePreservationTests {
    private static func ids(_ name: String, in elements: [SwiftOfficeCore.XMLElement]) -> [String] {
        elements.flatMap { element in
            (element.localName == name ? [element.attribute(localName: "id") ?? ""] : []) + ids(name, in: element.elementChildren)
        }
    }

    /// Every run as text and comment IDs.
    private static func runs(_ document: WordDocument) -> [String] {
        document.paragraphs.flatMap(\.content).compactMap { inline in
            if case .text(let run) = inline { "\(run.text)\(run.commentIDs)" } else { nil }
        }
    }

    // MARK: - Runs that only differ in what the model does not show

    @Test("Removing one of two runs that look alike removes that one", arguments: [0, 1])
    func removingOneOfTwinRuns(index: Int) throws {
        let change = "<w:rPrChange w:id=\"1\" w:author=\"Ann\"><w:rPr/></w:rPrChange>"
        var document = try Self.open("""
        <w:p><w:r><w:rPr><w:b/>\(change)</w:rPr><w:t>Twin</w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>Twin</w:t></w:r></w:p>
        """)
        try Self.edit(&document.sections[0].blocks, at: 0) { paragraph in
            #expect(paragraph.content.count == 2)
            paragraph.content.remove(at: index)
        }
        let saved = try Self.body(document)
        #expect(saved.map(\.textContent) == ["Twin"])
        #expect(Self.names(saved).contains("rPrChange") == (index == 1))
    }

    @Test func removingOneOfTwinControlsKeepsTheOther() throws {
        func control(_ lock: String) -> String {
            "<w:sdt><w:sdtPr><w:tag w:val=\"t\"/>\(lock)</w:sdtPr><w:sdtContent>\(Self.text("Twin"))</w:sdtContent></w:sdt>"
        }
        var document = try Self.open("<w:p>\(control("<w:lock w:val=\"sdtLocked\"/>"))\(control(""))</w:p>")
        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content.removeFirst() }
        let saved = try Self.body(document)
        #expect(saved.map(\.textContent) == ["Twin"] && !Self.names(saved).contains("lock"))
    }

    // MARK: - People

    @Test func peopleGoWhenAnEditRemovesTheLastTrackedChange() throws {
        let revision = "<w:p><w:ins w:id=\"1\" w:author=\"Ann\">\(Self.text("x"))</w:ins></w:p><w:p>\(Self.text("y"))</w:p>"
        let part = Self.commentParts[4]
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(revision)))
        package.setBinaryPart("/word/people.xml", contentType: "application/xml", data: Data(part.xml.utf8))
        package.addRelationship(from: Self.main, type: part.type, target: "people.xml")
        var document = try WordDocument(data: package.serialize())
        try Self.replace("y", with: "z", in: &document.sections[0].blocks, at: 1)
        #expect(try OPCPackage(data: document.data()).hasPart("/word/people.xml"))

        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content = [.text(WordRun("x"))] }
        #expect(try !OPCPackage(data: document.data()).hasPart("/word/people.xml"))
    }

    // MARK: - Text next to the ends of fields

    private static let twoParagraphContents = """
    <w:p>\(fieldStart("TOC \\o"))\(text("One"))</w:p><w:p>\(text("Two"))\(fieldChar("end"))\(text("REST"))</w:p>
    """

    @Test func textAppendedToATableOfContentsFollowsItsEnd() throws {
        var document = try Self.open(Self.twoParagraphContents)
        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content.append(.text(WordRun("ADDED"))) }
        let saved = try Self.body(document)
        let source = try Self.parse(Self.twoParagraphContents)
        #expect(saved.count == 2 && saved[0] == source[0])
        #expect(saved[1].textContent == "TwoADDEDREST" && Self.fieldTypes([saved[1]]) == ["end"])
        let reopened = try WordDocument(data: document.data())
        #expect(reopened.paragraphs.map(\.plainText) == ["One\nTwo", "ADDEDREST"])
    }

    @Test func textAppendedBehindAnOpenFieldStaysOutsideOfIt() throws {
        var document = try Self.open(Self.spanning)
        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content.append(.text(WordRun("ADDED"))) }
        let reopened = try WordDocument(data: document.data())
        #expect(reopened.paragraphs.map(\.content) == document.paragraphs.map(\.content))
        #expect(try Self.fieldTypes(Self.body(document)) == ["begin", "separate", "end"])
    }

    @Test func textInTheRunThatEndsATableOfContentsIsRead() throws {
        let end = "<w:r><w:rPr><w:b/></w:rPr><w:fldChar w:fldCharType=\"end\"/><w:t>Tail</w:t></w:r>"
        var document = try Self.open("<w:p>\(Self.fieldStart("TOC \\o"))\(Self.text("One"))</w:p><w:p>\(end)</w:p>")
        #expect(document.paragraphs.map(\.plainText) == ["One", "Tail"])
        document.append(.paragraph("Appended"))
        let saved = try Self.body(document)
        #expect(saved.count == 3 && saved[1].textContent == "Tail" && Self.fieldTypes([saved[1]]) == ["end"])
    }

    // MARK: - Comment ranges at the place of an insertion

    private static let commentAhead = """
    <w:p>\(text("One"))<w:commentRangeStart w:id="1"/></w:p>\
    <w:p>\(text("Two"))<w:commentRangeEnd w:id="1"/><w:r><w:commentReference w:id="1"/></w:r></w:p>
    """

    @Test("Inserted runs get the comments the document gives them", arguments: [0, 1], [[], [1]])
    func insertedRunsKeepTheirComments(paragraph: Int, comments: [Int]) throws {
        var document = try Self.open(Self.commentAhead)
        try Self.edit(&document.sections[0].blocks, at: paragraph) {
            let run = WordInline.text(WordRun("Bold", format: WordRunFormat(isBold: true), commentIDs: comments))
            $0.content.insert(run, at: paragraph == 0 ? 1 : 0)
        }
        #expect(try Self.runs(WordDocument(data: document.data())) == Self.runs(document))
        #expect(try Self.ids("commentRangeStart", in: Self.body(document)) == ["1"])
        #expect(try Self.ids("commentRangeEnd", in: Self.body(document)) == ["1"])
    }

    // MARK: - Copied and removed comments

    private static func paragraphIDs(_ package: OPCPackage) throws -> [String?] {
        try #require(try package.xmlPart("/word/comments.xml")?.root).elementChildren
            .flatMap(\.elementChildren).map { $0.attribute(localName: "paraId") }
    }

    @Test func aCopyOfACommentDoesNotTakeItsIdentity() throws {
        var document = try Self.commented()
        document.comments.insert(WordComment(id: 9, author: "Bob", blocks: document.comments[0].blocks), at: 0)
        let package = try OPCPackage(data: document.data())
        #expect(try Self.paragraphIDs(package) == [nil, "0A000001", "0A000002", "0A000003"])
        #expect(try Self.entries(package, "commentsExtended").count == 3)
    }

    @Test func removingEveryCommentRemovesItsMarksFromTheText() throws {
        var document = try Self.commented()
        document.comments = []
        let saved = try Self.body(document)
        #expect(Self.names(saved).filter { $0.hasPrefix("comment") }.isEmpty)
        #expect(saved.map(\.textContent) == ["Text 1", "Text 2", "Text 3"])

        document = try Self.commented()
        document.comments.removeFirst()
        #expect(try Self.ids("commentReference", in: Self.body(document)) == ["2", "3"])
    }

    @Test("A copied table, row or cell gets identifiers of its own", arguments: ["table", "row", "cell"])
    func copiesInsideTablesDoNotRepeatIdentifiers(level: String) throws {
        let bookmark = ("<w:bookmarkStart w:id=\"4\" w:name=\"B\"/>", "<w:bookmarkEnd w:id=\"4\"/>")
        let cell = "<w:tc><w:p w14:paraId=\"0B000001\">\(bookmark.0)\(Self.text("c"))\(bookmark.1)</w:p></w:tc>"
        var document = try Self.open(
            "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"900\"/></w:tblGrid><w:tr w14:paraId=\"0B000002\">\(cell)</w:tr></w:tbl><w:p/>"
        )
        var table = try #require(document.tables.first)
        switch level {
        case "table": document.append(.table(table))
        case "row": table.rows.append(table.rows[0])
        default: table.rows[0].cells.append(table.rows[0].cells[0])
        }
        document.sections[0].blocks[0] = .table(table)
        let saved = try Self.body(document)
        func values(_ name: String, in elements: [SwiftOfficeCore.XMLElement]) -> [String] {
            elements.flatMap { [$0.attribute(localName: name)].compactMap { $0 } + values(name, in: $0.elementChildren) }
        }
        #expect(Self.ids("bookmarkStart", in: saved).count == 2 && Set(Self.ids("bookmarkStart", in: saved)).count == 2)
        #expect(Set(values("paraId", in: saved)).count == values("paraId", in: saved).count)
        #expect(saved.map(\.textContent).joined() == "cc")
    }

    // MARK: - Rejecting after an edit

    @Test func rejectingRestoresEveryPropertyTheCallerLeftAlone() throws {
        let old = "<w:pPrChange w:id=\"1\" w:author=\"A\"><w:pPr><w:spacing w:before=\"400\"/></w:pPr></w:pPrChange>"
        let oldRun = "<w:rPrChange w:id=\"2\" w:author=\"A\"><w:rPr><w:i/><w:sz w:val=\"40\"/></w:rPr></w:rPrChange>"
        var document = try Self.open("""
        <w:p><w:pPr><w:spacing w:before="200"/>\(old)</w:pPr><w:r><w:rPr><w:b/><w:sz w:val="20"/>\(oldRun)</w:rPr><w:t>x</w:t></w:r></w:p>
        """)
        try Self.edit(&document.sections[0].blocks, at: 0) { paragraph in
            paragraph.alignment = .right
            guard case .text(var run) = paragraph.content[0] else { return }
            run.format.color = "FF0000"
            paragraph.content[0] = .text(run)
        }
        document.rejectAllRevisions()
        for current in [document, try WordDocument(data: document.data())] {
            let paragraph = try #require(current.paragraphs.first)
            guard case .text(let run) = try #require(paragraph.content.first) else {
                Issue.record("Expected a text run")
                return
            }
            #expect(paragraph.spacingBefore == 20 && paragraph.alignment == .right)
            #expect(run.format.fontSize == 20 && run.format.isItalic == true && run.format.isBold != true && run.format.color == "FF0000")
        }
        #expect(try !Self.names(Self.body(document)).contains { $0.hasSuffix("Change") })
    }

    @Test func rejectingKeepsWhatTheCallerChangedInATable() throws {
        var document = try Self.open(Self.reformatted)
        guard case .table(var table) = document.blocks[1] else {
            Issue.record("Expected a table")
            return
        }
        table.isRightToLeft = true
        table.rows[0].isHeader = false
        table.rows[0].cells[0].backgroundColor = "FFFF00"
        document.sections[0].blocks[1] = .table(table)
        document.sections[0].pageSetup.margins.left = 10
        document.rejectAllRevisions()
        let resolved = try #require(document.tables.first)
        #expect(resolved.isRightToLeft && resolved.alignment == .right)
        #expect(!resolved.rows[0].isHeader && resolved.rows[0].keepsTogether)
        #expect(resolved.rows[0].cells[0].backgroundColor == "FFFF00")
        #expect(resolved.rows[0].cells[0].verticalAlignment == .bottom)
        #expect(document.sections[0].pageSetup.margins.left == 10 && document.sections[0].pageSetup.width == 500)
    }

    // MARK: - Pairs an edit breaks, and pairs that were broken before

    @Test func aFieldThatWasNeverClosedStaysAsItWas() throws {
        let source = """
        <w:p>\(Self.fieldStart("REF x"))\(Self.text("Open"))</w:p><w:p>\(Self.text("Next"))</w:p><w:p>\(Self.text("z"))</w:p>
        """
        var document = try Self.open(source)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).dropLast() == Self.parse(source)[...])

        let stray = "<w:p>\(Self.text("a"))\(Self.fieldChar("end"))</w:p>"
        document = try Self.open(stray)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).dropLast() == Self.parse(stray)[...])
    }

    @Test func deletingWhatSeparatesTwoFieldsDoesNotJoinThem() throws {
        var document = try Self.open("""
        <w:p>\(Self.fieldStart("INCLUDETEXT a"))\(Self.text("A1"))</w:p>\
        <w:p>\(Self.text("A2"))\(Self.fieldChar("end"))\(Self.fieldStart("INCLUDETEXT b"))\(Self.text("B1"))</w:p>\
        <w:p>\(Self.text("B2"))\(Self.fieldChar("end"))</w:p>
        """)
        document.sections[0].blocks.remove(at: 1)
        let saved = try Self.body(document)
        #expect(saved.map { Self.fieldTypes([$0]) } == [["begin", "separate", "end"], []])
        #expect(saved[1].textContent == "B2")
        #expect(!Self.names(saved).contains("bookmarkEnd"))
        #expect(saved.allSatisfy { $0.elementChildren.allSatisfy { $0.attributes.isEmpty } })
    }

    @Test func swappingParagraphsLeavesNoRangeThatEndsBeforeItStarts() throws {
        var document = try Self.open("""
        <w:p><w:bookmarkStart w:id="3" w:name="Span"/>\(Self.fieldStart("INCLUDETEXT a"))\(Self.text("One"))</w:p>\
        <w:p>\(Self.text("Two"))\(Self.fieldChar("end"))<w:bookmarkEnd w:id="3"/></w:p>
        """)
        document.sections[0].blocks.swapAt(0, 1)
        let saved = try Self.body(document)
        #expect(saved.map(\.textContent) == ["Two", " INCLUDETEXT a One"] || saved.map(\.textContent) == ["Two", "INCLUDETEXT aOne"])
        #expect(!Self.names([saved[0]]).contains("bookmarkEnd") && Self.fieldTypes([saved[0]]).isEmpty)
        #expect(saved[1].elementChildren.map(\.localName).filter { $0.hasPrefix("bookmark") } == ["bookmarkStart", "bookmarkEnd"])
        #expect(Self.fieldTypes([saved[1]]) == ["begin", "separate", "end"])
    }
}
