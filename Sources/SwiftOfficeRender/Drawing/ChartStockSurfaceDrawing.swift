import Foundation
import SwiftOfficeCore

// MARK: - High-Low Lines and Up-Down Bars

extension VisualElements {
    /// What stands between the series of a line or stock chart at each category. `place` gives the point of a value at the
    /// middle of a slot.
    static func rangeElements(
        _ marks: ChartLook.RangeMarks, of items: [PlottedSeries], chart: OfficeChart, count: Int, slot: Double, in plot: OfficeFrame,
        name: String, place: (Int, Double) -> OfficePoint?
    ) -> [PageElement] {
        var lines: [PageElement] = [], bars: [PageElement] = []
        let breadth = slot / (1 + marks.gap)
        func value(_ item: PlottedSeries, _ point: Int) -> Double? {
            item.values.indices.contains(point) && !chart.series[item.index].blankPoints.contains(point) ? item.values[point] : nil
        }
        for point in 0..<count {
            let values = items.compactMap { value($0, point) }
            guard let low = values.min(), let high = values.max() else { continue }
            if let stroke = marks.highLow, low < high, let top = place(point, high), let bottom = place(point, low),
               let (from, to) = clipped(from: top, to: bottom, in: plot) {
                lines += line(from: from, to: to, stroke: stroke, name: "\(name)HighLow_\(point)")
            }
            guard items.count > 1, let first = items.first.flatMap({ value($0, point) }),
                  let last = items.last.flatMap({ value($0, point) }),
                  let bar = last >= first ? marks.up : marks.down, let a = place(point, first), let b = place(point, last) else { continue }
            let (start, end) = (held(a, in: plot), held(b, in: plot))
            // Values run along the axis on which the two points differ, or upwards.
            let isLevel = start.y == end.y && start.x != end.x
            let (x, y) = (min(start.x, end.x), min(start.y, end.y)), half = Length.pt(breadth / 2)
            let frame = isLevel
                ? OfficeFrame(x: x, y: y - half, width: max(start.x, end.x) - x, height: half * 2)
                : OfficeFrame(x: x - half, y: y, width: half * 2, height: max(.pt(0.75), max(start.y, end.y) - y))
            bars.append(.shape(AutoShape(
                .rectangle, frame: frame, fill: bar.fill, stroke: bar.line, name: "\(name)\(last >= first ? "Up" : "Down")Bar_\(point)"
            )))
        }
        return lines + bars
    }
}

// MARK: - Surfaces

extension VisualElements {
    /// One step of the value axis of a surface.
    struct SurfaceBand {
        let low: Double
        let high: Double
        let fill: OfficeFillStyle
        let label: String
    }

    /// The legend and the plot use the same bands, so their number depends on the whole chart.
    static func surfaceBands(of chart: OfficeChart, height: Length) -> [SurfaceBand] {
        let values = chart.series.lazy.flatMap(\.values).map(sanitizeValue)
        let scale = valueScale(of: chart, from: values.min() ?? 0, to: values.max() ?? 0, isSecondary: false, length: height)
        // A tiny unit in a file must not make thousands of shapes.
        let stride = scale.ticks.count / 50 + 1
        let ticks = scale.ticks.enumerated().filter { $0.offset % stride == 0 }.map(\.element)
        return zip(ticks, ticks.dropFirst()).enumerated().map { index, ends in
            let label = [ends.0, ends.1].map { formatNumber($0, format: chart.numberFormat, in: chart) }.joined(separator: "-")
            let color = automaticColor(of: ChartSeries(name: "", values: []), at: index)
            return SurfaceBand(low: ends.0, high: ends.1, fill: chart.look.bandFills[index] ?? .solid(color), label: label)
        }
    }

    static func surfaceLegend(_ bands: [SurfaceBand], position: ChartLegendPosition) -> [LegendEntry] {
        let entries = bands.map { LegendEntry(label: $0.label, fill: $0.fill, line: nil, isLine: false) }
        return position == .left || position == .right ? entries.reversed() : entries
    }

    /// The surface from above: categories from left to right and series from the front to the back.
    static func expandSurfaceChart(
        chart: OfficeChart, bands: [SurfaceBand], categoryCount: Int, in bounds: OfficeFrame, axisFontSize: Double
    ) -> [PageElement] {
        guard !bands.isEmpty, categoryCount > 0, !chart.series.isEmpty else { return [] }
        let categories = CategoryAxis(chart, count: categoryCount)
        let names = chart.series.enumerated().map { $1.name.isEmpty ? "Series \($0 + 1)" : $1.name }
        let widest = names.map { estimateTextWidth($0, fontSize: axisFontSize) }.max() ?? 0
        let left = min(widest + 10, bounds.width.points * 0.3), right = 12.0, top = axisFontSize * 0.6
        let width = max(0, bounds.width.points - left - right), spaces = max(1, categories.places - 1)
        let labels = categoryLabels(
            categories, slot: width / Double(spaces), fontSize: chart.look.points(chart.look.categorySize),
            room: bounds.height.points * 0.35
        )
        let plot = OfficeFrame.pt(
            x: bounds.x.points + left, y: bounds.y.points + top, width: width,
            height: max(0, bounds.height.points - top - labels.height - 6)
        )
        guard plot.width > .pt(2), plot.height > .pt(2) else { return [] }

        var elements = surfaceShapes(chart, bands: bands, categories: categories, count: categoryCount, in: plot)
        let frame = OfficeFrame(x: plot.x, y: plot.y, width: plot.width, height: plot.height)
        elements.append(.shape(AutoShape(.rectangle, frame: frame, fill: .none, stroke: chart.look.categoryLine, name: "SurfaceOutline")))
        let rows = max(1, names.count - 1), height = axisFontSize * 1.65
        let interval = max(1, Int((height * Double(names.count) / plot.height.points).rounded(.up)))
        for index in stride(from: 0, to: names.count, by: interval) where ![.none, .deleted].contains(chart.axes.categoryLabels) {
            let y = plot.maxY.points - plot.height.points * Double(index) / Double(rows)
            elements.append(makeLabel(
                names[index], frame: .pt(x: bounds.x.points, y: y - height / 2, width: left - 5, height: height), fontSize: axisFontSize,
                bold: false, color: .scheme(.text1), alignment: .trailing, wraps: false, role: .axis, name: "SeriesLabel_\(index)"
            ))
        }
        guard ![.none, .deleted].contains(chart.axes.categoryLabels) else { return elements }
        let band = OfficeFrame.pt(x: plot.x.points, y: plot.maxY.points + 2, width: 0, height: labels.height)
        return elements + labels.elements(in: band, isBelow: true) { plot.x.points + plot.width.points * Double($0) / Double(spaces) }
    }

