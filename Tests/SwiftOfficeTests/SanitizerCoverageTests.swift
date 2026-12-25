import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
import Testing

// MARK: - Harness

/// One feature injected into a small harmless package. Everything a profile must remove carries `THREAT`;
/// everything it must keep carries `KEPT` or `VISIBLE`.
struct Threat: Sendable, CustomTestStringConvertible {
    enum Promise: Sendable { case everyProfile, linksAndHidden, cleanRoom }

    let name: String
    let promise: Promise
    var forbidden: [String] = []
    var kept: [String] = []
    /// Set when only the clean-room profile may drop the visible carrier of the feature.
    var keptOnlyInStrict = false
    let inject: @Sendable (inout OPCPackage) throws -> Void

    var testDescription: String { name }
}

enum Profile: String, CaseIterable, Sendable {
    case standard, strict, maximum

    var options: SanitizeOptions {
        switch self {
        case .standard: .standard
        case .strict: .strict
        case .maximum: .maximum
        }
    }

    func honours(_ promise: Threat.Promise) -> Bool {
        switch promise {
        case .everyProfile: true
        case .linksAndHidden: self != .standard
        case .cleanRoom: self == .maximum
        }
    }
}

enum OOX {
    static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let sheet = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let slide = "http://schemas.openxmlformats.org/presentationml/2006/main"
    static let mc = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    static let chart = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    static let vml = "urn:schemas-microsoft-com:vml"
    static let vmlOffice = "urn:schemas-microsoft-com:office:office"
    static let ms = "http://schemas.microsoft.com/office"
    static let wordType = "application/vnd.openxmlformats-officedocument.wordprocessingml."
    static let sheetType = "application/vnd.openxmlformats-officedocument.spreadsheetml."
    static let slideType = "application/vnd.openxmlformats-officedocument.presentationml."
    static let wps = "http://schemas.microsoft.com/office/word/2010/wordprocessingShape"
}

extension OPCPackage {
    static let url = "https://example.invalid/THREAT"

    mutating func add(_ path: String, _ type: String, _ xml: String) {
        setBinaryPart(path, contentType: type, data: Data(xml.utf8))
    }

