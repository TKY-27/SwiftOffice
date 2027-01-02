import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Worksheet {
    /// Whether the file has text to print above or below the sheet, which has no public property.
    package var hasPrintedHeaderOrFooter: Bool { printLayout.headerFooter != nil }
}

/// The headers and footers of a sheet (`<headerFooter>`, ECMA-376-1 §18.3.1.46).
struct SheetHeaderFooter: Sendable, Hashable {
    /// Text with its codes by element name: `oddHeader`, `evenFooter`, ...
    private let texts: [String: String]
    private let differsOnEvenPages: Bool
    private let differsOnFirstPage: Bool
    private let scalesWithDocument: Bool
    private let alignsWithMargins: Bool
    /// Relationship of the drawing that holds the pictures (`&G`).
    private let drawingRelationship: String?

    /// Excel accepts 255 characters. What other programs write beyond that is shown within reason, as it repeats on every page.
    private static let lengthLimit = 512

    init?(_ worksheet: SwiftOfficeCore.XMLElement) {
        guard let node = worksheet.firstChild(localName: "headerFooter") else { return nil }
        func flag(_ name: String, standard: Bool) -> Bool { node[attribute: name].map(SpreadsheetXML.flag) ?? standard }
        differsOnEvenPages = flag("differentOddEven", standard: false)
        differsOnFirstPage = flag("differentFirst", standard: false)
        scalesWithDocument = flag("scaleWithDoc", standard: true)
        alignsWithMargins = flag("alignWithMargins", standard: true)
        drawingRelationship = worksheet.firstChild(localName: "legacyDrawingHF")?.attribute(localName: "id")
        var texts: [String: String] = [:]
        for part in node.elementChildren where !part.textContent.isEmpty {
            texts[part.localName] = String(part.textContent.prefix(Self.lengthLimit))
        }
        guard !texts.isEmpty else { return nil }
        self.texts = texts
    }

    /// The drawing to read, if any text shows a picture.
    var pictureRelationship: String? {
        texts.values.contains { $0.contains("&G") } ? drawingRelationship : nil
    }

    /// The texts of a page and what its picture names end with.
    private func texts(isFirstPage: Bool, number: Int) -> (header: String, footer: String, suffix: String) {
        let (kind, suffix) = differsOnFirstPage && isFirstPage ? ("first", "FIRST")
            : differsOnEvenPages && number.isMultiple(of: 2) ? ("even", "EVEN") : ("odd", "")
        return (texts[kind + "Header"] ?? "", texts[kind + "Footer"] ?? "", suffix)
    }

    /// The most paragraphs and runs that a page gets from them.
    func elementCount(page: SheetPageMetrics, scale: Double, appearance: WorkbookAppearance) -> Int {
        let facts = SheetPageFacts(number: 1, total: 1, sheetName: "", fileName: nil, now: SheetPrintClock.now, epoch1904: false)
        let limit = page.size.height.points
        func count(_ name: String) -> Int {
            guard let text = texts[name] else { return 0 }
            let parsed = SheetHeaderFooterText(text, facts: facts, appearance: appearance, scale: scale, maxHeight: limit)
            return parsed.paragraphs.values.joined().reduce(0) { $0 + 1 + $1.runs.count }
        }
        return ["odd", "even", "first"].map { count($0 + "Header") + count($0 + "Footer") }.max() ?? 0
    }

