import Foundation
@testable import SwiftDOCX
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX

/// Named by the environment, because libFuzzer starts itself again with the same arguments.
let fuzzTarget: (Data) -> Void = {
    let targets: [String: (Data) -> Void] = [
        "document": fuzzDocument, "archive": fuzzArchive, "inflate": fuzzInflate, "xml": fuzzXML,
        "image": fuzzImage, "font": fuzzFont, "text": fuzzText
    ]
    guard let target = targets[ProcessInfo.processInfo.environment["FUZZ_TARGET"] ?? ""] else {
        fatalError("Set FUZZ_TARGET to one of \(targets.keys.sorted().joined(separator: ", "))")
    }
    return target
}()

/// Small enough that an input at a limit still finishes quickly.
let limits = SecurityLimits(
    maxArchiveSize: 4 << 20, maxEntryUncompressedSize: 16 << 20, maxTotalUncompressedSize: 64 << 20, maxEntryCount: 2_000,
    maxXMLNodeCount: 200_000, maxImageDimension: 4_096, maxImagePixels: 4_000_000, maxSlideCount: 50, maxElementsPerSlide: 500
)

func check(_ condition: Bool, _ message: @autoclosure () -> String) {
    if !condition { fatalError("ORACLE: \(message())") }
}

// MARK: - Documents of every format

func fuzzDocument(_ data: Data) {
    _ = try? OfficeDocument.inspect(data: data, limits: limits)
    guard let document = try? OfficeDocument(data: data, password: "fuzz", limits: limits, allowMacros: true) else { return }

    _ = document.plainText(options: .everything)
    _ = document.markdown(includesSpeakerNotes: true)
    _ = document.summary()
    _ = document.search("a")
    _ = document.validate(limits: limits)
    if case .spreadsheet(let workbook) = document { checkStreaming(of: data, equals: workbook) }

    if let saved = try? document.data() {
        let again = open(saved, "saved file")
        checkText(of: again, equals: document)
    }

    // One of the slow operations for each input. The checksum decides, so that a finding can be repeated.
    switch CRC32.checksum(data) % 5 {
    case 0:
        checkEdit(of: document)
    case 1:
        var clean = document
        if (try? clean.sanitize(limits: limits)) != nil, let saved = try? clean.data() { _ = open(saved, "sanitized file") }
    case 2:
        let format: OfficeSaveFormat = document.format == .word ? .odt : document.format == .spreadsheet ? .ods : .odp
        if let saved = try? document.convertData(to: format) { _ = open(saved, "OpenDocument file") }
    case 3:
        guard case .spreadsheet(var workbook) = document else { fallthrough }
        workbook.recalculate()
        _ = try? workbook.sheets.first?.csv()
    default:
        guard let pages = try? document.pages() else { return }
        let shown = (0..<min(pages.count, 3)).compactMap { try? pages.page(at: $0) }
        _ = try? OfficePages(shown).export(.pdf)
        for page in shown { _ = try? page.export(.svg) }
        _ = try? shown.first?.softwarePNGData(scale: 0.5)
    }
}

/// What a writer accepts must open again, and with the default limits.
func open(_ saved: Data, _ what: String) -> OfficeDocument {
    #if !LIBFUZZER
    if let path = ProcessInfo.processInfo.environment["FUZZ_KEEP"] { try? saved.write(to: URL(fileURLWithPath: path)) }
    #endif
    do {
        return try OfficeDocument(data: saved, allowMacros: true)
    } catch {
        fatalError("ORACLE: cannot open own \(what): \(error)")
    }
}

// A damaged diagram can lose its drawing on save. Inspect the decrypted model and
// exclude only those frames, keeping the rest of each slide and its notes.
func withoutDiagrams(_ elements: [PageElement]) -> [PageElement] {
    elements.compactMap { element in
        switch element {
        case .preserved(let item) where item.relationships.contains(where: { $0.type.hasSuffix("/diagramData") }):
            return nil
        case .group(var group):
            group.elements = withoutDiagrams(group.elements)
            return .group(group)
        default:
            return element
        }
    }
}

