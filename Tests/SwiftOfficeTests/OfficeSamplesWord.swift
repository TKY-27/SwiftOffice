import Foundation
import SwiftOffice

/// Documents made from nothing that use everything the API can write, also in places where it is rarely combined.
/// `Scripts/validate-openxml` judges them with Microsoft's validator.
enum OfficeSamples {
    static let png = ImageAsset(data: Fixture.png, formatHint: .png)
    static let svg = ImageAsset(
        data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\"/></svg>".utf8),
        formatHint: .svg
    )
    static let gif = ImageAsset(data: Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAAAAAAALAAAAAABAAEAAAIBRAA7") ?? Data(),
        formatHint: .gif)
    static let date = Date(timeIntervalSince1970: 1_766_500_000.25)
    static let awkwardText = "  a < b & \"c\" 'd' > e _x0041_ \u{1F469}\u{200D}\u{1F4BB} e\u{301}\tend\r\nnext  "

    static var properties: DocumentProperties {
        DocumentProperties(
            title: "Title & <more>", subject: "Subject", author: "Author", lastModifiedBy: "Editor", keywords: ["one", "two; three"],
            description: awkwardText, category: "Category", contentStatus: "Draft", revision: 3, company: "Company", manager: "Manager",
            application: "Samples", appVersion: "1.2", totalEditingMinutes: 12, created: date, modified: date, lastPrinted: date,
            customProperties: [
                "text": .string(awkwardText), "empty": .string(""), "whole": .integer(-5), "big": .integer(9_000_000_000),
                "unsigned": .unsignedInteger(UInt64.max), "real": .double(1.5), "yes": .boolean(true), "day": .date(date),
                "名前 & <x>": .string("値")
            ]
        )
    }

    /// One chart of each kind, and charts that combine kinds, axes, titles and missing values.
    static var charts: [OfficeChart] {
        let categories = ["A & B", "", "C"]
        var charts = ChartKind.allCases.enumerated().map { index, kind in
            OfficeChart(
                kind, title: "\(kind.rawValue) <title>", categories: categories,
                series: [
                    ChartSeries(name: "One", values: [1, 2.5, -3], xValues: [1, 2, 4], bubbleSizes: [1, 2, 3], color: "#156082"),
                    ChartSeries(name: "", values: [4, .nan], xValues: [2, 3], bubbleSizes: [3, 1])
                ],
                legendPosition: ChartLegendPosition.allCases[index % 5], showsDataLabels: true,
                numberFormat: "#,##0.00", categoryAxisTitle: "Categories", valueAxisTitle: "Values", showsPercentDataLabels: true,
                primaryAxisCrosses: .max, reversesCategories: true
            )
        }
        charts.append(OfficeChart(
            .columnClustered, categories: categories,
            series: [
                ChartSeries(name: "Columns", values: [1, 2, 3]),
                ChartSeries(name: "Line", values: [30, 20, 10], seriesKind: .line, usesSecondaryAxis: true),
                ChartSeries(name: "Area", values: [3, 2, 1], seriesKind: .area)
            ],
            legendPosition: .none, secondaryValueAxisTitle: "Second", primaryAxisCrossesAt: 1.5, secondaryAxisCrosses: .max,
            secondaryAxisCrossesAt: 12
        ))
        charts.append(OfficeChart(
            .barStacked, categories: ["x"], series: [
                ChartSeries(name: "Bars", values: [1]), ChartSeries(name: "Second bars", values: [2], usesSecondaryAxis: true)
            ]
        ))
        charts.append(OfficeChart(.line, series: []))
        charts.append(OfficeChart(.pie, series: [ChartSeries(name: "No values", values: [])]))
        return charts
    }

    static let geometry = CustomGeometry(
        adjustValues: [GeometryGuide(name: "adj", formula: "val 25000")],
        guides: [GeometryGuide(name: "x1", formula: "*/ w adj 100000")],
        paths: [
            CustomPath(width: 100, height: 80, fillMode: .lighten, allowsExtrusion: false, commands: [
                .moveTo(x: 0, y: 0), .lineTo(x: "x1", y: 40), .arcTo(wR: 10, hR: 10, stAng: 0, swAng: 5_400_000),
                .quadBezTo(control: GeometryPoint(x: 5, y: 5), end: GeometryPoint(x: 10, y: 10)),
                .cubicBezTo(
                    control1: GeometryPoint(x: 1, y: 2), control2: GeometryPoint(x: 3, y: 4), end: GeometryPoint(x: 5, y: 6)
                ),
                .close
            ]),
            CustomPath(fillMode: .none, isStroked: false, commands: [.moveTo(x: 0, y: 0), .lineTo(x: "r", y: "b")])
        ],
        textRect: CustomTextRect(left: "l", top: "t", right: "r", bottom: "b")
    )
}