    /// The header and footer of one page. They start at margins of their own and may run into the cells, as in Excel.
    func elements(
        facts: SheetPageFacts,
        isFirstPage: Bool,
        page: SheetPageMetrics,
        scale: Double,
        appearance: WorkbookAppearance,
        pictures: [String: SheetHeaderFooterPicture]
    ) -> [PageElement] {
        let texts = texts(isFirstPage: isFirstPage, number: facts.number)
        let scale = scalesWithDocument ? scale : 1
        // Without alignment they keep Excel's standard side margins.
        let left = alignsWithMargins ? page.leftMargin : 0.7 * 72
        let right = alignsWithMargins ? page.rightMargin : 0.7 * 72
        let width = max(1, page.size.width.points - left - right)
        var result: [PageElement] = []
        for (text, isHeader) in [(texts.header, true), (texts.footer, false)] where !text.isEmpty {
            let parsed = SheetHeaderFooterText(
                text, facts: facts, appearance: appearance, scale: scale, maxHeight: page.size.height.points
            )
            let kind: SemanticRole.Artifact = isHeader ? .pageHeader : .pageFooter
            func top(_ height: Double) -> Double {
                isHeader ? page.headerMargin : page.size.height.points - page.footerMargin - height
            }
            for section in SheetHeaderFooterText.Section.allCases {
                let code = section.rawValue + (isHeader ? "H" : "F") + texts.suffix
                if parsed.pictures.contains(section), let picture = pictures[code] {
                    let (w, h) = (picture.size.width.points * scale, picture.size.height.points * scale)
                    let slack = switch section {
                    case .left: 0.0
                    case .center: (width - w) / 2
                    case .right: width - w
                    }
                    let frame = OfficeFrame.pt(x: left + slack, y: top(h), width: w, height: h)
                    result.append(.picture(Picture(picture.asset, frame: frame, placement: .stretch)).asArtifact(kind))
                }
                guard let paragraphs = parsed.paragraphs[section] else { continue }
                let body = TextBody(
                    paragraphs: paragraphs, insets: .zero, verticalAnchor: isHeader ? .top : .bottom, wrapsText: false
                )
                let height = max(1, KinsokuTextLayout.size(of: body, width: width, defaultFontSize: 11).height)
                let box = TextBox(body, frame: .pt(x: left, y: top(height), width: width, height: height))
                result.append(.textBox(box).asArtifact(kind))
            }
        }
        return result
    }
}

/// What the codes of a header or footer stand for on one page.
struct SheetPageFacts {
    let number: Int
    let total: Int
    let sheetName: String
    /// Name of the file the workbook was opened from. A workbook without one prints nothing for `&F`.
    let fileName: String?
    let now: Date
    let epoch1904: Bool
}

/// One header or footer, taken apart into its three sections.
struct SheetHeaderFooterText {
    enum Section: String, CaseIterable {
        case left = "L", center = "C", right = "R"

        var alignment: OfficeTextAlignment {
            switch self {
            case .left: .leading
            case .center: .center
            case .right: .trailing
            }
        }
    }

    private(set) var paragraphs: [Section: [TextParagraph]] = [:]
    private(set) var pictures: Set<Section> = []

    /// Lines that would start below `maxHeight` are left out.
    init(_ text: String, facts: SheetPageFacts, appearance: WorkbookAppearance, scale: Double, maxHeight: Double) {
        var reader = CodeReader(characters: Array(text), facts: facts, appearance: appearance, scale: scale, maxHeight: maxHeight)
        reader.run()
        for (section, lines) in reader.lines where lines.contains(where: { !$0.isEmpty }) {
            paragraphs[section] = lines.map { TextParagraph(runs: $0, style: ParagraphStyle(alignment: section.alignment)) }
        }
        pictures = reader.pictures
    }
}

private struct CodeReader {
    typealias Section = SheetHeaderFooterText.Section

    private let characters: [Character]
    private let facts: SheetPageFacts
    private let appearance: WorkbookAppearance
    private let scale: Double
    private let maxHeight: Double
    /// Height of the finished lines of each section.
    private var heights: [Section: Double] = [:]

    private(set) var lines: [Section: [[TextRun]]] = [:]
    private(set) var pictures: Set<Section> = []
    /// Text before the first section code is centred.
    private var section = Section.center
    private var style: TextStyle
    private var pending = ""
    private var position = 0

    init(characters: [Character], facts: SheetPageFacts, appearance: WorkbookAppearance, scale: Double, maxHeight: Double) {
        self.characters = characters
        self.facts = facts
        self.appearance = appearance
        self.scale = scale
        self.maxHeight = maxHeight
        style = Self.plainStyle(appearance, scale)
    }

