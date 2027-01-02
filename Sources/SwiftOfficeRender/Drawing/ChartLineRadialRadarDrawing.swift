import SwiftOfficeCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(CRT)
import CRT
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#endif

// MARK: - Line and Area Charts

extension VisualElements {
    static func renderSingleLineOrAreaSeries(
        _ item: PlottedSeries, chart: OfficeChart, categories: CategoryAxis, activeScale: AxisScale, activeBaseVal: Double,
        plotRect: OfficeFrame, midCategory: Bool, hasBars: Bool, horizontal: Bool, dataLabelFontSize: Double, into layers: inout ChartLayers
    ) {
        guard !item.values.isEmpty else { return }
        let sIdx = item.index, series = chart.series[sIdx]
        let kind = series.seriesKind ?? chart.kind
        let isArea = kind.isArea
        let lineName = hasBars ? "ComboLine" : "LineSeg"
        let markerName = hasBars ? "ComboMarker" : "Marker"
        let labelName = hasBars && !isArea ? "ComboLabel" : "DataLabel"

        func point(_ value: Double, at place: Int) -> OfficePoint {
            let fraction: Double
            if midCategory && categories.places > 1 {
                fraction = Double(place) / Double(categories.places - 1)
            } else {
                fraction = (Double(place) + 0.5) / Double(categories.places)
            }
            let coordinate = openPlotValue(value, scale: activeScale, plotRect: plotRect, isHorizontal: horizontal)
            return horizontal
                ? OfficePoint(x: coordinate, y: plotRect.y + plotRect.height * fraction)
                : OfficePoint(x: plotRect.x + plotRect.width * fraction, y: coordinate)
        }
        var points: [Int: (pt: OfficePoint, base: OfficePoint)] = [:]
        for index in item.values.indices {
            guard let place = categories.slot(of: index, isHorizontal: horizontal) else { continue }
            let base = kind.isStacked ? item.bases[index] : activeBaseVal
            points[index] = (point(item.values[index], at: place), point(base, at: place))
        }
        let lines = lines(
            through: categories.order.filter { points[$0] != nil }, of: series, in: chart, kind: kind
        )
        let paint = paint(at: -1, of: series, automatic: sIdx)
        for line in lines where !line.isEmpty {
            let upper = line.compactMap { points[$0]?.pt }, lower = line.compactMap { points[$0]?.base }
            if isArea {
                layers.areas += areaShape(
                    upper: upper, lower: lower, plotRect: plotRect, horizontal: horizontal, paint: paint, name: "Area_\(sIdx)_\(line[0])"
                )
            } else {
                layers.lines += lineElements(
                    through: upper, of: series, at: sIdx, kind: kind, in: plotRect, name: { "\(lineName)_\(sIdx)_\(line[$0])" }
                )
            }
        }

        for index in lines.joined() {
            guard let (pt, base) = points[index] else { continue }
            if !isArea, activeScale.shows(item.values[index]) {
                layers.markers += markers(of: series, at: sIdx, kind: kind, on: pt, name: "\(markerName)_\(sIdx)_\(index)")
            }
            guard let look = chart.labelLook(of: series, at: index) else { continue }
            // The label of an area stands in the middle of it.
            let label = pointLabel(
                look, of: LabelledPoint(index: index, value: series.values[index]),
                at: held(isArea ? OfficePoint(x: (pt.x + base.x) / 2, y: (pt.y + base.y) / 2) : pt, in: plotRect),
                gap: marker(of: series, at: sIdx, kind: kind).size / 2 + 1, usual: isArea ? "ctr" : "r",
                in: series, chart: chart, fontSize: dataLabelFontSize, name: "\(labelName)_\(sIdx)_\(index)"
            )
            if let label { layers.labels.append(label) }
        }
    }

    /// The area between a line and the one below it, or the axis, cut off at the edges of the plot.
    private static func areaShape(
        upper: [OfficePoint], lower: [OfficePoint], plotRect: OfficeFrame, horizontal: Bool, paint: PointPaint, name: String
    ) -> [PageElement] {
        var (upper, lower) = (upper, lower)
        if upper.count == 1 {
            // One point alone is a narrow strip.
            let half = Length.pt(min(7.0, (horizontal ? plotRect.height : plotRect.width).points * 0.06))
            func strip(_ point: OfficePoint) -> [OfficePoint] {
                if horizontal { return [OfficePoint(x: point.x, y: point.y - half), OfficePoint(x: point.x, y: point.y + half)] }
                return [OfficePoint(x: point.x - half, y: point.y), OfficePoint(x: point.x + half, y: point.y)]
            }
            (upper, lower) = (strip(upper[0]), strip(lower[0]))
        }
        let outline = clamped(upper, to: plotRect) + clamped(lower, to: plotRect).reversed()
        return makePolygonShape(points: outline, fill: paint.fill, stroke: paint.line, name: name).map { [$0] } ?? []
    }