extension OfficeSamples {
    static func word() -> [(String, WordDocument)] {
        let simple = blocks(isInsideText: false)
        let withoutBoxes = blocks(isInsideText: false, allowsTextBoxes: false)
        let notes = [WordNote(id: 1, blocks: withoutBoxes), WordNote(id: 2, text: awkwardText), WordNote(id: 7, blocks: [])]
        let comments = [
            WordComment(id: 0, author: "A & B", initials: "AB", date: date, blocks: withoutBoxes),
            WordComment(id: 1, author: "", text: ""), WordComment(id: 5, author: "C", blocks: [])
        ]
        let commented = WordParagraph(content: [.text(WordRun("x", commentIDs: [0]))])
        return [
            ("empty", WordDocument()),
            ("everything", WordDocument(
                sections: sections(simple: simple), hasDifferentEvenPages: true, footnotes: notes, endnotes: Array(notes.dropFirst()),
                comments: comments,
                properties: properties
            )),
            ("template", WordDocument(blocks: simple, footnotes: notes, variant: .dotx)),
            ("table-only", WordDocument(
                blocks: [.table(table(blocks: [.table(table(blocks: []))]))], header: [.table(table(blocks: []))]
            )),
            ("comment-only", WordDocument(blocks: [.paragraph(commented)], comments: comments))
        ]
    }

    static func sections(simple: [WordBlock]) -> [WordSection] {
        let everything = blocks(isInsideText: true)
        let pageOfPages = WordParagraph(content: [
            .field(.page()), .text(WordRun(" of ")), .field(.numPages(cachedResult: "9"))
        ])
        return WordSectionBreakType.allCases.enumerated().map { index, breakType in
            WordSection(
                blocks: index == 0 ? everything : [.paragraph("Section \(index)")],
                pageSetup: index.isMultiple(of: 2) ? .a4Landscape : .letter, header: index == 0 ? simple : [.paragraph("Header")],
                footer: [.paragraph(pageOfPages)], firstPageHeader: [], firstPageFooter: index == 0 ? simple : nil,
                evenPageHeader: [.paragraph("Even")], evenPageFooter: index == 0 ? simple : [],
                breakType: breakType, hasDifferentFirstPage: index.isMultiple(of: 2), columnCount: index + 1, columnSpacing: 20,
                pageNumberStart: index, pageBorders: .box(border(.double)), textDirection: WordTextDirection.allCases[index],
                isRightToLeft: index == 1
            )
        }
    }

    static func border(_ style: WordBorderStyle) -> WordBorder {
        WordBorder(style: style, width: 1.5, color: "#FF8800", space: 2)
    }

