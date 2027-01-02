import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

/// Comments, their authors and section IDs when other parts of a deck change.
@Suite("Slide comments")
struct SlideCommentTests {
    private static let authorsPath = "/ppt/commentAuthors.xml"

    private static func note(_ author: String, _ text: String) -> SlideComment {
        SlideComment(author: author, initials: String(author.prefix(1)), text: text)
    }

    /// Three slides, two with a comment. The first comment has content that the model does not know, as a reply does.
    private func deckData(_ edit: (inout OPCPackage) throws -> Void = { _ in }) throws -> Data {
        var deck = Presentation(slides: ["One", "Two", "Three"].map { Slide(title: $0) })
        deck.slides[0].comments = [Self.note("Ann", "first")]
        deck.slides[1].comments = [Self.note("Ben", "second")]
        deck.sections = [
            Presentation.Section(name: "Intro", slideIDs: [deck.slides[0].id]),
            Presentation.Section(name: "Rest", slideIDs: [deck.slides[1].id, deck.slides[2].id])
        ]
        var package = try OPCPackage(data: deck.data())
        try replace("</p:cm>", with: "<p:extLst><p:ext uri=\"{REPLY}\"/></p:extLst></p:cm>", in: "/ppt/comments/comment1.xml", &package)
        try edit(&package)
        return try package.serialize()
    }

