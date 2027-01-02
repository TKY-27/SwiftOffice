import Foundation
import SwiftOfficeCore

// MARK: - ECMA-376 §22.1 Office Math Markup Language (OMML) AST

/// Fraction rendering style (`m:type` inside `m:fPr`, ECMA-376 §22.1.2.36).
public enum OMMLFractionType: String, Sendable, Hashable, Codable, CaseIterable {
    case bar
    case linear = "lin"
    case skewed = "skw"
    case noBar
}

/// Limit placement mode for N-ary operators (`m:limLoc` inside `m:naryPr`, ECMA-376 §22.1.2.59).
public enum OMMLLimitLocation: String, Sendable, Hashable, Codable, CaseIterable {
    case underOver = "undOvr"
    case subSup
}

/// Horizontal bar placement (`m:pos` inside `m:barPr`, ECMA-376 §22.1.2.83).
public enum OMMLBarPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case top
    case bottom = "bot"
}

/// Grouping character placement (`m:pos` / `m:vertJc` inside `m:groupChrPr`, ECMA-376 §22.1.2.42).
public enum OMMLGroupCharPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case top
    case bottom = "bot"
}

/// Styling properties for an OMML math run (`m:rPr`, ECMA-376 §22.1.2.91).
public struct OMMLRunStyle: Sendable, Hashable, Codable {
    public var isNormalText: Bool
    public var isBold: Bool
    public var isItalic: Bool?
    public var script: String?
    public var styleCode: String?

    public init(
        isNormalText: Bool = false,
        isBold: Bool = false,
        isItalic: Bool? = nil,
        script: String? = nil,
        styleCode: String? = nil
    ) {
        self.isNormalText = isNormalText
        self.isBold = isBold || styleCode == "b" || styleCode == "bi"
        if let isItalic {
            self.isItalic = isItalic
        } else if styleCode == "b" || styleCode == "p" {
            self.isItalic = false
        } else if styleCode == "i" || styleCode == "bi" {
            self.isItalic = true
        } else {
            self.isItalic = nil
        }
        self.script = script
        self.styleCode = styleCode
    }

    public var isDefault: Bool {
        !isNormalText && !isBold && isItalic == nil && script == nil && styleCode == nil
    }
}

/// Box and border-box properties (`m:box` / `m:borderBox`, ECMA-376 §22.1.2.11 & §22.1.2.14).
public struct OMMLBoxOptions: Sendable, Hashable, Codable {
    public var isBordered: Bool
    public var hidesTop: Bool
    public var hidesBottom: Bool
    public var hidesLeft: Bool
    public var hidesRight: Bool
    public var hasHorizontalStrike: Bool
    public var hasVerticalStrike: Bool
    public var hasStrikeBottomLeftToTopRight: Bool
    public var hasStrikeTopLeftToBottomRight: Bool

    public init(
        isBordered: Bool = false,
        hidesTop: Bool = false,
        hidesBottom: Bool = false,
        hidesLeft: Bool = false,
        hidesRight: Bool = false,
        hasHorizontalStrike: Bool = false,
        hasVerticalStrike: Bool = false,
        hasStrikeBottomLeftToTopRight: Bool = false,
        hasStrikeTopLeftToBottomRight: Bool = false
    ) {
        self.isBordered = isBordered
        self.hidesTop = hidesTop
        self.hidesBottom = hidesBottom
        self.hidesLeft = hidesLeft
        self.hidesRight = hidesRight
        self.hasHorizontalStrike = hasHorizontalStrike
        self.hasVerticalStrike = hasVerticalStrike
        self.hasStrikeBottomLeftToTopRight = hasStrikeBottomLeftToTopRight
        self.hasStrikeTopLeftToBottomRight = hasStrikeTopLeftToBottomRight
    }

    public var usesBorderBoxElement: Bool {
        isBordered || hidesTop || hidesBottom || hidesLeft || hidesRight
            || hasHorizontalStrike || hasVerticalStrike
            || hasStrikeBottomLeftToTopRight || hasStrikeTopLeftToBottomRight
    }
}

/// Phantom visibility and metric suppression flags (`m:phantPr`, ECMA-376 §22.1.2.82).
public struct OMMLPhantomOptions: Sendable, Hashable, Codable {
    public var isVisible: Bool
    public var hasZeroWidth: Bool
    public var hasZeroAscent: Bool
    public var hasZeroDescent: Bool

    public init(
        isVisible: Bool = false,
        hasZeroWidth: Bool = false,
        hasZeroAscent: Bool = false,
        hasZeroDescent: Bool = false
    ) {
        self.isVisible = isVisible
        self.hasZeroWidth = hasZeroWidth
        self.hasZeroAscent = hasZeroAscent
        self.hasZeroDescent = hasZeroDescent
    }

