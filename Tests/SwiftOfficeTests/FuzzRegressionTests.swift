import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

/// Defects that the fuzzers in the folder `Fuzz` found.
@Suite("Fuzz regressions")
struct FuzzRegressionTests {
    @Test("Very repetitive parts are saved so that readers do not take the file for a ZIP bomb")
    func repetitiveParts() throws {
        let part = Data(String(repeating: "<table:table-cell/>", count: 500_000).utf8)
        let saved = try ZIPArchive(entries: [ZIPEntry(path: "content.xml", data: part)]).serialize()
        #expect(saved.count < part.count / 50)
        #expect(try ZIPArchive(data: saved).entries.first?.decodedData() == part)
        #expect(try StreamingZIPArchive(data: saved).readAllData(path: "content.xml") == part)
        #expect(try PureDeflateCodec.inflate(ZIPArchive.deflateWithinRatio(part), maxCompressionRatio: 100) == part)
    }

    @Test("Two relationships with one ID do not stop the program")
    func duplicateRelationshipIDs() throws {
        let deck = try Presentation(slides: [Slide(title: "First")]).data()
        var archive = try ZIPArchive(data: deck)
        let index = try #require(archive.entries.firstIndex { $0.path == "ppt/_rels/presentation.xml.rels" })
        let markup = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        let relationship = try #require(markup.range(of: "<Relationship [^>]*/>", options: .regularExpression))
        let doubled = markup.replacingCharacters(in: relationship, with: markup[relationship] + markup[relationship])
        archive.entries[index].payload = .uncompressed(Data(doubled.utf8))
        #expect(try OfficeDocument(data: archive.serialize()).plainText().contains("First"))
    }

