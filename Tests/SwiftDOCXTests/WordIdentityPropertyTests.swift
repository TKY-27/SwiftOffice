import Foundation
import Testing
@testable import SwiftDOCX

// MARK: - Random edits

private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(max(bound, 1)))
    }
}

extension Array {
    /// Up to three neighbours.
    fileprivate func shuffledPart(_ random: inout Random) -> ArraySlice<Element> {
        self[random.next(count)...].prefix(1 + random.next(3))
    }
}

extension WordIdentityTests {

    /// Everything that has an identity, each tracked change by an author of its own whose name begins with `prefix`.
    private static func everything(prefix: String = "T") throws -> WordDocument {
        func change(_ kind: String, _ id: Int, _ properties: String) -> String {
            "<w:\(kind)Change w:id=\"\(id)\" w:author=\"\(prefix)\(id)\"><w:\(kind)>\(properties)</w:\(kind)></w:\(kind)Change>"
        }
        func box(_ id: Int, _ content: String, _ fill: String = "") -> String {
            """
            <w:r><mc:AlternateContent><mc:Choice Requires="wps"><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/>\
            <wp:docPr id="\(id)" name="Box"/><a:graphic><a:graphicData uri="u"><wps:wsp><wps:cNvPr id="\(id + 1)" name="Box"/>\
            <wps:cNvSpPr/><wps:spPr>\(fill)</wps:spPr><wps:txbx><w:txbxContent>\(content)</w:txbxContent></wps:txbx><wps:bodyPr/></wps:wsp>\
            </a:graphicData></a:graphic></wp:inline></w:drawing></mc:Choice><mc:Fallback/></mc:AlternateContent></w:r>
            """
        }
        func paragraph(_ id: Int, _ content: String, _ properties: String = "") -> String {
            "<w:p w14:paraId=\"0D0000\(10 + id)\"><w:pPr>\(properties)</w:pPr>\(content)</w:p>"
        }
        func comment(_ id: Int, _ content: String) -> String {
            """
            <w:commentRangeStart w:id="\(id)"/>\(content)<w:commentRangeEnd w:id="\(id)"/><w:r><w:commentReference w:id="\(id)"/></w:r>
            """
        }
        let vector = """
        <w:r><w:pict><v:shape xmlns:v="urn:schemas-microsoft-com:vml" id="_x0000_s1026" style="width:9pt"><v:fill/></v:shape></w:pict></w:r>
        """
        let group = """
        <w:r><w:drawing><wp:inline><wp:docPr id="21" name="G"/><a:graphic><a:graphicData uri="u"><wpg:wgp/></a:graphicData></a:graphic>\
        </wp:inline></w:drawing></w:r>
        """
        let control = """
        <w:sdt><w:sdtPr><w:id w:val="71"/><w:lock w:val="sdtLocked"/></w:sdtPr><w:sdtContent>\(runXML("control"))</w:sdtContent></w:sdt>
        """
        let formatted = "<w:r><w:rPr><w:b/>\(change("rPr", 1, "<w:i/>"))</w:rPr><w:t>Twin</w:t></w:r>"
        let twin = "<w:r><w:rPr><w:b/></w:rPr><w:t>Twin</w:t></w:r>"
        let note = "<w:r><w:footnoteReference w:id=\"1\"/></w:r>"
        let fill = "<a:blipFill><a:blip r:embed=\"rIdImg\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>"
        let body = [
            paragraph(0, comment(1, runXML("alpha")) + pictureXML(11) + runXML("omega")),
            paragraph(1, formatted + twin + "<w:bookmarkStart w:id=\"31\" w:name=\"In\"/>\(runXML("marked"))<w:bookmarkEnd w:id=\"31\"/>"),
            paragraph(2, box(13, paragraph(20, runXML("boxed"), change("pPr", 2, "")))),
            paragraph(3, "<w:bookmarkStart w:id=\"32\" w:name=\"Over\"/>\(Fixture.fieldStart("INCLUDETEXT a"))\(runXML("first"))"),
            paragraph(4, runXML("second"), "<w:rPr><w:ins w:id=\"3\" w:author=\"\(prefix)3\"/></w:rPr>"),
            paragraph(5, "\(runXML("third"))\(Fixture.fieldChar("end"))<w:bookmarkEnd w:id=\"32\"/>"),
            paragraph(6, "<w:ins w:id=\"4\" w:author=\"\(prefix)4\">\(runXML("inserted"))</w:ins>" + comment(2, runXML("reply")) + control),
            paragraph(7, "<w:del w:id=\"5\" w:author=\"\(prefix)5\"><w:r><w:delText>deleted</w:delText></w:r></w:del>" + vector + group),
            "<w:sdt><w:sdtPr><w:id w:val=\"72\"/></w:sdtPr><w:sdtContent>",
            paragraph(8, runXML("held")) + paragraph(9, runXML("too")),
            "</w:sdtContent></w:sdt>",
            """
            <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="900"/><w:gridCol w:w="900"/></w:tblGrid><w:tr w14:paraId="0D000040">\
            <w:tc>\(paragraph(10, comment(3, runXML("c1")) + pictureXML(17)))</w:tc><w:tc>\(paragraph(11, runXML("c2")))</w:tc></w:tr>\
            <w:tr w14:paraId="0D000041">\
            <w:tc>\(paragraph(12, runXML("c3")))</w:tc><w:tc>\(paragraph(13, runXML("n") + note))</w:tc></w:tr></w:tbl>
            """,
            """
            <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="900"/><w:gridCol w:w="900"/></w:tblGrid><w:tr>\
            <w:tc><w:tcPr><w:cellDel w:id="6" w:author="\(prefix)6"/></w:tcPr>\(paragraph(15, runXML("cut")))</w:tc>\
            <w:tc><w:tcPr><w:cellIns w:id="7" w:author="\(prefix)7"/></w:tcPr>\(paragraph(16, runXML("put")))</w:tc>\
            <w:tc>\(paragraph(17, runXML("stay")))</w:tc></w:tr></w:tbl>
            """,
            paragraph(18, runXML("spaced"), "<w:spacing w:before=\"200\"/>\(change("pPr", 8, "<w:spacing w:before=\"400\"/>"))"),
            paragraph(14, runXML("last") + note + box(23, paragraph(21, runXML("filled")), fill))
        ]
        let extra = "xmlns:wps=\"http://schemas.microsoft.com/office/word/2010/wordprocessingShape\" "
            + "xmlns:wpg=\"http://schemas.microsoft.com/office/word/2010/wordprocessingGroup\" mc:Ignorable"
        let document = WordFixtures.wrap(body.joined()).replacingOccurrences(of: "mc:Ignorable", with: extra)
        var package = try OPCPackage(data: WordFixtures.package(document: document))
        for part in Fixture.commentParts {
            var xml = part.xml
            if part.name == "people" {
                let persons = (["Ann"] + (1...8).map { "T\($0)" }).map { "<w15:person w15:author=\"\($0)\"/>" }.joined()
                xml = xml.replacingOccurrences(of: "<w15:person w15:author=\"Ann\"/>", with: persons)
            }
            if part.name == "comments", prefix != "T" {
                xml = xml.replacingOccurrences(of: "Ann", with: "Uma").replacingOccurrences(of: "</w:t>", with: " \(prefix)</w:t>")
            }
            package.setBinaryPart("/word/\(part.name).xml", contentType: "application/\(part.name)+xml", data: Data(xml.utf8))
            package.addRelationship(from: Fixture.main, type: part.type, target: "\(part.name).xml")
        }
        let notes = """
        <w:footnotes xmlns:w="\(WordFixtures.w)"><w:footnote w:id="1"><w:p>\(runXML("note \(prefix)"))</w:p></w:footnote></w:footnotes>
        """
        package.setBinaryPart("/word/footnotes.xml", contentType: WordContentTypes.footnotes, data: Data(notes.utf8))
        package.addRelationship(from: Fixture.main, type: WordRelationshipTypes.footnotes, target: "footnotes.xml")
        var headed = try WordDocument(data: package.serialize())
        headed.sections[0].header = [.paragraph("header \(prefix)")]
        return try WordDocument(data: headed.data())
    }

    /// One edit: copies, moves, deletions and replacements of blocks, inlines and comments; content of another
    /// document; accepting and rejecting; saving on the way.
    private static func change(_ document: inout WordDocument, from others: inout [WordDocument], _ random: inout Random) throws {
        let kind = random.next(36)
        guard let other = others.first else { return }
        if kind > 23 {
            combine(kind, &document, with: other, &random)
        } else if (12...21).contains(kind) {
            try transfer(kind, &document, from: other, &random)
            // Content that was accepted or read again and then comes once more is the same content twice.
            if kind == 18 || kind == 21 { others.removeFirst() }
        } else {
            edit(kind, &document, &random)
        }
    }

    private static func edit(_ kind: Int, _ document: inout WordDocument, _ random: inout Random) {
        let count = document.sections[0].blocks.count
        switch kind {
        case 0, 1: document.sections[0].blocks.insert(pick(document.blocks, &random), at: random.next(count + 1))
        case 2: document.sections[0].blocks.swapAt(random.next(count), random.next(count))
        case 3: if count > 3 { document.sections[0].blocks.remove(at: random.next(count)) }
        case 4: document.sections[0].blocks[random.next(count)] = pick(document.blocks, &random)
        case 5:
            let source = document.paragraphs.flatMap(\.content)
            editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
                guard !source.isEmpty else { return }
                paragraph.content.insert(source[random.next(source.count)], at: random.next(paragraph.content.count + 1))
            }
        case 6: editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
            if !paragraph.content.isEmpty { paragraph.content.remove(at: random.next(paragraph.content.count)) }
        }
        case 7: editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
            for index in paragraph.content.indices {
                guard case .text(let run) = paragraph.content[index], random.next(2) == 0 else { continue }
                let format = WordRunFormat(isBold: run.format.isBold)
                paragraph.content[index] = .text(WordRun(run.text, format: format, commentIDs: run.commentIDs))
            }
        }
        case 8: editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
            for index in paragraph.content.indices {
                guard case .text(var run) = paragraph.content[index] else { continue }
                run.text += "+\(random.next(10))"
                paragraph.content[index] = .text(run)
            }
        }
        case 9: editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
            guard paragraph.content.count > 1 else { return }
            paragraph.content.swapAt(random.next(paragraph.content.count), random.next(paragraph.content.count))
        }
        case 10:
            guard let index = document.sections[0].blocks.firstIndex(where: { if case .table = $0 { true } else { false } }),
                  case .table(var table) = document.sections[0].blocks[index] else { return }
            let row = table.rows[random.next(table.rows.count)]
            table.rows.insert(row, at: random.next(table.rows.count + 1))
            document.sections[0].blocks[index] = .table(table)
        case 11:
            guard !document.comments.isEmpty else { return }
            let old = document.comments[random.next(document.comments.count)]
            let id = 100 + random.next(1_000)
            document.comments.removeAll { $0.id == id }
            document.comments.insert(WordComment(id: id, author: "New", blocks: old.blocks), at: random.next(document.comments.count + 1))
        case 23:
            // Edits who wrote a comment and when; it stays the same comment.
            guard let index = document.comments.firstIndex(where: { $0.author == "Ann" && $0.origin.value != nil }) else { return }
            document.comments[index].author = "Renamed"
            document.comments[index].date = Date(timeIntervalSince1970: Double(random.next(1_000_000)))
        default:
            if !document.comments.isEmpty { document.comments.remove(at: random.next(document.comments.count)) }
        }
    }

    private static func transfer(
        _ kind: Int, _ document: inout WordDocument, from other: WordDocument, _ random: inout Random
    ) throws {
        let count = document.sections[0].blocks.count
        switch kind {
        case 12, 13:
            // Moves one inline to another paragraph.
            var moved: WordInline?
            editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
                if !paragraph.content.isEmpty { moved = paragraph.content.remove(at: random.next(paragraph.content.count)) }
            }
            editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
                if let inline = moved { paragraph.content.insert(inline, at: random.next(paragraph.content.count + 1)) }
                moved = nil
            }
            if let inline = moved { document.append(.paragraph(WordParagraph(content: [inline]))) }
        case 14:
            // Moves all content into a copy of another paragraph.
            guard case .paragraph(var target) = pick(document.blocks, &random) else { return }
            let index = random.next(count)
            guard case .paragraph(let source) = document.sections[0].blocks[index] else { return }
            target.content = source.content
            document.sections[0].blocks.insert(.paragraph(target), at: random.next(count + 1))
            document.sections[0].blocks.removeAll { block in
                if case .paragraph(let paragraph) = block { paragraph.source.value === source.source.value } else { false }
            }
        case 15:
            // Copies a block next to it and rewrites one of the two.
            let index = random.next(count)
            document.sections[0].blocks.insert(document.sections[0].blocks[index], at: index)
            rewrite(&document.sections[0].blocks[index + random.next(2)])
        case 16:
            guard !document.comments.isEmpty else { return }
            let old = document.comments.remove(at: random.next(document.comments.count))
            // Which of two comments with one number a new one replaces would be a guess.
            guard !document.comments.contains(where: { $0.id == old.id }) else { return }
            var blocks = old.blocks
            for index in blocks.indices { rewrite(&blocks[index]) }
            document.comments.append(WordComment(id: old.id, author: "Other", blocks: random.next(2) == 0 ? blocks : old.blocks))
        case 17: document.sections[0].blocks.insert(pick(other.blocks, &random), at: random.next(count + 1))
        case 18: if random.next(2) == 0 { document.acceptAllRevisions() } else { document.rejectAllRevisions() }
        case 19:
            // Accepts or rejects a single change.
            editParagraph(&document.sections[0].blocks, &random) { paragraph, random in
                guard let index = paragraph.content.firstIndex(where: { if case .revision = $0 { true } else { false } }),
                      case .revision(let revision) = paragraph.content[index] else { return }
                paragraph.content.replaceSubrange(index...index, with: random.next(2) == 0 ? revision.content : [])
            }
        case 20: _ = try document.data()
        case 21: document = try WordDocument(data: document.data())
        default: break
        }
    }

    /// Copies of notes and comments, and content of the other document that comes with or without them.
    private static func combine(_ kind: Int, _ document: inout WordDocument, with other: WordDocument, _ random: inout Random) {
        switch kind {
        case 24:
            // Copies a comment.
            guard !document.comments.isEmpty else { return }
            var copy = document.comments[random.next(document.comments.count)]
            (copy.id, copy.author) = ((document.comments.map(\.id).max() ?? 0) + 1, "Copy")
            document.comments.insert(copy, at: random.next(2) * document.comments.count)
        case 25:
            // Brings text of the other document with its notes, its comments, both or neither.
            let index = random.next(document.sections[0].blocks.count + 1)
            document.sections[0].blocks.insert(contentsOf: other.blocks.shuffledPart(&random), at: index)
            if random.next(2) == 0 {
                document.footnotes += other.footnotes
                let texts = WordDocument(blocks: other.blocks, footnotes: other.footnotes).resolvingReferences().document
                #expect(meanings(texts).notes.count == 2, "Notes that came along are not found")
            }
            if random.next(2) == 0 { document.comments += other.comments }
        case 26: document.sections.insert(contentsOf: other.sections, at: random.next(document.sections.count) + 1)
        case 27: _ = document.replaceText("filled", with: "filled+")
        case 28:
            guard !document.footnotes.isEmpty else { return }
            let index = random.next(document.footnotes.count)
            let before = meanings(document).notes.count
            if random.next(3) == 0 {
                document.footnotes.remove(at: index)
            } else {
                rewrite(&document.footnotes[index].blocks[0])
                #expect(meanings(document.resolvingReferences().document).notes.count == before, "A new text makes it another note")
            }
        case 29:
            // Copies inlines without the paragraph that shows where they come from.
            guard let paragraph = other.paragraphs.filter({ !$0.content.isEmpty }).shuffledPart(&random).first else { return }
            document.append(.paragraph(WordParagraph(content: paragraph.content)))
        default: rework(kind, &document, with: other, &random)
        }
    }

    /// Shapes with other properties, repeated and replaced references, parts as JSON, and numbers that hardly fit.
    private static func rework(_ kind: Int, _ document: inout WordDocument, with other: WordDocument, _ random: inout Random) {
        func copied<Value: Codable>(_ value: Value) -> Value {
            // Content that was read can be encoded and decoded.
            (try? JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))) ?? value
        }
        switch kind {
        case 30, 31:
            let (change, isFloating) = (random.next(8), random.next(2) == 0)
            document.updateParagraphs { paragraph in
                for index in paragraph.content.indices {
                    guard case .shape(var shape) = paragraph.content[index] else { continue }
                    switch change {
                    case 0: shape.width += 25
                    case 1: shape.height += 25
                    case 2: shape.strokeColor = shape.strokeColor == nil ? "00FF00" : nil
                    case 3: shape.strokeWidth += 1
                    case 4: shape.rotation += 30
                    case 5: shape.altText = "Shape"
                    case 6: shape.padding.left += 1
                    default: shape.placement = isFloating ? .floating(horizontalOffset: 9, verticalOffset: 9, wrap: .square) : .inline
                    }
                    paragraph.content[index] = .shape(shape)
                }
            }
        case 32:
            for _ in 0..<2 {
                document.sections += other.sections
                document.footnotes += other.footnotes
            }
            if let last = document.footnotes.indices.last { rewrite(&document.footnotes[last].blocks[0]) }
        case 33:
            // A reference of the other document in the place of one here, which may have the same number.
            guard let foreign = other.paragraphs.flatMap(\.content).first(where: isNoteReference) else { return }
            document.updateParagraphs { paragraph in
                guard let index = paragraph.content.firstIndex(where: isNoteReference) else { return }
                if random.next(2) == 0 { paragraph.content[index] = foreign }
            }
        case 34:
            // Which of two notes with one number a plain number means would be a guess.
            guard Set(document.footnotes.map(\.id)).count == document.footnotes.count,
                  Set(document.comments.map(\.id)).count == document.comments.count else { return }
            if random.next(2) == 0 {
                document.footnotes = copied(document.footnotes)
            } else if !document.comments.contains(where: { $0.author == "Renamed" }) {
                // After JSON, a comment is the one that was read as long as number, author and date are the same.
                document.comments = copied(document.comments)
            }
        default:
            let number = [Int.max, Int(Int32.max), Int(Int32.max) &+ 1, -1, Int.min, 0][random.next(6)]
            guard !document.footnotes.contains(where: { $0.id == number }) else { return }
            document.footnotes.append(WordNote(id: number, text: "note \(number)"))
            document.append(.paragraph(WordParagraph(content: [.text(WordRun("numbered")), .footnoteReference(number)])))
        }
    }

    private static func isNoteReference(_ inline: WordInline) -> Bool {
        if case .footnoteReference = inline { true } else { false }
    }

    private static func pick(_ blocks: [WordBlock], _ random: inout Random) -> WordBlock {
        let block = blocks[random.next(blocks.count)]
        guard case .table(let table) = block, random.next(3) > 0 else { return block }
        let cells = table.rows.flatMap(\.cells)
        return cells[random.next(cells.count)].blocks.first ?? block
    }
    private static func editParagraph(
        _ blocks: inout [WordBlock], _ random: inout Random, _ body: (inout WordParagraph, inout Random) -> Void
    ) {
        let index = random.next(blocks.count)
        if case .paragraph(var paragraph) = blocks[index] {
            body(&paragraph, &random)
            blocks[index] = .paragraph(paragraph)
        } else if case .table(var table) = blocks[index] {
            let row = random.next(table.rows.count)
            let cell = random.next(table.rows[row].cells.count)
            editParagraph(&table.rows[row].cells[cell].blocks, &random, body)
            blocks[index] = .table(table)
        }
    }
    /// Replaces the text of a paragraph, or of the first cell of a table.
    private static func rewrite(_ block: inout WordBlock) {
        if case .paragraph(var paragraph) = block {
            paragraph.content = [.text(WordRun("FRESH"))]
            block = .paragraph(paragraph)
        } else if case .table(var table) = block, !table.rows[0].cells[0].blocks.isEmpty {
            rewrite(&table.rows[0].cells[0].blocks[0])
            block = .table(table)
        }
    }

    /// Authors of tracked changes that the model can still reach.
    private static func reachableAuthors(_ blocks: [WordBlock]) -> Set<String> {
        func inlines(_ content: [WordInline]) -> [String] {
            content.flatMap { inline -> [String] in
                switch inline {
                case .text(let run): authors(run.format.source.value?.properties ?? [])
                case .revision(let revision): [revision.author] + inlines(revision.content)
                case .shape(let shape): Array(reachableAuthors(shape.textBlocks))
                default: []
                }
            }
        }
        return Set(blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph(let paragraph): authors(paragraph.source.value?.properties("pPr") ?? []) + inlines(paragraph.content)
            case .table(let table): table.rows.flatMap(\.cells).flatMap { cell in
                reachableAuthors(cell.blocks) + authors(cell.source.value?.properties("tcPr") ?? [])
            }
            default: []
            }
        })
    }

    /// What the references of the body mean, by where they were read: the text of footnotes, and author and text of
    /// comments. The n-th copy means the n-th copy of its note. One whose note did not come along means nothing.
    private static func meanings(_ document: WordDocument) -> (notes: [String], comments: Set<String>, lost: Int) {
        var before: [String: Int] = [:]
        func find<Item>(
            _ kind: String, _ reference: WordReference, _ items: [(id: Int, origin: WordNumberedOrigin?, item: Item)]
        ) -> Item? {
            let candidates = items.filter { $0.id == reference.id }
            let token = reference.token.value
            func isRead(_ origin: WordNumberedOrigin?, by token: WordImportToken?) -> Bool {
                origin.map { $0.token === token && $0.id == reference.id } ?? false
            }
            var own = candidates.filter { isRead($0.origin, by: token) }
            if token == nil {
                own = candidates.filter { $0.origin == nil || $0.origin?.id != reference.id || isRead($0.origin, by: document.home) }
                if own.isEmpty { own = candidates }
            } else if own.isEmpty, token === document.home {
                own = candidates.filter { $0.origin == nil }
            }
            let key = "\(kind) \(reference.id) \(token.map { "\(ObjectIdentifier($0))" } ?? "")"
            defer { before[key, default: 0] += 1 }
            return own.isEmpty ? nil : own[min(before[key, default: 0], own.count - 1)].item
        }
        let footnotes = document.footnotes.map { (id: $0.id, origin: $0.origin.value, item: $0.plainText) }
        let comments = document.comments.map { (id: $0.id, origin: $0.origin.value, item: "\($0.author): \($0.plainText)") }
        var result: (notes: [String], comments: Set<String>, lost: Int) = ([], [], 0)
        func add(_ content: [WordInline]) {
            for inline in content {
                switch inline {
                case .footnoteReference(let reference):
                    if let note = find("note", reference, footnotes) { result.notes.append(note) } else { result.lost += 1 }
                case .commentReference(let reference):
                    if let comment = find("comment", reference, comments) { result.comments.insert(comment) }
                case .revision(let revision): add(revision.content)
                default: break
                }
            }
        }
        document.blocks.forEachParagraph { paragraph, _ in add(paragraph.content) }
        return result
    }

    private static func drawnPictures(_ document: WordDocument) throws -> Int {
        let pages = try document.pages()
        return try (0..<pages.count).reduce(0) { count, index in
            let svg = try String(decoding: pages.page(at: index).export(.svg), as: UTF8.self)
            return count + svg.components(separatedBy: "<image").count - 1
        }
    }

    /// How a document reads: text, formatting, tracked changes and the text each comment covers, without IDs and without
    /// the places where equal runs meet. Empty paragraphs are left out: a table cell gets one when it needs it.
    private static func reading(_ document: WordDocument) -> [String] {
        var runs: [(text: String, look: String, comments: Set<Int>)] = []
        func add(_ content: [WordInline], in change: String = "") {
            for inline in content {
                switch inline {
                case .text(let run):
                    let look = "\(change)\(run.format.isBold == true ? "b" : "")\(run.format.isItalic == true ? "i" : "")"
                    runs.append((run.text, look, Set(run.commentIDs)))
                case .revision(let revision):
                    add(revision.content, in: change + (revision.type == .insertion ? "+" : "-") + revision.author)
                case .field(let field): runs.append((field.cachedResult ?? "", change + "field", []))
                case .commentReference(let reference): runs.append(("[\(reference.id)]", change, []))
                case .shape(let shape):
                    runs.append(("(", "shape", []))
                    walk(shape.textBlocks)
                    runs.append((")", "shape", []))
                case .image, .preserved: runs.append(("*", change, []))
                default: runs.append((".", change, []))
                }
            }
        }
        func walk(_ blocks: [WordBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let paragraph) where !paragraph.content.isEmpty:
                    runs.append(("\n", "\(paragraph.spacingBefore ?? 0)\(String(describing: paragraph.keepsWithNext))", []))
                    add(paragraph.content)
                case .table(let table):
                    for row in table.rows {
                        runs.append(("|", "row", []))
                        for cell in row.cells {
                            runs.append(("|", "cell", []))
                            walk(cell.blocks)
                        }
                    }
                default: break
                }
            }
        }
        walk(document.blocks)
        // A comment covers all text between its first and its last run.
        for id in Set(runs.flatMap(\.comments)) {
            let covered = runs.indices.filter { runs[$0].comments.contains(id) }
            for index in (covered.first ?? 0)...(covered.last ?? 0) { runs[index].comments.insert(id) }
        }
        var result: [String] = []
        var last: (look: String, comments: Set<Int>)?
        for run in runs where !run.text.isEmpty {
            let comments = ["\n", "|", "(", ")", "*", "."].contains(run.text) || run.text.hasPrefix("[") ? [] : run.comments
            if let last, last.look == run.look, last.comments == comments, !result.isEmpty {
                result[result.count - 1] += run.text
            } else {
                result.append("\(run.look)\(comments.sorted()):\(run.text)")
            }
            last = (run.look, comments)
        }
        return result
    }

    static func difference(_ lhs: WordDocument, _ rhs: WordDocument) -> String? {
        let (left, right) = (reading(lhs), reading(rhs))
        guard left != right else { return nil }
        let index = zip(left, right).enumerated().first { $1.0 != $1.1 }?.offset ?? min(left.count, right.count)
        return "\(left.dropFirst(index).prefix(2)) reads \(right.dropFirst(index).prefix(2))"
    }

    private static func words(_ blocks: [WordBlock]) -> String { WordPlainText.blocks(blocks).filter { !$0.isWhitespace } }

    /// Every box of the fixture has a picture behind the text "filled".
    private static func boxProblems(_ all: [Element], of document: WordDocument) -> [String] {
        var found: [String] = []
        let boxes = all.filter { $0.localName == "wsp" && $0.textContent.contains("filled") }
        if boxes.contains(where: { $0.firstChild(localName: "spPr")?.firstDescendant(localName: "blip") == nil }) {
            found.append("a box lost its picture")
        }
        if boxes.count != WordPlainText.blocks(document.blocks).components(separatedBy: "filled").count - 1 {
            found.append("\(boxes.count) boxes with a picture")
        }
        return found
    }

    private static func threadProblems(_ all: [Element], extended: Element?, of document: WordDocument) -> [String] {
        var found: [String] = []
        // Ann wrote the comments of the source, the second as a reply to the first.
        let threads = extended.map(descendants) ?? []
        let links = threads.compactMap { $0.attribute(localName: "paraIdParent") }
        let hasThread = [1, 2].allSatisfy { id in
            document.comments.contains { $0.id == id && ["Ann", "Renamed"].contains($0.author) }
        }
        let parent = all.first { $0.localName == "comment" && descendants($0).contains { $0.attribute(localName: "paraId") == "0A000001" } }
        if hasThread, let parent, parent.attribute(localName: "id") != "1" { found.append("a copy took the thread") }
        // Once an original is gone, its copy may carry on the thread.
        if hasThread || !document.comments.contains(where: { $0.author == "Copy" }), links != (hasThread ? ["0A000001"] : []) {
            found.append("thread \(links), expected \(hasThread)")
        }
        return found
    }

    /// What is wrong with the saved package; empty when all is well.
    private static func problems(_ package: OPCPackage, of document: WordDocument) throws -> [String] {
        var found: [String] = []
        var roots: [String: Element] = [:]
        for path in package.partPaths where path.hasPrefix("/word/") && path.hasSuffix(".xml") {
            roots[path] = try package.xmlPart(path)?.root
        }
        let all = roots.sorted { $0.key < $1.key }.map(\.value).flatMap(descendants)
        func ids(_ names: Set<String>, _ attribute: String = "id") -> [String] {
            all.filter { names.contains($0.localName) }.compactMap { $0.attribute(localName: attribute) }
        }
        let main = roots[Fixture.main].map(descendants) ?? []
        func expectUnique(_ what: String, _ values: [String]) {
            let repeated = Dictionary(grouping: values, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
            if !repeated.isEmpty { found.append("repeated \(what) \(repeated)") }
        }
        expectUnique("docPr", ids(["docPr"]))
        expectUnique("bookmark", ids(["bookmarkStart"]))
        expectUnique("revision", ids(["ins", "del"]))
        expectUnique("change", ids(["rPrChange", "pPrChange"]) + ids(["ins", "del"]))
        expectUnique("comment", ids(["comment"]))
        expectUnique("comment reference", ids(["commentReference"]))
        expectUnique("comment range", ids(["commentRangeStart"]))
        let controls = all.filter { $0.localName == "sdtPr" }.compactMap { $0.firstChild(localName: "id") }
        expectUnique("control", controls.compactMap { $0.attribute(localName: "val") })
        expectUnique("vector shape", main.filter { $0.name == "v:shape" }.compactMap { $0.attribute(localName: "id") })
        let paragraphIDs = all.filter { ["p", "tr"].contains($0.localName) }.compactMap { $0.attribute(localName: "paraId") }
        expectUnique("paragraph", paragraphIDs)

        for (kind, prefix) in [("bookmark", "bookmark"), ("comment", "commentRange")] {
            var open: Set<String> = []
            for element in main where element.localName == prefix + "Start" || element.localName == prefix + "End" {
                let id = element.attribute(localName: "id") ?? ""
                if element.localName.hasSuffix("Start") {
                    open.insert(id)
                } else if open.remove(id) == nil {
                    found.append("\(kind) \(id) only ends")
                }
            }
            if !open.isEmpty { found.append("\(kind) \(open.sorted()) never ends") }
        }
        found += boxProblems(all, of: document)
        var depth = 0
        for marker in main where marker.localName == "fldChar" {
            depth += ["begin": 1, "end": -1][marker.attribute(localName: "fldCharType") ?? ""] ?? 0
            if depth < 0 { found.append("field only ends") }
        }
        if depth != 0 { found.append("field never ends") }
        if all.contains(where: { $0.attributes.contains { $0.name == "field-pair" } }) { found.append("internal attribute") }

        func expectTargets(_ what: String, _ references: [String], in targets: [String]) {
            let missing = Set(references).subtracting(targets)
            if !missing.isEmpty { found.append("\(what) without target \(missing.sorted())") }
        }
        expectTargets("comment", ids(["commentReference", "commentRangeStart", "commentRangeEnd"]), in: ids(["comment"]))
        expectTargets("footnote", ids(["footnoteReference"]), in: ids(["footnote"]))
        let commentParagraphs = (roots["/word/comments.xml"].map(descendants) ?? []).compactMap { $0.attribute(localName: "paraId") }
        expectTargets("thread", ids(["commentEx", "commentId"], "paraId") + ids(["commentEx"], "paraIdParent"), in: commentParagraphs)
        expectTargets("durable ID", ids(["commentExtensible"], "durableId"), in: ids(["commentId"], "durableId"))
        for (path, root) in roots {
            let relationships = package.relationships(for: path)
            let used = descendants(root).flatMap(\.attributes).filter { ["r:id", "r:embed"].contains($0.name) }.map(\.value)
            expectTargets("relationship of \(path)", used, in: relationships.map(\.id))
            for relationship in relationships where !relationship.isExternal
                && !package.hasPart(OPCPackage.resolveTarget(relationship.target, relativeTo: path)) {
                found.append("part \(relationship.target) is missing")
            }
        }

        let written = authors(Array(roots.values)).filter { ["T", "U", "V", "W"].contains($0.prefix(1)) }
        let people = roots["/word/people.xml"].map { authors([$0]) } ?? []
        let changes = written.filter { $0.hasPrefix("T") && !people.contains($0) }
        if !changes.isEmpty { found.append("authors \(changes) are not in people.xml") }
        let reachable = reachableAuthors(document.blocks)
        let returned = Set(written).subtracting(reachable).sorted()
        if !returned.isEmpty { found.append("deleted authors \(returned) are back") }
        // Marks on the cells of another document do not come along.
        let lost = reachable.subtracting(written).filter {
            $0.hasPrefix("T") || ["U", "V", "W"].contains($0.prefix(1)) && !["6", "7"].contains($0.dropFirst())
        }.sorted()
        if !lost.isEmpty { found.append("changes of \(lost) are lost") }
        found += threadProblems(all, extended: roots["/word/commentsExtended.xml"], of: document)
        // A run that was edited in part may show its tracked formatting twice, side by side.
        let holders = main.filter { $0.localName == "p" }.flatMap { paragraph -> [String] in
            let runs = paragraph.elementChildren.filter { $0.localName == "r" }
                .map { $0.firstDescendant(localName: "rPrChange")?.attribute(localName: "author") }
            let inRuns = runs.enumerated().filter { $0.offset == 0 || runs[$0.offset - 1] != $0.element }.compactMap(\.element)
            return inRuns + authors(paragraph.firstChild(localName: "pPr").map { [$0] } ?? [])
        }
        expectUnique("tracked formatting of", holders)
        let expected = words(document.blocks)
        let reopened = try words(WordDocument(data: package.serialize()).blocks)
        if reopened != expected { found.append("text \(expected) reads \(reopened)") }
        return found
    }

    /// The same document in the Strict namespaces, which its pictures declare again as Word does.
    private static func strict(_ document: WordDocument) throws -> WordDocument {
        var package = try OPCPackage(data: document.data())
        let address = "http://purl.oclc.org/ooxml/"
        let xml = String(decoding: try #require(package.partData(Fixture.main)), as: UTF8.self)
            .replacingOccurrences(
                of: "http://schemas\\.openxmlformats\\.org/(wordprocessingml|drawingml|officeDocument)/2006/", with: address + "$1/",
                options: .regularExpression
            )
            .replacingOccurrences(of: "<a:blip r:", with: "<a:blip xmlns:r=\"\(address)officeDocument/relationships\" r:")
        #expect(xml.contains("<a:blip xmlns:r="))
        package.setBinaryPart(Fixture.main, data: Data(xml.utf8))
        return try WordDocument(data: package.serialize())
    }

    @Test("Random edits, also after accepting, rejecting and saving", arguments: 0..<10)
    func randomEditsLeaveEveryIdentityWithOneHolder(group: Int) throws {
        let everything = try Self.everything()
        let original = group.isMultiple(of: 2) ? everything : try Self.strict(everything)
        let others = try ["U", "V", "W"].map { try Self.everything(prefix: $0) }
        #expect(try Self.problems(OPCPackage(data: original.data()), of: original).joined(separator: "; ") == "")
        let seeds = ProcessInfo.processInfo.environment["WORD_SEEDS"].flatMap(Int.init) ?? 100
        var failures = 0
        for seed in stride(from: group + 1, through: seeds, by: 10) where failures < 3 {
            var random = Random(state: UInt64(seed))
            var document = original
            var unread = others
            for _ in 0..<(1 + random.next(9)) { try Self.change(&document, from: &unread, &random) }
            let data = try document.data()
            var problems = try Self.problems(OPCPackage(data: data), of: document)
            let reopened = try WordDocument(data: data)
            let (expected, saved) = (Self.meanings(document), Self.meanings(reopened))
            let codes = Set(document.validate().issues.map(\.code))
            let isAmbiguous = codes.contains { $0.contains("DUPLICATE") && !$0.contains("BOOKMARK") }
            if expected.notes != saved.notes, !isAmbiguous { problems.append("notes \(expected.notes) read \(saved.notes)") }
            if expected.lost > 0, codes.isDisjoint(with: ["DOCX_FOREIGN_NOTE_REFERENCE", "DOCX_UNRESOLVED_FOOTNOTE"]) {
                problems.append("\(expected.lost) lost references are not reported")
            }
            if saved.lost > 0 { problems.append("\(saved.lost) saved references without a note") }
            if expected.comments != saved.comments {
                problems.append("comments \(expected.comments.sorted()) read \(saved.comments.sorted())")
            }
            let headers = [document, reopened].map { $0.sections.map { WordPlainText.blocks($0.header ?? []) } }
            if headers[0] != headers[1] { problems.append("headers \(headers)") }
            let pictures = try [document, reopened].map { [Set($0.mediaAssets.map(\.data)).count, try Self.drawnPictures($0)] }
            if pictures[0] != pictures[1] { problems.append("pictures \(pictures)") }
            if let difference = Self.difference(document.claimingEachSourceOnce(), reopened) { problems.append("saved: \(difference)") }
            if let difference = Self.difference(document.acceptingAllRevisions(), reopened.acceptingAllRevisions()) {
                problems.append("accepted: \(difference)")
            }
            if let difference = Self.difference(document.rejectingAllRevisions(), reopened.rejectingAllRevisions()) {
                problems.append("rejected: \(difference)")
            }
            #expect(problems.isEmpty, "seed \(seed): \(problems.joined(separator: "; "))")
            if !problems.isEmpty { failures += 1 }
        }
    }
}