    /// Only the text of the document can refer to notes and comments. These cannot hold text boxes.
    static func blocks(isInsideText: Bool, allowsTextBoxes: Bool = true) -> [WordBlock] {
        var blocks: [WordBlock] = [
            .heading("Heading & <one>", level: 1), .heading("Nine", level: 9), .paragraph("Title", style: .title), .paragraph("")
        ]
        blocks.append(.paragraph(WordParagraph(content: runs().map { .text($0) })))
        blocks.append(.paragraph(WordParagraph(content: inlines(isInsideText: isInsideText))))
        // Bookmarks stand once, so the table repeats blocks without any.
        let start = isInsideText ? Array(Self.blocks(isInsideText: false).prefix(6)) : blocks
        blocks += paragraphs(isInsideText: isInsideText)
        blocks += drawings(allowsText: allowsTextBoxes).map { .paragraph(WordParagraph(content: [$0])) }
        blocks += charts.prefix(isInsideText ? charts.count : 1).map { chart in
            let drawing = WordChart(chart, width: 200, height: 120, altText: "Chart & <text>")
            return .paragraph(WordParagraph(content: [.chart(drawing)]))
        }
        var formulas = math().map { WordInline.math(WordMath(nodes: [$0])) }
        formulas += math().map { .math(WordMath(nodes: [$0], isDisplay: true)) }
        blocks.append(.paragraph(WordParagraph(content: formulas)))
        blocks.append(.table(table(blocks: start)))
        blocks.append(.table(WordTable([["a", "b"], ["c"]])))
        blocks += [.table(WordTable()), .table(WordTable(rows: [WordTableRow()])), .pageBreak]
        return blocks
    }

    static func runs() -> [WordRun] {
        var runs = [WordRun(awkwardText), WordRun("")]
        runs += WordUnderlineStyle.allCases.map { WordRun("u", format: WordRunFormat(underlineStyle: $0, underlineColor: "#00FF00")) }
        runs += WordVerticalPosition.allCases.map { WordRun("v", format: WordRunFormat(verticalPosition: $0)) }
        runs.append(WordRun("all", format: WordRunFormat(
            isBold: true, isItalic: true, isUnderlined: true, isStrikethrough: true, fontName: "Arial", eastAsianFontName: "Yu Gothic",
            fontSize: 10.5, color: "#123456", highlightColor: "#FFFF00", isDoubleStrikethrough: true, isSmallCaps: true, isAllCaps: true,
            characterSpacing: 1.25, styleID: "Strong", isRightToLeft: true, complexScriptFontName: "Arial", isHidden: true
        )))
        runs.append(WordRun("off", format: WordRunFormat(
            isBold: false, isItalic: false, isUnderlined: false, isStrikethrough: false, highlightColor: "#ABCDEF", isSmallCaps: false,
            isHidden: false
        )))
        runs.append(WordRun("slots", format: WordRunFormat(fontSlots: WordFontSlots(
            ascii: "A", hAnsi: "B", eastAsia: "C", complexScript: "D", asciiTheme: "minorAscii", hAnsiTheme: "minorHAnsi",
            eastAsiaTheme: "minorEastAsia", complexScriptTheme: "minorBidi"
        ))))
        let links = ["https://example.com/?a=1&b=2", "mailto:a@example.com", "#mark one", "https://example.com/ä ö"]
        runs += links.map { WordRun("link", hyperlink: $0) }
        runs += controls().map { WordRun("control", hyperlink: "https://example.com", contentControl: $0) }
        return runs
    }

    static func controls() -> [WordContentControlInfo] {
        let kinds: [WordContentControlKind] = [
            .plainText, .richText, .checkbox(isChecked: true), .checkbox(isChecked: false),
            .dropDownList(options: ["One", "Two & <three>", "", "One"]), .dropDownList(options: []), .date(format: "yyyy-MM-dd"),
            .date(format: nil)
        ]
        return kinds.enumerated().map { index, kind in
            WordContentControlInfo(id: index % 3, alias: "Alias & <x>", tag: "tag", kind: kind)
        }
    }

