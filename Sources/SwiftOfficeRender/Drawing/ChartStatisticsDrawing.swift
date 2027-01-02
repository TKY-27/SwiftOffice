import Foundation
import SwiftOfficeCore

// MARK: - Trendlines and Error Bars

extension VisualElements {
    /// The points of a trendline, close enough to each other to look like a curve.
    struct TrendCurve {
        let index: Int
        let line: ChartTrendline
        let fit: ChartFit?
        let points: [(x: Double, y: Double)]
    }

    /// `unit` is what one period of a forecast is on the X axis.
    static func trendCurves(of series: ChartSeries, xs: [Double?], unit: Double = 1) -> [TrendCurve] {
        let points = series.values.indices.compactMap { index -> (x: Double, y: Double)? in
            guard !series.blankPoints.contains(index), index < xs.count, let x = xs[index] else { return nil }
            return (x, sanitizeValue(series.values[index]))
        }
        guard let low = points.map(\.x).min(), let high = points.map(\.x).max() else { return [] }
        return series.statistics.trendlines.enumerated().compactMap { index, line in
            if line.kind == .movingAverage {
                let averages = line.averages(points)
                return averages.isEmpty ? nil : TrendCurve(index: index, line: line, fit: nil, points: averages)
            }
            guard let fit = line.fit(points) else { return nil }
            let (first, last) = (low - line.backward * unit, high + line.forward * unit)
            guard first.isFinite, last.isFinite else { return nil }
            let steps = 64
            let curve = (0...steps).compactMap { step -> (x: Double, y: Double)? in
                let x = first + (last - first) * Double(step) / Double(steps)
                return fit.value(at: x).map { (x, $0) }
            }
            return TrendCurve(index: index, line: line, fit: fit, points: curve)
        }
    }

    /// The places that trendlines need behind the last category.
    static func forecastPlaces(of chart: OfficeChart) -> Int {
        let longest = chart.series.filter { !chart.effectiveKind(of: $0).isStacked }
            .flatMap(\.statistics.trendlines).filter { $0.kind != .movingAverage }.map(\.forward).max() ?? 0
        // Half a place is there anyway.
        return clampedInt((longest - 0.5).rounded(.up), min: 0, max: 1_000)
    }

    /// The X values of the categories: their days on a date axis, otherwise their numbers from 1.
    static func categoryValues(of chart: OfficeChart, count: Int) -> [Double?] {
        (0..<count).map { index in
            guard chart.axes.dates != nil else { return Double(index + 1) }
            return chart.categories.indices.contains(index) ? DrawingMLChartReader.number(chart.categories[index]) : nil
        }
    }

    /// The values that trendlines and error bars reach. `tops` are the places of the points, which differ in a stack.
    static func statisticsReach(of series: ChartSeries, tops: [Double], curves: [TrendCurve]) -> (low: Double, high: Double)? {
        var reach = curves.flatMap { $0.points.map(\.y) }
        for bars in series.statistics.errorBars where !bars.isAlongX {
            for (index, bar) in bars.spans(of: series.values, blanks: series.blankPoints).enumerated() {
                guard let bar else { continue }
                reach += bar.ends.map { $0 + tops[index] - series.values[index] }
            }
        }
        guard let low = reach.min(), let high = reach.max() else { return nil }
        return (low, high)
    }

    /// Draws the error bars of a series. `place` gives the point of a value at the category or X value of a point.
    static func errorBarElements(
        of series: ChartSeries, at index: Int, isAlongX: Bool = false, values: [Double], tops: [Double], in plot: OfficeFrame,
        zoom: Double, place: (Int, Double) -> OfficePoint?
    ) -> [PageElement] {
        let cap = Length.pt(3 * zoom)
        return series.statistics.errorBars.filter { $0.isAlongX == isAlongX }.flatMap { bars -> [PageElement] in
            guard let stroke = bars.stroke else { return [] }
            return bars.spans(of: values, blanks: series.blankPoints).enumerated().flatMap { point, bar -> [PageElement] in
                guard let bar else { return [] }
                let shift = tops[point] - values[point]
                let ends = bar.ends.compactMap { place(point, $0 + shift) }
                guard ends.count == bar.ends.count, let start = ends.count == 2 ? ends[0] : place(point, bar.middle + shift),
                      let last = ends.last, let (from, to) = clipped(from: start, to: last, in: plot) else { return [] }
                var elements = line(from: from, to: to, stroke: stroke, name: "ErrorBar_\(index)_\(point)")
                guard bars.hasCaps else { return elements }
                for end in ends where held(end, in: plot) == end {
                    // The cap stands across the bar.
                    let (dx, dy) = start.x == last.x ? (cap, Length.zero) : (.zero, cap)
                    elements += line(
                        from: OfficePoint(x: end.x - dx, y: end.y - dy), to: OfficePoint(x: end.x + dx, y: end.y + dy), stroke: stroke,
                        name: "ErrorCap_\(index)_\(point)"
                    )
                }
                return elements
            }
        }
    }

