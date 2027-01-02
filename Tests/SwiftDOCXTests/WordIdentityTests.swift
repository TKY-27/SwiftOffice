import Foundation
import Testing
@testable import SwiftDOCX

func runXML(_ value: String) -> String { WordStructurePreservationTests.text(value) }

func pictureXML(_ id: Int) -> String {
    """
    <w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="\(id)" name="P\(id)"/><a:graphic>\
    <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr>\
    <pic:cNvPr id="\(id)" name="P\(id)"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rIdImg"/>\
    <a:srcRect l="10000"/></pic:blipFill><pic:spPr/></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
    """
}

/// Copies, moves and deletions of imported content: each identity in the saved file has exactly one holder.
@Suite("DOCX identities have one holder")
struct WordIdentityTests {
    typealias Element = SwiftOfficeCore.XMLElement
    typealias Fixture = WordStructurePreservationTests

    static func descendants(_ element: Element) -> [Element] {
        [element] + element.elementChildren.flatMap(descendants)
    }

    static func authors(_ elements: [Element]) -> [String] {
        elements.flatMap(descendants).filter { $0.localName != "comment" }.compactMap { $0.attribute(localName: "author") }
    }

    // MARK: - Single cases

    @Test func aCopiedPictureKeepsItsCropUnderAnIDOfItsOwn() throws {
        var document = try Fixture.open("<w:p>\(pictureXML(1))</w:p>")
        try Fixture.edit(&document.sections[0].blocks, at: 0) { $0.content.append($0.content[0]) }
        let saved = try Fixture.body(document).flatMap(Self.descendants)
        let ids = saved.filter { $0.localName == "docPr" }.compactMap { $0.attribute(localName: "id") }
        #expect(ids.first == "1" && ids.count == 2 && Set(ids).count == 2)
        #expect(saved.filter { $0.localName == "srcRect" }.count == 2)
    }

    /// `a:moveTo` shares its name with a tracked move, `w:moveTo`.
    @Test func freeformShapesKeepTheirPathNextToTrackedChanges() throws {
        let shape = pictureXML(1).replacingOccurrences(of: "<pic:spPr/>", with: """
        <pic:spPr><a:custGeom><a:pathLst><a:path w="9" h="9"><a:moveTo><a:pt x="1" y="2"/></a:moveTo></a:path></a:pathLst>\
        </a:custGeom></pic:spPr>
        """)
        let xml = "<w:p><w:ins w:id=\"1\" w:author=\"A\">\(runXML("new"))</w:ins>\(shape)</w:p>"
        for edit: (inout WordDocument) -> Void in [
            { $0.acceptAllRevisions() }, { $0.rejectAllRevisions() }, { $0.append($0.blocks[0]) }
        ] {
            var document = try Fixture.open(xml)
            edit(&document)
            let paths = try Fixture.body(document).flatMap(Self.descendants).filter { $0.localName == "path" }
            #expect(paths.count == document.blocks.count && paths.allSatisfy { $0.elementChildren.map(\.name) == ["a:moveTo"] })
        }
    }

    @Test func aCommentBuiltFromADeletedOneDoesNotInheritItsReplies() throws {
        var document = try Fixture.commented()
        document.comments[0] = WordComment(id: 9, author: "Bob", blocks: document.comments[0].blocks)
        let package = try OPCPackage(data: document.data())
        #expect(try Fixture.entries(package, "commentsExtended") == [["0A000002", nil], ["0A000003", nil]])
    }

    private static let twins = """
    <w:p><w:r><w:rPr><w:b/><w:rPrChange w:id="1" w:author="Ann"><w:rPr><w:i/></w:rPr></w:rPrChange></w:rPr><w:t>Twin</w:t></w:r>\
    <w:r><w:rPr><w:b/></w:rPr><w:t>Twin</w:t></w:r></w:p>
    """

