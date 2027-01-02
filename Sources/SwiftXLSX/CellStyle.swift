import Foundation
import SwiftOfficeCore

struct CellStyleFontSnapshot: Hashable, Sendable {
    let fontName: String?
    let fontSize: Double?
    let fontColor: OfficeColor?
    let isBold: Bool
    let isItalic: Bool
    let isUnderlined: Bool
    let isStrikethrough: Bool
}

struct CellStyleAlignmentSnapshot: Hashable, Sendable {
    let alignment: CellStyle.Alignment?
    let verticalAlignment: CellStyle.VerticalAlignment?
    let wrapsText: Bool
    let shrinksToFit: Bool
    let indent: Int?
    let textRotation: Int?
}

struct CellStyleSnapshot: Hashable, Sendable {
    let font: CellStyleFontSnapshot
    let backgroundColor: OfficeColor?
    let borders: CellBorders?
    let alignment: CellStyleAlignmentSnapshot
    let protection: CellProtection?
    let numberFormat: String?
}

struct ParentStyle: Sendable, Equatable {
    let xf: SwiftOfficeCore.XMLElement
    let format: String?
    let font: SwiftOfficeCore.XMLElement?
    let fill: SwiftOfficeCore.XMLElement?
    let border: SwiftOfficeCore.XMLElement?
}

struct StyleProvenance: Sendable {
    let xfIndex: Int
    let xfElement: SwiftOfficeCore.XMLElement
    let fontElement: SwiftOfficeCore.XMLElement?
    let fillElement: SwiftOfficeCore.XMLElement?
    let borderElement: SwiftOfficeCore.XMLElement?
    let baseline: CellStyleSnapshot
    var parent: ParentStyle?
    /// Only for a `dxf` element.
    var differential: DifferentialFormat?
    var home: SpreadsheetImport?

}

extension CellStyle {
    /// What the `dxf` element of this style says beyond its properties, with the changes since it was read.
    var differentialFormat: DifferentialFormat? {
        guard let differential = sourceProvenance?.differential else { return nil }
        let current = differential.current(for: self)
        return current.isCoveredByStyle ? nil : current
    }
}

extension StyleProvenance {
    /// For a style from JSON.
    init(_ format: DifferentialFormat, of style: CellStyle) {
        self.init(
            xfIndex: -1, xfElement: SwiftOfficeCore.XMLElement("dxf"), fontElement: nil, fillElement: nil, borderElement: nil,
            baseline: style.snapshot, differential: format
        )
    }
}

/// Font, fill, borders, alignment and number format of a cell. `nil` means the default of the workbook. A cell read
/// from a file has the values of its file instead, such as Calibri, 11 and `General`.
///
/// Colors are six hexadecimal digits with an optional `#`, such as `"4472C4"`. `validate()` reports others, and saving
/// throws for them.
public struct CellStyle: Hashable, Sendable, Codable {
    /// Horizontal position of the content.
    ///
    /// `fill` repeats the content across the cell. `centerContinuous` centers it over the empty cells to the right as
    /// well. `distributed` spreads the words of every line.
    public enum Alignment: String, Sendable, Codable {
        case left, center, right, fill, centerContinuous, distributed
        case justified = "justify"
    }

    /// Vertical position of the content.
    public enum VerticalAlignment: String, Sendable, Codable {
        case top, center, bottom, distributed
        case justified = "justify"
    }

    private enum CodingKeys: String, CodingKey {
        case fontName, fontSize, fontColor, backgroundColor
        case isBold, isItalic, isUnderlined, isStrikethrough
        case wrapsText, shrinksToFit, alignment, verticalAlignment
        case indent, textRotation, borders, protection, numberFormat
    }

    private struct Fields: Sendable {
        var fontName: String?
        var fontSize: Double?
        var fontColor: OfficeColor?
        var backgroundColor: OfficeColor?
        var isBold = false
        var isItalic = false
        var isUnderlined = false
        var isStrikethrough = false
        var wrapsText = false
        var shrinksToFit = false
        var alignment: Alignment?
        var verticalAlignment: VerticalAlignment?
        var indent: Int?
        var textRotation: Int?
        var borders: CellBorders?
        var protection: CellProtection?
        var numberFormat: String?
        var sourceProvenance: StyleProvenance?
    }