    private struct SurfacePoint {
        let x: Double
        let y: Double
        let value: Double

        func mixed(with other: Self, at level: Double) -> Self {
            let share = (level - value) / (other.value - value)
            return Self(x: x + (other.x - x) * share, y: y + (other.y - y) * share, value: level)
        }
    }

    /// Each color covers everything from its step upwards, so that no gaps show between two of them.
    private static func surfaceShapes(
        _ chart: OfficeChart, bands: [SurfaceBand], categories: CategoryAxis, count: Int, in plot: OfficeFrame
    ) -> [PageElement] {
        let rows = chart.series.count == 1 ? [chart.series[0], chart.series[0]] : chart.series
        let order = categories.order.compactMap { index in categories.slot(of: index, isHorizontal: false).map { (index, $0) } }
        let (width, height) = (plot.width.points, plot.height.points), spaces = Double(max(1, categories.places - 1))
        let grid = rows.enumerated().map { row, series in
            order.map { index, slot in
                let value = series.values.indices.contains(index) ? sanitizeValue(series.values[index]) : 0
                return SurfacePoint(x: width * Double(slot) / spaces, y: height * (1 - Double(row) / Double(rows.count - 1)), value: value)
            }
        }
        var triangles: [[SurfacePoint]] = []
        for (front, back) in zip(grid, grid.dropFirst()) {
            for column in front.indices.dropLast() {
                let corners = [front[column], front[column + 1], back[column + 1], back[column]]
                let middle = SurfacePoint(
                    x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[2].y) / 2,
                    value: corners.reduce(0) { $0 + $1.value / 4 }
                )
                for side in 0..<4 { triangles.append([corners[side], corners[(side + 1) % 4], middle]) }
            }
        }
        return bands.enumerated().compactMap { index, band in
            let name = "SurfaceBand_\(index)"
            if chart.look.isWireframe {
                let color: OfficeColor = if case .solid(let color) = band.fill { color } else { .scheme(.text1) }
                let pieces = triangles.compactMap { contour(through: $0, at: band.low) }
                return surfaceShape(pieces, in: plot, fill: .none, stroke: OfficeStrokeStyle(width: .pt(1), color: color), name: name)
            }
            // Values below the axis have the lowest color.
            let pieces = index == 0 ? triangles : triangles.compactMap { part(of: $0, above: band.low) }
            return surfaceShape(pieces, in: plot, fill: band.fill, stroke: nil, name: name)
        }
    }

    private static func part(of triangle: [SurfacePoint], above level: Double) -> [SurfacePoint]? {
        if triangle.allSatisfy({ $0.value >= level }) { return triangle }
        var result: [SurfacePoint] = []
        for (index, point) in triangle.enumerated() {
            let next = triangle[(index + 1) % triangle.count]
            if point.value >= level { result.append(point) }
            if (point.value >= level) != (next.value >= level) { result.append(point.mixed(with: next, at: level)) }
        }
        return result.count >= 3 ? result : nil
    }

    private static func contour(through triangle: [SurfacePoint], at level: Double) -> [SurfacePoint]? {
        let ends = triangle.indices.compactMap { index -> SurfacePoint? in
            let (point, next) = (triangle[index], triangle[(index + 1) % triangle.count])
            return (point.value >= level) != (next.value >= level) ? point.mixed(with: next, at: level) : nil
        }
        return ends.count == 2 ? ends : nil
    }

    private static func surfaceShape(
        _ pieces: [[SurfacePoint]], in plot: OfficeFrame, fill: OfficeFillStyle, stroke: OfficeStrokeStyle?, name: String
    ) -> PageElement? {
        guard !pieces.isEmpty else { return nil }
        func at(_ value: Double) -> GeometryCoordinate { .constant(Length.pt(value).emu) }
        var commands: [PathCommand] = []
        for piece in pieces {
            for (index, point) in piece.enumerated() {
                commands.append(index == 0 ? .moveTo(x: at(point.x), y: at(point.y)) : .lineTo(x: at(point.x), y: at(point.y)))
            }
            if stroke == nil { commands.append(.close) }
        }
        let path = CustomPath(
            width: plot.width.emu, height: plot.height.emu, fillMode: stroke == nil ? .norm : .none, isStroked: stroke != nil,
            commands: commands
        )
        return .shape(AutoShape(customGeometry: CustomGeometry(paths: [path]), frame: plot, fill: fill, stroke: stroke, name: name))
    }
}
