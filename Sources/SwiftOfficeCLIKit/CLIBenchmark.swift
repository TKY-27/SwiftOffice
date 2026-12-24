import Foundation
import SwiftOffice

// MARK: - Benchmark

extension SwiftOfficeCLI {
    struct BenchMetric: Codable {
        var name: String
        var medianMilliseconds: Double
    }

    static func runBench(_ parsed: ParsedArgs) throws -> Int32 {
        let iterations = try parsed.int("iterations") ?? 3
        guard iterations >= 1 else {
            throw CLIUsageError(message: "--iterations must be at least 1")
        }
        var metrics: [BenchMetric] = []

        func record(_ name: String, _ work: () throws -> Int) throws {
            var samples: [Double] = []
            var sink = 0
            for _ in 0 ..< iterations {
                let start = ContinuousClock.now
                sink &+= try work()
                let elapsed = start.duration(to: ContinuousClock.now)
                let ms = Double(elapsed.components.seconds) * 1000.0
                    + Double(elapsed.components.attoseconds) / 1e15
                samples.append(ms)
            }
            samples.sort()
            if sink == Int.min { writeStderr("") }
            metrics.append(BenchMetric(name: name, medianMilliseconds: samples[samples.count / 2]))
        }

        try appendXLSXBench(record: record)
        try appendDOCXAndPPTXBench(record: record)

        if parsed.has("json") {
            try printJSON(metrics)
        } else {
            for m in metrics {
                writeStdoutLine("\(m.name): \(String(format: "%.2f", m.medianMilliseconds)) ms")
            }
        }
        return 0
    }

    private static func appendXLSXBench(
        record: (String, () throws -> Int) throws -> Void
    ) throws {
        var sheet = Worksheet(name: "Data")
        for r in 1 ... 2_500 {
            sheet.cells[try CellAddress(row: r, column: 1)] = Cell(.text("K-\(r)"))
            sheet.cells[try CellAddress(row: r, column: 2)] = Cell(.number(Double(r) * 1.5))
            sheet.cells[try CellAddress(row: r, column: 3)] = Cell(.blank, formula: "B\(r)*1.1")
        }
        sheet.cells[try CellAddress(row: 1, column: 5)] = Cell(.blank, formula: "SUM(C1:Z20000)")
        for q in 1 ... 250 {
            let k = (q * 9) % 2_500 + 1
            sheet.cells[try CellAddress(row: q, column: 6)] = Cell(
                .blank,
                formula: "VLOOKUP(\"K-\(k)\", A1:C2500, 3, FALSE)"
            )
        }
        let wb = Workbook(sheets: [sheet])
        try record("xlsx_recalc_10k_dag") {
            var copy = wb
            copy.recalculate()
            return copy.sheets[0].cells.count
        }
    }

    private static func appendDOCXAndPPTXBench(
        record: (String, () throws -> Int) throws -> Void
    ) throws {
        var blocks: [WordBlock] = []
        for i in 1 ... 60 {
            blocks.append(.heading("Heading \(i) {{KEY_\(i % 10)}}", level: 1))
            blocks.append(.paragraph("Quarter summary for {{KEY_\(i % 10)}} with target {{VAL_\(i % 10)}}."))
        }
        let docxBytes = try WordDocument(blocks: blocks).data()
        var map: [String: String] = [:]
        for k in 0 ..< 10 {
            map["{{KEY_\(k)}}"] = "Unit-\(k)"
            map["{{VAL_\(k)}}"] = "\(k * 100)"
        }
        try record("docx_template_replace_20keys") {
            var d = try WordDocument(data: docxBytes)
            let c = d.replaceText(map)
            return c + (try d.data().count)
        }

        let deck = Presentation {
            for i in 1 ... 10 {
                Slide(title: "Slide \(i)", subtitle: "Vector benchmark \(i)")
            }
        }
        try record("pptx_10slides_svg_and_pdf") {
            let pages = try deck.pages()
            let svg = try pages.page(at: 0).export(.svg)
            let pdf = try pages.export(.pdf)
            return svg.count + pdf.count
        }
    }
}
