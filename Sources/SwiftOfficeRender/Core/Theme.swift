import SwiftOfficeCore
import Foundation

/// Font names by script. A `nil` name is inherited, in the end from the theme.
///
/// A name can also refer to the theme: `+mj-lt` is its heading font and `+mn-lt` its body font.
public struct FontSet: Sendable, Hashable, Codable {
    /// For Latin, Greek and Cyrillic text.
    public var latin: String?
    /// For Chinese, Japanese and Korean text.
    public var eastAsian: String?
    /// For scripts such as Arabic, Hebrew and Thai.
    public var complexScript: String?
    /// For characters of symbol fonts.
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

    /// One font for Latin, East Asian and complex scripts.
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

/// The twelve colors of a theme. Text and backgrounds use dark 1 and 2 and light 1 and 2.
public struct ThemePalette: Sendable, Hashable, Codable {
    public var dark1: OfficeColor
    public var light1: OfficeColor
    public var dark2: OfficeColor
    public var light2: OfficeColor
    public var accent1: OfficeColor
    public var accent2: OfficeColor
    public var accent3: OfficeColor
    public var accent4: OfficeColor
    public var accent5: OfficeColor
    public var accent6: OfficeColor
    public var hyperlink: OfficeColor
    public var followedHyperlink: OfficeColor

    public init(
        dark1: OfficeColor = .system(name: "windowText", lastRGB: "000000"),
        light1: OfficeColor = .system(name: "window", lastRGB: "FFFFFF"),
        dark2: OfficeColor = .hex("0E2841"),
        light2: OfficeColor = .hex("E8E8E8"),
        accent1: OfficeColor = .hex("156082"),
        accent2: OfficeColor = .hex("E97132"),
        accent3: OfficeColor = .hex("196B24"),
        accent4: OfficeColor = .hex("0F9ED5"),
        accent5: OfficeColor = .hex("A02B93"),
        accent6: OfficeColor = .hex("4EA72E"),
        hyperlink: OfficeColor = .hex("467886"),
        followedHyperlink: OfficeColor = .hex("96607D")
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

    package func rawEntry(for scheme: SchemeColor, isDarkMaster: Bool) -> OfficeColor {
        switch scheme {
        case .dark1: return dark1
        case .light1: return light1
        case .dark2: return dark2
        case .light2: return light2
        case .accent1: return accent1
        case .accent2: return accent2
        case .accent3: return accent3
        case .accent4: return accent4
        case .accent5: return accent5
        case .accent6: return accent6
        case .hyperlink: return hyperlink
        case .followedHyperlink: return followedHyperlink
        case .text1: return isDarkMaster ? light1 : dark1
        case .background1: return isDarkMaster ? dark1 : light1
        case .text2: return isDarkMaster ? light2 : dark2
        case .background2: return isDarkMaster ? dark2 : light2
        case .placeholder: return accent1
        }
    }

    /// The red, green and blue that a theme color stands for, or `nil` when the entry is not a readable color. With
    /// `isDarkMaster`, text colors and background colors are swapped.
    public func resolve(_ scheme: SchemeColor, isDarkMaster: Bool = false) -> (UInt8, UInt8, UInt8)? {
        let target = rawEntry(for: scheme, isDarkMaster: isDarkMaster)
        guard let rgb = resolveSlideColor(target, isDarkMaster: isDarkMaster, allowPhClr: true) else {
            return nil
        }
        let r = UInt8(clampedInt((rgb.r * 255.0).rounded(), min: 0, max: 255))
        let g = UInt8(clampedInt((rgb.g * 255.0).rounded(), min: 0, max: 255))
        let b = UInt8(clampedInt((rgb.b * 255.0).rounded(), min: 0, max: 255))
        return (r, g, b)
    }
}

/// The fonts of a theme. Headings use `major`, all other text uses `minor`.
public struct ThemeFonts: Sendable, Hashable, Codable {
    public var major: FontSet
    public var minor: FontSet
    /// Heading fonts for single scripts, keyed by ISO 15924 code, such as `Jpan`, `Hans`, `Hant` or `Hang`.
    public var majorScriptOverrides: [String: String]
    /// Body fonts for single scripts, keyed like `majorScriptOverrides`.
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

