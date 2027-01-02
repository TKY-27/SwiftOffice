import Foundation
import SwiftDOCX
import SwiftOffice
import SwiftOfficeCore
import SwiftPPTX
import Testing

struct LegacyTextImportTests {
    @Test func wordStoriesAndFormattingSurviveConversion() throws {
        let body = "Body\u{2}\u{5}\r"
        let foot = "\u{2}Note\r\r"
        let headers = "Head\r\rFoot\r\r"
        let box = "Box\r"
        let annotation = "\u{5}Review\r\r"
        let text = body + foot + headers + annotation + box
        var word = [UInt8](repeating: 0, count: 2_048)
        func put(_ offset: Int, _ bytes: [UInt8]) {
            word.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        put(0, Bytes.u16(0xA5EC))
        put(32, Bytes.u16(14))
        put(62, Bytes.u16(22))
        put(76, [7, 7, 12, 0, 9, 0, 4, 0].flatMap(Bytes.u32))
        put(152, Bytes.u16(93))
        put(900, Array(text.utf8))
        var table: [UInt8] = []
        func pair(_ index: Int, _ bytes: [UInt8]) {
            put(154 + index * 8, Bytes.u32(UInt32(table.count)) + Bytes.u32(UInt32(bytes.count)))
            table += bytes
        }
        pair(2, [4, 30].flatMap(Bytes.u32) + Bytes.u16(1))
        pair(3, [0, 6, 7].flatMap(Bytes.u32))
        var mark = [5, 38].flatMap(Bytes.u32)
        mark += [1, 80].flatMap(Bytes.u16) + [UInt8](repeating: 0, count: 26)
        pair(4, mark)
        pair(5, [0, 8, 9].flatMap(Bytes.u32))
        pair(36, Bytes.u16(3) + "Pat".utf16.flatMap(Bytes.u16))
        pair(11, [0, 0, 0, 0, 0, 0, 0, 0, 6, 6, 12, 12, 12, 15].flatMap(Bytes.u32))
        pair(12, [900, 904, 2].flatMap(Bytes.u32))
        pair(13, [900, 907, 3].flatMap(Bytes.u32))
        var font = [UInt8](repeating: 0, count: 40)
        font += "Arial\0".utf16.flatMap(Bytes.u16)
        font[0] = UInt8(font.count - 1)
        pair(15, [1, 0, 0, 0] + font)
        pair(33, [2] + [16, 0, UInt32(text.utf8.count)].flatMap(Bytes.u32)
            + [0, 0] + Bytes.u32(0x4000_0000 + 1_800) + [0, 0])
        put(1_024, [900, 904].flatMap(Bytes.u32) + [100])
        put(1_224, [20, 0x35, 8, 1, 0x36, 8, 1, 0x43, 0x4A, 32, 0,
                    0x4F, 0x4A, 0, 0, 0x70, 0x68, 0x12, 0x34, 0x56, 0])
        put(1_535, [1])
        put(1_536, [900, 907].flatMap(Bytes.u32) + [100])
        put(1_736, [3, 2, 0, 0x03, 0x24, 1])
        put(2_047, [1])
        var cfb = CFBContainer()
        cfb.setStream(Data(word), atPath: "WordDocument")
        cfb.setStream(Data(table), atPath: "0Table")
        let input = try OfficeDocument(data: cfb.serialize())
        guard case .word(let doc) = input, case .paragraph(let p) = doc.blocks.first,
              case .text(let run) = p.content.first else { Issue.record("Missing body"); return }
        #expect(p.style == .heading(2))
        #expect(p.alignment == .center)
        #expect(run.format.isBold == true && run.format.isItalic == true)
        #expect(run.format.fontSize == 16)
        #expect(run.format.fontName == "Arial")
        #expect(run.format.color == "123456")
        #expect(p.content.contains(.footnoteReference(1)))
        #expect(p.content.contains(.commentReference(1)))
        #expect(doc.comments.first?.author == "Pat")
        #expect(doc.comments.first?.initials == "P")
        #expect(doc.comments.first?.plainText == "Review")
        let reopened = try OfficeDocument(data: input.data())
        let all = reopened.plainText(options: .everything)
        for word in ["Head", "Foot", "Note", "Body", "Box", "Review"] { #expect(all.contains(word)) }
        #expect(!reopened.plainText().contains("Head"))

        pair(36, Bytes.u16(3) + Bytes.u16(80))
        cfb.setStream(Data(word), atPath: "WordDocument")
        cfb.setStream(Data(table), atPath: "0Table")
        let partial = try OfficeDocument(data: cfb.serialize())
        guard case .word(let recovered) = partial else { Issue.record("Missing Word document"); return }
        #expect(recovered.comments.first?.plainText == "Review")
        #expect(recovered.comments.first?.author == "")
        #expect(partial.importIssues.contains { $0.message.contains("Comment authors") })
    }
}

extension LegacyTextImportTests {
    /// Word writes a letter of the font Symbol as a parenthesis, with the letter in the formatting of the run.
    @Test func lettersOfTheFontSymbolBecomeUnicode() throws {
        func file(identifier: UInt16 = 0xA5EC, font: String, place: UInt16) throws -> Data {
            let text = "15 (g(\r".utf16.flatMap(Bytes.u16)
            var word = [UInt8](repeating: 0, count: 1_536)
            func put(_ offset: Int, _ bytes: [UInt8]) { word.replaceSubrange(offset..<(offset + bytes.count), with: bytes) }
            put(0, Bytes.u16(identifier))
            put(32, Bytes.u16(14))
            put(62, Bytes.u16(22))
            put(76, Bytes.u32(UInt32(text.count / 2)))
            put(152, Bytes.u16(93))
            put(900, text)
            var table: [UInt8] = []
            func pair(_ index: Int, _ bytes: [UInt8]) {
                put(154 + index * 8, Bytes.u32(UInt32(table.count)) + Bytes.u32(UInt32(bytes.count)))
                table += bytes
            }
            // The parenthesis at 906 is a symbol, the one at 910 is not.
            pair(12, [900, 914, 2].flatMap(Bytes.u32))
            var names: [UInt8] = []
            for name in ["Arial", font] {
                var entry = [UInt8](repeating: 0, count: 40) + (name + "\0").utf16.flatMap(Bytes.u16)
                entry[0] = UInt8(entry.count - 1)
                names += entry
            }
            pair(15, [2, 0, 0, 0] + names)
            pair(33, [2] + [16, 0, UInt32(text.count / 2)].flatMap(Bytes.u32) + [0, 0] + Bytes.u32(900) + [0, 0])
            put(1_024, [900, 906, 908, 914].flatMap(Bytes.u32) + [100, 110, 120])
            put(1_224, [4, 0x4F, 0x4A, 0, 0])
            put(1_244, [6, 0x09, 0x6A] + Bytes.u16(1) + Bytes.u16(place))
            put(1_264, [9, 0x3B, 0x08, 1, 0x3E, 0x2A, 1, 0x48, 0x2A, 1])
            put(1_535, [3])
            var cfb = CFBContainer()
            cfb.setStream(Data(word), atPath: "WordDocument")
            cfb.setStream(Data(table), atPath: "0Table")
            return try cfb.serialize()
        }
        #expect(try OfficeDocument(data: file(font: "Symbol", place: 0xF06D)).plainText() == "15 μg(")
        // A picture font stays with its letters, so that a saved file shows the same.
        let pictures = try OfficeDocument(data: file(font: "Wingdings", place: 0xF04A))
        #expect(pictures.plainText() == "15 ☺g(")
        guard case .word(let document) = pictures else { Issue.record("Missing Word document"); return }
        #expect(try WordDocument(data: document.data()).plainText() == "15 ☺g(")
        #expect(try OPCPackage(data: document.data()).xmlPart("/word/document.xml")?.root.textContent.contains("\u{F04A}") == true)
        guard case .word(let letters) = try OfficeDocument(data: file(font: "Symbol", place: 0xF06D)),
              case .text(let run)? = letters.paragraphs.first?.content.last else {
            throw OfficeError.invalidArgument("No text")
        }
        #expect(run.format.isAllCaps == true && run.format.isUnderlined == true && run.format.verticalPosition == .superscript)
        let oldWord = try file(identifier: 0xA5DC, font: "Symbol", place: 0xF06D)
        do {
            _ = try OfficeDocument(data: oldWord)
            Issue.record("Expected the unsupported Word file to be rejected")
        } catch OfficeError.wrongFileType {
            return
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func hiddenSlidesStayHiddenAndCanBeRemoved() throws {
        let shown = PPTFixture.rec(0, 0x03F9, [UInt8](repeating: 0, count: 16))
        let hidden = PPTFixture.rec(0, 0x03F9, [UInt8](repeating: 0, count: 10) + [4, 0, 0, 0, 0, 0])
        var cfb = CFBContainer()
        cfb.setStream(Data(PPTFixture.rec(15, 0x03EE, shown) + PPTFixture.rec(15, 0x03EE, hidden)), atPath: "PowerPoint Document")
        var document = try OfficeDocument(data: cfb.serialize())
        guard case .presentation(let deck) = document else { throw OfficeError.invalidArgument("No presentation") }
        #expect(deck.slides.map(\.isHidden) == [false, true])
        #expect(try document.sanitize(options: .strict).removedHiddenItems == 1)
        // PowerPoint 95 has a stream of this name, too.
        cfb.setStream(Data([0]), atPath: "Text_Content")
        let oldPowerPoint = try cfb.serialize()
        do {
            _ = try OfficeDocument(data: oldPowerPoint)
            Issue.record("Expected the PowerPoint 95 file to be rejected")
        } catch OfficeError.wrongFileType {
            return
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func onlyActiveSlideEffectsGenerateImportWarnings() throws {
        let rec = PPTFixture.rec
        let defaults = rec(0, 0x03F9, [UInt8](repeating: 0, count: 12) + [2, 0, 0, 0])
        let animation = rec(15, 0x1014, rec(0, 0x0FF1, [UInt8](repeating: 0, count: 28)))
        let shape = rec(15, 0xF004, rec(15, 0xF011, animation))
        let drawing = rec(15, 0x040C, rec(15, 0xF002, rec(15, 0xF003, shape)))
        var cfb = CFBContainer()
        let stream = rec(15, 0x03EE, defaults) + rec(15, 0x03EE, drawing)
        cfb.setStream(Data(stream), atPath: "PowerPoint Document")
        let deck = try OfficeDocument(data: cfb.serialize())
        #expect(deck.importIssues.map(\.code).sorted() == ["IMPORT_CONTENT_DROPPED", "PPT_PERSIST_DIRECTORY_FALLBACK"])
        let dropped = try #require(deck.importIssues.first { $0.code == "IMPORT_CONTENT_DROPPED" })
        #expect(dropped.location == .slide(1))
        #expect(dropped.message.contains("Animations"))
        let fallback = try #require(deck.importIssues.first { $0.code == "PPT_PERSIST_DIRECTORY_FALLBACK" })
        #expect(fallback.location == nil && fallback.severity == .warning)
    }

    @Test func picturesUseTheBlipOffsetAndClientAnchor() throws {
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let rec = PPTFixture.rec
        let bse = [UInt8](repeating: 0, count: 28) + Bytes.u32(8) + Bytes.u32(0)
        let store = rec(15, 0xF000, rec(31, 0xF001, rec(2, 0xF007, bse)))
        let doc = rec(15, 0x03E8, rec(15, 0x040B, store))
        let crop = Bytes.u16(0x0102) + Bytes.u32(16_384)
        let props = rec(0x23, 0xF00B, crop + Bytes.u16(0x4104) + Bytes.u32(1))
        let anchor = rec(0, 0xF010, [80, 160, 400, 640].flatMap(Bytes.u16))
        let shape = rec(15, 0xF004, props + anchor)
        let slide = rec(15, 0x03EE, rec(15, 0x040C, rec(15, 0xF002, rec(15, 0xF003, shape))))
        var cfb = CFBContainer()
        cfb.setStream(Data(doc + slide), atPath: "PowerPoint Document")
        let body = [UInt8](repeating: 0, count: 17) + Array(png)
        cfb.setStream(Data(rec(0, 0, []) + rec(0x6E00, 0xF01E, body)), atPath: "Pictures")
        let input = try OfficeDocument(data: cfb.serialize())
        let archive = try ZIPArchive(data: input.data())
        #expect(archive["ppt/media/image1.png"] == png)
        let xml = String(decoding: try #require(archive["ppt/slides/slide1.xml"]), as: UTF8.self)
        #expect(xml.contains("<p:pic>"))
        #expect(xml.contains("l=\"25000\""))
        #expect(xml.contains("x=\"254000\""))
        #expect(xml.contains("y=\"127000\""))
        #expect(!input.importIssues.contains { $0.code == "IMPORT_CONTENT_DROPPED" })

        // A second UID and padding outside cbSave both occur in real WMF blips.
        let wmf = Data([1, 9, 768, 12, 0, 0, 3, 0, 0, 3, 0, 0].flatMap(Bytes.u16))
        let packed = Array(PureDeflateCodec.zlibCompress(wmf))
        var header = [UInt8](repeating: 0, count: 32) + Bytes.u32(UInt32(wmf.count))
        header += [UInt8](repeating: 0, count: 24)
        header += Bytes.u32(UInt32(packed.count)) + [0, 254]
        let metafile = rec(0x2170, 0xF01B, header + packed + [0, 0])
        cfb.setStream(Data(rec(0, 0, []) + metafile), atPath: "Pictures")
        let converted = try OfficeDocument(data: cfb.serialize())
        #expect(try ZIPArchive(data: converted.data())["ppt/media/image1.wmf"] == wmf)

        let broken = rec(15, 0xF004, Array(props.dropLast()))
        let group = rec(15, 0xF003, broken + shape)
        let repaired = rec(15, 0x03EE, rec(15, 0x040C, rec(15, 0xF002, group)))
        cfb.setStream(Data(doc + repaired), atPath: "PowerPoint Document")
        let partial = try OfficeDocument(data: cfb.serialize())
        #expect(try ZIPArchive(data: partial.data())["ppt/media/image1.wmf"] == wmf)
        #expect(partial.importIssues.contains { $0.message.contains("Drawing records") })
    }

    @Test func odtIndexesFramesAndCommentStoriesReachWordParts() throws {
        let body = """
        <office:forms xmlns:form="urn:oasis:names:tc:opendocument:xmlns:form:1.0">
        <form:form><form:button form:id="approve" form:label="Approve"/></form:form></office:forms>
        <draw:control draw:control="approve"/>
        <text:table-of-content><text:index-body><text:p>Entry 12</text:p></text:index-body></text:table-of-content>
        <text:section><draw:g><draw:frame text:anchor-type="page" svg:x="12pt" svg:width="180pt" svg:height="60pt">
        <draw:text-box><text:p>Frame<office:annotation><text:p>Frame comment</text:p></office:annotation></text:p></draw:text-box>
        </draw:frame><draw:custom-shape><text:p>Caption</text:p></draw:custom-shape></draw:g></text:section>
        <text:numbered-paragraph><text:p>Start<office:annotation office:name="a"><text:p>Range</text:p></office:annotation>
        Selection<office:annotation-end office:name="a"/></text:p></text:numbered-paragraph>
        <table:table><table:table-row-group><table:table-row><table:table-cell><text:p>Cell<text:note>
        <text:note-body><text:p>Note<office:annotation><text:p>Inside note</text:p></office:annotation></text:p></text:note-body>
        </text:note></text:p></table:table-cell></table:table-row></table:table-row-group></table:table>
        """
        var archive = try ZIPArchive(data: OpenDocumentCodec.writeWordDocument(WordDocument(blocks: [.paragraph("seed")])))
        let idx = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
        let xml = String(decoding: try archive.entries[idx].decodedData(), as: UTF8.self)
        let start = try #require(xml.range(of: "<office:text>"))
        let end = try #require(xml.range(of: "</office:text>"))
        let patched = xml.replacingCharacters(in: start.upperBound..<end.lowerBound, with: body)
        archive.entries[idx] = ZIPEntry(path: "content.xml", data: Data(patched.utf8))
        let input = try OfficeDocument(data: archive.serialize())
        let zip = try ZIPArchive(data: input.data())
        let document = String(decoding: try #require(zip["word/document.xml"]), as: UTF8.self)
        #expect(input.importIssues.contains { $0.message.contains("Interactive forms") })
        #expect(document.contains("Approve"))
        for value in ["TOC", "Entry 12", "Frame", "Caption", "Selection", "commentRangeStart", "commentRangeEnd", "footnoteReference"] {
            #expect(document.contains(value))
        }
        let comments = String(decoding: try #require(zip["word/comments.xml"]), as: UTF8.self)
        for value in ["Frame comment", "Range", "Inside note"] { #expect(comments.contains(value)) }
        let notes = String(decoding: try #require(zip["word/footnotes.xml"]), as: UTF8.self)
        #expect(!notes.contains("commentReference"))
        #expect(document.contains("w:commentReference w:id=\"3\""))
        #expect(input.importIssues.contains { $0.code == "ODT_COMMENT_MOVED" })
        #expect(notes.contains("Note"))
    }
}

extension LegacyTextImportTests {
    @Test func openDocumentContainersAndWarningsFollowTheirSheetOrSlide() throws {
        func replacingBody(_ data: Data, tag: String, with xml: String) throws -> OfficeDocument {
            var archive = try ZIPArchive(data: data)
            let index = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
            let source = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
            let start = try #require(source.range(of: "<office:\(tag)>"))
            let end = try #require(source.range(of: "</office:\(tag)>"))
            let patched = source.replacingCharacters(in: start.upperBound..<end.lowerBound, with: xml)
            archive.entries[index] = ZIPEntry(path: "content.xml", data: Data(patched.utf8))
            return try OfficeDocument(data: archive.serialize())
        }

        let sheet = try OpenDocumentCodec.writeWorkbook(Workbook(sheets: [Worksheet(name: "S", rows: [["seed"]])]))
        let slides = try OpenDocumentCodec.writePresentation(Presentation(slides: [Slide(title: "Title")]))
        #expect(try OfficeDocument(data: sheet).importIssues.isEmpty)
        #expect(try OfficeDocument(data: slides).importIssues.isEmpty)
        let book = try replacingBody(sheet, tag: "spreadsheet", with: """
        <table:table table:name="S"><table:shapes><draw:frame><draw:image/><draw:image/></draw:frame></table:shapes>
        <table:table-row><table:table-cell office:value-type="string">
        <text:list><text:list-item><text:p>Budget</text:p></text:list-item></text:list>
        <office:annotation><text:list><text:list-item><text:p>Review</text:p></text:list-item></text:list></office:annotation>
        </table:table-cell></table:table-row></table:table>
        """)
        #expect(book.importIssues.count == 1)
        #expect(book.importIssues.first?.location == .sheet(0, name: "S"))
        #expect(book.plainText().contains("Budget"))
        let archive = try ZIPArchive(data: book.data())
        let comments = String(decoding: try #require(archive["xl/comments1.xml"]), as: UTF8.self)
        #expect(comments.contains("Review"))
        let deck = try replacingBody(slides, tag: "presentation", with: """
        <draw:page><draw:g><draw:frame><draw:text-box><text:section><text:p>Visible</text:p></text:section></draw:text-box>
        </draw:frame></draw:g><draw:frame><draw:object-ole/></draw:frame>
        <office:annotation><text:p>Remark</text:p></office:annotation></draw:page>
        """)
        guard case .presentation(let slides) = deck else { Issue.record("Missing slides"); return }
        #expect(slides.slides.first?.comments.first?.text == "Remark")
        #expect(deck.importIssues.count == 1)
        #expect(deck.importIssues.first?.location == .slide(0))
        #expect(deck.plainText().contains("Visible"))
        #expect(!deck.plainText().contains("Remark"))
    }
}

extension LegacyTextImportTests {
    @Test func odtOnlyUsesExplicitBreaksAndChangesOfMaster() throws {
        var archive = try ZIPArchive(data: OpenDocumentCodec.writeWordDocument(WordDocument(blocks: [.paragraph("seed")])))
        func insert(_ markup: String, after tag: String, in file: String) throws {
            let idx = try #require(archive.entries.firstIndex { $0.path == file })
            var xml = String(decoding: try archive.entries[idx].decodedData(), as: UTF8.self)
            if xml.contains("<\(tag)/>") {
                xml = xml.replacingOccurrences(of: "<\(tag)/>", with: "<\(tag)></\(tag)>")
            }
            let start = try #require(xml.range(of: "<\(tag)>"))
            xml.insert(contentsOf: markup, at: start.upperBound)
            archive.entries[idx] = ZIPEntry(path: file, data: Data(xml.utf8))
        }
        try insert("""
        <style:style style:name="Parent" style:family="paragraph"><style:paragraph-properties fo:break-before="page"/></style:style>
        <style:style style:name="Table" style:family="table"><style:table-properties fo:break-after="page"/></style:style>
        """, after: "office:styles", in: "styles.xml")
        try insert("""
        <style:style style:name="Child" style:family="paragraph" style:parent-style-name="Parent"/>
        <style:style style:name="Clear" style:family="paragraph" style:parent-style-name="Parent">
          <style:paragraph-properties fo:break-before="auto" fo:break-after="column"/>
        </style:style>
        <style:style style:name="Next" style:family="paragraph" style:master-page-name="Chapter"/>
        <style:style style:name="Grid" style:family="table" style:parent-style-name="Table">
          <style:table-properties fo:break-before="page"/>
        </style:style>
        """, after: "office:automatic-styles", in: "content.xml")
        try insert("""
        <text:p>A<text:soft-page-break/>B</text:p><text:soft-page-break/>
        <text:p text:style-name="Child">C</text:p><text:p text:style-name="Clear">D</text:p><text:p>E</text:p>
        <table:table table:style-name="Grid"><table:table-row><table:table-cell><text:p>Grid</text:p>
        </table:table-cell></table:table-row></table:table>
        <text:p>After</text:p><text:p text:style-name="Next">Next</text:p><text:p text:style-name="Next">Same</text:p>
        """, after: "office:text", in: "content.xml")
        let doc = try OfficeDocument(data: archive.serialize())
        guard case .word(let word) = doc else { Issue.record("Expected Word"); return }
        let paragraphs = word.blocks.compactMap { if case .paragraph(let para) = $0 { return para }; return nil }
        #expect(paragraphs.first?.plainText == "AB")
        #expect(paragraphs.filter { $0.startsNewPage == true }.map(\.plainText) == ["C", "After", "Next"])
        try #require(paragraphs.count > 3)
        #expect(paragraphs[3].content.first == .columnBreak)
        let saved = try ZIPArchive(data: doc.data())
        let xml = String(decoding: try #require(saved["word/document.xml"]), as: UTF8.self)
        #expect(xml.components(separatedBy: "<w:pageBreakBefore").count == 4)
        #expect(xml.components(separatedBy: "<w:br w:type=\"page\"").count == 2)
        #expect(xml.components(separatedBy: "<w:br w:type=\"column\"").count == 2)
    }

    @Test func odtUsesWordPaperSizeAndMarginsForPagination() throws {
        let page = WordPageSetup(width: 595.35, height: 842, margins: WordMargins(top: 70.9, left: 56.7, bottom: 54, right: 48))
        let doc = WordDocument(blocks: [.paragraph("First"), .pageBreak, .paragraph("Second")], pageSetup: page)
        let archive = try ZIPArchive(data: OpenDocumentCodec.writeWordDocument(doc))
        let xml = String(decoding: try #require(archive["styles.xml"]), as: UTF8.self)
        for value in ["page-width=\"595.35pt\"", "page-height=\"842pt\"", "margin-top=\"70.9pt\"",
                      "margin-left=\"56.7pt\"", "margin-bottom=\"54pt\"", "margin-right=\"48pt\""] {
            #expect(xml.contains("fo:" + value))
        }
    }

    @Test func leadingRunBreakLeavesABlankFirstPageButPageStyleDoesNot() throws {
        for runBreak in [true, false] {
            let text = WordInline.text(WordRun("Second"))
            let para = WordParagraph(content: runBreak ? [.pageBreak, text] : [text], startsNewPage: !runBreak)
            let data = try OpenDocumentCodec.writeWordDocument(WordDocument(blocks: [.paragraph(para)]))
            let archive = try ZIPArchive(data: data)
            let xml = String(decoding: try #require(archive["content.xml"]), as: UTF8.self)
            #expect(xml.contains("<office:text><text:p/>") == runBreak)
            #expect(xml.contains("fo:break-before=\"page\""))
        }
    }

    @Test func hardBreaksSplitAListItemWithoutDuplicatingItsAnchors() throws {
        let first = WordParagraph(content: [
            .text(WordRun("first", commentIDs: [1])), .pageBreak, .text(WordRun("second", commentIDs: [1])),
            .commentReference(1), .columnBreak, .text(WordRun("third"))
        ], list: WordListItem(kind: .numbered), startsNewPage: true, bookmarkName: "Mark")
        let next = WordParagraph(content: [.text(WordRun("fourth"))], list: WordListItem(kind: .numbered))
        let doc = WordDocument(blocks: [.paragraph(first), .paragraph(next), .pageBreak],
                               comments: [WordComment(id: 1, author: "Taylor", blocks: [.paragraph("Review")])])
        let zip = try ZIPArchive(data: OpenDocumentCodec.writeWordDocument(doc))
        let xml = String(decoding: try #require(zip["content.xml"]), as: UTF8.self)
        #expect(!xml.contains("soft-page-break"))
        #expect(xml.contains("fo:break-before=\"column\""))
        #expect(xml.contains("fo:break-before=\"page\""))
        #expect(xml.components(separatedBy: "<text:list-item>").count == 3)
        #expect(xml.components(separatedBy: "<office:annotation ").count == 2)
        var tail = xml[...]
        for token in ["bookmark-start", "office:annotation ", "first", "</text:p>", "second", "annotation-end",
                      "</text:p>", "third", "bookmark-end", "</text:list-item>", "fourth"] {
            let position = try #require(tail.range(of: token))
            tail = tail[position.upperBound...]
        }
        guard case .word(let reopened) = try OpenDocumentCodec.read(data: zip.serialize()) else {
            Issue.record("Expected Word")
            return
        }
        let paras = reopened.blocks.compactMap { if case .paragraph(let para) = $0 { return para }; return nil }
        try #require(paras.count == 5)
        #expect(paras.filter { $0.list != nil }.map(\.plainText) == ["first", "fourth"])
        #expect(paras.filter { $0.startsNewPage == true }.map(\.plainText) == ["first", "second", ""])
        #expect(paras[2].content.first == .columnBreak)
        #expect(paras.first?.bookmarks == ["Mark"])
        #expect(reopened.comments.map(\.plainText) == ["Review"])
    }
}