    public static let fullPhantom = OMMLPhantomOptions(isVisible: false)
    public static let horizontalPhantom = OMMLPhantomOptions(isVisible: false, hasZeroAscent: true, hasZeroDescent: true)
    public static let verticalPhantom = OMMLPhantomOptions(isVisible: false, hasZeroWidth: true)
    public static let smash = OMMLPhantomOptions(isVisible: true, hasZeroAscent: true, hasZeroDescent: true)
}

/// Complete 19-construct Office Math Markup Language (OMML) syntax tree node.
public indirect enum OMMLNode: Sendable, Hashable, Codable {
    /// 1. Math text/symbol run (`m:r`).
    case run(text: String, style: OMMLRunStyle)
    /// 2. Fraction (`m:f`): stacked bar, linear, skewed, or no-bar (binomial-style).
    case fraction(numerator: [OMMLNode], denominator: [OMMLNode], type: OMMLFractionType)
    /// 3. Post-superscript (`m:sSup`).
    case superscript(base: [OMMLNode], sup: [OMMLNode])
    /// 4. Post-subscript (`m:sSub`).
    case subscriptNode(base: [OMMLNode], sub: [OMMLNode])
    /// 5. Combined post-subscript and post-superscript (`m:sSubSup`).
    case subSuperscript(base: [OMMLNode], sub: [OMMLNode], sup: [OMMLNode])
    /// 6. Pre-subscript and pre-superscript (`m:sPre`).
    case preSubSuperscript(sub: [OMMLNode], sup: [OMMLNode], base: [OMMLNode])
    /// 7. Radical / nth-root (`m:rad`).
    case radical(degree: [OMMLNode]?, radicand: [OMMLNode])
    /// 8. N-ary operator such as sum, product, integral, union, intersection (`m:nary`).
    case nary(
        symbol: String = "∑",
        sub: [OMMLNode]? = nil,
        sup: [OMMLNode]? = nil,
        body: [OMMLNode],
        limitLocation: OMMLLimitLocation = .underOver
    )
    /// 9. Stretchy delimiter group (`m:d`).
    case delimiter(
        open: String = "(",
        close: String = ")",
        separator: String = "|",
        elements: [[OMMLNode]]
    )
    /// 10. 2D Matrix (`m:m` / `m:mr`).
    case matrix(rows: [[[OMMLNode]]])
    /// 11. Aligned equation array (`m:eqArr`).
    case equationArray(equations: [[OMMLNode]])
    /// 12. Mathematical function application (`m:func`).
    case functionApply(name: [OMMLNode], argument: [OMMLNode])
    /// 13. Lower-limit operator (`m:limLow`).
    case limitLower(base: [OMMLNode], limit: [OMMLNode])
    /// 14. Upper-limit operator (`m:limUpp`).
    case limitUpper(base: [OMMLNode], limit: [OMMLNode])
    /// 15. Diacritical accent (`m:acc`).
    case accent(character: String, base: [OMMLNode])
    /// 16. Overbar or underbar (`m:bar`).
    case bar(position: OMMLBarPosition, base: [OMMLNode])
    /// 17. Logical or bordered enclosure (`m:box` / `m:borderBox`).
    case box(options: OMMLBoxOptions, base: [OMMLNode])
    /// 18. Horizontal grouping brace/bracket (`m:groupChr`).
    case groupChar(
        character: String,
        position: OMMLGroupCharPosition,
        verticalJustification: OMMLGroupCharPosition?,
        base: [OMMLNode]
    )
    /// 19. Metric/visibility phantom (`m:phant`).
    case phantom(options: OMMLPhantomOptions, base: [OMMLNode])

    // MARK: - Ergonomic Constructors

    public static func run(_ text: String) -> OMMLNode {
        .run(text: text, style: OMMLRunStyle())
    }

    public static func normalText(_ text: String) -> OMMLNode {
        .run(text: text, style: OMMLRunStyle(isNormalText: true))
    }

    public static func fraction(
        _ numerator: [OMMLNode],
        _ denominator: [OMMLNode],
        type: OMMLFractionType = .bar
    ) -> OMMLNode {
        .fraction(numerator: numerator, denominator: denominator, type: type)
    }

    public static func box(isBordered: Bool = false, base: [OMMLNode]) -> OMMLNode {
        .box(options: OMMLBoxOptions(isBordered: isBordered), base: base)
    }

    public static func groupChar(
        character: String = "\u{23DF}",
        position: OMMLGroupCharPosition = .bottom,
        base: [OMMLNode]
    ) -> OMMLNode {
        .groupChar(character: character, position: position, verticalJustification: nil, base: base)
    }

    public static func phantom(
        isVisible: Bool = false,
        hasZeroWidth: Bool = false,
        hasZeroAscent: Bool = false,
        hasZeroDescent: Bool = false,
        base: [OMMLNode]
    ) -> OMMLNode {
        .phantom(
            options: OMMLPhantomOptions(
                isVisible: isVisible,
                hasZeroWidth: hasZeroWidth,
                hasZeroAscent: hasZeroAscent,
                hasZeroDescent: hasZeroDescent
            ),
            base: base
        )
    }
}
