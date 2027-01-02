import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Result Builders for WordDocument, WordSection, WordParagraph and WordTable

@resultBuilder
public enum WordBlockBuilder {
    public static func buildBlock(_ components: [WordBlock]...) -> [WordBlock] {
        components.flatMap { $0 }
    }

    public static func buildExpression(_ block: WordBlock) -> [WordBlock] {
        [block]
    }

    public static func buildExpression(_ blocks: [WordBlock]) -> [WordBlock] {
        blocks
    }

    public static func buildExpression(_ paragraph: WordParagraph) -> [WordBlock] {
        [.paragraph(paragraph)]
    }

    public static func buildExpression(_ table: WordTable) -> [WordBlock] {
        [.table(table)]
    }

    public static func buildExpression(_ text: String) -> [WordBlock] {
        [.paragraph(WordParagraph(text))]
    }

    public static func buildOptional(_ component: [WordBlock]?) -> [WordBlock] {
        component ?? []
    }

    public static func buildEither(first component: [WordBlock]) -> [WordBlock] {
        component
    }

    public static func buildEither(second component: [WordBlock]) -> [WordBlock] {
        component
    }

    public static func buildArray(_ components: [[WordBlock]]) -> [WordBlock] {
        components.flatMap { $0 }
    }

    public static func buildLimitedAvailability(_ component: [WordBlock]) -> [WordBlock] {
        component
    }
}

@resultBuilder
public enum WordInlineBuilder {
    public static func buildBlock(_ components: [WordInline]...) -> [WordInline] {
        components.flatMap { $0 }
    }

    public static func buildExpression(_ inline: WordInline) -> [WordInline] {
        [inline]
    }

    public static func buildExpression(_ inlines: [WordInline]) -> [WordInline] {
        inlines
    }

    public static func buildExpression(_ text: String) -> [WordInline] {
        text.isEmpty ? [] : [.text(WordRun(text))]
    }

    public static func buildExpression(_ run: WordRun) -> [WordInline] {
        [.text(run)]
    }

    public static func buildExpression(_ image: WordImage) -> [WordInline] {
        [.image(image)]
    }

    public static func buildExpression(_ shape: WordShape) -> [WordInline] {
        [.shape(shape)]
    }

    public static func buildExpression(_ chart: WordChart) -> [WordInline] {
        [.chart(chart)]
    }

    public static func buildExpression(_ math: WordMath) -> [WordInline] {
        [.math(math)]
    }

    public static func buildExpression(_ ruby: WordRuby) -> [WordInline] {
        [.ruby(ruby)]
    }

    public static func buildExpression(_ field: WordField) -> [WordInline] {
        [.field(field)]
    }

    public static func buildOptional(_ component: [WordInline]?) -> [WordInline] {
        component ?? []
    }

    public static func buildEither(first component: [WordInline]) -> [WordInline] {
        component
    }

    public static func buildEither(second component: [WordInline]) -> [WordInline] {
        component
    }

    public static func buildArray(_ components: [[WordInline]]) -> [WordInline] {
        components.flatMap { $0 }
    }

    public static func buildLimitedAvailability(_ component: [WordInline]) -> [WordInline] {
        component
    }
}

@resultBuilder
public enum WordSectionBuilder {
    public static func buildBlock(_ components: [WordSection]...) -> [WordSection] {
        components.flatMap { $0 }
    }

    public static func buildExpression(_ section: WordSection) -> [WordSection] {
        [section]
    }

    public static func buildExpression(_ sections: [WordSection]) -> [WordSection] {
        sections
    }

    public static func buildOptional(_ component: [WordSection]?) -> [WordSection] {
        component ?? []
    }

    public static func buildEither(first component: [WordSection]) -> [WordSection] {
        component
    }

    public static func buildEither(second component: [WordSection]) -> [WordSection] {
        component
    }

    public static func buildArray(_ components: [[WordSection]]) -> [WordSection] {
        components.flatMap { $0 }
    }
}

@resultBuilder
public enum WordTableRowBuilder {
    public static func buildBlock(_ components: [WordTableRow]...) -> [WordTableRow] {
        components.flatMap { $0 }
    }

    public static func buildExpression(_ row: WordTableRow) -> [WordTableRow] {
        [row]
    }

    public static func buildExpression(_ rows: [WordTableRow]) -> [WordTableRow] {
        rows
    }

    public static func buildExpression(_ stringCells: [String]) -> [WordTableRow] {
        [WordTableRow(cells: stringCells.map { WordTableCell($0) })]
    }

    public static func buildOptional(_ component: [WordTableRow]?) -> [WordTableRow] {
        component ?? []
    }

    public static func buildEither(first component: [WordTableRow]) -> [WordTableRow] {
        component
    }

    public static func buildEither(second component: [WordTableRow]) -> [WordTableRow] {
        component
    }

    public static func buildArray(_ components: [[WordTableRow]]) -> [WordTableRow] {
        components.flatMap { $0 }
    }
}

@resultBuilder
public enum WordTableCellBuilder {
    public static func buildBlock(_ components: [WordTableCell]...) -> [WordTableCell] {
        components.flatMap { $0 }
    }

    public static func buildExpression(_ cell: WordTableCell) -> [WordTableCell] {
        [cell]
    }

    public static func buildExpression(_ cells: [WordTableCell]) -> [WordTableCell] {
        cells
    }

    public static func buildExpression(_ text: String) -> [WordTableCell] {
        [WordTableCell(text)]
    }

    public static func buildOptional(_ component: [WordTableCell]?) -> [WordTableCell] {
        component ?? []
    }

    public static func buildEither(first component: [WordTableCell]) -> [WordTableCell] {
        component
    }

