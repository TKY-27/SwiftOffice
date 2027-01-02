import SwiftOfficeCore
import SwiftOfficeRender

extension Presentation {
    func colorIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func report(_ index: Int?) {
            issues.append(ValidationIssue(
                severity: .error, code: "PPTX_INVALID_COLOR", slideIndex: index,
                message: "Expected six hexadecimal RGB digits with an optional leading #."
            ))
        }
        if SchemeColor.allCases.contains(where: { theme.palette.rawEntry(for: $0, isDarkMaster: false).hasInvalidRGB }) {
            report(nil)
        }
        for (index, slide) in slides.enumerated() {
            if slide.background?.hasInvalidRGB == true || slide.notes?.body.hasInvalidRGB == true
                || slide.elements.contains(where: \.hasInvalidRGB) {
                report(index)
            }
        }
        return issues
    }
}

private extension Slide.Background {
    var hasInvalidRGB: Bool {
        switch self {
        case .solid(let color): color.hasInvalidRGB
        case .linearGradient(let stops, _), .radialGradient(let stops, _, _), .rectangularGradient(let stops, _, _):
            stops.contains { $0.color.hasInvalidRGB }
        case .picture: false
        }
    }
}

private extension OfficeFillStyle {
    var hasInvalidRGB: Bool {
        switch self {
        case .solid(let color): color.hasInvalidRGB
        case .linearGradient(let stops, _), .radialGradient(let stops, _, _), .pathGradient(let stops, _, _, _):
            stops.contains { $0.color.hasInvalidRGB }
        case .pattern(_, let front, let back): front.hasInvalidRGB || back.hasInvalidRGB
        case .picture, .none: false
        }
    }
}

private extension TextBody {
    var hasInvalidRGB: Bool {
        func invalid(_ style: TextStyle) -> Bool {
            style.color?.hasInvalidRGB == true || style.highlightColor?.hasInvalidRGB == true
        }
        return paragraphs.contains { paragraph in
            if let end = paragraph.endParagraphStyle, invalid(end) { return true }
            return paragraph.runs.contains { invalid($0.style) }
        }
    }
}

private extension PageElement {
    var hasInvalidRGB: Bool {
        switch self {
        case .textBox(let box):
            return box.fill.hasInvalidRGB || box.stroke?.color.hasInvalidRGB == true || box.text.hasInvalidRGB
        case .shape(let shape):
            return shape.fill.hasInvalidRGB || shape.stroke?.color.hasInvalidRGB == true
                || shape.shadow?.color.hasInvalidRGB == true || shape.text?.hasInvalidRGB == true
        case .picture(let picture):
            return picture.stroke?.color.hasInvalidRGB == true || picture.shadow?.color.hasInvalidRGB == true
        case .connector(let connector):
            return connector.stroke.color.hasInvalidRGB
        case .chart(let element):
            return element.chart.series.contains { $0.color?.hasInvalidRGB == true }
        case .table(let element):
            let table = element.table
            let colors = [table.headerFill, table.headerTextColor, table.bandedRowFill, table.gridBorder?.color]
            if colors.contains(where: { $0?.hasInvalidRGB == true }) { return true }
            for row in table.rows {
                for cell in row.cells {
                    if cell.text.hasInvalidRGB || cell.fill?.hasInvalidRGB == true { return true }
                    let edges = cell.borders
                    let strokes = [edges.top, edges.bottom, edges.leading, edges.trailing]
                    if strokes.contains(where: { $0?.color.hasInvalidRGB == true }) { return true }
                }
            }
            return false
        case .group(let group):
            return group.elements.contains(where: \.hasInvalidRGB)
        case .preserved(let element):
            return element.fallbackElements.contains(where: \.hasInvalidRGB)
        }
    }
}