    private static func plainStyle(_ appearance: WorkbookAppearance, _ scale: Double) -> TextStyle {
        TextStyle(fontSize: appearance.fontSize * scale, color: .black, fonts: FontSet(latin: appearance.fontName))
    }

    mutating func run() {
        while position < characters.count {
            let character = characters[position]
            position += 1
            if character.isNewline {
                flush()
                heights[section, default: 0] += (style.fontSize ?? 11) * OfficeTextFont.standardLineHeight
                if !isPageFull { lines[section, default: [[]]].append([]) }
            } else if character == "&", position < characters.count {
                readCode()
            } else {
                pending.append(character)
            }
        }
        flush()
    }

    private var isPageFull: Bool { (heights[section] ?? 0) >= maxHeight }

    private mutating func flush() {
        defer { pending = "" }
        guard !pending.isEmpty, !isPageFull else { return }
        var sectionLines = lines[section] ?? [[]]
        sectionLines[sectionLines.count - 1].append(TextRun(pending, style: style))
        lines[section] = sectionLines
    }

    private mutating func change(_ edit: (inout TextStyle) -> Void) {
        flush()
        edit(&style)
    }

    private mutating func readCode() {
        let code = characters[position]
        position += 1
        switch code {
        case "&": pending.append("&")
        case "L", "C", "R":
            flush()
            section = Section(rawValue: String(code)) ?? .center
            style = Self.plainStyle(appearance, scale)
        case "P": pending += String(facts.number + readOffset())
        case "N": pending += String(facts.total + readOffset())
        case "A": pending += facts.sheetName
        case "F": pending += facts.fileName ?? ""
        // The folder of the file. Printing it would publish the paths of the machine that makes the pages.
        case "Z": break
        case "D": pending += now("m/d/yyyy")
        case "T": pending += now("h:mm AM/PM")
        case "G": pictures.insert(section)
        case "B": change { $0.isBold = $0.isBold != true }
        case "I": change { $0.isItalic = $0.isItalic != true }
        case "U", "E": change { $0.isUnderlined = $0.isUnderlined != true }
        case "S": change { $0.isStrikethrough = $0.isStrikethrough != true }
        case "X": toggleBaseline(35)
        case "Y": toggleBaseline(-20)
        case "K": readColor()
        case "\u{22}": readFont()
        case "0"..."9":
            position -= 1
            let size = min(409, max(1, Double(readDigits(3)) ?? 1)) * scale
            change { $0.fontSize = size }
        default: break
        }
    }

    /// Of superscript and subscript, the one that is on stays until its own code comes again.
    private mutating func toggleBaseline(_ percent: Double) {
        change { style in
            if style.baselineOffsetPercent == nil {
                style.baselineOffsetPercent = percent
            } else if style.baselineOffsetPercent == percent {
                style.baselineOffsetPercent = nil
            }
        }
    }

    private mutating func readDigits(_ limit: Int) -> String {
        var digits = ""
        while digits.count < limit, position < characters.count, let digit = characters[position].asciiValue,
              (0x30...0x39).contains(digit) {
            digits.append(characters[position])
            position += 1
        }
        return digits
    }

    /// `&P+2` and `&N+2` count from another page.
    private mutating func readOffset() -> Int {
        guard position + 1 < characters.count, "+-".contains(characters[position]),
              "0123456789".contains(characters[position + 1]) else { return 0 }
        let sign = characters[position] == "-" ? -1 : 1
        position += 1
        return sign * (Int(readDigits(5)) ?? 0)
    }

    private func now(_ code: String) -> String {
        let cell = Cell(.date(facts.now), style: CellStyle(numberFormat: code))
        return SpreadsheetFormat.format(cell, epoch1904: facts.epoch1904).text
    }