    package func resolvedEastAsian(major isMajor: Bool, language: String? = nil) -> String? {
        let set = isMajor ? major : minor
        if let ea = set.eastAsian?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ea.isEmpty, !ea.hasPrefix("+") {
            return ea
        }
        let overrides = isMajor ? majorScriptOverrides : minorScriptOverrides
        if let lang = language?.lowercased(), !lang.isEmpty {
            let preferredScript: String? = if lang.hasPrefix("ja") {
                "Jpan"
            } else if lang.contains("hant") || lang.contains("tw") || lang.contains("hk") || lang.contains("mo") {
                "Hant"
            } else if lang.hasPrefix("zh") {
                "Hans"
            } else if lang.hasPrefix("ko") {
                "Hang"
            } else {
                nil
            }
            if let script = preferredScript,
               let hit = overrides[script]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !hit.isEmpty {
                return hit
            }
        }
        for script in ["Jpan", "Hans", "Hant", "Hang"] {
            if let hit = overrides[script]?.trimmingCharacters(in: .whitespacesAndNewlines), !hit.isEmpty {
                return hit
            }
        }
        return nil
    }

    /// The theme's font for Arabic, Hebrew, Thai and other shaped scripts.
    package func resolvedComplexScript(major isMajor: Bool, language: String? = nil) -> String? {
        let set = isMajor ? major : minor
        if let own = set.complexScript?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty, !own.hasPrefix("+") { return own }
        let script = switch language?.prefix(2).lowercased() {
        case "he", "iw", "yi": "Hebr"
        case "th": "Thai"
        case "hi", "mr", "ne", "sa": "Deva"
        default: "Arab"
        }
        let fonts = isMajor ? majorScriptOverrides : minorScriptOverrides
        return fonts[script].flatMap { $0.isEmpty ? nil : $0 }
    }

    package func resolveTypefaceToken(_ token: String?, language: String? = nil) -> String? {
        guard let raw = token?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard raw.hasPrefix("+mj") || raw.hasPrefix("+mn") else { return raw }
        let isMajor = raw.hasPrefix("+mj")
        let set = isMajor ? major : minor
        if raw.hasSuffix("-ea") {
            return resolvedEastAsian(major: isMajor, language: language)
        }
        if raw.hasSuffix("-cs") {
            return resolvedComplexScript(major: isMajor, language: language) ?? set.latin
        }
        return set.latin
    }
}

/// Colors and fonts that a whole presentation shares.
public struct Theme: Sendable, Hashable, Codable {
    public var name: String
    public var palette: ThemePalette
    public var fonts: ThemeFonts
    /// If `true`, slides have the dark colors of the palette as background and the light ones as text.
    public var usesDarkMasterBackground: Bool
    package var colorMap: [SchemeColor: SchemeColor]?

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

    /// The default theme of current Office versions, with the Aptos fonts.
    public static let office = Theme()

    /// The Office colors with Yu Gothic for Latin and Japanese text.
    public static let japanese = Theme(
        name: "Office Japanese",
        palette: ThemePalette(),
        fonts: ThemeFonts(
            major: FontSet(latin: "Yu Gothic Light", eastAsian: "Yu Gothic Light"),
            minor: FontSet(latin: "Yu Gothic", eastAsian: "Yu Gothic")
        )
    )

    /// Light text on a dark blue background.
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

/// The built-in slide layouts of PowerPoint. The layout decides which placeholders a slide has and where they are.
public enum SlideLayoutKind: String, Sendable, Hashable, Codable, CaseIterable {
    case titleSlide
    case titleAndContent
    case sectionHeader
    case twoContent
    case comparison
    case titleOnly
    case blank
    case contentWithCaption
    case pictureWithCaption
    case titleAndVerticalText
    case verticalTitleAndText

    /// The number in the name of the layout file, from 1: `slideLayout1.xml` is the title slide.
    package var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }

    /// Name of the layout type in the file format, such as `twoObj`.
    package var ooxmlType: String {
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

    /// The layout for a type name of the file format, or `nil` when it is not a built-in one.
    package static func from(ooxmlType: String) -> SlideLayoutKind? {
        allCases.first { $0.ooxmlType == ooxmlType }
    }

    /// Where the layout puts its main content, scaled to the slide size.
    public func defaultContentFrame(for slideSize: OfficeSize = .widescreen16x9) -> OfficeFrame {
        let sx = Double(slideSize.width.emu) / 12_192_000.0
        let sy = Double(slideSize.height.emu) / 6_858_000.0
        func scaled(x: Int64, y: Int64, cx: Int64, cy: Int64) -> OfficeFrame {
            OfficeFrame(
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

    /// Where the layout puts the title, scaled to the slide size.
    public func defaultTitleFrame(for slideSize: OfficeSize = .widescreen16x9) -> OfficeFrame {
        let sx = Double(slideSize.width.emu) / 12_192_000.0
        let sy = Double(slideSize.height.emu) / 6_858_000.0
        func scaled(x: Int64, y: Int64, cx: Int64, cy: Int64) -> OfficeFrame {
            OfficeFrame(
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
