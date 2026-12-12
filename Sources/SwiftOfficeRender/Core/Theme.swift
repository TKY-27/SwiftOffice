import SwiftOfficeCore
import Foundation

public struct FontSet: Sendable, Hashable, Codable {
    public var latin: String?
    public var eastAsian: String?
    public var complexScript: String?
    public var symbol: String?

    public init(
        latin: String? = nil,
        eastAsian: String? = nil,
        complexScript: String? = nil,
        symbol: String? = nil
    ) {
        self.latin = latin
        self.eastAsian = eastAsian
        self.complexScript = complexScript
        self.symbol = symbol
    }

    public static func uniform(_ typeface: String) -> FontSet {
        FontSet(latin: typeface, eastAsian: typeface, complexScript: typeface)
    }

    public static func japanese(latin: String = "Helvetica Neue", eastAsian: String = "Hiragino Sans") -> FontSet {
        FontSet(latin: latin, eastAsian: eastAsian)
    }

    public var isEmpty: Bool {
        latin == nil && eastAsian == nil && complexScript == nil && symbol == nil
    }
}

public struct ThemePalette: Sendable, Hashable, Codable {
    public var dark1: SlideColor
    public var light1: SlideColor
    public var dark2: SlideColor
    public var light2: SlideColor
    public var accent1: SlideColor
    public var accent2: SlideColor
    public var accent3: SlideColor
    public var accent4: SlideColor
    public var accent5: SlideColor
    public var accent6: SlideColor
    public var hyperlink: SlideColor
    public var followedHyperlink: SlideColor

    public init(
        dark1: SlideColor = .system(name: "windowText", lastRGB: "000000"),
        light1: SlideColor = .system(name: "window", lastRGB: "FFFFFF"),
        dark2: SlideColor = .hex("0E2841"),
        light2: SlideColor = .hex("E8E8E8"),
        accent1: SlideColor = .hex("156082"),
        accent2: SlideColor = .hex("E97132"),
        accent3: SlideColor = .hex("196B24"),
        accent4: SlideColor = .hex("0F9ED5"),
        accent5: SlideColor = .hex("A02B93"),
        accent6: SlideColor = .hex("4EA72E"),
        hyperlink: SlideColor = .hex("467886"),
        followedHyperlink: SlideColor = .hex("96607D")
    ) {
        self.dark1 = dark1
        self.light1 = light1
        self.dark2 = dark2
        self.light2 = light2
        self.accent1 = accent1
        self.accent2 = accent2
        self.accent3 = accent3
        self.accent4 = accent4
        self.accent5 = accent5
        self.accent6 = accent6
        self.hyperlink = hyperlink
        self.followedHyperlink = followedHyperlink
    }

    public func resolve(_ scheme: SchemeColor, isDarkMaster: Bool = false) -> (UInt8, UInt8, UInt8)? {
        let target: SlideColor
        switch scheme {
        case .dk1: target = dark1
        case .lt1: target = light1
        case .dk2: target = dark2
        case .lt2: target = light2
        case .accent1: target = accent1
        case .accent2: target = accent2
        case .accent3: target = accent3
        case .accent4: target = accent4
        case .accent5: target = accent5
        case .accent6: target = accent6
        case .hlink: target = hyperlink
        case .folHlink: target = followedHyperlink
        case .tx1: target = isDarkMaster ? light1 : dark1
        case .bg1: target = isDarkMaster ? dark1 : light1
        case .tx2: target = isDarkMaster ? light2 : dark2
        case .bg2: target = isDarkMaster ? dark2 : light2
        case .phClr: target = accent1
        }
        guard let hex = target.hexString, hex.count == 6, let val = UInt32(hex, radix: 16) else {
            return nil
        }
        return (UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF))
    }
}

public struct ThemeFonts: Sendable, Hashable, Codable {
    public var major: FontSet
    public var minor: FontSet
    public var majorScriptOverrides: [String: String]
    public var minorScriptOverrides: [String: String]

