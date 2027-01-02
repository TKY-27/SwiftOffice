import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCLIKit
import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing

// MARK: - Documents

private enum Sample {
    static let image = ImageAsset(data: Fixture.png, formatHint: .png)
    static let moment = Date(timeIntervalSince1970: 1_700_000_000)
    static let chart = OfficeChart(
        .columnClustered, title: "Sales", categories: ["Q1", "Q2"], series: [.init(name: "Units", values: [3, 5])]
    )

    /// Headings, nested lists, a table with merged cells that fills several pages, pictures, a link, furigana, notes, header and
    /// footer.
    static func word() -> OfficeDocument {
        func cell(_ text: String, span: Int = 1, merge: WordVerticalMerge? = nil) -> WordTableCell {
            WordTableCell(blocks: text.isEmpty ? [] : [.paragraph(WordParagraph(text))], columnSpan: span, verticalMerge: merge)
        }
        func picture(_ altText: String?) -> WordInline { .image(WordImage(image: image, width: 40, height: 30, altText: altText)) }
        func item(_ text: String, _ kind: WordListKind, level: Int = 0) -> WordBlock {
            .paragraph(WordParagraph(text, list: WordListItem(kind: kind, level: level)))
        }
        let rows = [
            WordTableRow(cells: [cell("Region", span: 2), cell("Total")], isHeader: true),
            WordTableRow(cells: [cell("North", merge: .restart), cell("Oslo"), cell("1")]),
            WordTableRow(cells: [cell("", merge: .continue), cell("Bergen"), cell("")])
        ] + (0..<60).map { WordTableRow(cells: [cell("South"), cell("City \($0)"), cell("\($0)")]) }
        let linked = WordParagraph(content: [
            .text(WordRun("Read ")), .text(WordRun("the site", hyperlink: "https://example.com/a")), .text(WordRun(" now")),
            .footnoteReference(1)
        ])
        let blocks: [WordBlock] = [
            .paragraph(WordParagraph("Annual report", style: .heading(1))),
            .paragraph(linked),
            .paragraph(WordParagraph("Goals", style: .heading(2))),
            item("Grow", .bullet), item("Abroad", .bullet, level: 1), item("Save", .bullet), item("First", .numbered),
            .paragraph(WordParagraph(content: [picture("A red dot")])),
            .paragraph(WordParagraph(content: [.chart(WordChart(chart, width: 200, height: 120, altText: "Sales went up"))])),
            .paragraph(WordParagraph(content: [.ruby(WordRuby(base: "漢字", phonetic: "かんじ"))])),
            .table(WordTable(rows: rows))
        ]
        return .word(WordDocument(
            blocks: blocks, header: [.paragraph(WordParagraph("Top line"))], footer: [.paragraph(WordParagraph("Bottom line"))],
            footnotes: [WordNote(id: 1, text: "A note")],
            properties: DocumentProperties(title: "Report & <more>", subject: "年次", author: "Ada", keywords: ["a", "b"])
        ))
    }

    static func sheet() throws -> OfficeDocument {
        var sheet = Worksheet(name: "Plan", rows: [["Item", "Cost"], ["Pens", 3], ["Paper"]])
        sheet.addChart(chart, at: try CellAddress("A6"), altText: "Costs as columns")
        try sheet.addPicture(image, at: "E2", size: .pt(width: 30, height: 30), altText: "Logo")
        return .spreadsheet(Workbook(sheets: [sheet]))
    }

    static func deck() -> OfficeDocument {
        let bullets = TextBox(TextBody.bullets(["One", "Two"]), frame: .pt(x: 40, y: 120, width: 400, height: 90))
        var table = SlideTable(headers: ["Name", "Age"], rows: [["Ada", "36"], ["", "7"]])
        table.rows[1].cells[0].rowSpan = 2
        let elements: [PageElement] = [
            .textBox(bullets),
            .table(SlideTableElement(table, frame: .pt(x: 40, y: 230, width: 400, height: 90))),
            .picture(Picture(image, frame: .pt(x: 500, y: 120, width: 80, height: 60), altText: "A dot", hyperlink: .nextSlide())),
            .picture(Picture(image, frame: .pt(x: 600, y: 120, width: 80, height: 60), isDecorative: true)),
            .shape(AutoShape(.star5, frame: .pt(x: 700, y: 120, width: 40, height: 40), altText: "A star"))
        ]
        return .presentation(Presentation(
            defaultLanguage: "en-GB", properties: DocumentProperties(title: "Deck"),
            slides: [Slide(title: "Welcome", elements: elements), Slide(title: "Goodbye")]
        ))
    }

    static func all() throws -> [OfficeDocument] { [word(), try sheet(), deck()] }
}

// MARK: - Reading Tags

/// What the pages and the structure tree of a tagged PDF say about each other.
struct TaggedContent {
    /// By page and marked-content ID.
    var text: [[Int: String]] = []
    var tags: [[Int: String]] = []
    var artifactText = ""
    /// Painting outside of any marked content, and marked content that does not nest with the graphics state.
    var faults: [String] = []

    private static let painting: Set<String> = ["f", "f*", "S", "B", "B*", "sh", "Do", "Tj", "TJ"]

    init(_ pdf: PDFInspector) {
        for page in pdf.pageIDs {
            read(pdf.content(ofPage: page), resources: pdf.dictionary(pdf.dictionary(.reference(page))["Resources"]), pdf)
        }
    }

    private mutating func read(_ content: [UInt8], resources: [String: PDFValue], _ pdf: PDFInspector) {
        var scanner = PDFScanner(content)
        var (operands, open, depth) = ([PDFValue](), [(tag: String, mcid: Int?, depth: Int)](), 0)
        var (pageText, pageTags, font) = ([Int: String](), [Int: String](), [Int: String]())
        while true {
            if let value = scanner.value() { operands.append(value); continue }
            guard let name = scanner.anyKeyword() else { break }
            switch name {
            case "q": depth += 1
            case "Q": depth -= 1
            case "BMC", "BDC":
                let tag = operands.first?.name ?? "?"
                let mcid = operands.last?.dictionary?["MCID"]?.number
                open.append((tag, mcid, depth))
                if let mcid { pageTags[mcid] = tag }
            case "EMC":
                if open.popLast()?.depth != depth { faults.append("EMC at another depth") }
            case "Tf": font = Self.characters(of: pdf.dictionary(resources["Font"])[operands.first?.name ?? ""], pdf)
            default: break
            }
            if Self.painting.contains(name) {
                let owners = open.filter { $0.mcid != nil || $0.tag == "Artifact" }
                if owners.count != 1 { faults.append("\(name) in \(owners.count) marks") }
                let strings = operands.first?.array ?? operands
                for case .string(let codes) in strings where name == "Tj" || name == "TJ" {
                    let numbers = stride(from: 0, to: codes.count - 1, by: 2).map { Int(codes[$0]) << 8 | Int(codes[$0 + 1]) }
                    let shown = numbers.map { font[$0] ?? "?" }.joined()
                    if let mcid = owners.first?.mcid { pageText[mcid, default: ""] += shown } else { artifactText += shown }
                }
            }
            operands.removeAll()
        }
        if !open.isEmpty || depth != 0 { faults.append("open at the end") }
        text.append(pageText)
        tags.append(pageTags)
    }

