import Foundation
@testable import SwiftDOCX
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX
import Testing

/// Office wants to repair a file in which a chart names a relationship that is gone.
@Suite("Links of charts")
struct ChartLinkTests {
    private static let types = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    private static let picture = "file:///C:/Reports/Background.png"

    /// A place for the workbook of a chart. `nil` keeps the workbook in the file.
    static let books: [String?] = [
        "https://example.org/a.xlsx", "file:///C:\\Sales%20Data\\a.xlsx", "\\\\server\\share\\a.xlsx", "a.xlsx", nil
    ]

    enum Change: CaseIterable, Sendable {
        case hidden, copied, copiedInGroup, duplicated, slideCopiedAndEdited, replaced, replacedAndEdited, replacedInGroup, appended
    }

    private static func chart(_ title: String = "Sales") -> OfficeChart {
        OfficeChart(.columnClustered, title: title, categories: ["Jan"], series: [ChartSeries(name: "North", values: [1])])
    }

    /// Links the chart to a workbook, and its background to a picture on the disk.
    private static func link(_ data: Data, chart path: String, to book: String?) throws -> OPCPackage {
        var package = try OPCPackage(data: data)
        if let book {
            let id = try #require(package.relationships(for: path).first { $0.type.hasSuffix("/package") }?.id)
            package.relationshipsByPart[path]?.removeAll { $0.id == id }
            package.addRelationship(from: path, type: types + "oleObject", target: book, isExternal: true, preferredId: id)
        }
        package.addRelationship(from: path, type: types + "image", target: picture, isExternal: true, preferredId: "rId77")
        var document = try #require(try package.xmlPart(path))
        let fill = XMLElement("a:blipFill", elements: [
            XMLElement("a:blip", [("r:link", "rId77")]), XMLElement("a:stretch", elements: [XMLElement("a:fillRect")])
        ])
        document.root.insert(XMLElement("c:spPr", elements: [fill]), after: ["chart"])
        try package.setXMLPart(path, contentType: nil, document: document)
        return package
    }

    private static func deck(_ book: String?, inGroup: Bool = false) throws -> Presentation {
        let frame = OfficeFrame.inches(x: 1, y: 1, width: 6, height: 4)
        let element = PageElement.chart(ChartElement(chart(), frame: frame))
        let group = PageElement.group(ShapeGroup(frame: frame, elements: [element]))
        let data = try Presentation(slides: [Slide(elements: [inGroup ? group : element])]).data()
        return try Presentation(data: link(data, chart: "/ppt/charts/chart1.xml", to: book).serialize())
    }

    private static func retitle(_ element: inout PageElement) {
        if case .chart(var chart) = element {
            chart.chart.title = "New"
            element = .chart(chart)
        }
    }

    private static func changed(_ change: Change, _ book: String?) throws -> Presentation {
        var deck = try deck(book, inGroup: change == .replacedInGroup)
        let elements = deck.slides[0].elements
        // Its chart is equal, only the workbook is another one.
        var other = try Self.deck("file:///C:/Other.xlsx", inGroup: change == .replacedInGroup)
        switch change {
        case .hidden: deck.slides[0].isHidden = true
        case .copied: deck = Presentation(slides: [Slide(elements: elements)])
        case .copiedInGroup:
            let group = ShapeGroup(frame: .inches(x: 0, y: 0, width: 8, height: 6), elements: elements)
            deck = Presentation(slides: [Slide(elements: [.group(group)])])
        case .duplicated: deck.slides[0].elements.append(elements[0])
        case .slideCopiedAndEdited:
            deck.append(deck.slides[0])
            retitle(&deck.slides[1].elements[0])
        case .replaced, .replacedInGroup:
            other.slides[0].elements = elements
            deck = other
        case .replacedAndEdited:
            other.slides[0].elements = elements
            retitle(&other.slides[0].elements[0])
            deck = other
        case .appended:
            other.appendSlides(of: deck)
            other.slides.removeFirst()
            deck = other
        }
        return deck
    }

