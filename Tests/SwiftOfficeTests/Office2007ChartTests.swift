import Foundation
@testable import SwiftDOCX
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX
@testable import SwiftXLSX
import Testing

/// Office reads what a chart leaves out in another way if Office 2007 wrote the file.
@Suite("Charts of Office 2007")
struct Office2007ChartTests {
    private static let chart = OfficeChart(
        .line, title: "Sales", categories: ["A", "B", "C"], series: [ChartSeries(name: "S", values: [3, 8, 5])]
    )
    private static let leftOut = """
    <c:(date1904|roundedCorners|autoTitleDeleted|plotVisOnly|dispBlanksAs|showDLblsOverMax|overlay|varyColors|smooth|delete|auto|\
    majorTickMark|minorTickMark|noMultiLvlLbl|autoUpdate|marker) val="[^"]*"/>
    """

    enum Kind: String, CaseIterable, Sendable {
        case powerPoint = "Microsoft Office PowerPoint", word = "Microsoft Office Word", excel = "Microsoft Excel"
    }

    /// A file whose only chart leaves out all that Office 2007 leaves out.
    private static func file(_ kind: Kind, application: String? = nil, version: String = "12.0000") throws -> OPCPackage {
        var package: OPCPackage
        switch kind {
        case .powerPoint:
            let element = PageElement.chart(ChartElement(chart, frame: .inches(x: 1, y: 1, width: 6, height: 4)))
            package = try OPCPackage(data: Presentation(slides: [Slide(elements: [element])]).data())
        case .word:
            let paragraph = WordParagraph(content: [.chart(WordChart(chart, width: 300, height: 180))])
            package = try OPCPackage(data: WordDocument(blocks: [.paragraph(paragraph)]).data())
        case .excel:
            var sheet = Worksheet(name: "Data")
            sheet.addChart(chart, at: try CellAddress("A1"), size: .pt(width: 300, height: 180))
            package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        }
        let path = try #require(package.partPaths.first(where: package.isChart))
        let source = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        package.setBinaryPart(path, data: Data(source.replacingOccurrences(of: leftOut, with: "", options: .regularExpression).utf8))
        var properties = try package.readDocumentProperties()
        (properties.application, properties.appVersion) = (application ?? kind.rawValue, version)
        try package.writeDocumentProperties(properties)
        return package
    }

