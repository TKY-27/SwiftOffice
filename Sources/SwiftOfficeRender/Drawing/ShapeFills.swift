import Foundation
import SwiftOfficeCore

extension OfficeFillStyle {
    /// The fill for one part of a shape with this size in points. A gradient along an outline becomes a picture, so that all
    /// formats draw the same.
    func adjusted(for part: ResolvedSubpath, width: Double, height: Double, theme: Theme) -> OfficeFillStyle {
        guard part.fillMode != .none, case .pathGradient(_, .shape, _, _) = self else { return adjusted(for: part.fillMode) }
        let outline = SoftwarePagePainter.buildCanvasPath(from: part.operations, offsetX: 0, offsetY: 0)
        return patternPicture(width: width, height: height, outline: outline, theme: theme)
    }

    /// The fill for one side of a solid shape, such as the top of a cube.
    private func adjusted(for mode: PathFillMode) -> OfficeFillStyle {
        guard mode != .none else { return .none }
        guard case .solid(let base) = self else { return self }
        return switch mode {
        case .none, .norm: self
        case .lighten: .solid(.modified(base, [.luminanceModulation(60), .luminanceOffset(40)]))
        case .lightenLess: .solid(.modified(base, [.luminanceModulation(80), .luminanceOffset(20)]))
        case .darken: .solid(.modified(base, [.luminanceModulation(60)]))
        case .darkenLess: .solid(.modified(base, [.luminanceModulation(80)]))
        }
    }

    /// A percentage as a share from 0 to 1. A picture without a number for it is opaque.
    static func share(_ percent: Double) -> Double { percent.isNaN ? 1 : min(max(percent / 100, 0), 1) }

    /// A pattern or a gradient along a path as a picture for an area of this size in points, so that all formats draw the same.
    /// Other fills stay. Without an `outline`, the gradient follows the area.
    func patternPicture(width: Double, height: Double, outline: CanvasPath? = nil, theme: Theme) -> OfficeFillStyle {
        if case .pathGradient(let stops, _, let x, let y) = self {
            let center = CanvasPoint(x: width * min(max(x, 0), 1), y: height * min(max(y, 0), 1))
            return Self.gradientPicture(stops, width: width, height: height, center: center, outline: outline, theme: theme)
        }
        guard case .pattern(let name, let front, let back) = self else { return self }
        // One dot is one pixel of a screen with 96 dpi. A huge area gets larger dots.
        let dot = max(0.75, (width * height / 1_000_000).squareRoot())
        guard width > 0, height > 0, dot.isFinite else { return .none }
        let (columns, rows) = (Int((width / dot).rounded(.up)), Int((height / dot).rounded(.up)))
        // Several pixels for a dot keep small patterns sharp when a page is magnified.
        let scale = min(max(Int((1_000_000 / Double(columns * rows)).squareRoot()), 1), 4)
        let colors = [back, front].map { color -> [UInt8] in
            let value = theme.resolveRGBA(color)
            return [value.red, value.green, value.blue, value.alpha].map { UInt8(clampedInt(($0 * 255).rounded(), min: 0, max: 255)) }
        }
        let tile = Self.tiles[name] ?? Self.tiles["pct50"] ?? 0
        var pixels: [UInt8] = []
        pixels.reserveCapacity(columns * rows * scale * scale * 4)
        for row in 0..<rows * scale {
            let line = UInt8(truncatingIfNeeded: tile >> UInt64(56 - row / scale % 8 * 8))
            for column in 0..<columns * scale {
                pixels += colors[Int(line >> UInt8(7 - column / scale % 8)) & 1]
            }
        }
        guard let data = try? PNGCodec.encodeRGBA(width: columns * scale, height: rows * scale, rgba: pixels) else { return .none }
        return .picture(ImageAsset(data: data, formatHint: .png), crop: ImageCrop(
            trailingPercent: (1 - width / dot / Double(columns)) * 100, bottomPercent: (1 - height / dot / Double(rows)) * 100
        ))
    }

    /// A color depends on how far its dot stands between the center and the edge in the same direction.
    private static func gradientPicture(
        _ stops: [GradientStop], width: Double, height: Double, center: CanvasPoint, outline: CanvasPath?, theme: Theme
    ) -> OfficeFillStyle {
        guard width > 0, height > 0, width.isFinite, height.isFinite, !stops.isEmpty else { return .none }
        var frame = CanvasPath()
        frame.addRect(CanvasRect(x: 0, y: 0, width: width, height: height))
        let own = outline.map { reach(of: $0, from: center) } ?? []
        let edges = own.contains { $0 > 0 } ? own : reach(of: frame, from: center)
        let colors = SoftwareCanvas.buildGradientLUT(stops: stops.map { stop in
            let value = theme.resolveRGBA(stop.color)
            let bytes = [value.red, value.green, value.blue, value.alpha].map { UInt8(clampedInt(($0 * 255).rounded(), min: 0, max: 255)) }
            return CanvasGradientStop(position: stop.position, color: CanvasRGBA(r: bytes[0], g: bytes[1], b: bytes[2], a: bytes[3]))
        }, globalOpacity: 1)
        // Colors change so slowly that more dots show no difference.
        let (columns, rows) = (clampedInt(width, min: 16, max: 384), clampedInt(height, min: 16, max: 384))
        var pixels: [UInt8] = []
        pixels.reserveCapacity(columns * rows * 4)
        for row in 0..<rows {
            let y = (Double(row) + 0.5) / Double(rows) * height - center.y
            for column in 0..<columns {
                let x = (Double(column) + 0.5) / Double(columns) * width - center.x
                let edge = edges[directionIndex(x: x, y: y)], share = edge > 0 ? min(1, hypot(x, y) / edge) : 1
                let color = colors[Int((share * 255).rounded())]
                pixels += [color.r, color.g, color.b, color.a]
            }
        }
        guard let data = try? PNGCodec.encodeRGBA(width: columns, height: rows, rgba: pixels) else { return .none }
        return .picture(ImageAsset(data: data, formatHint: .png))
    }