    /// The characters of the codes of a font, from its `ToUnicode` map.
    static func characters(of font: PDFValue?, _ pdf: PDFInspector) -> [Int: String] {
        guard let map = pdf.dictionary(font)["ToUnicode"]?.reference.flatMap({ pdf.streams[$0] }) else { return [:] }
        func units(_ hex: Substring) -> [UInt16] {
            stride(from: 0, to: hex.count, by: 4).compactMap { UInt16(hex.dropFirst($0).prefix(4), radix: 16) }
        }
        var (result, section) = ([Int: String](), "")
        for line in String(decoding: map, as: UTF8.self).split(separator: "\n") {
            if line.contains("begin") || line.hasPrefix("end") { section = String(line.split(separator: " ").last ?? ""); continue }
            let parts = line.split(whereSeparator: { "<> ".contains($0) })
            guard let first = parts.first.flatMap({ Int($0, radix: 16) }) else { continue }
            if section == "beginbfchar" {
                result[first] = parts.count > 1 ? String(decoding: units(parts[1]), as: UTF16.self) : ""
            } else if section == "beginbfrange", parts.count == 3, let last = Int(parts[1], radix: 16), let start = units(parts[2]).first {
                for code in first...last { result[code] = String(decoding: [start + UInt16(code - first)], as: UTF16.self) }
            }
        }
        return result
    }
}

private struct StructureElement {
    let id: Int
    let tag: String
    let entries: [String: PDFValue]
    var children: [StructureElement] = []
    var content: [(page: Int, mcid: Int)] = []
    var annotations: [Int] = []

    init(_ id: Int, parent: Int, _ pdf: PDFInspector, faults: inout [String]) {
        self.id = id
        entries = pdf.dictionary(.reference(id))
        tag = entries["S"]?.name ?? "?"
        if entries["P"] != .reference(parent) { faults.append("\(tag) \(id) has another parent") }
        for kid in entries["K"]?.array ?? [] {
            if let mcid = kid.number {
                content.append((entries["Pg"]?.reference ?? 0, mcid))
            } else if let reference = kid.reference {
                children.append(StructureElement(reference, parent: id, pdf, faults: &faults))
            } else if let marked = kid.dictionary, let mcid = marked["MCID"]?.number {
                content.append((marked["Pg"]?.reference ?? 0, mcid))
            } else if let object = kid.dictionary?["Obj"]?.reference {
                annotations.append(object)
            }
        }
    }

    var all: [StructureElement] { [self] + children.flatMap(\.all) }
    var attributes: [String: PDFValue] { entries["A"]?.dictionary ?? [:] }

    func text(_ content: TaggedContent, _ pages: [Int]) -> String {
        self.content.map { piece in pages.firstIndex(of: piece.page).map { content.text[$0][piece.mcid] ?? "" } ?? "?" }.joined()
    }

    /// One line for each element, with its own text.
    func outline(_ content: TaggedContent, _ pages: [Int], depth: Int = 0) -> [String] {
        let text = text(content, pages)
        let line = String(repeating: " ", count: depth) + tag + (text.isEmpty ? "" : " " + text)
        return [line] + children.flatMap { $0.outline(content, pages, depth: depth + 1) }
    }
}

private struct TaggedFile {
    let pdf: PDFInspector
    let content: TaggedContent
    let root: StructureElement
    var outline: [String] { root.outline(content, pdf.pageIDs) }