    /// Finds references without a relationship in every part, and returns the workbook that each chart names.
    @discardableResult
    private func checked(_ data: Data, _ note: Comment) throws -> [OPCRelationship?] {
        let package = try OPCPackage(data: data)
        var books: [OPCRelationship?] = []
        for path in package.partPaths where path.hasSuffix(".xml") {
            let root = try #require(try package.xmlPart(path)).root
            let links = package.relationships(for: path)
            func visit(_ node: SwiftOfficeCore.XMLElement, _ outer: [String: String]) {
                let scope = MarkupCompatibility.collectNamespaces(on: node, inheriting: outer)
                for attribute in node.attributes where scope[attribute.prefix ?? ""] == OPCNamespaces.relationships {
                    let isKnown = attribute.value.isEmpty || links.contains { $0.id == attribute.value }
                    #expect(isKnown, "\(node.name) in \(path) names \(attribute.value): \(note)")
                }
                node.elementChildren.forEach { visit($0, scope) }
            }
            visit(root, [:])
            for link in links where !link.isExternal {
                #expect(package.hasPart(OPCPackage.resolveTarget(link.target, relativeTo: path)), "\(link.target) of \(path): \(note)")
            }
            guard path.contains("/charts/chart") else { continue }
            let id = root.firstChild(localName: "externalData")?.attribute(localName: "id")
            books.append(links.first { $0.id == id })
        }
        return books
    }

    @Test(arguments: Change.allCases, ChartLinkTests.books)
    func everySaveKeepsTheWorkbookOrLosesItWhole(change: Change, book: String?) throws {
        let deck = try Self.changed(change, book)
        let plain = try deck.data()
        let saved = try checked(plain, "ordinary")
        #expect(saved.count == (change == .duplicated || change == .slideCopiedAndEdited ? 2 : 1))
        #expect(saved.allSatisfy { $0 != nil && $0?.isExternal == (book != nil) && (book == nil || $0?.target == book) }, "\(saved)")
        let package = try OPCPackage(data: plain)
        // The compatibility notes say that saves drop links from pictures to files.
        #expect(!package.relationshipsByPart.values.joined().contains { $0.target == Self.picture })

        for options in [SanitizeOptions.standard, .strict, .maximum] {
            var clean = OfficeDocument(deck)
            try clean.sanitize(options: options)
            let data = try clean.data()
            let kept = try checked(data, "\(options)").compactMap { $0 }
            let isLinkRemoved = options.removesExternalLinks && !options.rebuildsFile && book != nil
            if isLinkRemoved { #expect(kept.isEmpty) }
            if options.removesExternalLinks { #expect(!kept.contains { $0.isExternal }) }
        }
    }

    @Test(arguments: ChartLinkTests.books)
    func chartsInWordKeepTheirWorkbookInCopies(book: String?) throws {
        func document(_ book: String?) throws -> WordDocument {
            let data = try WordDocument(blocks: [.paragraph(WordParagraph(content: [.chart(WordChart(Self.chart()))]))]).data()
            return try WordDocument(data: Self.link(data, chart: "/word/charts/chart1.xml", to: book).serialize())
        }
        let first = try document(book)
        guard case .paragraph(let paragraph) = first.blocks[0] else { return }
        var duplicated = first, edited = first, replaced = try document("file:///C:/Other.xlsx")
        duplicated.append(first.blocks[0])
        edited.append(.paragraph(WordParagraph("Text")))
        guard case .paragraph(var target) = replaced.blocks[0] else { return }
        target.content = paragraph.content
        replaced.sections[0].blocks[0] = .paragraph(target)
        let copied = WordDocument(blocks: first.blocks)
        for (number, document) in [duplicated, edited, replaced, copied].enumerated() {
            let saved = try checked(document.data(), "document \(number)")
            #expect(saved.count == (number == 0 ? 2 : 1))
            #expect(saved.allSatisfy { $0?.isExternal == (book != nil) && (book == nil || $0?.target == book) }, "\(number): \(saved)")
            for options in [SanitizeOptions.standard, .strict, .maximum] {
                var clean = OfficeDocument(document)
                try clean.sanitize(options: options)
                try checked(clean.data(), "document \(number), \(options)")
            }
        }
    }

    /// Older versions of SwiftOffice left such files.
    @Test(arguments: [false, true])
    func aReferenceThatWasLostBeforeIsRemoved(leavesRelationship: Bool) throws {
        let data = try Presentation(slides: [Slide(elements: [
            .chart(ChartElement(Self.chart(), frame: .inches(x: 1, y: 1, width: 6, height: 4)))
        ])]).data()
        var package = try OPCPackage(data: data)
        if leavesRelationship {
            package.removePart("/ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx")
        } else {
            package.relationshipsByPart["/ppt/charts/chart1.xml"] = []
        }
        let broken = try package.serialize()
        #expect(try checked(Presentation(data: broken).data(), "ordinary") == [nil])
        if leavesRelationship { return }
        var scrubber = DocumentSanitizerPackageScrubber(options: .strict, limits: .standard, depth: 0)
        let clean = try #require(try scrubber.scrub(broken))
        #expect(try checked(clean, "scrubbed") == [nil])
    }
}
