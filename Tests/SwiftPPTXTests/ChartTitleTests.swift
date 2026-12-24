import Foundation
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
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
        ("[Sales] / 2024", "/ 2024", "", "[Sales] ")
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

    /// Otherwise PowerPoint shows a title of its own.
    @Test func aTitleWithoutTextIsNoTitle() throws {
        var deck = try ChartWorkbookTests.deck { xml in
            xml.replacingOccurrences(of: "<a:p>.*?</a:p>", with: "<a:p><a:r><a:t>Gone</a:t></a:r></a:p>", options: .regularExpression)
        }
        #expect(deck.replaceText("Gone", with: "") > 0)
        let package = try OPCPackage(data: deck.data())
        let chart = try #require(try package.xmlPart(ChartWorkbookTests.chartPath)?.root.firstChild(localName: "chart"))
        #expect(chart.firstChild(localName: "title") == nil)
        #expect(chart.firstChild(localName: "autoTitleDeleted")?[attribute: "val"] == "1")
        let made = DrawingMLChartWriter.buildChartDocument(
            for: OfficeChart(.line, title: "", categories: ["a"], series: [ChartSeries(name: "s", values: [1])]), workbookRelId: nil
        ).root.firstChild(localName: "chart")
        #expect(made?.firstChild(localName: "title") == nil)
        #expect(made?.firstChild(localName: "autoTitleDeleted")?[attribute: "val"] == "1")
    }

    private static let field = "<a:fld id=\"{1}\" type=\"datetime1\"><a:rPr b=\"1\"/><a:t>2024</a:t></a:fld>"

    /// Paragraphs of a title before and after its text becomes another one.
    private static let edits: [(before: String, text: String, after: String)] = [
        // New text next to a field is not part of it, and there is only one field with its number.
        (field, "2024\nPlan", field + "</a:p><a:p><a:r><a:rPr b=\"1\"/><a:t>Plan</a:t></a:r>"),
        ("<a:r><a:t>A</a:t></a:r>" + field + "<a:r><a:t>A</a:t></a:r>", "B2024B",
         "<a:r><a:t>B</a:t></a:r>" + field + "<a:r><a:t>B</a:t></a:r>"),
        (field, "2024 Plan", field + "<a:r><a:rPr b=\"1\"/><a:t> Plan</a:t></a:r>"),
        // A field with another text would get its old one back.
        (field, "2025", "<a:r><a:rPr b=\"1\"/><a:t>2025</a:t></a:r>"),
        // What has no text stays where it is.
        ("<a:fld id=\"{1}\" type=\"x\"/><a:r><a:rPr b=\"1\"/><a:t/></a:r><a:r><a:t>Old</a:t></a:r><x:y xmlns:x=\"urn:x\"/>", "New",
         "<a:fld id=\"{1}\" type=\"x\"/><a:r><a:rPr b=\"1\"/><a:t/></a:r><a:r><a:t>New</a:t></a:r><x:y xmlns:x=\"urn:x\"/>"),
        ("<a:br/><a:br/>", "\nOld\n", "<a:br/><a:r><a:t>Old</a:t></a:r><a:br/>"),
        ("", "New", "<a:r><a:t>New</a:t></a:r>")
    ]

    @Test(arguments: edits)
    func onlyTheRunsWithChangedTextChange(before: String, text: String, after: String) throws {
        func body(_ paragraphs: String) -> String {
            "<c:rich xmlns:c=\"urn:c\" xmlns:a=\"urn:a\"><a:bodyPr/><a:p>\(paragraphs)</a:p></c:rich>"
        }
        var root = try XMLTreeParser.parse(Data(body(before).utf8), partName: "title").root
        root.replaceParagraphs(with: text)
        #expect(try root == XMLTreeParser.parse(Data(body(after).utf8), partName: "title").root)
    }

    /// Every text of up to four letters becomes every other one, with a node for each letter.
    @Test(arguments: 0...5)
    func everyShortTextBecomesEveryOther(kind: Int) throws {
        var texts: [[Character]] = [[]], longest = texts
        for _ in 0..<4 {
            longest = longest.flatMap { text in ["a", " ", "\n"].map { text + [$0] } }
            texts += longest
        }
        // 0: line breaks are nodes. 1: they are paragraphs. 2 to 5: they are nodes, and one letter is in a field.
        for old in texts where kind < 2 || (old.count > kind - 2 && old[kind - 2] != "\n") {
            var paragraphs = [SwiftOfficeCore.XMLElement("a:p")]
            var nodes: [SwiftOfficeCore.XMLElement?] = []
            func words(_ node: SwiftOfficeCore.XMLElement) -> String {
                node.localName == "br" ? "\n" : node.firstChild(localName: "t")?.textContent ?? ""
            }
            for (index, letter) in old.enumerated() {
                let look = SwiftOfficeCore.XMLElement("a:rPr", [("n", String(index))])
                if letter == "\n", kind == 1 {
                    nodes.append(nil)
                    paragraphs.append(SwiftOfficeCore.XMLElement("a:p"))
                    continue
                }
                let name = letter == "\n" ? "a:br" : kind == index + 2 ? "a:fld" : "a:r"
                let words = letter == "\n" ? [] : [SwiftOfficeCore.XMLElement("a:t", text: String(letter))]
                let node = SwiftOfficeCore.XMLElement(name, elements: [look] + words)
                nodes.append(node)
                paragraphs[paragraphs.count - 1].append(node)
            }
            let body = SwiftOfficeCore.XMLElement("a:rich", elements: paragraphs)
            for new in texts {
                var result = body
                result.replaceParagraphs(with: String(new))
                let lines = result.elementChildren.map { $0.elementChildren.map(words).joined() }
                #expect(lines.joined(separator: "\n") == String(new), "\(old) to \(new)")

                // As many letters as possible stay in their nodes, and only a run can get new ones.
                let difference = new.difference(from: old), kept = result.elementChildren.flatMap(\.elementChildren)
                let steps = kind == 1 ? old.filter { $0 == "\n" }.count : 0
                let survivors = nodes.compactMap { $0 }.filter { node in
                    kept.contains { other in
                        guard node.localName == "r" else { return other == node }
                        let letter = node.firstChild(localName: "t")?.textContent ?? ""
                        return other.firstChild(localName: "rPr") == node.firstChild(localName: "rPr")
                            && other.firstChild(localName: "t")?.textContent.contains(letter) == true
                    }
                }
                #expect(survivors.count >= old.count - difference.removals.count - steps, "\(old) to \(new)")
                let intact = survivors.filter { kept.contains($0) }.count
                #expect(intact >= survivors.count - difference.insertions.count, "\(old) to \(new)")
            }
        }
    }

    /// One random edit of one node in random paragraphs, whose nodes all have a letter of their own.
    @Test func otherNodesStayInRandomTitles() throws {
        let main = "xmlns:d=\"http://schemas.openxmlformats.org/drawingml/2006/main\""
        var random = SeededGenerator(seed: 6)
        for round in 0..<1_000 {
            var next: UInt32 = 0x4E00
            var texts: [[(text: String, xml: String?)]] = []
            var xml = "<a:rich xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:bodyPr/>"
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                // The prefix `d` is declared by the paragraph, by the node, or by neither.
                let isDeclared = Bool.random(using: &random)
                let name = isDeclared && Bool.random(using: &random) ? "d:p" : "a:p"
                xml += "<\(name)\(isDeclared ? " " + main : "")><a:pPr algn=\"r\"/>"
                var line: [(text: String, xml: String?)] = []
                for _ in 0..<Int.random(in: 0...5, using: &random) {
                    let usesOther = Bool.random(using: &random)
                    let (p, declaration) = (usesOther ? "d" : "a", usesOther && !isDeclared ? " " + main : "")
                    next += 1
                    let letter = String(repeating: Character(Unicode.Scalar(next)!), count: Int.random(in: 1...3, using: &random))
                    let word = letter + (Bool.random(using: &random) ? " " : "")
                    let look = "<\(p):rPr n=\"\(next)\"/>"
                    switch Int.random(in: 0...6, using: &random) {
                    case 0: line.append(("\n", "<\(p):br\(declaration)>\(look)</\(p):br>"))
                    case 1: line.append(("", "<\(p):r\(declaration)>\(look)<\(p):t/></\(p):r>"))
                    case 2: line.append(("", "<\(p):other n=\"\(next)\"\(declaration)/>"))
                    case 3: line.append((word, "<\(p):fld id=\"\(next)\"\(declaration)>\(look)<\(p):t>\(word)</\(p):t></\(p):fld>"))
                    default: line.append((word, "<\(p):r\(declaration)>\(look)<\(p):t>\(word)</\(p):t></\(p):r>"))
                    }
                }
                xml += line.compactMap(\.xml).joined() + "<a:endParaRPr/></\(name)>"
                texts.append(line)
            }
            xml += "</a:rich>"
            // The step to the next paragraph can be edited too.
            var nodes = Array(texts.joined(separator: [("\n", nil)]))
            let places = nodes.indices.filter { !nodes[$0].text.isEmpty }
            guard let place = places.randomElement(using: &random) else { continue }
            let isStep = nodes[place].text == "\n"
            nodes[place] = (isStep ? "" : ["", "X", "X Y ", "X\nY", "\n"].randomElement(using: &random)!, nil)
            let text = nodes.map(\.text).joined()

            var root = try XMLTreeParser.parse(Data(xml.utf8), partName: "title").root
            root.replaceParagraphs(with: text)
            let saved = try XMLWriter.serialize(XMLDocument(root: root))
            let result = try XMLTreeParser.parse(saved, partName: "title").root
            #expect(result.unboundPrefix() == nil, "\(round): \(xml)")
            let lines = result.children(localName: "p").map { paragraph in
                paragraph.elementChildren.map { $0.localName == "br" ? "\n" : $0.firstChild(localName: "t")?.textContent ?? "" }.joined()
            }
            #expect(lines.joined(separator: "\n") == text, "\(round): \(xml)")
            for paragraph in result.children(localName: "p") {
                #expect(paragraph.childIndex("pPr") == 0 && paragraph.childIndex("endParaRPr") == paragraph.children.count - 1)
            }

            /// Without declarations, which may move from the paragraph to the node.
            func bare(_ node: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
                .init(node.name, attributes: node.attributes.filter { !$0.isNamespaceDeclaration }, children: node.children)
            }
            let kept = result.children(localName: "p").flatMap(\.elementChildren).map(bare)
            for node in nodes.compactMap(\.xml) where !(isStep && node.contains(":br")) {
                let source = "<x xmlns:a=\"\(OPCNamespaces.drawingML)\" \(main)>\(node)</x>"
                let element = bare(try XMLTreeParser.parse(Data(source.utf8), partName: "node").root.elementChildren[0])
                #expect(kept.filter { $0 == element }.count == 1, "\(round): \(node) in \(xml)")
            }
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var value = (seed ^ (seed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