func checkText(of saved: OfficeDocument, equals document: OfficeDocument) {
    func compare(_ before: String, _ after: String) {
        // Empty paragraphs may move at section boundaries. Keep nonempty lines separate.
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).map { $0.filter { !$0.isWhitespace } }
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        let old = normalized(before)
        let new = normalized(after)
        guard old != new else { return }
        let from = max(0, zip(old, new).prefix { $0 == $1 }.count - 20)
        fatalError("ORACLE: text of saved file differs: \(old.dropFirst(from).prefix(60)) became \(new.dropFirst(from).prefix(60))")
    }
    switch (document, saved) {
    case (.presentation(let before), .presentation(let after)):
        check(before.slides.count == after.slides.count, "slide count changed")
        for (original, reopened) in zip(before.slides, after.slides) {
            var lhs = original, rhs = reopened
            lhs.elements = withoutDiagrams(original.elements)
            rhs.elements = withoutDiagrams(reopened.elements)
            compare(lhs.plainText(options: .everything), rhs.plainText(options: .everything))
        }
    case (.spreadsheet(var before), .spreadsheet(var after)):
        check(before.sheets.map(\.name) == after.sheets.map(\.name), "sheets changed")
        let epoch1904 = before.uses1904DateSystem
        func matchesSavedValue(_ value: CellValue, _ saved: CellValue?) -> Bool {
            if value == saved { return true }
            // Only dates can change precision: Excel serials are stored with 15 significant digits.
            guard case .date(let date) = value, case .date(let reopened)? = saved else { return false }
            let serial = SpreadsheetFormat.serial(date, epoch1904: epoch1904)
            guard let rounded = Double(SpreadsheetFormat.general(serial)) else { return false }
            return SpreadsheetFormat.date(rounded, epoch1904: epoch1904) == reopened
        }
        // Calculating a missing result can reevaluate even a cached volatile dependency.
        for index in before.sheets.indices {
            for (address, cell) in before.sheets[index].cells {
                guard let formula = cell.formula, formula.range(
                    of: #"(?i)\b(RAND|RANDBETWEEN|RANDARRAY|NOW|TODAY)\s*\("#, options: .regularExpression
                ) != nil else { continue }
                let reopened = after.sheets[index].cells[address]
                check(reopened?.formula == formula, "volatile formula lost at \(address)")
                check(matchesSavedValue(cell.value, reopened?.value), "volatile cached value changed at \(address)")
                before.sheets[index].cells[address] = 0
                after.sheets[index].cells[address] = 0
            }
        }
        for (lhs, rhs) in zip(before.withMissingResults().sheets, after.withMissingResults().sheets) {
            check(lhs.comments == rhs.comments, "comments changed in \(lhs.name)")
            for address in Set(lhs.cells.keys).union(rhs.cells.keys) {
                let old = lhs.cells[address] ?? Cell()
                let new = rhs.cells[address] ?? Cell()
                // OOXML qualification can reformat formulas during serialization.
                check((old.formula == nil) == (new.formula == nil), "formula presence changed at \(lhs.name)!\(address)")
                check(old.shownText(epoch1904: before.uses1904DateSystem) == new.shownText(epoch1904: after.uses1904DateSystem),
                      "cell text changed at \(lhs.name)!\(address)")
                check(matchesSavedValue(old.value, new.value), "cell value changed at \(lhs.name)!\(address)")
            }
        }
    default:
        check(document.format == saved.format, "document kind changed")
        compare(document.plainText(options: .everything), saved.plainText(options: .everything))
    }
}

