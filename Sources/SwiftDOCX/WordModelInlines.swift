import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Inlines, Runs, Fields, Ruby & Font Script Slots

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
}

/// Inline paragraph content.
public indirect enum WordInline: Sendable, Hashable, Codable {
    case text(WordRun)
    case image(WordImage)
    case tab
    case lineBreak
    case pageBreak
    case columnBreak
    case field(WordField)
    case ruby(WordRuby)
    case footnoteReference(Int)
    case endnoteReference(Int)
    case commentReference(Int)
    case revision(WordInlineRevision)
    case shape(WordShape)
    case chart(WordChart)
    case math(WordMath)
    case preserved(WordPreservedElement)

    static func plainText(of content: [WordInline]) -> String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run):
                result += run.text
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
                shape.textBlocks = shape.textBlocks.map { $0.resolvingRevisions(accept: accept) }
                resolved.append(.shape(shape))
            default:
                resolved.append(item)
            }
        }
        return coalescedTextRuns(resolved)
    }

    static func coalescedTextRuns(_ content: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        for inline in content {
            if case .text(let next) = inline,
               case .text(var previous)? = result.last,
               previous.format == next.format,
               previous.link == next.link,
               previous.contentControl == next.contentControl,
               previous.commentIDs == next.commentIDs {
                previous.text += next.text
                result[result.count - 1] = .text(previous)
            } else if case .text(let run) = inline, run.text.isEmpty {
                continue
            } else {
                result.append(inline)
            }
        }
        return result
    }
}

public struct WordRun: Sendable, Hashable, Codable {
    public var text: String
    public var format: WordRunFormat
    /// Hyperlink target: an absolute URL, `"https://...#anchor"`, or `"#bookmark"` for an internal anchor.
    public var link: String?
    public var contentControl: WordContentControlInfo?
    /// IDs of active comments spanning this run (`<w:commentRangeStart>` ... `<w:commentRangeEnd>`).
    public var commentIDs: [Int]

    private enum CodingKeys: String, CodingKey {
        case text, format, link, contentControl, commentIDs
    }

