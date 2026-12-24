import Foundation
@testable import SwiftOfficeCore
@testable import SwiftPPTX
import Testing

@Suite("Chart titles")
struct ChartTitleTests {
    /// Runs in brackets are bold, and `/` is a line break.
    @Test(arguments: [
        ("Market / size", "Market", "Profit", "Profit / size"),
        ("Market [Market] Market / [Market]", "Market", "X", "X [X] X / [X]"),
        ("Q1-[2024] total", "2024", "2025", "Q1-[2025] total"),
        ("Sales [in] Europe / [2024]", "Europe / ", "", "Sales [in] [2024]"),
        ("[Sales] / 2024", "/ 2024", "", "[Sales] "),
        ("Sales", "Sales", "Whole new words", "Whole new words")
    ])
    func newWordsInATitleKeepItsLinesAndLooks(title: String, target: String, replacement: String, expected: String) throws {
        func runs(_ text: String) -> String {
            text.components(separatedBy: "/").map { line in
                line.split(separator: "[", omittingEmptySubsequences: false).enumerated().flatMap { index, part in
                    let halves = part.split(separator: "]", omittingEmptySubsequences: false)
                    return halves.enumerated().filter { !$1.isEmpty }.map { half, words in
                        let isBold = index > 0 && half == 0
                        return "<a:r><a:rPr lang=\"en-US\"\(isBold ? " b=\"1\"" : "")/><a:t>\(words)</a:t></a:r>"
                    }
                }.joined()
            }.joined(separator: "<a:br><a:rPr lang=\"en-US\"/></a:br>")
        }
        func paragraph(_ text: String) -> String {
            "<a:p><a:pPr algn=\"r\"/>\(runs(text))<a:endParaRPr lang=\"en-US\"/></a:p>"
        }
        var deck = try ChartWorkbookTests.deck { xml in
            xml.replacingOccurrences(
                of: "<a:p>.*?</a:p>", with: NSRegularExpression.escapedTemplate(for: paragraph(title)), options: .regularExpression
            )
        }
        let lines: (String) -> String = { $0.replacingOccurrences(of: "/", with: "\n") }
        #expect(deck.replaceText(lines(target), with: lines(replacement)) > 0)
        let package = try OPCPackage(data: deck.data())
        let saved = String(decoding: try #require(package.partData(ChartWorkbookTests.chartPath)), as: UTF8.self)
        #expect(saved.contains(paragraph(expected)), "\(saved.components(separatedBy: "</c:title>")[0])")
    }

    @Test func aNewLineInATitleIsAParagraphLikeTheOneBefore() throws {
        var deck = try ChartWorkbookTests.deck()
        guard case .chart(var element) = deck.slides[0].elements[0] else { return }
        element.chart.title = "Sales\n2024"
        deck.slides[0].elements[0] = .chart(element)
        let package = try OPCPackage(data: deck.data())
        let root = try #require(try package.xmlPart(ChartWorkbookTests.chartPath)).root
        let title = try #require(root.firstChild(localName: "chart")?.firstChild(localName: "title"))
        let paragraphs = title.firstChild(localName: "tx")?.firstChild(localName: "rich")?.children(localName: "p") ?? []
        #expect(paragraphs.count == 2)
        #expect(paragraphs.first?.firstChild(localName: "pPr") == paragraphs.last?.firstChild(localName: "pPr"))
        let looks = paragraphs.map { $0.firstChild(localName: "r")?.firstChild(localName: "rPr") }
        #expect(looks.first == looks.last && looks.first != nil)
    }
}
