import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Inlines, Runs, Fields, Ruby and Font Script Slots

public struct WordField: Sendable, Hashable, Codable {
    public enum Kind: Sendable, Hashable, Codable {
        case page
        case numPages
        case date(format: String?)
        case toc(maxLevel: Int)
        case custom(String)
    }

    public var kind: Kind
    public var cachedResult: String?
    var sourceField = WordOpaque<WordFieldSource>()
    /// The source of a field that still has the kind that was read.
    var currentSource: WordFieldSource? { sourceField.value.flatMap { $0.kind == kind ? $0 : nil } }
    package var originalInstruction: String? { currentSource?.instruction }
    package var isLocked: Bool { currentSource?.isLocked == true }
    private enum CodingKeys: String, CodingKey { case kind, cachedResult, format }
    public var format: WordRunFormat

    public init(kind: Kind, cachedResult: String? = nil, format: WordRunFormat = WordRunFormat()) {
        self.kind = kind
        self.cachedResult = cachedResult
        self.format = format
    }

    public static func page(cachedResult: String? = nil, format: WordRunFormat = WordRunFormat()) -> WordField {
        WordField(kind: .page, cachedResult: cachedResult, format: format)
    }

    public static func numPages(cachedResult: String? = nil, format: WordRunFormat = WordRunFormat()) -> WordField {
        WordField(kind: .numPages, cachedResult: cachedResult, format: format)
    }

    public static func date(
        format dateFormat: String? = "yyyy-MM-dd",
        cachedResult: String? = nil,
        runFormat: WordRunFormat = WordRunFormat()
    ) -> WordField {
        WordField(kind: .date(format: dateFormat), cachedResult: cachedResult, format: runFormat)
    }

    public static func toc(maxLevel: Int = 3, cachedResult: String? = nil) -> WordField {
        WordField(kind: .toc(maxLevel: min(max(maxLevel, 1), 9)), cachedResult: cachedResult)
    }

    public static func custom(
        _ instruction: String,
        cachedResult: String? = nil,
        format: WordRunFormat = WordRunFormat()
    ) -> WordField {
        WordField(kind: .custom(instruction), cachedResult: cachedResult, format: format)
    }

    public var instructionText: String {
        switch kind {
        case .page:
            return "PAGE"
        case .numPages:
            return "NUMPAGES"
        case .date(let dateFormat):
            if let dateFormat, !dateFormat.isEmpty {
                return "DATE \\@ \"\(dateFormat)\""
            }
            return "DATE"
        case .toc(let maxLevel):
            return "TOC \\o \"1-\(min(max(maxLevel, 1), 9))\" \\h \\z \\u"
        case .custom(let raw):
            return raw
        }
    }

