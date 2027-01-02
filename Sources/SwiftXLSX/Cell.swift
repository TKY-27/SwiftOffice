import Foundation
import SwiftOfficeCore

/// Value, formula, and formatting of a single worksheet cell. Expressible as a literal (`"Item"`, `12`, `1.5`, `true`).
///
/// `==` compares value, style, formula, link and phonetic text.
public struct Cell: Sendable, Hashable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
                    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    /// For a formula, the last cached or evaluated result, or `.blank` when not yet evaluated.
    public var value: CellValue {
        didSet {
            hasOutdatedValue = false
            if value != oldValue {
                isSpilledValue = false
                richError = nil
            }
        }
    }
    /// True for a value that belongs to the formula of another cell, which filled several cells at once. Setting another
    /// value ends that.
    public package(set) var isSpilledValue: Bool = false
    public var style: CellStyle
    /// Formula in English notation with commas, such as `SUM(A1:B2)`. The initializer removes a leading `=`; it is also
    /// allowed here. Assigning a formula enables dynamic arrays, even for a cell imported with a plain or
    /// fixed array formula. Call `Workbook.recalculate()` to fill in `value`.
    public var formula: String? {
        didSet {
            if let formula, formula.hasPrefix("=") { self.formula = String(formula.dropFirst()) }
            if !formula.isExactly(oldValue) {
                hasOutdatedValue = formula != nil && value != .blank
                hasImportedFormula = false
            }
            usesImplicitIntersection = false
            legacyArrayRange = nil
            if formula != nil { isSpilledValue = false }
        }
    }
    /// Plain formulas imported from pre-dynamic-array formats use Excel's scalar evaluation rules.
    package var usesImplicitIntersection = false
    /// The formula was set after the value, so the value is the result of something else.
    private(set) var hasOutdatedValue = false
    /// The formula is one that a program saved in a file, so it is correct even if this package cannot read it.
    var hasImportedFormula = false
    /// Rarely-set properties, boxed so a plain cell stays a few words wide. `nil` when all of them are `nil`.
    private var extras: Extras?

    /// Copy-on-write box for the rare properties. `@unchecked` is sound: fields are only mutated in
    /// `updateExtras`, after `isKnownUniquelyReferenced`.
    private final class Extras: @unchecked Sendable {
        var hyperlink: String?
        var phoneticText: String?
        var spillTargetRange: CellRange?
        var legacyArrayRange: CellRange?
        var lostLegacyFormula = false
        var richError: RichError?
        var richTextSI: SwiftOfficeCore.XMLElement?

        init() {}

        init(copying other: Extras) {
            hyperlink = other.hyperlink
            phoneticText = other.phoneticText
            spillTargetRange = other.spillTargetRange
            legacyArrayRange = other.legacyArrayRange
            lostLegacyFormula = other.lostLegacyFormula
            richError = other.richError
            richTextSI = other.richTextSI
        }

        var isEmpty: Bool {
            hyperlink == nil && phoneticText == nil && spillTargetRange == nil
                && legacyArrayRange == nil && richError == nil && richTextSI == nil && !lostLegacyFormula
        }
    }

    /// Plain and fixed array formulas only come from files.
    var isFormulaFromFile: Bool { hasImportedFormula || usesImplicitIntersection || legacyArrayRange != nil }
    /// Whether the value is the last known result of the formula.
    var hasSavedResult: Bool { isFormulaFromFile || !hasOutdatedValue }

    /// Changes the names in the formula. It stays what it was otherwise, with its result.
    mutating func rewriteFormula(_ text: String) {
        let old = self
        formula = text
        usesImplicitIntersection = old.usesImplicitIntersection
        legacyArrayRange = old.legacyArrayRange
        hasOutdatedValue = old.hasOutdatedValue
        hasImportedFormula = old.hasImportedFormula
    }

    private mutating func updateExtras(clearing: Bool, _ body: (Extras) -> Void) {
        if clearing && extras == nil { return }
        if !isKnownUniquelyReferenced(&extras) { extras = extras.map(Extras.init(copying:)) ?? Extras() }
        guard let box = extras else { return }
        body(box)
        if box.isEmpty { extras = nil }
    }

    /// A web, mail or phone address, a file such as `other.xlsx#Sheet1!A1`, or a place in this workbook such as
    /// `'Sheet 1'!A1` or a defined name. Start a name that looks like a file, such as `my.name`, with `#`.
    public var hyperlink: String? {
        get { extras?.hyperlink }
        set { updateExtras(clearing: newValue == nil) { $0.hyperlink = newValue } }
    }
    /// Reading of Japanese text (furigana), as used by the function `PHONETIC`.
    public var phoneticText: String? {
        get { extras?.phoneticText }
        set { updateExtras(clearing: newValue == nil) { $0.phoneticText = newValue } }
    }
    /// Multi-cell target range when this cell is the anchor of an evaluated dynamic-array spill.
    package var spillTargetRange: CellRange? {
        get { extras?.spillTargetRange }
        set { updateExtras(clearing: newValue == nil) { $0.spillTargetRange = newValue } }
    }
    /// Target range when this cell was read from a legacy CSE `<f t="array" ref="..."/>` without `XLDAPR` metadata.
    package var legacyArrayRange: CellRange? {
        get { extras?.legacyArrayRange }
        set { updateExtras(clearing: newValue == nil) { $0.legacyArrayRange = newValue } }
    }
    /// The range that the array formula of this cell fills. A copy of the cell in another place fills only itself.
    func arrayRange(at address: CellAddress) -> CellRange? {
        guard let range = legacyArrayRange?.normalized else { return nil }
        return range.start == address ? range : CellRange(uncheckedStart: address, end: address)
    }
    package var lostLegacyFormula: Bool {
        get { extras?.lostLegacyFormula ?? false }
        set { updateExtras(clearing: !newValue) { $0.lostLegacyFormula = newValue } }
    }
    var richError: RichError? {
        get { extras?.richError }
        set { updateExtras(clearing: newValue == nil) { $0.richError = newValue } }
    }

    /// Original rich-text `<si>` element (`<r><rPr>...`) preserved across round-trips and `Workbook.replaceText`.
    package var richTextSI: SwiftOfficeCore.XMLElement? {
        get { extras?.richTextSI }
        set { updateExtras(clearing: newValue == nil) { $0.richTextSI = newValue } }
    }

    enum CodingKeys: String, CodingKey {
        case value, style, formula, hyperlink, phoneticText
        case usesImplicitIntersection, legacyArrayRange, spillTargetRange, isSpilledValue, hasOutdatedValue, hasImportedFormula
    }

    /// `formula` can start with `=`. Give the last known result as `value`, or leave it out and recalculate the
    /// workbook.
    public init(
        _ value: CellValue = .blank,
        style: CellStyle = .init(),
        formula: String? = nil,
        hyperlink: String? = nil,
        phoneticText: String? = nil
    ) {
        self.value = value
        self.style = style
        self.formula = formula.map { $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }
        self.hyperlink = hyperlink
        self.phoneticText = phoneticText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.value = try container.decode(CellValue.self, forKey: .value)
        self.style = try container.decode(CellStyle.self, forKey: .style)
        self.formula = try container.decodeIfPresent(String.self, forKey: .formula).map {
            $0.hasPrefix("=") ? String($0.dropFirst()) : $0
        }
        usesImplicitIntersection = try container.decodeIfPresent(Bool.self, forKey: .usesImplicitIntersection) ?? false
        legacyArrayRange = try container.decodeIfPresent(CellRange.self, forKey: .legacyArrayRange)
        spillTargetRange = try container.decodeIfPresent(CellRange.self, forKey: .spillTargetRange)
        isSpilledValue = try container.decodeIfPresent(Bool.self, forKey: .isSpilledValue) ?? false
        hasOutdatedValue = try container.decodeIfPresent(Bool.self, forKey: .hasOutdatedValue) ?? false
        hasImportedFormula = try container.decodeIfPresent(Bool.self, forKey: .hasImportedFormula) ?? false
        self.hyperlink = try container.decodeIfPresent(String.self, forKey: .hyperlink)
        self.phoneticText = try container.decodeIfPresent(String.self, forKey: .phoneticText)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(style, forKey: .style)
        try container.encodeIfPresent(formula, forKey: .formula)
        if usesImplicitIntersection { try container.encode(true, forKey: .usesImplicitIntersection) }
        try container.encodeIfPresent(legacyArrayRange, forKey: .legacyArrayRange)
        try container.encodeIfPresent(spillTargetRange, forKey: .spillTargetRange)
        if isSpilledValue { try container.encode(true, forKey: .isSpilledValue) }
        if hasOutdatedValue { try container.encode(true, forKey: .hasOutdatedValue) }
        if hasImportedFormula, !usesImplicitIntersection, legacyArrayRange == nil {
            try container.encode(true, forKey: .hasImportedFormula)
        }
        try container.encodeIfPresent(hyperlink, forKey: .hyperlink)
        try container.encodeIfPresent(phoneticText, forKey: .phoneticText)
    }

    public init(stringLiteral value: String) { self.init(.text(value)) }
    public init(integerLiteral value: Int) { self.init(.number(Double(value))) }
    public init(floatLiteral value: Double) { self.init(.number(value)) }
    public init(booleanLiteral value: Bool) { self.init(.boolean(value)) }

    /// The text that Excel shows, with the number format. Pass the value of `Workbook.uses1904DateSystem`.
    public func displayText(uses1904DateSystem: Bool) -> String {
        SpreadsheetFormat.display(self, epoch1904: uses1904DateSystem)
    }

    /// Stricter than `==`: also covers what the file says about array formulas and rich text.
    func isUnchanged(from original: Cell?) -> Bool {
        guard let original else { return false }
        return self == original
            && style.hasSameSourceStyle(as: original.style)
            && usesImplicitIntersection == original.usesImplicitIntersection
            && isSpilledValue == original.isSpilledValue
            && spillTargetRange == original.spillTargetRange
            && legacyArrayRange == original.legacyArrayRange
            && richTextSI == original.richTextSI
            && richError == original.richError
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value &&
        lhs.style == rhs.style &&
        lhs.formula.isExactly(rhs.formula) &&
        lhs.hyperlink.isExactly(rhs.hyperlink) &&
        lhs.phoneticText.isExactly(rhs.phoneticText)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
        hasher.combine(style)
        hasher.combine(formula)
        hasher.combine(hyperlink)
        hasher.combine(phoneticText)
    }
}
