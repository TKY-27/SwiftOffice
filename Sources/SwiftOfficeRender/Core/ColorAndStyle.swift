import SwiftOfficeCore
import Foundation

/// A color that the theme defines. It changes when the theme changes.
///
/// The case names are those of the file format. The static members have readable names, such as `dark1` for `dark1`.
public enum SchemeColor: String, Sendable, Hashable, Codable, CaseIterable {
    /// First dark color, normally that of text.
    case dark1 = "dk1"
    /// First light color, normally the background.
    case light1 = "lt1"
    /// Second dark color.
    case dark2 = "dk2"
    /// Second light color.
    case light2 = "lt2"
    case accent1
    case accent2
    case accent3
    case accent4
    case accent5
    case accent6
    /// Links.
    case hyperlink = "hlink"
    /// Links that were visited.
    case followedHyperlink = "folHlink"
    /// Text on the slide: `dark1`, or `light1` in a theme with a dark background.
    case text1 = "tx1"
    /// Background of the slide: `light1`, or `dark1` in a theme with a dark background.
    case background1 = "bg1"
    /// Second text color: `dark2`, or `light2` in a theme with a dark background.
    case text2 = "tx2"
    /// Second background color: `light2`, or `dark2` in a theme with a dark background.
    case background2 = "bg2"
    /// Stands for the color of the shape that uses a theme style. Here it resolves to `accent1`.
    case placeholder = "phClr"
}

/// A change to a base color. Several are applied in order. All values are percentages.
public enum ColorTransform: Sendable, Hashable, Codable {
    /// Opacity from 0 (invisible) to 100 (opaque).
    case alpha(Double)
    /// Mixes with white. 100 keeps the color, 0 gives white.
    case tint(Double)
    /// Mixes with black. 100 keeps the color, 0 gives black.
    case shade(Double)
    /// Multiplies the lightness: 75 makes the color darker, 100 keeps it.
    case luminanceModulation(Double)
    /// Adds to the lightness, from -100 to 100. 0 keeps the color.
    case luminanceOffset(Double)
    /// Multiplies the saturation: 120 makes the color stronger, 100 keeps it.
    case saturationModulation(Double)
    /// Adds to the saturation, from -100 to 100. 0 keeps the color.
    case saturationOffset(Double)
    /// Multiplies the hue: 100 keeps the color.
    case hueModulation(Double)
    /// Turns the hue by degrees.
    case hueOffset(Double)
    /// Multiplies the opacity: 50 halves it.
    case alphaModulation(Double)
    /// Adds to the opacity, from -100 to 100. 0 keeps it.
    case alphaOffset(Double)

    package var ooxmlTagName: String {
        switch self {
        case .alpha: return "a:alpha"
        case .tint: return "a:tint"
        case .shade: return "a:shade"
        case .luminanceModulation: return "a:lumMod"
        case .luminanceOffset: return "a:lumOff"
        case .saturationModulation: return "a:satMod"
        case .saturationOffset: return "a:satOff"
        case .hueModulation: return "a:hueMod"
        case .hueOffset: return "a:hueOff"
        case .alphaModulation: return "a:alphaMod"
        case .alphaOffset: return "a:alphaOff"
        }
    }

    package var ooxmlThousandthsValue: Int {
        let percent: Double
        switch self {
        case .alpha(let v), .tint(let v), .shade(let v):
            percent = min(max(v.isFinite ? v : 100, 0), 100)
        case .luminanceModulation(let v), .saturationModulation(let v), .hueModulation(let v), .alphaModulation(let v):
            percent = max(v.isFinite ? v : 100, 0)
        case .hueOffset(let v):
            // 60,000 units are one degree.
            return clampedInt((v.isFinite ? v : 0) * 60_000, min: -21_600_000, max: 21_600_000)
        case .luminanceOffset(let v), .saturationOffset(let v), .alphaOffset(let v):
            percent = min(max(v.isFinite ? v : 0, -100), 100)
        }
        return clampedInt(percent * 1_000.0, min: -100_000_000, max: 100_000_000)
    }
}

/// A color on a slide, in a chart or in a theme: a fixed RGB value, or one that the theme decides.
public enum OfficeColor: Sendable, Hashable, ExpressibleByStringLiteral {
    // Rare cases are stored apart: many values have dozens of colors, and layout keeps many such values on the stack.

    /// Red, green and blue from 0 to 255.
    case rgb(UInt8, UInt8, UInt8)
    /// Text that is not a color, as passed to `hex(_:)`. `validate()` reports it, and saving throws.
    indirect case invalidHex(String)
    /// A color of the theme.
    case scheme(SchemeColor)
    /// A color of the operating system, such as `windowText`, and the RGB digits that were last used for it.
    indirect case system(name: String, lastRGB: String)
    /// A color by its name in the file format, such as `red` or `darkBlue`. `validate()` reports an unknown name, and
    /// saving throws.
    indirect case preset(String)
    /// A color with changes, for example 50 percent opacity.
    indirect case modified(OfficeColor, [ColorTransform])

