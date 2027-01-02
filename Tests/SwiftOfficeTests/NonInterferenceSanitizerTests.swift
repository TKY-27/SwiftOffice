import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX
import Testing

@Suite("Private data stays out of exports")
struct NonInterferenceSanitizerTests {
    private let properties = DocumentProperties(author: "ZQXAuthor", company: "ZQXCompany", customProperties: ["ID": .string("ZQXCustom")])
    private let frame = OfficeFrame.pt(x: 72, y: 72, width: 48, height: 48)

    private func chunk(_ name: String, _ payload: Data) -> Data {
        func word(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        let bytes = Data(name.utf8) + payload
        return word(UInt32(payload.count)) + bytes + word(PureCRC32.checksum(bytes))
    }

    private func images() throws -> [ImageAsset] {
        let pixels: [UInt8] = [45, 67, 89, 255]
        var jpeg = try JPEGCodec.encodeRGBA(width: 1, height: 1, rgba: pixels)
        let markers: [(UInt8, String)] = [
            (0xE1, "Exif\0\0ZQXCameraGPS"), (0xE1, "http://ns.adobe.com/xap/1.0/\0ZQXXMP"),
            (0xE2, "ICC_PROFILE\0ZQXProfile"), (0xED, "Photoshop 3.0\0ZQXIPTC"), (0xFE, "ZQXComment")
        ]
        for (marker, text) in markers {
            let bytes = Data([255, marker, 0, UInt8(text.utf8.count + 2)]) + Data(text.utf8)
            jpeg.insert(contentsOf: bytes, at: marker == 0xFE ? jpeg.count - 2 : 2)
        }
        var png = try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: pixels)
        for name in ["tEXt", "zTXt", "iTXt", "eXIf", "tIME", "aaAa"] {
            png.insert(contentsOf: chunk(name, Data("Author\0ZQX\(name)".utf8)), at: 33)
        }
        png.insert(contentsOf: chunk("sRGB", Data([0])), at: 33)
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape"
          xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" width="20" height="20" inkscape:label="ZQXEditor">
          <title>ZQXTitle</title><desc>ZQXDesc</desc><!--ZQXComment--><metadata>ZQXMeta</metadata><rdf:RDF>ZQXRDF</rdf:RDF>
          <rect width="10" height="10" fill="red" id="visibleRect"/>
        </svg>
        """
        return [ImageAsset(data: jpeg), ImageAsset(data: png), ImageAsset(data: Data(svg.utf8), formatHint: .svg)]
    }

    private func word() throws -> Data {
        let images = try images().map { WordInline.image(WordImage(image: $0, width: 24, height: 24)) }
        let text: [WordInline] = [.text(WordRun("VISIBLE")), .commentReference(1)]
        let document = WordDocument(blocks: [.paragraph(WordParagraph(content: text + images))],
                                    comments: [WordComment(id: 1, author: "A", text: "ZQXWordComment")], properties: properties)
        var package = try OPCPackage(data: document.data())
        let hidden = """
        <w:p w:rsidR="ZQXSession"><w:r><w:rPr><w:vanish/></w:rPr><w:t>ZQXVanish</w:t></w:r>
        <w:r><w:rPr><w:webHidden/></w:rPr><w:t>ZQXWeb</w:t></w:r></w:p>
        """
        try package.insert(hidden, before: "<w:sectPr", in: WordThreats.main)
        return try package.serialize()
    }

    private func spreadsheet() throws -> Data {
        var sheet = Worksheet(name: "Public", rows: [["VISIBLE", "Amount"], ["Open", 7], ["ZQXPivot", 55]])
        sheet.hiddenRows = [3]
        sheet.hiddenColumns = [3]
        sheet["C1"] = "ZQXColumn"
        sheet["D1"] = Cell(.text("ZQXMasked"), style: CellStyle(numberFormat: ";;;"))
        sheet["D2"] = Cell(.text("ZQXMaskedTwo"), style: CellStyle(numberFormat: #""";"";"";"""#))
        sheet["E1"] = Cell(.text("ZQXDerived"), formula: "D1")
        sheet["E2"] = Cell(.text("ZQXTransitive"), formula: "E1")
        sheet["E3"] = Cell(.text("ZQXRange"), formula: "INDEX(A2:A3,2)")
        sheet["F1"] = Cell(.text("ZQXSheetRef"), formula: "'Other Data'!A1")
        sheet["F2"] = Cell(.number(14), formula: "B2*2")
        sheet.comments[try CellAddress("A1")] = CellComment(author: "A", text: "ZQXCellComment")
        for (index, image) in try images().prefix(2).enumerated() {
            try sheet.addPicture(image, at: "A\(index + 5)", size: .pt(width: 20, height: 20))
        }
        var other = Worksheet(name: "Other Data", rows: [["ZQXHiddenSheet"]])
        other.visibility = .hidden
        var secret = Worksheet(name: "Secret", rows: [["ZQXVeryHidden"]])
        secret.visibility = .veryHidden
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Public", sourceRange: try CellRange("A1:B3"),
                               targetSheetName: "Totals", targetOrigin: try CellAddress("A1"),
                               rowFields: ["VISIBLE"], valueFields: [.init(sourceColumn: "Amount")])
        var book = Workbook(sheets: [sheet, other, secret], properties: properties, pivotTables: [pivot])
        try book.refreshPivotTables()
        var package = try OPCPackage(data: book.data())
        let shape = SheetThreats.shape("").replacingOccurrences(of: #"name="KEPT""#, with: #"hidden="1" name="ZQXAnchor""#)
        let anchor = "<xdr:absoluteAnchor><xdr:pos x=\"0\" y=\"0\"/><xdr:ext cx=\"500\" cy=\"500\"/>"
        let path = "/xl/drawings/drawing1.xml"
        try package.insert(anchor + shape + "<xdr:clientData/></xdr:absoluteAnchor>", before: "</xdr:wsDr>", in: path)
        try addSVG(&package, drawing: path)
        return try package.serialize()
    }

    private func presentation() throws -> Data {
        var hidden = PageElement.textBox(TextBox(TextBody("ZQXShape"), frame: frame))
        hidden.isHidden = true
        let group = ShapeGroup(frame: frame, elements: [hidden, .textBox(TextBox(TextBody("VISIBLE"), frame: frame))])
        let pictures = try images().prefix(2).map { PageElement.picture(Picture($0, frame: frame)) }
        let slide = Slide(layout: .blank, elements: [.group(group)] + pictures, notes: SpeakerNotes("ZQXNotes"),
                          comments: [SlideComment(author: "A", text: "ZQXSlideComment")])
        let deck = Presentation(properties: properties, slides: [slide, Slide(title: "ZQXHiddenSlide", isHidden: true)])
        var package = try OPCPackage(data: deck.data())
        try addSVG(&package, drawing: "/ppt/slides/slide1.xml")
        return try package.serialize()
    }

    private func addSVG(_ package: inout OPCPackage, drawing: String) throws {
        let png = try #require(package.relationships(for: drawing).first { $0.target.hasSuffix(".png") })
        let path = drawing.hasPrefix("/ppt/") ? "/ppt/media/extra.svg" : "/xl/media/extra.svg"
        package.setBinaryPart(path, contentType: "image/svg+xml", data: try images()[2].data)
        package.link(drawing, "image", id: "rIdSvg", to: "../media/extra.svg")
        let blip = "<a:blip r:embed=\"\(png.id)\""
        let ext = "<a:extLst><a:ext uri=\"{96DAC541-7B7A-43D3-8B79-37D633B846F1}\"><asvg:svgBlip "
            + "xmlns:asvg=\"\(OOX.ms)/drawing/2016/SVG/main\" r:embed=\"rIdSvg\"/></a:ext></a:extLst>"
        try package.replace(blip + "/>", with: blip + ">" + ext + "</a:blip>", in: drawing)
    }

    private func checkArchive(_ data: Data) throws {
        for entry in try ZIPArchive(data: data).entries {
            let bytes = try entry.decodedData()
            #expect(!entry.path.contains("ZQX"))
            #expect(bytes.range(of: Data("ZQX".utf8)) == nil, "\(entry.path)")
            if bytes.starts(with: [80, 75, 3, 4]) { try checkArchive(bytes) }
        }
    }

    private func checkText(_ text: String) {
        #expect(!text.contains("ZQX"))
        for part in text.components(separatedBy: ";base64,").dropFirst() {
            let encoded = part.prefix { $0.isLetter || $0.isNumber || "+/=".contains($0) }
            if let decoded = Data(base64Encoded: String(encoded)) {
                #expect(decoded.range(of: Data("ZQX".utf8)) == nil)
            }
        }
    }

    private func checkExports(_ document: OfficeDocument, odf: OfficeSaveFormat) throws {
        try checkArchive(document.data())
        try checkArchive(document.convertData(to: odf))
        let pdf = try document.export(.pdf)
        #expect(pdf.range(of: Data("ZQX".utf8)) == nil)
        #expect(pdf.range(of: Data("/DCTDecode".utf8)) != nil)
        let pages = try document.pages()
        for index in 0..<pages.count {
            checkText(String(decoding: try pages.page(at: index).export(.svg), as: UTF8.self))
        }
        checkText(try document.html())
        checkText(document.markdown(includesSpeakerNotes: true))
        checkText(document.plainText())
        #expect(document.plainText().contains("VISIBLE"))
        if case .spreadsheet(let book) = document {
            #expect(book.sheets[0]["F2"]?.value == .number(14))
            for sheet in book.sheets {
                checkText(try sheet.csv())
                checkText(try sheet.csv(options: .init(separator: "\t")))
            }
        }
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum], [OfficeSaveFormat.odt, .ods, .odp])
    func exports(options: SanitizeOptions, odf: OfficeSaveFormat) throws {
        let data: Data
        switch odf {
        case .odt: data = try word()
        case .ods: data = try spreadsheet()
        default: data = try presentation()
        }
        let initial = try OPCPackage(data: data).searchableText().map(\.text).joined()
        for source in ["Author", "Company", "Custom", "CameraGPS", "XMP", "tEXt", "iTXt", "eXIf", "Meta"] {
            #expect(initial.contains("ZQX" + source), "\(source)")
        }
        let expected: [String]
        switch odf {
        case .odt: expected = ["Session", "Vanish", "Web", "WordComment"]
        case .ods: expected = ["Column", "Pivot", "HiddenSheet", "VeryHidden", "Masked", "Derived", "Transitive", "Anchor", "CellComment"]
        default: expected = ["Notes", "SlideComment", "Shape", "HiddenSlide"]
        }
        for source in expected { #expect(initial.contains("ZQX" + source), "\(source)") }
        let (clean, report) = try OfficeDocument(data: data).sanitized(options: options)
        #expect(report.removedImageMetadata >= (odf == .odp && options.rebuildsFile ? 2 : 3))
        if odf == .ods {
            #expect(report.removedHiddenShapes == 1)
            #expect(report.removedMaskedCells == 2)
            #expect(report.scrubbedDerivedCaches >= 3)
        }
        if odf != .odt { #expect(report.removedHiddenShapes > 0) }
        try checkExports(clean, odf: odf)
        let (again, second) = try clean.sanitized(options: options)
        #expect(again.plainText() == clean.plainText())
        #expect(second == SanitizeReport(rebuiltFile: options.rebuildsFile))
        try checkArchive(again.data())
    }

    @Test func metadataOptInKeepsPixels() throws {
        let data = try word()
        let (standard, report) = try OfficeDocument(data: data).sanitized()
        #expect(report.removedImageMetadata == 0)
        guard case .word(let before) = standard else { return }
        let jpeg = try #require(before.mediaAssets.first { $0.data.starts(with: [255, 216]) })
        #expect(jpeg.data.range(of: Data("ZQXCameraGPS".utf8)) != nil)
        let (clean, _) = try standard.sanitized(options: SanitizeOptions(removesImageMetadata: true))
        guard case .word(let after) = clean else { return }
        let output = try #require(after.mediaAssets.first { $0.data.starts(with: [255, 216]) })
        #expect(try JPEGCodec.decodeToRGBA(output.data).rgba == JPEGCodec.decodeToRGBA(jpeg.data).rgba)
        let png = try #require(after.mediaAssets.first { $0.data.starts(with: [137, 80]) })
        #expect(try PNGCodec.decode(png.data).colorData == Data([45, 67, 89]))
        #expect(png.data.range(of: Data("sRGB".utf8)) != nil)
        #expect(try JSONDecoder().decode(SanitizeReport.self, from: Data("{}".utf8)) == SanitizeReport())
    }
}

extension NonInterferenceSanitizerTests {
    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func embeddedChart(options: SanitizeOptions) throws {
        let chart = OfficeChart(.line, categories: ["ZQXCategory"], series: [ChartSeries(name: "Amount", values: [7263541])])
        let slide = Slide(elements: [.chart(ChartElement(chart, frame: frame))])
        var package = try OPCPackage(data: Presentation(slides: [slide]).data())
        let path = try #require(package.partPaths.first { $0.hasSuffix(".xlsx") })
        var book = try Workbook(data: #require(package.partData(path)))
        book.sheets[0].hiddenRows = [2]
        package.setBinaryPart(path, data: try book.data())
        let input = try package.serialize()
        let entries = try package.searchableText().filter { $0.text.contains("ZQXCategory") }
        #expect(entries.contains { $0.place.contains("/charts/") })
        #expect(entries.contains { $0.place.contains(".xlsx!") })
        let (clean, _) = try OfficeDocument(data: input).sanitized(options: options)
        let output = try OPCPackage(data: clean.data()).searchableText()
        #expect(!output.contains { $0.text.contains("7263541") || $0.text.contains("ZQXCategory") })
        try checkArchive(clean.data())
        try checkArchive(clean.convertData(to: .odp))
        checkText(try clean.html())
        let (_, second) = try clean.sanitized(options: options)
        #expect(second == SanitizeReport(rebuiltFile: options.rebuildsFile))
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func externalCaches(options: SanitizeOptions) throws {
        var package = try Fixture.workbook()
        try package.replace("<row r=\"3\"", with: "<row r=\"3\" hidden=\"1\"", in: SheetThreats.sheet)
        let formula = "'[Other.xlsx]Data'!A1"
        let row = "<row r=\"9\"><c r=\"A9\" t=\"str\"><f>\(formula)</f><v>ZQXExternal</v></c>"
            + "<c r=\"B9\" t=\"str\"><f>A9</f><v>ZQXSecond</v></c><c r=\"C9\"><f>\(formula)</f><v>7263541</v></c></row>"
        try SheetThreats.cells(row)(&package)
        try SheetThreats.addChart(&package, formula: formula, cache: "ZQXChart")
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: options)
        #expect(report.removedExternalLinks > 0)
        guard case .spreadsheet(let book) = clean else { return }
        #expect(book.sheets[0]["A9"]?.formula == nil)
        #expect(book.sheets[0]["C9"]?.formula == nil)
        #expect(book.sheets[0]["B9"]?.formula == "A9")
        let xml = try OPCPackage(data: clean.data()).searchableText().map(\.text).joined()
        #expect(!xml.contains("Other.xlsx"))
        #expect(xml.contains("ZQXChart"))
        for format in [OfficeSaveFormat.csv, .tsv] {
            let text = String(decoding: try clean.convertData(to: format), as: UTF8.self)
            #expect(text.contains("7263541"))
            #expect(text.contains("ZQXExternal"))
            #expect(text.contains("ZQXSecond"))
        }
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func collapsedDrawing(options: SanitizeOptions) throws {
        var sheet = Worksheet(name: "Sheet", rows: [["Open"]])
        sheet.hiddenColumns = [1]
        sheet.hiddenRows = Set(4...10)
        let jpeg = try images()[0]
        try sheet.addPicture(jpeg, at: "A5", size: .pt(width: 20, height: 20), name: "Fixed")
        for (end, name) in [("H20", "Wide"), ("A9", "ZQXCollapsedPicture")] {
            sheet.drawings.append(WorksheetDrawing(from: try CellAddress("A4"), to: try CellAddress(end),
                                                   name: name, content: .picture(jpeg), isAuthored: true))
        }
        let (clean, report) = try OfficeDocument(Workbook(sheets: [sheet])).sanitized(options: options)
        #expect(report.removedHiddenShapes == 1)
        try checkArchive(clean.data())
        guard case .spreadsheet(let book) = clean else { return }
        #expect(book.sheets[0].drawings.compactMap(\.name) == ["Fixed", "Wide"])
    }

    @Test func odpDoesNotDrawHiddenGroupChildren() throws {
        var hidden = PageElement.textBox(TextBox(TextBody("ZQXPrivate"), frame: frame))
        hidden.isHidden = true
        let group = ShapeGroup(frame: frame, elements: [hidden, .textBox(TextBox(TextBody("VISIBLE"), frame: frame))])
        let document = OfficeDocument(Presentation(slides: [Slide(elements: [.group(group)])]))
        let data = try document.convertData(to: .odp)
        #expect(try OfficeDocument(data: data).plainText().contains("VISIBLE"))
        try checkArchive(data)
    }

    private func expectLimit(_ operation: () throws -> Void) throws {
        do {
            try operation()
            Issue.record("Expected a limit error")
        } catch OfficeError.limitExceeded {
            return
        }
    }

    @Test func pngBounds() throws {
        let png = try PNGCodec.encodeRGBA(width: 10, height: 10, rgba: Array(repeating: 255, count: 400))
        try expectLimit { _ = try PNGCodec.decode(png, limits: SecurityLimits(maxEntryUncompressedSize: 409)) }
        #expect(try PNGCodec.decode(png, limits: SecurityLimits(maxEntryUncompressedSize: 410)).colorData.count == 300)
        let solid = try PNGCodec.encodeRGBA(width: 150, height: 150, rgba: Array(repeating: 255, count: 90_000))
        #expect(try PNGCodec.decode(solid).colorData.count == 67_500)
        for ratio in [199, 200, 201, 500] {
            let decoded = try PNGCodec.decode(solid, limits: SecurityLimits(maxCompressionRatio: ratio))
            #expect(decoded.colorData.count == 67_500)
        }
        let surplus = try SwiftOfficeCore.Compression.zlibCompress(Data(repeating: 0, count: 411))
        let padded = Data(png.prefix(33)) + chunk("IDAT", surplus) + chunk("IEND", Data())
        #expect(try PNGCodec.decode(padded, limits: SecurityLimits(maxEntryUncompressedSize: 411)).colorData.count == 300)
        try expectLimit { _ = try PNGCodec.decode(padded, limits: SecurityLimits(maxEntryUncompressedSize: 410)) }
        let paddedPicture = PageElement.picture(Picture(ImageAsset(data: padded), frame: frame))
        let paddedDeck = OfficeDocument(Presentation(slides: [Slide(elements: [paddedPicture])]))
        try expectLimit { _ = try paddedDeck.exportPDF(limits: SecurityLimits(maxEntryUncompressedSize: 410)) }
        let picture = PageElement.picture(Picture(ImageAsset(data: png), frame: frame))
        let group = ShapeGroup(frame: frame, elements: [picture])
        let deck = OfficeDocument(Presentation(slides: [Slide(elements: [.group(group)])]))
        try expectLimit { _ = try deck.exportPDF(limits: SecurityLimits(maxEntryUncompressedSize: 409)) }
        let pdf = try deck.exportPDF(limits: SecurityLimits(maxEntryUncompressedSize: 410))
        #expect(pdf.range(of: Data("/Subtype /Image".utf8)) != nil)
        // Each of the seven Adam7 passes has a separate filter byte per row.
        var adam = Data(png.prefix(8))
        var header = Data(png[16..<29])
        header[12] = 1
        let scanlines = try SwiftOfficeCore.Compression.zlibCompress(Data(repeating: 0, count: 420))
        adam += chunk("IHDR", header) + chunk("IDAT", scanlines) + chunk("IEND", Data())
        try expectLimit { _ = try PNGCodec.decode(adam, limits: SecurityLimits(maxEntryUncompressedSize: 410)) }
        let interlaced = try PNGCodec.decode(adam, limits: SecurityLimits(maxEntryUncompressedSize: 420))
        #expect(interlaced.colorData.count == 300)
        #expect(interlaced.alphaData == Data(repeating: 0, count: 100))
        header[8] = 1
        header[9] = 0
        let packed = Data(png.prefix(8)) + chunk("IHDR", header) + png.dropFirst(33)
        try expectLimit { _ = try PNGCodec.decode(packed, limits: SecurityLimits(maxEntryUncompressedSize: 399)) }
        for offset in [0, 4] {
            header.replaceSubrange(offset..<(offset + 4), with: [0x7F, 255, 255, 255])
        }
        let huge = Data(png.prefix(8)) + chunk("IHDR", header) + png.dropFirst(33)
        let unlimitedAxes = SecurityLimits(maxEntryUncompressedSize: .max, maxTotalUncompressedSize: .max,
                                           maxImageDimension: 0, maxImagePixels: 0)
        try expectLimit { _ = try PNGCodec.decode(huge, limits: unlimitedAxes) }
    }

    @Test func sparsePivotsAndResultBounds() throws {
        var sheet = Worksheet(name: "Source", rows: [["Key", "Axis", "Amount"]])
        sheet["A1048576"] = "Last"
        sheet["B1048576"] = "Only"
        sheet["C1048576"] = 3
        let pivot = PivotTable(name: "P", sourceSheetName: "Source", sourceRange: try CellRange("A1:C1048576"),
                               targetSheetName: "Result", targetOrigin: try CellAddress("A1"), rowFields: ["Key"],
                               columnFields: ["Axis"], valueFields: [.init(sourceColumn: "Amount")])
        var book = Workbook(sheets: [sheet])
        try PivotTableEngine.refresh(pivot, in: &book, limits: SecurityLimits(maxXMLNodeCount: 12))
        #expect(book.sheets[1]["B3"]?.value == .number(3))
        for row in 2...10 {
            sheet["A\(row)"] = Cell(.text("row\(row)"))
            sheet["B\(row)"] = Cell(.text("col\(row)"))
            sheet["C\(row)"] = 5
        }
        book.sheets[0] = sheet
        book.pivotTables = [pivot]
        let before = book
        for size in [2, 25, 100] {
            let limits = SecurityLimits(maxXMLNodeCount: size)
            try expectLimit { try book.refreshPivotTables(limits: limits) }
            try expectLimit { _ = try book.data(isReproducible: true, limits: limits) }
            #expect(book == before)
        }
    }
}

extension NonInterferenceSanitizerTests {
    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func selectiveDependencies(options: SanitizeOptions) throws {
        var report = Worksheet(name: "Report", rows: [["Team", "Amount"], ["A", 50], ["B", 70]])
        report["A5"] = 2
        report["A6"] = 7
        report["C1"] = Cell(.text("Our website"), formula: #"HYPERLINK("https://example.com","Our website")"#)
        report["F1"] = Cell(.blank, formula: #"HYPERLINK("https://example.com","Contact")"#)
        report["C2"] = Cell(.number(120), formula: "SUM(B2:B3)")
        report["C3"] = Cell(.number(9), formula: "SUM(A5:A6)")
        report["C4"] = Cell(.number(129), formula: "C2+C3")
        report["C5"] = Cell(.number(120), formula: "SUM(PublicRange)")
        report["D1"] = Cell(.text("ZQXName"), formula: "SUM(PrivateRange)")
        report["D2"] = Cell(.text("ZQXChain"), formula: "D1")
        report["D3"] = Cell(.text("ZQXRange"), formula: "SUM(D1:D2)")
        report["D4"] = Cell(.text("ZQXRow"), formula: "SUM(Scratch!A1:A3)")
        report["D5"] = Cell(.number(42), formula: "SUM(Scratch!B4:B5)")
        report["E1"] = Cell(.text("ZQXOffset"), formula: "OFFSET(Scratch!A1,1,0)")
        report["E2"] = Cell(.text("ZQXIndirect"), formula: #"INDIRECT("Scratch!A"&2)"#)
        report["E3"] = Cell(.number(42), formula: "OFFSET(Scratch!B3,1,0)")
        report["F2"] = Cell(.number(50.25), formula: #"INDIRECT("B2")+RAND()"#)
        report["F3"] = Cell(.number(44555), formula: #"INDIRECT("B2")+TODAY()"#)
        report["F4"] = Cell(.number(54), formula: "OFFSET(B1,1,0)+MYUDF(1)")
        var other = Worksheet(name: "Scratch", rows: [[1], ["ZQXSecret"], [2], [0, 42]])
        other.hiddenRows = [2]
        let names = ["PublicRange": "Report!$B$2:$B$3", "PrivateRange": "Scratch!$A$1:$A$3"]
        let input = Workbook(sheets: [report, other], definedNames: names)
        let (clean, result) = try OfficeDocument(input).sanitized(options: options)
        guard case .spreadsheet(let book) = clean else { return }
        #expect(result.scrubbedDerivedCaches == 6)
        #expect(book.sheets[0]["C1"]?.value == .text("Our website"))
        #expect(book.sheets[0]["C1"]?.formula == nil)
        #expect(book.sheets[0]["F1"]?.value == .text("Contact"))
        for address in ["C2", "C3", "C4", "C5", "D5", "E3", "F2", "F3", "F4"] {
            #expect(book.sheets[0][address]?.value == report[address]?.value)
            #expect(book.sheets[0][address]?.formula == report[address]?.formula)
        }
        try checkArchive(clean.data())
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum], [false, true])
    func pivotSource(options: SanitizeOptions, dependsOnSecret: Bool) throws {
        var source = Worksheet(name: "Data", rows: [["Team", "Amount", "Input"], ["A", 0, 50], ["B", 0, 70]])
        source["B2"] = Cell(.number(50), formula: dependsOnSecret ? "Scratch!A2" : "SUM(C2:C2)")
        source["B3"] = Cell(.number(70), formula: "C3")
        var scratch = Worksheet(name: "Scratch", rows: [[0], [50]])
        scratch.hiddenRows = [2]
        let pivot = PivotTable(name: "Total", sourceSheetName: "Data", sourceRange: try CellRange("A1:B3"),
                               targetSheetName: "Summary", targetOrigin: try CellAddress("A1"),
                               rowFields: ["Team"], valueFields: [.init(sourceColumn: "Amount")])
        var book = Workbook(sheets: [source, scratch], pivotTables: [pivot])
        try book.refreshPivotTables()
        #expect(book.sheets[2]["B4"]?.value == .number(120))
        let downstream = PivotTable(name: "Rollup", sourceSheetName: "Summary", sourceRange: try CellRange("A1:B3"),
                                    targetSheetName: "Final", targetOrigin: try CellAddress("A1"),
                                    rowFields: ["Team"], valueFields: [.init(sourceColumn: pivot.valueFields[0].resolvedDisplayName)])
        book.pivotTables.append(downstream)
        try book.refreshPivotTables()
        #expect(book[sheet: "Final"]?["B4"]?.value == .number(120))
        book.sheets[0]["E2"] = Cell(.number(120), formula: "Summary!B4")
        book.sheets[0]["E3"] = Cell(.number(121), formula: "E2+1")
        let (clean, _) = try OfficeDocument(data: book.data()).sanitized(options: options)
        guard case .spreadsheet(let output) = clean else { return }
        if dependsOnSecret {
            #expect(output.pivotTables.isEmpty)
            #expect(output.sheets[2]["B4"] == nil)
            #expect(output.sheets[2]["B2"] == nil)
            #expect(output[sheet: "Final"]?["B4"] == nil)
            #expect(output.sheets[0]["E2"]?.value == .blank)
            #expect(output.sheets[0]["E3"]?.value == .blank)
        } else {
            #expect(output.pivotTables.count == 2)
            #expect(output[sheet: "Final"]?["B4"]?.value == .number(120))
            #expect(output.sheets[0]["E2"]?.value == .number(120))
            #expect(output.sheets[0]["E3"]?.value == .number(121))
            let values = ["B2", "B3", "B4"].compactMap { output.sheets[2][$0]?.value }
            #expect(values == [.number(50), .number(70), .number(120)])
        }
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func formatSections(options: SanitizeOptions) throws {
        let visible: [(String, CellValue)] = [
            (";;", .text("TXT")), (";", .text("TXT")), ("0;;", .number(19)), (";#;", .number(-1)),
            (";;?", .number(0)), (";;;@", .text("OK")), ("yyyy-mm-dd", .number(41414)), ("General", .number(2)),
            (#"0;0;0;"constant""#, .text("Label")), (#";;;"hidden""#, .text("Visible literal")),
            (#""Yes";"Yes";"No""#, .number(1)), (#""Yes";"Yes";"No""#, .number(0)), (#"0;0;"zero""#, .number(0)),
            (try #require(SpreadsheetFormat.builtInFormatCode(for: 41)), .number(0)),
            (try #require(SpreadsheetFormat.builtInFormatCode(for: 42)), .number(0))
        ]
        let hidden: [(String, CellValue)] = [
            (#";;;"hidden""#, .number(1)), (#";;;\ "#, .number(1)), ("_);_);_);_)", .number(1)), ("**;**;**;**", .number(1)),
            ("0;;", .number(-1)), ("0;0;;@", .number(0)), (#"0;0;0;"  ""#, .text("ZQXMask"))
        ]
        let cells = (visible + hidden).map { Cell($0.1, style: CellStyle(numberFormat: $0.0)) }
        var sheet = Worksheet(name: "Data", rows: [cells])
        sheet["A2"] = Cell(.blank, style: CellStyle(numberFormat: ";;;"), formula: #""ZQXUncached""#)
        sheet["B2"] = Cell(.blank, style: CellStyle(numberFormat: "0;;;"), formula: "1+1")
        let (clean, result) = try OfficeDocument(Workbook(sheets: [sheet])).sanitized(options: options)
        guard case .spreadsheet(let output) = clean else { return }
        #expect(result.removedMaskedCells == hidden.count + 1)
        #expect(output.sheets[0]["A2"] == nil)
        #expect(output.sheets[0]["B2"]?.formula == "1+1")
        for (index, cell) in cells.enumerated() {
            let address = try CellAddress(row: 1, column: index + 1)
            #expect(output.sheets[0].cells[address]?.value == (index < visible.count ? cell.value : nil))
        }
        try checkArchive(clean.data())
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum], [false, true])
    func visibleChart(options: SanitizeOptions, external: Bool) throws {
        let chart = OfficeChart(.line, categories: ["Public"], series: [ChartSeries(name: "Amount", values: [7263541])])
        let slide = Slide(elements: [.chart(ChartElement(chart, frame: frame))])
        var package = try OPCPackage(data: Presentation(slides: [slide]).data())
        let path = try #require(package.partPaths.first { $0.hasSuffix(".xlsx") })
        if external {
            let part = try #require(package.partPaths.first { $0.hasSuffix("chart1.xml") })
            let link = try #require(package.relationships(for: part).first { $0.type.hasSuffix("/package") })
            package.relationshipsByPart[part]?.removeAll { $0.id == link.id }
            package.link(part, "oleObject", id: link.id)
            package.removePart(path)
        } else {
            var book = try Workbook(data: #require(package.partData(path)))
            book.sheets[0].hiddenColumns = [8]
            book.sheets[0]["H2"] = "ZQXScratch"
            package.setBinaryPart(path, data: try book.data())
        }
        let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: options)
        let output = try OPCPackage(data: clean.data()).searchableText().filter { $0.place.hasSuffix("chart1.xml") }
        #expect(output.contains { $0.text.contains("7263541") && $0.text.contains("Public") })
        try checkArchive(clean.data())
    }
}

extension NonInterferenceSanitizerTests {
    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func wordHiddenDrawing(options: SanitizeOptions) throws {
        let png = try images()[1]
        let image = WordInline.image(WordImage(image: png, width: 24, height: 24))
        let doc = WordDocument(blocks: [.paragraph(WordParagraph(content: [.text(WordRun("VISIBLE")), image]))])
        var package = try OPCPackage(data: doc.data())
        try package.replace("<wp:docPr ", with: #"<wp:docPr hidden="1" descr="ZQXDrawing" "#, in: WordThreats.main)
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: options)
        #expect(report.removedHiddenShapes == 1)
        #expect(clean.plainText().contains("VISIBLE"))
        guard case .word(let word) = clean else { return }
        #expect(word.mediaAssets.isEmpty)
        try checkArchive(clean.data())
    }

    @Test func preservedAnchor() throws {
        var sheet = Worksheet(name: "Main", rows: [["Open"]])
        sheet.hiddenRows = Set(4...10)
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let shape = SheetThreats.shape("").replacingOccurrences(of: "KEPT", with: "ZQXCollapsed")
        try SheetThreats.addDrawing(&package, shape)
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        #expect(report.removedHiddenShapes == 1)
        try checkArchive(clean.data())
    }

    @Test func prunesOnlyExclusivelyHiddenReferences() throws {
        var package = try Fixture.workbook()
        let hidden = """
        <xdr:graphicFrame xmlns:other="\(OOX.rel)"><xdr:nvGraphicFramePr>
        <xdr:cNvPr id="42" name="ZQXFrame" hidden="1"/></xdr:nvGraphicFramePr>
        <a:graphic><a:graphicData uri="urn:diagram"><a:relIds other:dm="rData" other:lo="rShared"/>
        <mc:AlternateContent xmlns:mc="\(OOX.mc)" xmlns:cx="http://schemas.microsoft.com/office/drawing/2014/chartex">
        <mc:Choice Requires="cx"><cx:chart other:id="rChart"/></mc:Choice><mc:Fallback/></mc:AlternateContent>
        </a:graphicData></a:graphic></xdr:graphicFrame>
        """
        try SheetThreats.addDrawing(&package, hidden)
        let path = "/xl/drawings/drawing1.xml"
        let visible = "<xdr:absoluteAnchor>" + SheetThreats.shape("", #"<a:ext r:lo="rShared"/>"#) + "</xdr:absoluteAnchor>"
        try package.insert(visible, before: "</xdr:wsDr>", in: path)
        for (id, kind, part) in [("rData", "diagramData", "diagrams/data1"), ("rChart", "chartEx", "charts/chartEx1"),
                                 ("rShared", "diagramLayout", "diagrams/layout1")] {
            let text = id == "rShared" ? "VISIBLE_LAYOUT" : "ZQXHidden"
            package.add("/xl/\(part).xml", "application/xml", "<data>\(text)</data>")
            package.link(path, kind, id: id, to: "../\(part).xml")
        }
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        #expect(report.removedHiddenShapes == 1)
        let output = try OPCPackage(data: clean.data())
        #expect(try output.searchableText().contains { $0.text.contains("VISIBLE_LAYOUT") })
        #expect(!output.partPaths.contains("/xl/diagrams/data1.xml"))
        #expect(!output.partPaths.contains("/xl/charts/chartEx1.xml"))
        try checkArchive(clean.data())
    }

    private var profile: Data {
        var bytes = Data(repeating: 0, count: 132)
        bytes[3] = 132
        bytes.replaceSubrange(12..<24, with: "mntrRGB XYZ ".utf8)
        bytes.replaceSubrange(36..<40, with: "acsp".utf8)
        return bytes
    }

    @Test func jpegColorOrientationAndPadding() throws {
        func segment(_ marker: UInt8, _ bytes: Data) -> Data {
            Data([255, marker, 0, UInt8(bytes.count + 2)]) + bytes
        }
        let rgb = try JPEGCodec.encodeRGBA(width: 1, height: 1, rgba: [97, 89, 200, 255])
        let adobe = segment(238, Data("Adobe".utf8) + Data([0, 100, 0, 0, 0, 0, 0]))
        let icc = segment(226, Data("ICC_PROFILE\0".utf8) + Data([1, 2]) + profile.prefix(70))
            + segment(226, Data("ICC_PROFILE\0".utf8) + Data([2, 2]) + profile.dropFirst(70))
        let tiff = Data([73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0])
        let exif = segment(225, Data("Exif\0\0".utf8) + tiff + Data("ZQXGPSAuthorThumbnail".utf8))
        let xmp = segment(225, Data("ZQXXMP".utf8)) + segment(226, Data("FPXRZQX".utf8)) + segment(254, Data("ZQXComment".utf8))
        var original = rgb
        original.insert(contentsOf: adobe + icc + exif + xmp, at: 2)
        let expected = try JPEGCodec.decodeToRGBA(original).rgba
        original.insert(contentsOf: [10, 0, 0], at: 2)
        original.removeLast(2)
        let clean = try #require(try MediaMetadataScrubber.raster(original))
        #expect(clean.suffix(2) == Data([255, 217]))
        #expect(clean.range(of: adobe) != nil)
        #expect(clean.range(of: icc) != nil)
        #expect(clean.range(of: Data("ZQX".utf8)) == nil)
        #expect(try ImageAsset(data: clean).inspectMetadata().exifOrientation == 6)
        #expect(try JPEGCodec.decodeToRGBA(clean).rgba == expected)
        #expect(try MediaMetadataScrubber.raster(clean) == clean)
    }

    @Test func pngChunkLengthCrossesAByteBoundary() throws {
        let pixels = try PNGCodec.encodeRGBA(width: 2, height: 1, rgba: [1, 2, 3, 255, 4, 5, 6, 255])
        for length in [255, 256, 257] {
            var image = pixels
            let comment = Data("Note\0".utf8) + Data(repeating: 65, count: length - 5)
            image.insert(contentsOf: chunk("tEXt", comment), at: 33)
            let clean = try #require(try MediaMetadataScrubber.raster(image))
            #expect(clean.range(of: comment) == nil)
            #expect(try PNGCodec.decode(clean).colorData == Data([1, 2, 3, 4, 5, 6]))
        }
    }

    @Test func pngColorAndTransparency() throws {
        var png = try PNGCodec.encodeRGBA(width: 1, height: 1, rgba: [45, 67, 89, 255])
        let compressed = try SwiftOfficeCore.Compression.zlibCompress(profile)
        let icc = chunk("iCCP", Data("ZQXProfile\0\0".utf8) + compressed)
        let privateData = chunk("ZZZZ", Data("ZQXUnknown".utf8)) + chunk("tRNS", Data("ZQXTransparency".utf8))
        png.insert(contentsOf: icc + privateData, at: 33)
        let clean = try #require(try MediaMetadataScrubber.raster(png))
        #expect(clean.range(of: Data("ZQX".utf8)) == nil)
        #expect(clean.range(of: chunk("iCCP", Data("ICC\0\0".utf8) + compressed)) != nil)
        #expect(try PNGCodec.decode(clean).colorData == Data([45, 67, 89]))
    }

    @Test func nestedSVGAndCSS() throws {
        let png = try images()[1].data
        let uri = "data:image/png;base64," + png.base64EncodedString()
        let nested = #"<svg xmlns="http://www.w3.org/2000/svg"><metadata>ZQXNested</metadata><rect id="inner"/></svg>"#
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/" i:label="ZQXLabel">
        <i:aipgf>ZQXAdobe</i:aipgf><image href="  \(uri) "/><rect style="fill:url('\(uri)')"/>
        <style>.img { background:url(\(uri)) }</style><image href="data:image/svg+xml;base64,\(Data(nested.utf8).base64EncodedString())"/>
        </svg>
        """
        var document = try XMLTreeParser.parse(svg)
        try MediaMetadataScrubber.svg(&document.root, limits: .standard, removeLinks: true)
        let clean = String(decoding: try XMLWriter.serialize(document), as: UTF8.self)
        checkText(clean)
        let sanitized = try #require(try MediaMetadataScrubber.raster(png))
        #expect(clean.components(separatedBy: sanitized.base64EncodedString()).count == 4)
        SanitizerSVG.scrub(&document.root, cleanImages: true)
        let output = String(decoding: try XMLWriter.serialize(document), as: UTF8.self)
        #expect(output.components(separatedBy: sanitized.base64EncodedString()).count == 4)
        let href = try #require(document.root.children(localName: "image").last?[attribute: "href"])
        let inner = try #require(Data(base64Encoded: String(href.dropFirst("data:image/svg+xml;base64,".count))))
        #expect(String(decoding: inner, as: UTF8.self).contains("inner"))
        #expect(inner.range(of: Data("ZQX".utf8)) == nil)
    }
}

