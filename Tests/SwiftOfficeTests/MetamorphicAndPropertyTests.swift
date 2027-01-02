import Foundation
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
import Testing

@Suite("Document invariants under generated edits and format changes")
struct MetamorphicAndPropertyTests {
    @Test func csvPropertyEscaping() throws {
        var rng = SplitMix64(seed: 20270102)
        let tokens = ["'", "=", "+", "-", "@", "\t", "\r", "\n", ";", ",", "\"", "\u{FEFF}", "猫", "é", "🐦", " ", "1"]
        let strings = (0..<512).map { _ in
            (0..<rng.int(in: 1...32)).map { _ in tokens[rng.int(in: 0...(tokens.count - 1))] }.joined()
        }
        // Adjacent fields differ only in the count of leading apostrophes.
        let rows = strings.map { [$0, "'" + $0, "''" + $0] }
        let sheet = Worksheet(name: "Data", rows: rows.map { $0.map { Cell(.text($0)) } })
        for mode in [DelimitedTextOptions.FormulaEscaping.all, .formulasOnly] {
            var options = DelimitedTextOptions(infersTypes: false, unescapesProtectedFormulas: true)
            options.formulaEscaping = mode
            let decoded = try Worksheet(csv: sheet.csv(options: options), options: options)
            for (r, row) in rows.enumerated() {
                for (c, expected) in row.enumerated() {
                    guard case .text(let result)? = decoded[r + 1, c + 1]?.value else {
                        Issue.record("Missing text at \(r),\(c)")
                        continue
                    }
                    #expect(result.utf8.elementsEqual(expected.utf8))
                }
            }
        }
    }

    @Test func csvPropertyNumbers() throws {
        var rng = SplitMix64(seed: 0xD0_0B1E)
        var values: [Double] = [-0.0, 0, 1e-300, 1e300, -1e300]
        for exponent in Array(-300...300) + Array(15...20) {
            let value = try #require(Double("\(rng.int(in: 1...9)).\(rng.next())e\(exponent)"))
            values += [value, -value, value.nextDown, value.nextUp]
        }
        let sheet = Worksheet(name: "Data", rows: values.map { [Cell(.number($0))] })
        let decoded = try Worksheet(csv: sheet.csv())
        for (index, value) in values.enumerated() {
            guard case .number(let number)? = decoded[index + 1, 1]?.value else {
                Issue.record("Lost the numeric type of \(value)")
                continue
            }
            #expect(number.bitPattern == value.bitPattern, "\(value)")
        }
    }

