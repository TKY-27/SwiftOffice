import Foundation
import SwiftDOCX
import SwiftXLSX
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore

struct LegacyAndPerformanceTests {
    private func word(
        _ body: [UInt8], lid: UInt16 = 0x409, codePage: UInt16? = nil, foot: [UInt8] = [], depth: Int = 64
    ) throws -> WordDocument {
        var bytes = [UInt8](repeating: 0, count: 900)
        func put(_ at: Int, _ value: [UInt8]) { bytes.replaceSubrange(at..<(at + value.count), with: value) }
        put(0, Bytes.u16(0xA5EC))
        put(6, Bytes.u16(lid))
        put(32, Bytes.u16(14))
        put(62, Bytes.u16(22))
        put(76, Bytes.u32(UInt32(body.count)) + Bytes.u32(UInt32(foot.count)))
        put(152, Bytes.u16(93))
        put(154 + 33 * 8, Bytes.u32(0) + Bytes.u32(21))
        let count = UInt32(body.count + foot.count)
        var table: [UInt8] = [2] + [16, 0, count].flatMap(Bytes.u32)
        table += [0, 0] + Bytes.u32(0x4000_0000 + 1_800) + [0, 0]
        if !foot.isEmpty {
            put(154 + 2 * 8, Bytes.u32(21) + Bytes.u32(4))
            put(154 + 3 * 8, Bytes.u32(25) + Bytes.u32(8))
            table += [count, 0, UInt32(foot.count)].flatMap(Bytes.u32)
        }
        var cfb = CFBContainer()
        cfb.setStream(Data(bytes + body + foot), atPath: "WordDocument")
        cfb.setStream(Data(table), atPath: "0Table")
        if let codePage {
            var summary = Data(count: 48)
            summary[0] = 0xFE
            summary[1] = 0xFF
            summary[24] = 1
            summary[44] = 48
            summary.append(contentsOf: [24, 1, 1, 16, 2].flatMap(Bytes.u32))
            summary.append(contentsOf: Bytes.u16(codePage) + [0, 0])
            cfb.setStream(summary, atPath: "\u{5}SummaryInformation")
        }
        return try LegacyBinaryImporter.importDOC(from: cfb, limits: SecurityLimits(maxXMLDepth: depth))
    }

    @Test func compressedWordPiecesUseFixedMapping() throws {
        var bytes: [UInt8] = [0x93] + Array("test".utf8) + [0x94, 32]
        bytes += Array("5915".utf8) + [0x96] + Array("5923 ".utf8) + [0xC0, 13]
        let expected = "“test” 5915–5923 À"
        for lid: UInt16 in [0x419, 0x411, 0x408] {
            #expect(try word(bytes, lid: lid).plainText() == expected)
        }
        #expect(try word(bytes, codePage: 1251).plainText() == expected)
    }

    @Test func pictureMarkerDoesNotBecomeHyperlinkTarget() throws {
        let field = "\u{13}HYPERLINK \\l \"_Toc70481146\" \u{1}\u{14}Link\u{15}\r"
        let document = try word(Array(field.utf8))
        let reopened = try WordDocument(data: document.data())
        guard case .text(let run) = reopened.paragraphs.first?.content.first else {
            Issue.record("Missing hyperlink text")
            return
        }
        #expect(run.hyperlink == "#_Toc70481146")
    }

