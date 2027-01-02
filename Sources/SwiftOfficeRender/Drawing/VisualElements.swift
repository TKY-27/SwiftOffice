import SwiftOfficeCore
import Foundation

private extension ImageAsset {
    /// The picture in shades of gray. One that cannot be read stays as it is.
    func withoutColors() -> ImageAsset {
        guard let picture = decodedForRendering() else { return self }
        var pixels = picture.rgba
        for start in stride(from: 0, to: pixels.count - 3, by: 4) {
            let light = Int(pixels[start]) * 299 + Int(pixels[start + 1]) * 587 + Int(pixels[start + 2]) * 114
            let gray = UInt8((light + 500) / 1_000)
            (pixels[start], pixels[start + 1], pixels[start + 2]) = (gray, gray, gray)
        }
        let encoded = try? PNGCodec.encodeRGBA(
            width: picture.width, height: picture.height, rgba: pixels, dpiX: picture.dpiX, dpiY: picture.dpiY
        )
        return encoded.map { ImageAsset(data: $0, formatHint: .png) } ?? self
    }
}

internal enum VisualElements {
    // Bound sparse table/series expansion before allocating a rectangular grid.
    private static let maxGridEntries = 32_768

    static func expand(_ elements: [PageElement], theme: Theme) throws -> [PageElement] {
        var remaining = maxGridEntries
        return try expand(elements, theme: theme, remaining: &remaining, depth: 0)
    }

    private static func expand(
        _ elements: [PageElement], theme: Theme, remaining: inout Int, depth: Int
    ) throws -> [PageElement] {
        if depth == 0 {
            try validateGroupDepth(elements, maxDepth: SecurityLimits.standard.maxXMLDepth)
        }
        guard depth <= SecurityLimits.standard.maxXMLDepth else { throw OfficeError.sceneTooComplex }
        var result: [PageElement] = []
        result.reserveCapacity(elements.count)

        for element in elements {
            switch element {
            case .table(let tableElement):
                let parts = try expandTable(tableElement, theme: theme, remaining: &remaining)
                let table = SemanticNode(.table(tableElement.table.semantics), id: remaining, isLocal: true)
                // Fills and lines stay without a path, so they are decoration.
                result += parts.map { $0.semantics.isEmpty ? $0 : $0.enclosed(in: element.semantics + [table]) }
            case .chart(let chartElement):
                let parts = try expandChart(chartElement, theme: theme, remaining: &remaining)
                let altText = [chartElement.altText, chartElement.chart.title, chartElement.name].compactMap { $0 }.first { !$0.isEmpty }
                // Every chart takes something of `remaining`, which makes it an ID.
                let figure = SemanticNode(.figure(altText: altText ?? "Chart"), id: remaining, isLocal: true)
                result += parts.map { $0.enclosed(in: element.semantics + [figure]) }
            case .group(var group):
                group.elements = try expand(group.elements, theme: theme, remaining: &remaining, depth: depth + 1)
                result.append(.group(group))
            case .preserved(let preserved):
                if !preserved.fallbackElements.isEmpty {
                    let parts = try expand(preserved.fallbackElements, theme: theme, remaining: &remaining, depth: depth + 1)
                    result += element.semantics.isEmpty ? parts : parts.map { $0.enclosed(in: element.semantics) }
                } else if let outline = preserved.frame.flatMap({ preserved.smartArt?.outline(in: $0) }) {
                    result.append(element.semantics.isEmpty ? outline : outline.enclosed(in: element.semantics))
                } else {
                    result.append(element)
                }
            case .picture(var picture) where picture.isGrayscale:
                picture.image = picture.image.withoutColors()
                result.append(.picture(picture))
            case .textBox, .shape, .picture, .connector:
                result.append(element)
            }
        }
        return result
    }

    static func contrastingTextColor(on background: OfficeColor, theme: Theme) -> OfficeColor {
        guard let rgb = theme.resolveColor(background) else {
            return .white
        }
        return rgb.relativeLuminance < 0.38 ? .white : .hex("0F172A")
    }

    static func subtleGridColor(theme: Theme) -> OfficeColor {
        theme.usesDarkMasterBackground
            ? .scheme(.text1).withOpacity(20)
            : .scheme(.text1).withOpacity(15)
    }

    private static func validateGroupDepth(_ rootElements: [PageElement], maxDepth: Int) throws {
        var stack: [([PageElement], Int)] = [(rootElements, 0)]
        while let (current, depth) = stack.popLast() {
            if depth > maxDepth {
                throw OfficeError.sceneTooComplex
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
