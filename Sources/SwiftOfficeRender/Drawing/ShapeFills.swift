import Foundation
import SwiftOfficeCore

extension OfficeFillStyle {
    /// The fill for one side of a solid shape, such as the top of a cube.
    func adjusted(for mode: PathFillMode) -> OfficeFillStyle {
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

    /// A pattern as a picture for an area of this size in points, so that all formats draw the same. Other fills stay.
    func patternPicture(width: Double, height: Double, theme: Theme) -> OfficeFillStyle {
        guard case .pattern(let name, let front, let back) = self else { return self }
        // One dot is one pixel of a screen with 96 dpi. A huge area gets larger dots.
        let dot = max(0.75, (width * height / 1_000_000).squareRoot())
        guard width > 0, height > 0, dot.isFinite else { return .none }
        let (columns, rows) = (Int((width / dot).rounded(.up)), Int((height / dot).rounded(.up)))
        // Several pixels for a dot keep small patterns sharp when a page is magnified.
        let scale = min(max(Int((1_000_000 / Double(columns * rows)).squareRoot()), 1), 4)
        let colors = [back, front].map { color -> [UInt8] in
            let value = theme.resolveRGBA(color)
            return [value.red, value.green, value.blue, value.alpha].map { UInt8((min(max($0, 0), 1) * 255).rounded()) }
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

    /// Eight rows of eight dots for each preset, from top left. Spacing and width of the lines follow the description of
    /// `HatchStyle` by Microsoft, and the dots the shares in their names.
    ///
    /// shortcut: Office does not publish its tiles, so single dots can differ; measure them in PowerPoint if that matters.
    private static let tiles: [String: UInt64] = [
        "cross": 0xFF80_8080_8080_8080, "dashDnDiag": 0x0000_8844_2211_0000, "dashHorz": 0xF000_0000_0F00_0000,
        "dashUpDiag": 0x0000_1122_4488_0000, "dashVert": 0x8080_8080_0808_0808, "diagBrick": 0x0102_0408_1824_4281,
        "diagCross": 0x8041_2214_0814_2241, "divot": 0x0008_1008_0080_4080, "dkDnDiag": 0xCC66_3399_CC66_3399,
        "dkHorz": 0xFFFF_0000_FFFF_0000, "dkUpDiag": 0x3366_CC99_3366_CC99, "dkVert": 0xCCCC_CCCC_CCCC_CCCC,
        "dnDiag": 0x8040_2010_0804_0201, "dotDmnd": 0x8000_2200_0800_2200, "dotGrid": 0xAA00_8000_8000_8000,
        "horz": 0xFF00_0000_0000_0000, "horzBrick": 0xFF80_8080_FF08_0808, "lgCheck": 0xF0F0_F0F0_0F0F_0F0F,
        "lgConfetti": 0x0CCC_C003_3330_0606, "lgGrid": 0xFF80_8080_8080_8080, "ltDnDiag": 0x8844_2211_8844_2211,
        "ltHorz": 0xFF00_0000_FF00_0000, "ltUpDiag": 0x1122_4488_1122_4488, "ltVert": 0x8888_8888_8888_8888,
        "narHorz": 0xFF00_FF00_FF00_FF00, "narVert": 0xAAAA_AAAA_AAAA_AAAA, "openDmnd": 0x8041_2214_0814_2241,
        "pct10": 0x8000_0800_8000_0800, "pct20": 0x8800_2200_8800_2200, "pct25": 0x8822_8822_8822_8822,
        "pct30": 0xAA44_AA11_AA44_AA11, "pct40": 0xAA55_AA15_AA55_AA51, "pct5": 0x8000_0000_0800_0000,
        "pct50": 0xAA55_AA55_AA55_AA55, "pct60": 0xEE55_BB55_EE55_BB55, "pct70": 0x77DD_77DD_77DD_77DD,
        "pct75": 0x77FF_DDFF_77FF_DDFF, "pct80": 0x7FFF_F7FF_7FFF_F7FF, "pct90": 0x7FFF_FFFF_F7FF_FFFF,
        "plaid": 0xAA55_AA55_F0F0_F0F0, "shingle": 0x8142_2418_0804_0201, "smCheck": 0xCCCC_3333_CCCC_3333,
        "smConfetti": 0x2002_8008_0140_0410, "smGrid": 0xFF88_8888_FF88_8888, "solidDmnd": 0x1038_7CFE_7C38_1000,
        "sphere": 0x60B0_F060_060B_0F06, "trellis": 0xFF66_FF99_FF66_FF99, "upDiag": 0x0102_0408_1020_4080,
        "vert": 0x8080_8080_8080_8080, "wave": 0x6092_0C00_6092_0C00, "wdDnDiag": 0xC1E0_7038_1C0E_0783,
        "wdUpDiag": 0x8307_0E1C_3870_E0C1, "weave": 0x8142_2418_1824_4281, "zigZag": 0x8142_2418_8142_2418
    ]
}
