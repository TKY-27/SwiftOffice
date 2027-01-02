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
import SwiftOfficeCore

package struct RGBColor: Hashable, Sendable {
    package var r: Double // 0.0 ... 1.0
    package var g: Double // 0.0 ... 1.0
    package var b: Double // 0.0 ... 1.0
    package var alpha: Double = 1.0

    package init(r: Double, g: Double, b: Double, alpha: Double = 1.0) {
        (self.r, self.g, self.b, self.alpha) = (r, g, b, alpha)
    }

    package func composited(over bg: RGBColor) -> RGBColor {
        let a = min(max(alpha, 0), 1)
        return RGBColor(
            r: r * a + bg.r * (1.0 - a),
            g: g * a + bg.g * (1.0 - a),
            b: b * a + bg.b * (1.0 - a),
            alpha: 1.0
        )
    }

    package var relativeLuminance: Double {
        0.2126 * Self.light(r) + 0.7152 * Self.light(g) + 0.0722 * Self.light(b)
    }

    private static func light(_ stored: Double) -> Double {
        let clamped = min(max(stored, 0), 1)
        return clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
    }

    fileprivate func with(alpha: Double) -> RGBColor {
        RGBColor(r: r, g: g, b: b, alpha: Self.unit(alpha))
    }

    /// From 0 to 1, also for what huge factors leave: `min` and `max` let NaN through.
    private static func unit(_ value: Double) -> Double { value.isNaN ? 0 : min(max(value, 0), 1) }

    static func sRGB(fromLinear value: Double) -> Double {
        let light = unit(value)
        return light <= 0.003_130_8 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055
    }

    fileprivate func inLinearLight(_ change: (Double) -> Double) -> RGBColor {
        func changed(_ stored: Double) -> Double { Self.sRGB(fromLinear: change(Self.light(stored))) }
        return RGBColor(r: changed(r), g: changed(g), b: changed(b), alpha: alpha)
    }

    fileprivate func inHSL(_ change: (inout (hue: Double, saturation: Double, lightness: Double)) -> Void) -> RGBColor {
        var color = Theme.rgbToHSL(r, g, b)
        change(&color)
        let turn = color.hue.isFinite ? color.hue - color.hue.rounded(.down) : 0
        let changed = Theme.hslToRGB(turn, Self.unit(color.saturation), Self.unit(color.lightness))
        return RGBColor(r: changed.0, g: changed.1, b: changed.2, alpha: alpha)
    }

    package func contrastRatio(against other: RGBColor) -> Double {
        let l1 = relativeLuminance
        let l2 = other.relativeLuminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    package var hexDescription: String {
        let ri = Int((min(max(r, 0), 1) * 255.0).rounded())
        let gi = Int((min(max(g, 0), 1) * 255.0).rounded())
        let bi = Int((min(max(b, 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

extension ThemePalette {
    package func resolveSlideColor(
        _ color: OfficeColor,
        isDarkMaster: Bool,
        allowPhClr: Bool,
        colorMap: [SchemeColor: SchemeColor]? = nil,
        depth: Int = 0
    ) -> RGBColor? {
        guard depth < 8 else { return nil }
        switch color {
        case .invalidHex: return nil
        case .rgb(let r, let g, let b):
            return RGBColor(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0, alpha: 1.0)
        case .scheme(let sc):
            if sc == .placeholder && !allowPhClr { return nil }
            let target = rawEntry(for: colorMap?[sc] ?? sc, isDarkMaster: isDarkMaster)
            return resolveSlideColor(target, isDarkMaster: isDarkMaster, allowPhClr: true, depth: depth + 1)
        case .system(_, let lastRGB):
            return Theme.parseHexRGB(lastRGB)
        case .preset(let name):
            guard let hex = Theme.lookupPresetColorHex(name) else { return nil }
            return Theme.parseHexRGB(hex)
        case .modified(let base, let transforms):
            guard var rgb = resolveSlideColor(
                base, isDarkMaster: isDarkMaster, allowPhClr: allowPhClr, colorMap: colorMap, depth: depth + 1
            ) else { return nil }
            for transform in transforms {
                rgb = Theme.applyTransform(transform, to: rgb)
            }
            return rgb
        }
    }
}

extension Theme {
    func resolveRGBA(_ color: OfficeColor) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        guard let rgb = resolveColor(color) else { return (0, 0, 0, 1) }
        return (rgb.r, rgb.g, rgb.b, rgb.alpha)
    }

    package func resolveColor(_ color: OfficeColor) -> RGBColor? {
        palette.resolveSlideColor(color, isDarkMaster: usesDarkMasterBackground, allowPhClr: false, colorMap: colorMap)
    }

    fileprivate static func parseHexRGB(_ hex: String) -> RGBColor? {
        guard let raw = OfficeColor.rgbDigits(hex), let val = UInt32(raw, radix: 16) else { return nil }
        return RGBColor(
            r: Double((val >> 16) & 0xFF) / 255.0,
            g: Double((val >> 8) & 0xFF) / 255.0,
            b: Double(val & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    fileprivate static func applyTransform(_ transform: ColorTransform, to color: RGBColor) -> RGBColor {
        switch transform {
        case .alpha(let percent): color.with(alpha: percent / 100)
        case .alphaModulation(let percent): color.with(alpha: color.alpha * percent / 100)
        case .alphaOffset(let percent): color.with(alpha: color.alpha + percent / 100)
        case .tint(let percent):
            // Office mixes light, not the stored values: 20 % of 4472C4 is E9EBF5 and a shade of 50 % is 2F528F.
            color.inLinearLight { 1 - (1 - $0) * min(max(percent / 100, 0), 1) }
        case .shade(let percent): color.inLinearLight { $0 * min(max(percent / 100, 0), 1) }
        case .luminanceModulation(let percent): color.inHSL { $0.lightness *= max(percent / 100, 0) }
        case .luminanceOffset(let percent): color.inHSL { $0.lightness += percent / 100 }
        case .saturationModulation(let percent): color.inHSL { $0.saturation *= max(percent / 100, 0) }
        case .saturationOffset(let percent): color.inHSL { $0.saturation += percent / 100 }
        case .hueModulation(let percent): color.inHSL { $0.hue *= max(percent / 100, 0) }
        case .hueOffset(let degrees): color.inHSL { $0.hue += degrees / 360 }
        }
    }

    fileprivate static func rgbToHSL(
        _ r: Double, _ g: Double, _ b: Double
    ) -> (hue: Double, saturation: Double, lightness: Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let l = (maxC + minC) / 2.0
        let delta = maxC - minC
        guard delta > 1e-9 else { return (0, 0, l) }

        let s = l > 0.5 ? delta / (2.0 - maxC - minC) : delta / (maxC + minC)
        var h: Double
        if maxC == r {
            h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            if h < 0 { h += 6.0 }
        } else if maxC == g {
            h = ((b - r) / delta) + 2.0
        } else {
            h = ((r - g) / delta) + 4.0
        }
        h /= 6.0
        return (h, s, l)
    }

    fileprivate static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 1e-9 else { return (l, l, l) }
        func hueToRGB(_ p: Double, _ q: Double, _ tIn: Double) -> Double {
            var t = tIn
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
            if t < 1.0 / 2.0 { return q }
            if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
            return p
        }
        let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
        let p = 2.0 * l - q
        return (
            hueToRGB(p, q, h + 1.0 / 3.0),
            hueToRGB(p, q, h),
            hueToRGB(p, q, h - 1.0 / 3.0)
        )
    }

    /// All 190 ECMA-376 Part 1 §20.1.10.41 `ST_PresetColorVal` preset colors mapped to 6-digit uppercase hex RGB.
    package static let ecma376PresetColors: [String: String] = [
        "aliceBlue": "F0F8FF", "antiqueWhite": "FAEBD7", "aqua": "00FFFF", "aquamarine": "7FFFD4",
        "azure": "F0FFFF", "beige": "F5F5DC", "bisque": "FFE4C4", "black": "000000",
        "blanchedAlmond": "FFEBCD", "blue": "0000FF", "blueViolet": "8A2BE2", "brown": "A52A2A",
        "burlyWood": "DEB887", "cadetBlue": "5F9EA0", "chartreuse": "7FFF00", "chocolate": "D2691E",
        "coral": "FF7F50", "cornflowerBlue": "6495ED", "cornsilk": "FFF8DC", "crimson": "DC143C",
        "cyan": "00FFFF", "darkBlue": "00008B", "darkCyan": "008B8B", "darkGoldenrod": "B8860B",
        "darkGray": "A9A9A9", "darkGreen": "006400", "darkGrey": "A9A9A9", "darkKhaki": "BDB76B",
        "darkMagenta": "8B008B", "darkOliveGreen": "556B2F", "darkOrange": "FF8C00", "darkOrchid": "9932CC",
        "darkRed": "8B0000", "darkSalmon": "E9967A", "darkSeaGreen": "8FBC8F", "darkSlateBlue": "483D8B",
        "darkSlateGray": "2F4F4F", "darkSlateGrey": "2F4F4F", "darkTurquoise": "00CED1", "darkViolet": "9400D3",
        "deepPink": "FF1493", "deepSkyBlue": "00BFFF", "dimGray": "696969", "dimGrey": "696969",
        "dkBlue": "00008B", "dkCyan": "008B8B", "dkGoldenrod": "B8860B", "dkGray": "A9A9A9",
        "dkGreen": "006400", "dkGrey": "A9A9A9", "dkKhaki": "BDB76B", "dkMagenta": "8B008B",
        "dkOliveGreen": "556B2F", "dkOrange": "FF8C00", "dkOrchid": "9932CC", "dkRed": "8B0000",
        "dkSalmon": "E9967A", "dkSeaGreen": "8FBC8F", "dkSlateBlue": "483D8B", "dkSlateGray": "2F4F4F",
        "dkSlateGrey": "2F4F4F", "dkTurquoise": "00CED1", "dkViolet": "9400D3", "dodgerBlue": "1E90FF",
        "firebrick": "B22222", "floralWhite": "FFFAF0", "forestGreen": "228B22", "fuchsia": "FF00FF",
        "gainsboro": "DCDCDC", "ghostWhite": "F8F8FF", "gold": "FFD700", "goldenrod": "DAA520",
        "gray": "808080", "green": "008000", "greenYellow": "ADFF2F", "grey": "808080",
        "honeydew": "F0FFF0", "hotPink": "FF69B4", "indianRed": "CD5C5C", "indigo": "4B0082",
        "ivory": "FFFFF0", "khaki": "F0E68C", "lavender": "E6E6FA", "lavenderBlush": "FFF0F5",
        "lawnGreen": "7CFC00", "lemonChiffon": "FFFACD", "lightBlue": "ADD8E6", "lightCoral": "F08080",
        "lightCyan": "E0FFFF", "lightGoldenrodYellow": "FAFAD2", "lightGray": "D3D3D3", "lightGreen": "90EE90",
        "lightGrey": "D3D3D3", "lightPink": "FFB6C1", "lightSalmon": "FFA07A", "lightSeaGreen": "20B2AA",
        "lightSkyBlue": "87CEFA", "lightSlateGray": "778899", "lightSlateGrey": "778899", "lightSteelBlue": "B0C4DE",
        "lightYellow": "FFFFE0", "lime": "00FF00", "limeGreen": "32CD32", "linen": "FAF0E6",
        "ltBlue": "ADD8E6", "ltCoral": "F08080", "ltCyan": "E0FFFF", "ltGoldenrodYellow": "FAFAD2",
        "ltGray": "D3D3D3", "ltGreen": "90EE90", "ltGrey": "D3D3D3", "ltPink": "FFB6C1",
        "ltSalmon": "FFA07A", "ltSeaGreen": "20B2AA", "ltSkyBlue": "87CEFA", "ltSlateGray": "778899",
        "ltSlateGrey": "778899", "ltSteelBlue": "B0C4DE", "ltYellow": "FFFFE0", "magenta": "FF00FF",
        "maroon": "800000", "medAquamarine": "66CDAA", "medBlue": "0000CD", "medOrchid": "BA55D3",
        "medPurple": "9370DB", "medSeaGreen": "3CB371", "medSlateBlue": "7B68EE", "medSpringGreen": "00FA9A",
        "medTurquoise": "48D1CC", "medVioletRed": "C71585", "mediumAquamarine": "66CDAA", "mediumBlue": "0000CD",
        "mediumOrchid": "BA55D3", "mediumPurple": "9370DB", "mediumSeaGreen": "3CB371", "mediumSlateBlue": "7B68EE",
        "mediumSpringGreen": "00FA9A", "mediumTurquoise": "48D1CC", "mediumVioletRed": "C71585", "midnightBlue": "191970",
        "mintCream": "F5FFFA", "mistyRose": "FFE4E1", "moccasin": "FFE4B5", "navajoWhite": "FFDEAD",
        "navy": "000080", "oldLace": "FDF5E6", "olive": "808000", "oliveDrab": "6B8E23",
        "orange": "FFA500", "orangeRed": "FF4500", "orchid": "DA70D6", "paleGoldenrod": "EEE8AA",
        "paleGreen": "98FB98", "paleTurquoise": "AFEEEE", "paleVioletRed": "DB7093", "papayaWhip": "FFEFD5",
        "peachPuff": "FFDAB9", "peru": "CD853F", "pink": "FFC0CB", "plum": "DDA0DD",
        "powderBlue": "B0E0E6", "purple": "800080", "rebeccaPurple": "663399", "red": "FF0000",
        "rosyBrown": "BC8F8F", "royalBlue": "4169E1", "saddleBrown": "8B4513", "salmon": "FA8072",
        "sandyBrown": "F4A460", "seaGreen": "2E8B57", "seaShell": "FFF5EE", "sienna": "A0522D",
        "silver": "C0C0C0", "skyBlue": "87CEEB", "slateBlue": "6A5ACD", "slateGray": "708090",
        "slateGrey": "708090", "snow": "FFFAFA", "springGreen": "00FF7F", "steelBlue": "4682B4",
        "tan": "D2B48C", "teal": "008080", "thistle": "D8BFD8", "tomato": "FF6347",
        "turquoise": "40E0D0", "violet": "EE82EE", "wheat": "F5DEB3", "white": "FFFFFF",
        "whiteSmoke": "F5F5F5", "yellow": "FFFF00", "yellowGreen": "9ACD32"
    ]

    private static let presetColorHex: [String: String] = Dictionary(
        uniqueKeysWithValues: ecma376PresetColors.map { ($0.key.lowercased(), $0.value) }
    )

    package static func lookupPresetColorHex(_ name: String) -> String? {
        presetColorHex[name.lowercased()]
    }
}