    /// `RRGGBB`, or two digits for a theme colour with a tint in percent: `05+000`, `04-024`.
    private mutating func readColor() {
        guard position + 6 <= characters.count else { return }
        let code = String(characters[position..<(position + 6)])
        var color: OfficeColor?
        if let sign = code.dropFirst(2).first, "+-".contains(sign) {
            guard let index = Int(code.prefix(2)), let percent = Double(code.dropFirst(3)) else { return }
            let tint = (sign == "-" ? -percent : percent) / 100
            let node = SwiftOfficeCore.XMLElement("color", [("theme", String(index)), ("tint", String(tint))])
            color = SpreadsheetStyles.resolveColor(node, theme: appearance.palette)
        } else {
            guard code.allSatisfy(\.isHexDigit) else { return }
            color = .hex(code)
        }
        position += 6
        change { $0.color = color ?? .black }
    }

    /// A font and its style in quotes, separated by a comma. `-` is the body font of the theme and `+` its heading font.
    private mutating func readFont() {
        guard let end = characters[position...].firstIndex(of: "\u{22}") else { return }
        let parts = String(characters[position..<end]).split(separator: ",", maxSplits: 1).map(String.init)
        position = end + 1
        guard let name = parts.first else { return }
        let family = switch name {
        case "-": appearance.theme.fonts.minor.latin ?? appearance.fontName
        case "+": appearance.theme.fonts.major.latin ?? appearance.fontName
        default: name
        }
        let manner = parts.count > 1 ? parts[1].lowercased() : ""
        change {
            $0.fonts = FontSet(latin: family, eastAsian: family)
            $0.isBold = Self.boldNames.contains { manner.contains($0) }
            $0.isItalic = Self.italicNames.contains { manner.contains($0) }
        }
    }

    /// Excel names font styles in the language of the author.
    private static let boldNames = [
        "bold", "fett", "gras", "negrit", "grassetto", "félkövér", "pogrub", "vet", "fed", "tuč", "жирный", "太字", "粗体", "粗體", "굵게"
    ]
    private static let italicNames = [
        "italic", "italique", "oblique", "kursiv", "cursiv", "itálico", "corsivo", "dőlt", "kursyw", "курсив", "斜体", "斜體", "기울임"
    ]
}

/// A picture of a header or footer, by the position code of its shape: `LH`, `CF`, `RHFIRST`, ...
struct SheetHeaderFooterPicture {
    let asset: ImageAsset
    let size: OfficeSize

    /// Reads the pictures from the VML drawing of the sheet.
    static func read(_ package: OPCPackage, sheetPath: String, relationship id: String, limits: SecurityLimits) -> [String: Self] {
        guard let relation = package.relationships(for: sheetPath).first(where: { $0.id == id }), !relation.isExternal,
              let path = try? SpreadsheetXML.path(relation, from: sheetPath),
              let root = (try? package.xmlPart(path, limits: limits))?.root else { return [:] }
        let images = package.relationships(for: path).filter { !$0.isExternal && $0.type.hasSuffix("/image") }
        var result: [String: Self] = [:]
        // Three sections in the header and footer of odd, even and first pages.
        for shape in root.children(localName: "shape").prefix(18) {
            guard let code = shape[attribute: "id"],
                  let imageID = shape.firstChild(localName: "imagedata")?.attribute(localName: "relid"),
                  let image = images.first(where: { $0.id == imageID }),
                  let imagePath = try? SpreadsheetXML.path(image, from: path),
                  let data = try? package.partData(imagePath, limits: limits) else { continue }
            let size = OfficeSize.pt(width: length("width", of: shape), height: length("height", of: shape))
            result[code] = Self(asset: ImageAsset(data: data), size: size)
        }
        return result
    }

    private static func length(_ name: String, of shape: SwiftOfficeCore.XMLElement) -> Double {
        let settings = (shape[attribute: "style"] ?? "").split(separator: ";")
        guard let value = settings.first(where: { $0.hasPrefix(name + ":") })?.dropFirst(name.count + 1), value.hasSuffix("pt"),
              let points = Double(value.dropLast(2)), points > 0, points < 4_000 else { return 72 }
        return points
    }
}
