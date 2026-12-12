import SwiftOfficeCore
import Foundation

package struct RGBColor: Hashable {
    package var r: Double // 0.0 ... 1.0
    package var g: Double // 0.0 ... 1.0
    package var b: Double // 0.0 ... 1.0
    package var alpha: Double = 1.0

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
        func linearize(_ c: Double) -> Double {
            let clamped = min(max(c, 0), 1)
            return clamped <= 0.04045 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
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

extension Theme {
    func resolveRGBA(_ color: SlideColor) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        guard let rgb = resolveColor(color) else { return (0, 0, 0, 1) }
        return (rgb.r, rgb.g, rgb.b, rgb.alpha)
    }

    package func resolveColor(_ color: SlideColor) -> RGBColor? {
        switch color {
        case .rgb(let r, let g, let b):
            return RGBColor(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0, alpha: 1.0)

        case .scheme(let sc):
            if sc == .phClr { return nil }
            guard let (r, g, b) = palette.resolve(
                sc,
                isDarkMaster: usesDarkMasterBackground
            ) else {
                return nil
            }
            return RGBColor(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0, alpha: 1.0)

        case .system(_, let lastRGB):
            return parseHexRGB(lastRGB)

        case .preset(let name):
            guard let hex = Self.presetColorHex[name.lowercased()] else { return nil }
            return parseHexRGB(hex)

        case .modified(let base, let transforms):
            guard var rgb = resolveColor(base) else { return nil }
            for transform in transforms {
                rgb = applyTransform(transform, to: rgb)
            }
            return rgb
        }
    }

    private func parseHexRGB(_ hex: String) -> RGBColor? {
        let raw = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard raw.count == 6, let val = UInt32(raw, radix: 16) else { return nil }
        return RGBColor(
            r: Double((val >> 16) & 0xFF) / 255.0,
            g: Double((val >> 8) & 0xFF) / 255.0,
            b: Double(val & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    private func applyTransform(_ transform: ColorTransform, to color: RGBColor) -> RGBColor {
        var out = color
        switch transform {
        case .alpha(let pct):
            out.alpha = min(max(pct / 100.0, 0), 1)
        case .tint(let pct):
            let t = min(max(pct / 100.0, 0), 1)
            out.r = out.r * t + (1.0 - t)
            out.g = out.g * t + (1.0 - t)
            out.b = out.b * t + (1.0 - t)
        case .shade(let pct):
            let s = min(max(pct / 100.0, 0), 1)
            out.r *= s
            out.g *= s
            out.b *= s
        case .luminanceModulation(let pct):
            let factor = max(pct / 100.0, 0)
            var (h, s, l) = rgbToHSL(out.r, out.g, out.b)
            l = min(max(l * factor, 0), 1)
            (out.r, out.g, out.b) = hslToRGB(h, s, l)
        case .luminanceOffset(let pct):
            let delta = min(max(pct / 100.0, -1), 1)
            var (h, s, l) = rgbToHSL(out.r, out.g, out.b)
            l = min(max(l + delta, 0), 1)
            (out.r, out.g, out.b) = hslToRGB(h, s, l)
        case .saturationModulation(let pct):
            let factor = max(pct / 100.0, 0)
            var (h, s, l) = rgbToHSL(out.r, out.g, out.b)
            s = min(max(s * factor, 0), 1)
            (out.r, out.g, out.b) = hslToRGB(h, s, l)
        }
        return out
    }

    private func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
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

    private func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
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

    private static let presetColorHex: [String: String] = [
        "black": "000000",
        "white": "FFFFFF",
        "red": "FF0000",
        "lime": "00FF00",
        "green": "008000",
        "blue": "0000FF",
        "yellow": "FFFF00",
        "cyan": "00FFFF",
        "aqua": "00FFFF",
        "magenta": "FF00FF",
        "fuchsia": "FF00FF",
        "silver": "C0C0C0",
        "gray": "808080",
        "grey": "808080",
        "maroon": "800000",
        "olive": "808000",
        "purple": "800080",
        "teal": "008080",
        "navy": "000080",
        "orange": "FFA500",
        "darkgray": "A9A9A9",
        "darkgrey": "A9A9A9",
        "lightgray": "D3D3D3",
        "lightgrey": "D3D3D3",
        "whitesmoke": "F5F5F5"
    ]
}
