import SwiftOfficeCore

// MARK: - Labels of Points

extension OfficeChart {
    /// What the label of a point shows, or `nil` if it has none.
    func labelLook(of series: ChartSeries, at index: Int) -> ChartPointLabels.Look? {
        let kind = series.seriesKind ?? self.kind
        var look = ChartPointLabels.Look()
        if hasLabelsOfFile {
            look = series.labels.look(at: index)
        } else if kind == .pie || kind == .doughnut {
            look.showsPercent = showsPercentDataLabels
            look.showsValue = showsDataLabels && !showsPercentDataLabels
        } else {
            look.showsSize = showsDataLabels && kind == .bubble
            look.showsValue = showsDataLabels && kind != .bubble
        }
        return look.isEmpty ? nil : look
    }
}

extension VisualElements {
    /// The numbers behind a label. `share` is the part that a slice has of the whole.
    struct LabelledPoint {
        let index: Int
        let value: Double
        var share = 0.0
        var x: Double?
        var size: Double?
    }

    static func labelText(_ look: ChartPointLabels.Look, of point: LabelledPoint, in series: ChartSeries, chart: OfficeChart) -> String {
        let isPercent = look.format?.contains("%") == true
        let own = isPercent && look.showsPercent ? nil : look.format
        let usual = series.usesSecondaryAxis ? chart.axes.secondaryFormat ?? "General" : chart.numberFormat
        let format = own ?? (chart.hasLabelsOfFile ? series.labels.sourceFormat : nil) ?? usual
        func number(_ value: Double) -> String { formatNumber(value, format: format, in: chart) }
        let category = point.x.map { formatNumber($0, format: chart.axes.categoryFormat ?? "General", in: chart) }
            ?? categoryName(at: point.index, in: chart)
        let share = formatNumber(point.share, format: isPercent ? look.format ?? "0%" : "0%", in: chart)
        if let text = look.text {
            return text.map { part in
                switch part {
                case .text(let text): text
                case .field("SERIESNAME", _): series.name
                case .field("CATEGORYNAME", _), .field("XVALUE", _): category
                case .field("VALUE", _), .field("YVALUE", _): number(point.value)
                case .field("PERCENTAGE", _): share
                case .field("BUBBLESIZE", _): number(point.size ?? 1)
                case .field("CELLRANGE", let shown): series.labels.cell(at: point.index) ?? shown
                case .field(_, let shown): shown
                }
            }.joined()
        }
        return [
            look.showsSeries ? series.name : nil, look.showsCategory ? category : nil, look.showsValue ? number(point.value) : nil,
            look.showsPercent ? share : nil, look.showsSize ? point.size.map(number) : nil
        ].compactMap { $0 }.joined(separator: look.separator ?? (chart.kind == .pie || chart.kind == .doughnut ? "\n" : ", "))
    }

    /// The text in lines that are no longer than `width`, as far as spaces allow.
    static func wrapped(_ text: String, to width: Double, fontSize: Double) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var lines = [""]
            for word in line.split(separator: " ") {
                let longer = lines[lines.count - 1] + (lines[lines.count - 1].isEmpty ? "" : " ") + word
                if lines[lines.count - 1].isEmpty || estimateTextWidth(longer, fontSize: fontSize) <= width {
                    lines[lines.count - 1] = longer
                } else {
                    lines.append(String(word))
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    static func labelSize(_ text: String, fontSize: Double) -> (width: Double, height: Double) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return (
            (lines.map { estimateTextWidth(String($0), fontSize: fontSize) }.max() ?? 0) + 8, fontSize * 1.6 * Double(max(1, lines.count))
        )
    }

    /// The label of a line, an area or a scatter chart. `gap` is the distance from the middle of the point.
    static func pointLabel(
        _ look: ChartPointLabels.Look, of point: LabelledPoint, at place: OfficePoint, gap: Double, usual position: String,
        in series: ChartSeries, chart: OfficeChart, fontSize usualSize: Double, name: String
    ) -> PageElement? {
        let text = labelText(look, of: point, in: series, chart: chart), fontSize = look.fontSize.map(chart.look.points) ?? usualSize
        guard !text.isEmpty else { return nil }
        let (width, height) = labelSize(text, fontSize: fontSize)
        let (x, y) = (place.x.points, place.y.points)
        let (left, top, alignment): (Double, Double, OfficeTextAlignment) = switch look.position ?? position {
        case "t": (x - width / 2, y - height - gap, .center)
        case "b": (x - width / 2, y + gap, .center)
        case "l": (x - width - gap, y - height / 2, .trailing)
        case "r": (x + gap, y - height / 2, .leading)
        default: (x - width / 2, y - height / 2, .center)
        }
        return makeLabel(
            text, frame: .pt(x: left, y: top, width: width, height: height), fontSize: fontSize, bold: look.isBold,
            color: look.color ?? .scheme(.text1),
            alignment: alignment, wraps: false, role: .data, name: name
        )
    }

    /// The label of a bar. `isUp` says whether the bar runs up, or to the right. Labels of columns are not wider than `slot`.
    static func barLabel(
        _ look: ChartPointLabels.Look, of point: LabelledPoint, bar: OfficeFrame, slot: Double, isUp: Bool, isHorizontal: Bool,
        usual position: String, in series: ChartSeries, chart: OfficeChart, fontSize usualSize: Double, name: String
    ) -> PageElement? {
        let whole = labelText(look, of: point, in: series, chart: chart), fontSize = look.fontSize.map(chart.look.points) ?? usualSize
        guard !whole.isEmpty else { return nil }
        let text = isHorizontal ? whole : wrapped(whole, to: slot, fontSize: fontSize)
        let (width, height) = labelSize(text, fontSize: fontSize)
        let position = look.position ?? position
        let isOutside = position == "outEnd"
        // Text in the middle of a bar that is too small for it covers its neighbours.
        let isTooSmall = isHorizontal
            ? bar.width.points < width - 4 || bar.height.points < fontSize * 1.1 : bar.height.points < fontSize * 1.2
        if position == "ctr", isTooSmall { return nil }
        let (start, end) = isHorizontal ? (bar.x.points, bar.maxX.points) : (bar.y.points, bar.maxY.points)
        let length = isHorizontal ? width : height, gap = isHorizontal ? 3.0 : 1.0
        // Down the page is towards the end of the frame, so `isUp` means the other end for columns.
        let isAtEnd = isUp == isHorizontal
        let along = switch position {
        case "outEnd": isAtEnd ? end + gap : start - length - gap
        case "inEnd": isAtEnd ? end - length : start
        case "inBase": isAtEnd ? start : end - length
        default: (start + end - length) / 2
        }
        let frame = isHorizontal
            ? OfficeFrame.pt(x: along, y: bar.midY.points - height / 2, width: width, height: height)
            : OfficeFrame.pt(x: bar.midX.points - width / 2, y: along, width: width, height: height)
        return makeLabel(
            text, frame: frame, fontSize: fontSize, bold: look.isBold, color: look.color ?? .scheme(.text1),
            alignment: isHorizontal && isOutside ? (isAtEnd ? .leading : .trailing) : .center, wraps: false, role: .data, name: name
        )
    }
}
