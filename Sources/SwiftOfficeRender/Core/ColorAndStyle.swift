import SwiftOfficeCore
import Foundation

/// All 17 ECMA-376 ST_SchemeColorVal scheme color tokens.
public enum SchemeColor: String, Sendable, Hashable, Codable, CaseIterable {
    case dk1
    case lt1
    case dk2
    case lt2
    case accent1
    case accent2
    case accent3
    case accent4
    case accent5
    case accent6
    case hlink
    case folHlink
    case tx1
    case bg1
    case tx2
    case bg2
    case phClr

    public static let dark1: SchemeColor = .dk1
    public static let light1: SchemeColor = .lt1
    public static let dark2: SchemeColor = .dk2
    public static let light2: SchemeColor = .lt2
    public static let hyperlink: SchemeColor = .hlink
    public static let followedHyperlink: SchemeColor = .folHlink
    public static let text1: SchemeColor = .tx1
    public static let background1: SchemeColor = .bg1
    public static let text2: SchemeColor = .tx2
    public static let background2: SchemeColor = .bg2
    public static let placeholder: SchemeColor = .phClr
}

public enum ColorTransform: Sendable, Hashable, Codable {
    /// Alpha in percent (0 ... 100).
    case alpha(Double)
    /// Tint in percent (0 ... 100).
    case tint(Double)
    /// Shade in percent (0 ... 100).
    case shade(Double)
    /// Luminance modulation in percent (e.g. 75 = 75%).
    case luminanceModulation(Double)
    /// Luminance offset in percent (-100 ... 100).
    case luminanceOffset(Double)
    /// Saturation modulation in percent (e.g. 120 = 120%).
    case saturationModulation(Double)

    public var ooxmlTagName: String {
        switch self {
        case .alpha: return "a:alpha"
        case .tint: return "a:tint"
        case .shade: return "a:shade"
        case .luminanceModulation: return "a:lumMod"
        case .luminanceOffset: return "a:lumOff"
        case .saturationModulation: return "a:satMod"
        }
    }

    public var ooxmlThousandthsValue: Int {
        let percent: Double
        switch self {
        case .alpha(let v), .tint(let v), .shade(let v):
            percent = min(max(v.isFinite ? v : 100, 0), 100)
        case .luminanceModulation(let v), .saturationModulation(let v):
            percent = max(v.isFinite ? v : 100, 0)
        case .luminanceOffset(let v):
            percent = min(max(v.isFinite ? v : 0, -100), 100)
        }
        return clampedInt(percent * 1_000.0, min: -100_000_000, max: 100_000_000)
    }
}

public indirect enum SlideColor: Sendable, Hashable, Codable {
    case rgb(UInt8, UInt8, UInt8)
    case scheme(SchemeColor)
    case system(name: String, lastRGB: String)
    case preset(String)
    case modified(SlideColor, [ColorTransform])

    public static let black = SlideColor.rgb(0, 0, 0)
    public static let white = SlideColor.rgb(255, 255, 255)

    public static func hex(_ hexString: String) -> SlideColor {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 6, let value = UInt32(raw, radix: 16) else {
            return .black
        }
        return .hex(value)
    }

    public static func hex(_ value: UInt32) -> SlideColor {
        let r = UInt8((value >> 16) & 0xFF)
        let g = UInt8((value >> 8) & 0xFF)
        let b = UInt8(value & 0xFF)
        return .rgb(r, g, b)
    }

    public func withOpacity(_ percent: Double) -> SlideColor {
        appendingTransform(.alpha(percent))
    }

    public func tinted(_ percent: Double) -> SlideColor {
        appendingTransform(.tint(percent))
    }

    public func shaded(_ percent: Double) -> SlideColor {
        appendingTransform(.shade(percent))
    }

    private func appendingTransform(_ transform: ColorTransform) -> SlideColor {
        switch self {
        case .modified(let base, var existing):
            existing.append(transform)
            return .modified(base, existing)
        default:
            return .modified(self, [transform])
        }
    }

    public var hexString: String? {
        switch self {
        case .rgb(let r, let g, let b):
            return String(format: "%02X%02X%02X", r, g, b)
        case .system(_, let last):
            return last.count == 6 ? last.uppercased() : nil
        case .modified(let inner, _):
            return inner.hexString
        case .preset(let name):
            return Theme.lookupPresetColorHex(name)
        case .scheme:
            return nil
        }
    }
}

public struct GradientStop: Sendable, Hashable, Codable {
    /// Normalized position 0.0 ... 1.0.
    public var position: Double
    public var color: SlideColor

    public init(position: Double, color: SlideColor) {
        self.position = min(max(position.isFinite ? position : 0, 0), 1)
        self.color = color
    }
}

public enum FillStyle: Sendable, Hashable, Codable {
    case none
    case solid(SlideColor)
    case linearGradient(stops: [GradientStop], angleDegrees: Double = 90)
    case radialGradient(stops: [GradientStop], centerX: Double = 0.5, centerY: Double = 0.5)
    case picture(ImageAsset, crop: ImageCrop = .none)

    public static func hex(_ value: String) -> FillStyle {
        .solid(.hex(value))
    }

    public static func scheme(_ color: SchemeColor) -> FillStyle {
        .solid(.scheme(color))
    }
}

public enum LineDash: String, Sendable, Hashable, Codable, CaseIterable {
    case solid
    case dot
    case dash
    case lgDash
    case dashDot
    case lgDashDot
    case lgDashDotDot
    case sysDot
    case sysDash
}

public enum ArrowHead: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case triangle
    case stealth
    case diamond
    case oval
    case arrow
}

public struct StrokeStyle: Sendable, Hashable, Codable {
    public var width: Length
    public var color: SlideColor
    public var dash: LineDash
    public var headArrow: ArrowHead
    public var tailArrow: ArrowHead

    public init(
        width: Length = .pt(1),
        color: SlideColor = .scheme(.tx1),
        dash: LineDash = .solid,
        headArrow: ArrowHead = .none,
        tailArrow: ArrowHead = .none
    ) {
        self.width = max(.zero, width)
        self.color = color
        self.dash = dash
        self.headArrow = headArrow
        self.tailArrow = tailArrow
    }
}

public struct ShadowStyle: Sendable, Hashable, Codable {
    public var blurRadius: Length
    public var distance: Length
    public var angleDegrees: Double
    public var color: SlideColor
    public var opacityPercent: Double

    public init(
        blurRadius: Length = .pt(4),
        distance: Length = .pt(2),
        angleDegrees: Double = 90,
        color: SlideColor = .black,
        opacityPercent: Double = 25
    ) {
        self.blurRadius = max(.zero, blurRadius)
        self.distance = max(.zero, distance)
        self.angleDegrees = angleDegrees.isFinite ? angleDegrees : 90
        self.color = color
        self.opacityPercent = min(max(opacityPercent.isFinite ? opacityPercent : 25, 0), 100)
    }

    public static let subtle = ShadowStyle(blurRadius: .pt(6), distance: .pt(2), angleDegrees: 90, opacityPercent: 18)
    public static let elevated = ShadowStyle(blurRadius: .pt(12), distance: .pt(4), angleDegrees: 90, opacityPercent: 28)
}