    /// Six hexadecimal digits with an optional `#`. See `hex(_:)`.
    public init(stringLiteral value: String) { self = .hex(value) }

    public static let black = OfficeColor.rgb(0, 0, 0)
    public static let white = OfficeColor.rgb(255, 255, 255)

    /// Six hexadecimal digits with an optional `#`, such as `"156082"`. Never fails: other text gives `invalidHex`,
    /// which `validate()` reports.
    public static func hex(_ hexString: String) -> OfficeColor {
        guard let digits = rgbDigits(hexString), let value = UInt32(digits, radix: 16) else {
            return .invalidHex(hexString)
        }
        return .hex(value)
    }

    package static func rgbDigits(_ value: String) -> Substring? {
        let digits = value.hasPrefix("#") ? value.dropFirst() : value[...]
        guard digits.utf8.count == 6, digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return digits
    }

    package var hasInvalidRGB: Bool { invalidValue != nil }

    /// The text that should have been a color.
    package var invalidValue: String? {
        switch self {
        case .invalidHex(let text): text
        case .system(_, let last): Self.rgbDigits(last) == nil ? last : nil
        case .modified(let color, _): color.invalidValue
        case .preset(let name): Theme.lookupPresetColorHex(name) == nil ? name : nil
        case .rgb, .scheme: nil
        }
    }

    package static func message(forInvalid value: String) -> String {
        "The color '\(value)' does not consist of six hexadecimal digits, with an optional # in front."
    }

    /// A number such as `0x156082`. Bits above the lowest 24 are ignored.
    public static func hex(_ value: UInt32) -> OfficeColor {
        let r = UInt8((value >> 16) & 0xFF)
        let g = UInt8((value >> 8) & 0xFF)
        let b = UInt8(value & 0xFF)
        return .rgb(r, g, b)
    }

    /// Opacity in percent, from 0 (invisible) to 100 (opaque).
    public func withOpacity(_ percent: Double) -> OfficeColor {
        appendingTransform(.alpha(percent))
    }

    /// Mixes with white. 100 keeps the color, 0 gives white.
    public func tinted(_ percent: Double) -> OfficeColor {
        appendingTransform(.tint(percent))
    }

    /// Mixes with black. 100 keeps the color, 0 gives black.
    public func shaded(_ percent: Double) -> OfficeColor {
        appendingTransform(.shade(percent))
    }

    private func appendingTransform(_ transform: ColorTransform) -> OfficeColor {
        switch self {
        case .modified(let base, var existing):
            existing.append(transform)
            return .modified(base, existing)
        default:
            return .modified(self, [transform])
        }
    }

    /// Six digits without `#`, ignoring opacity and other changes. `nil` for a theme color, an unknown name or invalid
    /// text. Use `ThemePalette.resolve(_:isDarkMaster:)` for a theme color.
    public var hexString: String? {
        switch self {
        case .rgb(let r, let g, let b):
            return String(format: "%02X%02X%02X", r, g, b)
        case .system(_, let last):
            return Self.rgbDigits(last)?.uppercased()
        case .modified(let inner, _):
            return inner.hexString
        case .preset(let name):
            return Theme.lookupPresetColorHex(name)
        case .scheme, .invalidHex:
            return nil
        }
    }
}

/// An RGB color is a text such as `"156082"` in JSON.
extension OfficeColor: Codable {
    private enum Named: Codable {
        case scheme(SchemeColor)
        case system(name: String, lastRGB: String)
        case preset(String)
        case modified(OfficeColor, [ColorTransform])
    }