    @Test("A slide master in the list of slides is not taken for a slide")
    func masterInSlideList() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "First"), Slide(title: "Second")]).data())
        let path = "ppt/presentation.xml"
        let relationships = package.relationships(for: path)
        let master = try #require(relationships.first { $0.type == OPCRelationshipTypes.slideMaster })
        let slide = try #require(relationships.first { $0.type == OPCRelationshipTypes.slide })
        var document = try #require(try package.xmlPart(path))
        document.root.mapElements { list in
            guard list.localName == "sldIdLst" else { return }
            list.mapElements { entry in
                if entry[attribute: "r:id"] == slide.id { entry[attribute: "r:id"] = master.id }
            }
        }
        try package.setXMLPart(path, contentType: OPCContentTypes.presentation, document: document)
        #expect(try Presentation(data: package.serialize()).slides.count == 1)
    }

    @Test("A slide that is listed twice is one slide, because a file holds it once")
    func slideListedTwice() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "First")]).data())
        var document = try #require(try package.xmlPart("ppt/presentation.xml"))
        document.root.mapElements { list in
            if list.localName == "sldIdLst" { list.children += list.children }
        }
        try package.setXMLPart("ppt/presentation.xml", contentType: OPCContentTypes.presentation, document: document)
        #expect(try Presentation(data: package.serialize()).slides.map(\.title) == ["First"])
    }

    @Test("The first master of a presentation decides the theme, not the first relationship, also after a save")
    func themeOfFirstMaster() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "First")]).data())
        let main = "/ppt/presentation.xml", second = "/ppt/slideMasters/slideMaster2.xml"
        let theme = try #require(try package.xmlPart("ppt/theme/theme1.xml"))
        var otherTheme = theme
        otherTheme.root[attribute: "name"] = "Other"
        try package.setXMLPart("ppt/theme/theme9.xml", contentType: OPCContentTypes.theme, document: otherTheme)
        let master = try #require(try package.xmlPart("ppt/slideMasters/slideMaster1.xml"))
        try package.setXMLPart(second, contentType: OPCContentTypes.slideMaster, document: master)
        package.addRelationship(from: second, type: OPCRelationshipTypes.theme, target: "../theme/theme9.xml")
        let other = OPCRelationship(id: "rId0", type: OPCRelationshipTypes.slideMaster, target: "slideMasters/slideMaster2.xml")
        package.relationshipsByPart[main]?.insert(other, at: 0)

        let deck = try Presentation(data: package.serialize())
        #expect(deck.theme.name == theme.root[attribute: "name"])
        #expect(try Presentation(data: deck.data()).theme.name == deck.theme.name)
    }

    @Test("A document whose properties point at its own main part survives an edit")
    func propertiesPointingAtMainPart() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "First")]).data())
        let index = try #require(package.relationshipsByPart["/"]?.firstIndex { $0.type.hasSuffix("/extended-properties") })
        package.relationshipsByPart["/"]?[index].target = "ppt/presentation.xml"
        var deck = try Presentation(data: package.serialize())
        deck.slides.append(Slide(title: "Second"))
        #expect(try Presentation(data: deck.data()).slides.count == 2)
    }

    @Test("A merged range as large as the sheet is converted without visiting its cells", .timeLimit(.minutes(15)))
    func hugeMergedRange() throws {
        var sheet = Worksheet(name: "S", rows: [["a", "b", "c", "d"], ["e", "f", "g", "h"]])
        sheet.mergedRanges = [try CellRange("B1:C2"), try CellRange("A4:XFD1048576")]
        let ods = try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)
        guard case .spreadsheet(let book) = try OfficeDocument(data: ods) else { throw OfficeError.missingPart("workbook") }
        #expect(book.sheets[0].mergedRanges == sheet.mergedRanges)
        #expect(book.sheets[0]["D2"]?.value == .text("h"))
        #expect(book.sheets[0]["C2"]?.value == .text("g"))
    }

    @Test("Widths of all columns take little space in OpenDocument and come back")
    func widthsOfAllColumns() throws {
        var sheet = Worksheet(name: "S", rows: [["a"]])
        for column in 1...16_384 { sheet.columnWidths[column] = 20 }
        sheet.hiddenColumns = [300]
        let ods = try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)
        let content = try StreamingZIPArchive(data: ods).readAllData(path: "content.xml")
        #expect(content.count < 20_000)
        guard case .spreadsheet(let book) = try OfficeDocument(data: ods) else { throw OfficeError.missingPart("workbook") }
        #expect(book.sheets[0].columnWidths.count == 16_384)
        #expect(book.sheets[0].columnWidths[16_384] == 20)
        #expect(book.sheets[0].hiddenColumns == [300])
    }

    @Test("Thousands of equal merged ranges are reported once each, not once for each pair")
    func manyOverlappingRanges() throws {
        var sheet = Worksheet(name: "S", rows: [["a"]])
        sheet.mergedRanges = Array(repeating: try CellRange("A1:C9"), count: 2_000) + [try CellRange("D1:E2"), try CellRange("E2:F3")]
        let found = Workbook(sheets: [sheet]).validate().issues.filter { $0.code == "XLSX_OVERLAPPING_MERGES" }
        #expect(found.count == 2_000)
        #expect(found.last?.message.contains("D1:E2 and E2:F3") == true)
    }

    @Test("A fraction with more digits than an integer holds is shown as a number", arguments: [
        ("#/9000000000000000000", 45_000.75, "45000.75"), ("??/???????", 1.5e14, "150000000000000"), ("# ??/??", 2.5, "2  1/2 ")
    ])
    func hugeFractions(code: String, value: Double, shown: String) {
        #expect(SpreadsheetFormat.formatValue(value, formatCode: code).text == shown)
    }

    @Test("Wrong counts in the statistics of a presentation do not stop a save", arguments: ["-1", "9223372036854775807"])
    func wrongSlideCounts(count: String) throws {
        let vt = "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"
        func variant(_ value: String) -> String { "<vt:variant>\(value)</vt:variant>" }
        let groups = [("Fonts", count), ("Theme", count), ("Titles", "1")].map { name, number in
            variant("<vt:lpstr>\(name)</vt:lpstr>") + variant("<vt:i4>\(number)</vt:i4>")
        }
        let markup = """
        <Properties xmlns="\(OPCNamespaces.extendedProperties)" xmlns:vt="\(vt)"><Words>\(count)</Words><Slides>\(count)</Slides>\
        <HeadingPairs><vt:vector size="6" baseType="variant">\(groups.joined())</vt:vector></HeadingPairs>\
        <TitlesOfParts><vt:vector size="1" baseType="lpstr"><vt:lpstr>First</vt:lpstr></vt:vector></TitlesOfParts></Properties>
        """
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "First")]).data())
        package.setBinaryPart("docProps/app.xml", contentType: OPCContentTypes.extendedProperties, data: Data(markup.utf8))
        var deck = try Presentation(data: package.serialize())
        deck.slides.append(Slide(title: "Second"))
        #expect(try Presentation(data: deck.data()).slides.map(\.title) == ["First", "Second"])
    }

    private static func workbook(changing relationships: (inout [OPCRelationship]) -> Void) throws -> Data {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S", rows: [["a", 1]])]).data())
        let key = try #require(package.relationshipsByPart.keys.first { $0.lowercased().hasSuffix("xl/workbook.xml") })
        var changed = package.relationshipsByPart[key] ?? []
        relationships(&changed)
        package.relationshipsByPart[key] = changed
        return try package.serialize()
    }

    @Test("A calculation chain at a web address does not cost an edited workbook its main part")
    func calculationChainOutsideFile() throws {
        let data = try Self.workbook { relationships in
            relationships.append(OPCRelationship(
                id: "chain", type: OPCNamespaces.relationships + "/calcChain", target: "http://example.com/calcChain.xml"
            ))
        }
        var book = try Workbook(data: data)
        book.sheets[0]["C3"] = "edited"
        #expect(try Workbook(data: book.data()).sheets[0]["C3"]?.value == .text("edited"))
    }

    @Test("A workbook that uses one part for two purposes is refused, because a save would destroy one of them", arguments: [
        ("/styles", "sharedStrings.xml"), ("/styles", ""), ("/sharedStrings", "worksheets/sheet1.xml"), ("/theme", "styles.xml")
    ])
    func partWithTwoPurposes(kind: String, target: String) throws {
        let data = try Self.workbook { relationships in
            for index in relationships.indices where relationships[index].type.hasSuffix(kind) { relationships[index].target = target }
        }
        #expect(throws: OfficeError.self) { try Workbook(data: data) }
    }

    @Test("A damaged part without content does not make the saved file unreadable")
    func emptyCompressedPart() throws {
        let slice = CompressedEntrySlice(
            rawCompressed: Data(), method: ZIPArchive.methodDeflate, crc32: 1, uncompressedSize: 1_108, maxCompressionRatio: 0
        )
        let entries = [ZIPEntry(path: "a.bin", payload: .compressed(slice)), ZIPEntry(path: "b.xml", data: Data("<b/>".utf8))]
        let saved = try ZIPArchive(data: ZIPArchive(entries: entries).serialize())
        #expect(throws: OfficeError.self) { try saved.entries[0].decodedData() }
        #expect(try saved.entries[1].decodedData() == Data("<b/>".utf8))
    }

    /// A workbook with one sheet, whose cells and shared strings are given as XML.
    private static func workbook(cells: String, strings: String) throws -> Data {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S", rows: [["a"]])]).data())
        let sheet = try #require(package.partPaths.first { $0.contains("worksheets/sheet") && !$0.hasSuffix(".rels") })
        let table = try #require(package.partPaths.first { $0.hasSuffix("sharedStrings.xml") })
        let namespace = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
        let rows = "<worksheet \(namespace)><sheetData><row r=\"1\">\(cells)</row></sheetData></worksheet>"
        package.setBinaryPart(sheet, data: Data(rows.utf8))
        package.setBinaryPart(table, data: Data("<sst \(namespace)>\(strings)</sst>".utf8))
        return try package.serialize()
    }

    @Test("Both readers find strings that are stored in an uncommon way")
    func uncommonStrings() throws {
        let data = try Self.workbook(
            cells: #"<c r="A1" t="s"><v>1</v></c><c r="B1" t="inlineStr"><f>A1</f><v>Result</v></c><c r="C1" t="s"><v/></c>"#,
            strings: "<sstItem><t>zero</t></sstItem><sstItem><t>one</t></sstItem>"
        )
        let sheet = try Workbook(data: data).sheets[0]
        let row = try #require(try StreamingXLSXReader(data: data).rows(ofSheetAt: 0).nextRow())
        #expect([sheet["A1"]?.value, sheet["B1"]?.value] == [.text("one"), .text("Result")])
        #expect([row.value(atColumn: 1), row.value(atColumn: 2), row.value(atColumn: 3)] == [.text("one"), .text("Result"), .blank])
    }

    @Test("A number of a shared string that does not exist is an error in both readers, not a text")
    func missingSharedString() throws {
        let data = try Self.workbook(cells: #"<c r="A1" t="s"><v>7</v></c>"#, strings: "<si><t>zero</t></si>")
        #expect(throws: OfficeError.self) { try Workbook(data: data) }
        #expect(throws: OfficeError.self) { try StreamingXLSXReader(data: data).rows(ofSheetAt: 0).nextRow() }
    }
}
