import SwiftOfficeCore
import SwiftOfficeRender

// Text that is not an RGB color is an error in `validate()` and stops a save, because the file format has no place for it.

extension WordDocument {
    /// One issue per section or part that holds a color which is not RGB.
    func colorIssues() -> [ValidationIssue] {
        var locations: [DocumentLocation] = []
        for (index, section) in sections.enumerated()
        where section.pageBorders.hasInvalidColor || section.stories.contains(where: \.hasInvalidColor) {
            locations.append(.section(index))
        }
        if footnotes.contains(where: \.blocks.hasInvalidColor) { locations.append(.part("/word/footnotes.xml")) }
        if endnotes.contains(where: \.blocks.hasInvalidColor) { locations.append(.part("/word/endnotes.xml")) }
        if comments.contains(where: \.blocks.hasInvalidColor) { locations.append(.part("/word/comments.xml")) }
        return locations.map {
            ValidationIssue(
                severity: .error, code: "DOCX_INVALID_COLOR", location: $0,
                message: "Expected six hexadecimal RGB digits with an optional leading #."
            )
        }
    }
}

private func isInvalid(_ color: OfficeColor?) -> Bool { color?.hasInvalidRGB == true }

extension WordBorders? {
    fileprivate var hasInvalidColor: Bool {
        guard let self else { return false }
        return isInvalid(self.top?.color) || isInvalid(self.bottom?.color)
            || isInvalid(self.left?.color) || isInvalid(self.right?.color)
            || isInvalid(self.insideHorizontal?.color) || isInvalid(self.insideVertical?.color)
    }

    fileprivate var hasThemeColor: Bool {
        guard let self else { return false }
        return self.top?.color?.needsTheme == true || self.bottom?.color?.needsTheme == true
            || self.left?.color?.needsTheme == true || self.right?.color?.needsTheme == true
            || self.insideHorizontal?.color?.needsTheme == true || self.insideVertical?.color?.needsTheme == true
    }
}

extension WordRunFormat {
    fileprivate var hasInvalidColor: Bool {
        isInvalid(color) || isInvalid(highlightColor) || isInvalid(underlineColor)
    }

    fileprivate var hasThemeColor: Bool {
        color?.needsTheme == true || highlightColor?.needsTheme == true || underlineColor?.needsTheme == true
    }
}

extension [WordBlock] {
    fileprivate var hasInvalidColor: Bool {
        contains { block in
            switch block {
            case .paragraph(let paragraph):
                isInvalid(paragraph.shadingColor) || paragraph.borders.hasInvalidColor || paragraph.content.hasInvalidColor
            case .table(let table):
                table.borders.hasInvalidColor || table.rows.contains { row in
                    row.cells.contains {
                        isInvalid($0.backgroundColor) || $0.borders.hasInvalidColor || $0.blocks.hasInvalidColor
                    }
                }
            case .pageBreak, .preserved: false
            }
        }
    }

    fileprivate var hasThemeColor: Bool {
        contains { block in
            switch block {
            case .paragraph(let paragraph):
                paragraph.shadingColor?.needsTheme == true || paragraph.borders.hasThemeColor || paragraph.content.hasThemeColor
            case .table(let table):
                table.borders.hasThemeColor || table.rows.contains { row in
                    row.cells.contains {
                        $0.backgroundColor?.needsTheme == true || $0.borders.hasThemeColor || $0.blocks.hasThemeColor
                    }
                }
            case .pageBreak, .preserved: false
            }
        }
    }
}

extension [WordInline] {
    fileprivate var hasInvalidColor: Bool {
        contains { inline in
            switch inline {
            case .text(let run): run.format.hasInvalidColor
            case .field(let field): field.format.hasInvalidColor
            case .ruby(let ruby): ruby.format.hasInvalidColor
            case .revision(let revision): revision.content.hasInvalidColor
            case .shape(let shape):
                isInvalid(shape.fillColor) || isInvalid(shape.strokeColor) || shape.textBlocks.hasInvalidColor
            case .chart(let chart): chart.chart.series.contains { $0.color?.hasInvalidRGB == true }
            default: false
            }
        }
    }