    /// `@unchecked` is sound: `fields` is only mutated through `mutate`, after `isKnownUniquelyReferenced`.
    private final class Storage: @unchecked Sendable {
        var fields: Fields
        init(_ fields: Fields) { self.fields = fields }
    }

    private static let defaultStorage = Storage(Fields())
    private var storage: Storage

    private mutating func mutate(_ body: (inout Fields) -> Void) {
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage.fields) }
        body(&storage.fields)
    }

    public var fontName: String? {
        get { storage.fields.fontName }
        set { mutate { $0.fontName = newValue } }
    }
    /// In points, from 1 to 409. Saving throws for other values.
    public var fontSize: Double? {
        get { storage.fields.fontSize }
        set { mutate { $0.fontSize = newValue } }
    }
    public var fontColor: OfficeColor? {
        get { storage.fields.fontColor }
        set { mutate { $0.fontColor = newValue } }
    }
    /// Fills the whole cell.
    public var backgroundColor: OfficeColor? {
        get { storage.fields.backgroundColor }
        set { mutate { $0.backgroundColor = newValue } }
    }
    public var isBold: Bool {
        get { storage.fields.isBold }
        set { mutate { $0.isBold = newValue } }
    }
    public var isItalic: Bool {
        get { storage.fields.isItalic }
        set { mutate { $0.isItalic = newValue } }
    }
    public var isUnderlined: Bool {
        get { storage.fields.isUnderlined }
        set { mutate { $0.isUnderlined = newValue } }
    }
    public var isStrikethrough: Bool {
        get { storage.fields.isStrikethrough }
        set { mutate { $0.isStrikethrough = newValue } }
    }
    /// Breaks long text into lines. Excel also needs it to show the line breaks in a text.
    public var wrapsText: Bool {
        get { storage.fields.wrapsText }
        set { mutate { $0.wrapsText = newValue } }
    }
    /// Makes the text smaller to fit the column.
    public var shrinksToFit: Bool {
        get { storage.fields.shrinksToFit }
        set { mutate { $0.shrinksToFit = newValue } }
    }
    /// `nil` puts text on the left, numbers and dates on the right, and TRUE, FALSE and errors in the middle.
    public var alignment: Alignment? {
        get { storage.fields.alignment }
        set { mutate { $0.alignment = newValue } }
    }
    /// `nil` means bottom.
    public var verticalAlignment: VerticalAlignment? {
        get { storage.fields.verticalAlignment }
        set { mutate { $0.verticalAlignment = newValue } }
    }
    /// Distance from the edge in steps of about three spaces.
    public var indent: Int? {
        get { storage.fields.indent }
        set { mutate { $0.indent = newValue } }
    }
    /// Degrees from -90 to 90. Positive values turn the text counterclockwise. 255 puts upright letters below each
    /// other. Saving throws for other values.
    public var textRotation: Int? {
        get { storage.fields.textRotation }
        set { mutate { $0.textRotation = newValue } }
    }
    public var borders: CellBorders? {
        get { storage.fields.borders }
        set { mutate { $0.borders = newValue } }
    }
    /// Only has an effect when the sheet is protected in Excel.
    public var protection: CellProtection? {
        get { storage.fields.protection }
        set { mutate { $0.protection = newValue } }
    }
    /// Excel format code, such as `0.00`, `#,##0`, `0.0%`, `yyyy-mm-dd` or `@` for text. Up to four sections, separated
    /// by semicolons: positive, negative, zero, text. `nil` means General. A date without a date format gets
    /// `yyyy-mm-dd hh:mm:ss`.
    public var numberFormat: String? {
        get { storage.fields.numberFormat }
        set { mutate { $0.numberFormat = newValue } }
    }
    var sourceProvenance: StyleProvenance? {
        get { storage.fields.sourceProvenance }
        set { mutate { $0.sourceProvenance = newValue } }
    }

    public init(
        fontName: String? = nil,
        fontSize: Double? = nil,
        fontColor: OfficeColor? = nil,
        backgroundColor: OfficeColor? = nil,
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderlined: Bool = false,
        isStrikethrough: Bool = false,
        wrapsText: Bool = false,
        shrinksToFit: Bool = false,
        alignment: Alignment? = nil,
        verticalAlignment: VerticalAlignment? = nil,
        indent: Int? = nil,
        textRotation: Int? = nil,
        borders: CellBorders? = nil,
        protection: CellProtection? = nil,
        numberFormat: String? = nil
    ) {
        let fields = Fields(
            fontName: fontName, fontSize: fontSize, fontColor: fontColor, backgroundColor: backgroundColor,
            isBold: isBold, isItalic: isItalic, isUnderlined: isUnderlined, isStrikethrough: isStrikethrough,
            wrapsText: wrapsText, shrinksToFit: shrinksToFit,
            alignment: alignment, verticalAlignment: verticalAlignment, indent: indent, textRotation: textRotation,
            borders: (borders?.isEmpty == true) ? nil : borders, protection: protection, numberFormat: numberFormat
        )
        storage = Self.isDefault(fields) ? Self.defaultStorage : Storage(fields)
    }

    private static func isDefault(_ fields: Fields) -> Bool {
        fields.fontName == nil && fields.fontSize == nil && fields.fontColor == nil && fields.backgroundColor == nil
            && !fields.isBold && !fields.isItalic && !fields.isUnderlined && !fields.isStrikethrough
            && !fields.wrapsText && !fields.shrinksToFit && fields.alignment == nil && fields.verticalAlignment == nil
            && fields.indent == nil && fields.textRotation == nil && fields.borders == nil
            && fields.protection == nil && fields.numberFormat == nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        storage = Storage(Fields(
            fontName: try container.decodeIfPresent(String.self, forKey: .fontName),
            fontSize: try container.decodeIfPresent(Double.self, forKey: .fontSize),
            fontColor: try container.decodeIfPresent(OfficeColor.self, forKey: .fontColor),
            backgroundColor: try container.decodeIfPresent(OfficeColor.self, forKey: .backgroundColor),
            isBold: try container.decode(Bool.self, forKey: .isBold),
            isItalic: try container.decode(Bool.self, forKey: .isItalic),
            isUnderlined: try container.decode(Bool.self, forKey: .isUnderlined),
            isStrikethrough: try container.decode(Bool.self, forKey: .isStrikethrough),
            wrapsText: try container.decode(Bool.self, forKey: .wrapsText),
            shrinksToFit: try container.decode(Bool.self, forKey: .shrinksToFit),
            alignment: try container.decodeIfPresent(Alignment.self, forKey: .alignment),
            verticalAlignment: try container.decodeIfPresent(VerticalAlignment.self, forKey: .verticalAlignment),
            indent: try container.decodeIfPresent(Int.self, forKey: .indent),
            textRotation: try container.decodeIfPresent(Int.self, forKey: .textRotation),
            borders: try container.decodeIfPresent(CellBorders.self, forKey: .borders),
            protection: try container.decodeIfPresent(CellProtection.self, forKey: .protection),
            numberFormat: try container.decodeIfPresent(String.self, forKey: .numberFormat)
        ))
    }

    public func encode(to encoder: any Encoder) throws {
        let fields = storage.fields
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(fields.fontName, forKey: .fontName)
        try container.encodeIfPresent(fields.fontSize, forKey: .fontSize)
        try container.encodeIfPresent(fields.fontColor, forKey: .fontColor)
        try container.encodeIfPresent(fields.backgroundColor, forKey: .backgroundColor)
        try container.encode(fields.isBold, forKey: .isBold)
        try container.encode(fields.isItalic, forKey: .isItalic)
        try container.encode(fields.isUnderlined, forKey: .isUnderlined)
        try container.encode(fields.isStrikethrough, forKey: .isStrikethrough)
        try container.encode(fields.wrapsText, forKey: .wrapsText)
        try container.encode(fields.shrinksToFit, forKey: .shrinksToFit)
        try container.encodeIfPresent(fields.alignment, forKey: .alignment)
        try container.encodeIfPresent(fields.verticalAlignment, forKey: .verticalAlignment)
        try container.encodeIfPresent(fields.indent, forKey: .indent)
        try container.encodeIfPresent(fields.textRotation, forKey: .textRotation)
        try container.encodeIfPresent(fields.borders, forKey: .borders)
        try container.encodeIfPresent(fields.protection, forKey: .protection)
        try container.encodeIfPresent(fields.numberFormat, forKey: .numberFormat)
    }

    var fontSnapshot: CellStyleFontSnapshot {
        let fields = storage.fields
        return CellStyleFontSnapshot(
            fontName: fields.fontName, fontSize: fields.fontSize, fontColor: fields.fontColor,
            isBold: fields.isBold, isItalic: fields.isItalic,
            isUnderlined: fields.isUnderlined, isStrikethrough: fields.isStrikethrough
        )
    }

    var alignmentSnapshot: CellStyleAlignmentSnapshot {
        let fields = storage.fields
        return CellStyleAlignmentSnapshot(
            alignment: fields.alignment, verticalAlignment: fields.verticalAlignment,
            wrapsText: fields.wrapsText, shrinksToFit: fields.shrinksToFit,
            indent: fields.indent, textRotation: fields.textRotation
        )
    }

    var snapshot: CellStyleSnapshot {
        let fields = storage.fields
        return CellStyleSnapshot(
            font: fontSnapshot,
            backgroundColor: fields.backgroundColor,
            borders: (fields.borders?.isEmpty == true) ? nil : fields.borders,
            alignment: alignmentSnapshot,
            protection: fields.protection,
            numberFormat: fields.numberFormat
        )
    }

    /// True when both values share one storage box (same `xf` on read, or untouched copies).
    func sharesStorage(with other: CellStyle) -> Bool { storage === other.storage }

    var storageIdentity: ObjectIdentifier { ObjectIdentifier(storage) }

    var isDefaultStorage: Bool { storage === Self.defaultStorage }

    var hasThemeColor: Bool {
        if storage === Self.defaultStorage { return false }
        let fields = storage.fields
        if fields.fontColor?.needsTheme == true || fields.backgroundColor?.needsTheme == true { return true }
        guard let b = fields.borders else { return false }
        return b.left?.color?.needsTheme == true
            || b.right?.color?.needsTheme == true
            || b.top?.color?.needsTheme == true
            || b.bottom?.color?.needsTheme == true
            || b.diagonal?.color?.needsTheme == true
    }

    var firstInvalidColorValue: String? {
        if storage === Self.defaultStorage { return nil }
        let fields = storage.fields
        if let bad = fields.fontColor?.invalidValue { return bad }
        if let bad = fields.backgroundColor?.invalidValue { return bad }
        guard let b = fields.borders else { return nil }
        return b.left?.color?.invalidValue
            ?? b.right?.color?.invalidValue
            ?? b.top?.color?.invalidValue
            ?? b.bottom?.color?.invalidValue
            ?? b.diagonal?.color?.invalidValue
    }

    func hasSameSourceStyle(as other: CellStyle) -> Bool {
        if storage === other.storage { return true }
        guard self == other else { return false }
        let lhs = sourceProvenance, rhs = other.sourceProvenance
        return lhs?.home === rhs?.home && lhs?.xfIndex == rhs?.xfIndex && lhs?.xfElement == rhs?.xfElement && lhs?.parent == rhs?.parent
            && lhs?.fontElement == rhs?.fontElement && lhs?.fillElement == rhs?.fillElement && lhs?.borderElement == rhs?.borderElement
    }

    public static func == (lhs: CellStyle, rhs: CellStyle) -> Bool {
        lhs.storage === rhs.storage || lhs.snapshot == rhs.snapshot
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(snapshot)
    }
}