    static func trendElements(
        _ curves: [TrendCurve], of series: ChartSeries, at index: Int, chart: OfficeChart, in plot: OfficeFrame, fontSize: Double,
        place: (Double, Double) -> OfficePoint
    ) -> (lines: [PageElement], labels: [PageElement]) {
        var lines: [PageElement] = [], labels: [PageElement] = []
        for curve in curves {
            let points = curve.points.map { place($0.x, $0.y) }
            if let stroke = curve.line.stroke {
                lines += polyline(through: points, in: plot, stroke: stroke, name: "Trendline_\(index)_\(curve.index)")
            }
            if let end = points.last(where: { held($0, in: plot) == $0 }) ?? points.last,
               let label = trendLabel(curve, chart: chart, at: held(end, in: plot), in: plot, fontSize: fontSize,
                                      name: "TrendLabel_\(index)_\(curve.index)") {
                labels.append(label)
            }
        }
        return (lines, labels)
    }

    /// The function and how well it fits, above the end of the line.
    private static func trendLabel(
        _ curve: TrendCurve, chart: OfficeChart, at end: OfficePoint, in plot: OfficeFrame, fontSize: Double, name: String
    ) -> PageElement? {
        guard let fit = curve.fit, curve.line.showsEquation || curve.line.showsRSquared else { return nil }
        func number(_ value: Double) -> String {
            curve.line.labelFormat.map { formatNumber(value, format: $0, in: chart) } ?? ChartFit.short(value)
        }
        let style = TextStyle(fontSize: fontSize, color: .scheme(.text1))
        var rows: [[TextRun]] = []
        if let text = curve.line.labelText {
            rows = text.split(separator: "\n").map { [TextRun(String($0), style: style)] }
        } else {
            let equation = curve.line.showsEquation ? fit.equation(number: number) : []
            if !equation.isEmpty {
                rows.append(equation.map { piece in
                    var own = style
                    if piece.isRaised { own.baselineOffsetPercent = 30 }
                    return TextRun(piece.text, style: own)
                })
            }
            if curve.line.showsRSquared { rows.append([TextRun("R² = " + number(fit.rSquared), style: style)]) }
        }
        guard !rows.isEmpty else { return nil }
        let paragraphs = rows.map { TextParagraph(runs: $0, style: ParagraphStyle(alignment: .trailing, bullet: .none)) }
        let (width, height) = labelSize(paragraphs.map(\.plainText).joined(separator: "\n"), fontSize: fontSize)
        let x = clampDouble(end.x.points - width, min: plot.x.points, max: plot.maxX.points - width)
        let y = clampDouble(end.y.points - height - 2, min: plot.y.points, max: plot.maxY.points - height)
        let body = TextBody(paragraphs: paragraphs, insets: .zero, verticalAnchor: .middle, wrapsText: false)
        return .textBox(TextBox(body, frame: .pt(x: x, y: y, width: width, height: height), fill: .none, stroke: nil, name: name))
    }

    /// One line through all points, so that its dashes go on from piece to piece. It ends at the edges of the plot.
    static func polyline(through points: [OfficePoint], in plot: OfficeFrame, stroke: OfficeStrokeStyle, name: String) -> [PageElement] {
        var pieces: [[OfficePoint]] = []
        for (start, end) in zip(points, points.dropFirst()) {
            guard let (from, to) = clipped(from: start, to: end, in: plot) else { continue }
            if let last = pieces.last?.last, last == from { pieces[pieces.count - 1].append(to) } else { pieces.append([from, to]) }
        }
        return pieces.map { piece in
            let (xs, ys) = (piece.map(\.x.emu), piece.map(\.y.emu))
            let (left, top) = (xs.min() ?? 0, ys.min() ?? 0)
            let (width, height) = (max(1, (xs.max() ?? 0) - left), max(1, (ys.max() ?? 0) - top))
            let commands = zip(xs, ys).enumerated().map { index, point -> PathCommand in
                let (x, y) = (GeometryCoordinate.constant(point.0 - left), GeometryCoordinate.constant(point.1 - top))
                return index == 0 ? .moveTo(x: x, y: y) : .lineTo(x: x, y: y)
            }
            return .shape(AutoShape(
                customGeometry: CustomGeometry(paths: [CustomPath(width: width, height: height, fillMode: .none, commands: commands)]),
                frame: OfficeFrame(x: .emu(left), y: .emu(top), width: .emu(width), height: .emu(height)), fill: .none, stroke: stroke,
                name: name
            ))
        }
    }
}

