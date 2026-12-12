import Foundation

/// English Metric Unit (1 inch = 914,400 EMU; 1 point = 12,700 EMU; 1 cm = 360,000 EMU).
public struct Length: Sendable, Hashable, Comparable, Codable, AdditiveArithmetic, CustomStringConvertible {
    public static let emusPerInch: Int64 = 914_400
    public static let emusPerPoint: Int64 = 12_700
    public static let emusPerCentimeter: Int64 = 360_000
    public static let emusPerMillimeter: Int64 = 36_000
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

    public static func pt(_ value: Double) -> Length {
        fromDouble(value, factor: Double(emusPerPoint))
    }

    public static func points(_ value: Double) -> Length {
        pt(value)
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

    public static func / (lhs: Length, rhs: Int) -> Length {
        guard rhs != 0 else { return .zero }
        return Length(emu: lhs.emu / Int64(rhs))
    }

    public static func / (lhs: Length, rhs: Double) -> Length {
        guard rhs.isFinite, rhs != 0 else { return .zero }
        return fromDouble(Double(lhs.emu) / rhs, factor: 1.0)
    }

    public var description: String {
        "\(emu) EMU"
    }
}

public typealias EMU = Length

public struct SlidePoint: Sendable, Hashable, Codable {
    public var x: Length
    public var y: Length

    public init(x: Length, y: Length) {
        self.x = x
        self.y = y
    }

    public static let zero = SlidePoint(x: .zero, y: .zero)

    public static func inches(x: Double, y: Double) -> SlidePoint {
        SlidePoint(x: .inches(x), y: .inches(y))
    }

    public static func pt(x: Double, y: Double) -> SlidePoint {
        SlidePoint(x: .pt(x), y: .pt(y))
    }
}

public struct SlideSize: Sendable, Hashable, Codable {
    public var width: Length
    public var height: Length

    public init(width: Length, height: Length) {
        self.width = width
        self.height = height
    }

    public static let zero = SlideSize(width: .zero, height: .zero)

    public static func inches(width: Double, height: Double) -> SlideSize {
        SlideSize(width: .inches(width), height: .inches(height))
    }

    public static func pt(width: Double, height: Double) -> SlideSize {
        SlideSize(width: .pt(width), height: .pt(height))
    }

    /// Standard 16:9 Widescreen (13.333" x 7.5" -> 12,192,000 x 6,858,000 EMU).
    public static let widescreen16x9 = SlideSize(width: .emu(12_192_000), height: .emu(6_858_000))
    /// Classic 4:3 Standard (10" x 7.5" -> 9,144,000 x 6,858,000 EMU).
    public static let standard4x3 = SlideSize(width: .emu(9_144_000), height: .emu(6_858_000))
    /// 16:10 Widescreen (12" x 7.5" -> 10,972,800 x 6,858,000 EMU).
    public static let widescreen16x10 = SlideSize(width: .emu(10_972_800), height: .emu(6_858_000))
    /// A4 Landscape (10,692,000 x 7,560,000 EMU).
    public static let a4Landscape = SlideSize(width: .emu(10_692_000), height: .emu(7_560_000))
    /// A4 Portrait (7,560,000 x 10,692,000 EMU).
    public static let a4Portrait = SlideSize(width: .emu(7_560_000), height: .emu(10_692_000))
    /// US Letter Landscape (10" x 7.5" printable slide area -> 9,144,000 x 6,858,000 EMU).
    public static let letterLandscape = SlideSize(width: .emu(9_144_000), height: .emu(6_858_000))
}

public struct SlideInsets: Sendable, Hashable, Codable {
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

    public static let zero = SlideInsets()

    /// PowerPoint's default text body margins (0.1" horizontal, 0.05" vertical -> 91,440 / 45,720 EMU).
    public static let defaultText = SlideInsets(
        top: .emu(45_720),
        leading: .emu(91_440),
        bottom: .emu(45_720),
        trailing: .emu(91_440)
    )

    public static func all(_ value: Length) -> SlideInsets {
        SlideInsets(top: value, leading: value, bottom: value, trailing: value)
    }

    public static func symmetric(horizontal: Length = .zero, vertical: Length = .zero) -> SlideInsets {
        SlideInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
    }
}

public struct SlideFrame: Sendable, Hashable, Codable {
    public var origin: SlidePoint
    public var size: SlideSize

    public init(origin: SlidePoint, size: SlideSize) {
        self.origin = origin
        self.size = size
    }

    public init(x: Length, y: Length, width: Length, height: Length) {
        self.origin = SlidePoint(x: x, y: y)
        self.size = SlideSize(width: width, height: height)
    }

    public static let zero = SlideFrame(origin: .zero, size: .zero)

    public static func inches(x: Double, y: Double, width: Double, height: Double) -> SlideFrame {
        SlideFrame(x: .inches(x), y: .inches(y), width: .inches(width), height: .inches(height))
    }

    public static func pt(x: Double, y: Double, width: Double, height: Double) -> SlideFrame {
        SlideFrame(x: .pt(x), y: .pt(y), width: .pt(width), height: .pt(height))
    }

    public static func cm(x: Double, y: Double, width: Double, height: Double) -> SlideFrame {
        SlideFrame(x: .cm(x), y: .cm(y), width: .cm(width), height: .cm(height))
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

    public func inset(by insets: SlideInsets) -> SlideFrame {
        let newWidth = max(.zero, size.width - insets.leading - insets.trailing)
        let newHeight = max(.zero, size.height - insets.top - insets.bottom)
        return SlideFrame(
            x: origin.x + insets.leading,
            y: origin.y + insets.top,
            width: newWidth,
            height: newHeight
        )
    }
}

public struct RotationAngle: Sendable, Hashable, Codable {
    public static let unitsPerDegree: Int32 = 60_000
    public static let fullCircle: Int32 = 21_600_000

    public var sixtiethsOfDegree: Int32

    public init(sixtiethsOfDegree: Int32) {
        let mod = sixtiethsOfDegree % Self.fullCircle
        self.sixtiethsOfDegree = mod < 0 ? mod + Self.fullCircle : mod
    }

    public static let zero = RotationAngle(sixtiethsOfDegree: 0)

    public static func degrees(_ value: Double) -> RotationAngle {
        guard value.isFinite else { return .zero }
        let normalized = value.truncatingRemainder(dividingBy: 360.0)
        let positive = normalized < 0 ? normalized + 360.0 : normalized
        let raw = Int32((positive * Double(unitsPerDegree)).rounded()) % fullCircle
        return RotationAngle(sixtiethsOfDegree: raw)
    }

    public var degrees: Double {
        Double(sixtiethsOfDegree) / Double(Self.unitsPerDegree)
    }
}

@inline(__always)
func clampedInt(_ value: Double, min lower: Int, max upper: Int, fallback: Int = 0) -> Int {
    guard value.isFinite else { return fallback }
    let r = value.rounded()
    if r <= Double(lower) { return lower }
    if r >= Double(upper) { return upper }
    return Int(r)
}

extension Data {
    @inline(__always)
    func withTypedUnsafeBytes<R, E: Error>(
        _ body: (UnsafeRawBufferPointer) throws(E) -> R
    ) throws(E) -> R {
        let outcome: Result<R, E> = self.withUnsafeBytes { rawBuffer in
            do throws(E) {
                return .success(try body(rawBuffer))
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }
}
