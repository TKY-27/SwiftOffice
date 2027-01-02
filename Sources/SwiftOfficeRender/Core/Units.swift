import SwiftOfficeCore
import Foundation

/// A distance on a page or slide.
///
/// Stored in English Metric Units (EMU), the unit of Office files: 914,400 to an inch, 360,000 to a centimeter and
/// 12,700 to a point. Results beyond `maxCoordinate` are limited to it, and values that are not finite become zero.
public struct Length: Sendable, Hashable, Comparable, Codable, AdditiveArithmetic, CustomStringConvertible {
    package static let emusPerInch: Int64 = 914_400
    package static let emusPerPoint: Int64 = 12_700
    package static let emusPerCentimeter: Int64 = 360_000
    package static let emusPerMillimeter: Int64 = 36_000
    /// Largest distance that Office files can hold, in EMU. The smallest is its negative.
    public static let maxCoordinate: Int64 = 27_273_042_316_900

    public var emu: Int64

    public init(emu: Int64) {
        self.emu = min(max(emu, -Self.maxCoordinate), Self.maxCoordinate)
    }

    public static let zero = Length(emu: 0)

    public static func emu(_ value: Int64) -> Length {
        Length(emu: value)
    }

    public static func inches(_ value: Double) -> Length {
        fromDouble(value, factor: Double(emusPerInch))
    }

    /// 72 points are one inch.
    public static func pt(_ value: Double) -> Length {
        fromDouble(value, factor: Double(emusPerPoint))
    }

    public static func cm(_ value: Double) -> Length {
        fromDouble(value, factor: Double(emusPerCentimeter))
    }

    public static func mm(_ value: Double) -> Length {
        fromDouble(value, factor: Double(emusPerMillimeter))
    }

    private static func fromDouble(_ value: Double, factor: Double) -> Length {
        guard value.isFinite else { return .zero }
        let scaled = (value * factor).rounded(.toNearestOrAwayFromZero)
        if scaled >= Double(maxCoordinate) { return Length(emu: maxCoordinate) }
        if scaled <= Double(-maxCoordinate) { return Length(emu: -maxCoordinate) }
        return Length(emu: Int64(scaled))
    }

    public var inches: Double { Double(emu) / Double(Self.emusPerInch) }
    public var points: Double { Double(emu) / Double(Self.emusPerPoint) }
    public var centimeters: Double { Double(emu) / Double(Self.emusPerCentimeter) }
    public var millimeters: Double { Double(emu) / Double(Self.emusPerMillimeter) }

    public static func < (lhs: Length, rhs: Length) -> Bool {
        lhs.emu < rhs.emu
    }

    public static func + (lhs: Length, rhs: Length) -> Length {
        let (sum, overflow) = lhs.emu.addingReportingOverflow(rhs.emu)
        if overflow {
            return Length(emu: lhs.emu >= 0 ? maxCoordinate : -maxCoordinate)
        }
        return Length(emu: sum)
    }

    public static func - (lhs: Length, rhs: Length) -> Length {
        let (diff, overflow) = lhs.emu.subtractingReportingOverflow(rhs.emu)
        if overflow {
            return Length(emu: lhs.emu >= 0 ? maxCoordinate : -maxCoordinate)
        }
        return Length(emu: diff)
    }

    public static prefix func - (operand: Length) -> Length {
        Length(emu: -operand.emu)
    }

    public static func * (lhs: Length, rhs: Double) -> Length {
        fromDouble(Double(lhs.emu), factor: rhs)
    }

    public static func * (lhs: Double, rhs: Length) -> Length {
        rhs * lhs
    }

    public static func * (lhs: Length, rhs: Int) -> Length {
        let (prod, overflow) = lhs.emu.multipliedReportingOverflow(by: Int64(rhs))
        if overflow {
            let positive = (lhs.emu >= 0) == (rhs >= 0)
            return Length(emu: positive ? maxCoordinate : -maxCoordinate)
        }
        return Length(emu: prod)
    }

    /// Rounds towards zero. Dividing by zero gives `.zero`.
    public static func / (lhs: Length, rhs: Int) -> Length {
        guard rhs != 0 else { return .zero }
        return Length(emu: lhs.emu / Int64(rhs))
    }

    /// Dividing by zero gives `.zero`.
    public static func / (lhs: Length, rhs: Double) -> Length {
        guard rhs.isFinite, rhs != 0 else { return .zero }
        return fromDouble(Double(lhs.emu) / rhs, factor: 1.0)
    }

    public var description: String {
        "\(emu) EMU"
    }
}

/// A position on a page or slide, measured from the top-left corner. `y` grows downwards.
public struct OfficePoint: Sendable, Hashable, Codable {
    public var x: Length
    public var y: Length

    public init(x: Length, y: Length) {
        self.x = x
        self.y = y
    }

    public static let zero = OfficePoint(x: .zero, y: .zero)

    public static func inches(x: Double, y: Double) -> OfficePoint {
        OfficePoint(x: .inches(x), y: .inches(y))
    }

    public static func pt(x: Double, y: Double) -> OfficePoint {
        OfficePoint(x: .pt(x), y: .pt(y))
    }
}

/// A width and height, for example of a slide or page.
public struct OfficeSize: Sendable, Hashable, Codable {
    public var width: Length
    public var height: Length

    public init(width: Length, height: Length) {
        self.width = width
        self.height = height
    }

    public static let zero = OfficeSize(width: .zero, height: .zero)

    public static func inches(width: Double, height: Double) -> OfficeSize {
        OfficeSize(width: .inches(width), height: .inches(height))
    }

    public static func pt(width: Double, height: Double) -> OfficeSize {
        OfficeSize(width: .pt(width), height: .pt(height))
    }