extension NonInterferenceSanitizerTests {
    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func emptyHiddenAxes(options: SanitizeOptions) throws {
        var sheet = Worksheet(name: "Data", rows: [["Team", "Amount", "Calculation"], ["A", 50], ["B", 70]])
        sheet["C2"] = Cell(.number(120), formula: "SUM(B:B)")
        sheet["C3"] = Cell(.number(50), formula: #"VLOOKUP("A",A:B,2,FALSE)"#)
        sheet["D4"] = Cell(.number(290), formula: "SUM(2:3)")
        sheet["B777"] = Cell(.blank, style: CellStyle(numberFormat: "0"))
        sheet.hiddenRows = Set(500...80_499)
        sheet.hiddenColumns = [7, 8]
        let pivot = PivotTable(name: "Total", sourceSheetName: "Data", sourceRange: try CellRange("A1:C3"),
                               targetSheetName: "Summary", targetOrigin: try CellAddress("A1"),
                               rowFields: ["Team"], valueFields: [.init(sourceColumn: "Calculation")])
        var book = Workbook(sheets: [sheet], pivotTables: [pivot])
        try book.refreshPivotTables()
        let (clean, report) = try OfficeDocument(book).sanitized(options: options)
        guard case .spreadsheet(let output) = clean else { return }
        #expect(report.scrubbedDerivedCaches == 0)
        #expect(output.sheets[0]["C2"]?.value == .number(120))
        #expect(output.sheets[0]["C3"]?.value == .number(50))
        #expect(output.sheets[0]["D4"]?.value == .number(290))
        #expect(output.sheets[1]["B4"]?.value == .number(170))
        #expect(output.pivotTables.count == 1)
    }

    @Test(arguments: ["OFFSET(Public!$B$1,0,0,3,1)", #"INDIRECT("Public!B1:B3")"#], [false, true])
    func dynamicChartNames(expression: String, populated: Bool) throws {
        var package = try Fixture.workbook()
        try SheetThreats.names("<definedName name=\"Series\">\(expression)</definedName>")(&package)
        try SheetThreats.addChart(&package, formula: "[0]!Series", cache: "PRIVATE_CHART")
        if populated {
            try package.replace("<row r=\"3\"", with: "<row r=\"3\" hidden=\"1\"", in: SheetThreats.sheet)
        } else {
            try SheetThreats.cells("<row r=\"77\" hidden=\"1\"/>")(&package)
        }
        let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        let chart = try #require(try OPCPackage(data: clean.data()).partData("/xl/charts/chart1.xml"))
        let xml = String(decoding: chart, as: UTF8.self)
        #expect(xml.contains("PRIVATE_CHART") == !populated)
        #expect(xml.contains("41975309") == !populated)
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func changedPivotTotal(options: SanitizeOptions) throws {
        var data = Worksheet(name: "Data", rows: [["Team", "Value"], ["A", 50], ["B", 70], ["A", 9]])
        data.hiddenRows = [4]
        let pivot = PivotTable(name: "Total", sourceSheetName: "Data", sourceRange: try CellRange("A1:B4"),
                               targetSheetName: "Summary", targetOrigin: try CellAddress("A1"),
                               rowFields: ["Team"], valueFields: [.init(sourceColumn: "Value")])
        var book = Workbook(sheets: [data], pivotTables: [pivot])
        try book.refreshPivotTables()
        #expect(book.sheets[1]["B4"]?.value == .number(129))
        book.sheets[0]["D1"] = Cell(.number(129), formula: "Summary!B4")
        book.sheets[0]["D2"] = Cell(.number(70), formula: "Summary!B3")
        book.sheets[0]["D3"] = Cell(.number(130), formula: "D1+1")
        let (clean, _) = try OfficeDocument(data: book.data()).sanitized(options: options)
        guard case .spreadsheet(let output) = clean else { return }
        #expect(output.sheets[1]["B4"]?.value == .number(120))
        #expect(output.sheets[0]["D1"]?.value == .blank)
        #expect(output.sheets[0]["D2"]?.value == .number(70))
        #expect(output.sheets[0]["D3"]?.value == .blank)
        #expect(!clean.plainText().contains("129"))
    }
}

extension NonInterferenceSanitizerTests {
    private func wordDrawing(_ content: String, hidden: Bool) -> String {
        """
        <w:drawing><wp:inline xmlns:wp="\(OOX.wpDrawing)"><wp:extent cx="500000" cy="500000"/>
        <wp:docPr id="90" name="Drawing" hidden="\(hidden ? 1 : 0)"/>
        <a:graphic xmlns:a="\(OPCNamespaces.drawingML)">\(content)</a:graphic></wp:inline></w:drawing>
        """
    }

    @Test func wordGroupKeepsVisibleSibling() throws {
        var package = try Fixture.word()
        let xml = """
        <a:graphicData uri="urn:group"><wpg:wgp xmlns:wpg="\(OOX.ms)/word/2010/wordprocessingGroup" xmlns:wps="\(OOX.wps)">
        <wpg:cNvPr id="1" name="Group"/><wps:wsp><wps:cNvPr id="2" hidden="1" name="ZQXChild"/>
        <wps:txbx><w:txbxContent><w:p>\(WordThreats.run("ZQXSecret"))</w:p></w:txbxContent></wps:txbx></wps:wsp>
        <wps:wsp><wps:cNvPr id="3" name="Sibling"/>
        <wps:txbx><w:txbxContent><w:p>\(WordThreats.run("VISIBLE_SIBLING"))</w:p></w:txbxContent></wps:txbx></wps:wsp>
        </wpg:wgp></a:graphicData>
        """
        let group = """
        <w:p><mc:AlternateContent xmlns:mc="\(OOX.mc)" xmlns:wps="\(OOX.wps)">
        <mc:Choice Requires="wps"><w:r>\(wordDrawing(xml, hidden: false))</w:r></mc:Choice>
        <mc:Fallback>\(WordThreats.textBox("<w:p>\(WordThreats.run("ZQXGroupFallback"))</w:p>"))</mc:Fallback>
        </mc:AlternateContent></w:p>
        """
        try WordThreats.body(group)(&package)
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        #expect(report.removedHiddenShapes == 1)
        let output = try OPCPackage(data: clean.data())
        #expect(try output.searchableText().contains { $0.text.contains("VISIBLE_SIBLING") })
        try checkArchive(clean.data())
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum])
    func wordFallbackAndHiddenVML(options: SanitizeOptions) throws {
        var package = try Fixture.word()
        let fallback = WordThreats.textBox("<w:p>\(WordThreats.run("ZQXFallback"))</w:p>")
        let hidden = WordThreats.textBox("<w:p>\(WordThreats.run("ZQXVML"))</w:p>")
            .replacingOccurrences(of: "width:100pt", with: "VISIBILITY: hidden; width:100pt")
        let choice = wordDrawing("<a:graphicData uri=\"urn:ZQXChoice\"/>", hidden: true)
        let xml = """
        <w:p><mc:AlternateContent xmlns:mc="\(OOX.mc)" xmlns:wps="\(OOX.wps)">
        <mc:Choice Requires="wps"><w:r>\(choice)</w:r></mc:Choice><mc:Fallback>\(fallback)</mc:Fallback>
        </mc:AlternateContent>\(hidden)\(WordThreats.run("VISIBLE_TEXT"))</w:p>
        """
        try WordThreats.body(xml)(&package)
        let (clean, result) = try OfficeDocument(data: package.serialize()).sanitized(options: options)
        #expect(result.removedHiddenShapes == 2)
        #expect(clean.plainText().contains("VISIBLE_TEXT"))
        try checkArchive(clean.data())
    }

    @Test(arguments: ["word", "xl", "ppt"], [false, true])
    func smartArtDrawingAndMedia(folder: String, modelOwnsLink: Bool) throws {
        let dgm = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
        let dsp = "http://schemas.microsoft.com/office/drawing/2008/diagram"
        let graphic = """
        <a:graphicData uri="\(dgm)"><dgm:relIds xmlns:dgm="\(dgm)" xmlns:r="\(OOX.rel)" r:dm="rData"/></a:graphicData>
        """
        var package: OPCPackage
        let path: String
        if folder == "word" {
            package = try Fixture.word()
            path = WordThreats.main
            try WordThreats.body("<w:p><w:r>\(wordDrawing(graphic, hidden: true))</w:r></w:p>")(&package)
        } else {
            let ns = folder == "ppt" ? "p" : "xdr"
            let shape = """
            <\(ns):graphicFrame><\(ns):nvGraphicFramePr><\(ns):cNvPr id="97" name="Diagram" hidden="1"/>
            <\(ns):cNvGraphicFramePr/></\(ns):nvGraphicFramePr><\(ns):xfrm><a:off x="0" y="0"/><a:ext cx="900" cy="900"/></\(ns):xfrm>
            <a:graphic>\(graphic)</a:graphic></\(ns):graphicFrame>
            """
            if folder == "xl" {
                package = try Fixture.workbook()
                path = "/xl/drawings/drawing1.xml"
                try SheetThreats.addDrawing(&package, shape)
            } else {
                package = try Fixture.deck()
                path = SlideThreats.slide
                try package.insert(shape, before: "</p:spTree>", in: path)
            }
        }
        let model = "/\(folder)/diagrams/data1.xml", drawing = "/\(folder)/diagrams/drawing7.xml"
        let media = "/\(folder)/media/private.png"
        package.add(model, "application/vnd.openxmlformats-officedocument.drawingml.diagramData+xml", """
        <dgm:dataModel xmlns:dgm="\(dgm)" xmlns:a="\(OPCNamespaces.drawingML)"><dgm:ptLst><dgm:pt modelId="1">
        <dgm:t><a:p><a:r><a:t>ZQXModel</a:t></a:r></a:p></dgm:t></dgm:pt></dgm:ptLst><dgm:extLst><a:ext uri="urn:x">
        <dsp:dataModelExt xmlns:dsp="\(dsp)" relId="rDraw"/></a:ext></dgm:extLst></dgm:dataModel>
        """)
        package.add(drawing, "application/vnd.ms-office.drawingml.diagramDrawing+xml", """
        <dsp:drawing xmlns:dsp="\(dsp)" xmlns:a="\(OPCNamespaces.drawingML)" xmlns:r="\(OOX.rel)"><dsp:spTree><dsp:sp modelId="1">
        <dsp:txBody><a:p><a:r><a:t>ZQXDrawing</a:t></a:r></a:p></dsp:txBody><a:blip r:embed="rPic"/></dsp:sp></dsp:spTree></dsp:drawing>
        """)
        package.setBinaryPart(media, contentType: "image/png", data: Fixture.png)
        package.link(path, "diagramData", id: "rData", to: model)
        package.link(modelOwnsLink ? model : path, "\(OOX.ms)/2007/relationships/diagramDrawing", id: "rDraw", to: drawing)
        package.link(drawing, "image", id: "rPic", to: media)
        let (clean, _) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        let output = try OPCPackage(data: clean.data())
        for part in [model, drawing, media] { #expect(!output.partPaths.contains(part), "\(part)") }
        #expect(clean.plainText().contains("VISIBLE"))
        try checkArchive(clean.data())
    }

    @Test func cssQuotedImages() throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="100%"><metadata>ZQXPrivate</metadata><text>Keep%20this</text></svg>"#
        let escaped = svg.replacingOccurrences(of: "\"", with: "\\\"")
        let css = """
        .a { fill:url("data:image/svg+xml;utf8,\(escaped)") }
        .b { mask:url('data:image/svg+xml;utf8,\(svg)') }
        .c { fill:url("data:image/svg+xml;utf8,<svg broken ZQXBad>") }
        """
        var root = CoreXMLElement("svg", elements: [CoreXMLElement("style", children: [.text(css)])])
        try MediaMetadataScrubber.svg(&root, limits: .standard, removeLinks: true)
        SanitizerSVG.scrub(&root, cleanImages: true)
        let rewritten = root.textContent
        #expect(!rewritten.contains("ZQX"))
        let images = rewritten.components(separatedBy: "data:image/svg+xml;base64,").dropFirst()
        #expect(images.count == 2)
        for encoded in images {
            let payload = encoded.prefix { $0 != "\"" && $0 != "'" }
            let bytes = try #require(Data(base64Encoded: String(payload)))
            let nested = try XMLTreeParser.parse(bytes)
            #expect(nested.root.textContent == "Keep this")
            #expect(nested.root[attribute: "width"] == "100%")
        }
    }

    @Test func damagedRasterRecovery() throws {
        var png = try PNGCodec.encodeRGBA(width: 2, height: 1, rgba: [1, 2, 3, 255, 4, 5, 6, 255])
        png.removeLast(12)
        var bad = chunk("sRGB", Data([0]))
        bad[bad.count - 1] ^= 1
        png.insert(contentsOf: bad + chunk("iTXt", Data("ZQXComment".utf8)), at: 33)
        let repaired = try #require(try MediaMetadataScrubber.raster(png))
        #expect(try PNGCodec.decode(repaired).colorData == Data([1, 2, 3, 4, 5, 6]))
        #expect(repaired.range(of: Data("ZQX".utf8)) == nil)
        #expect(repaired.range(of: Data("sRGB".utf8)) == nil)
        var package = try OPCPackage(data: word())
        let jpgPath = try #require(package.partPaths.first { $0.hasSuffix(".jpg") || $0.hasSuffix(".jpeg") })
        let pngPath = try #require(package.partPaths.first { $0.hasSuffix(".png") })
        let truncated = Data([255, 216, 255, 225, 255, 255]) + Data("ZQXBroken".utf8)
        package.setBinaryPart(jpgPath, data: truncated)
        png[30] ^= 1
        package.setBinaryPart(pngPath, data: png)
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        #expect(report.removedImageMetadata >= 2)
        try checkArchive(clean.data())
        let output = try OPCPackage(data: clean.data())
        let jpg = try #require(output.partData(jpgPath))
        let replacement = try #require(output.partData(pngPath))
        #expect(try JPEGCodec.decodeToRGBA(jpg).width == 1)
        #expect(try PNGCodec.decode(replacement).alphaData == Data([0]))
        let (_, second) = try clean.sanitized(options: .strict)
        #expect(second.removedImageMetadata == 0)
    }
}

extension NonInterferenceSanitizerTests {
    @Test(arguments: [SanitizeOptions.strict, .maximum], [false, true])
    func dynamicRangeTotals(options: SanitizeOptions, hidesInput: Bool) throws {
        var sheet = Worksheet(name: "Data", rows: [["", "Amount"], ["", 10], ["", 20], ["", 1000], ["", 30]])
        sheet.tables = [SpreadsheetTable(name: "Sales", sheetName: "Data", range: try CellRange("B1:B5"), columnNames: ["Amount"])]
        sheet["A7"] = "ZQXUnrelated"
        sheet.hiddenRows = hidesInput ? [4, 7] : [7]
        let formulas = [
            "SUM(B2:OFFSET(B6,-1,0))", "SUM(OFFSET(B2,0,0):B5)", "SUM(OFFSET(B2,0,0):OFFSET(B2,3,0))",
            #"SUM(B2:INDIRECT("B5"))"#, #"SUM(INDIRECT("B2"):INDIRECT("B5"))"#,
            #"SUM(INDIRECT("Sales[Amount]"))"#, #"SUM(INDIRECT("Sales"))"#
        ]
        for (index, formula) in formulas.enumerated() {
            sheet["D\(index + 8)"] = Cell(.number(1060), formula: formula)
        }
        let (clean, _) = try OfficeDocument(Workbook(sheets: [sheet])).sanitized(options: options)
        guard case .spreadsheet(let book) = clean else { Issue.record("Expected a workbook"); return }
        for (index, formula) in formulas.enumerated() {
            let cell = try #require(book.sheets[0]["D\(index + 8)"])
            #expect(cell.value == (hidesInput ? .blank : .number(1060)), "\(formula)")
        }
        if hidesInput { #expect(!clean.plainText().contains("1060")) }
    }

    @Test(arguments: [SanitizeOptions.strict, .maximum], [false, true])
    func downstreamPivots(options: SanitizeOptions, hidesInput: Bool) throws {
        var data = Worksheet(name: "Data", rows: [["Team", "Amount"], ["A", 50], ["B", 70], ["A", 9]])
        data.hiddenRows = hidesInput ? [4] : []
        var book = Workbook(sheets: [data])
        for (index, name) in ["First", "Second", "Third"].enumerated() {
            let source = index == 0 ? "Data" : "Input\(index)"
            if index > 0 {
                let previous = index == 1 ? "First" : "Second"
                let amount = Cell(.number(129), formula: "\(previous)!B4")
                book.sheets.append(Worksheet(name: source, rows: [["Team", "Amount"], ["A", amount], ["B", 0]]))
            }
            let range = try CellRange(index == 0 ? "A1:B4" : "A1:B3")
            let pivot = PivotTable(name: "Totals\(index)", sourceSheetName: source, sourceRange: range,
                                   targetSheetName: name, targetOrigin: try CellAddress("A1"),
                                   rowFields: ["Team"], valueFields: [.init(sourceColumn: "Amount")])
            book.pivotTables.append(pivot)
            try book.refreshPivotTables()
            #expect(book[sheet: name]?["B4"]?.value == .number(129))
        }
        let (clean, _) = try OfficeDocument(data: book.data()).sanitized(options: options)
        guard case .spreadsheet(let output) = clean else { Issue.record("Expected a workbook"); return }
        #expect(output[sheet: "First"]?["B4"]?.value == .number(hidesInput ? 120 : 129))
        #expect(output.pivotTables.count == (hidesInput ? 1 : 3))
        for name in ["Second", "Third"] {
            #expect(output[sheet: name]?["B4"]?.value == (hidesInput ? nil : .number(129)))
        }
        if hidesInput { #expect(!clean.plainText().contains("129")) }
    }

    @Test func groupedVML() throws {
        var package = try Fixture.word()
        try WordThreats.body("""
        <w:p><w:r><w:pict xmlns:v="\(OOX.vml)"><v:group><v:group>
        <v:shape style="visibility:hidden"><v:textbox><w:txbxContent>
        <w:p>\(WordThreats.run("ZQXShape"))</w:p></w:txbxContent></v:textbox></v:shape>
        <v:shape><v:textbox><w:txbxContent><w:p>\(WordThreats.run("KeptShape"))</w:p></w:txbxContent></v:textbox></v:shape>
        </v:group></v:group></w:pict></w:r></w:p>
        """)(&package)
        let (clean, report) = try OfficeDocument(data: package.serialize()).sanitized(options: .strict)
        #expect(report.removedHiddenShapes == 1)
        let output = try OPCPackage(data: clean.data())
        #expect(try output.searchableText().contains { $0.text.contains("KeptShape") })
        try checkArchive(clean.data())
    }
}