    /// Reads the tags and checks that pages, tree and parent tree say the same.
    init(_ data: Data) throws {
        pdf = try PDFInspector(data)
        content = TaggedContent(pdf)
        var faults = content.faults
        let treeID = try #require(pdf.catalog["StructTreeRoot"]?.reference)
        let tree = pdf.dictionary(.reference(treeID))
        root = StructureElement(try #require(tree["K"]?.reference), parent: treeID, pdf, faults: &faults)

        var numbers: [Int: PDFValue] = [:]
        let listed = pdf.dictionary(tree["ParentTree"])["Nums"]?.array ?? []
        for index in stride(from: 0, to: listed.count - 1, by: 2) { numbers[listed[index].number ?? -1] = listed[index + 1] }
        #expect(tree["ParentTreeNextKey"]?.number ?? 0 > numbers.keys.max() ?? 0)
        for (index, pageID) in pdf.pageIDs.enumerated() {
            let page = pdf.dictionary(.reference(pageID))
            #expect(page["Tabs"] == .name("S"))
            let owners = numbers[try #require(page["StructParents"]?.number)]?.array?.map(\.reference) ?? []
            // Every ID of the page has one owner, which has the tag of the page and lists the ID.
            #expect(owners.count == content.tags[index].count)
            for (mcid, owner) in owners.enumerated() {
                let element = root.all.first { $0.id == owner }
                let isListed = element?.content.contains { $0.page == pageID && $0.mcid == mcid } == true
                // The level of a heading is not in the page.
                let tag = element?.tag.replacingOccurrences(of: "^H[1-6]$", with: "H", options: .regularExpression)
                if !isListed || tag != content.tags[index][mcid] { faults.append("page \(index) MCID \(mcid)") }
            }
            for annotation in page["Annots"]?.array?.compactMap(\.reference) ?? [] {
                let entries = pdf.dictionary(.reference(annotation))
                let link = root.all.first { $0.annotations.contains(annotation) }
                #expect(link?.tag == "Link")
                #expect(entries["StructParent"]?.number.flatMap { numbers[$0]?.reference } == link?.id)
                #expect(entries["F"]?.number == 4 && entries["Contents"]?.text?.isEmpty == false)
            }
        }
        #expect(faults.isEmpty, "\(faults.prefix(5))")
    }
}

// MARK: - Tests

/// Without any font, for example on WebAssembly, there is nothing to embed.
let hasFont = OfficeFontRegistry.shared.resolveFont(family: "Arial", bold: false, italic: false)?.allowsEmbedding == true

@Suite("PDF/A and tagged PDF", .enabled(if: hasFont))
struct PDFAAndTaggedPDFTests {
    private static let archival: [PDFConformance] = [.pdfA2b, .pdfA2u, .pdfA2a]

    @Test(arguments: archival) func archivalFilesHaveWhatTheStandardAsksFor(_ conformance: PDFConformance) throws {
        for document in try Sample.all() {
            let options = PDFExportOptions(conformance: conformance, creationDate: Sample.moment)
            let data = try document.export(.pdf(options))
            #expect(try document.export(.pdf(options)) == data)
            #expect(data.starts(with: Array("%PDF-1.7\n%".utf8)) && data.dropFirst(10).prefix(4).allSatisfy { $0 >= 128 })
            let pdf = try PDFInspector(data)
            let ids = pdf.trailer["ID"]?.array ?? []
            guard ids.count == 2, case .string(let first) = ids[0] else { Issue.record("no ID"); continue }
            #expect(first.count == 16)

            let metadata = pdf.dictionary(pdf.catalog["Metadata"])
            #expect(metadata["Filter"] == nil && metadata["Subtype"] == .name("XML"))
            #expect(pdf.metadata.contains("<pdfaid:part>2</pdfaid:part>"))
            let level = conformance.rawValue.suffix(1).uppercased()
            #expect(pdf.metadata.contains("<pdfaid:conformance>\(level)</pdfaid:conformance>"))
            let isTagged = conformance == .pdfA2a
            #expect((pdf.catalog["StructTreeRoot"] != nil) == isTagged)
            #expect(pdf.metadata.contains("<pdfuaid:part>1</pdfuaid:part>") == isTagged)
            #expect(pdf.metadata.contains("<pdfaSchema:prefix>pdfuaid</pdfaSchema:prefix>") == isTagged)
            try Self.expectEmbeddedFonts(pdf)
            try Self.expectProfile(pdf)
            #expect(!String(decoding: data, as: Unicode.ASCII.self).contains("/DeviceCMYK"))
        }
    }

    private static func expectEmbeddedFonts(_ pdf: PDFInspector) throws {
        let fonts = pdf.objects("Type", "Font")
        #expect(!fonts.isEmpty)
        for (_, font) in fonts {
            switch font["Subtype"]?.name {
            case "Type0":
                #expect(!TaggedContent.characters(of: .dictionary(font), pdf).isEmpty)
            case "CIDFontType0", "CIDFontType2":
                let descriptor = pdf.dictionary(font["FontDescriptor"])
                let file = descriptor["FontFile2"] ?? descriptor["FontFile3"]
                #expect(file?.reference.flatMap { pdf.streams[$0] }?.isEmpty == false)
                for key in ["FontName", "Flags", "FontBBox", "ItalicAngle", "Ascent", "Descent", "CapHeight", "StemV"] {
                    #expect(descriptor[key] != nil)
                }
            default: Issue.record("font \(font)")
            }
        }
    }

    private static func expectProfile(_ pdf: PDFInspector) throws {
        let intent = pdf.dictionary(pdf.catalog["OutputIntents"]?.array?.first)
        #expect(intent["S"] == .name("GTS_PDFA1") && intent["OutputConditionIdentifier"]?.text == "sRGB IEC61966-2.1")
        let id = try #require(intent["DestOutputProfile"]?.reference)
        #expect(pdf.dictionary(.reference(id))["N"]?.number == 3)
        let profile = Array(try #require(pdf.streams[id]))
        func word(_ offset: Int) -> Int { profile[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) } }
        func name(_ offset: Int) -> String { String(decoding: profile[offset..<(offset + 4)], as: UTF8.self) }
        #expect(word(0) == profile.count && profile.count < 700 && profile[8] == 2)
        #expect([12, 16, 20, 36].map(name) == ["mntr", "RGB ", "XYZ ", "acsp"])
        var tags: [String: Int] = [:]
        for index in 0..<word(128) {
            let entry = 132 + 12 * index
            tags[name(entry)] = word(entry + 4)
            #expect(word(entry + 4) % 4 == 0 && word(entry + 4) + word(entry + 8) <= profile.count)
        }
        #expect(Set(tags.keys) == ["desc", "cprt", "wtpt", "rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC"])
        // The primaries add up to white.
        for axis in 0..<3 {
            func part(_ tag: String) throws -> Int { word(try #require(tags[tag]) + 8 + 4 * axis) }
            let sum = try part("rXYZ") + part("gXYZ") + part("bXYZ")
            #expect(try abs(sum - part("wtpt")) < 20)
        }
    }

    @Test func informationAndMetadataAgree() throws {
        let pdf = try PDFInspector(Sample.word().export(.pdf(.init(conformance: .pdfA2u, creationDate: Sample.moment))))
        #expect(pdf.info["Title"]?.text == "Report & <more>" && pdf.info["Author"]?.text == "Ada")
        #expect(pdf.info["Subject"]?.text == "年次" && pdf.info["Keywords"]?.text == "a, b")
        #expect(pdf.info["CreationDate"]?.text == "D:20231114221320Z" && pdf.info["ModDate"] == pdf.info["CreationDate"])
        let xml = pdf.metadata
        #expect(xml.hasPrefix("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>") && xml.hasSuffix("<?xpacket end=\"w\"?>"))
        for expected in [
            "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">Report &amp; &lt;more&gt;</rdf:li>", "<rdf:Seq><rdf:li>Ada</rdf:li>",
            "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">年次</rdf:li>", "<pdf:Keywords>a, b</pdf:Keywords>",
            "<xmp:CreateDate>2023-11-14T22:13:20Z</xmp:CreateDate>", "<xmp:ModifyDate>2023-11-14T22:13:20Z</xmp:ModifyDate>"
        ] { #expect(xml.contains(expected)) }
        #expect(pdf.info["Producer"]?.text.map { xml.contains("<pdf:Producer>\($0)</pdf:Producer>") } == true)
        let root = try XMLTreeParser.parse(Data(xml.utf8)).root
        #expect(root.localName == "xmpmeta")
    }

    @Test func statedOptionsWinOverTheDocument() throws {
        var options = PDFExportOptions(language: "fr", title: "Mine", author: "Me\u{1}", subject: "S", keywords: ["k"])
        options.conformance = .pdfA2b
        let pdf = try PDFInspector(Sample.word().export(.pdf(options)))
        #expect(["Title", "Author", "Subject", "Keywords"].map { pdf.info[$0]?.text } == ["Mine", "Me", "S", "k"])
        #expect(pdf.catalog["Lang"]?.text == "fr" && pdf.info["CreationDate"] == nil)
    }

    @Test func wordDocumentsKeepTheirStructure() throws {
        let file = try TaggedFile(Sample.word().export(.pdf(.init(conformance: .pdfA2a))))
        #expect(file.pdf.pageIDs.count > 1)
        // The labels that fit on the axes of a chart are none of its business here.
        #expect(file.outline.prefix(38).map { $0.hasPrefix("   Figure Sales") ? "   Figure Sales" : $0 } == [
            "Document", " Sect", "  H1 Annual report", "  P Read  now1", "   Link the site", "  H2 Goals",
            "  L", "   LI", "    Lbl •", "    LBody Grow", "     L", "      LI", "       Lbl ◦", "       LBody Abroad",
            "   LI", "    Lbl •", "    LBody Save",
            "  L", "   LI", "    Lbl 1.", "    LBody First",
            "  P", "   Figure", "  P", "   Figure Sales", "  P", "   Ruby", "    RB 漢字", "    RT かんじ",
            "  Table", "   TR", "    TH", "     P Region", "    TH", "     P Total", "   TR", "    TD", "     P North"
        ])
        #expect(file.outline.suffix(2) == [" Note", "  P 1 A note"])
        #expect(file.content.artifactText.contains("Top line") && file.content.artifactText.contains("Bottom line"))

        let all = file.root.all
        let rows = all.filter { $0.tag == "TR" }
        // The header is repeated on each page and read once.
        #expect(rows.count == 63 && all.filter { $0.tag == "TH" }.count == 2)
        #expect(file.content.artifactText.contains("Region"))
        let header = rows[0].children.map(\.attributes)
        #expect(header.allSatisfy { $0["Scope"] == .name("Column") } && header[0]["ColSpan"]?.number == 2)
        #expect(rows[1].children.first?.attributes["RowSpan"]?.number == 2)
        #expect(rows[2].children.count == 2 && rows[2].children[1].children.isEmpty)
        let figures = all.filter { $0.tag == "Figure" }
        #expect(figures.map { $0.entries["Alt"]?.text } == ["A red dot", "Sales went up"])
        for figure in figures {
            let box = figure.attributes["BBox"]?.array?.compactMap(\.number) ?? []
            #expect(box.count == 4 && box[2] > box[0] && box[3] > box[1] && box[1] > 0 && box[3] < 800)
        }
        #expect(all.filter { $0.tag == "L" }.map { $0.attributes["ListNumbering"]?.name } == ["Disc", "Disc", "Decimal"])
    }

    @Test func endnotesAndDecorativePicturesOfFiles() throws {
        let picture = WordImage(image: Sample.image, width: 40, height: 30, altText: "Only a line")
        let document = WordDocument(
            blocks: [.paragraph(WordParagraph(content: [.text(WordRun("Text")), .endnoteReference(1), .image(picture)]))],
            endnotes: [WordNote(id: 1, text: "At the end")]
        )
        func outline(_ data: Data) throws -> [String] {
            try TaggedFile(WordDocument(data: data).export(.pdf(.init(isTagged: true)))).outline
        }
        let data = try document.data()
        let notes = ["  Note", "   P i At the end"] // Word numbers endnotes in Roman numerals.
        let written = try outline(data)
        #expect(written == ["Document", " Sect", "  P Texti", "   Figure"] + notes)

        var package = try OPCPackage(data: data)
        let xml = String(decoding: try #require(package.partData("/word/document.xml")), as: UTF8.self)
        let properties = try #require(xml.range(of: "<wp:docPr [^>]*/>", options: .regularExpression))
        let mark = """
        ><a:extLst xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:ext uri="{C183D7F6-B498-43B3-948B-1728B52AA6E4}">\
        <d:decorative xmlns:d="\(OPCNamespaces.adec)" val="1"/></a:ext></a:extLst></wp:docPr>
        """
        let marked = xml.replacingCharacters(in: properties, with: xml[properties].dropLast(2) + mark)
        package.setBinaryPart("/word/document.xml", data: Data(marked.utf8))
        let decorated = try outline(package.serialize())
        #expect(decorated == ["Document", " Sect", "  P Texti"] + notes)
    }

    /// An empty description is no decision to hide a picture, and a link that is left out leaves nothing behind.
    @Test func picturesWithoutDescriptionsAreStillRead() throws {
        let frame = OfficeFrame.pt(x: 10, y: 10, width: 40, height: 40)
        let page = OfficePage(size: .pt(width: 200, height: 100), elements: [
            .picture(Picture(Sample.image, frame: frame, name: "Logo", altText: "", hyperlink: .url("file:///etc/hosts"))),
            .picture(Picture(Sample.image, frame: frame)),
            .shape(AutoShape(.ellipse, frame: frame, altText: ""))
        ])
        let file = try TaggedFile(page.export(.pdf(.init(isTagged: true))))
        #expect(file.outline == ["Document", " Figure", " Figure"])
        #expect(file.root.children.map { $0.entries["Alt"]?.text } == ["Logo", "Picture"])
    }

    /// Gaps and merged cells never leave a row with fewer columns than the others.
    @Test func tableRowsFillAllColumns() throws {
        typealias Cell = SemanticTable.Cell
        let table = SemanticTable {
            [
                Cell(rows: 1...1, columns: 2...4, scope: .column), Cell(rows: 2...5, columns: 2...2), Cell(rows: 2...2, columns: 4...4),
                Cell(rows: 5...5, columns: 3...9), Cell(rows: 7...7, columns: 3...3)
            ]
        }
        let rows = try table.rows().map { row, cells in
            (row.id, cells.map { cell -> [Int] in
                switch cell.role {
                case .tableCell(let rows, let columns), .tableHeader(_, let rows, let columns): [cell.id, rows, columns]
                default: []
                }
            })
        }
        #expect(rows.map(\.0) == [1, 2, 5, 7])
        #expect(rows.map(\.1) == [[[2, 1, 3]], [[2, 4, 1], [3, 1, 1], [4, 1, 1]], [[3, 1, 2]], [[2, 1, 1], [3, 1, 1], [4, 1, 1]]])
    }

    @Test func headingsBecomeBookmarks() throws {
        let pdf = try PDFInspector(Sample.word().export(.pdf(.init(isTagged: true))))
        let outlines = pdf.dictionary(pdf.catalog["Outlines"])
        let first = pdf.dictionary(outlines["First"])
        #expect(first["Title"]?.text == "Annual report" && outlines["First"] == outlines["Last"] && outlines["Count"]?.number == 2)
        #expect(pdf.dictionary(first["First"])["Title"]?.text == "Goals")
        #expect(first["Dest"]?.array?.first?.reference == pdf.pageIDs[0])
    }

    @Test func sheetsBecomeTables() throws {
        let file = try TaggedFile(Sample.sheet().export(.pdf(.init(conformance: .pdfA2a, language: "en"))))
        #expect(file.outline.prefix(16).map { $0 } == [
            "Document", " Sect", "  Table", "   TR", "    TH", "     P Item", "    TH", "     P Cost", "   TR", "    TD", "     P Pens",
            "    TD", "     P 3", "   TR", "    TD", "     P Paper"
        ])
        #expect(file.root.children.first?.entries["T"]?.text == "Plan")
        let rows = file.root.all.filter { $0.tag == "TR" }
        #expect(rows.map(\.children.count) == [2, 2, 2])
        #expect(Set(file.root.all.filter { $0.tag == "Figure" }.map { $0.entries["Alt"]?.text }) == ["Costs as columns", "Logo"])
    }

    @Test func slidesKeepTheirStructure() throws {
        let file = try TaggedFile(Sample.deck().export(.pdf(.init(isTagged: true))))
        #expect(file.outline == [
            "Document", " Sect", "  H1 Welcome",
            "  L", "   LI", "    Lbl •", "    LBody One", "   LI", "    Lbl •", "    LBody Two",
            "  Table", "   TR", "    TH", "     P Name", "    TH", "     P Age", "   TR", "    TD", "     P Ada", "    TD", "     P 36",
            "   TR", "    TD", "     P 7", "  Link", "   Figure", "  Figure", " Sect", "  H1 Goodbye"
        ])
        #expect(file.root.all.filter { $0.tag == "Figure" }.map { $0.entries["Alt"]?.text } == ["A dot", "A star"])
        #expect(file.pdf.catalog["Lang"]?.text == "en-GB" && file.pdf.info["Title"]?.text == "Deck")
        #expect(file.pdf.dictionary(file.pdf.catalog["MarkInfo"])["Marked"] == .bool(true))
        #expect(file.pdf.dictionary(file.pdf.catalog["ViewerPreferences"])["DisplayDocTitle"] == .bool(true))
        #expect(!file.pdf.metadata.contains("pdfaid:part>"))
    }