/// A stream must return every populated cell exactly once, in row order.
func checkStreaming(of data: Data, equals workbook: Workbook) {
    guard let reader = try? StreamingXLSXReader(data: data, limits: limits) else { return }
    // A malformed worksheet can be rejected at different stages by the two readers.
    let comparable = hasUsualStructure(data)
    if comparable { check(reader.sheetNames == workbook.sheets.map(\.name), "streaming sheets differ") }
    for (index, sheet) in workbook.sheets.enumerated() {
        var remaining = sheet.cells.filter { _, cell in cell.value != .blank || cell.formula != nil }
        var previous = 0
        do {
            let rows = try reader.rows(ofSheetAt: index)
            while let row = try rows.nextRow() {
                guard comparable else { continue }
                check(row.rowIndex > previous, "streaming rows out of order in \(sheet.name)")
                previous = row.rowIndex
                var previousColumn = 0
                for cell in row.cells {
                    check(cell.column > previousColumn, "streaming columns out of order in \(sheet.name) row \(row.rowIndex)")
                    previousColumn = cell.column
                    let address = try CellAddress(row: row.rowIndex, column: cell.column)
                    let expected = remaining.removeValue(forKey: address)
                    let other = expected?.value ?? .blank
                    let empty = [cell.value, other].allSatisfy { $0 == .blank || $0 == .text("") }
                    check(cell.value == other || empty, "streaming gives \(cell.value) in \(address), not \(other)")
                    check((expected?.formula == nil) == (cell.formula == nil), "streaming formula presence differs at \(address)")
                }
            }
            guard comparable else { continue }
            check(remaining.isEmpty, "streaming lost cells in \(sheet.name): \(remaining.keys.sorted().prefix(5))")
        } catch {
            guard comparable else { continue }
            fatalError("ORACLE: streaming failed in \(sheet.name) after row \(previous): \(error)")
        }
    }
}

func hasUsualStructure(_ data: Data) -> Bool {
    let parents: [String: Set<String>] = [
        "sheetData": ["worksheet"], "row": ["sheetData"], "c": ["row"], "v": ["c"], "f": ["c"], "is": ["c"], "si": ["sst"],
        "sstItem": ["sst"], "r": ["si", "is", "sstItem"], "rPh": ["si", "is", "sstItem"], "t": ["si", "is", "sstItem", "r", "rPh"]
    ]
    func isUsual(_ element: SwiftOfficeCore.XMLElement) -> Bool {
        var names = Set<String>(), last = (row: 0, column: 0)
        for child in element.elementChildren {
            if let allowed = parents[child.localName], !allowed.contains(element.localName) { return false }
            if ["v", "f", "is", "t", "sheetData"].contains(child.localName), !names.insert(child.localName).inserted { return false }
            if child.localName == "row" {
                guard let row = child[attribute: "r"].flatMap(Int.init), row > last.row else { return false }
                last.row = row
            } else if child.localName == "c" {
                guard let address = child[attribute: "r"].flatMap(CellAddress.parseA1Cell)?.address, address.column > last.column,
                      String(address.row) == element[attribute: "r"] else { return false }
                last.column = address.column
                if child[attribute: "t"] == "e", child.firstChild(localName: "v") == nil { return false }
            }
            guard isUsual(child) else { return false }
        }
        return !["v", "f", "t"].contains(element.localName) || element.elementChildren.isEmpty
    }
    guard let package = try? OPCPackage(data: data, limits: limits) else { return false }
    return package.partPaths.allSatisfy { path in
        guard path.hasPrefix("/xl/"), path.hasSuffix(".xml") else { return true }
        guard let root = try? package.xmlPart(path, limits: limits)?.root else { return false }
        return !["worksheet", "sst"].contains(root.localName) || isUsual(root)
    }
}

/// An edit makes the writers patch or generate what an unchanged document keeps byte for byte.
func checkEdit(of document: OfficeDocument) {
    switch document {
    case .word(var word):
        word.append(.paragraph(WordParagraph("Fuzz")))
        guard let saved = try? word.data() else { return }
        check(open(saved, "edited file").plainText().contains("Fuzz"), "the edit is lost")
    case .spreadsheet(var workbook):
        guard !workbook.sheets.isEmpty else { return }
        workbook.sheets[0]["C3"] = Cell("Fuzz")
        guard let saved = try? workbook.data(), case .spreadsheet(let again) = open(saved, "edited file") else { return }
        check(again.sheets[0]["C3"]?.value == .text("Fuzz"), "the edit is lost")
        // Cells may appear, because each column of a table needs a header.
        let lost = Set(workbook.sheets[0].cells.keys).subtracting(again.sheets[0].cells.keys)
        check(lost.isEmpty, "cells vanish: \(lost.sorted().prefix(5))")
    case .presentation(var deck):
        guard let first = deck.slides.first else { return }
        deck.slides.append(first)
        guard let saved = try? deck.data(), case .presentation(let again) = open(saved, "edited file") else { return }
        check(again.slides.count == deck.slides.count, "the edit is lost")
    }
}

// MARK: - Containers and compression