    @Test("Swapped twins keep their own tracked formatting", arguments: [true, false]) func swappedTwins(rejects: Bool) throws {
        var document = try Fixture.open(Self.twins)
        try Fixture.edit(&document.sections[0].blocks, at: 0) { $0.content.swapAt(0, 1) }
        if !rejects { document = try WordDocument(data: document.data()) }
        document.rejectAllRevisions()
        for current in [document, try WordDocument(data: document.data())] {
            let formats = try #require(current.paragraphs.first).content.compactMap { inline -> [Bool]? in
                if case .text(let run) = inline { [run.format.isBold == true, run.format.isItalic == true] } else { nil }
            }
            #expect(formats == [[true, false], [false, true]])
        }
    }

    @Test func anEqualRunDoesNotBringBackTheChangeOfTheOneItReplaced() throws {
        var document = try Fixture.open(Self.twins)
        try Fixture.edit(&document.sections[0].blocks, at: 0) {
            $0.content[0] = .text(WordRun("Twin", format: WordRunFormat(isBold: true)))
        }
        let saved = try Fixture.body(document)
        #expect(saved.map(\.textContent) == ["TwinTwin"] && Self.authors(saved).isEmpty)
    }

    @Test func aParagraphCopiedOutOfATableLeavesItsIDThere() throws {
        let cell = "<w:tc><w:p w14:paraId=\"0C000001\">\(runXML("cell"))</w:p></w:tc>"
        var document = try Fixture.open(
            "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"900\"/></w:tblGrid><w:tr>\(cell)</w:tr></w:tbl><w:p/>"
        )
        let table = try #require(document.tables.first)
        document.sections[0].blocks.insert(table.rows[0].cells[0].blocks[0], at: 0)
        let saved = try Fixture.body(document)
        #expect(saved[0].textContent == "cell" && saved[0].attribute(localName: "paraId") == nil)
        #expect(saved[1].firstDescendant(localName: "p")?.attribute(localName: "paraId") == "0C000001")
    }

    @Test func peopleAreKeptOneByOne() throws {
        let change = { (author: String, id: Int) in
            "<w:p><w:ins w:id=\"\(id)\" w:author=\"\(author)\">\(runXML(author))</w:ins></w:p>"
        }
        let people = """
        <w15:people xmlns:w15="http://schemas.microsoft.com/office/word/2012/wordml"><w15:person w15:author="Ann"/>\
        <w15:person w15:author="Bob"/></w15:people>
        """
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(change("Ann", 1) + change("Bob", 2))))
        package.setBinaryPart("/word/people.xml", contentType: "application/xml", data: Data(people.utf8))
        package.addRelationship(from: Fixture.main, type: Fixture.commentParts[4].type, target: "people.xml")
        var document = try WordDocument(data: package.serialize())
        document.sections[0].blocks.removeFirst()
        let saved = try #require(try OPCPackage(data: document.data()).xmlPart("/word/people.xml")?.root)
        #expect(saved.elementChildren.map { $0.attribute(localName: "author") } == ["Bob"])
    }

    @Test("Removing every comment clears every story", arguments: ["footnotes", "endnotes", "header1", "body"])
    func removedCommentsLeaveNoMarks(story: String) throws {
        let range = "<w:commentRangeStart w:id=\"1\"/><w:commentRangeEnd w:id=\"1\"/>"
        let mark = "<w:p>\(runXML("x"))\(range)<w:r><w:commentReference w:id=\"1\"/></w:r></w:p>"
        let box = """
        <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="3" name="B"/><a:graphic>\
        <a:graphicData uri="u"><wps:wsp xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape"><wps:spPr/>\
        <wps:txbx><w:txbxContent>\(mark)</w:txbxContent></wps:txbx><wps:bodyPr/></wps:wsp></a:graphicData></a:graphic></wp:inline>\
        </w:drawing></w:r></w:p>
        """
        let namespaces = "xmlns:w=\"\(WordFixtures.w)\""
        var package = try OPCPackage(data: WordFixtures.package(
            document: story == "body" ? WordFixtures.wrap(box) : WordFixtures.document
        ))
        let comments = "<w:comments \(namespaces)><w:comment w:id=\"1\" w:author=\"Ann\"><w:p>\(runXML("c"))</w:p></w:comment></w:comments>"
        package.setBinaryPart("/word/comments.xml", contentType: WordContentTypes.comments, data: Data(comments.utf8))
        package.addRelationship(from: Fixture.main, type: WordRelationshipTypes.comments, target: "comments.xml")
        if story == "header1" {
            package.setBinaryPart(
                "/word/header1.xml", contentType: WordContentTypes.header, data: Data("<w:hdr \(namespaces)>\(mark)</w:hdr>".utf8)
            )
        } else if story != "body" {
            let kind = String(story.dropLast())
            let notes = "<w:\(story) \(namespaces)><w:\(kind) w:id=\"1\">\(mark)</w:\(kind)></w:\(story)>"
            package.setBinaryPart("/word/\(story).xml", contentType: "application/xml", data: Data(notes.utf8))
            package.addRelationship(from: Fixture.main, type: WordFixtures.rels + story, target: "\(story).xml")
        }
        var document = try WordDocument(data: package.serialize())
        document.comments = []
        let saved = try OPCPackage(data: document.data())
        let roots = try saved.partPaths.filter { $0.hasPrefix("/word/") && $0.hasSuffix(".xml") }
            .compactMap { try saved.xmlPart($0)?.root }
        #expect(!roots.flatMap(Self.descendants).contains { $0.localName.hasPrefix("comment") })
        #expect(roots.contains { $0.textContent.contains("x") })
    }

    @Test func aDrawingFromAnotherDocumentGetsAFreeID() throws {
        let group = """
        <w:p><w:r><w:drawing><wp:inline><wp:docPr id="1" name="G"/><a:graphic><a:graphicData uri="u"><wpg:wgp \
        xmlns:wpg="http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"/></a:graphicData></a:graphic></wp:inline>\
        </w:drawing></w:r></w:p>
        """
        var document = try Fixture.open(group)
        document.sections[0].blocks += try Fixture.open(group).blocks
        let ids = try Fixture.body(document).flatMap(Self.descendants).filter { $0.localName == "docPr" }
            .compactMap { $0.attribute(localName: "id") }
        #expect(ids.count == 2 && Set(ids).count == 2)
    }

    #if canImport(Darwin) || canImport(Glibc)
    /// CPU time of this thread for four times the work, compared with one: 4 when linear, 16 when quadratic. Other
    /// work on the machine does not count, but it takes the caches away. The best of many short runs evens that out, and
    /// a machine under load gets three tries.
    private static func growth(_ prepare: (Int) throws -> () -> Void) rethrows -> Double {
        func seconds() -> Double {
            var time = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
            return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
        }
        var best = Double.infinity
        for _ in 0..<3 where best >= 9 {
            let times = try [1_000, 4_000].map { count -> Double in
                try (0..<8).map { _ in
                    let work = try prepare(count)
                    let start = seconds()
                    work()
                    return seconds() - start
                }.min() ?? 0
            }
            best = min(best, times[1] / times[0])
        }
        return best
    }

    @Test func renamingManyBookmarksStaysLinear() throws {
        let growth = try Self.growth { count in
            let old = (0..<count).map { "B\($0)" }
            var markers = old.enumerated().map { Element("w:bookmarkStart", [("w:id", String($0.offset)), ("w:name", $0.element)]) }
            var writer = try WordWriter(document: WordDocument(), limits: .standard)
            return { writer.renameBookmarks(in: &markers, from: old, to: old.map { "New" + $0 }) }
        }
        #expect(growth < 9)
    }

    @Test func repairingNestedFieldsStaysLinear() throws {
        let growth = Self.growth { count in
            let marker = { (type: String) in WordFieldMarkup.run(Element("w:fldChar", [("w:fldCharType", type)])) }
            let markers = Array(repeating: marker("begin"), count: count) + Array(repeating: marker("end"), count: count)
            var story = WordFieldMarkup.numberingPairs(in: [Element("w:p", elements: markers)])
            return { WordFieldMarkup.repair(in: &story) }
        }
        #expect(growth < 9)
    }
    #endif

    // MARK: - Ownership of what moves

    /// Resolving in memory has to agree with resolving after a save.
    private static func expectAgreement(_ document: WordDocument, accept: Bool) throws -> WordDocument {
        let reopened = try WordDocument(data: document.data())
        let (here, there) = accept ? (document.acceptingAllRevisions(), reopened.acceptingAllRevisions())
            : (document.rejectingAllRevisions(), reopened.rejectingAllRevisions())
        #expect(difference(here, there) == nil)
        return here
    }

    @Test("A copy is not resolved for the tracked changes of its original", arguments: [("cellDel", true), ("cellIns", false)])
    func copiedCellsHaveNoTrackedMarks(mark: String, accept: Bool) throws {
        let marked = "<w:tc><w:tcPr><w:\(mark) w:id=\"1\" w:author=\"A\"/></w:tcPr><w:p>\(runXML("cell"))</w:p></w:tc><w:tc><w:p/></w:tc>"
        var document = try Fixture.open(
            "<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w=\"900\"/></w:tblGrid><w:tr>\(marked)</w:tr></w:tbl><w:p/>"
        )
        var copy = try #require(document.tables.first)
        copy.rows[0].cells[0].blocks = [.paragraph("FRESH")]
        document.append(.table(copy))
        #expect(try Self.expectAgreement(document, accept: accept).plainText().contains("FRESH"))
    }

    @Test(arguments: [true, false]) func copiedParagraphsHaveNoTrackedMarks(accept: Bool) throws {
        let mark = accept ? "del" : "ins"
        var document = try Fixture.open("""
        <w:p><w:pPr><w:spacing w:before="200"/><w:rPr><w:\(mark) w:id="1" w:author="A"/></w:rPr><w:pPrChange w:id="2" w:author="A"><w:pPr>\
        <w:spacing w:before="400"/></w:pPr></w:pPrChange></w:pPr>\(runXML("One"))</w:p><w:p>\(runXML("Two"))</w:p>
        """)
        document.append(document.blocks[0])
        document.append(.paragraph("End"))
        let resolved = try Self.expectAgreement(document, accept: accept)
        #expect(resolved.paragraphs.map(\.plainText) == ["OneTwo", "One", "End"])
        #expect(resolved.paragraphs[1].spacingBefore == 10)
    }

    @Test func contentMovedIntoACopyKeepsItsCommentAndTrackedFormatting() throws {
        var document = try Fixture.commented()
        document.sections[0].blocks += try Fixture.open("<w:p>\(runXML("Other"))</w:p>").blocks
        document = try WordDocument(data: document.data())
        document.append(document.blocks[3])
        try Fixture.edit(&document.sections[0].blocks, at: 4) { [content = document.paragraphs[0].content] in $0.content = content }
        document.sections[0].blocks.removeFirst()
        let saved = try Fixture.body(document).flatMap(Self.descendants)
        #expect(saved.filter { $0.localName == "commentReference" }.map { $0.attribute(localName: "id") } == ["2", "3", "1"])
        #expect(saved.filter { $0.localName == "commentRangeStart" }.count == 3)

        document = try Fixture.open(Self.twins + "<w:p>\(runXML("Other"))</w:p>")
        document.append(document.blocks[1])
        try Fixture.edit(&document.sections[0].blocks, at: 2) { [content = document.paragraphs[0].content] in $0.content = content }
        document.sections[0].blocks.removeFirst()
        #expect(try Self.authors(Fixture.body(document)) == ["Ann"])
    }

    @Test func aNewCommentUnderAnOldIDDoesNotInheritItsReplies() throws {
        var document = try Fixture.commented()
        var blocks = document.comments[0].blocks
        try Fixture.replace("Parent", with: "Changed", in: &blocks)
        document.comments[0] = WordComment(id: 1, author: "Bob", blocks: blocks)
        let package = try OPCPackage(data: document.data())
        #expect(try Fixture.entries(package, "commentsExtended") == [["0A000002", nil], ["0A000003", nil]])
    }

    @Test func aCommentWithAnotherAuthorAndDateKeepsItsReplies() throws {
        var document = try Fixture.commented()
        let before = try Fixture.entries(OPCPackage(data: document.data()), "commentsExtended")
        document.comments[0].author = "Bob"
        document.comments[0].date = nil
        let data = try document.data()
        #expect(try Fixture.entries(OPCPackage(data: data), "commentsExtended") == before)
        let comment = try #require(try WordDocument(data: data).comments.first)
        #expect(comment.author == "Bob" && comment.date == nil)
    }

    @Test func changesFromOtherDocumentsGetFreeIDs() throws {
        let changed = """
        <w:p><w:ins w:id="1" w:author="A">\(runXML("new"))</w:ins>\
        <w:r><w:rPr><w:b/><w:rPrChange w:id="2" w:author="A"><w:rPr/></w:rPrChange></w:rPr><w:t>bold</w:t></w:r></w:p>
        """
        for host in ["<w:p>\(runXML("Host"))</w:p>", "<w:p><w:ins w:id=\"1\" w:author=\"H\">\(runXML("Host"))</w:ins></w:p>"] {
            var document = try Fixture.open(host)
            document.sections[0].blocks += try Fixture.open(changed).blocks + Fixture.open(changed).blocks
            let ids = try Fixture.body(document).flatMap(Self.descendants)
                .filter { ["ins", "rPrChange"].contains($0.localName) }.compactMap { $0.attribute(localName: "id") }
            #expect(ids.count == Set(ids).count && ids.count == (host.contains("ins") ? 5 : 4))
        }
    }

    @Test func aRewrittenCopyInFrontOfTheOriginalLeavesItACommentOfItsOwn() throws {
        var document = try Fixture.commented()
        document.sections[0].blocks.insert(document.blocks[0], at: 0)
        try Fixture.edit(&document.sections[0].blocks, at: 0) { paragraph in
            guard case .text(var run) = paragraph.content[0] else { return }
            run.text = "Rewritten"
            paragraph.content[0] = .text(run)
        }
        let saved = try Fixture.body(document)
        let ids = saved.prefix(2).map { $0.firstDescendant(localName: "commentReference")?.attribute(localName: "id") }
        #expect(ids == ["1", "4"] && saved.map(\.textContent).prefix(2) == ["Rewritten", "Text 1"])
        #expect(try WordDocument(data: document.data()).comments.map(\.plainText) == ["Parent", "Reply", "Done", "Parent"])
    }

    @Test func aRunCopiedFarAwayDoesNotStretchItsComment() throws {
        var document = try Fixture.commented()
        let run = document.paragraphs[0].content[0]
        try Fixture.edit(&document.sections[0].blocks, at: 2) { $0.content.append(run) }
        let reopened = try WordDocument(data: document.data())
        let covered = reopened.paragraphs.map { paragraph in
            paragraph.content.contains { if case .text(let run) = $0 { run.commentIDs.contains(1) } else { false } }
        }
        #expect(covered == [true, false, false])
    }

    @Test func commentsMayBeginAndEndBetweenCells() throws {
        let cell = { (value: String) in "<w:tc><w:p>\(runXML(value))</w:p></w:tc>" }
        let document = try Fixture.open("""
        <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="900"/></w:tblGrid><w:tr>\(cell("a"))<w:commentRangeStart w:id="1"/>\(cell("b"))\
        <w:commentRangeEnd w:id="1"/>\(cell("c"))</w:tr></w:tbl><w:p><w:r><w:commentReference w:id="1"/></w:r></w:p>
        """)
        let content = try #require(document.tables.first).rows[0].cells.flatMap { WordFixtures.paragraphs($0.blocks) }.flatMap(\.content)
        let comments = content.compactMap { inline -> [Int]? in if case .text(let run) = inline { run.commentIDs } else { nil } }
        #expect(comments == [[], [1], []])
    }

    @Test("Text next to a comment stays outside of it", arguments: [true, false]) func textMovedNextToAComment(isTracked: Bool) throws {
        var document = try Fixture.commented()
        let plain = WordInline.text(WordRun("plain"))
        try Fixture.edit(&document.sections[0].blocks, at: 0) {
            $0.content.insert(isTracked ? .revision(WordInlineRevision(type: .insertion, author: "A", content: [plain])) : plain, at: 0)
        }
        // The commented text of the second paragraph moves in front of that of the third.
        let moved = document.paragraphs[1].content[0]
        document.sections[0].blocks.remove(at: 1)
        try Fixture.edit(&document.sections[0].blocks, at: 1) { $0.content.insert(moved, at: 0) }
        #expect(try Self.difference(document.claimingEachSourceOnce(), WordDocument(data: document.data())) == nil)
    }

    @Test func textAppendedToACopiedOpenFieldStaysOutsideOfIt() throws {
        var document = try Fixture.open(Fixture.spanning)
        document.append(document.blocks[0])
        try Fixture.edit(&document.sections[0].blocks, at: 3) { $0.content.append(.text(WordRun("ADDED"))) }
        let last = try #require(try WordDocument(data: document.data()).paragraphs.last)
        #expect(last.content.last == .text(WordRun("ADDED")))
    }
}