    /// Inserts `xml` before the last occurrence of `anchor`.
    mutating func insert(_ xml: String, before anchor: String, in path: String) throws {
        var text = String(decoding: try #require(partData(path)), as: UTF8.self)
        let range = try #require(text.range(of: anchor, options: .backwards), "\(anchor) missing in \(path)")
        text.insert(contentsOf: xml, at: range.lowerBound)
        setBinaryPart(path, data: Data(text.utf8))
    }

    mutating func replace(_ old: String, with new: String, in path: String) throws {
        let text = String(decoding: try #require(partData(path)), as: UTF8.self)
        try #require(text.contains(old), "\(old) missing in \(path)")
        setBinaryPart(path, data: Data(text.replacingOccurrences(of: old, with: new).utf8))
    }

    mutating func link(_ source: String, _ type: String, id: String, to target: String = OPCPackage.url) {
        let full = type.contains("://") ? type : "\(OOX.rel)/\(type)"
        addRelationship(from: source, type: full, target: target, isExternal: target.contains("://"), preferredId: id)
    }

    mutating func addProperties() {
        let core = "xmlns:cp=\"\(OPCNamespaces.coreProperties)\" xmlns:dc=\"\(OPCNamespaces.dc)\""
        let vt = "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"
        let custom = "http://schemas.openxmlformats.org/officeDocument/2006/custom-properties"
        add("/docProps/core.xml", OPCContentTypes.coreProperties,
            "<cp:coreProperties \(core)><dc:creator>THREAT</dc:creator><dc:identifier>THREAT</dc:identifier>"
                + "<cp:version>THREAT</cp:version></cp:coreProperties>")
        add("/docProps/app.xml", OPCContentTypes.extendedProperties,
            "<Properties xmlns=\"\(OPCNamespaces.extendedProperties)\"><Template>THREAT.dotm</Template>"
                + "<Company>THREAT</Company><HyperlinkBase>\(OPCPackage.url)</HyperlinkBase></Properties>")
        add("/docProps/custom.xml", "application/vnd.openxmlformats-officedocument.custom-properties+xml",
            "<Properties xmlns=\"\(custom)\" xmlns:vt=\"\(vt)\"><property fmtid=\"{D5CDD505-2E9C-101B-9397-08002B2CF9AE}\""
                + " pid=\"2\" name=\"THREAT\"><vt:lpwstr>THREAT</vt:lpwstr></property></Properties>")
        setBinaryPart("/docProps/thumbnail.jpeg", contentType: "image/jpeg", data: Data("THREAT".utf8))
        relationshipsByPart["/"]?.removeAll { !$0.type.hasSuffix("/officeDocument") }
        link("/", OPCRelationshipTypes.coreProperties, id: "rIdCore", to: "docProps/core.xml")
        link("/", "extended-properties", id: "rIdApp", to: "docProps/app.xml")
        link("/", "custom-properties", id: "rIdCustom", to: "docProps/custom.xml")
        link("/", OPCRelationshipTypes.thumbnail, id: "rIdThumb", to: "docProps/thumbnail.jpeg")
    }

    mutating func addCustomXML(from source: String) {
        add("/customXml/item1.xml", "application/xml", "<store>THREAT</store>")
        link(source, "customXml", id: "rIdStore", to: "/customXml/item1.xml")
    }

    mutating func addPrinterSettings(from source: String) {
        let path = "/printerSettings/printerSettings1.bin"
        setBinaryPart(path, contentType: OOX.sheetType + "printerSettings", data: Data("THREAT".utf8))
        link(source, "printerSettings", id: "rIdPrinter", to: path)
    }

    /// Every part, relationship and content type as text, descending into embedded packages.
    func searchableText(_ prefix: String = "") throws -> [(place: String, text: String)] {
        var out: [(String, String)] = []
        for (source, rels) in relationshipsByPart {
            for rel in rels { out.append(("\(prefix)\(source) rel \(rel.id)", "\(rel.type) \(rel.target)")) }
        }
        for path in partPaths {
            let data = try #require(try partData(path, limits: .standard))
            out.append(("\(prefix)\(path) name", "\(path) \(contentType(forPart: path) ?? "")"))
            if data.starts(with: [0x50, 0x4B]), let inner = try? OPCPackage(data: data) {
                out += try inner.searchableText("\(prefix)\(path)!")
            } else {
                out.append(("\(prefix)\(path)", String(decoding: data, as: UTF8.self)))
                if let wide = String(data: data, encoding: .utf16LittleEndian) { out.append(("\(prefix)\(path)", wide)) }
            }
        }
        return out
    }
}

enum Fixture {
    static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    static func word() throws -> OPCPackage {
        let text = WordParagraph(content: [.text(WordRun("VISIBLE")), .footnoteReference(1), .endnoteReference(1)])
        var section = WordSection(blocks: [.paragraph(text)])
        section.header = [.paragraph("HEADER")]
        section.footer = [.paragraph("FOOTER")]
        return try OPCPackage(data: WordDocument(
            sections: [section],
            footnotes: [WordNote(id: 1, text: "FOOTNOTE")],
            endnotes: [WordNote(id: 1, text: "ENDNOTE")]
        ).data())
    }

    static func workbook() throws -> OPCPackage {
        let rows: [[Cell]] = [["VISIBLE", 1], ["row two", 2], ["row three", 3]]
        return try OPCPackage(data: Workbook(sheets: [Worksheet(name: "Public", rows: rows)]).data())
    }

    static func deck() throws -> OPCPackage {
        try OPCPackage(data: Presentation(slides: [Slide(title: "VISIBLE"), Slide(title: "Second")]).data())
    }

    /// A workbook with a hidden sheet, an external link, comments and metadata, as an embedded payload.
    static func hostileWorkbook() throws -> Data {
        var hidden = Worksheet(name: "THREAT", rows: [["THREAT", 1]])
        hidden.isHidden = true
        var open = Worksheet(name: "Data", rows: [["KEPT", 1]])
        open["A2"] = Cell(.text("link"), hyperlink: OPCPackage.url)
        open.comments[try CellAddress("A1")] = CellComment(author: "THREAT", text: "THREAT")
        return try Workbook(sheets: [open, hidden], properties: DocumentProperties(author: "THREAT")).data()
    }
}

enum CoverageCheck {
    /// Sanitizes the injected package and inspects the package that would be written to disk.
    static func run(_ threat: Threat, _ profile: Profile, base: OPCPackage) throws {
        var package = base
        try threat.inject(&package)
        let input = try package.serialize()
        let needles = ["THREAT"] + threat.forbidden
        let before = try OPCPackage(data: input).searchableText()
        for needle in needles {
            #expect(before.contains { $0.text.contains(needle) }, "fixture for \(threat.name) lacks \(needle)")
        }
        let document = try OfficeDocument(data: input, allowMacros: true)
        let (clean, _) = try document.sanitized(options: profile.options)
        let saved = try clean.data()
        let after = try OPCPackage(data: saved).searchableText()
        for needle in needles {
            for hit in after where hit.text.contains(needle) {
                let range = hit.text.range(of: needle)!
                let start = hit.text.index(range.lowerBound, offsetBy: -80, limitedBy: hit.text.startIndex) ?? hit.text.startIndex
                Issue.record("\(needle) survived \(profile) in \(hit.place): \(hit.text[start...].prefix(180))")
            }
        }
        let mustKeep = threat.keptOnlyInStrict && profile == .maximum ? [] : threat.kept
        for text in ["VISIBLE"] + mustKeep {
            #expect(after.contains { $0.text.contains(text) }, "\(text) was lost by \(profile)")
        }
        _ = try OfficeDocument(data: saved, allowMacros: true)
    }
}

@Suite("Sanitizer coverage of the saved package")
struct SanitizerCoverageTests {
    @Test("Word", arguments: WordThreats.all, Profile.allCases)
    func word(threat: Threat, profile: Profile) throws {
        guard profile.honours(threat.promise) else { return }
        try CoverageCheck.run(threat, profile, base: Fixture.word())
    }

    @Test("Excel", arguments: SheetThreats.all, Profile.allCases)
    func workbook(threat: Threat, profile: Profile) throws {
        guard profile.honours(threat.promise) else { return }
        try CoverageCheck.run(threat, profile, base: Fixture.workbook())
    }

    @Test("Embedded documents are sanitized four levels deep, and deeper nesting is refused")
    func nestedDocuments() throws {
        func wrap(_ inner: Data?) throws -> Data {
            var package = try OPCPackage(data: WordDocument(
                blocks: [.paragraph("VISIBLE")], properties: DocumentProperties(author: "THREAT")
            ).data())
            if let inner {
                package.setBinaryPart("/word/embeddings/inner.docx", contentType: OPCContentTypes.xlsx, data: inner)
                package.link(WordThreats.main, "package", id: "rIdInner", to: "embeddings/inner.docx")
            }
            return try package.serialize()
        }
        var nested: Data?
        for _ in 0 ... 4 { nested = try wrap(nested) }
        let (clean, _) = try OfficeDocument(data: #require(nested)).sanitized(options: .standard)
        let text = try OPCPackage(data: clean.data()).searchableText()
        #expect(text.filter { $0.text.contains("VISIBLE") && $0.place.hasSuffix("/word/document.xml") }.count == 5)
        #expect(!text.contains { $0.text.contains("THREAT") })
        #expect(throws: OfficeError.self) {
            try OfficeDocument(data: wrap(nested)).sanitized(options: .standard)
        }
    }

    @Test("A chart over a defined name of the same workbook keeps its reference; its cache goes only when hidden data does",
          arguments: [false, true])
    func chartOverDefinedName(hidesRow: Bool) throws {
        var package = try Fixture.workbook()
        try SheetThreats.names("<definedName name=\"Series\">Public!$B$1:$B$3</definedName>")(&package)
        try SheetThreats.addChart(&package, formula: "[0]!Series", cache: "CACHED")
        if hidesRow { try package.replace("<row r=\"3\"", with: "<row r=\"3\" hidden=\"1\"", in: SheetThreats.sheet) }
        let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        let chart = try #require(OPCPackage(data: clean.data()).partData("/xl/charts/chart1.xml"))
        let text = String(decoding: chart, as: UTF8.self)
        #expect(text.contains("<c:f>[0]!Series</c:f>"))
        #expect(text.contains("CACHED") == !hidesRow)
    }

    @Test("VML that Office writes loosely and an HTML import with a DTD are cleaned instead of refused")
    func looselyWrittenParts() throws {
        var sheet = try Fixture.workbook()
        sheet.add("/xl/drawings/vmlDrawing9.vml", "application/vnd.openxmlformats-officedocument.vmlDrawing",
                  "<xml xmlns:v=\"\(OOX.vml)\"><v:shape id=\"LH\" href=\"\(OPCPackage.url)\"><![if gte mso 9]><v:textbox>"
                      + "<div>a<br>b</div>"
                      + "</v:textbox><![endif]></v:shape></xml>")
        sheet.link(SheetThreats.sheet, "vmlDrawing", id: "rIdV", to: "../drawings/vmlDrawing9.vml")
        try SheetThreats.atSheetEnd("<legacyDrawingHF r:id=\"rIdV\"/>")(&sheet)

        var word = try Fixture.word()
        word.add("/word/afchunk.htm", "text/html", "<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.0//EN\" \"x.dtd\"><html>THREAT</html>")
        word.link(WordThreats.main, "aFChunk", id: "rIdT", to: "afchunk.htm")
        try word.insert("<w:altChunk r:id=\"rIdT\"/>", before: "<w:sectPr", in: WordThreats.main)

        for package in [sheet, word] {
            let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
            #expect(try !OPCPackage(data: clean.data()).searchableText().contains { $0.text.contains("THREAT") })
        }
    }

    @Test("PowerPoint", arguments: SlideThreats.all, Profile.allCases)
    func deck(threat: Threat, profile: Profile) throws {
        guard profile.honours(threat.promise) else { return }
        try CoverageCheck.run(threat, profile, base: Fixture.deck())
    }

    @Test("Deleted paragraph marks join in order, stop at a table, and take linear time")
    func manyDeletedParagraphMarks() throws {
        let mark = "<w:pPr><w:rPr><w:del w:id=\"1\" w:author=\"a\"/></w:rPr></w:pPr>"
        func paragraph(_ text: String, _ properties: String = "") -> String { "<w:p>\(properties)\(WordThreats.run(text))</w:p>" }
        let table = "<w:tbl><w:tr><w:tc>\(paragraph("cell"))</w:tc></w:tr></w:tbl>"
        let count = 20_000
        let body = (0..<count).map { paragraph("\($0),", mark) }.joined() + paragraph("end") + paragraph("before", mark) + table
            + paragraph("after")
        var root = try XMLTreeParser.parse("<w:body xmlns:w=\"\(OOX.word)\">\(body)</w:body>").root
        var revisions = SanitizerRevisions(stripsComments: false)
        let clock = ContinuousClock()
        let elapsed = clock.measure { revisions.accept(in: &root) }
        #expect(root.elementChildren.map(\.localName) == ["p", "p", "tbl", "p"])
        #expect(root.elementChildren.map(\.textContent) == [(0..<count).map { "\($0)," }.joined() + "end", "before", "cell", "after"])
        // Copying the joined text for each mark took minutes.
        #expect(elapsed < .seconds(20))
    }

    @Test("Joining paragraphs keeps their order around alternate content and bookmarks")
    func joinedParagraphOrder() throws {
        let deleted = "<w:p><w:pPr><w:rPr><w:del w:id=\"1\" w:author=\"a\"/></w:rPr></w:pPr>"
        func accepted(_ xml: String) throws -> SwiftOfficeCore.XMLElement {
            var root = try XMLTreeParser.parse("<w:body xmlns:w=\"\(OOX.word)\" xmlns:mc=\"\(OOX.mc)\">\(xml)</w:body>").root
            var revisions = SanitizerRevisions(stripsComments: false)
            revisions.accept(in: &root)
            return root
        }
        let choice = "<mc:AlternateContent><mc:Fallback><w:p>\(WordThreats.run("M"))</w:p></mc:Fallback></mc:AlternateContent>"
        let around = try accepted("\(deleted)\(WordThreats.run("A"))</w:p>\(choice)<w:p>\(WordThreats.run("B"))</w:p>")
        #expect(around.elementChildren.map(\.textContent) == ["A", "M", "B"])

        let bookmark = try accepted(
            "\(deleted)<w:bookmarkStart w:id=\"2\" w:name=\"n\"/>\(WordThreats.run("A"))</w:p><w:bookmarkEnd w:id=\"2\"/>"
                + "<w:p>\(WordThreats.run("B"))</w:p>"
        )
        #expect(bookmark.elementChildren.map { $0.elementChildren.map(\.localName) } == [["bookmarkStart", "r", "bookmarkEnd", "r"]])

        let table = "<w:tbl><w:tr><w:tc><w:p>\(WordThreats.run("M"))</w:p></w:tc></w:tr></w:tbl>"
        let beforeTable = try accepted(
            "\(deleted)</w:p><w:bookmarkStart w:id=\"2\" w:name=\"n\"/>\(table)<w:bookmarkEnd w:id=\"2\"/><w:p/>"
        )
        #expect(beforeTable.elementChildren.map(\.localName) == ["bookmarkStart", "tbl", "bookmarkEnd", "p"])
    }

    @Test("Text keeps the visibility of its own paragraph when a deleted mark joins two", arguments: [Profile.strict, .maximum])
    func joinedParagraphVisibility(profile: Profile) throws {
        let style = "<w:style w:type=\"paragraph\" w:styleId=\"Secret\"><w:name w:val=\"Secret\"/><w:rPr><w:vanish/></w:rPr></w:style>"
        let mark = "<w:rPr><w:del w:id=\"1\" w:author=\"a\"/></w:rPr>"
        let secret = "<w:pStyle w:val=\"Secret\"/>"
        for hiddenFirst in [true, false] {
            var package = try Fixture.word()
            try package.insert(style, before: "</w:styles>", in: "/word/styles.xml")
            let first = "<w:p><w:pPr>\(hiddenFirst ? secret : "")\(mark)</w:pPr>\(WordThreats.run(hiddenFirst ? "THREAT" : "KEPT"))</w:p>"
            let second = "<w:p><w:pPr>\(hiddenFirst ? "" : secret)</w:pPr>\(WordThreats.run(hiddenFirst ? "KEPT" : "THREAT"))</w:p>"
            try package.insert(first + second, before: "<w:sectPr", in: WordThreats.main)
            let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: profile.options)
            let text = String(decoding: try #require(OPCPackage(data: clean.data()).partData(WordThreats.main)), as: UTF8.self)
            #expect(text.contains("KEPT"))
            #expect(!text.contains("THREAT"))
        }
    }

    /// Word uses a hidden mark to put a heading and the text behind it into one line. The text is visible.
    @Test("Text in a paragraph with a hidden mark stays", arguments: [Profile.strict, .maximum])
    func hiddenParagraphMark(profile: Profile) throws {
        for mark in ["<w:vanish/>", "<w:vanish/><w:specVanish/>"] {
            var package = try Fixture.word()
            let text = WordThreats.run("KEPT") + WordThreats.run("THREAT", "<w:vanish/>")
            try package.insert("<w:p><w:pPr><w:rPr>\(mark)</w:rPr></w:pPr>\(text)</w:p>", before: "<w:sectPr", in: WordThreats.main)
            let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: profile.options)
            #expect(clean.plainText().contains("KEPT") && !clean.plainText().contains("THREAT"))
        }
    }

    @Test("Parts that nothing refers to go", arguments: [Profile.standard, .strict, .maximum])
    func unreferencedParts(profile: Profile) throws {
        for var package in [try Fixture.word(), try Fixture.workbook(), try Fixture.deck()] {
            package.setBinaryPart("/customXml/orphan.xml", contentType: "application/xml", data: Data("<a>THREAT</a>".utf8))
            let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: profile.options)
            #expect(try !OPCPackage(data: clean.data()).hasPart("/customXml/orphan.xml"))
        }
    }

