import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftDOCX
@testable import SwiftXLSX
@testable import SwiftPPTX

struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func bool() -> Bool {
        (next() & 1) == 1
    }
}

@Suite("Property-Based Invariants, Structure-Aware Fuzzing & Swift 6 Concurrency Stress")
struct PropertyFuzzAndConcurrencyTests {

    // MARK: - 1. ZIP / ZIP64 & Non-Zero Slice startIndex Property Tests

    @Test func zipAndZip64RoundTripPropertyWithNestedNonZeroSlices() throws {
        var rng = SplitMix64(seed: 0x51F7_0FF1_CE01)
        let pathTokens = ["alpha", "データ", "sheet_1", "media-01", "résumé", "報告"]

        for trial in 0..<40 {
            let entryCount = rng.int(in: 1...8)
            var entries: [ZIPEntry] = []
            var expected: [String: Data] = [:]

            for idx in 0..<entryCount {
                let dir = pathTokens[rng.int(in: 0...(pathTokens.count - 1))]
                let path = "\(dir)/item_\(trial)_\(idx).bin"
                let len = rng.int(in: 0...4096)
                var bytes = [UInt8](repeating: 0, count: len)
                for b in 0..<len {
                    bytes[b] = UInt8(truncatingIfNeeded: rng.next())
                }
                let payload = Data(bytes)
                entries.append(ZIPEntry(path: path, data: payload, compress: rng.bool()))
                expected[path] = payload
            }

            let rawArchive = try ZIPArchive(entries: entries).serialize(
                isReproducible: true,
                forceZIP64: trial.isMultiple(of: 2)
            )

            // Wrap inside outer padding and pass a non-zero startIndex Data slice
            var padded = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])
            padded.append(rawArchive)
            padded.append(contentsOf: [0x11, 0x22, 0x33])
            let nonZeroSlice = padded[5..<(5 + rawArchive.count)]
            #expect(nonZeroSlice.startIndex == 5)

            let parsed = try ZIPArchive(data: nonZeroSlice)
            #expect(parsed.entries.count == expected.count)
            for entry in parsed.entries {
                let decoded = try entry.decodedData()
                #expect(decoded.startIndex == 0)
                #expect(decoded == expected[entry.path])
            }