    @Test func hyperlinkArgumentsInDOCAndDOCX() throws {
        let path = #"\\server\share\a.doc"#
        let url = "https://example.org"
        let cases = [
            ("HYPERLINK \"\(path)\"", path),
            ("HYPERLINK \"\(path)\" \\l \"bm\"", path + "#bm"),
            ("HYPERLINK\"\(url)\"", url),
            ("HYPERLINK \\n \"\(url)\"", url),
            ("HYPERLINK \\m \\h \"\(url)\"", url)
        ]
        var package = try OPCPackage(data: WordDocument(blocks: [.paragraph("original")]).data())
        let part = "/word/document.xml"
        let xml = String(decoding: try #require(package.parts[part]), as: UTF8.self)
        for (instruction, target) in cases {
            let doc = try word(Array("\u{13}\(instruction)\u{14}Link\u{15}\r".utf8))
            let escaped = instruction.replacingOccurrences(of: "\"", with: "&quot;")
            let field = """
            <w:fldSimple w:instr="\(escaped)"><w:r><w:t>Link</w:t></w:r></w:fldSimple>
            """
            package.parts[part] = Data(xml.replacingOccurrences(of: "</w:p>", with: field + "</w:p>").utf8)
            let docx = try WordDocument(data: package.serialize())
            for document in [doc, docx] {
                guard case .text(let run) = document.paragraphs.first?.content.last else {
                    Issue.record("Missing hyperlink text for \(instruction)")
                    continue
                }
                #expect(run.hyperlink == target, "\(instruction)")
            }
        }
    }

    @Test func emptyFootnoteReferencesDoNotInventNotes() throws {
        let document = try word([65, 13], foot: Array("Orphan\r".utf8))
        #expect(document.footnotes.isEmpty)
        #expect(document.plainText() == "A")
        #expect(document.importIssues.contains {
            $0.code == "IMPORT_CONTENT_DROPPED" && $0.message.contains("Notes without references")
        })
        let empty = try word([65, 13], foot: [2, 9, 13, 13])
        #expect(empty.footnotes.isEmpty)
        #expect(empty.importIssues.isEmpty)
    }

    @Test func nestedWordFieldsRestoreLinksAndBoundDepth() throws {
        func field(_ instruction: String, _ result: String) -> String {
            "\u{13}\(instruction)\u{14}\(result)\u{15}"
        }
        let nested = field(#"HYPERLINK \l "here""#, "B")
        let ignored = field("DATE", "discard")
        let inner = field("DATE", "C" + ignored + "D")
        let body = field(#"HYPERLINK "https://example.org" \l "first" \o "tip""#, "A" + nested + inner) + "E\r"
        let document = try word(Array(body.utf8), depth: 2)
        let runs = try #require(document.paragraphs.first).content.compactMap { inline -> WordRun? in
            if case .text(let run) = inline { return run }
            return nil
        }
        let outer = "https://example.org#first"
        #expect(document.plainText() == "ABCDE")
        #expect(document.importIssues.contains { $0.code == "IMPORT_CONTENT_DROPPED" })
        #expect(runs.map(\.hyperlink) == [outer, "#here", outer, outer, nil])
    }

    @Test func pieceOffsetsMatchExpandedMapping() {
        var seed: UInt32 = 19
        func random(_ limit: UInt32) -> Int {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Int((seed >> 8) % limit)
        }
        var table = WordPieceTable()
        var expanded: [Int] = []
        for _ in 0..<512 {
            let offset = random(65_536)
            let count = random(32) + 1
            let compressed = random(2) == 1
            let start = expanded.count
            for i in 0..<count { expanded.append(offset + (compressed ? i : 2 * i)) }
            table.pieces.append(.init(range: start..<expanded.count, fileOffset: offset, compressed: compressed))
        }
        #expect(table.fileOffset(at: -1) == nil)
        #expect(table.fileOffset(at: expanded.count) == nil)
        #expect(expanded.indices.allSatisfy { table.fileOffset(at: $0) == expanded[$0] })
    }

    @Test func invalidFKPDoesNotHideFollowingPage() {
        var bytes = Data(count: 2_048)
        bytes.replaceSubrange(512..<520, with: [50, 500].flatMap(Bytes.u32))
        bytes[520] = 255
        bytes[1_022] = 8
        bytes[1_023] = 1
        bytes.replaceSubrange(1_024..<1_032, with: [100, 110].flatMap(Bytes.u32))
        bytes[1_032] = 253
        bytes.replaceSubrange(1_530..<1_534, with: [3, 0x35, 8, 1])
        bytes[1_535] = 1
        let plc = Data([50, 100, 110, 1, 2].flatMap(Bytes.u32))
        let format = LegacyWordFormatting(word: bytes, papx: Data(), chpx: plc, fonts: Data())
        #expect(format.characters.entries.first?.range == 100..<110)
        #expect(format.characters.entries.first?.value.format.isBold == true)
    }

    @Test func consecutiveCompressedStringsKeepLowBytesAndOffsets() throws {
        let payload = Data([2, 0, 0, 65, 66, 2, 0, 0, 0xC3, 0xA9])
        var reader = BIFFSegmentedReader(segments: [payload])
        #expect(try reader.readXLUnicodeRichExtendedString() == "AB")
        #expect(try reader.readXLUnicodeRichExtendedString() == "Ã©")
    }

    @Test func splitSurrogatesDecodeOnce() throws {
        var reader = BIFFSegmentedReader(segments: [Data([0x3D, 0xD8]), Data([1, 0, 0xDE]), Data([0, 65])])
        var wide = true
        #expect(try reader.decodeSplitCharacters(charCount: 3, isUTF16: &wide) == "😀A")
        var text = PPTFixture.rec(0, 0x0F9F, Bytes.u32(1))
        text += PPTFixture.rec(0, 0x0FA0, [0x3D, 0xD8]) + PPTFixture.rec(0, 0x0FA0, [0, 0xDE])
        text += PPTFixture.rec(0, 0x0FA8, [65])
        var cfb = CFBContainer()
        cfb.setStream(Data(PPTFixture.rec(15, 0x0FF0, text)), atPath: "PowerPoint Document")
        #expect(try LegacyBinaryImporter.importPPT(from: cfb).plainText().contains("😀A"))
    }
}