    public init(
        major: FontSet = FontSet(latin: "Aptos Display"),
        minor: FontSet = FontSet(latin: "Aptos"),
        majorScriptOverrides: [String: String] = ["Jpan": "Yu Gothic Light", "Hans": "DengXian Light", "Hang": "Malgun Gothic"],
        minorScriptOverrides: [String: String] = ["Jpan": "Yu Gothic", "Hans": "DengXian", "Hang": "Malgun Gothic"]
    ) {
        self.major = major
        self.minor = minor
        self.majorScriptOverrides = majorScriptOverrides
        self.minorScriptOverrides = minorScriptOverrides
    }
}

public struct Theme: Sendable, Hashable, Codable {
    public var name: String
    public var palette: ThemePalette
    public var fonts: ThemeFonts
    /// If true, the slide master maps bg1="dk1" and tx1="lt1".
    public var usesDarkMasterBackground: Bool

    public init(
        name: String = "Office Theme",
        palette: ThemePalette = ThemePalette(),
        fonts: ThemeFonts = ThemeFonts(),
        usesDarkMasterBackground: Bool = false
    ) {
        self.name = name
        self.palette = palette
        self.fonts = fonts
        self.usesDarkMasterBackground = usesDarkMasterBackground
    }

    /// Standard modern Office 365 theme (Aptos + modern teal/orange palette).
    public static let office = Theme()

    /// Japanese typography theme declaring Yu Gothic / Hiragino metrics across Latin & East Asian slots.
    public static let japanese = Theme(
        name: "Office Japanese",
        palette: ThemePalette(),
        fonts: ThemeFonts(
            major: FontSet(latin: "Yu Gothic Light", eastAsian: "Yu Gothic Light"),
            minor: FontSet(latin: "Yu Gothic", eastAsian: "Yu Gothic")
        )
    )

    /// High-contrast dark slate theme for executive and technical presentations.
    public static let midnight = Theme(
        name: "Midnight",
        palette: ThemePalette(
            dark1: .hex("0F172A"),
            light1: .hex("F8FAFC"),
            dark2: .hex("1E293B"),
            light2: .hex("CBD5E1"),
            accent1: .hex("38BDF8"),
            accent2: .hex("818CF8"),
            accent3: .hex("34D399"),
            accent4: .hex("FBBF24"),
            accent5: .hex("F472B6"),
            accent6: .hex("A78BFA"),
            hyperlink: .hex("38BDF8"),
            followedHyperlink: .hex("94A3B8")
        ),
        fonts: ThemeFonts(
            major: FontSet(latin: "Helvetica Neue"),
            minor: FontSet(latin: "Helvetica Neue")
        ),
        usesDarkMasterBackground: true
    )
}

/// The 11 standard ECMA-376 slide layouts matching Microsoft PowerPoint's built-in master set.
public enum SlideLayoutKind: Int, Sendable, Hashable, Codable, CaseIterable {
    case titleSlide = 1
    case titleAndContent = 2
    case sectionHeader = 3
    case twoContent = 4
    case comparison = 5
    case titleOnly = 6
    case blank = 7
    case contentWithCaption = 8
    case pictureWithCaption = 9
    case titleAndVerticalText = 10
    case verticalTitleAndText = 11

    public var ooxmlType: String {
        switch self {
        case .titleSlide: return "title"
        case .titleAndContent: return "obj"
        case .sectionHeader: return "secHead"
        case .twoContent: return "twoObj"
        case .comparison: return "twoTxTwoObj"
        case .titleOnly: return "titleOnly"
        case .blank: return "blank"
        case .contentWithCaption: return "objTx"
        case .pictureWithCaption: return "picTx"
        case .titleAndVerticalText: return "vertTx"
        case .verticalTitleAndText: return "vertTitleAndTx"
        }
    }

