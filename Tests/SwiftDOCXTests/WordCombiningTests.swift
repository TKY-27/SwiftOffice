import Foundation
import Testing
@testable import SwiftDOCX

/// What happens to content that callers copy inside a document, or from one document to another.
@Suite("DOCX content copied between documents")
struct WordCombiningTests {
    typealias Fixture = WordStructurePreservationTests

    private static func reread(_ document: WordDocument) throws -> WordDocument { try WordDocument(data: document.data()) }

    /// A file whose only paragraph refers to one footnote, one endnote and one comment, all with the number 1.
    private static func noted(_ name: String) throws -> WordDocument {
        let text = WordInline.text(WordRun(name, commentIDs: [1]))
        let paragraph = WordParagraph(content: [text, .footnoteReference(1), .endnoteReference(1), .commentReference(1)])
        return try reread(WordDocument(
            blocks: [.paragraph(paragraph)],
            footnotes: [WordNote(id: 1, text: "footnote of \(name)")], endnotes: [WordNote(id: 1, text: "endnote of \(name)")],
            comments: [WordComment(id: 1, author: name, text: "comment of \(name)")]
        ))
    }

    /// What each paragraph refers to in the saved file.
    private static func meanings(_ document: WordDocument) throws -> [[String]] {
        let saved = try reread(document)
        func note(_ notes: [WordNote], _ id: Int) -> String { notes.first { $0.id == id }?.plainText ?? "nothing" }
        func comment(_ id: Int) -> String { saved.comments.first { $0.id == id }?.plainText ?? "nothing" }
        return saved.paragraphs.map { paragraph in
            paragraph.content.flatMap { inline -> [String] in
                switch inline {
                case .footnoteReference(let reference): [note(saved.footnotes, reference.id)]
                case .endnoteReference(let reference): [note(saved.endnotes, reference.id)]
                case .commentReference(let reference): [comment(reference.id)]
                case .text(let run): run.commentIDs.map { "on \(comment($0))" }
                default: []
                }
            }
        }
    }

    private static func all(_ name: String) -> [String] {
        ["on comment of \(name)", "footnote of \(name)", "endnote of \(name)", "comment of \(name)"]
    }

    private static func warns(_ document: WordDocument) -> Bool {
        document.validate().issues.contains { $0.code == "DOCX_FOREIGN_NOTE_REFERENCE" }
    }

    // MARK: - Notes and comments

