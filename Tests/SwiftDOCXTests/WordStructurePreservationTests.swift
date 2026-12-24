import Foundation
import Testing
@testable import SwiftDOCX

/// What one structural edit must leave alone in the rest of an imported document, judged by the saved package.
@Suite("DOCX structural edits keep everything else")
struct WordStructurePreservationTests {
    typealias Element = SwiftOfficeCore.XMLElement

    static let main = "/word/document.xml"

    /// `w:sym` names a font and a place in it. The letter was missing in the text and on the pages.
    @Test func lettersOfTheFontSymbolAreText() throws {
        let symbols = ["F073", "006D", "F0B3", "F0F0"].map { "<w:sym w:font=\"Symbol\" w:char=\"\($0)\"/>" }.joined()
        let document = try Self.open("<w:p><w:r><w:t>a</w:t>\(symbols)<w:sym w:font=\"Wingdings\" w:char=\"F0FC\"/></w:r></w:p>")
        #expect(document.plainText() == "aσμ≥✓")
        #expect(try document.export(.svg).contains(Data("σ".utf8)))
    }

    static func open(_ body: String) throws -> WordDocument {
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(body)))
        // Word refuses a reference to a comment that the file does not have.
        let ids = Set(body.matches(of: /<w:commentReference w:id="(\d+)"/).map { String($0.1) }).sorted()
        if !ids.isEmpty {
            let comments = ids.map { "<w:comment w:id=\"\($0)\" w:author=\"A\"><w:p>\(text("Comment"))</w:p></w:comment>" }
            let xml = "<w:comments xmlns:w=\"\(WordFixtures.w)\">\(comments.joined())</w:comments>"
            package.setBinaryPart("/word/comments.xml", contentType: WordContentTypes.comments, data: Data(xml.utf8))
            package.addRelationship(from: main, type: WordRelationshipTypes.comments, target: "comments.xml")
        }
        return try WordDocument(data: package.serialize())
    }

    static func body(_ document: WordDocument) throws -> [Element] {
        let root = try #require(try OPCPackage(data: document.data()).xmlPart(main)?.root)
        return try #require(root.firstChild(localName: "body")).elementChildren.filter { $0.localName != "sectPr" }
    }

    static func parse(_ xml: String) throws -> [Element] {
        let root = try XMLTreeParser.parse(Data(WordFixtures.wrap(xml).utf8), partName: "source").root
        return try #require(root.firstChild(localName: "body")).elementChildren
    }

    static func edit(_ blocks: inout [WordBlock], at index: Int, _ change: (inout WordParagraph) -> Void) throws {
        guard case .paragraph(var paragraph) = blocks[index] else {
            Issue.record("Expected a paragraph")
            return
        }
        change(&paragraph)
        blocks[index] = .paragraph(paragraph)
    }

    /// Replaces `old` in the text runs of the paragraph at `index`.
    static func replace(_ old: String, with new: String, in blocks: inout [WordBlock], at index: Int = 0) throws {
        try edit(&blocks, at: index) { paragraph in
            for position in paragraph.content.indices {
                guard case .text(var run) = paragraph.content[position] else { continue }
                run.text = run.text.replacingOccurrences(of: old, with: new)
                paragraph.content[position] = .text(run)
            }
        }
    }

    static func fieldTypes(_ elements: [Element]) -> [String] {
        elements.flatMap { element in
            (element.localName == "fldChar" ? [element.attribute(localName: "fldCharType") ?? ""] : [])
                + fieldTypes(element.elementChildren)
        }
    }

    static func names(_ elements: [Element]) -> Set<String> {
        elements.reduce(into: []) { $0.formUnion(names($1.elementChildren).union([$1.localName])) }
    }

    static func text(_ value: String) -> String { "<w:r><w:t>\(value)</w:t></w:r>" }

    // MARK: - Comments

    static let commentParts: [(name: String, type: String, xml: String)] = {
        let w14 = "xmlns:w14=\"http://schemas.microsoft.com/office/word/2010/wordml\""
        let mc = "xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\""
        let w15 = "xmlns:w15=\"http://schemas.microsoft.com/office/word/2012/wordml\""
        let cid = "xmlns:w16cid=\"http://schemas.microsoft.com/office/word/2016/wordml/cid\""
        let cex = "xmlns:w16cex=\"http://schemas.microsoft.com/office/word/2018/wordml/cex\""
        func comment(_ id: Int, _ paragraph: String, _ text: String) -> String {
            """
            <w:comment w:id="\(id)" w:author="Ann" w:date="2026-01-0\(id)T00:00:00Z" w:initials="A"><w:p w14:paraId="\(paragraph)" \
            w14:textId="77777777"><w:r><w:rPr><w:noProof/></w:rPr><w:annotationRef/></w:r><w:r><w:t>\(text)</w:t></w:r></w:p></w:comment>
            """
        }
        return [
            ("comments", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments", """
            <w:comments xmlns:w="\(WordFixtures.w)" \(w14) \(mc) mc:Ignorable="w14">\(comment(1, "0A000001", "Parent"))\
            \(comment(2, "0A000002", "Reply"))\(comment(3, "0A000003", "Done"))</w:comments>
            """),
            ("commentsExtended", "http://schemas.microsoft.com/office/2011/relationships/commentsExtended", """
            <w15:commentsEx \(w15)><w15:commentEx w15:paraId="0A000001" w15:done="0"/><w15:commentEx w15:paraId="0A000002" \
            w15:paraIdParent="0A000001" w15:done="0"/><w15:commentEx w15:paraId="0A000003" w15:done="1"/></w15:commentsEx>
            """),
            ("commentsIds", "http://schemas.microsoft.com/office/2016/09/relationships/commentsIds", """
            <w16cid:commentsIds \(cid)><w16cid:commentId w16cid:paraId="0A000001" w16cid:durableId="11"/>\
            <w16cid:commentId w16cid:paraId="0A000002" w16cid:durableId="22"/>\
            <w16cid:commentId w16cid:paraId="0A000003" w16cid:durableId="33"/></w16cid:commentsIds>
            """),
            ("commentsExtensible", "http://schemas.microsoft.com/office/2018/08/relationships/commentsExtensible", """
            <w16cex:commentsExtensible \(cex)><w16cex:commentExtensible w16cex:durableId="11"/>\
            <w16cex:commentExtensible w16cex:durableId="22"/><w16cex:commentExtensible w16cex:durableId="33"/></w16cex:commentsExtensible>
            """),
            ("people", "http://schemas.microsoft.com/office/2011/relationships/people", """
            <w15:people \(w15)><w15:person w15:author="Ann"/></w15:people>
            """)
        ]
    }()

    static func commented() throws -> WordDocument {
        let anchors = (1...3).map { id in
            """
            <w:p><w:commentRangeStart w:id="\(id)"/><w:r><w:t>Text \(id)</w:t></w:r><w:commentRangeEnd w:id="\(id)"/>\
            <w:r><w:commentReference w:id="\(id)"/></w:r></w:p>
            """
        }
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(anchors.joined())))
        for part in commentParts {
            let content = "application/vnd.openxmlformats-officedocument.wordprocessingml.\(part.name)+xml"
            package.setBinaryPart("/word/\(part.name).xml", contentType: content, data: Data(part.xml.utf8))
            package.addRelationship(from: main, type: part.type, target: "\(part.name).xml")
        }
        return try WordDocument(data: package.serialize())
    }

    /// `(paraId or durableId, parent)` of every entry of a comment extension part.
    static func entries(_ package: OPCPackage, _ part: String) throws -> [[String?]] {
        try #require(try package.xmlPart("/word/\(part).xml")?.root).elementChildren.map {
            [$0.attribute(localName: "paraId") ?? $0.attribute(localName: "durableId"), $0.attribute(localName: "paraIdParent")]
        }
    }

    @Test func uneditedCommentPartsAreWrittenBackAsRead() throws {
        var document = try Self.commented()
        document.append(.paragraph("Appended"))
        let package = try OPCPackage(data: document.data())
        for part in Self.commentParts {
            #expect(package.partData("/word/\(part.name).xml") == Data(part.xml.utf8), "\(part.name)")
            #expect(package.relationships(for: Self.main).filter { $0.type == part.type }.count == 1, "\(part.name)")
        }
    }

    @Test func addingACommentKeepsRepliesAndResolvedState() throws {
        var document = try Self.commented()
        document.comments.append(WordComment(id: 9, author: "Bob", text: "New"))
        let package = try OPCPackage(data: document.data())
        let comments = try #require(try package.xmlPart("/word/comments.xml")?.root).elementChildren
        let source = try XMLTreeParser.parse(Data(Self.commentParts[0].xml.utf8), partName: "source").root.elementChildren
        #expect(comments.map(\.textContent) == ["Parent", "Reply", "Done", "New"])
        #expect(comments.prefix(3).map(\.elementChildren) == source.map(\.elementChildren))
        #expect(try Self.entries(package, "commentsExtended").count == 3)
        #expect(package.relationships(for: Self.main).filter { $0.type.contains("/comments") }.count == 4)
    }

    @Test func removingACommentRemovesItsEntriesAndDetachesReplies() throws {
        var document = try Self.commented()
        document.comments.removeAll { $0.id == 1 }
        let package = try OPCPackage(data: document.data())
        #expect(try Self.entries(package, "commentsExtended") == [["0A000002", nil], ["0A000003", nil]])
        #expect(try Self.entries(package, "commentsIds").map(\.first) == ["0A000002", "0A000003"])
        #expect(try Self.entries(package, "commentsExtensible").map(\.first) == ["22", "33"])
    }

    @Test func rewritingACommentKeepsItsThread() throws {
        var document = try Self.commented()
        document.comments[1].blocks = [.paragraph("First"), .paragraph("Second")]
        try Self.replace("Done", with: "Finished", in: &document.comments[2].blocks)
        let comments = try #require(try OPCPackage(data: document.data()).xmlPart("/word/comments.xml")?.root).elementChildren
        let last = comments.map { $0.elementChildren.last }
        #expect(last.map { $0?.attribute(localName: "paraId") } == ["0A000001", "0A000002", "0A000003"])
        #expect(comments[2].textContent == "Finished" && comments[2].firstDescendant(localName: "annotationRef") != nil)
    }

    @Test func removingAllCommentsRemovesTheirMarkers() throws {
        var document = try Self.commented()
        document.comments = []
        for index in document.blocks.indices {
            try Self.edit(&document.sections[0].blocks, at: index) { paragraph in
                paragraph.content = paragraph.content.compactMap { inline in
                    guard case .text(var run) = inline else { return nil }
                    run.commentIDs = []
                    return .text(run)
                }
            }
        }
        #expect(try Self.names(Self.body(document)).filter { $0.hasPrefix("comment") }.isEmpty)
        #expect(try Self.body(document).map(\.textContent) == ["Text 1", "Text 2", "Text 3"])
    }

    @Test func removingTheReferenceOfACommentWithoutARangeRemovesItsMarkers() throws {
        var document = try Self.open("""
        <w:p>\(Self.text("Kept"))<w:commentRangeStart w:id="1"/><w:commentRangeEnd w:id="1"/>\
        <w:r><w:commentReference w:id="1"/></w:r></w:p>
        """)
        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content.removeLast() }
        let saved = try Self.body(document)
        #expect(saved.map(\.textContent) == ["Kept"] && Self.names(saved) == ["p", "r", "t"])
    }

    /// Sanitizing relies on a save that sheds the names of people nothing in the document mentions.
    @Test func peopleStayOnlyWhileAChangeOrCommentNamesThem() throws {
        let part = Self.commentParts[4]
        let revision = "<w:p><w:ins w:id=\"1\" w:author=\"Ann\">\(Self.text("x"))</w:ins></w:p>"
        let mark = "<w:p><w:pPr><w:rPr><w:ins w:id=\"1\" w:author=\"Ann\"/></w:rPr></w:pPr></w:p>"
        for (body, isKept) in [(revision, true), (mark, true), ("<w:p/>", false)] {
            var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(body)))
            package.setBinaryPart("/word/people.xml", contentType: "application/xml", data: Data(part.xml.utf8))
            package.addRelationship(from: Self.main, type: part.type, target: "people.xml")
            var document = try WordDocument(data: package.serialize())
            document.properties.title = "Changed"
            #expect(try OPCPackage(data: document.data()).hasPart("/word/people.xml") == isKept)
            document.rejectAllRevisions()
            #expect(try !OPCPackage(data: document.data()).hasPart("/word/people.xml"))
        }
    }

    // MARK: - Root markup and notes

    @Test func anUnusualExtensionNamespaceDoesNotRewriteTheDocument() throws {
        let paragraph = """
        <w:p w:rsidR="00A1"><w:r><w:t>Body</w:t></w:r><w:r><mc:AlternateContent><mc:Choice Requires="x"/>\
        <mc:Fallback><w:t>Frame</w:t></mc:Fallback></mc:AlternateContent></w:r></w:p>
        """
        let xml = WordFixtures.wrap(paragraph).replacingOccurrences(
            of: "mc:Ignorable=\"w14\"",
            with: "xmlns:w15=\"http://schemas.microsoft.com/office/word/2010/11/wordml\" mc:Ignorable=\"w14 w15\""
        )
        var document = try WordDocument(data: WordFixtures.package(document: xml))
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).first == Self.parse(paragraph).first)
    }

    @Test func declaredShapePrefixesDoNotBecomeIgnorable() throws {
        let shape = """
        <w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing><wps:wsp/></w:drawing></mc:Choice>\
        </mc:AlternateContent></w:r></w:p>
        """
        let xml = WordFixtures.wrap(shape).replacingOccurrences(
            of: "mc:Ignorable=\"w14\"",
            with: "xmlns:wps=\"http://schemas.microsoft.com/office/word/2010/wordprocessingShape\" mc:Ignorable=\"w14\""
        )
        var document = try WordDocument(data: WordFixtures.package(document: xml))
        document.append(.paragraph("Appended"))
        let root = try #require(try OPCPackage(data: document.data()).xmlPart(Self.main)?.root)
        #expect(root.attribute(localName: "Ignorable") == "w14")
    }

    @Test func pageBackgroundPicturesKeepTheirRelationship() throws {
        let xml = WordFixtures.wrap("<w:p/>").replacingOccurrences(of: "<w:body>", with: """
        <w:background w:color="FFFFFF"><v:background xmlns:v="urn:schemas-microsoft-com:vml"><v:fill r:id="rIdImg" type="frame"/>\
        </v:background></w:background><w:body>
        """)
        var document = try WordDocument(data: WordFixtures.package(document: xml))
        document.append(.paragraph("Appended"))
        let saved = try OPCPackage(data: document.data())
        let fill = try #require(try saved.xmlPart(Self.main)?.root.firstDescendant(localName: "fill"))
        let id = fill.attribute(localName: "id")
        #expect(saved.relationships(for: Self.main).contains { $0.id == id && $0.target.hasSuffix("image1.png") })
    }

    @Test(arguments: ["unedited", "without notes", "edited"]) func noteSeparatorsSurvive(state: String) throws {
        let separator = """
        <w:footnote w:type="separator" w:id="-1"><w:p><w:pPr><w:jc w:val="right"/></w:pPr><w:r><w:t>***</w:t></w:r></w:p></w:footnote>
        """
        let note = "<w:footnote w:id=\"1\"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t>Note</w:t></w:r></w:p></w:footnote>"
        let hasNote = state != "without notes"
        let notes = "<w:footnotes xmlns:w=\"\(WordFixtures.w)\">\(separator)\(hasNote ? note : "")</w:footnotes>"
        let settings = """
        <w:settings xmlns:w="\(WordFixtures.w)"><w:footnotePr><w:footnote w:id="-1"/></w:footnotePr></w:settings>
        """
        let reference = hasNote ? "<w:p><w:r><w:footnoteReference w:id=\"1\"/></w:r></w:p>" : "<w:p/>"
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(reference), settings: settings))
        package.setBinaryPart("/word/footnotes.xml", contentType: WordContentTypes.footnotes, data: Data(notes.utf8))
        package.addRelationship(from: Self.main, type: WordRelationshipTypes.footnotes, target: "footnotes.xml")
        var document = try WordDocument(data: package.serialize())
        document.append(.paragraph("Appended"))
        if state == "edited" { document.footnotes[0].blocks.append(.paragraph("More")) }
        let saved = try OPCPackage(data: document.data())
        let root = try #require(try saved.xmlPart("/word/footnotes.xml")?.root)
        #expect(root.elementChildren.map(\.textContent) == ["***"] + (hasNote ? [state == "edited" ? "NoteMore" : "Note"] : []))
        if state != "edited" { #expect(saved.partData("/word/footnotes.xml") == Data(notes.utf8)) }
        #expect(root.elementChildren.first?.firstDescendant(localName: "jc") != nil)
        let reopened = try #require(try saved.xmlPart("/word/settings.xml")?.root.firstChild(localName: "footnotePr"))
        #expect(reopened.elementChildren.map { $0.attribute(localName: "id") } == ["-1"])
        #expect(saved.relationships(for: Self.main).contains { $0.type == WordRelationshipTypes.footnotes })
    }

    @Test func firstSectionKeepsItsBreakTypeAndRevisionIDs() throws {
        var document = try Self.open("<w:p/><w:sectPr w:rsidR=\"00AA\"><w:type w:val=\"continuous\"/></w:sectPr>")
        document.append(.paragraph("Appended"))
        let root = try #require(try OPCPackage(data: document.data()).xmlPart(Self.main)?.root)
        let section = try #require(root.firstDescendant(localName: "sectPr"))
        #expect(section.attribute(localName: "rsidR") == "00AA")
        #expect(section.firstChild(localName: "type")?.attribute(localName: "val") == "continuous")
    }

    // MARK: - Fields

    static func fieldChar(_ type: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(type)\"/></w:r>" }

    static func fieldStart(_ instruction: String) -> String {
        "\(fieldChar("begin"))<w:r><w:instrText>\(instruction)</w:instrText></w:r>\(fieldChar("separate"))"
    }

    private static let contents = """
    <w:p>\(fieldStart("TOC \\o")) \(text("One"))\(fieldStart("PAGEREF _Toc1 \\h"))\(text("7"))\(fieldChar("end"))</w:p>\
    <w:bookmarkStart w:id="8" w:name="Between"/><w:p>\(text("Two"))</w:p><w:bookmarkEnd w:id="8"/>\
    <w:p w:rsidR="00B1"><w:pPr><w:jc w:val="right"/></w:pPr>\(fieldChar("end"))<w:bookmarkStart w:id="9" w:name="After"/>\
    \(text("Rest"))<w:bookmarkEnd w:id="9"/></w:p>
    """

    static let spanning = """
    <w:p>\(text("Before "))\(fieldStart("INCLUDETEXT x"))\(text("Alpha"))</w:p>\
    <w:p><w:pPr><w:jc w:val="center"/></w:pPr>\(text("Beta"))</w:p><w:p>\(text("Gamma"))\(fieldChar("end"))\(text(" after"))</w:p>
    """

    @Test("Fields over several paragraphs are written back as read", arguments: [contents, spanning])
    func multiParagraphFieldsAreVerbatim(source: String) throws {
        var document = try Self.open(source)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).dropLast() == Self.parse(source)[...])
    }

    @Test func anUneditedEmptyTableOfContentsAddsNoBookmarks() throws {
        let source = """
        <w:p>\(Self.fieldStart("TOC \\o"))\(Self.fieldChar("end"))</w:p>\
        <w:p><w:pPr><w:pStyle w:val="berschrift1"/></w:pPr>\(Self.text("Heading"))</w:p>
        """
        var document = try Self.open(source)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).dropLast() == Self.parse(source)[...])
    }

    @Test func contentsReadWithTheirFirstPageNumberAndTheTextBehindThem() throws {
        let paragraphs = WordFixtures.paragraphs(try Self.open(Self.contents).blocks)
        #expect(paragraphs.map(\.plainText) == ["One7\nTwo", "Rest"])
        #expect(paragraphs[1].alignment == .right && paragraphs[1].bookmarks == ["After"])
    }

    @Test func editingTextBehindTheContentsStaysInThatParagraph() throws {
        var document = try Self.open(Self.contents)
        try Self.replace("Rest", with: "Remainder", in: &document.sections[0].blocks, at: 1)
        let saved = try Self.body(document)
        let source = try Self.parse(Self.contents)
        #expect(saved.dropLast() == source.dropLast())
        #expect(saved.last?.textContent == "Remainder" && saved.last?.attribute(localName: "rsidR") == "00B1")
    }

    @Test("Editing around a spanning field keeps the field", arguments: [("Before", 0), ("Beta", 1), ("Gamma", 2)])
    func editsInsideASpanningField(word: String, paragraph: Int) throws {
        var document = try Self.open(Self.spanning)
        try Self.replace(word, with: "Changed", in: &document.sections[0].blocks, at: paragraph)
        let saved = try Self.body(document)
        let source = try Self.parse(Self.spanning)
        #expect(Self.fieldTypes(saved) == ["begin", "separate", "end"])
        #expect(Self.fieldTypes([saved[2]]) == ["end"])
        #expect(saved.map(\.textContent) == source.map { $0.textContent.replacingOccurrences(of: word, with: "Changed") })
    }

    @Test func rewritingTheLastParagraphOfASpanningFieldKeepsItsEnd() throws {
        var document = try Self.open(Self.spanning)
        try Self.edit(&document.sections[0].blocks, at: 2) { $0.content = [.text(WordRun("New"))] }
        let saved = try Self.body(document)
        #expect(Self.fieldTypes([saved[0]]) == ["begin", "separate"] && Self.fieldTypes([saved[2]]) == ["end"])
        #expect(saved[2].textContent == "New")
    }

    @Test("Deleting one end of a spanning field leaves no half field", arguments: [0, 2])
    func deletingOneEndOfASpanningField(index: Int) throws {
        var document = try Self.open(Self.spanning)
        document.sections[0].blocks.remove(at: index)
        let saved = try Self.body(document)
        #expect(Self.fieldTypes(saved) == (index == 0 ? [] : ["begin", "separate", "end"]))
        #expect(saved.count == 2 && saved[index == 0 ? 0 : 1].textContent == "Beta")
    }

    // MARK: - Edited paragraphs

    private static let rich = """
    <w:p w:rsidR="00C1"><w:r><w:t xml:space="preserve">See </w:t></w:r><w:bookmarkStart w:id="4" w:name="_Ref1"/>\
    <w:r w:rsidR="00C2"><w:lastRenderedPageBreak/><w:t>Figure 3</w:t></w:r><w:bookmarkEnd w:id="4"/>\
    <w:permStart w:id="6" w:edGrp="everyone"/><w:r><w:t xml:space="preserve"> for </w:t></w:r><w:permEnd w:id="6"/>\
    <w:hyperlink w:anchor="x" w:tooltip="Tip"><w:r><w:t>more</w:t></w:r></w:hyperlink>\
    <w:fldSimple w:instr=" SEQ F "><w:r><w:t>9</w:t></w:r></w:fldSimple><w:r><w:t>tail</w:t></w:r></w:p>
    """

    @Test("An edit rewrites only the run it touches", arguments: [
        ("See ", "Look at ", 1), ("Figure 3", "Figure 34", 3), (" for ", " about ", 6), ("tail", "end", 10), ("3", "", 3),
        ("more", "less", 8)
    ])
    func editingOneRunKeepsItsSiblings(old: String, new: String, child: Int) throws {
        var document = try Self.open(Self.rich)
        try Self.replace(old, with: new, in: &document.sections[0].blocks)
        let saved = try #require(try Self.body(document).first)
        var expected = try #require(try Self.parse(Self.rich).first)
        #expect(saved.attributes == expected.attributes)
        #expect(saved.textContent == expected.textContent.replacingOccurrences(of: old, with: new))
        var children = saved.elementChildren
        #expect(children.count == expected.elementChildren.count)
        guard children.count == expected.elementChildren.count else { return }
        let slot = expected.elementChildren.firstIndex { $0.textContent.contains(old) } ?? child
        #expect(children[slot].name == expected.elementChildren[slot].name)
        if old == "more" { #expect(children[slot].attributes == expected.elementChildren[slot].attributes) }
        children[slot] = expected.elementChildren[slot]
        expected.children = expected.elementChildren.map { .element($0) }
        #expect(children == expected.elementChildren)
    }

    @Test func editingPropertiesOrBookmarksKeepsPartialBookmarks() throws {
        var document = try Self.open(Self.rich)
        try Self.edit(&document.sections[0].blocks, at: 0) { paragraph in
            paragraph.alignment = .center
            paragraph.bookmarks = ["Renamed"]
        }
        let saved = try #require(try Self.body(document).first).elementChildren
        let source = try #require(try Self.parse(Self.rich).first).elementChildren
        #expect(saved.first?.localName == "pPr" && saved.count == source.count + 1)
        #expect(saved[2].attribute(localName: "name") == "Renamed")
        #expect(Array(saved[3...]) == Array(source[2...]))

        try Self.edit(&document.sections[0].blocks, at: 0) { $0.bookmarks = [] }
        #expect(try Self.names(Self.body(document)).isDisjoint(with: ["bookmarkStart", "bookmarkEnd"]))
    }

    @Test func replacingAllTextKeepsBookmarksAroundIt() throws {
        var document = try Self.open(Self.rich)
        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content = [.text(WordRun("New"))] }
        let saved = try #require(try Self.body(document).first)
        #expect(saved.textContent == "New")
        #expect(saved.children(localName: "bookmarkStart").count == 1 && saved.children(localName: "bookmarkEnd").count == 1)
    }

    @Test func commentRangesFollowAnEditOfTheirText() throws {
        var document = try Self.commented()
        try Self.replace("Text 2", with: "Changed", in: &document.sections[0].blocks, at: 1)
        try Self.edit(&document.sections[0].blocks, at: 0) { $0.content.insert(.text(WordRun("Uncommented ")), at: 0) }
        let saved = try Self.body(document)
        #expect(saved[1].elementChildren.map(\.localName) == ["commentRangeStart", "r", "commentRangeEnd", "r"])
        let reopened = WordFixtures.paragraphs(try WordDocument(data: document.data()).blocks)
        #expect(reopened.map(\.content) == WordFixtures.paragraphs(document.blocks).map(\.content))
    }

    @Test func aCommentThatBeginsInAnEmptyParagraphIsKept() throws {
        let source = """
        <w:p><w:commentRangeStart w:id="1"/></w:p><w:p>\(Self.text("Body"))</w:p><w:p><w:commentRangeEnd w:id="1"/>\
        <w:r><w:commentReference w:id="1"/></w:r></w:p>
        """
        var document = try Self.open(source)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).dropLast() == Self.parse(source)[...])
    }

    /// Word ends a comment on a whole paragraph at the start of the next one.
    private static let sharedMarkers = """
    <w:p w:rsidR="1"><w:commentRangeStart w:id="1"/>\(text("One"))</w:p>\
    <w:p w:rsidR="2"><w:commentRangeEnd w:id="1"/><w:r><w:rPr><w:noProof/></w:rPr><w:commentReference w:id="1"/></w:r>\
    \(text("Two"))<w:commentRangeStart w:id="2"/></w:p>\
    <w:p w:rsidR="3">\(text("Three"))<w:commentRangeEnd w:id="2"/><w:r><w:commentReference w:id="2"/></w:r></w:p>
    """

    @Test func commentRangesThatEndInTheNextParagraphAreVerbatim() throws {
        var document = try Self.open(Self.sharedMarkers)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).dropLast() == Self.parse(Self.sharedMarkers)[...])
    }

    @Test("Comment ranges stay whole when a paragraph with one of their ends changes", arguments: [
        "delete 0", "delete 1", "delete 2", "bold 0", "bold 1", "bold 2", "insert 1", "insert 2", "table 1"
    ])
    func commentRangesAcrossParagraphs(change: String) throws {
        var document = try Self.open(Self.sharedMarkers)
        let index = try #require(Int(change.suffix(1)))
        switch change.dropLast(2) {
        case "delete": document.sections[0].blocks.remove(at: index)
        case "insert": document.sections[0].blocks.insert(.paragraph("Between"), at: index)
        case "table": document.sections[0].blocks[index] = .table(WordTable([["Cell"]]))
        default:
            try Self.edit(&document.sections[0].blocks, at: index) { paragraph in
                paragraph.content = paragraph.content.compactMap { inline in
                    guard case .text(var run) = inline else { return nil } // Also drops the reference.
                    run.format.isBold = true
                    return .text(run)
                }
            }
        }
        let saved = try Self.body(document)
        func ids(_ name: String, in elements: [Element]) -> [String] {
            elements.flatMap { element in
                (element.localName == name ? [element.attribute(localName: "id") ?? ""] : []) + ids(name, in: element.elementChildren)
            }
        }
        let expected = change == "delete 0" ? ["2"] : change == "delete 2" ? ["1"] : ["1", "2"]
        #expect(ids("commentRangeStart", in: saved) == expected)
        #expect(ids("commentRangeEnd", in: saved) == expected)
        let runs = { (blocks: [WordBlock]) in
            WordFixtures.paragraphs(blocks).flatMap(\.content).compactMap { inline -> String? in
                if case .text(let run) = inline { "\(run.text)\(run.commentIDs)" } else { nil }
            }
        }
        #expect(try runs(WordDocument(data: document.data()).blocks) == runs(document.blocks))
    }

    @Test func editingMovedTextKeepsTheMove() throws {
        let move = "<w:p><w:moveTo w:id=\"5\" w:author=\"A\" w:date=\"2026-01-01T00:00:00Z\">\(Self.text("Moved"))</w:moveTo></w:p>"
        var document = try Self.open(move)
        try Self.edit(&document.sections[0].blocks, at: 0) { paragraph in
            guard case .revision(var revision) = paragraph.content[0] else { return }
            revision.content = [.text(WordRun("Moved on"))]
            paragraph.content[0] = .revision(revision)
        }
        let saved = try #require(try Self.body(document).first?.elementChildren.first)
        let source = try #require(try Self.parse(move).first?.elementChildren.first)
        #expect(saved.name == source.name && saved.attributes == source.attributes && saved.textContent == "Moved on")
    }

    @Test func editingAParagraphKeepsAStyleTheDocumentDoesNotDefine() throws {
        var document = try Self.open("<w:p><w:pPr><w:pStyle w:val=\"Undefined\"/></w:pPr>\(Self.text("x"))</w:p>")
        try Self.replace("x", with: "y", in: &document.sections[0].blocks)
        let style = try Self.body(document).first?.firstDescendant(localName: "pStyle")
        #expect(style?.attribute(localName: "val") == "Undefined")
    }

    // MARK: - Tables

    @Test func controlsAroundRowsAndCellsSurviveACellEdit() throws {
        func control(_ id: Int, _ content: String) -> String {
            """
            <w:sdt><w:sdtPr><w:tag w:val="c\(id)"/><w:id w:val="\(id)"/><w:lock w:val="sdtLocked"/></w:sdtPr>\
            <w:sdtContent>\(content)</w:sdtContent></w:sdt>
            """
        }
        func cell(_ value: String) -> String {
            "<w:tc><w:tcPr><w:tcW w:w=\"900\" w:type=\"dxa\"/></w:tcPr><w:p>\(Self.text(value))</w:p></w:tc>"
        }
        func table(_ first: String) -> String {
            let inner = control(2, "<w:tr w:rsidR=\"00D1\">\(cell(first))\(control(3, cell("b")))</w:tr>")
            return """
            <w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/></w:tblPr><w:tblGrid><w:gridCol w:w="900"/><w:gridCol w:w="900"/>\
            </w:tblGrid>\(control(1, "\(inner)<w:tr>\(cell("c"))\(cell("d"))</w:tr>"))\
            <w:bookmarkStart w:id="5" w:name="Col" w:colFirst="0" w:colLast="0"/><w:tr>\(cell("e"))\(cell("f"))</w:tr>\
            <w:bookmarkEnd w:id="5"/></w:tbl>
            """
        }
        var document = try Self.open(table("a"))
        var value = try #require(document.tables.first)
        try Self.replace("a", with: "edited", in: &value.rows[0].cells[0].blocks)
        document.sections[0].blocks[0] = .table(value)
        let saved = try #require(try Self.body(document).first)
        let expected = try #require(try Self.parse(table("edited")).first)
        func outline(_ element: Element) -> String {
            let text = element.localName == "t" ? element.textContent : ""
            return element.localName + text + "(" + element.elementChildren.map(outline).joined(separator: ",") + ")"
        }
        #expect(outline(saved) == outline(expected))
        #expect(saved.firstDescendant(localName: "tr")?.attribute(localName: "rsidR") == "00D1")
    }

    @Test func aCellThatEndsWithAContentControlGainsNoParagraph() throws {
        let content = "<w:sdt><w:sdtPr><w:id w:val=\"7\"/></w:sdtPr><w:sdtContent><w:p>\(Self.text("Cell"))</w:p></w:sdtContent></w:sdt>"
        var document = try Self.open(
            "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"900\"/></w:tblGrid><w:tr><w:tc>\(content)</w:tc></w:tr></w:tbl>"
        )
        var table = try #require(document.tables.first)
        try Self.replace("Cell", with: "Edited", in: &table.rows[0].cells[0].blocks)
        document.sections[0].blocks[0] = .table(table)
        let cell = try #require(try Self.body(document).first?.firstDescendant(localName: "tc"))
        #expect(cell.elementChildren.map(\.localName) == ["tcPr", "sdt"] && cell.textContent == "Edited")
    }
}

// MARK: - Tracked changes

extension WordStructurePreservationTests {
    private static func mark(_ name: String, style: String = "") -> String {
        "<w:pPr>\(style)<w:rPr><w:\(name) w:id=\"9\" w:author=\"A\"/></w:rPr></w:pPr>"
    }

    @Test("A resolved paragraph mark joins or keeps the paragraphs", arguments: [
        ("del", true, 1), ("del", false, 2), ("ins", true, 2), ("ins", false, 1), ("moveFrom", true, 1), ("moveTo", false, 1)
    ])
    func resolvingParagraphMarks(name: String, accept: Bool, count: Int) throws {
        let source = """
        <w:p>\(Self.mark(name, style: "<w:jc w:val=\"right\"/>"))\(Self.text("One "))\
        <w:r><w:sym w:font="Wingdings" w:char="F0FE"/></w:r></w:p>\
        <w:p w:rsidR="00E1"><w:pPr><w:jc w:val="center"/></w:pPr>\(Self.text("two"))</w:p><w:p>\(Self.text("three"))</w:p>
        """
        let cell = "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"900\"/></w:tblGrid><w:tr><w:tc>\(source)</w:tc></w:tr></w:tbl><w:p/>"
        for nested in [false, true] {
            var document = try Self.open(nested ? cell : source)
            if accept { document.acceptAllRevisions() } else { document.rejectAllRevisions() }
            var saved = try Self.body(document)
            var blocks = document.blocks
            if nested {
                saved = try #require(saved[0].firstDescendant(localName: "tc")).children(localName: "p")
                blocks = try #require(document.tables.first).rows[0].cells[0].blocks
            }
            #expect(saved.map(\.textContent) == (count == 1 ? ["One two", "three"] : ["One ", "two", "three"]))
            #expect(WordFixtures.paragraphs(blocks).count == count + 1)
            #expect(WordFixtures.paragraphs(blocks)[0].alignment == (count == 1 ? .center : .right))
            #expect(Self.names(saved).isDisjoint(with: ["ins", "del", "moveFrom", "moveTo"]))
            #expect(Self.names(saved).contains("sym"))
        }
    }

    @Test func trackedParagraphMarksStayInFrontOfTheirFormatting() throws {
        let source = "<w:p><w:pPr><w:rPr><w:ins w:id=\"1\" w:author=\"A\"/><w:rFonts w:cs=\"Arial\"/><w:b/></w:rPr></w:pPr></w:p>"
        var document = try Self.open(source)
        document.append(.paragraph("Appended"))
        #expect(try Self.body(document).first == Self.parse(source).first)
    }

    @Test func aFullyDeletedParagraphDisappearsAlsoBeforeATable() throws {
        let deleted = "<w:p>\(Self.mark("del"))<w:del w:id=\"1\" w:author=\"A\"><w:r><w:delText>gone</w:delText></w:r></w:del></w:p>"
        let table = "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"900\"/></w:tblGrid><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>"
        var document = try Self.open("\(deleted)\(deleted)<w:p>\(Self.text("kept"))</w:p>\(deleted)\(table)<w:p/>")
        document.acceptAllRevisions()
        #expect(try Self.body(document).map(\.localName) == ["p", "tbl", "p"])
    }

    static let reformatted = """
    <w:p><w:pPr><w:jc w:val="center"/><w:rPr><w:b/></w:rPr><w:pPrChange w:id="1" w:author="A"><w:pPr>\
    <w:ind w:left="720"/></w:pPr></w:pPrChange></w:pPr><w:r><w:rPr><w:b/><w:color w:val="FF0000"/><w:rPrChange w:id="2" w:author="A">\
    <w:rPr><w:i/></w:rPr></w:rPrChange></w:rPr><w:t>x</w:t></w:r></w:p>\
    <w:tbl><w:tblPr><w:jc w:val="center"/><w:tblPrChange w:id="3" w:author="A"><w:tblPr>\
    <w:jc w:val="right"/></w:tblPr></w:tblPrChange></w:tblPr><w:tblGrid><w:gridCol w:w="900"/></w:tblGrid><w:tr><w:trPr><w:tblHeader/>\
    <w:trPrChange w:id="4" w:author="A"><w:trPr><w:cantSplit/></w:trPr></w:trPrChange></w:trPr><w:tc><w:tcPr><w:vAlign w:val="center"/>\
    <w:tcPrChange w:id="5" w:author="A"><w:tcPr><w:vAlign w:val="bottom"/></w:tcPr></w:tcPrChange></w:tcPr><w:p/>\
    </w:tc></w:tr></w:tbl><w:p/>\
    <w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:sectPrChange w:id="6" w:author="A"><w:sectPr><w:pgSz w:w="10000" w:h="10000"/></w:sectPr>\
    </w:sectPrChange></w:sectPr>
    """

    @Test(arguments: [true, false]) func resolvingTrackedFormatting(accept: Bool) throws {
        var document = try Self.open(Self.reformatted)
        if accept { document.acceptAllRevisions() } else { document.rejectAllRevisions() }
        for current in [document, try WordDocument(data: document.data())] {
            let paragraph = try #require(current.paragraphs.first)
            let table = try #require(current.tables.first)
            guard case .text(let run) = try #require(paragraph.content.first) else {
                Issue.record("Expected a text run")
                return
            }
            #expect(paragraph.alignment == (accept ? .center : nil))
            #expect(paragraph.indentLeft == (accept ? nil : 36))
            #expect((run.format.isBold == true) == accept && (run.format.isItalic == true) == !accept)
            #expect(run.format.color == (accept ? "FF0000" : nil))
            #expect(table.alignment == (accept ? .center : .right))
            #expect(table.rows[0].isHeader == accept && table.rows[0].keepsTogether == !accept)
            #expect(table.rows[0].cells[0].verticalAlignment == (accept ? .center : .bottom))
            #expect(current.sections[0].pageSetup.width == (accept ? 612 : 500))
        }
        let root = try #require(try OPCPackage(data: document.data()).xmlPart(Self.main)?.root)
        #expect(!Self.names([root]).contains { $0.hasSuffix("Change") })
    }

    @Test func resolvingRevisionsAlsoRewritesHeaders() throws {
        var package = try OPCPackage(data: WordFixtures.package())
        let header = """
        <w:hdr xmlns:w="\(WordFixtures.w)"><w:p><w:r><w:rPr><w:b/><w:rPrChange w:id="1" w:author="A"><w:rPr/></w:rPrChange></w:rPr>\
        <w:t>Head</w:t></w:r></w:p></w:hdr>
        """
        package.setBinaryPart("/word/header1.xml", contentType: WordContentTypes.header, data: Data(header.utf8))
        var document = try WordDocument(data: package.serialize())
        document.acceptAllRevisions()
        let saved = try OPCPackage(data: document.data())
        let parts = try saved.relationships(for: Self.main).filter { $0.type == WordRelationshipTypes.header }
            .compactMap { try saved.xmlPart("/word/" + $0.target)?.root }
        #expect(parts.contains { $0.textContent.contains("Head") } && !Self.names(parts).contains("rPrChange"))
    }

    @Test func resolvingAnEditedParagraphLeavesNoMarkBehind() throws {
        var document = try Self.open("<w:p>\(Self.mark("ins"))\(Self.text("One"))</w:p><w:p>\(Self.text("Two"))</w:p>")
        try Self.replace("One", with: "Edited", in: &document.sections[0].blocks)
        document.acceptAllRevisions()
        let saved = try Self.body(document)
        #expect(saved.map(\.textContent) == ["Edited", "Two"])
        #expect(!Self.names(saved).contains("ins"))
    }
}