extension LegacyAndPerformanceTests {
    @Test func fullWidthXLSBColumnsSurviveXLSX() throws {
        let info = XLSBFixture.record(0x3C, [0, 16_383, 3_200, 1].flatMap(Bytes.u32) + [1, 0])
        let normal = XLSBFixture.record(0x2F, [UInt8](repeating: 0, count: 12))
        let percent = XLSBFixture.record(0x2F, [0, 10, 0, 0, 0, 0].flatMap(Bytes.u16))
        var package = OPCPackage()
        package.parts = [
            "/xl/workbook.bin": Data(XLSBFixture.bundleSheet(name: "Wide", relID: "", hiddenState: 0)),
            "/xl/styles.bin": Data(normal + percent),
            "/xl/worksheets/sheet1.bin": Data(info)
        ]
        let book = try LegacyBinaryImporter.importXLSB(from: package)
        let saved = try book.data()
        let (clean, _) = try OfficeDocument(book).sanitized(options: SanitizeOptions(rebuildsFile: true))
        for data in [saved, try clean.data()] {
            let archive = try OPCPackage(data: data)
            let xml = try #require(try archive.xmlPart("/xl/worksheets/sheet1.xml"))
            let columns = try #require(xml.root.firstChild(localName: "cols")).children(localName: "col")
            #expect(columns.count == 1)
            let styleID = try #require(columns.first?[attribute: "style"].flatMap(Int.init))
            let styles = try #require(try archive.xmlPart("/xl/styles.xml"))
            let xfs = try #require(styles.root.firstChild(localName: "cellXfs")).children(localName: "xf")
            try #require(xfs.indices.contains(styleID))
            #expect(xfs[styleID][attribute: "numFmtId"] == "10")
        }
        let reopened = try Workbook(data: saved)
        for workbook in [book, reopened] {
            let sheet = try #require(workbook.sheets.first)
            #expect(sheet.hiddenColumns == Set(1...16_384))
            #expect(sheet.columnWidths.count == 16_384)
            #expect(sheet.columnWidths[1] == 12.5)
            #expect(sheet.columnWidths[16_384] == 12.5)
            #expect(sheet.cells.isEmpty)
        }
        package.parts["/xl/worksheets/sheet1.bin"] = Data(Array(repeating: info, count: 5).joined())
        do {
            _ = try LegacyBinaryImporter.importXLSB(from: package)
            Issue.record("Overlapping column spans exceeded the sheet expansion budget")
        } catch {
            guard case .limitExceeded = error else { throw error }
        }
    }

    @Test func unnamedBIFFChartUsesWorksheetFallback() throws {
        let bof: [UInt8] = [9, 8, 4, 0, 0, 6, 5, 0]
        let eof: [UInt8] = [10, 0, 0, 0]
        let tab: [UInt8] = [0x85, 0, 8, 0] + Bytes.u32(24) + [0, 2, 0, 0]
        var cfb = CFBContainer()
        let chart: [UInt8] = [9, 8, 4, 0, 0, 6, 32, 0]
        cfb.setStream(Data(bof + tab + eof + chart + eof), atPath: "Workbook")
        let book = try LegacyBinaryImporter.importXLS(from: cfb)
        #expect(book.sheets.first?.name == "Sheet")
        #expect(book.importIssues.first?.location == .sheet(0, name: "Sheet"))
    }