    public init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self = .hex(text)
            return
        }
        self = switch try Named(from: decoder) {
        case .scheme(let color): .scheme(color)
        case .system(let name, let last): .system(name: name, lastRGB: last)
        case .preset(let name): .preset(name)
        case .modified(let color, let changes): .modified(color, changes)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .rgb: try encodeText(hexString ?? "", to: encoder)
        case .invalidHex(let text): try encodeText(text, to: encoder)
        case .scheme(let color): try Named.scheme(color).encode(to: encoder)
        case .system(let name, let last): try Named.system(name: name, lastRGB: last).encode(to: encoder)
        case .preset(let name): try Named.preset(name).encode(to: encoder)
        case .modified(let color, let changes): try Named.modified(color, changes).encode(to: encoder)
        }
    }

    private func encodeText(_ text: String, to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

extension OfficeColor {
    /// Whether the color depends on the theme, or has changes that Word and Excel cannot store.
    package var needsTheme: Bool {
        switch self {
        case .scheme, .modified: true
        case .rgb, .invalidHex, .system, .preset: false
        }
    }

    /// The RGB color that this one stands for in a document with this theme.
    package func resolved(in theme: Theme) -> Self {
        guard needsTheme, !hasInvalidRGB, let rgb = theme.resolveColor(self) else { return self }
        return Self(onPaper: rgb)
    }

    /// What is see-through mixes with white paper.
    package init(onPaper color: RGBColor) {
        let shown = color.composited(over: RGBColor(r: 1, g: 1, b: 1))
        func byte(_ value: Double) -> UInt8 { UInt8(clampedInt(value * 255, min: 0, max: 255)) }
        self = .rgb(byte(shown.r), byte(shown.g), byte(shown.b))
    }
}

/// A color at a point of a gradient.
public struct GradientStop: Sendable, Hashable, Codable {
    /// From 0 (start) to 1 (end). The initializer limits it to this range.
    public var position: Double
    public var color: OfficeColor

    public init(position: Double, color: OfficeColor) {
        self.position = min(max(position.isFinite ? position : 0, 0), 1)
        self.color = color
    }
}

/// The lines of equal color in a gradient that runs from a point to the edges of a shape.
public enum GradientPath: String, Sendable, Hashable, Codable, CaseIterable {
    /// The frame of the shape, smaller and smaller towards the point.
    case rectangle = "rect"
    /// The outline of the shape itself.
    case shape
}

/// What fills a shape or a cell of a slide table.
public enum OfficeFillStyle: Sendable, Hashable, Codable {
    /// Transparent.
    case none
    case solid(OfficeColor)
    /// The angle is in degrees, clockwise: 0 runs from left to right, 90 from top to bottom.
    case linearGradient(stops: [GradientStop], angleDegrees: Double = 90)
    /// Starts at the center, which is given as a fraction of the shape: 0 is the left or top edge, 1 the right or
    /// bottom.
    case radialGradient(stops: [GradientStop], centerX: Double = 0.5, centerY: Double = 0.5)
    /// Like `radialGradient`, but the colors follow a rectangle or the outline of the shape in place of circles.
    case pathGradient(stops: [GradientStop], path: GradientPath = .rectangle, centerX: Double = 0.5, centerY: Double = 0.5)
    /// The picture is stretched to the shape after cropping. The opacity goes from 0 (invisible) to 100.
    case picture(ImageAsset, crop: ImageCrop = .none, opacityPercent: Double = 100)
    /// Small dots or lines in two colors. The name is a preset of DrawingML, such as `ltDnDiag` or `pct20`.
    case pattern(String, foreground: OfficeColor = .black, background: OfficeColor = .white)

    /// A solid color from six hexadecimal digits. See `OfficeColor.hex(_:)`.
    public static func hex(_ value: String) -> OfficeFillStyle {
        .solid(.hex(value))
    }

    public static func scheme(_ color: SchemeColor) -> OfficeFillStyle {
        .solid(.scheme(color))
    }
}

/// Dash pattern of a line. Lengths follow the line width.
public enum LineDash: String, Sendable, Hashable, Codable, CaseIterable {
    case solid
    case dot
    case dash
    /// Long dashes.
    case longDash = "lgDash"
    case dashDot
    /// Long dash, dot.
    case longDashDot = "lgDashDot"
    /// Long dash, two dots.
    case longDashDotDot = "lgDashDotDot"
    /// Small, dense dots.
    case systemDot = "sysDot"
    /// Short, dense dashes.
    case systemDash = "sysDash"
}

/// Shape at the end of a line.
public enum ArrowHead: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case triangle
    /// A filled arrow with a notch at the back.
    case stealth
    case diamond
    case oval
    /// An open arrow made of two lines.
    case arrow
}

/// A line or an outline.
public struct OfficeStrokeStyle: Sendable, Hashable, Codable {
    /// Zero means no line.
    public var width: Length
    public var color: OfficeColor
    public var dash: LineDash
    /// Arrow at the start of the line.
    public var headArrow: ArrowHead
    /// Arrow at the end of the line.
    public var tailArrow: ArrowHead

    public init(
        width: Length = .pt(1),
        color: OfficeColor = .scheme(.text1),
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

/// A soft shadow behind a shape.
public struct OfficeShadowStyle: Sendable, Hashable, Codable {
    public var blurRadius: Length
    public var distance: Length
    /// Direction of the shadow in degrees, clockwise: 0 is to the right, 90 is down.
    public var angleDegrees: Double
    public var color: OfficeColor
    /// From 0 to 100. The initializer limits it to this range.
    public var opacityPercent: Double

    public init(
        blurRadius: Length = .pt(4),
        distance: Length = .pt(2),
        angleDegrees: Double = 90,
        color: OfficeColor = .black,
        opacityPercent: Double = 25
    ) {
        self.blurRadius = max(.zero, blurRadius)
        self.distance = max(.zero, distance)
        self.angleDegrees = angleDegrees.isFinite ? angleDegrees : 90
        self.color = color
        self.opacityPercent = min(max(opacityPercent.isFinite ? opacityPercent : 25, 0), 100)
    }

    public static let subtle = OfficeShadowStyle(blurRadius: .pt(6), distance: .pt(2), angleDegrees: 90, opacityPercent: 18)
    public static let elevated = OfficeShadowStyle(blurRadius: .pt(12), distance: .pt(4), angleDegrees: 90, opacityPercent: 28)
}