    private static let directions = 1_440

    private static func directionIndex(x: Double, y: Double) -> Int {
        let turn = atan2(y, x) / (2 * .pi)
        return clampedInt((turn < 0 ? turn + 1 : turn) * Double(directions), min: 0, max: directions - 1)
    }

    /// The distance from a point to the farthest edge of a shape in each direction, or 0 where there is none.
    private static func reach(of path: CanvasPath, from center: CanvasPoint) -> [Double] {
        var result = [Double](repeating: 0, count: directions)
        let lines = CanvasPathFlattener.flatten(path: path, transform: .identity, forceClose: true)
        // shortcut: an outline with more corners takes its frame, because each corner costs a pass over all directions.
        guard lines.reduce(0, { $0 + $1.count }) <= 5_000 else { return result }
        let rays = (0..<directions).map { index -> (x: Double, y: Double) in
            let angle = (Double(index) + 0.5) / Double(directions) * 2 * .pi
            return (cos(angle), sin(angle))
        }
        for line in lines {
            for (start, end) in zip(line, line.dropFirst() + line.prefix(1)) {
                let (ax, ay) = (start.x - center.x, start.y - center.y), (dx, dy) = (end.x - start.x, end.y - start.y)
                for (index, ray) in rays.enumerated() {
                    let across = ray.x * dy - ray.y * dx
                    guard abs(across) > 1e-12 else { continue }
                    let distance = (ax * dy - ay * dx) / across, share = (ax * ray.y - ay * ray.x) / across
                    if distance > result[index], (-1e-9...1 + 1e-9).contains(share) { result[index] = distance }
                }
            }
        }
        return result
    }

    /// Eight rows of eight dots for each preset, from top left, measured in PowerPoint for Mac 16.
    ///
    /// shortcut: PowerPoint starts the tiles at the corner of the slide and smooths the three plain diagonals; here they
    /// start at the shape and have hard edges.
    private static let tiles: [String: UInt64] = [
        "cross": 0xFF80_8080_8080_8080, "dashDnDiag": 0x0000_8844_2211_0000, "dashHorz": 0xF000_0000_0F00_0000,
        "dashUpDiag": 0x0000_1122_4488_0000, "dashVert": 0x8080_8080_0808_0808, "diagBrick": 0x0102_0408_1824_4281,
        "diagCross": 0x8142_2418_1824_4281, "divot": 0x0010_0810_0080_0180, "dkDnDiag": 0xCC66_3399_CC66_3399,
        "dkHorz": 0xFFFF_0000_FFFF_0000, "dkUpDiag": 0x3366_CC99_3366_CC99, "dkVert": 0xCCCC_CCCC_CCCC_CCCC,
        "dnDiag": 0x8040_2010_0804_0201, "dotDmnd": 0x8000_2200_0800_2200, "dotGrid": 0xAA00_8000_8000_8000,
        "horz": 0xFF00_0000_0000_0000, "horzBrick": 0xFF80_8080_FF08_0808, "lgCheck": 0xF0F0_F0F0_0F0F_0F0F,
        "lgConfetti": 0xB130_031B_D8C0_0C8D, "lgGrid": 0xFF80_8080_8080_8080, "ltDnDiag": 0x8844_2211_8844_2211,
        "ltHorz": 0xFF00_0000_FF00_0000, "ltUpDiag": 0x1122_4488_1122_4488, "ltVert": 0x8888_8888_8888_8888,
        "narHorz": 0xFF00_FF00_FF00_FF00, "narVert": 0x5555_5555_5555_5555, "openDmnd": 0x8244_2810_2844_8201,
        "pct10": 0x8000_0800_8000_0800, "pct20": 0x8800_2200_8800_2200, "pct25": 0x8822_8822_8822_8822,
        "pct30": 0xAA44_AA11_AA44_AA11, "pct40": 0xAA55_AA51_AA55_AA15, "pct5": 0x8000_0000_0800_0000,
        "pct50": 0xAA55_AA55_AA55_AA55, "pct60": 0xEE55_BB55_EE55_BB55, "pct70": 0x77DD_77DD_77DD_77DD,
        "pct75": 0x77FF_DDFF_77FF_DDFF, "pct80": 0xEFFF_FEFF_EFFF_FEFF, "pct90": 0xFFFF_FFF7_FFFF_FF7F,
        "plaid": 0xAA55_AA55_F0F0_F0F0, "shingle": 0x0384_4830_0C02_0101, "smCheck": 0x9966_6699_9966_6699,
        "smConfetti": 0x8008_4002_1001_2004, "smGrid": 0xFF88_8888_FF88_8888, "solidDmnd": 0x1038_7CFE_7C38_1000,
        "sphere": 0x7789_8F8F_7798_F8F8, "trellis": 0xFF66_FF99_FF66_FF99, "upDiag": 0x0102_0408_1020_4080,
        "vert": 0x8080_8080_8080_8080, "wave": 0x0018_25C0_0018_25C0, "wdDnDiag": 0xC1E0_7038_1C0E_0783,
        "wdUpDiag": 0x8307_0E1C_3870_E0C1, "weave": 0x8854_2245_8814_2251, "zigZag": 0x8142_2418_8142_2418
    ]
}