    private static func formatISODateUTC(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        if let utc = TimeZone(secondsFromGMT: 0) {
            calendar.timeZone = utc
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    public func evaluatedText(pageNumber: Int? = nil, totalPages: Int? = nil, evaluationDate: Date = Date()) -> String {
        if isLocked { return cachedResult ?? "" }
        switch kind {
        case .page:
            if let pageNumber { return String(pageNumber) }
            return cachedResult ?? "1"
        case .numPages:
            if let totalPages { return String(totalPages) }
            return cachedResult ?? "1"
        case .date(let fmt):
            if let cachedResult, !cachedResult.isEmpty, pageNumber == nil { return cachedResult }
            if fmt == nil || fmt?.isEmpty == true || fmt == "yyyy-MM-dd" {
                return Self.formatISODateUTC(evaluationDate)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = fmt
            return formatter.string(from: evaluationDate)
        case .toc, .custom:
            return cachedResult ?? ""
        }
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.cachedResult.isExactly(rhs.cachedResult) && lhs.format == rhs.format
    }
}

/// What a field was read from. The model has no place for locks, form fields, switches and other fields in the instruction,
/// and several Word instructions share a kind.
final class WordFieldSource: Sendable {
    let kind: WordField.Kind
    let format: WordRunFormat
    let instruction: String
    let isLocked: Bool
    /// The runs up to the one that separates the instruction from the result, or a `w:fldSimple` without its result.
    let code: [SwiftOfficeCore.XMLElement]
    let token: WordImportToken?

    init(_ field: WordField, instruction: String, isLocked: Bool, code: [SwiftOfficeCore.XMLElement], token: WordImportToken?) {
        (kind, format) = (field.kind, field.format)
        (self.instruction, self.isLocked, self.code, self.token) = (instruction, isLocked, code, token)
    }
}

public struct WordRuby: Sendable, Hashable, Codable {
    public var base: String
    public var phonetic: String
    public var format: WordRunFormat
    public var phoneticFontSize: Double?

    public init(
        base: String,
        phonetic: String,
        format: WordRunFormat = WordRunFormat(),
        phoneticFontSize: Double? = nil
    ) {
        self.base = base
        self.phonetic = phonetic
        self.format = format
        self.phoneticFontSize = phoneticFontSize
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.base.isExactly(rhs.base), lhs.phonetic.isExactly(rhs.phonetic), lhs.format == rhs.format else { return false }
        return lhs.phoneticFontSize == rhs.phoneticFontSize
    }
}

/// Inline paragraph content.
///
/// New cases can appear in minor versions, so write a `default` branch.
public indirect enum WordInline: Sendable, Hashable, Codable {
    case text(WordRun)
    case image(WordImage)
    case tab
    case lineBreak
    case pageBreak
    case columnBreak
    case field(WordField)
    case ruby(WordRuby)
    case footnoteReference(WordReference)
    case endnoteReference(WordReference)
    case commentReference(WordReference)
    case revision(WordInlineRevision)
    case shape(WordShape)
    case chart(WordChart)
    case math(WordMath)
    case preserved(WordPreservedElement)

    static func plainText(of content: [WordInline]) -> String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run) where run.format.isHidden == true:
                break
            case .text(let run):
                result += run.shownText
            case .tab:
                result += "\t"
            case .lineBreak, .pageBreak, .columnBreak:
                result += "\n"
            case .field(let field):
                result += field.cachedResult ?? field.evaluatedText()
            case .ruby(let ruby):
                result += ruby.base
            case .revision(let rev):
                if rev.type == .insertion {
                    result += plainText(of: rev.content)
                }
            case .shape(let shape):
                let shapeText = shape.textBlocks.compactMap { block -> String? in
                    if case .paragraph(let para) = block { return para.plainText }
                    return nil
                }.joined(separator: " ")
                if !shapeText.isEmpty { result += shapeText }
            case .math(let math):
                result += math.text
            case .preserved(let node):
                if !node.plainText.isEmpty { result += node.plainText }
            case .image, .footnoteReference, .endnoteReference, .commentReference, .chart:
                break
            }
        }
    }

    static func resolvingRevisions(in content: [WordInline], accept: Bool) -> [WordInline] {
        var resolved: [WordInline] = []
        for item in content {
            switch item {
            case .revision(let rev):
                let keep = (accept && rev.type == .insertion) || (!accept && rev.type == .deletion)
                if keep {
                    resolved += resolvingRevisions(in: rev.content, accept: accept)
                }
            case .shape(var shape):
                (shape, shape.source.value) = WordRevisionMarkup.resolve(shape, source: shape.source.value, accept: accept) {
                    var value = $0
                    value.source.value = nil
                    value.textBlocks = WordBlock.resolvingRevisions(in: value.textBlocks, accept: accept)
                    return value
                }
                resolved.append(.shape(shape))
            case .text(var run):
                run.format.resolveTrackedChange(accept: accept)
                resolved.append(.text(run))
            case .field(var field):
                field.format.resolveTrackedChange(accept: accept)
                resolved.append(.field(field))
            default:
                resolved.append(item)
            }
        }
        return coalescedTextRuns(resolved)
    }

    /// Whether both are the same down to what `==` leaves out: source formatting, content controls and the XML
    /// behind drawings. The text of runs is not compared.
    func isSameKind(as other: WordInline) -> Bool {
        switch (self, other) {
        case (.text(let lhs), .text(let rhs)): lhs.continues(into: rhs)
        case (.field(let lhs), .field(let rhs)): lhs == rhs && lhs.format.hasSameSource(as: rhs.format)
        case (.image(let lhs), .image(let rhs)):
            WordOrigin.areSame(lhs.source.value?.origin, rhs.source.value?.origin) && lhs == rhs
        case (.shape(let lhs), .shape(let rhs)):
            WordOrigin.areSame(lhs.source.value?.origin, rhs.source.value?.origin) && lhs.isAsRead(rhs)
        case (.chart(let lhs), .chart(let rhs)):
            WordOrigin.areSame(lhs.source.value?.origin, rhs.source.value?.origin) && lhs == rhs
        case (.math(let lhs), .math(let rhs)):
            lhs == rhs && WordOrigin.areSame(lhs.preservedElement?.origin.value, rhs.preservedElement?.origin.value)
        case (.preserved(let lhs), .preserved(let rhs)):
            WordOrigin.areSame(lhs.origin.value, rhs.origin.value) && lhs == rhs
        case (.revision(let lhs), .revision(let rhs)):
            lhs == rhs && zip(lhs.content, rhs.content).allSatisfy { $0.isSameKind(as: $1) }
        case (.footnoteReference(let lhs), .footnoteReference(let rhs)), (.endnoteReference(let lhs), .endnoteReference(let rhs)),
             (.commentReference(let lhs), .commentReference(let rhs)):
            lhs == rhs && lhs.token.value === rhs.token.value
        default: self == other
        }
    }

    /// Length for `WordParagraphSegment`.
    var unitCount: Int {
        if case .text(let run) = self { run.text.unicodeScalars.count } else { 1 }
    }

    static func coalescedTextRuns(_ content: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        // Held outside `result` so that appending to its text does not copy it.
        var pending: WordRun?
        func flush() {
            if let run = pending { result.append(.text(run)) }
            pending = nil
        }
        for inline in content {
            guard case .text(let next) = inline else {
                flush()
                result.append(inline)
                continue
            }
            guard !next.text.isEmpty else { continue }
            if pending?.continues(into: next) == true {
                pending?.text += next.text
            } else {
                flush()
                pending = next
            }
        }
        flush()
        return result
    }
}