    static func makePolygonShape(
        points: [OfficePoint],
        fill: OfficeFillStyle,
        stroke: OfficeStrokeStyle?,
        name: String
    ) -> PageElement? {
        guard points.count >= 3 else { return nil }
        var (minX, minY, maxX, maxY) = (Int64.max, Int64.max, Int64.min, Int64.min)
        for pt in points {
            minX = min(minX, pt.x.emu); minY = min(minY, pt.y.emu)
            maxX = max(maxX, pt.x.emu); maxY = max(maxY, pt.y.emu)
        }
        let (w, h) = (max(12_700, maxX - minX), max(12_700, maxY - minY))
        var cmds: [PathCommand] = []
        cmds.reserveCapacity(points.count + 1)
        for (idx, pt) in points.enumerated() {
            let (lx, ly) = (GeometryCoordinate.constant(pt.x.emu - minX), GeometryCoordinate.constant(pt.y.emu - minY))
            cmds.append(idx == 0 ? .moveTo(x: lx, y: ly) : .lineTo(x: lx, y: ly))
        }
        cmds.append(.close)
        let custom = CustomGeometry(paths: [
            CustomPath(width: w, height: h, fillMode: .norm, isStroked: stroke != nil, commands: cmds)
        ])
        return .shape(AutoShape(
            customGeometry: custom,
            frame: OfficeFrame(x: .emu(minX), y: .emu(minY), width: .emu(w), height: .emu(h)),
            fill: fill, stroke: stroke, name: name
        ))
    }
}

// MARK: - Pie, Doughnut and Radar Charts

extension VisualElements {
    private struct RadialSliceLabelSpec {
        let value: Double
        let fraction: Double
        let midDeg: Double
        let sweepDeg: Double
        let shift: OfficePoint
        let idx: Int
    }

    static func expandRadialChart(
        chart: OfficeChart,
        isDoughnut: Bool,
        in bounds: OfficeFrame,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let rings = chart.series.prefix(isDoughnut ? chart.series.count : 1)
        guard !rings.isEmpty else { return [] }
        let hasLabels = rings.contains { series in
            series.values.indices.contains { chart.labelLook(of: series, at: $0) != nil }
        }
        let paints = rings.map { series in series.values.indices.map { paint(at: $0, of: series, automatic: $0) } }
        let explosion = paints.lazy.joined().map(\.explosion).max() ?? 0
        let radius = min(bounds.width, bounds.height) * (hasLabels ? 0.78 : 0.88) / 2 / (1 + explosion)
        guard radius > .pt(2) else { return [] }
        let hole = isDoughnut ? radius * (Double(chart.look.holeSize) / 100) : .zero
        var elements: [PageElement] = [], labels: [PageElement] = []
        var inner = hole
        for index in rings.indices {
            let outer = hole + (radius - hole) * (Double(index + 1) / Double(rings.count))
            appendRing(
                index, chart: chart, paints: paints[index], inner: inner, radius: outer, in: bounds,
                dataLabelFontSize: dataLabelFontSize, theme: theme, shapes: &elements, labels: &labels
            )
            inner = outer
        }
        return elements + labels
    }

