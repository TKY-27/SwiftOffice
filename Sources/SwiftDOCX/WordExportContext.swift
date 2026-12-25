import SwiftOfficeCore
import SwiftOfficeRender

/// What the exports without pages (HTML, Markdown, text) ask about styles, lists and tables. The answers are those that
/// the layout of pages gets.
struct WordExportContext {
    let sheet: WordResolvedStyleSheet
    let numbering: WordNumberingMap
    private let chains = WordChainCache()
    var counters = WordListCounters()
    /// What the style of the table around the text gives to it.
    var tableStyle: [WordResolvedStyle] = []

    init(_ document: WordDocument) {
        sheet = document.resolvedStyles.completed(home: document.importToken)
        numbering = document.numberingMap
    }

    /// For a text with lists of its own, such as a note or a text box.
    var forOtherText: WordExportContext {
        var result = self
        result.counters = WordListCounters()
        result.tableStyle = []
        return result
    }

    func cascade(for paragraph: WordParagraph) -> WordTextCascade {
        WordTextCascade(sheet: sheet, table: tableStyle, chain: chains.chain(for: paragraph, in: sheet))
    }

    /// The number or bullet of a paragraph, which is counted; `nil` outside of lists. An empty one is not shown.
    mutating func marker(for paragraph: WordParagraph) -> (text: String, number: Int?)? {
        guard let list = paragraph.list else {
            counters.endAnonymousLists()
            return nil
        }
        let marker = WordNumberingFormatter.formatMarker(for: list, numbering: numbering, counters: &counters)
        return (marker.marker, marker.number)
    }

    /// What the table style gives to each cell, or nothing if the table has no style.
    func conditions(of table: WordTable) -> [[WordResolvedTableCondition]]? {
        let cascade = WordTableStyleCascade(table: table, resolvedStyles: sheet)
        guard cascade.tableStyle != nil else { return nil }
        let columnCount = max(table.columnWidths.count, table.gridColumnCount)
        return table.rows.enumerated().map { index, row in
            var end = row.gridBefore
            return row.cells.map { cell in
                let start = end
                end += cell.columnSpan
                return cascade.resolveCondition(for: WordTableCellCascadeInput(
                    rowIdx: index, totalRows: table.rows.count, colStart: start, colEnd: end, totalCols: columnCount
                ))
            }
        }
    }
}

/// The chains of paragraph styles that were asked for. Most paragraphs share a few.
private final class WordChainCache {
    private struct Key: Hashable {
        let sourceID: String?
        let style: WordParagraphStyle
    }

    private var chains: [Key: [WordResolvedStyle]] = [:]

    func chain(for paragraph: WordParagraph, in sheet: WordResolvedStyleSheet) -> [WordResolvedStyle] {
        // Text of another document has the styles of that.
        if let token = paragraph.source.value?.token, token !== sheet.home.value { return sheet.paragraphChain(for: paragraph) }
        let key = Key(sourceID: paragraph.sourceStyleID, style: paragraph.style)
        if let known = chains[key] { return known }
        let chain = sheet.paragraphChain(for: paragraph)
        chains[key] = chain
        return chain
    }
}

/// The runs of one paragraph with what the styles say about their look.
struct WordExportText {
    let cascade: WordTextCascade
    /// Whether the text stands in a heading of a bold style. Headings are bold by themselves in HTML and Markdown.
    let isInBoldHeading: Bool

    init(_ cascade: WordTextCascade, isHeading: Bool = false) {
        self.cascade = cascade
        isInBoldHeading = isHeading && cascade.emphasis().isBold
    }

    /// The run with the weight, slant and strike that it has on pages, or `nil` if it is hidden there. `false` for
    /// `isBold` means that it is the exception in a bold heading.
    func shown(_ run: WordRun) -> WordRun? {
        let look = cascade.emphasis(of: run.format)
        guard !look.isHidden else { return nil }
        var run = run
        if isInBoldHeading {
            run.format.isBold = look.isBold ? nil : false
        } else {
            run.format.isBold = look.isBold ? true : nil
        }
        run.format.isItalic = look.isItalic ? true : nil
        run.format.isStrikethrough = look.isStrikethrough ? true : nil
        return run
    }
}

extension WordParagraph {
    /// 1 to 6 for a title or heading.
    var exportedHeadingLevel: Int? {
        switch style {
        case .title: 1
        case .heading(let level): min(max(level, 1), 6)
        case .normal, .custom: nil
        }
    }

    /// A heading keeps its number in the text. With a bullet, it is the item of a list.
    func isExportedHeading(with marker: (text: String, number: Int?)?) -> Bool {
        exportedHeadingLevel != nil && (marker?.number != nil || marker?.text.isEmpty ?? true)
    }
}

extension WordTable {
    /// The columns that the rows take, with those that they skip.
    var gridColumnCount: Int {
        rows.map { row in row.cells.reduce(row.gridBefore + row.gridAfter) { $0 + $1.columnSpan } }.max() ?? 0
    }
}