/// Text with one format.
public struct WordRun: Sendable, Hashable, Codable {
    public var text: String
    public var format: WordRunFormat
    /// Hyperlink target: an absolute URL, `"https://...#anchor"`, or `"#bookmark"` for an internal anchor.
    public var hyperlink: String?
    public var contentControl: WordContentControlInfo?
    /// IDs of active comments spanning this run (`<w:commentRangeStart>` ... `<w:commentRangeEnd>`).
    public var commentIDs: [Int]
    var readComments = WordOpaque<WordReadComments>()

    /// `text` with the signs that a font such as Wingdings shows instead of its letters.
    var shownText: String { SymbolFont.text(text, font: format.fontName) }

    private enum CodingKeys: String, CodingKey {
        case text, format, hyperlink, contentControl, commentIDs
    }

    public init(
        _ text: String,
        format: WordRunFormat = WordRunFormat(),
        hyperlink: String? = nil,
        contentControl: WordContentControlInfo? = nil,
        commentIDs: [Int] = []
    ) {
        self.text = text
        self.format = format
        self.hyperlink = hyperlink
        self.contentControl = contentControl
        self.commentIDs = commentIDs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.format = try container.decodeIfPresent(WordRunFormat.self, forKey: .format) ?? WordRunFormat()
        self.hyperlink = try container.decodeIfPresent(String.self, forKey: .hyperlink)
        self.contentControl = try container.decodeIfPresent(WordContentControlInfo.self, forKey: .contentControl)
        self.commentIDs = try container.decodeIfPresent([Int].self, forKey: .commentIDs) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(format, forKey: .format)
        try container.encodeIfPresent(hyperlink, forKey: .hyperlink)
        try container.encodeIfPresent(contentControl, forKey: .contentControl)
        if !commentIDs.isEmpty { try container.encode(commentIDs, forKey: .commentIDs) }
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.text.isExactly(rhs.text), lhs.format == rhs.format, lhs.hyperlink.isExactly(rhs.hyperlink) else { return false }
        guard lhs.contentControl == rhs.contentControl, lhs.commentIDs == rhs.commentIDs else { return false }
        return lhs.readComments == rhs.readComments
    }
}