// MARK: - Text boxes with pictures

extension WordIdentityTests {
    private static func textBox(_ content: String, fill: String = "<a:noFill/>") throws -> WordDocument {
        let xml = """
        <w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing><wp:inline><wp:extent cx="2540000" cy="1905000"/>\
        <wp:docPr id="90" name="Box"/><a:graphic><a:graphicData uri="u"><wps:wsp><wps:cNvSpPr/><wps:spPr>\(fill)</wps:spPr><wps:txbx>\
        <w:txbxContent>\(content)</w:txbxContent></wps:txbx><wps:bodyPr/></wps:wsp></a:graphicData></a:graphic></wp:inline></w:drawing>\
        </mc:Choice><mc:Fallback><w:pict/></mc:Fallback></mc:AlternateContent></w:r></w:p>
        """
        let extra = "xmlns:wps=\"http://schemas.microsoft.com/office/word/2010/wordprocessingShape\" mc:Ignorable"
        let document = WordFixtures.wrap(xml).replacingOccurrences(of: "mc:Ignorable", with: extra)
        return try WordDocument(data: WordFixtures.package(document: document))
    }

    @Test func aTextBoxWithAPictureKeepsItsText() throws {
        var document = try Self.textBox("<w:p>\(pictureXML(91))</w:p><w:p>\(runXML("Figure {{N}}"))</w:p>")
        #expect(document.plainText().contains("Figure {{N}}") && document.mediaAssets.count == 1)
        #expect(document.placeholders() == ["{{N}}"])
        guard case .group(let box)? = try document.page(at: 0).elements.first else {
            Issue.record("Expected the box with its content")
            return
        }
        #expect(box.elements.contains { if case .picture = $0 { true } else { false } })
        #expect(box.elements.contains { if case .textBox(let line) = $0 { line.text.plainText.contains("Figure") } else { false } })

        var template = document
        #expect(template.replaceText("{{N}}", with: "1") == 1)
        document.updateParagraphs { paragraph in
            guard paragraph.plainText.contains("Figure") else { return }
            paragraph.content = paragraph.content.map { if case .text = $0 { .text(WordRun("Figure 1")) } else { $0 } }
        }
        for edited in [template, document] {
            let reopened = try WordDocument(data: edited.data())
            #expect(reopened.plainText().contains("Figure 1") && reopened.mediaAssets.count == 1)
            #expect(try Fixture.body(edited).flatMap(Self.descendants).filter { $0.localName == "srcRect" }.count == 1)
        }
    }

