import Foundation
import SwiftOfficeCore

// Bars, lines and markers as all kinds of charts share them.

extension VisualElements {
    /// Where the bars of a category stand, from the middle of its slot.
    struct BarPlaces {
        let breadth: Double
        private let step: Double
        private let whole: Double

        init(_ look: ChartLook.Bars, count: Int, slot: Double, usualOverlap: Double) {
            let others = Double(max(1, count) - 1), apart = 1 - (look.overlap ?? usualOverlap)
            breadth = slot / (1 + others * apart + look.gap)
            (step, whole) = (breadth * apart, breadth * (1 + others * apart))
        }

        func start(of place: Int) -> Double { Double(place) * step - whole / 2 }
    }

    static func marker(of series: ChartSeries, at index: Int, kind: ChartKind) -> ChartMarker {
        series.looks.marker ?? .usual(for: kind)
    }

    /// `nil` for a series that is only markers.
    static func lineStroke(of series: ChartSeries, at index: Int, kind: ChartKind) -> OfficeStrokeStyle? {
        if kind == .scatter, series.looks.marker == nil { return nil }
        return series.looks.line(
            color: series.color, automatic: automaticColor(of: series, at: index), width: kind.isXY ? 2 : 2.25
        )
    }

    /// The line through some points, cut off at the edges of the plot. `name` gets the number of the point where a piece starts.
    static func lineElements(
        through points: [OfficePoint], of series: ChartSeries, at index: Int, kind: ChartKind, in plot: OfficeFrame,
        name: (Int) -> String
    ) -> [PageElement] {
        guard let stroke = lineStroke(of: series, at: index, kind: kind) else { return [] }
        return points.indices.dropLast().flatMap { start -> [PageElement] in
            // More points than this stand so close that a curve looks like straight lines.
            let curve = series.looks.isSmooth && points.count <= 300
                ? smooth(points, from: start) : [points[start], points[start + 1]]
            return zip(curve, curve.dropFirst()).compactMap { from, to in
                clipped(from: from, to: to, in: plot).map {
                    .connector(Connector(from: $0, to: $1, geometry: "line", stroke: stroke, name: name(start)))
                }
            }
        }
    }

    /// A Catmull-Rom curve between two neighbours, as Office draws smoothed lines.
    private static func smooth(_ points: [OfficePoint], from start: Int) -> [OfficePoint] {
        func at(_ index: Int) -> (x: Double, y: Double) {
            let point = points[min(max(index, 0), points.count - 1)]
            return (point.x.points, point.y.points)
        }
        let (before, first, last, after) = (at(start - 1), at(start), at(start + 1), at(start + 2))
        let handles = (
            (x: first.x + (last.x - before.x) / 6, y: first.y + (last.y - before.y) / 6),
            (x: last.x - (after.x - first.x) / 6, y: last.y - (after.y - first.y) / 6)
        )
        return (0...8).map { index in
            let share = Double(index) / 8, rest = 1 - share
            let weights = (rest * rest * rest, 3 * rest * rest * share, 3 * rest * share * share, share * share * share)
            return OfficePoint(
                x: .pt(weights.0 * first.x + weights.1 * handles.0.x + weights.2 * handles.1.x + weights.3 * last.x),
                y: .pt(weights.0 * first.y + weights.1 * handles.0.y + weights.2 * handles.1.y + weights.3 * last.y)
            )
        }
    }

    static func markers(of series: ChartSeries, at index: Int, kind: ChartKind, on point: OfficePoint, name: String) -> [PageElement] {
        let marker = marker(of: series, at: index, kind: kind)
        return markerElements(
            marker.symbol(forSeries: index), size: marker.size,
            color: marker.color ?? series.color ?? automaticColor(of: series, at: index), at: point, name: name
        )
    }

    static func markerElements(_ symbol: String, size: Double, color: OfficeColor, at point: OfficePoint, name: String) -> [PageElement] {
        let (x, y, half) = (point.x.points, point.y.points, size / 2)
        func shape(_ geometry: PresetGeometry, width: Double = 1, height: Double = 1) -> [PageElement] {
            let frame = OfficeFrame.pt(x: x - half * width, y: y - half * height, width: size * width, height: size * height)
            return [.shape(AutoShape(geometry, frame: frame, fill: .solid(color), name: name))]
        }
        func strokes(_ ends: [(Double, Double)]) -> [PageElement] {
            ends.map { dx, dy in
                .connector(Connector(
                    from: OfficePoint(x: .pt(x - half * dx), y: .pt(y - half * dy)),
                    to: OfficePoint(x: .pt(x + half * dx), y: .pt(y + half * dy)),
                    geometry: "line", stroke: OfficeStrokeStyle(width: .pt(0.75), color: color), name: name
                ))
            }
        }
        return switch symbol {
        case "none": []
        case "square": shape(.rectangle)
        case "diamond": shape("diamond")
        case "triangle": shape("triangle")
        case "x": strokes([(1, 1), (1, -1)])
        case "star": strokes([(1, 1), (1, -1), (0, 1)])
        case "plus": strokes([(1, 0), (0, 1)])
        case "dash": shape(.rectangle, height: 0.3)
        case "dot": shape(.rectangle, width: 0.5, height: 0.3)
        default: shape(.ellipse)
        }
    }

    /// The point, or the nearest one at the edge of the plot. Office shows the labels of what is beyond the limits there.
    static func held(_ point: OfficePoint, in plot: OfficeFrame) -> OfficePoint {
        OfficePoint(x: min(max(point.x, plot.x), plot.maxX), y: min(max(point.y, plot.y), plot.maxY))
    }
}