    public init(
        _ text: String,
        format: WordRunFormat = WordRunFormat(),
        link: String? = nil,
        contentControl: WordContentControlInfo? = nil,
        commentIDs: [Int] = []
    ) {
        self.text = text
        self.format = format
        self.link = link
        self.contentControl = contentControl
        self.commentIDs = commentIDs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.format = try container.decodeIfPresent(WordRunFormat.self, forKey: .format) ?? WordRunFormat()
        self.link = try container.decodeIfPresent(String.self, forKey: .link)
        self.contentControl = try container.decodeIfPresent(WordContentControlInfo.self, forKey: .contentControl)
        self.commentIDs = try container.decodeIfPresent([Int].self, forKey: .commentIDs) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encode(format, forKey: .format)
        try container.encodeIfPresent(link, forKey: .link)
        try container.encodeIfPresent(contentControl, forKey: .contentControl)
        if !commentIDs.isEmpty { try container.encode(commentIDs, forKey: .commentIDs) }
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
    public var cs: String?
    public var asciiTheme: String?
    public var hAnsiTheme: String?
    public var eastAsiaTheme: String?
    public var cstheme: String?

    public init(
        ascii: String? = nil,
        hAnsi: String? = nil,
        eastAsia: String? = nil,
        cs: String? = nil,
        asciiTheme: String? = nil,
        hAnsiTheme: String? = nil,
        eastAsiaTheme: String? = nil,
        cstheme: String? = nil
    ) {
        self.ascii = ascii
        self.hAnsi = hAnsi
        self.eastAsia = eastAsia
        self.cs = cs
        self.asciiTheme = asciiTheme
        self.hAnsiTheme = hAnsiTheme
        self.eastAsiaTheme = eastAsiaTheme
        self.cstheme = cstheme
    }

    public var isEmpty: Bool {
        ascii == nil && hAnsi == nil && eastAsia == nil && cs == nil
            && asciiTheme == nil && hAnsiTheme == nil && eastAsiaTheme == nil && cstheme == nil
    }
}

public typealias WordRunStyle = WordRunFormat

/// Direct run formatting. `nil` means "inherited from the character or paragraph style".
public struct WordRunFormat: Sendable, Hashable, Codable {
    public var styleID: String?
    public var bold: Bool
    public var italic: Bool
    public var underline: Bool
    public var strikethrough: Bool
    public var fontName: String?
    public var eastAsianFontName: String?
    public var complexScriptFontName: String?
    public var fontSize: Double?
    public var color: String?
    public var highlightColor: String?
    public var verticalPosition: WordVerticalPosition
    public var underlineStyle: WordUnderlineStyle?
    public var underlineColor: String?
    public var doubleStrikethrough: Bool
    public var smallCaps: Bool
    public var allCaps: Bool
    public var characterSpacing: Double?
    public var isRightToLeft: Bool
    package var rawFontSlots: WordFontSlots?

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
                cs: complexScriptFontName ?? fontName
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
            complexScriptFontName = newValue.cs
        }
    }

    private enum CodingKeys: String, CodingKey {
        case styleID
        case bold
        case italic
        case underline
        case strikethrough
        case fontName
        case eastAsianFontName
        case complexScriptFontName
        case fontSize
        case color
        case highlightColor
        case verticalPosition
        case underlineStyle
        case underlineColor
        case doubleStrikethrough
        case smallCaps
        case allCaps
        case characterSpacing
        case isRightToLeft
    }

    public init(
        bold: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        strikethrough: Bool = false,
        fontName: String? = nil,
        eastAsianFontName: String? = nil,
        fontSize: Double? = nil,
        color: String? = nil,
        highlightColor: String? = nil,
        verticalPosition: WordVerticalPosition = .baseline,
        underlineStyle: WordUnderlineStyle? = nil,
        underlineColor: String? = nil,
        doubleStrikethrough: Bool = false,
        smallCaps: Bool = false,
        allCaps: Bool = false,
        characterSpacing: Double? = nil,
        styleID: String? = nil,
        isRightToLeft: Bool = false,
        complexScriptFontName: String? = nil,
        fontSlots: WordFontSlots? = nil
    ) {
        self.styleID = (styleID?.isEmpty == false) ? styleID : nil
        self.bold = bold
        self.italic = italic
        self.underline = underline || (underlineStyle != nil && underlineStyle != WordUnderlineStyle.none)
        self.strikethrough = strikethrough || doubleStrikethrough
        self.fontName = fontName ?? fontSlots?.ascii ?? fontSlots?.hAnsi
        self.eastAsianFontName = eastAsianFontName ?? fontSlots?.eastAsia
        self.complexScriptFontName = complexScriptFontName ?? fontSlots?.cs
        self.fontSize = fontSize
        self.color = color
        self.highlightColor = highlightColor
        self.verticalPosition = verticalPosition
        self.underlineStyle = (underlineStyle == .single || underlineStyle == WordUnderlineStyle.none) ? nil : underlineStyle
        self.underlineColor = underlineColor
        self.doubleStrikethrough = doubleStrikethrough
        self.smallCaps = smallCaps
        self.allCaps = allCaps
        self.characterSpacing = characterSpacing
        self.isRightToLeft = isRightToLeft
        self.rawFontSlots = (fontSlots?.isEmpty == false) ? fontSlots : nil
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        self.bold = try container.decodeIfPresent(Bool.self, forKey: .bold) ?? false
        self.italic = try container.decodeIfPresent(Bool.self, forKey: .italic) ?? false
        self.underline = try container.decodeIfPresent(Bool.self, forKey: .underline) ?? false
        self.strikethrough = try container.decodeIfPresent(Bool.self, forKey: .strikethrough) ?? false
        self.fontName = try container.decodeIfPresent(String.self, forKey: .fontName)
        self.eastAsianFontName = try container.decodeIfPresent(String.self, forKey: .eastAsianFontName)
        self.complexScriptFontName = try container.decodeIfPresent(String.self, forKey: .complexScriptFontName)
        self.fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize)
        self.color = try container.decodeIfPresent(String.self, forKey: .color)
        self.highlightColor = try container.decodeIfPresent(String.self, forKey: .highlightColor)
        self.verticalPosition = try container.decodeIfPresent(WordVerticalPosition.self, forKey: .verticalPosition) ?? .baseline
        self.underlineStyle = try container.decodeIfPresent(WordUnderlineStyle.self, forKey: .underlineStyle)
        self.underlineColor = try container.decodeIfPresent(String.self, forKey: .underlineColor)
        self.doubleStrikethrough = try container.decodeIfPresent(Bool.self, forKey: .doubleStrikethrough) ?? false
        self.smallCaps = try container.decodeIfPresent(Bool.self, forKey: .smallCaps) ?? false
        self.allCaps = try container.decodeIfPresent(Bool.self, forKey: .allCaps) ?? false
        self.characterSpacing = try container.decodeIfPresent(Double.self, forKey: .characterSpacing)
        self.isRightToLeft = try container.decodeIfPresent(Bool.self, forKey: .isRightToLeft) ?? false
        self.rawFontSlots = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        if bold { try container.encode(true, forKey: .bold) }
        if italic { try container.encode(true, forKey: .italic) }
        if underline { try container.encode(true, forKey: .underline) }
        if strikethrough { try container.encode(true, forKey: .strikethrough) }
        try container.encodeIfPresent(fontName, forKey: .fontName)
        try container.encodeIfPresent(eastAsianFontName, forKey: .eastAsianFontName)
        try container.encodeIfPresent(complexScriptFontName, forKey: .complexScriptFontName)
        try container.encodeIfPresent(fontSize, forKey: .fontSize)
        try container.encodeIfPresent(color, forKey: .color)
        try container.encodeIfPresent(highlightColor, forKey: .highlightColor)
        if verticalPosition != .baseline { try container.encode(verticalPosition, forKey: .verticalPosition) }
        try container.encodeIfPresent(underlineStyle, forKey: .underlineStyle)
        try container.encodeIfPresent(underlineColor, forKey: .underlineColor)
        if doubleStrikethrough { try container.encode(true, forKey: .doubleStrikethrough) }
        if smallCaps { try container.encode(true, forKey: .smallCaps) }
        if allCaps { try container.encode(true, forKey: .allCaps) }
        try container.encodeIfPresent(characterSpacing, forKey: .characterSpacing)
        if isRightToLeft { try container.encode(true, forKey: .isRightToLeft) }
    }

    public static func == (lhs: WordRunFormat, rhs: WordRunFormat) -> Bool {
        lhs.styleID == rhs.styleID
            && lhs.bold == rhs.bold
            && lhs.italic == rhs.italic
            && lhs.underline == rhs.underline
            && lhs.strikethrough == rhs.strikethrough
            && lhs.fontName == rhs.fontName
            && lhs.eastAsianFontName == rhs.eastAsianFontName
            && lhs.complexScriptFontName == rhs.complexScriptFontName
            && lhs.fontSize == rhs.fontSize
            && lhs.color == rhs.color
            && lhs.highlightColor == rhs.highlightColor
            && lhs.verticalPosition == rhs.verticalPosition
            && lhs.underlineStyle == rhs.underlineStyle
            && lhs.underlineColor == rhs.underlineColor
            && lhs.doubleStrikethrough == rhs.doubleStrikethrough
            && lhs.smallCaps == rhs.smallCaps
            && lhs.allCaps == rhs.allCaps
            && lhs.characterSpacing == rhs.characterSpacing
            && lhs.isRightToLeft == rhs.isRightToLeft
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(styleID)
        hasher.combine(bold)
        hasher.combine(italic)
        hasher.combine(underline)
        hasher.combine(strikethrough)
        hasher.combine(fontName)
        hasher.combine(eastAsianFontName)
        hasher.combine(complexScriptFontName)
        hasher.combine(fontSize)
        hasher.combine(color)
        hasher.combine(highlightColor)
        hasher.combine(verticalPosition)
        hasher.combine(underlineStyle)
        hasher.combine(underlineColor)
        hasher.combine(doubleStrikethrough)
        hasher.combine(smallCaps)
        hasher.combine(allCaps)
        hasher.combine(characterSpacing)
        hasher.combine(isRightToLeft)
    }
}