    /// Standard 16:9 Widescreen (13.333" x 7.5" -> 12,192,000 x 6,858,000 EMU).
    public static let widescreen16x9 = OfficeSize(width: .emu(12_192_000), height: .emu(6_858_000))
    /// Classic 4:3 Standard (10" x 7.5" -> 9,144,000 x 6,858,000 EMU).
    public static let standard4x3 = OfficeSize(width: .emu(9_144_000), height: .emu(6_858_000))
    /// 16:10 Widescreen (12" x 7.5" -> 10,972,800 x 6,858,000 EMU).
    public static let widescreen16x10 = OfficeSize(width: .emu(10_972_800), height: .emu(6_858_000))
    /// A4, 297 × 210 mm.
    public static let a4Landscape = OfficeSize(width: .emu(10_692_000), height: .emu(7_560_000))
    /// A4, 210 × 297 mm.
    public static let a4Portrait = OfficeSize(width: .emu(7_560_000), height: .emu(10_692_000))
    /// The size that PowerPoint uses for US Letter: 10 × 7.5 inches, smaller than the paper itself.
    public static let letterLandscape = OfficeSize(width: .emu(9_144_000), height: .emu(6_858_000))
}

/// Space between the edge of a shape and its content. Leading is left and trailing is right, also in right-to-left
/// text.
public struct OfficeInsets: Sendable, Hashable, Codable {
    public var top: Length
    public var leading: Length
    public var bottom: Length
    public var trailing: Length

    public init(top: Length = .zero, leading: Length = .zero, bottom: Length = .zero, trailing: Length = .zero) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public static let zero = OfficeInsets()

    /// PowerPoint's default text body margins (0.1" horizontal, 0.05" vertical -> 91,440 / 45,720 EMU).
    public static let defaultText = OfficeInsets(
        top: .emu(45_720),
        leading: .emu(91_440),
        bottom: .emu(45_720),
        trailing: .emu(91_440)
    )

    public static func all(_ value: Length) -> OfficeInsets {
        OfficeInsets(top: value, leading: value, bottom: value, trailing: value)
    }

    public static func symmetric(horizontal: Length = .zero, vertical: Length = .zero) -> OfficeInsets {
        OfficeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
    }
}

/// Position and size of an element, from the top-left corner of the page or slide. Rotation is stored separately.
public struct OfficeFrame: Sendable, Hashable, Codable {
    public var origin: OfficePoint
    public var size: OfficeSize

    public init(origin: OfficePoint, size: OfficeSize) {
        self.origin = origin
        self.size = size
    }

    public init(x: Length, y: Length, width: Length, height: Length) {
        self.origin = OfficePoint(x: x, y: y)
        self.size = OfficeSize(width: width, height: height)
    }

    public static let zero = OfficeFrame(origin: .zero, size: .zero)

    public static func inches(x: Double, y: Double, width: Double, height: Double) -> OfficeFrame {
        OfficeFrame(x: .inches(x), y: .inches(y), width: .inches(width), height: .inches(height))
    }

    public static func pt(x: Double, y: Double, width: Double, height: Double) -> OfficeFrame {
        OfficeFrame(x: .pt(x), y: .pt(y), width: .pt(width), height: .pt(height))
    }

    public static func cm(x: Double, y: Double, width: Double, height: Double) -> OfficeFrame {
        OfficeFrame(x: .cm(x), y: .cm(y), width: .cm(width), height: .cm(height))
    }

    public var x: Length {
        get { origin.x }
        set { origin.x = newValue }
    }

    public var y: Length {
        get { origin.y }
        set { origin.y = newValue }
    }

    public var width: Length {
        get { size.width }
        set { size.width = newValue }
    }

    public var height: Length {
        get { size.height }
        set { size.height = newValue }
    }

    public var maxX: Length { origin.x + size.width }
    public var maxY: Length { origin.y + size.height }
    public var midX: Length { origin.x + size.width / 2 }
    public var midY: Length { origin.y + size.height / 2 }

    /// Moves the edges inwards. Width and height do not become negative.
    public func inset(by insets: OfficeInsets) -> OfficeFrame {
        let newWidth = max(.zero, size.width - insets.leading - insets.trailing)
        let newHeight = max(.zero, size.height - insets.top - insets.bottom)
        return OfficeFrame(
            x: origin.x + insets.leading,
            y: origin.y + insets.top,
            width: newWidth,
            height: newHeight
        )
    }
}

/// An angle as Office files count it, in 1/60,000 of a degree clockwise. The model has degrees.
package struct RotationAngle: Sendable, Hashable {
    /// Office files count angles in 1/60,000 of a degree.
    package static let unitsPerDegree: Int32 = 60_000
    /// 360 degrees in 1/60,000 of a degree.
    package static let fullCircle: Int32 = 21_600_000

    /// The angle in 1/60,000 of a degree: 90 degrees are 5,400,000.
    package var units: Int32

    /// An angle in 1/60,000 of a degree. Full turns are removed, and a negative angle becomes the same positive one.
    package init(units: Int32) {
        let mod = units % Self.fullCircle
        self.units = mod < 0 ? mod + Self.fullCircle : mod
    }

    package static let zero = RotationAngle(units: 0)

    /// Clockwise. A negative value turns the other way and reads back as positive: -90 becomes 270.
    package static func degrees(_ value: Double) -> RotationAngle {
        guard value.isFinite else { return .zero }
        let normalized = value.truncatingRemainder(dividingBy: 360.0)
        let positive = normalized < 0 ? normalized + 360.0 : normalized
        let raw = Int32((positive * Double(unitsPerDegree)).rounded()) % fullCircle
        return RotationAngle(units: raw)
    }

    package var degrees: Double {
        Double(units) / Double(Self.unitsPerDegree)
    }
}