    @Test func chartTabsRetainOrderAndVisibility() throws {
        func tab(_ name: String, _ offset: UInt32, chart: Bool = false) -> [UInt8] {
            let flags: [UInt8] = chart ? [2, 2, 1, 0] : [0, 0, 1, 0]
            return [0x85, 0, 9, 0] + Bytes.u32(offset) + flags + Array(name.utf8)
        }
        let bof: [UInt8] = [9, 8, 4, 0, 0, 6, 5, 0]
        let eof: [UInt8] = [10, 0, 0, 0]
        var bytes = bof + tab("A", 51) + tab("B", 63, chart: true) + tab("C", 75) + eof
        for kind: UInt8 in [16, 32, 16] { bytes += [9, 8, 4, 0, 0, 6, kind, 0] + eof }
        var cfb = CFBContainer()
        cfb.setStream(Data(bytes), atPath: "Workbook")
        let xls = try LegacyBinaryImporter.importXLS(from: cfb)

        var pkg = OPCPackage()
        var workbook = Data()
        let source = "/xl/workbook.bin"
        for name in ["A", "B", "C"] {
            let kind = name == "B" ? "chartsheet" : "worksheet"
            let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/" + kind
            pkg.addRelationship(from: source, type: rel, target: name + ".bin", preferredId: name)
            pkg.parts["/xl/" + name + ".bin"] = Data(XLSBFixture.sheet(text: name))
            workbook.append(contentsOf: XLSBFixture.bundleSheet(name: name, relID: name, hiddenState: name == "B" ? 2 : 0))
        }
        pkg.parts[source] = workbook
        let xlsb = try LegacyBinaryImporter.importXLSB(from: pkg)
        #expect(xlsb.sheets.last?["A1"]?.value == .text("C"))
        for book in [xls, xlsb] {
            #expect(book.sheets.map(\.name) == ["A", "B", "C"])
            let chart = try #require(book.sheets.first { $0.name == "B" })
            #expect(chart.visibility == .veryHidden && chart.cells.isEmpty)
            let dropped = book.importIssues.filter { $0.code == "IMPORT_CONTENT_DROPPED" }
            #expect(dropped.map(\.location) == [.sheet(1, name: "B")])
        }
    }

    @Test func encryptedXLSBUsesOOXMLDecryption() throws {
        let package = try XLSBFixture.reorderedPackage()
        let encrypted = try OOXMLCrypto.encrypt(package.serialize(), password: "test", spinCount: 100)
        #expect(throws: OfficeError.passwordRequired) { try OfficeDocument(data: encrypted) }
        #expect(throws: OfficeError.wrongPassword) { try OfficeDocument(data: encrypted, password: "wrong") }
        let document = try OfficeDocument(data: encrypted, password: "test")
        guard case .spreadsheet(let book) = document else { Issue.record("Missing binary workbook"); return }
        #expect(book.sheets.first?["A1"]?.value == .text("summary-cells"))
    }

    @Test func nonZeroBasedCursor() throws {
        let data = Data(0..<80)[17..<63]
        var reader = BinaryCursor(data)
        #expect(try reader.readUInt16LE() == 0x1211)
        let inner = try reader.readSlice(30)
        #expect(inner.startIndex == 19)
        var nested = BinaryCursor(inner)
        #expect(try nested.readUInt32LE() == 0x16151413)
        try nested.skip(25)
        #expect(throws: OfficeError.self) { try nested.readUInt16LE() }
        #expect(try nested.readUInt8() == 48)
        #expect(throws: OfficeError.self) { try nested.skip(-1) }
        #expect(throws: OfficeError.self) { try reader.readSlice(Int.max) }
        #expect(try reader.readUInt8() == 49)
    }

    @Test func cfbLookupUsesExactUppercaseUnits() throws {
        var container = CFBContainer()
        let names = ["ß", "SS", "ı", "I", "ſ", "S", "é", "e\u{301}", "δ", "Я", "😀", "a", "z"]
        for (index, name) in names.enumerated() { container.setStream(Data([UInt8(index)]), atPath: name) }
        for i in 0..<512 { container.setStream(Data(Bytes.u16(UInt16(i))), atPath: "Root/Child\(i)") }
        let parsed = try CFBContainer(data: container.serialize())
        let ordered = ["a", "I", "S", "z", "é", "ß", "ı", "ſ", "δ", "Я", "e\u{301}", "SS", "😀", "Root"]
        #expect(parsed.rootEntryNames.map { Array($0.utf16) } == ordered.map { Array($0.utf16) })
        for (index, name) in names.enumerated() {
            #expect(parsed.streamData(atPath: name) == Data([UInt8(index)]))
        }
        #expect(parsed.streamData(atPath: "Δ") == Data([8]))
        #expect(parsed.streamData(atPath: "я") == Data([9]))
        for i in 0..<512 {
            #expect(parsed.streamData(atPath: "ROOT/cHILD\(i)") == Data(Bytes.u16(UInt16(i))))
        }
        var copy = parsed
        copy.removeStream(atPath: "root/CHILD511")
        #expect(copy.streamData(atPath: "Root/Child511") == nil)
        #expect(parsed.streamData(atPath: "Root/Child511") == Data([255, 1]))
    }

