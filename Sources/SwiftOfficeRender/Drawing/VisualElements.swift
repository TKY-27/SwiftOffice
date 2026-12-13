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
        if depth == 0 {
            try validateGroupDepth(elements, maxDepth: SecurityLimits.standard.maxXMLDepth)
        }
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

    private static func validateGroupDepth(_ rootElements: [SlideElement], maxDepth: Int) throws {
        var stack: [([SlideElement], Int)] = [(rootElements, 0)]
        while let (current, depth) = stack.popLast() {
            if depth > maxDepth {
                throw OfficeExportError.sceneTooComplex
            }
            for element in current {
                switch element {
                case .group(let group):
                    stack.append((group.elements, depth + 1))
                case .preserved(let preserved) where !preserved.fallbackElements.isEmpty:
                    stack.append((preserved.fallbackElements, depth + 1))
                default:
                    break
                }
            }
        }
    }
}