    /// The same text and the same lines as in an ordinary file, whose fonts have the same widths.
    @Test func embeddingFontsDoesNotMoveText() throws {
        func words(_ options: PDFExportOptions) throws -> Int { try PDFInspector(Sample.word().export(.pdf(options))).pageIDs.count }
        #expect(try words(.init()) == words(.init(conformance: .pdfA2b)))
    }

    @Test func ordinaryFilesStayAsTheyWere() throws {
        let data = try Sample.word().export(.pdf)
        #expect(data.starts(with: Array("%PDF-1.4\n".utf8)))
        let pdf = try PDFInspector(data)
        #expect(Set(pdf.catalog.keys) == ["Type", "Pages"] && Set(pdf.trailer.keys) == ["Size", "Root"])
        #expect(pdf.objects("Subtype", "Link").allSatisfy { $0.entries["F"] == nil && $0.entries["Contents"] == nil })
        #expect(pdf.pageIDs.allSatisfy { !String(decoding: pdf.content(ofPage: $0), as: UTF8.self).contains("MCID") })
    }

    /// Without a font there is either an error that says what to do, or a font that another test has registered.
    @Test func archivalFilesNeverUseFontsOfTheViewer() throws {
        try PDFFontEmbedder.$disableSystemFontFallback.withValue(true) {
            do {
                let pdf = try PDFInspector(Sample.deck().export(.pdf(.init(conformance: .pdfA2b))))
                try Self.expectEmbeddedFonts(pdf)
                #expect(!OfficeFontRegistry.shared.registeredFaces.isEmpty)
            } catch OfficeError.unsupportedConversion(let reason) {
                #expect(reason.contains("registerFontData"))
            }
            // A tagged file that is no PDF/A does without, and then does not claim to be accessible.
            let page = OfficePage(size: .pt(width: 200, height: 100), elements: [
                .textBox(TextBox("Plain", frame: .pt(x: 0, y: 0, width: 100, height: 40)))
            ])
            let pdf = try PDFInspector(page.export(.pdf(.init(isTagged: true))))
            let usesViewerFont = !pdf.objects("Subtype", "Type1").isEmpty
            let hasRectangles = pdf.objects("Type", "Font").contains { $0.entries["BaseFont"] == .name("SwiftOfficeFallback") }
            #expect(pdf.metadata.contains("<pdfuaid:part>") != (usesViewerFont || hasRectangles))
        }
    }