extension WordRun {
    /// Whether `next` only differs in its text, down to unmodeled run properties.
    fileprivate func continues(into next: WordRun) -> Bool {
        format == next.format && format.hasSameSource(as: next.format)
            && hyperlink == next.hyperlink
            && contentControl == next.contentControl
            && contentControl?.source.value === next.contentControl?.source.value
            && commentIDs == next.commentIDs
            && readComments.value?.token === next.readComments.value?.token
    }
}

public enum WordVerticalPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case baseline, superscript, `subscript`
}

/// Script-specific `<w:rFonts>` attributes (`w:ascii`, `w:hAnsi`, `w:eastAsia`, `w:cs`, and theme slots).
public struct WordFontSlots: Sendable, Hashable, Codable {
    public var ascii: String?
    public var hAnsi: String?
    public var eastAsia: String?
    public var complexScript: String?
    public var asciiTheme: String?
    public var hAnsiTheme: String?
    public var eastAsiaTheme: String?
    public var complexScriptTheme: String?

    public init(
        ascii: String? = nil,
        hAnsi: String? = nil,
        eastAsia: String? = nil,
        complexScript: String? = nil,
        asciiTheme: String? = nil,
        hAnsiTheme: String? = nil,
        eastAsiaTheme: String? = nil,
        complexScriptTheme: String? = nil
    ) {
        self.ascii = ascii
        self.hAnsi = hAnsi
        self.eastAsia = eastAsia
        self.complexScript = complexScript
        self.asciiTheme = asciiTheme
        self.hAnsiTheme = hAnsiTheme
        self.eastAsiaTheme = eastAsiaTheme
        self.complexScriptTheme = complexScriptTheme
    }

    public var isEmpty: Bool {
        ascii == nil && hAnsi == nil && eastAsia == nil && complexScript == nil && themes == [nil, nil, nil, nil]
    }

    /// Theme references, which no other property of a run format shows.
    fileprivate var themes: [String?] { [asciiTheme, hAnsiTheme, eastAsiaTheme, complexScriptTheme] }
}

/// Direct run formatting. `nil` means "inherited from the character or paragraph style".
///
/// For a switch such as `isBold`, `false` turns off what the style turns on.
public struct WordRunFormat: Sendable, Hashable, Codable {
    /// The ID of a character style, which is not always the name that Word shows.
    public var styleID: String?
    /// For Latin text. The other scripts have fonts of their own.
    public var fontName: String?
    public var eastAsianFontName: String?
    public var complexScriptFontName: String?
    /// In points.
    public var fontSize: Double?
    public var color: OfficeColor?
    /// Colors that Word has no highlighter for are saved as shading.
    public var highlightColor: OfficeColor?
    public var verticalPosition: WordVerticalPosition
    /// `nil` with `isUnderlined` is a single line.
    public var underlineStyle: WordUnderlineStyle?
    /// `nil` is the color of the text.
    public var underlineColor: OfficeColor?
    /// Extra space between characters in points; negative values move them together.
    public var characterSpacing: Double?
    public var isBold: Bool?
    public var isItalic: Bool?
    public var isUnderlined: Bool?
    public var isStrikethrough: Bool?
    public var isDoubleStrikethrough: Bool?
    /// Shows lowercase letters as small capitals. The text itself stays as it is.
    public var isSmallCaps: Bool?
    /// Shows lowercase letters as capitals. The text itself stays as it is.
    public var isAllCaps: Bool?
    public var isRightToLeft: Bool?
    /// Hidden text stays in the file but is left out of text, HTML and pages.
    public var isHidden: Bool?
    package var rawFontSlots: WordFontSlots?
    /// The imported `w:rPr`: properties the caller does not change are written back as read.
    var source = WordOpaque<WordRunFormatSource>()