    public static func buildEither(second component: [WordTableCell]) -> [WordTableCell] {
        component
    }

    public static func buildArray(_ components: [[WordTableCell]]) -> [WordTableCell] {
        components.flatMap { $0 }
    }
}

// MARK: - Result-Builder Convenience Initializers

extension WordDocument {
    public init(
        title: String? = nil,
        author: String? = nil,
        pageSetup: WordPageSetup = .a4,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil,
        variant: OfficePackageVariant = .docx,
        @WordBlockBuilder content: () -> [WordBlock]
    ) {
        var props = DocumentProperties()
        props.title = title
        props.author = author
        self.init(
            blocks: content(),
            pageSetup: pageSetup,
            header: header,
            footer: footer,
            properties: props,
            variant: variant
        )
    }

    public init(
        title: String? = nil,
        author: String? = nil,
        hasDifferentEvenPages: Bool = false,
        footnotes: [WordNote] = [],
        endnotes: [WordNote] = [],
        comments: [WordComment] = [],
        variant: OfficePackageVariant = .docx,
        @WordSectionBuilder sections: () -> [WordSection]
    ) {
        var props = DocumentProperties()
        props.title = title
        props.author = author
        self.init(
            sections: sections(),
            hasDifferentEvenPages: hasDifferentEvenPages,
            footnotes: footnotes,
            endnotes: endnotes,
            comments: comments,
            properties: props,
            variant: variant
        )
    }
}

extension WordSection {
    public init(
        pageSetup: WordPageSetup = .a4,
        header: [WordBlock]? = nil,
        footer: [WordBlock]? = nil,
        firstPageHeader: [WordBlock]? = nil,
        firstPageFooter: [WordBlock]? = nil,
        evenPageHeader: [WordBlock]? = nil,
        evenPageFooter: [WordBlock]? = nil,
        breakType: WordSectionBreakType = .nextPage,
        hasDifferentFirstPage: Bool = false,
        columnCount: Int = 1,
        columnSpacing: Double = 36,
        pageNumberStart: Int? = nil,
        @WordBlockBuilder content: () -> [WordBlock]
    ) {
        self.init(
            blocks: content(),
            pageSetup: pageSetup,
            header: header,
            footer: footer,
            firstPageHeader: firstPageHeader,
            firstPageFooter: firstPageFooter,
            evenPageHeader: evenPageHeader,
            evenPageFooter: evenPageFooter,
            breakType: breakType,
            hasDifferentFirstPage: hasDifferentFirstPage,
            columnCount: columnCount,
            columnSpacing: columnSpacing,
            pageNumberStart: pageNumberStart
        )
    }
}

extension WordParagraph {
    public init(
        style: WordParagraphStyle = .normal,
        alignment: WordAlignment? = nil,
        list: WordListItem? = nil,
        spacingBefore: Double? = nil,
        spacingAfter: Double? = nil,
        lineSpacing: Double? = nil,
        lineSpacingRule: WordLineSpacingRule? = nil,
        indentLeft: Double? = nil,
        indentRight: Double? = nil,
        firstLineIndent: Double? = nil,
        keepsWithNext: Bool? = nil,
        keepsLinesTogether: Bool? = nil,
        startsNewPage: Bool? = nil,
        shadingColor: OfficeColor? = nil,
        borders: WordBorders? = nil,
        bookmarkName: String? = nil,
        @WordInlineBuilder content: () -> [WordInline]
    ) {
        self.init(
            content: content(),
            style: style,
            alignment: alignment,
            list: list,
            spacingBefore: spacingBefore,
            spacingAfter: spacingAfter,
            lineSpacing: lineSpacing,
            lineSpacingRule: lineSpacingRule,
            indentLeft: indentLeft,
            indentRight: indentRight,
            firstLineIndent: firstLineIndent,
            keepsWithNext: keepsWithNext,
            keepsLinesTogether: keepsLinesTogether,
            startsNewPage: startsNewPage,
            shadingColor: shadingColor,
            borders: borders,
            bookmarkName: bookmarkName
        )
    }
}

extension WordTable {
    public init(
        columnWidths: [Double] = [],
        hasBorders: Bool = true,
        borders: WordBorders? = nil,
        cellPadding: WordCellPadding? = nil,
        alignment: WordAlignment? = nil,
        styleID: String? = nil,
        @WordTableRowBuilder rows: () -> [WordTableRow]
    ) {
        self.init(
            rows: rows(),
            columnWidths: columnWidths,
            hasBorders: hasBorders,
            borders: borders,
            cellPadding: cellPadding,
            alignment: alignment,
            styleID: styleID
        )
    }
}

extension WordTableRow {
    public init(
        isHeader: Bool = false,
        height: Double? = nil,
        isExactHeight: Bool = false,
        keepsTogether: Bool = false,
        @WordTableCellBuilder cells: () -> [WordTableCell]
    ) {
        self.init(
            cells: cells(),
            isHeader: isHeader,
            height: height,
            isExactHeight: isExactHeight,
            keepsTogether: keepsTogether
        )
    }
}

extension WordTableCell {
    public init(
        columnSpan: Int = 1,
        verticalMerge: WordVerticalMerge? = nil,
        backgroundColor: OfficeColor? = nil,
        borders: WordBorders? = nil,
        padding: WordCellPadding? = nil,
        verticalAlignment: WordVerticalAlignment? = nil,
        @WordBlockBuilder content: () -> [WordBlock]
    ) {
        self.init(
            blocks: content(),
            columnSpan: columnSpan,
            verticalMerge: verticalMerge,
            backgroundColor: backgroundColor,
            borders: borders,
            padding: padding,
            verticalAlignment: verticalAlignment
        )
    }
}