    @Test("The picture behind the text survives every edit", arguments: [
        "replace", "text", "size", "copy", "new document", "JSON", "accept"
    ])
    func pictureFill(edit: String) throws {
        let fill = "<a:blipFill dpi=\"96\" rotWithShape=\"1\"><a:blip r:embed=\"rIdImg\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>"
        var document = try Self.textBox("<w:p>\(runXML("Label"))</w:p>", fill: fill + "<a:effectLst/>")
        func drawnPictures(_ document: WordDocument) throws -> Int {
            try String(decoding: document.page(at: 0).export(.svg), as: UTF8.self).components(separatedBy: "<image").count - 1
        }
        #expect(try document.mediaAssets.count == 1 && drawnPictures(document) == 1)
        #expect(try document.html().contains("url(data:image/png"))
        let keepsEffects = !["new document", "JSON"].contains(edit)
        #expect(document.replaceText("Label", with: "NEW") == 1)
        switch edit {
        case "text": document.updateParagraphs { $0.alignment = .right }
        case "size": try Fixture.edit(&document.sections[0].blocks, at: 0) {
            guard case .shape(var shape) = $0.content[0] else { return }
            shape.width += 10
            $0.content[0] = .shape(shape)
        }
        case "copy": document.append(document.blocks[0])
        case "new document": document = WordDocument(blocks: document.blocks)
        case "JSON": document = try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document))
        case "accept": document.acceptAllRevisions()
        default: break
        }
        document.append(.paragraph("END"))
        let boxes = edit == "copy" ? 2 : 1
        let saved = try Fixture.body(document).flatMap(Self.descendants)
        #expect(saved.filter { $0.localName == "blip" }.count == boxes)
        #expect(saved.filter { $0.localName == "effectLst" }.count == (keepsEffects ? boxes : 0))
        var reopened = try WordDocument(data: document.data())
        #expect(try reopened.mediaAssets.count == 1 && drawnPictures(reopened) == boxes && drawnPictures(document) == boxes)
        #expect(reopened.plainText().contains("NEW") && !reopened.plainText().contains("Label"))
        #expect(reopened.replaceText("NEW", with: "x") == boxes)
    }

    @Test func aBoxWithoutStyleHasNeitherFillNorLine() throws {
        let box = try #require(try Self.textBox("<w:p>\(runXML("Plain"))</w:p>", fill: "").paragraphs.first?.content.first)
        #expect({ if case .shape(let shape) = box { shape.fillColor == nil && shape.strokeColor == nil } else { false } }())
    }

    @Test func pageNumbersInShapesAreNumbers() throws {
        let page = WordInline.field(.page())
        let boxes = [
            WordShape(width: 90, height: 40, textBlocks: [.paragraph(WordParagraph(content: [page]))]),
            WordShape(width: 300, height: 40, textBlocks: [.table(WordTable(rows: [
                WordTableRow(cells: [WordTableCell(blocks: [.paragraph(WordParagraph(content: [page]))])])
            ]))])
        ]
        for box in boxes {
            let document = WordDocument(blocks: [.paragraph(WordParagraph(content: [.shape(box)]))])
            let svg = try String(decoding: document.page(at: 0).export(.svg), as: UTF8.self)
            #expect(svg.contains(">1<"))
        }
    }

    @Test func aShapeThatIsOnlyFilledWithAPictureIsThatPicture() throws {
        let fill = "<a:blipFill><a:blip r:embed=\"rIdImg\"/></a:blipFill>"
        let picture = try #require(try Self.textBox("<w:p/>", fill: fill).paragraphs.first?.content.first)
        #expect({ if case .image = picture { true } else { false } }())
        let labelled = try #require(try Self.textBox("<w:p>\(runXML("Label"))</w:p>", fill: fill).paragraphs.first?.content.first)
        #expect({ if case .shape(let shape) = labelled { shape.fillColor == nil } else { false } }())
    }
}