    @Test("References never mean a note of another document", arguments: ["blocks", "inlines", "JSON"])
    func copiedReferences(way: String) throws {
        let (source, host) = (try Self.noted("source"), try Self.noted("host"))
        let scratch = WordDocument(
            blocks: [.paragraph("x")], footnotes: [WordNote(id: 1, text: "mine")], endnotes: [WordNote(id: 1, text: "mine")],
            comments: [WordComment(id: 1, author: "me", text: "mine")]
        )
        for (target, own) in [(host, Self.all("host")), (scratch, [])] {
            var document = target
            switch way {
            case "inlines": document.append(.paragraph(WordParagraph(content: source.paragraphs[0].content)))
            default: document.append(contentsOf: source.blocks)
            }
            #expect(Self.warns(document))
            if way == "JSON" { document = try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document)) }
            #expect(try Self.meanings(document) == [own, []])
        }
    }

    @Test func referencesKeepNotesThatComeAlong() throws {
        let (source, host) = (try Self.noted("source"), try Self.noted("host"))
        var document = WordDocument(
            blocks: source.blocks, footnotes: source.footnotes, endnotes: source.endnotes, comments: source.comments
        )
        #expect(try Self.meanings(document) == [Self.all("source")] && !Self.warns(document))
        // Its new text does not make it another note.
        document.footnotes[0].blocks = [.paragraph("edited")]
        #expect(try Self.meanings(document)[0][1] == "edited" && !Self.warns(document))

        // Both have the number 1.
        document = host
        document.append(contentsOf: source.blocks)
        document.footnotes += source.footnotes
        document.endnotes += source.endnotes
        document.comments += source.comments
        for document in [document, try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document))] {
            #expect(try Self.meanings(document) == [Self.all("host"), Self.all("source")])
            #expect(!document.validate().issues.contains { $0.code.contains("DUPLICATE") } && !Self.warns(document))
        }

        // The notes of the source replace those of the host.
        document.footnotes = source.footnotes
        #expect(try Self.meanings(document)[0] == Self.all("host").filter { !$0.contains("footnote") } && Self.warns(document))
        #expect(try Self.meanings(document)[1] == Self.all("source"))
    }

    @Test func aReferenceFromAnotherFileIsNotMistakenForTheOneItReplaces() throws {
        let (source, host) = (try Self.noted("source"), try Self.noted("host"))
        for replacesText in [false, true] {
            var document = host
            try Fixture.edit(&document.sections[0].blocks, at: 0) {
                $0.content.replaceSubrange(1..., with: source.paragraphs[0].content[1...])
            }
            if replacesText { document.replaceText("host", with: "hosts") }
            #expect(document == host || replacesText)
            #expect(Self.warns(document))
            let kept = try Self.meanings(document)[0]
            #expect(kept.count == 1 && kept[0].hasPrefix("on comment"))
        }
    }

    @Test("The n-th copy of a reference means the n-th copy of its note", arguments: [1, 2, 3]) func repeatedCopies(notes: Int) throws {
        let source = try Self.noted("source")
        for (start, own) in [(try Self.noted("host"), Self.all("host")), (source, Self.all("source"))] {
            var document = start
            for copy in 1...2 {
                document.sections += source.sections
                guard copy <= notes else { continue }
                document.footnotes += source.footnotes
                document.endnotes += source.endnotes
                document.comments += source.comments
                document.footnotes[copy].blocks = [.paragraph("copy \(copy)")]
            }
            if notes == 3 { document.footnotes += source.footnotes }
            let expected = Self.all("source").map { $0.hasPrefix("footnote") ? "copy" : $0 }
            func copy(_ number: Int) -> [String] { expected.map { $0 == "copy" ? "copy \(min(number, notes))" : $0 } }
            for document in [document, try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document))] {
                let read = try Self.meanings(document)
                #expect(read[0] == own)
                #expect(read[1] == copy(1))
                // Two sections may lie under one comment, but only one of them holds its reference.
                #expect(notes == 1 ? Set(copy(2)).isSuperset(of: read[2]) && read[2].contains("copy 1") : read[2] == copy(2))
            }
            let codes = document.validate().issues.map(\.code)
            #expect(codes.contains("DOCX_UNREFERENCED_NOTE") == (notes == 3) && !codes.contains { $0.contains("DUPLICATE") })
        }
    }

    @Test("JSON is plain data", arguments: ["blocks", "notes", "both"]) func partsAsJSON(parts: String) throws {
        func copied<Value: Codable>(_ value: Value) throws -> Value {
            try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
        }
        var document = try Self.noted("host")
        if parts != "notes" { document.sections[0].blocks = try copied(document.blocks) }
        if parts != "blocks" {
            document.footnotes = try copied(document.footnotes)
            document.endnotes = try copied(document.endnotes)
            document.comments = try copied(document.comments)
        }
        #expect(try Self.meanings(document) == [Self.all("host")] && !Self.warns(document))
        // Without an origin, a number means the note here.
        document = try Self.noted("host")
        document.append(contentsOf: try copied(Self.noted("source").blocks))
        #expect(try Self.meanings(document)[1].contains("footnote of host") && !Self.warns(document))
    }

    // MARK: - Numbers from files

    private static let numbers = [Int.max, Int.max - 1, Int(Int32.max), Int(Int32.max) + 1, 0, -1, -7, Int.min, 5, 5]

    /// All values of an attribute in the saved parts, which have to fit into 32 bits.
    private static func identifiers(_ document: WordDocument, _ names: Set<String>, _ attribute: String = "id") throws -> [Int] {
        let package = try OPCPackage(data: document.data())
        return try package.partPaths.filter { $0.hasSuffix(".xml") }.flatMap { path in
            try package.xmlPart(path).map { WordIdentityTests.descendants($0.root) } ?? []
        }.filter { names.contains($0.localName) }.compactMap { $0.attribute(localName: attribute).flatMap(Int.init) }
    }

    @Test(arguments: numbers) func notesWithAnyNumber(number: Int) throws {
        let content: [WordInline] = [
            .text(WordRun("text", commentIDs: [number])), .footnoteReference(number), .endnoteReference(number), .commentReference(number)
        ]
        var document = WordDocument(
            blocks: [.paragraph(WordParagraph(content: content))],
            footnotes: [WordNote(id: 3, text: "x"), WordNote(id: number, text: "foot")], endnotes: [WordNote(id: number, text: "end")],
            comments: [WordComment(id: number, author: "A", text: "comment")]
        )
        let expected = [["on comment", "foot", "end", "comment"]]
        #expect(try Self.meanings(document) == expected && !document.validate().hasErrors)
        // The same as part of a file that has other notes already.
        let paragraph = document.blocks[0]
        document = try Self.noted("host")
        document.append(paragraph)
        document.footnotes.append(WordNote(id: number, text: "foot"))
        document.endnotes.append(WordNote(id: number, text: "end"))
        document.comments.append(WordComment(id: number, author: "A", text: "comment"))
        #expect(try Self.meanings(document) == [Self.all("host")] + expected)
        let saved = try Self.identifiers(document, ["footnote", "endnote", "comment"])
        #expect(saved.allSatisfy { Int32(exactly: $0) != nil })
    }

    @Test(arguments: numbers) func filesWithAnyNumber(number: Int) throws {
        let change = { (id: Int) in "<w:ins w:id=\"\(id)\" w:author=\"A\">\(runXML("new"))</w:ins>" }
        let control = "<w:sdt><w:sdtPr><w:id w:val=\"\(number)\"/></w:sdtPr><w:sdtContent>\(runXML("control"))</w:sdtContent></w:sdt>"
        let bookmark = "<w:bookmarkStart w:id=\"\(number)\" w:name=\"B\"/>\(runXML("marked"))<w:bookmarkEnd w:id=\"\(number)\"/>"
        let comment = "<w:commentRangeStart w:id=\"\(number)\"/>\(runXML("on"))<w:commentRangeEnd w:id=\"\(number)\"/>"
            + "<w:r><w:commentReference w:id=\"\(number)\"/></w:r>"
        let properties = "<w:pPr><w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"\(number)\"/></w:numPr></w:pPr>"
        let list = "<w:p>\(properties)\(runXML("item"))</w:p>"
        let body = "<w:p>\(change(number))\(control)\(bookmark)\(comment)</w:p><w:p>\(pictureXML(number))</w:p>\(list)\(list)"
        let numbering = """
        <w:abstractNum w:abstractNumId="\(number)"><w:lvl w:ilvl="0"><w:start w:val="\(number)"/><w:numFmt w:val="decimal"/>\
        <w:lvlText w:val="%1."/></w:lvl></w:abstractNum><w:num w:numId="\(number)"><w:abstractNumId w:val="\(number)"/></w:num>\
        <w:numIdMacAtCleanup w:val="\(number)"/>
        """
        var package = try OPCPackage(data: WordFixtures.package(document: WordFixtures.wrap(
            body + "<w:sectPr><w:pgNumType w:start=\"\(number)\"/></w:sectPr>"
        )))
        for (name, type, xml) in [
            ("numbering", WordRelationshipTypes.numbering, WordFixtures.wrapNumbering(numbering)),
            ("comments", WordRelationshipTypes.comments, """
            <w:comments xmlns:w="\(WordFixtures.w)">\
            <w:comment w:id="\(number)" w:author="A"><w:p>\(runXML("c"))</w:p></w:comment></w:comments>
            """)
        ] {
            package.setBinaryPart("/word/\(name).xml", contentType: "application/\(name)+xml", data: Data(xml.utf8))
            package.addRelationship(from: Fixture.main, type: type, target: "\(name).xml")
        }
        var document = try WordDocument(data: package.serialize())
        let file = document
        #expect(try document.pageCount() == 1)
        // New ones of every kind next to those of the file.
        document.append(contentsOf: document.blocks)
        document.append(.listItem("new item", kind: .numbered, restartsNumbering: true))
        document.append(.paragraph(WordParagraph(content: [
            .revision(WordInlineRevision(id: number, type: .insertion, content: [.text(WordRun("more"))])),
            .text(WordRun("c", contentControl: WordContentControlInfo(id: number, tag: "t")))
        ], bookmarks: ["New"])))
        document.comments.append(WordComment(id: 1_000, author: "B", text: "second"))
        let reopened = try WordDocument(data: document.data())
        #expect(reopened.plainText() == document.plainText() && reopened.plainText().hasPrefix(file.plainText()))
        for (names, attribute) in [
            (Set(["ins"]), "id"), (["bookmarkStart"], "id"), (["docPr"], "id"), (["comment"], "id"), (["num"], "numId"),
            (["abstractNum"], "abstractNumId")
        ] {
            let read = try Self.identifiers(file, names, attribute)
            let saved = try Self.identifiers(document, names, attribute)
            #expect(Set(saved).count == saved.count, "\(names) \(saved)")
            #expect(Set(saved).subtracting(read).allSatisfy { (0...Int(Int32.max)).contains($0) }, "\(names) \(saved)")
            #expect(saved.count > read.count || names == ["abstractNum"], "\(names) \(saved)")
        }
    }

    @Test func aNoteMadeByTheCallerReplacesTheOneThatWasRead() throws {
        let read = try Self.noted("host")
        for var document in [read, try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(read))] {
            document.footnotes[0] = WordNote(id: 1, text: "new")
            #expect(try Self.meanings(document)[0][1] == "new" && !Self.warns(document))
        }
    }

    @Test func deletingANoteRemovesItsReferences() throws {
        var document = try Self.noted("host")
        document.footnotes = []
        #expect(document.validate().issues.contains { $0.code == "DOCX_UNRESOLVED_FOOTNOTE" })
        #expect(try Self.meanings(document) == [Self.all("host").filter { !$0.contains("footnote") }])
    }

    @Test func aCopiedCommentLeavesTheRepliesToTheOriginal() throws {
        var document = try Fixture.commented()
        let before = try Fixture.entries(OPCPackage(data: document.data()), "commentsExtended")
        var copy = document.comments[0]
        copy.id = 4
        document.comments.insert(copy, at: 0)
        let package = try OPCPackage(data: document.data())
        #expect(try Fixture.entries(package, "commentsExtended") == before)
        let comments = try #require(package.xmlPart("/word/comments.xml")?.root).elementChildren
        let owners = comments.map { [$0.attribute(localName: "id"), $0.firstChild(localName: "p")?.attribute(localName: "paraId")] }
        #expect(owners == [["4", nil], ["1", "0A000001"], ["2", "0A000002"], ["3", "0A000003"]])
    }

    @Test func textThatIsCopiedWithItsCommentsBringsCopiesOfThem() throws {
        // Comment 2 answers comment 1.
        var document = try Fixture.commented()
        let paragraphs = document.sections[0].blocks
        paragraphs.forEach { document.append($0) }
        document.append(paragraphs[1])
        #expect(document.validate().errors.isEmpty)
        let package = try OPCPackage(data: document.data())
        let body = try #require(package.xmlPart(Fixture.main)?.root)
        func ids(_ name: String) -> [String] {
            var found: [String] = []
            func visit(_ element: SwiftOfficeCore.XMLElement) {
                if element.localName == name { found.append(element.attribute(localName: "id") ?? "") }
                element.elementChildren.forEach(visit)
            }
            visit(body)
            return found
        }
        for name in ["commentReference", "commentRangeStart", "commentRangeEnd"] {
            #expect(ids(name) == ["1", "2", "3", "4", "5", "6", "7"], "\(name)")
        }
        let comments = try #require(package.xmlPart("/word/comments.xml")?.root).elementChildren
        #expect(comments.map(\.textContent) == ["Parent", "Reply", "Done", "Parent", "Reply", "Done", "Reply"])
        let marks = comments.map { $0.elementChildren.last?.attribute(localName: "paraId") }
        #expect(Set(marks).count == 7 && !marks.contains(nil))
        let extended = try Fixture.entries(package, "commentsExtended")
        #expect(extended.map(\.first) == marks)
        // The last reply came without the comment that it answers.
        #expect(extended.map { $0[1] } == [nil, marks[0], nil, nil, marks[3], nil, nil])
        let durable = try #require(package.xmlPart("/word/commentsIds.xml")?.root).elementChildren
        #expect(durable.map { $0.attribute(localName: "paraId") }.contains(marks[3]))
        let numbers = durable.map { $0.attribute(localName: "durableId") }
        #expect(Set(numbers).count == durable.count)
        let extensible = try Fixture.entries(package, "commentsExtensible").map(\.first)
        #expect(Set(extensible).count == extensible.count && Set(extensible).isSubset(of: Set(numbers)))
        #expect(try WordDocument(data: package.serialize()).comments.count == 7)
    }

    @Test func aFurtherReferenceToACommentGetsACopyAndOneToAMissingCommentGoes() throws {
        let comment = WordComment(id: 1, author: "A", text: "Note")
        let marked = WordParagraph(content: [.text(WordRun("a", commentIDs: [1])), .commentReference(1), .commentReference(7)])
        let deleted = WordInlineRevision(type: .deletion, author: "A", content: [.commentReference(1)])
        let last = WordParagraph(content: [.text(WordRun("b", commentIDs: [1])), .commentReference(1), .revision(deleted)])
        let document = WordDocument(blocks: [.paragraph(marked), .paragraph(last)], comments: [comment])
        #expect(document.validate().issues.map(\.code) == ["DOCX_UNRESOLVED_COMMENT"])
        let read = try WordDocument(data: document.data())
        #expect(read.comments.map(\.plainText) == ["Note", "Note", "Note"] && Set(read.comments.map(\.id)).count == 3)
        let marks = read.paragraphs.compactMap { paragraph -> [Int]? in
            if case .text(let run)? = paragraph.content.first { run.commentIDs } else { nil }
        }
        #expect(marks == [[1], [read.comments[1].id]])
    }

    @Test func commentsFromJSONKeepTheirReplies() throws {
        var document = try Fixture.commented()
        let before = try Fixture.entries(OPCPackage(data: document.data()), "commentsExtended")
        document.comments = try JSONDecoder().decode([WordComment].self, from: JSONEncoder().encode(document.comments))
        document.append(.paragraph("x"))
        #expect(try Fixture.entries(OPCPackage(data: document.data()), "commentsExtended") == before)
    }

    // MARK: - Dates

    private static func dated(_ text: String) throws -> WordDocument {
        let body = "<w:p><w:ins w:id=\"1\" w:author=\"A\" w:date=\"\(text)\"><w:r><w:t>new</w:t></w:r></w:ins></w:p>"
        return try WordDocument(data: WordFixtures.package(document: WordFixtures.wrap(body)))
    }

    private static func savedDate(_ document: WordDocument) throws -> String? {
        try Fixture.body(document)[0].firstDescendant(localName: "ins")?.attribute(localName: "date")
    }

    @Test func midnightAtTheEndOfADayIsTheNextDay() throws {
        #expect(try Self.dated("2026-12-23T24:00:00Z").revisions[0].date == testDate("2026-12-24T00:00:00Z"))
        #expect(WordTimestamp("2026-12-23T24:00:01Z") == nil)
    }

    @Test func aDateCanBeRemovedEvenIfItCannotBeRead() throws {
        let text = "12026-12-23T10:00:00Z"
        var document = try Self.dated(text)
        document.append(.paragraph("x"))
        #expect(try document.revisions[0].date == nil && Self.savedDate(document) == text)
        for date in [nil, testDate("2026-01-02T03:04:05Z")] {
            document.updateParagraphs { paragraph in
                guard case .revision(var revision)? = paragraph.content.first else { return }
                revision.date = date
                paragraph.content[0] = .revision(revision)
            }
            #expect(try Self.savedDate(document) == date.map { _ in "2026-01-02T03:04:05Z" })
        }
        var comment = WordComment(id: 1, author: "A", text: "x")
        comment.timestamp = WordTimestamp(text)
        comment.date = nil
        #expect(comment.timestamp == nil)
    }

    @Test(arguments: [
        (0.625, "1970-01-01T00:00:00.625Z"), (-0.25, "1969-12-31T23:59:59.750Z"), (1.005, "1970-01-01T00:00:01.005Z"),
        (59.999_9, "1970-01-01T00:01:00Z"), (7, "1970-01-01T00:00:07Z")
    ])
    func datesKeepTheirMilliseconds(seconds: Double, text: String) throws {
        let date = Date(timeIntervalSince1970: seconds)
        var document = WordDocument(blocks: [.paragraph("x")], comments: [WordComment(id: 1, author: "A", text: "x")])
        document.comments[0].date = date
        #expect(document.comments[0].date == date && document.comments[0].timestamp?.text == text)
        let saved = try Self.reread(document).comments[0]
        #expect(saved.date == Date(timeIntervalSince1970: (seconds * 1_000).rounded() / 1_000))
        #expect(saved == document.comments[0])
    }

    // MARK: - Sections

    private static var stories: [(name: String, path: WritableKeyPath<WordSection, [WordBlock]?>)] {
        Array(zip(["header", "footer", "first header", "first footer", "even header", "even footer"], WordSection.headersAndFooters))
    }

    /// A section with a value for every property that differs from that of `WordSection()`.
    private static func full(_ name: String = "") -> WordSection {
        var section = WordSection(
            blocks: [.paragraph("body\(name)")],
            pageSetup: WordPageSetup(
                width: 500, height: 400, margins: WordMargins(top: 30, left: 31, bottom: 32, right: 33, header: 12, footer: 13, gutter: 14)
            ),
            breakType: .oddPage, hasDifferentFirstPage: true, columnCount: 3, columnSpacing: 20, pageNumberStart: 7,
            pageBorders: .box(WordBorder(style: .single, width: 1, color: "FF0000")), textDirection: .topToBottomRightToLeft,
            isRightToLeft: true
        )
        for (story, path) in stories { section[keyPath: path] = [.paragraph(story + name)] }
        return section
    }

    @Test func sectionsOfOtherFilesBringTheirHeadersAlong() throws {
        let first = try Self.reread(WordDocument(sections: [Self.full(" A")]))
        let second = try Self.reread(WordDocument(sections: [Self.full(" B")]))
        for var document in [first, WordDocument(sections: first.sections)] {
            document.sections += second.sections
            let saved = try Self.reread(document)
            for (index, name) in [" A", " B"].enumerated() {
                for (story, path) in Self.stories { #expect(saved.sections[index][keyPath: path] == [.paragraph(story + name)]) }
            }
        }
    }

    /// Copies one property of a section.
    private static let properties: [(name: String, copy: @Sendable (inout WordSection, WordSection) -> Void)] = [
        ("width", { $0.pageSetup.width = $1.pageSetup.width }), ("height", { $0.pageSetup.height = $1.pageSetup.height }),
        ("top", { $0.pageSetup.margins.top = $1.pageSetup.margins.top }),
        ("left", { $0.pageSetup.margins.left = $1.pageSetup.margins.left }),
        ("bottom", { $0.pageSetup.margins.bottom = $1.pageSetup.margins.bottom }),
        ("right", { $0.pageSetup.margins.right = $1.pageSetup.margins.right }),
        ("header distance", { $0.pageSetup.margins.header = $1.pageSetup.margins.header }),
        ("footer distance", { $0.pageSetup.margins.footer = $1.pageSetup.margins.footer }),
        ("gutter", { $0.pageSetup.margins.gutter = $1.pageSetup.margins.gutter }),
        ("break", { $0.breakType = $1.breakType }), ("first page", { $0.hasDifferentFirstPage = $1.hasDifferentFirstPage }),
        ("columns", { $0.columnCount = $1.columnCount }), ("column spacing", { $0.columnSpacing = $1.columnSpacing }),
        ("page number", { $0.pageNumberStart = $1.pageNumberStart }), ("borders", { $0.pageBorders = $1.pageBorders }),
        ("text direction", { $0.textDirection = $1.textDirection }), ("right to left", { $0.isRightToLeft = $1.isRightToLeft }),
        ("header", { $0.header = $1.header }), ("footer", { $0.footer = $1.footer }),
        ("first header", { $0.firstPageHeader = $1.firstPageHeader }), ("first footer", { $0.firstPageFooter = $1.firstPageFooter }),
        ("even header", { $0.evenPageHeader = $1.evenPageHeader }), ("even footer", { $0.evenPageFooter = $1.evenPageFooter })
    ]

    @Test("Every property of a section can be set and removed", arguments: properties.indices) func sectionProperty(index: Int) throws {
        let (name, copy) = Self.properties[index]
        let (full, plain) = (Self.full(), WordSection(blocks: [.paragraph("body")]))
        for (start, target) in [(full, plain), (plain, full)] {
            var document = try Self.reread(WordDocument(sections: [start]))
            #expect(document.sections == [start])
            copy(&document.sections[0], target)
            #expect(document.sections != [start], "\(name) has no effect")
            #expect(try Self.reread(document).sections == document.sections, "\(name)")
        }
    }

    @Test func removingAPageNumberStartKeepsTheNumberFormat() throws {
        let numbering = "<w:pgNumType w:fmt=\"lowerRoman\" w:start=\"3\" w:chapStyle=\"1\"/>"
        let xml = WordFixtures.wrap("<w:p>\(runXML("x"))</w:p><w:sectPr>\(numbering)</w:sectPr>")
        var document = try WordDocument(data: WordFixtures.package(document: xml))
        #expect(document.sections[0].pageNumberStart == 3)
        document.sections[0].pageNumberStart = nil
        let root = try #require(try OPCPackage(data: document.data()).xmlPart(Fixture.main)?.root)
        let saved = try #require(root.firstDescendant(localName: "pgNumType"))
        #expect(Set(saved.attributes.map(\.localName)) == ["fmt", "chapStyle"])
    }

    @Test func copiesOfATemplateRow() throws {
        let row = "<w:tr><w:tc><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>{{IT</w:t></w:r><w:r><w:t>EM}}</w:t></w:r></w:p></w:tc>"
            + "<w:tc><w:p>\(runXML("{{PRICE}} €"))</w:p></w:tc></w:tr>"
        var document = try Fixture.open("<w:tbl><w:tblPr/>\(row)</w:tbl><w:p/>")
        guard case .table(var table) = document.blocks[0] else { return }
        let template = table.rows[0]
        table.rows = [("Tea", "3"), ("Milk", "2")].map { item, price in
            var row = template
            #expect(row.replaceText(["{{ITEM}}": item, "{{PRICE}}": price]) == 2)
            return row
        }
        document.sections[0].blocks[0] = .table(table)
        let saved = try Self.reread(document)
        #expect(saved.plainText().contains("Tea\t3 €\nMilk\t2 €"))
        #expect(try String(decoding: OPCPackage(data: document.data()).partData(Fixture.main) ?? Data(), as: UTF8.self)
            .components(separatedBy: "<w:b/>").count == 3)
    }

    // MARK: - Styles

    private static func style(_ type: String, _ id: String, _ name: String, _ more: String) -> String {
        "<w:style w:type=\"\(type)\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>\(more)</w:style>"
    }

    private static func look(_ color: String) -> String { "<w:rPr><w:color w:val=\"\(color)\"/><w:sz w:val=\"40\"/></w:rPr>" }

    /// `prefix` stands for the main namespace, as some programs other than Word write it.
    private static func styled(_ styles: String, body: String, prefix: String = "w") throws -> WordDocument {
        func part(_ xml: String) -> String {
            guard prefix != "w" else { return xml }
            return ["<w:", "</w:", " w:"].reduce(xml) {
                $0.replacingOccurrences(of: $1, with: $1.replacingOccurrences(of: "w", with: prefix))
            }.replacingOccurrences(of: "xmlns:w=", with: "xmlns:\(prefix)=")
        }
        let normal = #"<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>"#
        return try WordDocument(data: WordFixtures.package(
            document: part(WordFixtures.wrap(body)), styles: part(WordFixtures.wrapStyles(normal + styles))
        ))
    }

    private static func richlyStyled(prefix: String = "w") throws -> WordDocument {
        let number = #"<w:numPr><w:numId w:val="7"/></w:numPr><w:keepNext/>"#
        let links = #"<w:basedOn w:val="Base"/><w:next w:val="Same"/><w:link w:val="OnlyChar"/>"#
        let edge = #"<w:tblPr><w:tblBorders><w:top w:val="double" w:sz="24" w:color="00AA00"/></w:tblBorders></w:tblPr>"#
        let styles = style("paragraph", "Base", "Base look", look("CC1100"))
            + style("paragraph", "Only", "Only look", "\(links)<w:pPr>\(number)</w:pPr>")
            + style("character", "OnlyChar", "Only look Char", #"<w:link w:val="Only"/>"# + look("118811"))
            + style("paragraph", "Same", "Same look", look("AA00AA")) + style("paragraph", "Clash", "Clash of source", look("AAAA00"))
            + style("table", "Grid", "Edge look", edge)
            + style("paragraph", "Framed", "Framed look", #"<w:pPr><w:framePr w:w="900" w:hAnchor="page" w:x="8000" w:y="1"/></w:pPr>"#)
        let paragraphs = ["Only", "Same", "Clash", "Framed"].map {
            #"<w:p><w:pPr><w:pStyle w:val="\#($0)"/></w:pPr><w:r><w:t>\#($0)</w:t></w:r></w:p>"#
        }
        let run = #"<w:p><w:r><w:rPr><w:rStyle w:val="OnlyChar"/></w:rPr><w:t>run</w:t></w:r></w:p>"#
        let table = #"<w:tbl><w:tblPr><w:tblStyle w:val="Grid"/></w:tblPr><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl><w:p/>"#
        return try styled(styles, body: paragraphs.joined() + run + table, prefix: prefix)
    }

    @Test("Styles come along with content", arguments: ["w", "ns0"]) func stylesComeAlong(prefix: String) throws {
        let source = try Self.richlyStyled(prefix: prefix)
        let host = try Self.styled(
            Self.style("paragraph", "HostSame", "same LOOK", Self.look("0000AA")) + Self.style("character", "Only", "Only look", "")
                + Self.style("paragraph", "Clash", "Clash of host", Self.look("123456")),
            body: ""
        )
        let kept = ["Only look", "Same look", "Clash of source", "Framed look", "Only look Char", "Edge look"]
        let joined = ["Only look 2", "same LOOK", "Clash of source", "Framed look", "Only look Char", "Edge look"]
        for (start, expected) in [(WordDocument(blocks: []), kept), (host, joined)] {
            var document = start
            document.append(contentsOf: source.blocks)
            let data = try document.data()
            let package = try OPCPackage(data: data)
            let styles = try #require(try package.xmlPart("/word/styles.xml")?.root).children(localName: "style")
            let ids = styles.compactMap { $0.attribute(localName: "styleId") }
            #expect(Set(ids).count == styles.count && styles.filter { $0.attribute(localName: "default") != nil }.count == 1)
            func values(_ element: Fixture.Element, _ names: [String]) -> [String] {
                names.compactMap { element.firstDescendant(localName: $0)?.attribute(localName: "val") }
            }
            #expect(styles.flatMap { values($0, ["basedOn", "next", "link"]) }.allSatisfy(ids.contains))
            #expect(!styles.contains { $0.firstDescendant(localName: "numPr") != nil })
            let body = try #require(try package.xmlPart(Fixture.main)?.root.firstChild(localName: "body"))
            let used = body.elementChildren.flatMap { values($0, ["pStyle", "rStyle", "tblStyle"]) }
            let names = used.map { id in
                styles.first { $0.attribute(localName: "styleId") == id }.map { values($0, ["name"]) } ?? ["nothing"]
            }
            #expect(names.flatMap { $0 } == expected)
            // Pages show the same before and after saving.
            let pages = try [document, WordDocument(data: data)].map { try $0.pages().page(at: 0).export(.svg) }
            #expect(pages[0] == pages[1])
            #expect(String(decoding: pages[0], as: UTF8.self).contains("AAAA00"))
            // Saving again adds nothing.
            let again = try WordDocument(data: data)
            #expect(try #require(try OPCPackage(data: again.data()).xmlPart("/word/styles.xml")?.root).elementChildren.count
                == #require(try package.xmlPart("/word/styles.xml")?.root).elementChildren.count)
        }
    }

    @Test func aStyleSetInCodeIsTheOneOfThisDocumentFirst() throws {
        let source = try Self.richlyStyled()
        var document = try Self.styled(
            Self.style("paragraph", "Same", "Mine", Self.look("0000AA")) + Self.style("character", "OnlyChar", "Mine too", ""), body: ""
        )
        document.append(contentsOf: source.blocks)
        try Fixture.edit(&document.sections[0].blocks, at: 0) { $0.style = .custom("Same") }
        try Fixture.edit(&document.sections[0].blocks, at: 1) { $0.style = .custom("Base") }
        try Fixture.edit(&document.sections[0].blocks, at: 2) { $0.style = .custom("Nowhere") }
        #expect(try Self.reread(document).paragraphs.prefix(3).map(\.style) == [.custom("Same"), .custom("Base"), .normal])
        #expect(document.validate().issues.map(\.code) == ["DOCX_UNKNOWN_STYLE"])
        // JSON has no styles.
        let plain = try JSONDecoder().decode(WordDocument.self, from: JSONEncoder().encode(document))
        #expect(plain.validate().issues.map(\.code) == Array(repeating: "DOCX_UNKNOWN_STYLE", count: 5))
    }

    @Test func manyStylesInOneChain() throws {
        let styles = (0..<20_000).map { Self.style("paragraph", "S\($0)", "s \($0)", "<w:basedOn w:val=\"S\(($0 + 1) % 20_000)\"/>") }
        let source = try Self.styled(styles.joined(), body: #"<w:p><w:pPr><w:pStyle w:val="S5"/></w:pPr></w:p>"#)
        let saved = try Self.reread(WordDocument(blocks: source.blocks))
        #expect(saved.paragraphs[0].style == .custom("S5"))
    }

    @Test func evenAndOddHeadersCanBeTurnedOff() throws {
        var document = try Self.reread(WordDocument(sections: [Self.full()], hasDifferentEvenPages: true))
        #expect(document.hasDifferentEvenPages)
        document.hasDifferentEvenPages = false
        #expect(try !Self.reread(document).hasDifferentEvenPages)
    }
}

// MARK: - Tables and Content Controls

extension WordCombiningTests {
    private static func savedPart(_ document: WordDocument) throws -> String {
        String(decoding: try #require(OPCPackage(data: document.data()).partData("/word/document.xml")), as: UTF8.self)
    }

    @Test func aCopiedTableKeepsItsGridStyleAndSettings() throws {
        let look = "<w:tblLook w:val=\"0620\" w:firstRow=\"1\" w:lastRow=\"0\" w:noHBand=\"1\"/>"
        let table = "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/><w:tblW w:w=\"5000\" w:type=\"pct\"/>\(look)"
            + "<w:tblPrChange w:id=\"9\" w:author=\"A\"><w:tblPr/></w:tblPrChange></w:tblPr>"
            + "<w:tblGrid><w:gridCol w:w=\"4000\"/></w:tblGrid>"
            + "<w:tr><w:trPr><w:ins w:id=\"7\" w:author=\"A\"/><w:gridAfter w:val=\"0\"/></w:trPr>"
            + "<w:tc><w:tcPr><w:tcW w:w=\"4000\" w:type=\"dxa\"/><w:noWrap/></w:tcPr><w:p/></w:tc></w:tr></w:tbl><w:p/>"
        let borders = "<w:tblPr><w:tblBorders><w:top w:val=\"double\" w:sz=\"8\"/></w:tblBorders></w:tblPr>"
        let source = try Self.styled(Self.style("table", "TableGrid", "Table Grid", borders), body: table)
        let host = try Self.styled(Self.style("paragraph", "Own", "Own", ""), body: "<w:p/>")
        for var document in [WordDocument(blocks: []), host] {
            document.append(contentsOf: source.blocks)
            let xml = try Self.savedPart(document)
            #expect(xml.contains("<w:tblStyle w:val=\"TableGrid\"/>") && !xml.contains("tblBorders"))
            #expect(xml.contains(look) && xml.contains("w:w=\"5000\" w:type=\"pct\"") && xml.contains("<w:noWrap/>"))
            #expect(!xml.contains("w:author"))
            let styles = String(decoding: try #require(OPCPackage(data: document.data()).partData("/word/styles.xml")), as: UTF8.self)
            #expect(styles.contains("w:val=\"double\""))
        }
        // Without a style, a table has no lines.
        let plain = try Self.styled("", body: "<w:tbl><w:tblPr/><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl><w:p/>")
        let saved = try Self.reread(WordDocument(blocks: plain.blocks))
        guard case .table(let copy) = saved.blocks[0] else { throw OfficeError.invalidArgument("No table") }
        #expect(!copy.hasBorders)
    }

    @Test func aCopiedContentControlKeepsItsSettings() throws {
        func control(_ properties: String, _ content: String) -> String {
            "<w:sdt><w:sdtPr>\(properties)</w:sdtPr><w:sdtContent>\(content)</w:sdtContent></w:sdt>"
        }
        let word = "xmlns:w15=\"http://schemas.microsoft.com/office/word/2012/wordml\" xmlns:my=\"urn:mine\""
        let list = "<w:comboBox><w:listItem w:displayText=\"Shown\" w:value=\"stored\"/></w:comboBox>"
        let combo = "<w:rPr><w:rStyle w:val=\"Hint\"/></w:rPr><w:id w:val=\"11\"/><w:lock w:val=\"sdtLocked\"/>"
            + "<w:placeholder><w:docPart w:val=\"Part\"/></w:placeholder><w:showingPlcHdr/>"
            + "<w:dataBinding w:xpath=\"/a\" w:storeItemID=\"{1}\"/>\(list)<w15:color \(word) w:val=\"FF0000\"/><my:own \(word)/>"
        let date = "<w:date w:fullDate=\"2026-01-02T00:00:00Z\"><w:dateFormat w:val=\"d.M.yyyy\"/><w:lid w:val=\"de-DE\"/></w:date>"
        let cell = control("<w:id w:val=\"12\"/><w:group/>", "<w:tc><w:p/></w:tc>")
        let body = control(combo, "<w:p><w:r><w:t>Choose</w:t></w:r></w:p>")
            + "<w:p>\(control(date, "<w:r><w:t>2.1.2026</w:t></w:r>"))</w:p><w:tbl><w:tblPr/><w:tr>\(cell)</w:tr></w:tbl><w:p/>"
        let source = try Self.styled(Self.style("character", "Hint", "Hint", ""), body: body)
        let document = WordDocument(blocks: source.blocks), xml = try Self.savedPart(document)
        let settings = ["w:val=\"11\"", "w:val=\"12\"", "sdtLocked", "<w:showingPlcHdr/>", list, date]
        for kept in settings + ["w15:color", "<w:group/>", "\"Hint\""] {
            #expect(xml.contains(kept), "\(kept)")
        }
        // The data and the building block stay in the other document.
        for dropped in ["dataBinding", "placeholder", "my:own"] { #expect(!xml.contains("<\(dropped)") && !xml.contains(":\(dropped)")) }
        // A control without a number gets one.
        let copies = try Self.reread(document).contentControls
        #expect(copies.map(\.kind) == source.contentControls.map(\.kind) && copies.allSatisfy { $0.id != 0 })
    }

    /// A part with a prefix that it does not declare is not XML, and Word refuses the file.
    @Test func copiedMarkupDeclaresItsPrefixes() throws {
        let extensions = "xmlns:wp14=\"http://schemas.microsoft.com/office/word/2010/wordprocessingDrawing\" xmlns:my=\"urn:mine\""
        let shape = "<w:p><w:r><w:pict><v:shape wp14:kind=\"12\" my:note=\"x\"><my:own/></v:shape></w:pict></w:r></w:p>"
        let xml = WordFixtures.wrap(shape).replacingOccurrences(
            of: "<w:document ", with: "<w:document xmlns:v=\"urn:schemas-microsoft-com:vml\" \(extensions) "
        )
        let source = try WordDocument(data: WordFixtures.package(document: xml))
        let copy = try Self.savedPart(WordDocument(blocks: source.blocks))
        #expect(copy.contains("wp14:kind=\"12\"") && copy.contains("xmlns:wp14=") && copy.contains("mc:Ignorable=\"wp14\""))
        #expect(!copy.contains("my:"))
        // At home, everything stays.
        var document = source
        document.append(.paragraph("Appended"))
        let own = try Self.savedPart(document)
        #expect(own.contains("<my:own/>") && own.contains("xmlns:my=\"urn:mine\""))
    }
}