    private func replace(_ old: String, with new: String, in path: String, _ package: inout OPCPackage) throws {
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        try #require(xml.contains(old))
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: old, with: new).utf8))
    }

    /// Text and author of each slide's comments, after checking that the numbers in the file are unique and declared.
    private func comments(in data: Data) throws -> [[String]] {
        let package = try OPCPackage(data: data)
        let authors = try package.xmlPart(Self.authorsPath)?.root.elementChildren.compactMap { $0[attribute: "id"] } ?? []
        #expect(Set(authors).count == authors.count)
        var numbers: [String] = []
        for path in package.partPaths where path.lowercased().hasPrefix("/ppt/comments/comment") {
            for comment in try #require(try package.xmlPart(path)).root.children(localName: "cm") {
                let author = comment[attribute: "authorId"] ?? ""
                #expect(authors.contains(author))
                numbers.append("\(author)/\(comment[attribute: "idx"] ?? "")")
            }
        }
        #expect(Set(numbers).count == numbers.count, "\(numbers)")
        return try Presentation(data: data).slides.map { $0.comments.map { "\($0.author): \($0.text)" } }
    }

    private func sectionIDs(_ data: Data) throws -> [String] {
        let xml = String(decoding: try #require(OPCPackage(data: data).partData("/ppt/presentation.xml")), as: UTF8.self)
        return xml.components(separatedBy: "<p14:section ").dropFirst().compactMap { part in
            part.components(separatedBy: " id=\"").dropFirst().first?.components(separatedBy: "\"").first
        }
    }

    @Test func addingASlideKeepsCommentPartsAuthorsAndSectionIDs() throws {
        let source = try deckData()
        var deck = try Presentation(data: source)
        deck.slides.insert(Slide(title: "New"), at: 0)
        let saved = try deck.data()
        let before = try OPCPackage(data: source), after = try OPCPackage(data: saved)
        for path in ["/ppt/comments/comment1.xml", "/ppt/comments/comment2.xml", Self.authorsPath] {
            #expect(after.partData(path) == before.partData(path), "\(path)")
        }
        #expect(try sectionIDs(saved) == sectionIDs(source))
        #expect(try comments(in: saved) == [[], ["Ann: first"], ["Ben: second"], []])
    }

    @Test func commentingOnOneSlideLeavesTheOthersAlone() throws {
        let source = try deckData()
        var deck = try Presentation(data: source)
        deck.slides[1].comments.append(Self.note("Cat", "third"))
        deck.slides[2].comments = [Self.note("Ann", "fourth")]
        let saved = try deck.data()
        let path = "/ppt/comments/comment1.xml"
        #expect(try OPCPackage(data: saved).partData(path) == OPCPackage(data: source).partData(path))
        #expect(try comments(in: saved) == [["Ann: first"], ["Ben: second", "Cat: third"], ["Ann: fourth"]])
    }

    @Test func removingAPersonsCommentsRemovesTheirName() throws {
        var deck = try Presentation(data: deckData())
        deck.slides[1].comments = []
        let authors = try #require(OPCPackage(data: deck.data()).partData(Self.authorsPath))
        #expect(!String(decoding: authors, as: UTF8.self).contains("Ben"))
        deck.slides.remove(at: 0)
        #expect(try OPCPackage(data: deck.data()).partData(Self.authorsPath) == nil)
    }

    @Test func aCopiedSlideLeavesTheThreadWithTheOriginal() throws {
        var deck = try Presentation(data: deckData())
        let original = deck.slides[0].id
        var copy = deck.slides[0]
        copy.id = SlideID("copy")
        deck.slides.insert(copy, at: 0)
        let saved = try deck.data()
        #expect(try comments(in: saved) == [["Ann: first"], ["Ann: first"], ["Ben: second"], []])
        let package = try OPCPackage(data: saved)
        let holders = try Presentation(data: saved).slides.filter { slide in
            let path = try #require(slide.sourcePartPath)
            return package.relationships(for: path).contains { $0.target.hasSuffix("comment1.xml") }
        }
        #expect(holders.count == 1)
        #expect(original != SlideID("copy") && holders.first?.sourcePartPath == "/ppt/slides/slide2.xml")
    }

    @Test func aDuplicateWithoutCommentsHasNone() throws {
        var deck = try Presentation(data: deckData())
        deck.slides.remove(at: 0)
        deck.append(deck.slides[0])
        deck.slides[2].comments = []
        #expect(try comments(in: deck.data()) == [["Ben: second"], [], []])
    }

    @Test func keptPartsAreNotOverwrittenWhateverTheirNames() throws {
        let source = try deckData { package in
            let bytes = try #require(package.partData("/ppt/comments/comment1.xml"))
            package.removePart("/ppt/comments/comment1.xml")
            package.setBinaryPart(
                "/ppt/comments/Comment3.xml",
                contentType: "application/vnd.openxmlformats-officedocument.presentationml.comments+xml", data: bytes
            )
            for index in package.relationshipsByPart["/ppt/slides/slide1.xml"]?.indices ?? 0..<0 {
                let target = package.relationshipsByPart["/ppt/slides/slide1.xml"]?[index].target ?? ""
                package.relationshipsByPart["/ppt/slides/slide1.xml"]?[index].target = target
                    .replacingOccurrences(of: "comment1.xml", with: "Comment3.xml")
            }
        }
        var deck = try Presentation(data: source)
        deck.slides[1].comments.append(Self.note("Ben", "more"))
        deck.slides[2].comments = [Self.note("Ann", "last")]
        #expect(try comments(in: deck.data()) == [["Ann: first"], ["Ben: second", "Ben: more"], ["Ann: last"]])
    }

    /// Two people with one name, numbers at the end of their range, and a wrong or missing `lastIdx`.
    @Test(arguments: ["1", "4294967295", "2147483647"], ["0", "1", "4294967295"])
    func numbersStayUnique(otherID: String, lastIndex: String) throws {
        let source = try deckData { package in
            try replace("name=\"Ben\" initials=\"B\"", with: "name=\"Ann\" initials=\"A\"", in: Self.authorsPath, &package)
            try replace("id=\"1\"", with: "id=\"\(otherID)\"", in: Self.authorsPath, &package)
            try replace("lastIdx=\"1\"", with: "lastIdx=\"\(lastIndex)\"", in: Self.authorsPath, &package)
            try replace("authorId=\"1\"", with: "authorId=\"\(otherID)\"", in: "/ppt/comments/comment2.xml", &package)
        }
        var deck = try Presentation(data: source)
        deck.slides[1].comments[0].text = "edited"
        deck.slides[2].comments = [Self.note("Cat", "x"), Self.note("Cat", "y"), Self.note("Ann", "z")]
        let saved = try deck.data()
        #expect(try comments(in: saved) == [["Ann: first"], ["Ann: edited"], ["Cat: x", "Cat: y", "Ann: z"]])
        let edited = try Presentation(data: saved).slides[1].comments[0].source
        #expect(edited?.authorID == UInt32(otherID))
        let listed = try #require(try OPCPackage(data: saved).xmlPart(Self.authorsPath)).root.elementChildren
        for comment in try Presentation(data: saved).slides.flatMap(\.comments) {
            let author = try #require(listed.first { $0[attribute: "id"] == comment.source.map { String($0.authorID) } })
            #expect(try #require(author[attribute: "lastIdx"].flatMap(UInt32.init)) >= #require(comment.source).index)
        }
    }

    @Test(arguments: [true, false])
    func sectionIDsStayUnique(renames: Bool) throws {
        var deck = try Presentation(data: deckData())
        if renames {
            deck.sections[0].name = "Rest"
        } else {
            deck.sections.insert(Presentation.Section(name: "New", slideIDs: []), at: 0)
        }
        let ids = try sectionIDs(deck.data())
        #expect(ids.count == deck.sections.count && Set(ids).count == ids.count)
    }

    @Test func aNewCommentDoesNotTakeTheIDOfARemovedPersonWithTheSameName() throws {
        let source = try deckData { package in
            try replace("name=\"Ben\" initials=\"B\"", with: "name=\"Ann\" initials=\"A\"", in: Self.authorsPath, &package)
        }
        var deck = try Presentation(data: source)
        let removed = try #require(deck.slides[0].comments[0].source?.authorID)
        deck.slides[0].comments = []
        deck.slides[2].comments = [Self.note("Ann", "new")]
        let saved = try deck.data()
        #expect(try comments(in: saved) == [[], ["Ann: second"], ["Ann: new"]])
        let authors = try #require(try OPCPackage(data: saved).xmlPart(Self.authorsPath)).root.elementChildren
        #expect(!authors.contains { $0[attribute: "id"] == String(removed) })
    }

    @Test func undeclaredAuthorsAreDeclaredOnlyWhenTheListIsWritten() throws {
        let source = try deckData { package in
            package.removePart(Self.authorsPath)
            package.relationshipsByPart["/ppt/presentation.xml"]?.removeAll { $0.type.hasSuffix("/commentAuthors") }
        }
        var deck = try Presentation(data: source)
        #expect(try OPCPackage(data: deck.data()).partData(Self.authorsPath) == nil)
        deck.slides[2].comments = [Self.note("Cat", "x")]
        #expect(try comments(in: deck.data()) == [[": first"], [": second"], ["Cat: x"]])
    }

    @Test(arguments: [true, false]) func copiedClassicRepliesReferToTheirOwnParent(merge: Bool) throws {
        let path = "/ppt/comments/comment1.xml"
        let source = try deckData { package in
            let reply = """
            <p:cm authorId="1" idx="2"><p:pos x="0" y="0"/><p:text>reply</p:text><p:extLst><p:ext uri="{REPLY}">
            <p15:threadingInfo xmlns:p15="http://schemas.microsoft.com/office/powerpoint/2012/main">
            <p15:parentCm authorId="0" idx="1"/></p15:threadingInfo></p:ext></p:extLst></p:cm></p:cmLst>
            """
            try replace("</p:cmLst>", with: reply, in: path, &package)
        }
        var deck = try Presentation(data: source)
        if merge { deck.appendSlides(of: deck) } else { deck.append(deck.slides[0]) }
        let saved = try deck.data()
        _ = try comments(in: saved)
        let package = try OPCPackage(data: saved)
        #expect(try package.partData(path) == OPCPackage(data: source).partData(path))
        var found = 0
        for part in package.partPaths where part.hasPrefix("/ppt/comments/") {
            let nodes = try #require(try package.xmlPart(part)).root.children(localName: "cm")
            guard nodes.count == 2 else { continue }
            let info = nodes[1].firstChild(localName: "extLst")?.firstChild(localName: "ext")?.firstChild(localName: "threadingInfo")
            let parent = try #require(info?.firstChild(localName: "parentCm"))
            #expect(parent[attribute: "authorId"] == nodes[0][attribute: "authorId"])
            #expect(parent[attribute: "idx"] == nodes[0][attribute: "idx"])
            found += 1
        }
        #expect(found == 2)
    }

    // MARK: Modern comments

    private func checkThreadIDs(_ data: Data) throws {
        let package = try OPCPackage(data: data)
        let pres = try #require(try package.xmlPart("/ppt/presentation.xml"))
        let slides = try #require(pres.root.firstChild(localName: "sldIdLst")).elementChildren
        var ids = Set<String>()
        for (index, slide) in slides.enumerated() {
            let path = "/ppt/slides/slide\(index + 1).xml"
            let link = try #require(package.relationships(for: path).first(where: ModernComments.isThread))
            let part = OPCPackage.resolveTarget(link.target, relativeTo: path)
            let comment = try #require(try package.xmlPart(part)?.root.firstChild(localName: "cm"))
            let marker = comment.firstChild(localName: "deMkLst")?.firstChild(localName: "sldMk")
            #expect(marker?[attribute: "sldId"] == slide[attribute: "id"])
            let reply = try #require(comment.firstChild(localName: "replyLst")?.firstChild(localName: "reply"))
            #expect(reply[attribute: "authorId"] == comment[attribute: "authorId"])
            ids.insert(try #require(comment[attribute: "id"]))
            ids.insert(try #require(reply[attribute: "id"]))
        }
        #expect(ids.count == 4)
    }

    /// One slide with a thread, as PowerPoint 2021 and later write it.
    private static func threadedDeck(
        text: String, author: String, id: String = "{A}", part: String = "/ppt/comments/modernComment_100_1.xml"
    ) throws -> Data {
        let office = "http://schemas.microsoft.com/office"
        let ns = "xmlns:p188=\"\(office)/powerpoint/2018/8/main\" xmlns:r=\"\(OPCNamespaces.relationships)\""
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: text)]).data())
        func add(_ path: String, _ kind: String, _ xml: String) {
            package.setBinaryPart(path, contentType: "application/vnd.ms-powerpoint.\(kind)+xml", data: Data(xml.utf8))
        }
        add(part, "comments", """
        <p188:cmLst \(ns)><p188:cm id="{1}" authorId="\(id)"><p188:deMkLst><p188:sldMk sldId="256"/></p188:deMkLst>\
        <p188:replyLst><p188:reply id="{2}" authorId="\(id)"/></p188:replyLst>\
        <p188:txBody>\(text)</p188:txBody></p188:cm></p188:cmLst>
        """)
        add("/ppt/authors.xml", "authors", "<p188:authorLst \(ns)><p188:author id=\"\(id)\" name=\"\(author)\"/></p188:authorLst>")
        let slide = "/ppt/slides/slide1.xml"
        package.addRelationship(
            from: slide, type: "\(office)/2018/10/relationships/comments", target: OPCPackage.relativeTarget(to: part, from: slide),
            preferredId: "rIdThread"
        )
        package.addRelationship(
            from: "/ppt/presentation.xml", type: "\(office)/2018/10/relationships/authors", target: "authors.xml"
        )
        let link = "<p:extLst><p:ext uri=\"{6950BFC3-D8DA-4A85-94F7-54DA5524770B}\"><p188:commentRel \(ns) r:id=\"rIdThread\"/>"
            + "</p:ext></p:extLst>"
        let xml = String(decoding: try #require(package.partData(slide)), as: UTF8.self)
        package.setBinaryPart(slide, data: Data(xml.replacingOccurrences(of: "</p:sld>", with: link + "</p:sld>").utf8))
        return try package.serialize()
    }

    /// For each slide `author: text` of its thread, found through the link in the slide, or `nil`.
    private func threads(in data: Data) throws -> [String?] {
        let package = try OPCPackage(data: data)
        let authors = try package.xmlPart("/ppt/authors.xml")?.root.elementChildren ?? []
        return try Presentation(data: data).slides.map { slide in
            let path = try #require(slide.sourcePartPath)
            let relationships = package.relationships(for: path).filter(ModernComments.isThread)
            let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            guard let link = relationships.first else {
                #expect(!xml.contains("commentRel"))
                return nil
            }
            #expect(relationships.count == 1 && xml.contains("commentRel") && xml.contains("r:id=\"\(link.id)\""))
            let part = OPCPackage.resolveTarget(link.target, relativeTo: path)
            #expect(package.overrideContentTypes[part] == ModernComments.contentType)
            let comment = try #require(try package.xmlPart(part)).root.elementChildren.first
            let author = authors.first { $0[attribute: "id"] == comment?[attribute: "authorId"] }
            return "\(author?[attribute: "name"] ?? "?"): \(comment?.textContent ?? "")"
        }
    }

    @Test func modernCommentsStayAsTheyAre() throws {
        let source = try Self.threadedDeck(text: "one", author: "Ann")
        var deck = try Presentation(data: source)
        #expect(deck.slides[0].comments.isEmpty)
        deck.slides[0].title = "Changed"
        deck.slides[0].comments = [Self.note("Ben", "classic")]
        deck.slides.insert(Slide(title: "New"), at: 0)
        let saved = try deck.data()
        #expect(try threads(in: saved) == [nil, "Ann: one"])
        #expect(try comments(in: saved) == [[], ["Ben: classic"]])
        for path in ["/ppt/comments/modernComment_100_1.xml", "/ppt/authors.xml"] {
            #expect(try OPCPackage(data: saved).partData(path) == OPCPackage(data: source).partData(path))
        }
        deck.slides.remove(at: 1)
        #expect(try OPCPackage(data: deck.data()).partPaths.allSatisfy { !$0.contains("omment") && !$0.contains("authors") })
    }

    @Test("A thread stays even if the file does not name its content type")
    func threadWithoutContentType() throws {
        var package = try OPCPackage(data: Self.threadedDeck(text: "one", author: "Ann"))
        package.overrideContentTypes["/ppt/comments/modernComment_100_1.xml"] = nil
        #expect(try threads(in: Presentation(data: package.serialize()).data()) == ["Ann: one"])
    }

    @Test(arguments: [true, false])
    func copiesKeepIndependentThreads(byValue: Bool) throws {
        var deck = try Presentation(data: Self.threadedDeck(text: "one", author: "Ann"))
        if byValue {
            var copy = deck.slides[0]
            copy.id = SlideID("copy")
            deck.slides.insert(copy, at: 0)
        } else {
            deck.append(deck.slides[0])
        }
        deck.slides[byValue ? 0 : 1].comments = [Self.note("Ben", "classic")]
        let saved = try deck.data()
        #expect(try threads(in: saved) == ["Ann: one", "Ann: one"])
        try checkThreadIDs(saved)
    }

    /// Equal part names, equal author IDs, a different name, and a deck without threads on either side.
    @Test(arguments: [("Ann", "{A}", "modernComment_100_1"), ("Ben", "{A}", "modernComment_100_1"), ("Ben", "{B}", "Comment1")])
    func mergingKeepsEveryThreadWithItsAuthor(author: String, id: String, name: String) throws {
        let first = try Presentation(data: Self.threadedDeck(text: "one", author: "Ann"))
        let second = try Presentation(data: Self.threadedDeck(text: "two", author: author, id: id, part: "/ppt/comments/\(name).xml"))
        var both = first
        both.appendSlides(of: second)
        #expect(try threads(in: both.data()) == ["Ann: one", "\(author): two"])
        try checkThreadIDs(both.data())

        var mixed = try Presentation(data: deckData())
        mixed.appendSlides(of: second)
        let saved = try mixed.data()
        #expect(try threads(in: saved) == [nil, nil, nil, "\(author): two"])
        #expect(try Presentation(data: saved).slides.map { $0.comments.map(\.text) } == [["first"], ["second"], [], []])

        mixed.slides[2].comments = [Self.note("Cat", "x"), Self.note("Cat", "y")]
        mixed.appendSlides(of: try Presentation(
            data: Self.threadedDeck(text: "three", author: "Dan", id: "{D}", part: "/ppt/comments/\(name.lowercased()).xml")
        ))
        let three = try Presentation(data: mixed.data()).data()
        #expect(try threads(in: three) == [nil, nil, nil, "\(author): two", "Dan: three"])
        #expect(try Presentation(data: three).slides.map { $0.comments.map(\.text) } == [["first"], ["second"], ["x", "y"], [], []])

        var reversed = second
        reversed.appendSlides(of: try Presentation(data: deckData()))
        #expect(try threads(in: reversed.data()) == ["\(author): two", nil, nil, nil])
    }
}