    /// Whether the properties behind both formats are the same, modeled or not.
    fileprivate func hasSameSource(as other: WordRunFormat) -> Bool {
        (source.value?.properties ?? []) == (other.source.value?.properties ?? [])
    }

    /// Accepting a tracked formatting change (`w:rPrChange`) keeps the current format.
    /// Rejecting restores the replaced format, except where the caller has changed it since.
    mutating func resolveTrackedChange(accept: Bool) {
        guard let old = source.value, let previous = old.previous else { return }
        guard accept else {
            var restorer = WordPropertyRestorer(value: self, read: old.original, previous: previous)
            restorer.restore(\.styleID)
            restorer.restore(\.fontName, \.eastAsianFontName, \.complexScriptFontName, \.rawFontSlots)
            restorer.restore(\.fontSize)
            restorer.restore(\.color)
            restorer.restore(\.highlightColor)
            restorer.restore(\.verticalPosition)
            restorer.restore(\.isUnderlined, \.underlineStyle, \.underlineColor)
            restorer.restore(\.characterSpacing)
            restorer.restore(\.isBold)
            restorer.restore(\.isItalic)
            restorer.restore(\.isStrikethrough, \.isDoubleStrikethrough)
            restorer.restore(\.isSmallCaps)
            restorer.restore(\.isAllCaps)
            restorer.restore(\.isRightToLeft)
            restorer.restore(\.isHidden)
            self = restorer.value
            source = previous.source
            return
        }
        source.value = WordRunFormatSource(
            properties: old.properties.filter { $0.localName != "rPrChange" },
            original: old.original, isHyperlink: old.isHyperlink, token: old.token
        )
    }

    /// Script-specific `<w:rFonts>` slot representation preserving partial script assignments.
    public var fontSlots: WordFontSlots {
        get {
            if let raw = rawFontSlots {
                return raw
            }
            return WordFontSlots(
                ascii: fontName,
                hAnsi: fontName,
                eastAsia: eastAsianFontName,
                complexScript: complexScriptFontName ?? fontName
            )
        }
        set {
            rawFontSlots = newValue.isEmpty ? nil : newValue
            if let latin = newValue.ascii ?? newValue.hAnsi {
                fontName = latin
            } else if newValue.asciiTheme == nil && newValue.hAnsiTheme == nil {
                fontName = nil
            }
            if let ea = newValue.eastAsia {
                eastAsianFontName = ea
            } else if newValue.eastAsiaTheme == nil {
                eastAsianFontName = nil
            }
            complexScriptFontName = newValue.complexScript
        }
    }

    private enum CodingKeys: String, CodingKey {
        case styleID
        case isBold
        case isItalic
        case isUnderlined
        case isStrikethrough
        case fontName
        case eastAsianFontName
        case complexScriptFontName
        case fontSize
        case color
        case highlightColor
        case verticalPosition
        case underlineStyle
        case underlineColor
        case isDoubleStrikethrough
        case isSmallCaps
        case isAllCaps
        case characterSpacing
        case isRightToLeft
        case isHidden
        case fontSlots
    }

    private var themeFonts: [String?]? {
        guard let themes = rawFontSlots?.themes, themes != [nil, nil, nil, nil] else { return nil }
        return themes
    }