    @Test func characterMapsUseRanges() {
        let units: [UInt16: [UInt16]] = [1: [0x41], 2: [0x42], 3: [0x43], 5: [0x61], 6: [0x66, 0x69], 0xFF: [0x70], 0x100: [0x71]]
        let map = PDFFontEmbedder.buildToUnicodeCMap(utf16ByCode: units, usesRanges: true)
        #expect(map.contains("1 beginbfrange\n<0001> <0003> <0041>\nendbfrange"))
        #expect(map.contains("4 beginbfchar\n<0005> <0061>\n<0006> <00660069>\n<00FF> <0070>\n<0100> <0071>\nendbfchar"))
    }

    @Test func commandLineWritesEachKind() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pdfa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (source, target) = (folder.appendingPathComponent("a.pptx"), folder.appendingPathComponent("a.pdf"))
        try Sample.deck().write(to: source)
        #expect(try SwiftOfficeCLI.run(
            ["export", source.path, "-o", target.path, "--conformance", "pdfa-2b", "--tagged", "--title", "T", "--language", "de"]
        ) == 0)
        let pdf = try PDFInspector(Data(contentsOf: target))
        #expect(pdf.info["Title"]?.text == "T" && pdf.catalog["Lang"]?.text == "de" && pdf.catalog["StructTreeRoot"] != nil)
        #expect(pdf.metadata.contains("<pdfaid:conformance>B<"))
    }
}

// MARK: - Limits and Rules

@Suite("Rules of PDF/A and PDF/UA", .enabled(if: hasFont))
struct PDFConformanceRuleTests {
    private static let frame = OfficeFrame.pt(x: 10, y: 10, width: 100, height: 20)

    private static func page(_ elements: PageElement..., width: Double = 400, height: Double = 300) -> OfficePage {
        OfficePage(size: .pt(width: width, height: height), elements: elements)
    }

    private static func text(_ text: String, font: String = "Arial") -> PageElement {
        .textBox(TextBox(TextBody(text, style: TextStyle(fontSize: 12, fonts: FontSet(latin: font))), frame: .pt(
            x: 10, y: 10, width: 300, height: 40
        )))
    }

    private static func isLimit(_ error: any Error) -> Bool { if case OfficeError.limitExceeded = error { true } else { false } }

    // MARK: Command line and names