    @Test func compoundStreamModel() throws {
        var rng = SplitMix64(seed: 0xCFB)
        var container = CFBContainer()
        var model: [String: Data] = [:]
        let sizes = [0, 1, 63, 64, 65, 511, 512, 513, 4095, 4096, 4097]
        for step in 0..<512 {
            let path = "Root/資料\(rng.int(in: 0...2))/Stream\(rng.int(in: 0...5))"
            switch rng.int(in: 0...4) {
            case 0:
                container.removeStream(atPath: path)
                model[path] = nil
            case 1:
                container = try CFBContainer(data: container.serialize())
            default:
                let size = rng.bool() ? sizes[rng.int(in: 0...(sizes.count - 1))] : rng.int(in: 0...8192)
                let bytes = Data((0..<size).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
                container.setStream(bytes, atPath: path)
                model[path] = bytes
            }
            #expect(container.allStreamPaths.sorted() == model.keys.sorted(), "step \(step)")
            for (key, bytes) in model {
                #expect(container.streamData(atPath: key) == bytes, "step \(step), \(key)")
            }
        }
    }

    @Test(arguments: [false, true], [0, 1, 2])
    func signedParts(rsa: Bool, index: Int) throws {
        let fixture = OPCSignatureWriterTests()
        let cases: [(OfficeDocument, String)] = [
            (OfficeDocument(WordDocument(blocks: [.paragraph("Signed")])), "word/document.xml"),
            (OfficeDocument(Workbook(sheets: [Worksheet(name: "Data", rows: [["Signed"]])])), "xl/workbook.xml"),
            (OfficeDocument(Presentation(slides: [Slide(title: "Signed")])), "ppt/presentation.xml")
        ]
        var rng = SplitMix64(seed: 0x51_60 + UInt64(index) + (rsa ? 3 : 0))
        let options = OfficeSignatureOptions(signingTime: Date(timeIntervalSince1970: 1_800_000_000))
        let signer: any DocumentSigner = rsa ? OPCSignatureWriterTests.ExternalRSA() : try fixture.identity()
        let (document, main) = cases[index]
        let signed = try document.signedData(using: signer, options: options)
        try #require(OfficeDocument.inspect(data: signed).verifiedSignatures == 1)
        let archive = try ZIPArchive(data: signed)
        // Change signed values, not whitespace discarded by the relationship transform.
        let targets = [(main, "openxmlformats"), ("_rels/.rels", main),
                       ("[Content_Types].xml", "package.relationships+xml"), ("_xmlsignatures/sig1.xml", "2027")]
        for (path, token) in targets {
            let index = try #require(archive.entries.firstIndex { $0.path == path })
            let original = try archive.entries[index].decodedData()
            let range = try #require(original.range(of: Data(token.utf8)))
            var edits = Set<Data>()
            while edits.count < 10 {
                var bytes = original
                let offset = rng.int(in: range.lowerBound...(range.upperBound - 1))
                let bounds = token == "2027" ? 49...57 : 97...122
                bytes[offset] = UInt8(rng.int(in: bounds))
                guard bytes != original, edits.insert(bytes).inserted else { continue }
                var copy = archive
                copy.entries[index].payload = .uncompressed(bytes)
                let result = try OfficeDocument.inspect(data: copy.serialize())
                #expect(result.verifiedSignatures == 0 && result.failedSignatures == 1, "\(path), byte \(offset)")
            }
        }
    }

    @Test func formulaRelations() throws {
        let book = Workbook(sheets: [Worksheet(name: "Data")])
        func numbers(_ values: [Int]) -> String { values.map(String.init).joined(separator: ",") }
        func check(_ first: String, _ second: String, sign: Double = 1) throws {
            let a = try #require(book.evaluate(first).doubleValue, "\(first)")
            let b = try #require(book.evaluate(second).doubleValue, "\(second)")
            #expect(abs(a - sign * b) <= 1e-12 * max(1, abs(a)), "\(first) vs \(second)")
        }
        var rng = SplitMix64(seed: 0xF04A)
        for _ in 0..<48 {
            let x = (0..<7).map { _ in rng.int(in: -30...30) }
            let y = (0..<7).map { _ in rng.int(in: -30...30) }
            let list = numbers(x), permuted = numbers(x.shuffled(using: &rng))
            let shifted = numbers(x.map { $0 + 1_000_000_000 })
            let other = numbers(y)
            for name in ["SUM", "PRODUCT", "MEDIAN", "AVERAGE", "VAR.S", "STDEV.S"] {
                try check("\(name)(\(list))", "\(name)(\(permuted))")
            }
            try check("VAR.S(\(list))", "VAR.S(\(shifted))")
            for name in ["SLOPE", "CORREL"] {
                try check("\(name)({\(other)},{\(list)})", "\(name)({\(other)},{\(shifted)})")
            }
            let correlation = "CORREL({\(list)},{\(other)})"
            try check(correlation, "CORREL({\(other)},{\(list)})")
            let a = rng.bool() ? 7 : -3, b = rng.bool() ? 5 : -2
            let scaled = "CORREL({\(numbers(x.map { $0 * a }))},{\(numbers(y.map { $0 * b }))})"
            try check(correlation, scaled, sign: a * b < 0 ? -1 : 1)
        }
    }

    @Test func continuedStrings() throws {
        func record(_ id: UInt16, _ body: [UInt8]) -> [UInt8] {
            Bytes.u16(id) + Bytes.u16(UInt16(body.count)) + body
        }
        let text = String(repeating: "A猫🎵é", count: 800)
        let units = Array(text.utf16)
        func decoded(_ width: Int) throws -> CellValue? {
            var header = Bytes.u32(1) + Bytes.u32(1) + Bytes.u16(UInt16(units.count))
            var sst: [UInt8] = []
            for i in stride(from: 0, to: units.count, by: width) {
                let block = units[i...].prefix(width).flatMap(Bytes.u16)
                sst += record(i == 0 ? 0xFC : 0x3C, header + [1] + block)
                header = []
            }
            let bof = record(0x809, [0, 6, 5, 0]), eof = record(10, [])
            let offset = UInt32(bof.count + 13 + sst.count + eof.count)
            let bound = record(0x85, Bytes.u32(offset) + [0, 0, 1, 0, 65])
            var stream = bof + bound + sst + eof
            stream += record(0x809, [0, 6, 16, 0]) + record(0xFD, Array(repeating: 0, count: 10)) + eof
            var container = CFBContainer()
            container.setStream(Data(stream), atPath: "Workbook")
            let book = try LegacyBinaryImporter.importXLS(from: container)
            return book.sheets.first?["A1"]?.value
        }
        for width in [units.count, 2048, 129, 17] {
            #expect(try decoded(width) == .text(text), "width \(width)")
        }
    }
}

extension MetamorphicAndPropertyTests {
    private var documents: [(OfficeDocument, OfficeSaveFormat)] {
        let word = WordDocument(blocks: [.paragraph("Public"), .table(WordTable([["Left", "Right"]]))])
        var sheet = Worksheet(name: "Data", rows: [["Public", 7]])
        sheet["C1"] = Cell(.number(14), formula: "B1*2")
        let slides = Presentation(slides: [Slide(title: "Public")])
        return [(OfficeDocument(word), .odt), (OfficeDocument(Workbook(sheets: [sheet])), .ods), (OfficeDocument(slides), .odp)]
    }

