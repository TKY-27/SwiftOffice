import Foundation
import SwiftOfficeCore

extension VisualElements {
    /// The names below a chart: level, turned by 45 degrees, or upright.
    struct CategoryLabels {
        /// Degrees counterclockwise.
        let angle: Double
        let labels: [(index: Int, slot: Int, text: String)]
        let fontSize: Double
        let height: Double
        /// How many labels were asked for.
        var fitting = 1.0

        /// `place` gives the middle of a slot.
        func elements(in band: OfficeFrame, isBelow: Bool, place: (Int) -> Double) -> [PageElement] {
            labels.map { label in
                let (width, height) = labelSize(label.text, fontSize: fontSize), turn = angle * .pi / 180
                var (x, y) = (place(label.slot), isBelow ? band.y.points + height / 2 : band.maxY.points - height / 2)
                if angle > 0 {
                    // Turned text ends at its place below the chart, and starts there above it.
                    let half = (x: width / 2 * cos(turn), y: width / 2 * sin(turn))
                    (x, y) = isBelow ? (x - half.x, band.y.points + half.y) : (x + half.x, band.maxY.points - half.y)
                }
                return makeLabel(
                    label.text, frame: .pt(x: x - width / 2, y: y - height / 2, width: width, height: height), fontSize: fontSize,
                    bold: false, color: .scheme(.text1), alignment: angle == 0 ? .center : isBelow ? .trailing : .leading, wraps: false,
                    rotation: -angle, role: .axis, name: "CatLabel_\(label.index)"
                )
            }
        }
    }

    /// Leaves out as few names as possible. Of the ways that show the same number, Office takes level lines before turned ones.
    static func categoryLabels(_ categories: CategoryAxis, slot: Double, fontSize: Double, room: Double) -> CategoryLabels {
        let lineHeight = fontSize * 1.2
        guard categories.places > 0, slot > 0 else { return CategoryLabels(angle: 0, labels: [], fontSize: fontSize, height: 0) }
        let interval = max(1, (lineHeight / slot).rounded(.up))
        let fitting = Double(categories.places) / interval
        let labels = categories.labels(fitting: fitting, isHorizontal: false)
        let space = labels.count > 1 ? slot * Double(abs(labels[1].slot - labels[0].slot)) : slot * Double(categories.places)
        func width(_ text: String) -> Double { estimateTextWidth(text, fontSize: fontSize) }

        // The widths are those of a font that is wider than the usual ones.
        let isLevel = labels.allSatisfy { $0.text.split(whereSeparator: \.isWhitespace).allSatisfy { width(String($0)) <= space * 1.1 } }
        let level = labels.map { ($0.index, $0.slot, wrapped($0.text, to: space, fontSize: fontSize)) }
        let height = lineHeight * Double(level.map { $0.2.split(separator: "\n", omittingEmptySubsequences: false).count }.max() ?? 1)
        if isLevel, height <= max(room, lineHeight) {
            return CategoryLabels(angle: 0, labels: level, fontSize: fontSize, height: height, fitting: fitting)
        }
        let angle = space >= fontSize * 1.7 ? 45.0 : 90, slope = sin(angle * .pi / 180)
        let longest = max(lineHeight, room / slope - (angle == 45 ? lineHeight : 0))
        let short = labels.map { label -> (index: Int, slot: Int, text: String) in
            let text = label.text.replacing("\n", with: " ")
            guard width(text) > longest else { return (label.index, label.slot, text) }
            var used = width("…")
            let prefix = text.prefix { character in
                used += HeuristicTextMeasurer.characterWidthFactor(character) * fontSize
                return used <= longest
            }
            return (label.index, label.slot, String(prefix) + "…")
        }
        let reach = (short.map { width($0.text) }.max() ?? 0) + (angle == 45 ? lineHeight : 0)
        return CategoryLabels(angle: angle, labels: short, fontSize: fontSize, height: reach * slope, fitting: fitting)
    }
}