// MARK: - Marks on Axes

extension VisualElements {
    /// An axis as it stands on the page.
    struct AxisLine {
        /// The place of the axis, from the top if it is level, else from the left.
        let place: Double
        let isLevel: Bool
        /// Whether the outer side is below or to the right.
        let isOutwardAfter: Bool
        let stroke: OfficeStrokeStyle?
        let zoom: Double
    }

    /// The short lines at the steps of an axis. They look like the axis and are not there without its line.
    static func tickMarks(
        _ ticks: ChartAxisLayout.TickMarks, on axis: AxisLine, major: [Length], minor: [Length], name: String
    ) -> [PageElement] {
        func marks(_ side: ChartAxisLayout.TickMarks.Side, at places: [Length], length: Double, name: String) -> [PageElement] {
            guard side != .none, let stroke = axis.stroke else { return [] }
            let size = length * axis.zoom, sign = axis.isOutwardAfter ? 1.0 : -1
            let outer = side == .inside ? 0 : sign * size, inner = side == .outside ? 0 : -sign * size
            return places.enumerated().flatMap { index, place in
                let ends = [inner, outer].map { offset in
                    axis.isLevel
                        ? OfficePoint(x: place, y: .pt(axis.place + offset)) : OfficePoint(x: .pt(axis.place + offset), y: place)
                }
                return line(from: ends[0], to: ends[1], stroke: stroke, name: "\(name)_\(index)")
            }
        }
        return marks(ticks.minor, at: minor, length: 2.5, name: name + "Minor") + marks(ticks.major, at: major, length: 4, name: name)
    }

    static func valueTickMarks(
        _ ticks: ChartAxisLayout.TickMarks, on axis: AxisLine, scale: AxisScale, plotRect: OfficeFrame, name: String
    ) -> [PageElement] {
        func places(_ values: [Double]) -> [Length] {
            values.map { mapPlotValue($0, scale: scale, plotRect: plotRect, isHorizontal: axis.isLevel) }
        }
        return tickMarks(ticks, on: axis, major: places(scale.ticks), minor: places(scale.minorTicks), name: name)
    }

    /// Marks stand between the categories, or at them where the values start at the edge of the plot.
    static func categoryTickMarks(
        of chart: OfficeChart, on axis: AxisLine, categories: CategoryAxis, fitting count: Double, isAtCategories: Bool = false,
        plotRect: OfficeFrame
    ) -> [PageElement] {
        let length = axis.isLevel ? plotRect.width : plotRect.height
        let spaces = max(1, isAtCategories ? categories.places - 1 : categories.places)
        // More marks than points of the page are a bar.
        let needed = clampedInt((Double(spaces) / max(1, length.points)).rounded(.up), min: 1, max: spaces)
        let interval = max(chart.axes.categoryTickInterval, needed)
        func places(_ slots: [Double]) -> [Length] {
            slots.filter { $0 <= Double(spaces) }.map { slot in
                let share = chart.reversesCategories == axis.isLevel ? 1 - slot / Double(spaces) : slot / Double(spaces)
                return (axis.isLevel ? plotRect.x : plotRect.y) + length * share
            }
        }
        var (major, minor) = categories.markedSlots(every: interval, fitting: count)
        if minor.count > clampedInt(length.points / 2, min: 1, max: 10_000) { minor = [] }
        let halves = minor.isEmpty && chart.axes.dates == nil ? major.map { Double($0) + Double(interval) / 2 } : minor.map(Double.init)
        if isAtCategories { major.removeAll { $0 > spaces } }
        return tickMarks(
            chart.axes.categoryTicks, on: axis, major: places(major.map(Double.init)), minor: places(halves), name: "CatTickMark"
        )
    }
}