    @Test func conformanceCycle() throws {
        let chart = OfficeChart(.line, categories: ["A", "B"], series: [ChartSeries(name: "Sales", values: [2, 7.5])])
        let frame = OfficeFrame.pt(x: 30, y: 150, width: 240, height: 140)
        let table = SlideTableElement(SlideTable(headers: ["Title"], rows: [["Row"]]), frame: .pt(x: 30, y: 20, width: 120, height: 80))
        for (source, _) in documents {
            var current: OfficeDocument
            switch source {
            case .word(var doc):
                doc.append(.paragraph(WordParagraph(content: [.chart(WordChart(chart))])))
                current = .word(doc)
            case .spreadsheet(var book):
                book.sheets[0].addChart(chart, at: try CellAddress("A3"), size: frame.size)
                current = .spreadsheet(book)
            case .presentation:
                let slide = Slide(elements: [.table(table), .chart(ChartElement(chart, frame: frame))])
                current = .presentation(Presentation(slides: [slide]))
            }
            let original = current.plainText()
            for mode in [OOXMLConformance.strict, .transitional, .strict] {
                let data = try current.data(conformance: mode)
                let package = try OPCPackage(data: data)
                #expect(try package.isStrict(limits: .standard) == (mode == .strict))
                if mode == .strict { try package.verifyStrictMarkup() }
                current = try OfficeDocument(data: data)
                #expect(current.plainText() == original)
                let result: OfficeChart?
                switch current {
                case .word(let doc):
                    let cells = try #require(doc.tables.first?.rows.first?.cells)
                    #expect(cells.map { $0.paragraphs.map(\.plainText).joined() } == ["Left", "Right"])
                    let inlines = doc.paragraphs.flatMap(\.content)
                    result = inlines.compactMap { if case .chart(let item) = $0 { item.chart } else { nil } }.first
                case .spreadsheet(let book):
                    let sheet = try #require(book.sheets.first)
                    #expect(sheet["C1"]?.formula == "B1*2" && sheet["C1"]?.value == .number(14))
                    guard case .chart(let item) = sheet.drawings.first?.content else { Issue.record("Lost chart"); return }
                    result = item
                case .presentation(let deck):
                    let slide = try #require(deck.slides.first)
                    guard case .table(let item) = slide.elements.first else { Issue.record("Lost table"); return }
                    #expect(item.table.rows.map { $0.cells.first?.text.plainText } == ["Title", "Row"])
                    result = slide.elements.compactMap { if case .chart(let item) = $0 { item.chart } else { nil } }.first
                }
                #expect(result?.series.first?.values == [2, 7.5])
                let pages = try current.pages()
                try #require(pages.count > 0)
                for index in 0..<pages.count {
                    let svg = try pages.page(at: index).export(.svg)
                    #expect(try XMLTreeParser.parse(svg).root.localName == "svg")
                }
            }
        }
    }