            // Re-serialize untouched entries (exercising compressed slice passthrough)
            let repacked = try parsed.serialize(isReproducible: true)
            let reparsed = try ZIPArchive(data: repacked)
            for entry in reparsed.entries {
                #expect(try entry.decodedData() == expected[entry.path])
            }
        }
    }

    // MARK: - 2. XMLTreeParser <-> XMLWriter Isomorphism Property Tests

    @Test func xmlParserWriterASTIsomorphismProperty() throws {
        var rng = SplitMix64(seed: 0x00A1_B2C3_D4E5)
        let tagPool = ["w:p", "w:r", "a:t", "c:val", "root", "item", "ノード"]
        let attrPool = ["id", "w:val", "r:id", "name", "kind"]
        let textPool = [
            "Plain ASCII",
            " leading & trailing ",
            "A < B & C > \"D\" 'E'",
            "東京 2026 🚀 令和元年",
            "line1\nline2\ttab"
        ]

        func randomElement(depth: Int) -> SwiftOfficeCore.XMLElement {
            let name = tagPool[rng.int(in: 0...(tagPool.count - 1))]
            var attrs: [XMLAttribute] = []
            var usedAttr = Set<String>()
            for _ in 0..<rng.int(in: 0...3) {
                let aName = attrPool[rng.int(in: 0...(attrPool.count - 1))]
                if usedAttr.insert(aName).inserted {
                    let val = textPool[rng.int(in: 0...(textPool.count - 1))]
                    attrs.append(XMLAttribute(aName, val))
                }
            }

            if depth >= 3 || rng.bool() {
                let txt = textPool[rng.int(in: 0...(textPool.count - 1))]
                if txt.hasPrefix(" ") || txt.hasSuffix(" ") {
                    attrs.append(XMLAttribute("xml:space", "preserve"))
                }
                return SwiftOfficeCore.XMLElement(name, attributes: attrs, children: txt.isEmpty ? [] : [.text(txt)])
            } else {
                let childCount = rng.int(in: 1...4)
                let kids: [XMLChild] = (0..<childCount).map { _ in .element(randomElement(depth: depth + 1)) }
                return SwiftOfficeCore.XMLElement(name, attributes: attrs, children: kids)
            }
        }

        for _ in 0..<60 {
            let doc = XMLDocument(root: randomElement(depth: 0))
            let bytes = try XMLWriter.serialize(doc)
            var framed = Data([0xFE, 0xFF, 0x00])
            framed.append(bytes)
            let slice = framed[3..<(3 + bytes.count)]
            let reparsed = try XMLTreeParser.parse(slice)
            #expect(reparsed.root == doc.root)
        }
    }

    // MARK: - 3. CellAddress Exhaustive Bijection & CellRange Algebraic Laws

    @Test func cellAddressExhaustive16384ColumnBijectionAndRangeAlgebra() throws {
        for col in 1...16_384 {
            let addr = try CellAddress(row: col, column: col)
            let letters = CellAddress.columnName(for: col)
            let parsed = try CellAddress("$\(letters)$\(col)")
            #expect(parsed == addr)
            #expect(parsed.description == "\(letters)\(col)")
        }
        #expect(CellAddress.columnName(for: 1) == "A")
        #expect(CellAddress.columnName(for: 26) == "Z")
        #expect(CellAddress.columnName(for: 27) == "AA")
        #expect(CellAddress.columnName(for: 702) == "ZZ")
        #expect(CellAddress.columnName(for: 703) == "AAA")
        #expect(CellAddress.columnName(for: 16_384) == "XFD")

        var rng = SplitMix64(seed: 0xCE11_ADD2)
        for _ in 0..<250 {
            let r1 = rng.int(in: 1...200), r2 = rng.int(in: 1...200)
            let c1 = rng.int(in: 1...200), c2 = rng.int(in: 1...200)
            let a = try CellRange(
                start: CellAddress(row: min(r1, r2), column: min(c1, c2)),
                end: CellAddress(row: max(r1, r2), column: max(c1, c2))
            )
            let rx1 = rng.int(in: 1...200), rx2 = rng.int(in: 1...200)
            let cx1 = rng.int(in: 1...200), cx2 = rng.int(in: 1...200)
            let b = try CellRange(
                start: CellAddress(row: min(rx1, rx2), column: min(cx1, cx2)),
                end: CellAddress(row: max(rx1, rx2), column: max(cx1, cx2))
            )

            // Commutativity & idempotence
            #expect(a.intersection(with: b) == b.intersection(with: a))
            #expect(a.boundingUnion(with: b) == b.boundingUnion(with: a))
            #expect(a.intersection(with: a) == a)
            #expect(a.boundingUnion(with: a) == a)

            let union = a.boundingUnion(with: b)
            #expect(union.contains(a.start) && union.contains(a.end))
            #expect(union.contains(b.start) && union.contains(b.end))

            let probe = try CellAddress(row: rng.int(in: 1...200), column: rng.int(in: 1...200))
            if let inter = a.intersection(with: b) {
                #expect(inter.contains(probe) == (a.contains(probe) && b.contains(probe)))
            } else {
                #expect(!(a.contains(probe) && b.contains(probe)))
            }
        }
    }

    // MARK: - 4. TemplateReplacementPlan Longest-Match Single-Pass Differential Oracle

    @Test func templateReplacementPlanDifferentialOracleAgainstReferenceMatcher() {
        var rng = SplitMix64(seed: 0x7E49_1A7E)
        let alphabet = ["A", "B", "{", "}", "東", "京", "_"]

        func greedyReferenceApply(_ map: [String: String], to text: String) -> (String, Int) {
            let nonEmpty = map.filter { !$0.key.isEmpty }
            guard !nonEmpty.isEmpty, !text.isEmpty else { return (text, 0) }
            let utf8 = Array(text.utf8)
            let keyPairs: [([UInt8], [UInt8])] = nonEmpty.map { (Array($0.key.utf8), Array($0.value.utf8)) }
            var out: [UInt8] = []
            var count = 0
            var i = 0
            while i < utf8.count {
                var bestLen = 0
                var bestRep: [UInt8] = []
                for (kBytes, vBytes) in keyPairs where kBytes.count > bestLen && i + kBytes.count <= utf8.count {
                    if utf8[i..<(i + kBytes.count)].elementsEqual(kBytes) {
                        bestLen = kBytes.count
                        bestRep = vBytes
                    }
                }
                if bestLen > 0 {
                    out.append(contentsOf: bestRep)
                    count += 1
                    i += bestLen
                } else {
                    out.append(utf8[i])
                    i += 1
                }
            }
            return (String(decoding: out, as: UTF8.self), count)
        }

        for _ in 0..<100 {
            var map: [String: String] = [:]
            for _ in 0..<rng.int(in: 1...10) {
                let kLen = rng.int(in: 1...6)
                let vLen = rng.int(in: 0...6)
                let key = (0..<kLen).map { _ in alphabet[rng.int(in: 0...(alphabet.count - 1))] }.joined()
                let val = (0..<vLen).map { _ in alphabet[rng.int(in: 0...(alphabet.count - 1))] }.joined()
                map[key] = val
            }
            let tLen = rng.int(in: 0...80)
            let input = (0..<tLen).map { _ in alphabet[rng.int(in: 0...(alphabet.count - 1))] }.joined()

            let plan = TemplateReplacementPlan(map)
            let actual = plan.apply(to: input)
            let expected = greedyReferenceApply(map, to: input)
            #expect(actual.result == expected.0)
            #expect(actual.count == expected.1)
        }

        // Simultaneous swap without cascading re-substitution
        let swap = TemplateReplacementPlan(["{{A}}": "{{B}}", "{{B}}": "{{A}}", "{{A_LONG}}": "WIN"])
        let applied = swap.apply(to: "{{A}} / {{B}} / {{A_LONG}}")
        #expect(applied.result == "{{B}} / {{A}} / WIN")
        #expect(applied.count == 3)
    }

    // MARK: - 5. Structure-Aware Fuzzing & Malicious Container Defenses

    @Test func mutatedZIPAndOLE2ContainersFailGracefullyWithoutCrashing() throws {
        let baseArchive = try WordDocument(blocks: [.paragraph("Seed")]).data()
        var rng = SplitMix64(seed: 0xF022_C0DE)

        for _ in 0..<250 {
            var mutated = baseArchive
            let op = rng.int(in: 0...3)
            switch op {
            case 0:
                // Truncate at random boundary
                let cut = rng.int(in: 0...mutated.count)
                mutated = Data(mutated.prefix(cut))
            case 1:
                // Flip 1..6 random bytes
                for _ in 0..<rng.int(in: 1...6) where !mutated.isEmpty {
                    let pos = rng.int(in: 0...(mutated.count - 1))
                    mutated[pos] ^= UInt8(rng.int(in: 1...255))
                }
            case 2:
                // Corrupt EOCD fields near tail
                if mutated.count >= 22 {
                    let pos = rng.int(in: (mutated.count - 22)...(mutated.count - 1))
                    mutated[pos] = 0xFF
                }
            default:
                // Overwrite magic with OLE2 CFB header + random sector bytes
                var cfb = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
                for _ in 0..<rng.int(in: 16...600) {
                    cfb.append(UInt8(truncatingIfNeeded: rng.next()))
                }
                mutated = cfb
            }

            do {
                let doc = try OfficeDocument(data: mutated)
                _ = doc.validate()
            } catch is OfficeError {
                // Expected typed OfficeError rejection
            }
        }
    }

    @Test func ole2CFBEncryptedVsLegacyBinaryClassification() {
        var encryptedCFB = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        encryptedCFB.append(Data(repeating: 0, count: 512))
        for scalar in "EncryptedPackage".utf16 {
            encryptedCFB.append(UInt8(scalar & 0xFF))
            encryptedCFB.append(UInt8((scalar >> 8) & 0xFF))
        }
        encryptedCFB.append(Data(repeating: 0, count: 512))

        #expect(throws: OfficeError.self) {
            do {
                _ = try OfficeDocument(data: encryptedCFB)
            } catch let err as OfficeError {
                if case OfficeError.passwordRequired = err { throw err }
                Issue.record("Expected .passwordRequired, got \(err)")
            }
        }

        var legacyCFB = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        legacyCFB.append(Data(repeating: 0, count: 1024))
        #expect(throws: OfficeError.self) {
            do {
                _ = try OfficeDocument(data: legacyCFB)
            } catch let err as OfficeError {
                if case OfficeError.wrongFileType = err { throw err }
                Issue.record("Expected .wrongFileType, got \(err)")
            }
        }
    }

    @Test func xmlParserBlocksXXESingleTagAttributeFloodDepthAndBadUTF8() {
        // 1. XXE / DTD entity bomb
        let xxe = """
        <?xml version="1.0"?>
        <!DOCTYPE lolz [<!ENTITY lol "lol">]>
        <root>&lol;</root>
        """
        #expect(throws: OfficeError.self) {
            try XMLTreeParser.parse(xxe)
        }

        // 2. Single-element 1,025-attribute flood blocked even when maxXMLNodeCount is 250,000
        let attrs = (0..<1_025).map { "a\($0)=\"\($0)\"" }.joined(separator: " ")
        let singleTagFlood = "<root \(attrs)/>"
        #expect(throws: OfficeError.self) {
            try XMLTreeParser.parse(singleTagFlood)
        }

        // 3. Total attribute flood (> 4 * maxXMLNodeCount)
        let tightLimits = SecurityLimits(maxXMLNodeCount: 10)
        let manyAttrElems = "<r>" + (0..<15).map { "<e\($0) a=\"1\" b=\"2\" c=\"3\"/>" }.joined() + "</r>"
        #expect(throws: OfficeError.self) {
            try XMLTreeParser.parse(manyAttrElems, limits: tightLimits)
        }

        // 4. Deep element nesting (> maxXMLDepth)
        let depthLimits = SecurityLimits(maxXMLDepth: 8)
        let openTags = (0..<12).map { "<n\($0)>" }.joined()
        let closeTags = (0..<12).reversed().map { "</n\($0)>" }.joined()
        #expect(throws: OfficeError.self) {
            try XMLTreeParser.parse(openTags + closeTags, limits: depthLimits)
        }

        // 5. Invalid UTF-8 sequences & mismatched tags
        #expect(throws: OfficeError.self) {
            try XMLTreeParser.parse(Data([0x3C, 0x72, 0x3E, 0xFF, 0xFE, 0x3C, 0x2F, 0x72, 0x3E]))
        }
        #expect(throws: OfficeError.self) {
            try XMLTreeParser.parse("<a><b></a></b>")
        }
    }

    @Test func zipPathTraversalAndAdversarialFormulaAndCustomGeometryCycles() throws {
        // Path traversal rejected on serialize
        #expect(throws: OfficeError.self) {
            try ZIPArchive(entries: [ZIPEntry(path: "../etc/passwd", data: Data())]).serialize()
        }
        #expect(throws: OfficeError.self) {
            try ZIPArchive(entries: [ZIPEntry(path: "sub/../../etc/passwd", data: Data())]).serialize()
        }
        #expect(throws: OfficeError.self) {
            try ZIPArchive(entries: [ZIPEntry(path: "C:\\Windows\\win.ini", data: Data())]).serialize()
        }

        // Self-recursive LAMBDA terminates cleanly without stack overflow
        var sheet = Worksheet(name: "Recursion")
        try sheet.set(Cell(.blank, formula: "LET(f, LAMBDA(g, g(g)), f(f))"), at: "A1")
        var wb = Workbook(sheets: [sheet])
        wb.recalculate()
        if case .error = try #require(wb.sheets[0].cell(at: "A1")?.value) {
            // Bounded recursion depth returned an Excel error value cleanly
        } else {
            Issue.record("Expected error value for infinite LAMBDA self-application")
        }

        // Cyclic DrawingML a:custGeom guide formulas terminate without infinite recursion
        let cyclicGeom = CustomGeometry(
            guides: [
                GeometryGuide(name: "g1", formula: "val g2"),
                GeometryGuide(name: "g2", formula: "val g1")
            ],
            paths: [
                CustomPath(
                    width: 100,
                    height: 100,
                    commands: [
                        .moveTo(x: .guide("g1"), y: .constant(0)),
                        .lineTo(x: .constant(100), y: .guide("g2")),
                        .close
                    ]
                )
            ]
        )
        let shape = AutoShape(customGeometry: cyclicGeom, frame: OfficeFrame(x: .zero, y: .zero, width: .pt(100), height: .pt(100)))
        let page = OfficePage(size: OfficeSize(width: .pt(200), height: .pt(200)), elements: [.shape(shape)])
        let svg = try page.export(.svg)
        #expect(!svg.isEmpty)
        let pdf = try PDFDrawing.render([page])
        #expect(pdf.starts(with: Data("%PDF-1.4".utf8)))
    }

    // MARK: - 6. Swift 6 Strict Concurrency 64-Task Stress Test

    @Test func concurrent64TaskDocumentProcessingProducesDeterministicBitIdenticalResults() async throws {
        let seedWord = try WordDocument(
            blocks: [
                .heading("Report {{ID}}", level: 1),
                .paragraph("Prepared for {{CLIENT}} in Q4."),
                .table(WordTable([["Metric", "Value"], ["ARR", "{{ARR}}"]]))
            ],
            pageSetup: .a4
        ).data()

        var seedSheet = Worksheet(name: "Model", rows: [
            ["Region", "Q1", "Q2"],
            ["APAC", 120, 180],
            ["EMEA", 90, 110]
        ])
        try seedSheet.set(Cell(.blank, formula: "SUM(B2:C3)"), at: "D2")
        try seedSheet.set(Cell(.blank, formula: "SORT(UNIQUE(A2:A3))"), at: "F2")
        let seedXLSX = try Workbook(sheets: [seedSheet]).data()

        let seedPPTX = try Presentation {
            Slide(layout: .titleSlide, title: "Deck {{CLIENT}}", subtitle: "Target {{ARR}}")
            Slide(title: "Overview") {
                Card(title: "Status", value: "Ready")
            }
        }.data()

        struct TaskDigest: Sendable, Equatable {
            var docxSVG: Data
            var xlsxTotal: CellValue?
            var pptxPDF: Data
        }

        let digests = try await withThrowingTaskGroup(of: TaskDigest.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    var w = try OfficeDocument(data: seedWord)
                    w.replaceText(["{{ID}}": "42", "{{CLIENT}}": "Acme", "{{ARR}}": "$9.5M"])
                    #expect(!w.validate().hasErrors)
                    let wSVG = try w.pages().page(at: 0).export(.svg)

                    var x = try Workbook(data: seedXLSX)
                    x.recalculate()
                    #expect(!x.validate().hasErrors)
                    let total = try x.sheets[0].cell(at: "D2")?.value

                    var p = try OfficeDocument(data: seedPPTX)
                    p.replaceText(["{{CLIENT}}": "Acme", "{{ARR}}": "$9.5M"])
                    let pages = try p.pages()
                    let pdfBytes = try PDFDrawing.render((0..<pages.count).map { try pages.page(at: $0) })

                    return TaskDigest(docxSVG: wSVG, xlsxTotal: total, pptxPDF: pdfBytes)
                }
            }

            var collected: [TaskDigest] = []
            collected.reserveCapacity(64)
            for try await item in group {
                collected.append(item)
            }
            return collected
        }

        #expect(digests.count == 64)
        let first = try #require(digests.first)
        #expect(first.xlsxTotal == .number(500))
        let pdf = String(decoding: first.pptxPDF, as: UTF8.self)
        #expect(pdf.hasPrefix("%PDF-1.4"))
        #expect(pdf.components(separatedBy: "/Type /Page /Parent ").count == 3)
        #expect(pdf.contains("/Count 2 >>"))
        #expect(pdf.hasSuffix("%%EOF\n"))
        for digest in digests {
            #expect(digest == first)
        }
    }
}