    /// Whether no chart depends on the program that wrote the file.
    private static func isComplete(_ data: Data) throws -> Bool {
        let package = try OPCPackage(data: data)
        let charts = try package.partPaths.filter(package.isChart).map { try #require(try package.xmlPart($0)).root }
        return !package.isFromOffice2007() && !charts.isEmpty && charts.allSatisfy { chart in
            var filled = chart
            filled.fillInOffice2007Chart()
            return filled == chart
        }
    }

    private static func page(_ package: OPCPackage) throws -> String {
        String(decoding: try OfficeDocument(data: package.serialize()).export(.svg), as: UTF8.self)
    }

    @Test(arguments: Kind.allCases)
    func savingKeepsWhatIsNotThere(kind: Kind) throws {
        let package = try Self.file(kind)
        #expect(package.isFromOffice2007())
        let saved = try OPCPackage(data: OfficeDocument(data: package.serialize()).data())
        #expect(saved.isFromOffice2007())
        let path = try #require(package.partPaths.first(where: package.isChart))
        #expect(saved.partData(path) == package.partData(path))
    }

    @Test(arguments: Kind.allCases, [SanitizeOptions.standard, .strict, .maximum])
    func sanitizing(kind: Kind, options: SanitizeOptions) throws {
        var document = try OfficeDocument(data: Self.file(kind).serialize())
        _ = try document.sanitize(options: options)
        #expect(try Self.isComplete(document.data()))
    }

    @Test(arguments: Kind.allCases)
    func newProperties(kind: Kind) throws {
        var package = try Self.file(kind)
        var properties = try package.readDocumentProperties()
        properties.appVersion = "16.0000"
        try package.writeDocumentProperties(properties)
        #expect(try Self.isComplete(package.serialize()))
    }

    @Test func movedCharts() throws {
        let deck = try Presentation(data: Self.file(.powerPoint).serialize())
        var one = Presentation(slides: [Slide(title: "First")]), all = one
        one.append(deck.slides[0])
        all.appendSlides(of: deck)
        #expect(try Self.isComplete(one.data()) && Self.isComplete(all.data()))

        let book = try Workbook(data: Self.file(.excel).serialize())
        #expect(try Self.isComplete(Workbook(sheets: [book.sheets[0]]).data()))

        let text = try WordDocument(data: Self.file(.word).serialize())
        #expect(try Self.isComplete(WordDocument(blocks: text.sections[0].blocks).data()))
    }

    @Test(arguments: Kind.allCases)
    func pagesFollowTheProgram(kind: Kind) throws {
        let old = try Self.file(kind)
        var explicit = try Self.file(kind, version: "14.0000")
        #expect(try Self.page(old) != Self.page(explicit))
        #expect(try Self.page(explicit) == Self.page(Self.file(kind, application: "Other")), "both name and version count")
        try explicit.fillInOffice2007Charts(explicit.partPaths, limits: .standard)
        #expect(try Self.page(old) == Self.page(explicit))
    }

    @Test func aLineWithoutSmoothIsStraight() throws {
        func pieces(_ version: String) throws -> Int {
            let deck = try Presentation(data: Self.file(.powerPoint, version: version).serialize())
            guard case .chart(let element) = deck.slides[0].elements.first else { return 0 }
            var budget = 1_000
            return try VisualElements.expandChart(element, theme: .office, remaining: &budget).count {
                if case .connector(let line) = $0 { line.name?.hasPrefix("LineSeg_") == true } else { false }
            }
        }
        #expect(try pieces("12.0000") == 2 && pieces("16.0000") == 16)
    }

    @Test func elementsStandInTheOrderOfTheSchema() throws {
        var root = try XMLTreeParser.parse(Data("""
        <c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:lang val="en"/><c:style val="4"/><c:chart>\
        <c:plotArea><c:barChart><c:barDir val="col"/><c:ser><c:idx val="0"/><c:spPr/><c:dPt><c:idx val="1"/><c:spPr/></c:dPt>\
        <c:dLbls><c:dLbl><c:idx val="0"/><c:delete val="1"/></c:dLbl><c:showVal val="1"/></c:dLbls><c:val/></c:ser>\
        <c:gapWidth val="75"/></c:barChart><c:valAx><c:axId val="1"/><c:scaling/><c:axPos val="l"/><c:crossAx val="2"/></c:valAx>\
        </c:plotArea><c:legend><c:legendPos val="r"/><c:spPr/></c:legend></c:chart><c:txPr/></c:chartSpace>
        """.utf8), partName: "chart1.xml", limits: .standard).root
        root.fillInOffice2007Chart()
        func names(_ path: String...) -> [String] {
            path.reduce(root) { $0.firstChild(localName: $1) ?? $0 }.elementChildren.map(\.localName)
        }
        #expect(names() == ["date1904", "lang", "roundedCorners", "style", "chart", "txPr"])
        #expect(names("chart") == ["autoTitleDeleted", "plotArea", "legend", "plotVisOnly", "dispBlanksAs", "showDLblsOverMax"])
        #expect(names("chart", "legend") == ["legendPos", "overlay", "spPr"])
        #expect(names("chart", "plotArea", "barChart") == ["barDir", "varyColors", "ser", "gapWidth"])
        #expect(names("chart", "plotArea", "barChart", "ser") == ["idx", "spPr", "invertIfNegative", "dPt", "dLbls", "val"])
        #expect(names("chart", "plotArea", "barChart", "ser", "dPt") == ["idx", "invertIfNegative", "bubble3D", "spPr"])
        #expect(names("chart", "plotArea", "barChart", "ser", "dLbls", "dLbl") == ["idx", "delete"])
        #expect(names("chart", "plotArea", "barChart", "ser", "dLbls") == [
            "dLbl", "showLegendKey", "showVal", "showCatName", "showSerName", "showPercent", "showBubbleSize", "showLeaderLines"
        ])
        #expect(names("chart", "plotArea", "valAx") == [
            "axId", "scaling", "delete", "axPos", "majorTickMark", "minorTickMark", "crossAx"
        ])
    }
}