    @Test func passwordRotation() throws {
        for (source, odf) in documents {
            for format in [OfficeSaveFormat?.none, odf] {
                var current = source
                for password in ["first", "次の鍵"] {
                    let data: Data
                    if let format {
                        data = try current.convertData(to: format, password: password)
                    } else {
                        data = try current.data(password: password)
                    }
                    let inspection = try OfficeDocument.inspect(data: data)
                    #expect(inspection.isEncrypted && inspection.isEncryptedOOXML == (format == nil))
                    current = try OfficeDocument(data: data, password: password)
                    #expect(current.plainText() == source.plainText())
                    switch current {
                    case .word(let doc):
                        let cells = try #require(doc.tables.first?.rows.first?.cells)
                        #expect(cells.map { $0.paragraphs.map(\.plainText).joined() } == ["Left", "Right"])
                    case .spreadsheet(let book):
                        let sheet = try #require(book.sheets.first)
                        #expect(sheet["C1"]?.formula == "B1*2" && sheet["C1"]?.value == .number(14))
                        #expect(sheet["B1"]?.value == .number(7))
                    case .presentation(let deck):
                        #expect(deck.slides.map(\.title) == ["Public"])
                    }
                }
            }
        }
    }

    @Test func sanitizedExports() throws {
        func exports(_ doc: OfficeDocument) throws -> [String] {
            var texts = [doc.plainText(), doc.markdown(includesSpeakerNotes: true)]
            for data in [try doc.data(), try doc.convertData(to: .ods)] {
                let reopened = try OfficeDocument(data: data)
                texts.append(reopened.plainText())
                for entry in try ZIPArchive(data: data).entries {
                    #expect(try entry.decodedData().range(of: Data("Private".utf8)) == nil)
                }
            }
            if case .spreadsheet(let book) = doc { texts.append(try book.sheets[0].csv()) }
            let pages = try doc.pages()
            for index in 0..<pages.count {
                texts.append(String(decoding: try pages.page(at: index).export(.svg), as: UTF8.self))
            }
            // Tagged text extraction needs an embeddable font, as in PDFAAndTaggedPDFTests.
            for mode in [PDFConformance.standard, .pdfA2a] where hasFont {
                let pdf = try PDFInspector(doc.export(.pdf(.init(conformance: mode, isTagged: true, language: "en"))))
                let content = TaggedContent(pdf)
                texts.append(content.text.flatMap { $0.sorted { $0.key < $1.key }.map(\.value) }.joined() + content.artifactText)
            }
            for text in texts {
                #expect(text.contains("Public"))
                #expect(!text.contains("Private"))
            }
            return texts
        }
        var sheet = Worksheet(name: "Data", rows: [["Public"], ["Private"]])
        sheet.hiddenRows = [2]
        let source = OfficeDocument(Workbook(sheets: [sheet], properties: DocumentProperties(author: "Private")))
        let (clean, first) = try source.sanitized(options: .strict)
        #expect(first.removedHiddenItems > 0 && first.clearedMetadataFields > 0)
        let (again, second) = try clean.sanitized(options: .strict)
        #expect(second == SanitizeReport())
        #expect(try exports(again) == exports(clean))
    }
}

extension MetamorphicAndPropertyTests {
    @Test(arguments: ["1.2", "1.3"])
    func odfPayloadIntegrity(version: String) throws {
        let password = "鍵"
        let manifestPath = "META-INF/manifest.xml"
        var rng = SplitMix64(seed: 0x0DF)
        for (source, format) in documents {
            let plain = try ZIPArchive(data: source.convertData(to: format))
            func xml(_ path: String) throws -> Data {
                let raw = String(decoding: try #require(plain[path]), as: UTF8.self)
                return Data(raw.replacingOccurrences(of: ":version=\"1.3\"", with: ":version=\"\(version)\"").utf8)
            }
            var manifest = try XMLTreeParser.parse(xml(manifestPath))
            var parts = try ["meta.xml", "styles.xml", "content.xml"].map {
                ODFArchivePart(path: $0, data: try xml($0), compress: true)
            }
            let sizes = [0, 1, 15, 16, 17, 1023, 1024, 1025, 4096]
            for size in sizes {
                let path = "payload-\(size).bin"
                let payload = Data((0..<size).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
                manifest.root.append(SwiftOfficeCore.XMLElement("manifest:file-entry", [
                    ("manifest:full-path", path), ("manifest:media-type", "application/octet-stream")
                ]))
                parts.append(ODFArchivePart(path: path, data: payload, compress: true))
            }
            let expected = parts
            // 1,000 rounds still exercises PBKDF2 while keeping all 216 tamper permutations fast across platforms.
            try ODFEncryption.encrypt(&parts, manifest: &manifest, password: password, iterations: 1_000)
            let mime = String(decoding: try #require(plain["mimetype"]), as: UTF8.self)
            let metadata = ODFArchivePart(path: manifestPath, data: try XMLWriter.serialize(manifest), compress: true)
            let data = try ODFZIPPacker.pack(mimeType: mime, parts: [metadata] + parts)
            #expect(try OfficeDocument(data: data, password: password).plainText() == source.plainText())
            let archive = try ZIPArchive(data: data)
            let root = try XMLTreeParser.parse(#require(archive[manifestPath])).root
            let opened = try ODFEncryption.decrypt(archive, manifest: root, password: password, limits: .standard)
            for part in expected {
                #expect(opened[part.path] == part.data)
            }
            // Put the changed entry first so a failure never depends on an earlier successful decryption.
            for size in sizes {
                let path = "payload-\(size).bin"
                let index = try #require(archive.entries.firstIndex { $0.path == path })
                let original = try archive.entries[index].decodedData()
                let file = try #require(root.children.firstIndex {
                    if case .element(let node) = $0 { return node[attribute: "manifest:full-path"] == path }
                    return false
                })
                var reordered = root
                reordered.children.swapAt(1, file)
                let marker = try #require(archive.entries.firstIndex { $0.path == manifestPath })
                let base = try XMLWriter.serializeElement(reordered)
                for change in ["cipher", "initialisation-vector", "checksum", "padding"] {
                    var copy = archive
                    var cipher = original
                    var text = base
                    let bit = UInt8(1 << rng.int(in: 0...7))
                    if change == "cipher" {
                        // ODF's SHA256/1K covers the first KiB of compressed data.
                        cipher[rng.int(in: 0...min(1023, cipher.count - 1))] ^= bit
                    } else if change == "padding" && cipher.count > 16 {
                        cipher[cipher.count - 17] ^= 0x80
                    } else {
                        // A one-block entry has its padding length in the block following the IV.
                        let name = change == "padding" ? "initialisation-vector" : change
                        let start = try #require(text.range(of: "manifest:\(name)=\"")?.upperBound)
                        let end = try #require(text[start...].firstIndex(of: "\""))
                        var bytes = try #require(Data(base64Encoded: String(text[start..<end])))
                        if change == "padding" {
                            bytes[15] ^= 0x80
                        } else {
                            // A raw DEFLATE stream has at least two bytes. Random padding is not authenticated.
                            let end = change == "initialisation-vector" && cipher.count == 16 ? 1 : bytes.count - 1
                            bytes[rng.int(in: 0...end)] ^= bit
                        }
                        text.replaceSubrange(start..<end, with: bytes.base64EncodedString())
                    }
                    copy.entries[index].payload = .uncompressed(cipher)
                    copy.entries[marker].payload = .uncompressed(Data(text.utf8))
                    let damaged = try copy.serialize()
                    do {
                        _ = try OfficeDocument(data: damaged, password: password)
                        Issue.record("Accepted \(format) \(version), \(path), \(change)")
                    } catch OfficeError.wrongPassword {
                        continue
                    } catch OfficeError.damaged {
                        continue
                    }
                }
            }
        }
    }
}