    public init(
        isBold: Bool? = nil,
        isItalic: Bool? = nil,
        isUnderlined: Bool? = nil,
        isStrikethrough: Bool? = nil,
        fontName: String? = nil,
        eastAsianFontName: String? = nil,
        fontSize: Double? = nil,
        color: OfficeColor? = nil,
        highlightColor: OfficeColor? = nil,
        verticalPosition: WordVerticalPosition = .baseline,
        underlineStyle: WordUnderlineStyle? = nil,
        underlineColor: OfficeColor? = nil,
        isDoubleStrikethrough: Bool? = nil,
        isSmallCaps: Bool? = nil,
        isAllCaps: Bool? = nil,
        characterSpacing: Double? = nil,
        styleID: String? = nil,
        isRightToLeft: Bool? = nil,
        complexScriptFontName: String? = nil,
        fontSlots: WordFontSlots? = nil,
        isHidden: Bool? = nil
    ) {
        self.styleID = (styleID?.isEmpty == false) ? styleID : nil
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined ?? (underlineStyle != nil && underlineStyle != WordUnderlineStyle.none ? true : nil)
        self.isStrikethrough = isStrikethrough ?? (isDoubleStrikethrough == true ? true : nil)
        self.fontName = fontName ?? fontSlots?.ascii ?? fontSlots?.hAnsi
        self.eastAsianFontName = eastAsianFontName ?? fontSlots?.eastAsia
        self.complexScriptFontName = complexScriptFontName ?? fontSlots?.complexScript
        self.fontSize = fontSize
        self.color = color
        self.highlightColor = highlightColor
        self.verticalPosition = verticalPosition
        self.underlineStyle = (underlineStyle == .single || underlineStyle == WordUnderlineStyle.none) ? nil : underlineStyle
        self.underlineColor = underlineColor
        self.isDoubleStrikethrough = isDoubleStrikethrough
        self.isSmallCaps = isSmallCaps
        self.isAllCaps = isAllCaps
        self.characterSpacing = characterSpacing
        self.isRightToLeft = isRightToLeft
        self.rawFontSlots = (fontSlots?.isEmpty == false) ? fontSlots : nil
        self.isHidden = isHidden
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        self.isBold = try container.decodeIfPresent(Bool.self, forKey: .isBold)
        self.isItalic = try container.decodeIfPresent(Bool.self, forKey: .isItalic)
        self.isUnderlined = try container.decodeIfPresent(Bool.self, forKey: .isUnderlined)
        self.isStrikethrough = try container.decodeIfPresent(Bool.self, forKey: .isStrikethrough)
        self.fontName = try container.decodeIfPresent(String.self, forKey: .fontName)
        self.eastAsianFontName = try container.decodeIfPresent(String.self, forKey: .eastAsianFontName)
        self.complexScriptFontName = try container.decodeIfPresent(String.self, forKey: .complexScriptFontName)
        self.fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize)
        self.color = try container.decodeIfPresent(OfficeColor.self, forKey: .color)
        self.highlightColor = try container.decodeIfPresent(OfficeColor.self, forKey: .highlightColor)
        self.verticalPosition = try container.decodeIfPresent(WordVerticalPosition.self, forKey: .verticalPosition) ?? .baseline
        self.underlineStyle = try container.decodeIfPresent(WordUnderlineStyle.self, forKey: .underlineStyle)
        self.underlineColor = try container.decodeIfPresent(OfficeColor.self, forKey: .underlineColor)
        self.isDoubleStrikethrough = try container.decodeIfPresent(Bool.self, forKey: .isDoubleStrikethrough)
        self.isSmallCaps = try container.decodeIfPresent(Bool.self, forKey: .isSmallCaps)
        self.isAllCaps = try container.decodeIfPresent(Bool.self, forKey: .isAllCaps)
        self.characterSpacing = try container.decodeIfPresent(Double.self, forKey: .characterSpacing)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft)
        self.isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden)
        self.rawFontSlots = try container.decodeIfPresent(WordFontSlots.self, forKey: .fontSlots)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        try container.encodeIfPresent(isBold, forKey: .isBold)
        try container.encodeIfPresent(isItalic, forKey: .isItalic)
        try container.encodeIfPresent(isUnderlined, forKey: .isUnderlined)
        try container.encodeIfPresent(isStrikethrough, forKey: .isStrikethrough)
        try container.encodeIfPresent(fontName, forKey: .fontName)
        try container.encodeIfPresent(eastAsianFontName, forKey: .eastAsianFontName)
        try container.encodeIfPresent(complexScriptFontName, forKey: .complexScriptFontName)
        try container.encodeIfPresent(fontSize, forKey: .fontSize)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(highlightColor, forKey: .highlightColor)
        if verticalPosition != .baseline { try container.encode(verticalPosition, forKey: .verticalPosition) }
        try container.encodeIfPresent(underlineStyle, forKey: .underlineStyle)
        try container.encodeIfPresent(underlineColor, forKey: .underlineColor)
        try container.encodeIfPresent(isDoubleStrikethrough, forKey: .isDoubleStrikethrough)
        try container.encodeIfPresent(isSmallCaps, forKey: .isSmallCaps)
        try container.encodeIfPresent(isAllCaps, forKey: .isAllCaps)
        try container.encodeIfPresent(characterSpacing, forKey: .characterSpacing)
        try container.encodeIfPresent(isRightToLeft, forKey: .isRightToLeft)
        try container.encodeIfPresent(isHidden, forKey: .isHidden)
        if themeFonts != nil { try container.encodeIfPresent(rawFontSlots, forKey: .fontSlots) }
    }

    public static func == (lhs: WordRunFormat, rhs: WordRunFormat) -> Bool {
        lhs.styleID == rhs.styleID
            && lhs.isBold == rhs.isBold
            && lhs.isItalic == rhs.isItalic
            && lhs.isUnderlined == rhs.isUnderlined
            && lhs.isStrikethrough == rhs.isStrikethrough
            && lhs.fontName == rhs.fontName
            && lhs.eastAsianFontName == rhs.eastAsianFontName
            && lhs.complexScriptFontName == rhs.complexScriptFontName
            && lhs.fontSize == rhs.fontSize
            && lhs.color == rhs.color
            && lhs.highlightColor == rhs.highlightColor
            && lhs.verticalPosition == rhs.verticalPosition
            && lhs.underlineStyle == rhs.underlineStyle
            && lhs.underlineColor == rhs.underlineColor
            && lhs.isDoubleStrikethrough == rhs.isDoubleStrikethrough
            && lhs.isSmallCaps == rhs.isSmallCaps
            && lhs.isAllCaps == rhs.isAllCaps
            && lhs.characterSpacing == rhs.characterSpacing
            && lhs.isRightToLeft == rhs.isRightToLeft
            && lhs.isHidden == rhs.isHidden
            && lhs.themeFonts == rhs.themeFonts
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(styleID)
        hasher.combine(isBold)
        hasher.combine(isItalic)
        hasher.combine(isUnderlined)
        hasher.combine(isStrikethrough)
        hasher.combine(fontName)
        hasher.combine(eastAsianFontName)
        hasher.combine(complexScriptFontName)
        hasher.combine(fontSize)
        hasher.combine(color)
        hasher.combine(highlightColor)
        hasher.combine(verticalPosition)
        hasher.combine(underlineStyle)
        hasher.combine(underlineColor)
        hasher.combine(isDoubleStrikethrough)
        hasher.combine(isSmallCaps)
        hasher.combine(isAllCaps)
        hasher.combine(characterSpacing)
        hasher.combine(isRightToLeft)
        hasher.combine(isHidden)
        hasher.combine(themeFonts)
    }
}