// MARK: - Notes of other documents

extension WordIdentityTests {
    private static func noted(_ text: String) throws -> WordDocument {
        let reference = { (kind: String) in "<w:r><w:\(kind)Reference w:id=\"1\"/></w:r>" }
        let inserted = "<w:ins w:id=\"9\" w:author=\"A\">\(reference("endnote"))</w:ins>"
        let body = "<w:p>\(runXML(text))\(reference("footnote"))\(inserted)</w:p>"
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(body)))
        for (kind, type, content) in [
            ("footnote", WordRelationshipTypes.footnotes, WordContentTypes.footnotes),
            ("endnote", WordRelationshipTypes.endnotes, WordContentTypes.endnotes)
        ] {
            let xml = """
            <w:\(kind)s xmlns:w="\(WordFixtures.w)"><w:\(kind) w:id="1"><w:p>\(runXML("\(kind) of \(text)"))</w:p></w:\(kind)></w:\(kind)s>
            """
            package.setBinaryPart("/word/\(kind)s.xml", contentType: content, data: Data(xml.utf8))
            package.addRelationship(from: Fixture.main, type: type, target: "\(kind)s.xml")
        }
        return try WordDocument(data: package.serialize())
    }

    private static func references(_ document: WordDocument) throws -> [String] {
        try Fixture.body(document).flatMap(descendants).filter { $0.localName.hasSuffix("noteReference") }
            .compactMap { $0.attribute(localName: "id") }
    }

    @Test func copiedTextDoesNotReferToNotesOfItsNewDocument() throws {
        let other = try Self.noted("other")
        for host in [try Self.noted("host"), WordDocument(blocks: [.paragraph("x")], footnotes: [WordNote(id: 1, text: "mine")])] {
            var document = host
            let before = try Self.references(document)
            document.append(contentsOf: other.blocks)
            #expect(document.validate().issues.contains { $0.code == "DOCX_FOREIGN_NOTE_REFERENCE" })
            #expect(try Self.references(document) == before)
            #expect(document.markdown().components(separatedBy: "[^1]").count == host.markdown().components(separatedBy: "[^1]").count)
            #expect(document.acceptingAllRevisions().validate().issues.allSatisfy { $0.code != "DOCX_FOREIGN_NOTE_REFERENCE" })
        }
    }

    @Test func copiedTextKeepsReferencesWhoseNotesComeAlong() throws {
        let other = try Self.noted("other")
        var document = WordDocument(blocks: [.paragraph("x")], footnotes: other.footnotes, endnotes: other.endnotes)
        document.append(contentsOf: other.blocks)
        #expect(try Self.references(document) == ["1", "1"])

        // Under a number of its own, next to a note that has the old one.
        document = try Self.noted("host")
        document.append(contentsOf: other.blocks)
        document.footnotes.append(WordNote(id: 2, blocks: other.footnotes[0].blocks))
        try Fixture.edit(&document.sections[0].blocks, at: 1) {
            $0.content = $0.content.map { $0 == .footnoteReference(1) ? .footnoteReference(2) : $0 }
        }
        #expect(try Self.references(document) == ["1", "1", "2"])
        #expect(try WordDocument(data: document.data()).footnotes.map(\.plainText) == ["footnote of host", "footnote of other"])
    }
}
