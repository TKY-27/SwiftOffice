import SwiftOfficeCore
import SwiftOfficeRender

// Text that is not an RGB color is an error in `validate()` and stops a save, because the file format has no place for it.

extension WordDocument {
    /// One issue per section or part that holds a color which is not RGB.
    func colorIssues() -> [ValidationIssue] {
        var locations: [DocumentLocation] = []
        for (index, section) in sections.enumerated()
        where section.pageBorders.containsColor(where: \.hasInvalidRGB)
            || section.stories.contains(where: { $0.containsColor(where: \.hasInvalidRGB) }) {
            locations.append(.section(index))
        }
        if footnotes.contains(where: { $0.blocks.containsColor(where: \.hasInvalidRGB) }) {
            locations.append(.part("/word/footnotes.xml"))
        }
        if endnotes.contains(where: { $0.blocks.containsColor(where: \.hasInvalidRGB) }) {
            locations.append(.part("/word/endnotes.xml"))
        }
        if comments.contains(where: { $0.blocks.containsColor(where: \.hasInvalidRGB) }) {
            locations.append(.part("/word/comments.xml"))
        }
        return locations.map {
            ValidationIssue(
                severity: .error, code: "DOCX_INVALID_COLOR", location: $0,
                message: "Expected six hexadecimal RGB digits with an optional leading #."
            )
        }
    }
}

private func colorMatches(_ color: OfficeColor?, _ predicate: (OfficeColor) -> Bool) -> Bool {
    color.map(predicate) == true
}

extension WordBorders? {
    fileprivate func containsColor(where predicate: (OfficeColor) -> Bool) -> Bool {
        guard let self else { return false }
        return colorMatches(self.top?.color, predicate) || colorMatches(self.bottom?.color, predicate)
            || colorMatches(self.left?.color, predicate) || colorMatches(self.right?.color, predicate)
            || colorMatches(self.insideHorizontal?.color, predicate) || colorMatches(self.insideVertical?.color, predicate)
    }
}

extension WordRunFormat {
    fileprivate func containsColor(where predicate: (OfficeColor) -> Bool) -> Bool {
        colorMatches(color, predicate) || colorMatches(highlightColor, predicate) || colorMatches(underlineColor, predicate)
    }
}

extension [WordBlock] {
    fileprivate func containsColor(includeCharts: Bool = true, where predicate: (OfficeColor) -> Bool) -> Bool {
        contains { block in
            switch block {
            case .paragraph(let paragraph):
                colorMatches(paragraph.shadingColor, predicate)
                    || paragraph.borders.containsColor(where: predicate)
                    || paragraph.content.containsColor(includeCharts: includeCharts, where: predicate)
            case .table(let table):
                table.borders.containsColor(where: predicate) || table.rows.contains { row in
                    row.cells.contains {
                        colorMatches($0.backgroundColor, predicate)
                            || $0.borders.containsColor(where: predicate)
                            || $0.blocks.containsColor(includeCharts: includeCharts, where: predicate)
                    }
                }
            case .pageBreak, .preserved: false
            }
        }
    }
}

extension [WordInline] {
    fileprivate func containsColor(includeCharts: Bool = true, where predicate: (OfficeColor) -> Bool) -> Bool {
        contains { inline in
            switch inline {
            case .text(let run): run.format.containsColor(where: predicate)
            case .field(let field): field.format.containsColor(where: predicate)
            case .ruby(let ruby): ruby.format.containsColor(where: predicate)
            case .revision(let revision): revision.content.containsColor(includeCharts: includeCharts, where: predicate)
            case .shape(let shape):
                colorMatches(shape.fillColor, predicate) || colorMatches(shape.strokeColor, predicate)
                    || shape.textBlocks.containsColor(includeCharts: includeCharts, where: predicate)
            case .chart(let chart): includeCharts && chart.chart.series.contains { colorMatches($0.color, predicate) }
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
            if section.pageBorders.containsColor(where: \.needsTheme)
                || section.blocks.containsColor(includeCharts: false, where: \.needsTheme) {
                return true
            }
            for path in WordSection.headersAndFooters
            where section[keyPath: path]?.containsColor(includeCharts: false, where: \.needsTheme) == true {
                return true
            }
        }
        if footnotes.contains(where: { $0.blocks.containsColor(includeCharts: false, where: \.needsTheme) }) {
            return true
        }
        if endnotes.contains(where: { $0.blocks.containsColor(includeCharts: false, where: \.needsTheme) }) {
            return true
        }
        return comments.contains(where: { $0.blocks.containsColor(includeCharts: false, where: \.needsTheme) })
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
