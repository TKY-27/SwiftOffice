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
    private static let local = "file:///C:\\Sales%20Data\\a.xlsx"

    enum Change: Sendable {
        case copied, copiedInGroup, duplicated, slideCopiedAndEdited, replaced, replacedAndEdited, replacedInGroup, appended
    }

    private static func chart(_ title: String = "Sales") -> OfficeChart {
        OfficeChart(.columnClustered, title: title, categories: ["Jan"], series: [ChartSeries(name: "North", values: [1])])
    }

    /// Links the chart to a workbook. Without `book`, the one in the file gets a part that names it `note`.
    private static func link(_ data: Data, chart path: String, to book: String?, note: String) throws -> OPCPackage {
        var package = try OPCPackage(data: data)
        let old = try #require(package.relationships(for: path).first { $0.type.hasSuffix("/package") })
        if let book {
            package.relationshipsByPart[path]?.removeAll { $0.id == old.id }
            package.addRelationship(from: path, type: types + "oleObject", target: book, isExternal: true, preferredId: old.id)
        } else {
            let place = OPCPackage.resolveTarget(old.target, relativeTo: path)
            let bytes = try #require(package.partData(place))
            var workbook = try OPCPackage(data: bytes)
            workbook.setBinaryPart("/xl/media/note.png", data: Data(note.utf8))
            workbook.addRelationship(from: "/xl/workbook.xml", type: "urn:note", target: "media/note.png")
            package.setBinaryPart(place, data: try workbook.serialize())
        }
        return package
    }

    private static func deck(_ book: String?, inGroup: Bool = false, note: String = "first") throws -> Presentation {
        let frame = OfficeFrame.inches(x: 1, y: 1, width: 6, height: 4)
        let element = PageElement.chart(ChartElement(chart(), frame: frame))
        let group = PageElement.group(ShapeGroup(frame: frame, elements: [element]))
        let data = try Presentation(slides: [Slide(elements: [inGroup ? group : element])]).data()
        return try Presentation(data: link(data, chart: "/ppt/charts/chart1.xml", to: book, note: note).serialize())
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
        var other = try Self.deck(book.map { _ in "file:///C:/Other.xlsx" }, inGroup: change == .replacedInGroup, note: "other")
        switch change {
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
    private func checked(_ data: Data, _ note: Comment) throws -> [(path: String, book: OPCRelationship?)] {
        let package = try OPCPackage(data: data)
        var books: [(path: String, book: OPCRelationship?)] = []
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
            books.append((path, links.first { $0.id == id }))
        }
        return books
    }

    /// Where the charts of a saved file have their workbook: the address, or the note in the one inside the file.
    private func books(_ data: Data, _ note: Comment) throws -> [String?] {
        let package = try OPCPackage(data: data)
        return try checked(data, note).map { path, link in
            guard let link, !link.isExternal else { return link?.target }
            let bytes = try #require(package.partData(OPCPackage.resolveTarget(link.target, relativeTo: path)))
            return try OPCPackage(data: bytes).partData("/xl/media/note.png").map { String(decoding: $0, as: UTF8.self) }
        }
    }

    private func checkSaves(_ document: OfficeDocument, are expected: [String], isLinked: Bool, _ note: Comment) throws {
        #expect(try books(document.data(), note) == expected, note)
        for options in [SanitizeOptions.standard, .strict, .maximum] {
            var clean = document
            try clean.sanitize(options: options)
            let kept = try books(clean.data(), note)
            // A rebuilt file gets new workbooks.
            if options.rebuildsFile { #expect(kept.count == expected.count && !kept.contains(expected[0])) }
            if !options.rebuildsFile { #expect(kept == (isLinked && options.removesExternalLinks ? expected.map { _ in nil } : expected)) }
        }
    }

    @Test(arguments: [
        (.copied, ChartLinkTests.local), (.copiedInGroup, local), (.duplicated, local), (.slideCopiedAndEdited, local),
        (.replaced, local), (.replacedAndEdited, "https://example.org/a.xlsx"), (.replacedAndEdited, nil), (.replacedInGroup, nil),
        (.appended, local), (.appended, nil)
    ] as [(Change, String?)])
    func everySaveKeepsTheWorkbookOrLosesItWhole(change: Change, book: String?) throws {
        let count = change == .duplicated || change == .slideCopiedAndEdited ? 2 : 1
        let expected = Array(repeating: book ?? "first", count: count)
        try checkSaves(OfficeDocument(Self.changed(change, book)), are: expected, isLinked: book != nil, "\(change)")
    }

    @Test func appendedSlidesKeepTheWorkbooksOfBothFiles() throws {
        var deck = try Self.deck(nil)
        deck.appendSlides(of: try Self.deck(nil, note: "other"))
        deck.appendSlides(of: try Self.deck(nil))
        let reopened = try Presentation(data: deck.data())
        let notes = try reopened.slides.map { slide in try books(Presentation(slides: [Slide(elements: slide.elements)]).data(), "") }
        #expect(notes == [["first"], ["other"], ["first"]])
        // The third file is like the first one, so its chart is not stored again.
        #expect(try books(deck.data(), "").count == 2)
    }

    /// A chart with random parts behind it. Names, the letters of their extensions and how a part gets its type vary, and
    /// two files often differ in one place only.
    private static func randomDeck(_ random: inout SeededGenerator) throws -> OPCPackage {
        func pick<T>(_ items: [T]) -> T { items.randomElement(using: &random)! }
        let element = PageElement.chart(ChartElement(chart(), frame: .inches(x: 1, y: 1, width: 6, height: 4)))
        var package = try OPCPackage(data: Presentation(slides: [Slide(elements: [element])]).data())
        for path in package.partPaths { package.overrideContentTypes[path] = package.contentType(forPart: path) }
        let source = try #require(package.partData("/ppt/charts/chart1.xml"))
        package.removePart("/ppt/charts/chart1.xml")
        package.removePart("/ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx")
        let path = "/ppt/charts/" + pick(["chart1.xml", "chart1.XML", "chart1.cht"])

        /// Adds a part and returns its path as a relationship might spell it.
        func add(_ path: String, _ data: Data, type: String) -> String {
            let name = String(path.split(separator: ".").last ?? "").lowercased()
            if package.defaultContentTypes[name] == nil || name == "xml", Bool.random(using: &random),
               !package.partPaths.contains(where: { $0.lowercased().hasSuffix("." + name) && package.overrideContentTypes[$0] == nil }) {
                package.defaultContentTypes[name] = type
                package.setBinaryPart(path, data: data)
            } else {
                package.setBinaryPart(path, contentType: type, data: data)
            }
            return pick([path, path, path.uppercased()])
        }
        package.defaultContentTypes["png"] = nil
        let pictures = ["a.png", "b.PNG", "c.png"].map { name in
            add("/ppt/media/" + name, Data(pick(["red", "blue"]).utf8), type: pick(["image/png", "image/png", "image/x-png"]))
        }
        let style = add("/ppt/charts/style1.xml", Data("<x/>".utf8), type: "application/vnd.ms-office.chartstyle+xml")
        let book = add("/ppt/embeddings/book." + pick(["xlsx", "XLSX"]), Data(pick(["1", "2"]).utf8), type: OPCContentTypes.xlsx)
        let blip = SwiftOfficeCore.XMLElement("a:blip", [("r:embed", "rId2")])
        let fill = SwiftOfficeCore.XMLElement("c:spPr", elements: [SwiftOfficeCore.XMLElement("a:blipFill", elements: [blip])])
        var document = try XMLTreeParser.parse(source, partName: path)
        document.root.insert(fill, after: ["chart"])
        let part = add(path, try XMLWriter.serialize(document), type: OPCContentTypes.chart)
        for (id, type, target) in [
            ("rId1", "package", book), ("rId2", "image", pick(pictures)), ("rId3", "image", pick(pictures)), ("rId4", "chartStyle", style)
        ] {
            package.addRelationship(from: path, type: types + type, target: target, preferredId: id)
        }
        package.addRelationship(from: "/ppt/charts/style1.xml", type: types + "image", target: pick(pictures), preferredId: "rId1")
        let slide = "/ppt/slides/slide1.xml"
        package.relationshipsByPart[slide] = package.relationships(for: slide).map { link in
            var link = link
            if link.type.hasSuffix("/chart") { link.target = part }
            return link
        }
        return package
    }

    /// Whether the same relationships lead to the same bytes and types in both files.
    private func same(_ path: String, in package: OPCPackage, as other: String, in source: OPCPackage) -> Bool {
        guard package.partData(path) == source.partData(other), package.partData(path) != nil,
              package.contentType(forPart: path) == source.contentType(forPart: other) else { return false }
        let own = package.relationships(for: path), read = source.relationships(for: other)
        return own.map(\.id).sorted() == read.map(\.id).sorted() && read.allSatisfy { link in
            own.contains { mine in
                mine.id == link.id && mine.type == link.type && same(
                    OPCPackage.resolveTarget(mine.target, relativeTo: path), in: package,
                    as: OPCPackage.resolveTarget(link.target, relativeTo: other), in: source
                )
            }
        }
    }

    @Test(arguments: 0..<4)
    func appendedChartsKeepEverythingBehindThem(seed: UInt64) throws {
        var random = SeededGenerator(seed: seed)
        for round in 0..<40 {
            let sources = try (0..<3).map { _ in try Self.randomDeck(&random) }
            var deck = try Presentation(data: sources[0].serialize())
            for source in sources.dropFirst() { deck.appendSlides(of: try Presentation(data: source.serialize())) }
            let saved = try OPCPackage(data: deck.data())
            for (number, source) in sources.enumerated() {
                func chart(_ package: OPCPackage, _ slide: String) throws -> String {
                    let link = try #require(package.relationships(for: slide).first { $0.type.hasSuffix("/chart") })
                    return OPCPackage.resolveTarget(link.target, relativeTo: slide)
                }
                let mine = try chart(saved, "/ppt/slides/slide\(number + 1).xml"), read = try chart(source, "/ppt/slides/slide1.xml")
                #expect(same(mine, in: saved, as: read, in: source), "slide \(number + 1) in round \(round)")
            }
        }
    }

    /// The compatibility notes say that saves drop links from pictures to files.
    @Test func aPictureOnTheDiskLosesItsLinkAndReference() throws {
        let path = "/ppt/charts/chart1.xml"
        var package = try OPCPackage(data: Self.deck(Self.local).data())
        package.addRelationship(
            from: path, type: Self.types + "image", target: "file:///C:/Background.png", isExternal: true, preferredId: "rId77"
        )
        var document = try #require(try package.xmlPart(path))
        let fill = SwiftOfficeCore.XMLElement("a:blipFill", elements: [SwiftOfficeCore.XMLElement("a:blip", [("r:link", "rId77")])])
        document.root.insert(SwiftOfficeCore.XMLElement("c:spPr", elements: [fill]), after: ["chart"])
        try package.setXMLPart(path, contentType: nil, document: document)
        let saved = try Presentation(data: package.serialize()).data()
        #expect(try books(saved, "") == [Self.local])
        #expect(try OPCPackage(data: saved).relationships(for: path).count == 1)
    }

    @Test(arguments: [ChartLinkTests.local, nil] as [String?])
    func chartsInWordKeepTheirWorkbookInCopies(book: String?) throws {
        func document(_ book: String?, note: String = "first") throws -> WordDocument {
            let data = try WordDocument(blocks: [.paragraph(WordParagraph(content: [.chart(WordChart(Self.chart()))]))]).data()
            return try WordDocument(data: Self.link(data, chart: "/word/charts/chart1.xml", to: book, note: note).serialize())
        }
        let first = try document(book)
        guard case .paragraph(let paragraph) = first.blocks[0] else { return }
        var duplicated = first, edited = first, replaced = try document(book.map { _ in "file:///C:/Other.xlsx" }, note: "other")
        duplicated.append(first.blocks[0])
        edited.append(.paragraph(WordParagraph("Text")))
        guard case .paragraph(var target) = replaced.blocks[0] else { return }
        target.content = paragraph.content
        replaced.sections[0].blocks[0] = .paragraph(target)
        for (number, document) in [duplicated, edited, replaced, WordDocument(blocks: first.blocks)].enumerated() {
            let expected = Array(repeating: book ?? "first", count: number == 0 ? 2 : 1)
            try checkSaves(OfficeDocument(document), are: expected, isLinked: book != nil, "document \(number)")
        }
    }

    /// PowerPoint wants to repair a layout with such a link too.
    @Test func aLayoutLosesItsLinkToASlideThatIsGone() throws {
        var package = try OPCPackage(data: Presentation(slides: [Slide(title: "One"), Slide(title: "Two")]).data())
        let layout = OPCPackage.resolveTarget(
            try #require(package.relationships(for: "/ppt/slides/slide1.xml").first { $0.type.hasSuffix("/slideLayout") }).target,
            relativeTo: "/ppt/slides/slide1.xml"
        )
        package.addRelationship(from: layout, type: Self.types + "slide", target: "../slides/slide2.xml", preferredId: "rId77")
        let xml = String(decoding: try #require(package.partData(layout)), as: UTF8.self)
        let link = "<a:hlinkClick r:id=\"rId77\" action=\"ppaction://hlinksldjump\"/></p:cNvPr><p:cNvGrpSpPr"
        let linked = xml.replacingOccurrences(
            of: "(<p:cNvPr[^>]*)/>\\s*<p:cNvGrpSpPr", with: "$1>" + link, options: .regularExpression
        )
        package.setBinaryPart(layout, data: Data(linked.utf8))
        var deck = try Presentation(data: package.serialize())
        let whole = try OPCPackage(data: deck.data())
        #expect(whole.partData(layout) == Data(linked.utf8) && linked.contains(link))
        deck.slides.removeLast()
        let saved = try deck.data()
        try checked(saved, "layout")
        #expect(try OPCPackage(data: saved).partData(layout).map { String(decoding: $0, as: UTF8.self).contains("hlinkClick") } == false)
    }

    enum Loss: CaseIterable, Sendable { case relationship, part, relationshipOfAChartTypedByDefault }

    /// Older versions of SwiftOffice left such files.
    @Test(arguments: Loss.allCases)
    func aReferenceThatWasLostBeforeIsRemoved(loss: Loss) throws {
        let path = "/ppt/charts/chart1.xml"
        var package = try OPCPackage(data: Self.deck(nil).data())
        if loss == .part {
            package.removePart("/ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx")
        } else {
            package.relationshipsByPart[path] = []
        }
        if loss == .relationshipOfAChartTypedByDefault {
            for part in package.partPaths where part.hasSuffix(".xml") {
                package.overrideContentTypes[part] = part == path ? nil : package.contentType(forPart: part)
            }
            package.defaultContentTypes["xml"] = OPCContentTypes.chart
        }
        let broken = try package.serialize()
        let deck = try Presentation(data: broken)
        #expect(try books(deck.data(), "ordinary") == [nil])
        let copy = try Presentation(slides: [Slide(elements: deck.slides[0].elements)]).data()
        #expect(try books(copy, "copy") == [nil])
        #expect(try OPCPackage(data: copy).contentType(forPart: path) == OPCContentTypes.chart)
        var merged = try Self.deck(nil)
        merged.appendSlides(of: deck)
        let types = try OPCPackage(data: merged.data())
        #expect(types.partPaths.filter { types.contentType(forPart: $0) == OPCContentTypes.chart }.count == 2)
        guard loss != .part else { return }
        var scrubber = DocumentSanitizerPackageScrubber(options: .strict, limits: .standard, depth: 0)
        let clean = try #require(try scrubber.scrub(broken))
        #expect(try books(clean, "scrubbed") == [nil])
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