    fileprivate var hasThemeColor: Bool {
        contains { inline in
            switch inline {
            case .text(let run): run.format.hasThemeColor
            case .field(let field): field.format.hasThemeColor
            case .ruby(let ruby): ruby.format.hasThemeColor
            case .revision(let revision): revision.content.hasThemeColor
            case .shape(let shape):
                shape.fillColor?.needsTheme == true || shape.strokeColor?.needsTheme == true || shape.textBlocks.hasThemeColor
            default: false
            }
        }
    }
}

// MARK: - Theme Colors

/// Word files can refer to colors of the theme, but not with every change that `OfficeColor` allows. Such colors are
/// written as the RGB color that they stand for.
extension WordDocument {
    private var usesThemeColors: Bool {
        for section in sections {
            if section.pageBorders.hasThemeColor || section.blocks.hasThemeColor { return true }
            for path in WordSection.headersAndFooters where section[keyPath: path]?.hasThemeColor == true {
                return true
            }
        }
        if footnotes.contains(where: \.blocks.hasThemeColor) { return true }
        if endnotes.contains(where: \.blocks.hasThemeColor) { return true }
        return comments.contains(where: \.blocks.hasThemeColor)
    }

    func withResolvedColors() -> WordDocument {
        guard usesThemeColors else { return self }
        var copy = self
        let theme = resolvedStyles.theme
        copy.mapColors { $0.resolved(in: theme) }
        return copy
    }

    private mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        for index in sections.indices {
            sections[index].pageBorders.mapColors(change)
            sections[index].blocks.mapColors(change)
            for path in WordSection.headersAndFooters { sections[index][keyPath: path]?.mapColors(change) }
        }
        for index in footnotes.indices { footnotes[index].blocks.mapColors(change) }
        for index in endnotes.indices { endnotes[index].blocks.mapColors(change) }
        for index in comments.indices { comments[index].blocks.mapColors(change) }
    }
}

extension WordBorders? {
    fileprivate mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        guard var borders = self else { return }
        for path in [\WordBorders.top, \.bottom, \.left, \.right, \.insideHorizontal, \.insideVertical] {
            let color = borders[keyPath: path]?.color.map(change)
            borders[keyPath: path]?.color = color
        }
        self = borders
    }
}

extension WordRunFormat {
    fileprivate mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        color = color.map(change)
        highlightColor = highlightColor.map(change)
        underlineColor = underlineColor.map(change)
    }
}

extension [WordBlock] {
    fileprivate mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        for index in indices {
            switch self[index] {
            case .paragraph(var paragraph):
                paragraph.shadingColor = paragraph.shadingColor.map(change)
                paragraph.borders.mapColors(change)
                paragraph.content.mapColors(change)
                self[index] = .paragraph(paragraph)
            case .table(var table):
                table.borders.mapColors(change)
                for row in table.rows.indices {
                    for cell in table.rows[row].cells.indices {
                        var content = table.rows[row].cells[cell]
                        content.backgroundColor = content.backgroundColor.map(change)
                        content.borders.mapColors(change)
                        content.blocks.mapColors(change)
                        table.rows[row].cells[cell] = content
                    }
                }
                self[index] = .table(table)
            case .pageBreak, .preserved: break
            }
        }
    }
}

extension [WordInline] {
    fileprivate mutating func mapColors(_ change: (OfficeColor) -> OfficeColor) {
        for index in indices {
            switch self[index] {
            case .text(var run):
                run.format.mapColors(change)
                self[index] = .text(run)
            case .field(var field):
                field.format.mapColors(change)
                self[index] = .field(field)
            case .ruby(var ruby):
                ruby.format.mapColors(change)
                self[index] = .ruby(ruby)
            case .revision(var revision):
                revision.content.mapColors(change)
                self[index] = .revision(revision)
            case .shape(var shape):
                shape.fillColor = shape.fillColor.map(change)
                shape.strokeColor = shape.strokeColor.map(change)
                shape.textBlocks.mapColors(change)
                self[index] = .shape(shape)
            default: break
            }
        }
    }
}