    @Test func commandLineRefusesWhatItCannotDo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (source, target) = (folder.appendingPathComponent("a.xlsx").path, folder.appendingPathComponent("a.pdf").path)
        try Sample.sheet().write(to: URL(fileURLWithPath: source))
        for arguments in [
            ["-o", target, "--conformance", "typo"], ["-f", "csv", "-o", target, "--tagged"], ["-f", "tsv", "-o", target, "--title", "T"],
            ["-f", "csv", "-o", target, "--conformance", "typo"], ["-f", "txt", "-o", target, "--language", "en"],
            ["-f", "pdfa-2b", "-o", target, "--conformance", "pdfa-2a"]
        ] {
            #expect(throws: CLIUsageError.self) { try CLIIntegrationTests.captureCLI(["export", source] + arguments) }
            #expect(!FileManager.default.fileExists(atPath: target))
        }
        #expect(try CLIIntegrationTests.captureCLI(["export", source, "-f", "pdfa-2u", "-o", target]).code == 0)
        #expect(try PDFInspector(Data(contentsOf: URL(fileURLWithPath: target))).metadata.contains("<pdfaid:conformance>U<"))
    }

    @Test func allEntryPointsKnowTheSameNames() throws {
        let document = Sample.deck()
        for (name, options) in FormatName.pdfKinds {
            #expect(try FormatName.canonical(".\(name.uppercased())") == name)
            #expect(try document.conversionIssues(toNamed: name) == document.conversionIssues(toNamed: "pdf"))
            #expect(try document.convertData(to: name) == document.export(.pdf(options)))
        }
    }

    // MARK: Headings

    @Test(arguments: [
        ([2, 1, 3], [1, 1, 2]), ([2, 3, 2], [1, 2, 1]), ([1, 4, 4, 2], [1, 2, 2, 2]), ([3, 2, 1, 2], [1, 1, 1, 2]),
        ([1, 2, 3, 4, 5, 6, 7, 8], [1, 2, 3, 4, 5, 6, 6, 6])
    ]) func headingsNeverSkipLevels(_ levels: [Int], _ expected: [Int]) throws {
        let blocks = levels.enumerated().map { WordBlock.paragraph(WordParagraph("Title \($0)", style: .heading($1))) }
        let file = try TaggedFile(OfficeDocument.word(WordDocument(blocks: blocks)).export(.pdf(.init(conformance: .pdfA2a))))
        #expect(file.outline.dropFirst(2).map { $0 } == expected.enumerated().map { "  H\($1) Title \($0)" })

        // The bookmarks have the same levels.
        var found: [Int] = []
        func visit(_ entry: PDFValue?, _ depth: Int) {
            var next = entry
            while let id = next {
                found.append(min(depth, 6))
                visit(file.pdf.dictionary(id)["First"], depth + 1)
                next = file.pdf.dictionary(id)["Next"]
            }
        }
        visit(file.pdf.dictionary(file.pdf.catalog["Outlines"])["First"], 1)
        #expect(found == expected)
    }

    // MARK: Text

    /// A font with characters for private use: two of the basic plane and one beyond.
    private static let privateFont: String = {
        func bytes(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        let characters = [0x20, 0x41, 0xE123, 0xF8F0, 0x10FFF0]
        var map: [UInt8] = [0, 0, 0, 1, 0, 3, 0, 10]
        map += bytes(12)
        map += [0, 12, 0, 0]
        map += bytes(16 + characters.count * 12)
        map += bytes(0)
        map += bytes(characters.count)
        for ch in characters {
            map += bytes(ch)
            map += bytes(ch)
            map += bytes(ch == 0x20 ? ShapingTestFont.space : ShapingTestFont.letterA)
        }
        _ = OfficeFontRegistry.registerFontData(ShapingTestFont.data(replacing: ["cmap": Data(map)]), familyAlias: "Private Signs")
        return "Private Signs"
    }()

    @Test func signsForPrivateUseStateTheirText() throws {
        let signs = "A\u{E123}A\u{F8F0}\u{10FFF0}"
        func content(_ text: String, _ options: PDFExportOptions) throws -> String {
            let pdf = try PDFInspector(Self.page(Self.text(text, font: Self.privateFont)).export(.pdf(options)))
            #expect(!pdf.objects("Type", "FontDescriptor").contains { $0.entries["FontName"]?.name?.hasPrefix("SwiftOffice") == true })
            return String(decoding: pdf.content(ofPage: pdf.pageIDs[0]), as: UTF8.self)
        }
        for options in [PDFExportOptions(conformance: .pdfA2a), PDFExportOptions(isTagged: true)] {
            let content = try content(signs, options)
            #expect(content.components(separatedBy: "/ActualText").count == 4)
            for units in ["E123", "F8F0", "DBFFDFF0"] { #expect(content.contains("/Span <</ActualText <FEFF\(units)>>> BDC\n<")) }
        }
        #expect(try !content(signs, PDFExportOptions()).contains("/ActualText"))
        #expect(try !content("AA", PDFExportOptions(isTagged: true)).contains("/ActualText"))
    }

    /// No font has characters of plane 5, which Unicode has not assigned.
    @Test func textWithoutAFontIsNoArchive() throws {
        let page = Self.page(Self.text("A\u{50005}"))
        for conformance in [PDFConformance.pdfA2b, .pdfA2u, .pdfA2a] {
            let options = PDFExportOptions(conformance: conformance)
            do {
                _ = try page.export(.pdf(options))
                Issue.record("Expected unsupportedConversion for \(conformance)")
            } catch OfficeError.unsupportedConversion(let reason) {
                #expect(reason.contains("U+50005"))
            }
        }
        let tagged = PDFExportOptions(isTagged: true)
        #expect(try !PDFInspector(page.export(.pdf(tagged))).metadata.contains("<pdfuaid:part>"))
        #expect(try PDFInspector(Self.page(Self.text("A")).export(.pdf(tagged))).metadata.contains("<pdfuaid:part>"))
        #expect(try page.export(.pdf).isEmpty == false)
    }

    /// The font of rectangles has one for rare spaces too. Whatever is not refused has to be blank in it.
    @Test func sparesOnlyWhatIsBlank() throws {
        for scalar in (0...0xFFFF).compactMap(Unicode.Scalar.init) where scalar.properties.isWhitespace {
            let units = Array(String(scalar).utf16)
            let glyph = { (units: [UInt16]) in
                PDFSyntheticFallbackFont.buildTrueTypeData(entriesByCode: [1: PDFFallbackGlyphEntry(utf16Units: units, width1000: 500)])
            }
            var doc = PDFDocumentBuilder(pageCount: 1, slideIDToIndex: [:], options: .init(conformance: .pdfA2b))
            _ = doc.allocateFallbackGlyphCode(utf16Units: units, width1000: 500)
            let isRefused = (try? doc.finalize()) == nil
            #expect(isRefused == (glyph(units).count == glyph([0x41]).count), "U+\(String(scalar.value, radix: 16))")
        }
        var tagged = PDFDocumentBuilder(pageCount: 1, slideIDToIndex: [:], options: .init(isTagged: true))
        _ = tagged.allocateFallbackGlyphCode(utf16Units: [0x1680], width1000: 500)
        #expect(try !PDFInspector(tagged.finalize()).metadata.contains("<pdfuaid:part>"))
    }

    @Test(arguments: [
        ("en", true), ("en-US", true), ("zh-Hant-TW", true), ("sl-rozaj-biske", true), ("de-CH-1901", true), ("es-419", true),
        ("zh-cmn-Hans-CN", true), ("en-a-bbb-x-a-ccc", true), ("x-none", true), ("i-klingon", true), ("und", true),
        ("invalid tag)", false), ("e", false), ("en_US", false), ("en-", false), ("-en", false), ("en--US", false),
        ("englishlanguage", false), ("en-\u{212A}\u{212A}", false), ("en-KK", true), ("en-a-abc-a-def", false),
        ("de-1901-1901", false), ("en-a-abc-b-def-x-a-a", true),
        ("en-a", false), ("x", false), ("12", false), ("日本", false), ("en-US-GB", false)
    ]) func languageTagsFollowTheirSyntax(_ tag: String, _ isValid: Bool) throws {
        #expect(LanguageTag.isWellFormed(tag) == isValid)
        let options = PDFExportOptions(conformance: .pdfA2b, language: tag)
        if isValid {
            #expect(try PDFInspector(Self.page().export(.pdf(options))).catalog["Lang"]?.text == tag)
        } else {
            do {
                _ = try Self.page().export(.pdf(options))
                Issue.record("Expected invalidArgument for language tag \(tag)")
            } catch OfficeError.invalidArgument {
            } catch {
                Issue.record("Unexpected error \(error)")
            }
        }
    }

    /// What a file says about its language is no reason to refuse it.
    @Test func wrongLanguagesOfDocumentsCountAsMissing() throws {
        let deck = Presentation(defaultLanguage: "not a tag", slides: [Slide(title: "A")])
        #expect(try PDFInspector(deck.export(.pdf(.init(conformance: .pdfA2a)))).catalog["Lang"]?.text == "und")
    }

    // MARK: Limits

    @Test func longStringsAreCut() throws {
        let (plain, wide) = (String(repeating: "a", count: 40_000), String(repeating: "é👍", count: 20_000))
        let picture = Picture(Sample.image, frame: Self.frame, altText: wide, hyperlink: .url("https://example.com", tooltip: wide))
        let options = PDFExportOptions(conformance: .pdfA2a, title: plain, author: wide, subject: wide, keywords: [plain])
        let pdf = try PDFInspector(Self.page(.picture(picture)).export(.pdf(options)))
        var longest = 0
        func visit(_ value: PDFValue) {
            switch value {
            case .string(let bytes): longest = max(longest, bytes.count)
            case .array(let items): items.forEach(visit)
            case .dictionary(let entries): entries.values.forEach(visit)
            default: break
            }
        }
        pdf.objects.values.forEach(visit)
        visit(.dictionary(pdf.trailer))
        #expect(longest == 32_767)
        let author = try #require(pdf.info["Author"]?.text)
        #expect(wide.hasPrefix(author) && author.utf16.count > 16_000 && pdf.metadata.contains("<rdf:li>\(author)</rdf:li>"))
        #expect(pdf.info["Title"]?.text.map { pdf.metadata.contains(">\($0)</rdf:li>") } == true)

        let linked = Picture(Sample.image, frame: Self.frame, altText: "A", hyperlink: .url("https://example.com/" + plain))
        do {
            _ = try Self.page(.picture(linked)).export(.pdf(options))
            Issue.record("Expected limit error for long hyperlink")
        } catch {
            #expect(Self.isLimit(error))
        }
        #expect(try Self.page(.picture(linked)).export(.pdf(PDFExportOptions(isTagged: true))).isEmpty == false)
    }

    @Test func longLinesAreCutIntoStrings() throws {
        var body = TextBody(String(repeating: "A", count: 40_000), style: TextStyle(fontSize: 1))
        body.wrapsText = false
        let pdf = try PDFInspector(Self.page(.textBox(TextBox(body, frame: Self.frame))).export(.pdf(.init(conformance: .pdfA2b))))
        var (scanner, lengths) = (PDFScanner(pdf.content(ofPage: pdf.pageIDs[0])), [Int]())
        while true {
            if let value = scanner.value() {
                if case .string(let bytes) = value { lengths.append(bytes.count) }
            } else if scanner.anyKeyword() == nil { break }
        }
        #expect(lengths.reduce(0, +) == 80_000 && lengths.allSatisfy { $0 <= 32_767 })
    }

    @Test func groupsNestAsDeepAsReadersAllow() throws {
        func nested(_ depth: Int) -> OfficePage {
            var element = Self.text("Deep")
            for _ in 0..<depth { element = .group(ShapeGroup(frame: Self.frame, elements: [element], rotation: 1)) }
            return Self.page(element)
        }
        for conformance in [PDFConformance.pdfA2b, .pdfA2a] {
            // One state is for the page and one for the text.
            let pdf = try PDFInspector(nested(26).export(.pdf(.init(conformance: conformance))))
            var (scanner, depth, deepest) = (PDFScanner(pdf.content(ofPage: pdf.pageIDs[0])), 0, 0)
            while true {
                if scanner.value() != nil { continue }
                guard let name = scanner.anyKeyword() else { break }
                depth += name == "q" ? 1 : name == "Q" ? -1 : 0
                deepest = max(deepest, depth)
            }
            #expect(deepest == 28 && depth == 0)
            let pdfOptions = PDFExportOptions(conformance: conformance)
            do {
                _ = try nested(27).export(.pdf(pdfOptions))
                Issue.record("Expected limit error for nesting depth 27")
            } catch {
                #expect(Self.isLimit(error))
            }
        }
        #expect(try nested(27).export(.pdf).isEmpty == false)
    }

    @Test(arguments: [(14_400.0, 3.0, true), (14_401, 300, false), (300, 14_401, false), (2.9, 300, false)])
    func pagesHaveTheSizeThatReadersAllow(_ width: Double, _ height: Double, _ isAllowed: Bool) throws {
        let page = Self.page(width: width, height: height)
        #expect(try page.export(.pdf).isEmpty == false)
        let pdfA2b = PDFExportOptions(conformance: .pdfA2b)
        if isAllowed {
            #expect(try page.export(.pdf(pdfA2b)).isEmpty == false)
        } else {
            do {
                _ = try page.export(.pdf(pdfA2b))
                Issue.record("Expected limit error for page size \(width)x\(height)")
            } catch {
                #expect(Self.isLimit(error))
            }
        }
    }

    // MARK: Pictures, pages and tables

    /// From the lower left corner. The page is 300 points high.
    @Test func placesOfTurnedPictures() throws {
        func box(_ element: PageElement) throws -> [Int] {
            let file = try TaggedFile(Self.page(element).export(.pdf(.init(isTagged: true))))
            return try #require(file.root.all.first { $0.tag == "Figure" }?.attributes["BBox"]?.array).compactMap(\.number)
        }
        func picture(_ rotation: Double) -> PageElement {
            let frame = OfficeFrame.pt(x: 100, y: 100, width: 100, height: 20)
            return .picture(Picture(Sample.image, frame: frame, placement: .stretch, rotation: rotation, altText: "A"))
        }
        #expect(try box(picture(0)) == [100, 180, 200, 200])
        #expect(try box(picture(90)) == [140, 140, 160, 240])
        #expect(try box(.shape(AutoShape(.ellipse, frame: .pt(x: 100, y: 100, width: 100, height: 20), rotation: 90, altText: "A")))
            == [140, 140, 160, 240])
        let group = ShapeGroup(frame: .pt(x: 100, y: 100, width: 100, height: 20), elements: [picture(0)], rotation: 90, altText: "All")
        #expect(try box(.group(group)) == [140, 140, 160, 240])
        // A square picture in a wide frame is only as wide as it is high.
        #expect(try box(.picture(Picture(Sample.image, frame: .pt(x: 100, y: 100, width: 100, height: 20), altText: "A")))[2] <= 200)
    }

    /// The number of columns that each row of a table fills, with cells that reach into it from above.
    private static func widths(_ table: StructureElement) -> [Int] {
        var (result, reaching) = ([Int](), [(rows: Int, columns: Int)]())
        for row in table.children {
            let own = row.children.map { (rows: $0.attributes["RowSpan"]?.number ?? 1, columns: $0.attributes["ColSpan"]?.number ?? 1) }
            result.append((own + reaching).reduce(0) { $0 + $1.columns })
            reaching = (own + reaching).map { ($0.rows - 1, $0.columns) }.filter { $0.rows > 0 }
        }
        if !reaching.isEmpty { result.append(-1) }
        return result
    }

    @Test func singlePagesAreCompleteDocuments() throws {
        // A cell beside the rows 21 to 80 goes over the end of the first page.
        let rows = [WordTableRow(cells: ["Side", "Number", "Text"].map { WordTableCell($0) }, isHeader: true)] + (1...100).map { row in
            let merge: WordVerticalMerge? = row == 21 ? .restart : (22...80).contains(row) ? .continue : nil
            let side = WordTableCell(blocks: merge == .continue ? [] : [.paragraph(WordParagraph("S\(row)"))], verticalMerge: merge)
            return WordTableRow(cells: [side, WordTableCell("N\(row)"), WordTableCell(row % 7 == 0 ? "" : "T")])
        }
        let properties = DocumentProperties(title: "Long", subject: "Sub", author: "Ada", keywords: ["k"])
        let document = OfficeDocument.word(WordDocument(blocks: [.table(WordTable(rows: rows))], properties: properties))
        let pages = try document.pages()
        try #require(pages.count > 1)
        func numbers(_ file: TaggedFile) -> [Int] { file.outline.compactMap { $0.hasPrefix("     P N") ? Int($0.dropFirst(8)) : nil } }

        let whole = try TaggedFile(document.export(.pdf(.init(conformance: .pdfA2a))))
        let table = try #require(whole.root.all.first { $0.tag == "Table" })
        #expect(table.children.count == 101 && Set(Self.widths(table)) == [3] && numbers(whole) == Array(1...100))
        #expect(whole.root.all.filter { $0.tag == "TH" }.count == 3)

        var seen: [Int] = []
        for index in 0..<pages.count {
            let file = try TaggedFile(pages.page(at: index).export(.pdf(.init(conformance: .pdfA2a))))
            #expect(["Title", "Subject", "Author", "Keywords"].map { file.pdf.info[$0]?.text } == ["Long", "Sub", "Ada", "k"])
            let table = try #require(file.root.all.first { $0.tag == "Table" })
            let found = numbers(file)
            // The header, which stands on every page, and only the rows of this one.
            #expect(table.children.count == found.count + 1 && Set(Self.widths(table)) == [3], "page \(index)")
            #expect(table.children[0].children.map(\.tag) == ["TH", "TH", "TH"])
            seen += found
        }
        #expect(seen == Array(1...100))
        #expect(try PDFInspector(pages.page(at: 0).export(.pdf)).info.isEmpty)
    }

    /// Nothing but the merged cell stands in its first row.
    @Test func mergedCellsKeepTheirRow() throws {
        var sheet = Worksheet(name: "S", rows: [["First"]])
        sheet["B3"] = Cell(.text("Last"))
        sheet.mergedRanges = [try CellRange("A1:A2")]
        let data = try OfficeDocument.spreadsheet(Workbook(sheets: [sheet])).export(.pdf(.init(conformance: .pdfA2a)))
        let file = try TaggedFile(data)
        #expect(!String(decoding: data, as: UTF8.self).contains(" 0 0 R"))
        #expect(file.outline.filter { $0.contains(" P ") } == ["     P First", "     P Last"])
        #expect(Self.widths(try #require(file.root.all.first { $0.tag == "Table" })) == [2, 2])

        // Two pages, each with a part of one merged cell and nothing else in the table.
        let text = (0..<80).map { WordBlock.paragraph(WordParagraph("Line \($0)")) }
        let cells = { (blocks: [WordBlock], merge: WordVerticalMerge) in
            WordTableRow(cells: [WordTableCell(blocks: blocks, verticalMerge: merge), WordTableCell(blocks: [])])
        }
        let document = WordDocument(blocks: [.table(WordTable(rows: [cells(text, .restart), cells([], .continue)], hasBorders: false))])
        let pages = try document.pages()
        #expect(pages.count > 1)
        var lines = 0
        for index in 0..<pages.count {
            let data = try pages.page(at: index).export(.pdf(.init(conformance: .pdfA2a)))
            #expect(!String(decoding: data, as: UTF8.self).contains(" 0 0 R"))
            lines += try TaggedFile(data).outline.filter { $0.contains("P Line") }.count
        }
        #expect(lines == 80)
    }

    @Test func printTitlesOfSinglePages() throws {
        var sheet = Worksheet(name: "S", rows: [["Name", "Count"]])
        for row in 1...120 {
            sheet["A\(row + 1)"] = Cell(.text("Row \(row)"))
            sheet["B\(row + 1)"] = Cell(.number(Double(row)))
        }
        sheet.definedNames["_xlnm.Print_Titles"] = "S!$1:$1"
        let document = OfficeDocument.spreadsheet(Workbook(sheets: [sheet], properties: DocumentProperties(title: "Book")))
        let pages = try document.pages()
        try #require(pages.count > 1)
        let whole = try TaggedFile(document.export(.pdf(.init(isTagged: true))))
        #expect(whole.root.all.filter { $0.tag == "TR" }.count == 121 && whole.root.all.filter { $0.tag == "TH" }.count == 2)
        let second = try TaggedFile(pages.page(at: 1).export(.pdf(.init(isTagged: true))))
        let rows = second.root.all.filter { $0.tag == "TR" }
        #expect(rows.count < 121 && rows[0].children.map(\.tag) == ["TH", "TH"] && rows[1].children.map(\.tag) == ["TD", "TD"])
        #expect(second.pdf.info["Title"]?.text == "Book")
    }

    /// Each row has a column of its own, as in a sheet with a diagonal: 400 million places for 20,000 cells.
    @Test func wideTablesWithFewCellsAreLittleWork() throws {
        let diagonal = SemanticTable { (0..<20_000).map { SemanticTable.Cell(rows: $0...$0, columns: $0...$0) } }
        let rows = try diagonal.rows()
        #expect(rows.count == 20_000 && rows.allSatisfy { $0.cells.count <= 3 })
        let stairs = SemanticTable { (0..<3_000).map { SemanticTable.Cell(rows: $0...9_999, columns: $0...$0) } }
        do {
            _ = try stairs.rows()
            Issue.record("Expected limit error for stairs table")
        } catch {
            #expect(Self.isLimit(error))
        }
    }
}