func fuzzArchive(_ data: Data) {
    if let archive = try? ZIPArchive(data: data, limits: limits) {
        let parts = archive.entries.map { try? $0.decodedData(limits: limits) }
        if let streaming = try? StreamingZIPArchive(data: data, limits: limits) {
            check(streaming.entryPaths.count == archive.entries.count, "ZIP entry counts differ")
            for (entry, part) in zip(archive.entries, parts) {
                let path = OPCPackage.percentDecodePath(entry.path)
                let other = try? streaming.readAllData(path: path)
                check(part == other, "ZIP readers disagree on decoding \(entry.path)")
            }
        }
        if !parts.contains(where: { $0 == nil }), let saved = try? archive.serialize(limits: limits) {
            let again = try? ZIPArchive(data: saved, limits: .standard)
            check(again?.entries.map(\.path) == archive.entries.map(\.path), "saved ZIP has other names")
            check(again?.entries.map { try? $0.decodedData() } == parts, "saved ZIP has other content")
        }
    }
    if let package = try? OPCPackage(data: data, limits: limits) {
        for path in package.partPaths { _ = package.relationships(for: path) }
        _ = try? package.serialize()
    }
    if let container = try? CFBContainer(data: data, limits: limits), let saved = try? container.serialize() {
        check((try? CFBContainer(data: saved)) == container, "saved compound file differs")
    }
}

func fuzzInflate(_ data: Data) {
    let packed = PureDeflateCodec.deflate(data)
    check((try? PureDeflateCodec.inflate(packed, maxCompressionRatio: 0)) == data, "DEFLATE round trip")
    check((try? Compression.inflate(packed, maxCompressionRatio: 0)) == data, "zlib cannot read our DEFLATE")
    check((try? incrementalInflate(packed, step: 7, limit: data.count + 1)) == data, "incremental DEFLATE round trip")

    let limit = 1 << 20
    let whole = Result { try PureDeflateCodec.inflate(data, maxUncompressedSize: limit, maxCompressionRatio: 0) }
    let system = Result { try Compression.inflate(data, maxUncompressedSize: limit, maxCompressionRatio: 0) }
    let step = 1 + Int(data.last ?? 0)
    let pieces = Result { try incrementalInflate(data, step: step, limit: limit) }
    check((try? whole.get()) == (try? pieces.get()), "one-shot \(whole) but incremental \(pieces) with step \(step)")
    check((try? whole.get()) == (try? system.get()), "own inflater \(whole) but zlib \(system)")
    _ = try? PureDeflateCodec.zlibDecompress(data, maxUncompressedSize: limit)
}

func incrementalInflate(_ data: Data, step: Int, limit: Int) throws -> Data {
    let stream = PureDeflateStream()
    var out = Data()
    var rest = data[...]
    while !stream.isFinished {
        let piece = try stream.read(maxCount: step)
        out.append(piece)
        if out.count > limit { throw OfficeError.limitExceeded("fuzz") }
        guard piece.isEmpty else { continue }
        if rest.isEmpty { stream.endInput() } else { stream.feed(Data(rest.prefix(step))) }
        rest = rest.dropFirst(step)
    }
    // The caller has to look for bytes after the end.
    guard rest.isEmpty, stream.unconsumedByteCount == 0 else { throw OfficeError.damaged("trailing data") }
    return out
}

// MARK: - XML

func fuzzXML(_ data: Data) {
    _ = try? XMLTreeParser.parseODF(data, limits: limits)
    if let document = try? XMLTreeParser.parse(data, limits: limits), let saved = try? XMLWriter.serialize(document) {
        let again = try? XMLTreeParser.parse(saved, limits: .standard)
        check(again?.root == document.root, "saved XML differs")
        _ = MarkupCompatibility.unwrap(document.root)
        for node in OMMLSerializer.parse(document.root) { _ = OMMLSerializer.serializeNode(node) }
    }
    for exclusive in [false, true] {
        guard let first = try? XMLCanonicalizer.canonicalizeDocument(data, exclusive: exclusive, limits: limits) else { continue }
        let second = try? XMLCanonicalizer.canonicalizeDocument(first, exclusive: exclusive, limits: .standard)
        check(second == first, "canonical XML changes when it is made canonical again")
    }
}

// MARK: - Pictures and fonts