    @Test("A rebuilt workbook limits widths and heights that Excel reads but does not allow") func sizesBeyondTheLimits() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S", rows: [["a"]])]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let wide = xml.replacingOccurrences(of: "<sheetData><row r=\"1\"", with:
            "<cols><col min=\"1\" max=\"1\" width=\"255.7109375\" customWidth=\"1\"/></cols><sheetData><row r=\"1\" ht=\"409.6\"")
        #expect(wide != xml)
        package.setBinaryPart(path, contentType: nil, data: Data(wide.utf8))
        let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: .maximum)
        guard case .spreadsheet(let book) = try OfficeDocument(data: clean.data()) else { return }
        #expect(book.sheets[0].columnWidths[1] == 255 && book.sheets[0].rowHeights[1] == 409.5)
    }

    @Test("Structured references with workbook-like column names are not external links")
    func structuredReferencesAreLocal() {
        for local in [
            "SUM(Sales[[#Data],[Budget.xlsx]])",
            "Sales[Budget.xlsx]*2",
            "[@[Report.csv]]+1",
            "SUM(Sales[[#This Row],[Q1'[draft'].xlsx]])",
            "AVERAGE(Table1[Plan|Actual.xls])",
            "SUM(Image)",
            "MAP(A1:A3,Rtd)"
        ] {
            #expect(!DocumentSanitizer.spreadsheetFormulaHasExternalTarget(local), "\(local)")
        }
        for external in [
            "[Budget.xlsx]Sheet1!A1",
            "SUM([1]Sheet1!A1:B2)",
            "'C:\\path\\[Book.xlsx]Sheet1'!A1",
            "Sales[Col]+[Budget.xlsx]Sheet1!A1",
            "_xlfn.MAP(A1:A3,_xleta.WEBSERVICE)"
        ] {
            #expect(DocumentSanitizer.spreadsheetFormulaHasExternalTarget(external), "\(external)")
        }
    }
}