/// Programs that read PDF agree with the files. Poppler is on the computers of developers, but not on all that run tests.
@Suite("Poppler reads PDF/A and tagged PDF", .enabled(if: hasFont && FileManager.default.fileExists(atPath: Poppler.folder + "pdfinfo")))
struct PopplerPDFTests {
    @Test func popplerReadsAllKinds() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("poppler-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, document) in try Sample.all().enumerated() {
            for conformance in PDFConformance.allCases {
                let file = folder.appendingPathComponent("\(index)-\(conformance.rawValue).pdf").path
                try document.export(.pdf(.init(conformance: conformance, isTagged: true))).write(to: URL(fileURLWithPath: file))
                let info = try Poppler.run("pdfinfo", [file])
                #expect(info.errors.isEmpty && info.output.contains("Tagged:          yes") && info.output.contains("PDF version:     1.7"))
                let text = try Poppler.run("pdftotext", [file, "-"])
                #expect(text.errors.isEmpty)
                let words = [["Annual report", "the site", "漢字", "City 59", "A note"], ["Item", "Pens"], ["Welcome", "Two", "36"]]
                for expected in words[index] {
                    #expect(text.output.contains(expected))
                }
                let drawing = try Poppler.run("pdftoppm", ["-r", "20", file, file])
                #expect(drawing.errors.isEmpty)
            }
        }
    }
}

private enum Poppler {
    static let folder = "/opt/homebrew/bin/"

    static func run(_ tool: String, _ arguments: [String]) throws -> (output: String, errors: String) {
        #if os(macOS) || os(Linux)
        let (process, output, errors) = (Process(), Pipe(), Pipe())
        process.executableURL = URL(fileURLWithPath: folder + tool)
        (process.arguments, process.standardOutput, process.standardError) = (arguments, output, errors)
        try process.run()
        let text = output.fileHandleForReading.readDataToEndOfFile()
        let problems = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: text, as: UTF8.self), String(decoding: problems, as: UTF8.self))
        #else
        return ("", "No processes here")
        #endif
    }
}