    static func inlines(isInsideText: Bool) -> [WordInline] {
        var inlines: [WordInline] = [
            .tab, .lineBreak, .pageBreak, .columnBreak, .field(.page()), .field(.date(cachedResult: "2026")), .field(.date(format: nil)),
            .field(.toc(maxLevel: 4, cachedResult: "One\tTwo\nThree")), .field(.toc()),
            .field(.custom("REF \"mark one\" \\h", cachedResult: "", format: WordRunFormat(isBold: true))), .field(.custom("")),
            .ruby(WordRuby(base: "漢字", phonetic: "かんじ", format: WordRunFormat(fontSize: 14), phoneticFontSize: 7)),
            .ruby(WordRuby(base: "", phonetic: ""))
        ]
        let revised = runs().map { WordInline.text($0) } + inlines + [.math(WordMath("x"))]
        for type in [WordRevisionType.insertion, .deletion] {
            let content = isInsideText ? revised + [.footnoteReference(1)] : revised
            inlines.append(.revision(WordInlineRevision(type: type, author: "R", date: date, content: content)))
            inlines.append(.revision(WordInlineRevision(id: 4, type: type, content: [])))
        }
        if isInsideText {
            inlines += [.footnoteReference(1), .footnoteReference(2), .footnoteReference(7), .endnoteReference(2)]
            inlines += [.endnoteReference(7), .commentReference(0), .commentReference(5), .commentReference(0)]
            inlines.append(.text(WordRun("commented", commentIDs: [0, 1])))
        }
        return inlines
    }

    static func paragraphs(isInsideText: Bool) -> [WordBlock] {
        var result = WordAlignment.allCases.map { WordParagraph(content: [.text(WordRun("a"))], alignment: $0) }
        result += WordLineSpacingRule.allCases.map { WordParagraph(content: [], lineSpacing: 1.5, lineSpacingRule: $0) }
        result += WordBorderStyle.allCases.map { WordParagraph(content: [], borders: .all(border($0))) }
        for kind in WordListKind.allCases {
            result += (0...8).map { WordParagraph("item", list: WordListItem(kind: kind, level: $0)) }
            let restarted = WordListItem(kind: kind, numberingID: 12, restartsNumbering: true, startAt: 5)
            result.append(WordParagraph("again", list: restarted))
            result.append(WordParagraph("deep", list: WordListItem(kind: kind, level: 40, startAt: 0)))
        }
        result += controls().enumerated().map { index, control in
            var paragraph = WordParagraph("In a control")
            paragraph.contentControl = control
            if isInsideText { paragraph.bookmarks = ["control\(index)"] }
            return paragraph
        }
        let tabs = zip(WordTabStopAlignment.allCases, WordTabLeader.allCases).enumerated().map { index, pair in
            WordTabStop(position: Double(300 - index * 40), alignment: pair.0, leader: pair.1)
        }
        let bookmarks = ["mark one", "2 & <x>", String(repeating: "long", count: 20)]
        result.append(WordParagraph(
            content: [.text(WordRun("all"))], style: .custom("My style & <x>"), alignment: .center, list: WordListItem(),
            spacingBefore: 3.3, spacingAfter: 0, lineSpacing: 13, lineSpacingRule: .exact, indentLeft: 20, indentRight: -5,
            firstLineIndent: -10, keepsWithNext: true, keepsLinesTogether: false, startsNewPage: true, shadingColor: "#EEEEEE",
            borders: .all(border(.wave)), tabStops: tabs, contentControl: controls()[0],
            bookmarks: isInsideText ? bookmarks : [], isRightToLeft: true,
            commentIDs: isInsideText ? [0, 5] : []
        ))
        return result.map { .paragraph($0) }
    }

    static func drawings(allowsText: Bool) -> [WordInline] {
        var drawings: [WordInline] = [
            .image(WordImage(image: png, width: 30, height: 20, altText: "Alt & <text>")),
            .image(WordImage(image: svg, width: 30, height: 20)),
            .image(WordImage(image: png, width: 0, height: 0)), .shape(WordShape(customGeometry: geometry, width: 50, height: 40))
        ]
        for (index, wrap) in WordWrapMode.allCases.enumerated() {
            let place = WordImagePlacement.floating(horizontalOffset: -12.5, verticalOffset: 30, wrap: wrap)
            let horizontal = WordHorizontalAnchor.allCases[index]
            let vertical = WordVerticalAnchor.allCases[index]
            drawings.append(.image(WordImage(
                image: png, width: 30, height: 20, placement: place, horizontalAnchor: horizontal, verticalAnchor: vertical
            )))
            let text: [WordBlock] = [
                .paragraph("Text"), .table(WordTable([["a"]])), .paragraph(WordParagraph(content: runs().map { .text($0) }))
            ]
            drawings.append(.shape(WordShape(
                geometry: index.isMultiple(of: 2) ? .cloud : .line, width: 60, height: 40, fillColor: index == 0 ? nil : "#00FF00",
                fillImage: index == 1 ? png : nil, strokeColor: index == 2 ? nil : "#0000FF", strokeWidth: 2, isDashed: true,
                rotation: -30, verticalAlignment: .bottom, textBlocks: allowsText ? text : [], altText: "Shape",
                placement: place, horizontalAnchor: horizontal, verticalAnchor: vertical
            )))
            drawings.append(.chart(WordChart(
                charts[index], placement: place, horizontalAnchor: horizontal, verticalAnchor: vertical
            )))
        }
        return drawings
    }