func fuzzImage(_ data: Data) {
    let asset = ImageAsset(data: data)
    _ = try? asset.inspectMetadata(limits: limits)
    _ = try? asset.normalizedForEmbedding(maxPixelDimension: 64, limits: limits)
    _ = try? MetafileDecoder.decode(data, targetWidthPt: 200, targetHeightPt: 100, limits: limits)
    if let image = try? JPEGCodec.decodeToRGBA(data, limits: limits) {
        check(image.rgba.count == image.width * image.height * 4, "\(image.rgba.count) bytes for \(image.width)x\(image.height)")
    }
    let picture = Picture(asset, frame: .pt(x: 0, y: 0, width: 200, height: 100))
    let page = OfficePage(size: .pt(width: 200, height: 100), elements: [.picture(picture)])
    _ = try? page.export(.pdf)
    _ = try? page.export(.svg)
    _ = try? page.softwarePNGData(scale: 1)
}

func fuzzFont(_ data: Data) {
    let words = ["Affinity AV é", "سلام عليكم", "שָׁלוֹם", "क्षत्रिय र्कि", "ગુજરાતી ક્ર", "กำลังที่", "漢語\u{E0100}"]
    for face in SFNTFontFace.parseFaces(from: data).prefix(3) {
        for word in words {
            let scalars = Array(word.unicodeScalars)
            for script in Set(scalars.compactMap { ShapingScript($0.value) }) {
                _ = TextShaper.shape(scalars, face: face, script: script, language: nil, before: nil, after: nil)
            }
        }
        let used = words.joined().unicodeScalars.compactMap { face.glyphID(for: $0.value) } + (0..<40).map(UInt16.init)
        for glyph in used {
            _ = face.outlineSegments(for: glyph)
            _ = face.scaledWidth1000(for: glyph)
        }
        _ = face.glyphID(for: 0x6F22, variationSelector: 0xE0100)
        _ = face.cidKeyedCFFData()
        _ = face.subsetCIDKeyedCFFData(orderedOriginalGIDs: used)
        _ = face.standaloneTrueTypeData()
        if let subset = face.subsetTrueTypeData(usedGlyphIDs: Set(used)) {
            guard let copy = SFNTFontFace.parseFaces(from: subset).first else {
                fatalError("ORACLE: cannot parse own TrueType subset")
            }
            for glyph in used where Int(glyph) < face.numGlyphs {
                check(copy.outlineSegments(for: glyph) == face.outlineSegments(for: glyph), "subset changes glyph \(glyph)")
            }
        }
    }
}

// MARK: - Text that is typed or imported

func fuzzText(_ data: Data) {
    if let workbook = try? Workbook(csv: data), let csv = try? workbook.csv() { _ = try? Workbook(csv: csv) }
    let text = String(decoding: data, as: UTF8.self)
    guard text.utf8.count <= 4_096 else { return }
    #if DEBUG
    // An array of a whole column takes minutes without optimization.
    guard !text.contains("1048576") else { return }
    #endif

    let math = OMMLLaTeXParser.parse(text)
    let markup = OMMLSerializer.serialize(math, isDisplay: true)
    _ = OMMLSerializer.parse(markup)
    _ = OMMLFormatter.latex(math)
    _ = OMMLFormatter.mathML(math, display: true)
    if text.contains("\\") {
        var word = WordDocument()
        word.append(.paragraph(WordParagraph(content: [.math(WordMath(latex: text))])))
        _ = try? word.pages().export(.pdf)
    }
    for value in [0, -1.5, 45_000.75, 1e300, .nan] as [Double] {
        _ = SpreadsheetFormat.formatValue(value, formatCode: text)
    }
    _ = OpenFormulaConverter.toOpenFormula(text)

    var sheet = Worksheet(name: "S", rows: [[1, 2.5, "x", true], [3, -4, "y", false], [5, 1e10, "", 45_000]])
    for (row, line) in text.split(separator: "\n").prefix(20).enumerated() { sheet["F\(row + 1)"] = Cell(formula: String(line)) }
    var workbook = Workbook(sheets: [sheet, Worksheet(name: "T", rows: [[7, 8], [9, 10]])])
    workbook.recalculate()
    let cells = workbook.sheets.reduce(0) { $0 + $1.cells.count }
    if cells < 20_000, let saved = try? workbook.data() { _ = open(saved, "calculated file") }
}