    @Test func biffBinaryRC4BlockBoundaries() throws {
        // Independent OpenSSL RC4 vector. A BOUNDSHEET header straddles byte 1024, its four-byte offset stays clear.
        let header = "CQgEAAAGBQAvADYAAQABAAEAAAECAwQFBgcICQoLDA0ODxxYip0y4xT18QU0qkQmbLKv+m5vGtMdqnuyG7TtJ1WQ"
        var cipher = try #require(Data(base64Encoded: header))
        cipher.append(contentsOf: [4, 2, 0xB8, 3])
        cipher.append(Data(count: 952))
        cipher.append(contentsOf: [0x85, 0, 20, 0, 97, 98, 99, 100])
        cipher.append(Data(count: 16))
        cipher.append(contentsOf: [4, 2, 2, 8])
        cipher.append(Data(count: 2_050))
        cipher.append(contentsOf: [10, 0, 0, 0])
        let plain = try BIFF8StreamDecryptor.decryptIfNeeded(stream: cipher, password: "secret")
        let digest = Data(OfficeCryptoPrimitives.sha256(plain)).base64EncodedString()
        #expect(digest == "rQFeWJUeIoCpA7rYah2tUhT0DNGlyvlIhCY4jp376Sc=")
        #expect(throws: OfficeError.wrongPassword) { try BIFF8StreamDecryptor.decryptIfNeeded(stream: cipher, password: "other") }
    }

    @Test func cacheRetainsParsedSectionsAcrossCapacity() {
        let cache = ParsedFormatCache()
        let codes = (0...2_048).map { "[>0]yyyy-mm-dd\"\($0)\";0.00" }
        let parsed = codes.map(cache.get)
        #expect(parsed.allSatisfy { $0.isCalendarDate(1) && !$0.isCalendarDate(-1) })
        // Keep the original buffers alive to distinguish reuse from equivalent reparsing.
        let hits = codes.indices.filter { i in
            parsed[i].sections.withUnsafeBufferPointer { original in
                cache.get(codes[i]).sections.withUnsafeBufferPointer { $0.baseAddress == original.baseAddress }
            }
        }
        #expect(hits.count > 2_000)
    }
}

extension LegacyAndPerformanceTests {
    @Test func numericCellsUseTheirOwnCalendarStyle() throws {
        let bof: [UInt8] = [9, 8, 4, 0, 0, 6, 5, 0]
        let eof: [UInt8] = [10, 0, 0, 0]
        var globals = bof
        var styles: [UInt8] = []
        for id: UInt8 in [14, 46] {
            let xf = [0, 0, id] + [UInt8](repeating: 0, count: 17)
            globals += [0xE0, 0, 20, 0] + xf
            styles += XLSBFixture.record(0x2F, Array(xf.prefix(12)))
        }
        let offset = UInt32(globals.count + 17)
        globals += [0x85, 0, 9, 0] + Bytes.u32(offset) + [0, 0, 1, 0, 65] + eof
        var rows: [UInt8] = [9, 8, 4, 0, 0, 6, 16, 0]
        var sheet = XLSBFixture.record(0, [UInt8](repeating: 0, count: 12))
        let serial = Bytes.u32(25_569 * 4 + 2)
        for index: UInt8 in [0, 1, 2] {
            rows += [0x7E, 2, 10, 0, 0, 0, index, 0, index, 0] + serial
            sheet += XLSBFixture.record(2, [index, 0, 0, 0, index, 0, 0, 0] + serial)
        }
        var cfb = CFBContainer()
        cfb.setStream(Data(globals + rows + eof), atPath: "Workbook")
        var pkg = OPCPackage()
        pkg.parts = [
            "/xl/workbook.bin": Data(XLSBFixture.bundleSheet(name: "A", relID: "", hiddenState: 0)),
            "/xl/styles.bin": Data(styles),
            "/xl/worksheets/sheet1.bin": Data(sheet)
        ]
        let xls = try LegacyBinaryImporter.importXLS(from: cfb)
        let xlsb = try LegacyBinaryImporter.importXLSB(from: pkg)
        for book in [xls, xlsb] {
            let first = try #require(book.sheets.first)
            #expect(first["A1"]?.value == .date(Date(timeIntervalSince1970: 0)))
            #expect(first["B1"]?.value == .number(25_569))
            #expect(first["C1"]?.value == .number(25_569))
        }
    }
}