    static func table(blocks: [WordBlock]) -> WordTable {
        let cells = WordTextDirection.allCases.map { direction in
            WordTableCell(
                blocks: blocks, backgroundColor: "#FFEEDD", borders: .all(border(.dotted)),
                padding: WordCellPadding(top: 1, bottom: 2, left: 3, right: 4), verticalAlignment: .center, textDirection: direction
            )
        }
        let first = WordTableCell(blocks: [], columnSpan: 3, verticalMerge: .restart)
        let second = WordTableCell(blocks: [], columnSpan: 3, verticalMerge: .continue)
        return WordTable(
            rows: [
                WordTableRow(cells: cells, isHeader: true, height: 30, isExactHeight: true, keepsTogether: true),
                WordTableRow(cells: [first, WordTableCell("x")], height: 12),
                WordTableRow(cells: [second, WordTableCell(awkwardText)])
            ],
            columnWidths: [50, 60.5], hasBorders: false, borders: .all(border(.thick)), cellPadding: WordCellPadding(), alignment: .right,
            styleID: "TableGrid", contentControl: controls()[1], isRightToLeft: true
        )
    }

    static func math() -> [OMMLNode] {
        let x = [OMMLNode.run("x < 1")]
        let edges = OMMLBoxOptions(
            isBordered: true, hidesTop: true, hidesLeft: true, hasHorizontalStrike: true, hasVerticalStrike: true
        )
        var nodes: [OMMLNode] = [
            .run(text: "s", style: OMMLRunStyle(isNormalText: true)),
            .run(text: "s", style: OMMLRunStyle(isBold: true, isItalic: true, script: "fraktur")),
            .run(text: "s", style: OMMLRunStyle(script: "double-struck", styleCode: "bi"))
        ]
        nodes += [
            .superscript(base: x, sup: x), .subscriptNode(base: x, sub: x), .subSuperscript(base: x, sub: x, sup: x),
            .preSubSuperscript(sub: x, sup: x, base: x), .radical(degree: nil, radicand: x), .radical(degree: x, radicand: [])
        ]
        nodes += [
            .nary(body: x), .nary(symbol: "∫", sub: x, sup: x, body: x, limitLocation: .subSup), .delimiter(elements: [x, x]),
            .delimiter(open: "", close: "]", separator: ";", elements: []), .matrix(rows: [[x, x], [x]]), .matrix(rows: []),
            .equationArray(equations: [x, []]), .functionApply(name: x, argument: x), .limitLower(base: x, limit: x)
        ]
        nodes += [
            .limitUpper(base: x, limit: x), .accent(character: "\u{302}", base: x), .bar(position: .top, base: x),
            .bar(position: .bottom, base: x), .box(base: x), .box(options: edges, base: x), .phantom(options: .smash, base: x),
            .phantom(options: .fullPhantom, base: x), .groupChar(character: "⏟", position: .bottom, verticalJustification: .top, base: x)
        ]
        nodes += OMMLFractionType.allCases.map { .fraction(x, x, type: $0) }
        let latex = "\\frac{a}{b}+\\sqrt[3]{x}\\sum_{i=0}^{n}\\begin{pmatrix}1&2\\\\3&4\\end{pmatrix}\\hat{x}\\text{ and }\\mathbb{R}"
        return nodes + WordMath(latex: latex).nodes
    }
}
