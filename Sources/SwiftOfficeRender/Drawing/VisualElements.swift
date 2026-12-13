import SwiftOfficeCore
import Foundation

internal enum VisualElements {
    // Bound sparse table/series expansion before allocating a rectangular grid.
    private static let maxGridEntries = 32_768

    static func expand(_ elements: [SlideElement], theme: Theme) throws -> [SlideElement] {
        var remaining = maxGridEntries
        return try expand(elements, theme: theme, remaining: &remaining, depth: 0)
    }

    private static func expand(
        _ elements: [SlideElement], theme: Theme, remaining: inout Int, depth: Int
    ) throws -> [SlideElement] {
        guard depth <= SecurityLimits.standard.maxXMLDepth else { throw OfficeExportError.sceneTooComplex }
        var result: [SlideElement] = []
        result.reserveCapacity(elements.count)

        for element in elements {
            switch element {
            case .table(let tableElement):
                result += try expandTable(tableElement, theme: theme, remaining: &remaining)
            case .chart(let chartElement):
                result += try expandChart(chartElement, theme: theme, remaining: &remaining)
            case .group(var group):
                group.elements = try expand(group.elements, theme: theme, remaining: &remaining, depth: depth + 1)
                result.append(.group(group))
            case .preserved(let preserved):
                if !preserved.fallbackElements.isEmpty {
                    result += try expand(preserved.fallbackElements, theme: theme, remaining: &remaining, depth: depth + 1)
                } else {
                    result.append(element)
                }
            case .textBox, .shape, .picture, .connector:
                result.append(element)
            }
        }
        return result
    }

    static func contrastingTextColor(on background: SlideColor, theme: Theme) -> SlideColor {
        guard let rgb = theme.resolveColor(background) else {
            return .white
        }
        return rgb.relativeLuminance < 0.38 ? .white : .hex("0F172A")
    }

    static func subtleGridColor(theme: Theme) -> SlideColor {
        theme.usesDarkMasterBackground
            ? .scheme(.tx1).withOpacity(20)
            : .scheme(.tx1).withOpacity(15)
    }

}

/// Normalized DrawingML pie and blockArc parameters, shared by both backends.
struct CircularSector {
    let start: Double
    let end: Double
    let inner: Double

    init(_ geometry: PresetGeometry, adjustments: [String: Int]) {
        let unit = Double.pi / 10_800_000
        start = Double(adjustments["adj1"] ?? 0) * unit
        let stop = Double(adjustments["adj2"] ?? 16_200_000) * unit
        let sweep = (stop - start).truncatingRemainder(dividingBy: 2 * .pi)
        end = start + (sweep > 0 ? sweep : sweep + 2 * .pi)
        inner = geometry.ooxmlName == "pie" ? 0 : 1 - Double(min(50_000, max(0, adjustments["adj3"] ?? 25_000))) / 50_000
    }
}