    public var displayName: String {
        switch self {
        case .titleSlide: return "Title Slide"
        case .titleAndContent: return "Title and Content"
        case .sectionHeader: return "Section Header"
        case .twoContent: return "Two Content"
        case .comparison: return "Comparison"
        case .titleOnly: return "Title Only"
        case .blank: return "Blank"
        case .contentWithCaption: return "Content with Caption"
        case .pictureWithCaption: return "Picture with Caption"
        case .titleAndVerticalText: return "Title and Vertical Text"
        case .verticalTitleAndText: return "Vertical Title and Text"
        }
    }

    public static func from(ooxmlType: String) -> SlideLayoutKind? {
        allCases.first { $0.ooxmlType == ooxmlType }
    }

    public var titlePlaceholderType: String? {
        switch self {
        case .titleSlide: return "ctrTitle"
        case .blank: return nil
        default: return "title"
        }
    }

    /// Default content frame scaled proportionally to `slideSize` (calibrated to 16:9 12,192,000 x 6,858,000 EMU).
    public func defaultContentFrame(for slideSize: SlideSize = .widescreen16x9) -> SlideFrame {
        let sx = Double(slideSize.width.emu) / 12_192_000.0
        let sy = Double(slideSize.height.emu) / 6_858_000.0
        func scaled(x: Int64, y: Int64, cx: Int64, cy: Int64) -> SlideFrame {
            SlideFrame(
                x: .emu(Int64((Double(x) * sx).rounded())),
                y: .emu(Int64((Double(y) * sy).rounded())),
                width: .emu(Int64((Double(cx) * sx).rounded())),
                height: .emu(Int64((Double(cy) * sy).rounded()))
            )
        }
        switch self {
        case .blank:
            return scaled(x: 838_200, y: 609_600, cx: 10_515_600, cy: 5_638_800)
        case .titleSlide:
            return scaled(x: 1_524_000, y: 3_602_038, cx: 9_144_000, cy: 1_655_762)
        case .sectionHeader:
            return scaled(x: 831_850, y: 4_589_463, cx: 10_515_600, cy: 1_500_187)
        case .contentWithCaption, .pictureWithCaption:
            return scaled(x: 4_964_113, y: 457_200, cx: 6_389_687, cy: 5_719_763)
        case .verticalTitleAndText:
            return scaled(x: 838_200, y: 365_125, cx: 7_734_300, cy: 5_811_838)
        default:
            return scaled(x: 838_200, y: 1_825_625, cx: 10_515_600, cy: 4_351_338)
        }
    }

    public func defaultTitleFrame(for slideSize: SlideSize = .widescreen16x9) -> SlideFrame {
        let sx = Double(slideSize.width.emu) / 12_192_000.0
        let sy = Double(slideSize.height.emu) / 6_858_000.0
        func scaled(x: Int64, y: Int64, cx: Int64, cy: Int64) -> SlideFrame {
            SlideFrame(
                x: .emu(Int64((Double(x) * sx).rounded())),
                y: .emu(Int64((Double(y) * sy).rounded())),
                width: .emu(Int64((Double(cx) * sx).rounded())),
                height: .emu(Int64((Double(cy) * sy).rounded()))
            )
        }
        switch self {
        case .titleSlide:
            return scaled(x: 1_524_000, y: 1_122_363, cx: 9_144_000, cy: 2_387_600)
        case .sectionHeader:
            return scaled(x: 831_850, y: 1_709_738, cx: 10_515_600, cy: 2_852_737)
        case .contentWithCaption, .pictureWithCaption:
            return scaled(x: 839_788, y: 457_200, cx: 3_932_237, cy: 1_600_200)
        case .verticalTitleAndText:
            return scaled(x: 8_724_900, y: 365_125, cx: 2_628_900, cy: 5_811_838)
        default:
            return scaled(x: 838_200, y: 365_125, cx: 10_515_600, cy: 1_325_563)
        }
    }
}