    private static func appendRing(
        _ ring: Int, chart: OfficeChart, paints: [PointPaint], inner: Length, radius: Length, in bounds: OfficeFrame,
        dataLabelFontSize: Double, theme: Theme, shapes: inout [PageElement], labels: inout [PageElement]
    ) {
        let series = chart.series[ring], isDoughnut = chart.kind == .doughnut
        let rawValues = series.values.map(sanitizeValue)
        let rawMagnitudes = rawValues.map(abs)
        let maxMag = rawMagnitudes.max() ?? 0.0
        let magnitudes = maxMag > 0 ? rawMagnitudes.map { $0 / maxMag } : rawMagnitudes
        let total = magnitudes.reduce(0.0, +)

        let (cx, cy) = (bounds.midX, bounds.midY)
        if total <= 1e-12 {
            for edge in [radius, inner] where edge > .zero {
                shapes.append(.shape(AutoShape(
                    .ellipse, frame: OfficeFrame(x: cx - edge, y: cy - edge, width: edge * 2, height: edge * 2),
                    fill: .none, stroke: OfficeStrokeStyle(width: .pt(1), color: subtleGridColor(theme: theme)),
                    name: edge == radius ? "EmptyPieRing" : "EmptyDoughnutHole"
                )))
            }
            return
        }

        let thickness = Int((50_000 * (radius - inner).points / radius.points).rounded())
        var labelSpecs: [RadialSliceLabelSpec] = []
        let frame = OfficeFrame(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
        var angle = 0.0
        for (index, magnitude) in magnitudes.enumerated() where magnitude > 0 {
            let frac = magnitude / total
            let sweep = frac * 360
            let end = angle + sweep
            let paint = paints[index]
            let (middle, moved) = ((angle + end) / 2, radius * paint.explosion)
            let shift = OfficePoint(x: moved * sin(middle * .pi / 180), y: moved * -cos(middle * .pi / 180))
            let (startUnit, endUnit) = (Int(((angle - 90) * 60_000).rounded()), Int(((end - 90) * 60_000).rounded()))
            defer { angle = end }
            guard endUnit > startUnit else { continue }
            shapes.append(.shape(AutoShape(
                isDoughnut ? "blockArc" : "pie",
                frame: OfficeFrame(x: frame.x + shift.x, y: frame.y + shift.y, width: frame.width, height: frame.height),
                fill: paint.fill, stroke: paint.line,
                adjustments: ["adj1": startUnit, "adj2": endUnit, "adj3": thickness]
            )))
            labelSpecs.append(RadialSliceLabelSpec(
                value: rawValues[index],
                fraction: frac,
                midDeg: middle,
                sweepDeg: sweep,
                shift: shift,
                idx: index
            ))
        }

        for spec in labelSpecs {
            guard let look = chart.labelLook(of: series, at: spec.idx) else { continue }
            let own = labelText(
                look, of: LabelledPoint(index: spec.idx, value: spec.value, share: spec.fraction), in: series, chart: chart
            )
            guard !own.isEmpty else { continue }
            let size = look.fontSize.map(chart.look.points) ?? dataLabelFontSize
            let text = wrapped(own, to: max(50, bounds.width.points * 0.22), fontSize: size)
            let (lblW, lblH) = labelSize(text, fontSize: size), rad = spec.midDeg * .pi / 180
            // How far a label reaches in the direction of its slice.
            let reach = abs(sin(rad)) * lblW / 2 + abs(cos(rad)) * lblH / 2
            // How wide a slice is where a label stands in it.
            let middle = max(0, radius.points - reach), width = 2 * middle * sin(min(180, spec.sweepDeg) / 2 * .pi / 180)
            let fits = spec.sweepDeg >= 20 && min(lblW, lblH) <= width && max(lblW, lblH) <= max(width, middle * 1.2)
            let distPt = switch look.position {
            case _ where isDoughnut: (radius.points + inner.points) / 2
            case "ctr": radius.points * 0.5
            case "inEnd": radius.points - reach
            case "outEnd": radius.points + reach + 2
            default: fits ? radius.points - reach - radius.points * 0.03 : radius.points + reach + 2
            }
            let (lx, ly) = ((cx + spec.shift.x).points + distPt * sin(rad), (cy + spec.shift.y).points - distPt * cos(rad))
            let left = clampDouble(lx - lblW / 2, min: bounds.x.points, max: max(bounds.x.points, bounds.maxX.points - lblW))
            let name = ring == 0 ? "PieLabel_\(spec.idx)" : "PieLabel_\(ring)_\(spec.idx)"
            labels.append(makeLabel(
                text, frame: OfficeFrame.pt(x: left, y: ly - lblH / 2.0, width: lblW, height: lblH),
                fontSize: size, bold: look.isBold, color: look.color ?? .scheme(.text1),
                alignment: .center, wraps: false, role: .data, name: name
            ))
        }
    }

    static func expandRadarChart(
        chart: OfficeChart,
        categoryCount: Int,
        in bounds: OfficeFrame,
        axisFontSize: Double,
        dataLabelFontSize: Double,
        theme: Theme
    ) -> [PageElement] {
        let spokes = max(3, categoryCount)
        let maxVal = chart.series.lazy.flatMap(\.values).map(sanitizeValue).max() ?? 0
        let (cx, cy) = (bounds.midX.points, bounds.midY.points)
        let radius = max(8.0, min(bounds.width.points, bounds.height.points) * 0.36)
        let scale = computeAxisScale(
            minData: 0, maxData: max(maxVal, 1e-6), options: chart.valueAxisScale,
            // The numbers stand closer to each other than beside other charts.
            room: radius / axisFontSize, isPadded: false
        )

        func spokePoint(index: Int, fraction: Double) -> OfficePoint {
            let angle = -Double.pi / 2.0 + (2.0 * Double.pi * Double(index) / Double(spokes))
            return OfficePoint(x: .pt(cx + cos(angle) * radius * fraction), y: .pt(cy + sin(angle) * radius * fraction))
        }

        var elements: [PageElement] = []
        let gridStroke = chart.look.valueGrid ?? ChartLook.thinLine
        for (rIdx, tick) in scale.ticks.dropFirst().enumerated() {
            let f = clampDouble(scale.fraction(tick), min: 0, max: 1)
            for idx in 0..<spokes {
                elements.append(.connector(Connector(
                    from: spokePoint(index: idx, fraction: f), to: spokePoint(index: (idx + 1) % spokes, fraction: f),
                    geometry: "line", stroke: gridStroke, name: "RadarRing_\(rIdx)_\(idx)"
                )))
            }
        }

        let lblH = axisFontSize * 1.6
        for (index, tick) in scale.ticks.enumerated() where ![.none, .deleted].contains(chart.axes.valueLabels) {
            let y = spokePoint(index: 0, fraction: scale.fraction(tick)).y.points, width = bounds.width.points / 2
            elements.append(makeLabel(
                formatNumber(tick, format: chart.numberFormat, in: chart),
                frame: .pt(x: cx - width - 4, y: y - lblH / 2, width: width, height: lblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1), alignment: .trailing, wraps: false,
                role: .axis, name: "RadarTick_\(index)"
            ))
        }
        for idx in 0..<spokes {
            elements.append(.connector(Connector(
                from: OfficePoint(x: .pt(cx), y: .pt(cy)), to: spokePoint(index: idx, fraction: 1.0),
                geometry: "line", stroke: gridStroke, name: "RadarSpoke_\(idx)"
            )))
            let label = categoryName(at: idx, in: chart)
            let end = spokePoint(index: idx, fraction: 1)
            let lblW = estimateTextWidth(label, fontSize: axisFontSize) + 8.0
            // The name begins where its spoke ends.
            let (x, y) = (end.x.points + (end.x.points - cx) / radius * lblW / 2, end.y.points + (end.y.points - cy) / radius * lblH / 2)
            elements.append(makeLabel(
                label, frame: .pt(x: x - lblW / 2, y: y - lblH / 2, width: lblW, height: lblH),
                fontSize: axisFontSize, bold: false, color: .scheme(.text1), alignment: .center, wraps: false,
                role: .axis, name: "RadarCat_\(idx)"
            ))
        }

        for (sIdx, ser) in chart.series.enumerated() {
            let kind = ser.seriesKind ?? chart.kind, isFilled = kind == .radarFilled
            let paint = paint(at: -1, of: ser, automatic: sIdx)
            let stroke = isFilled ? paint.line : lineStroke(of: ser, at: sIdx, kind: kind)
            let pts: [OfficePoint] = (0..<spokes).map { idx in
                let raw = idx < ser.values.count ? max(0, sanitizeValue(ser.values[idx])) : 0
                return spokePoint(index: idx, fraction: clampDouble(scale.fraction(raw), min: 0, max: 1))
            }
            if isFilled, let poly = makePolygonShape(
                points: pts, fill: paint.fill, stroke: nil, name: "RadarFill_\(sIdx)"
            ) {
                elements.append(poly)
            }
            let blanks = chart.axes.blanks == .zero ? [] : ser.blankPoints
            let shown = (0..<spokes).filter { !blanks.contains($0) }
            for (place, idx) in shown.enumerated() {
                let next = shown[(place + 1) % shown.count]
                if chart.axes.blanks == .span || next == (idx + 1) % spokes {
                    elements += line(from: pts[idx], to: pts[next], stroke: stroke, name: "RadarEdge_\(sIdx)_\(idx)")
                }
                if !isFilled { elements += markers(of: ser, at: sIdx, kind: kind, on: pts[idx], name: "RadarPt_\(sIdx)_\(idx)") }
            }
            for idx in shown where idx < ser.values.count {
                guard let look = chart.labelLook(of: ser, at: idx), let label = pointLabel(
                    look, of: LabelledPoint(index: idx, value: ser.values[idx]), at: pts[idx], gap: 3, usual: "t", in: ser, chart: chart,
                    fontSize: dataLabelFontSize, name: "RadarLbl_\(sIdx)_\(idx)"
                ) else { continue }
                elements.append(label)
            }
        }
        return elements
    }
}
