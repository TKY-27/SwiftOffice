import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Cell Text as Excel Shows It

extension CellStyle {
    /// Has a fill or a border.
    var isVisibleWhenEmpty: Bool { backgroundColor != nil || borders?.isEmpty == false || hasPatternFill }
}

extension Cell {
    /// Text runs into empty neighbours unless it wraps or shrinks; numbers never do. Text that clearly fits needs no room.
    func mayOverflow(width: Double, zoom: Double) -> Bool {
        guard case .text(let text) = value, !style.wrapsText, !style.shrinksToFit, (style.textRotation ?? 0) == 0 else { return false }
        // No glyph is wider than two em; indents and formats that add text are measured.
        let widest = Double(text.utf16.count) * (style.fontSize ?? 11) * 2 + 4
        // Cells read from a file name the general format, which adds no text.
        let hasFormat = style.numberFormat.map { $0.caseInsensitiveCompare("General") != .orderedSame } ?? false
        return widest * zoom > width || hasFormat || (style.indent ?? 0) > 0
    }

    /// Whether the text runs from right to left: as the cell says, or as its first letter does.
    private func runsRightToLeft(_ text: String, inSheet isSheetRightToLeft: Bool) -> Bool {
        let alignment = style.sourceProvenance?.xfElement.firstChild(localName: "alignment")
        return switch alignment?[attribute: "readingOrder"] {
        case "1": false
        case "2": true
        default: BidirectionalText.isRightToLeft(text) ?? isSheetRightToLeft
        }
    }

    /// Sides count from where the columns of the sheet start.
    private func textAlignment(isTextRightToLeft: Bool, isSheetRightToLeft: Bool) -> OfficeTextAlignment {
        let (left, right): (OfficeTextAlignment, OfficeTextAlignment) = isSheetRightToLeft ? (.trailing, .leading) : (.leading, .trailing)
        switch style.alignment {
        case .center, .centerContinuous: return .center
        case .left, .fill: return left
        case .right: return right
        case .justified: return .justified
        case .distributed: return .distributed
        case nil:
            switch value {
            case .date, .number: return right
            case .boolean, .error: return .center
            default: return isTextRightToLeft ? right : left
            }
        }
    }

    /// The cell's text as Excel shows it at `width`, given the empty `room` left and right of the cell. An icon takes
    /// `iconWidth` at its start. `isAtSheetEdge` says that no column is shown before the cell.
    func renderedBody(
        width: Double, room: (left: Double, right: Double), zoom: Double, epoch1904: Bool, appearance: WorkbookAppearance,
        iconWidth: Double = 0, isAtSheetEdge: Bool = false
    ) -> TextBody {
        let verticalAnchor: VerticalTextAnchor
        switch style.verticalAlignment {
        case .top: verticalAnchor = .top
        case .center, .justified, .distributed: verticalAnchor = .middle
        case .bottom, nil: verticalAnchor = .bottom
        }
        let formatted = SpreadsheetFormat.format(self, epoch1904: epoch1904)
        let isTextRightToLeft = !isNumeric && runsRightToLeft(formatted.text, inSheet: appearance.isRightToLeft)
        var alignment = textAlignment(isTextRightToLeft: isTextRightToLeft, isSheetRightToLeft: appearance.isRightToLeft)
        let resolvedColor: OfficeColor
        if let formatColor = formatted.colorHex {
            resolvedColor = .hex(formatColor)
        } else if let explicitColor = style.fontColor {
            resolvedColor = explicitColor
        } else if hyperlink != nil {
            resolvedColor = .hex("0563C1")
        } else {
            resolvedColor = .black
        }
        let font = TextStyle(
            fontSize: min(409, max(1, style.fontSize ?? 11)) * zoom,
            isBold: style.isBold,
            isItalic: style.isItalic,
            isUnderlined: style.isUnderlined || hyperlink != nil,
            isStrikethrough: style.isStrikethrough,
            color: resolvedColor,
            fonts: FontSet(latin: style.fontName ?? appearance.fontName)
        )
        let indent = Double(max(0, style.indent ?? 0)) * 7
        // Excel leaves 5 pixels beside the text, so a column made for one digit shows one digit.
        let padding = 5 * 0.75 / 2
        var insets = OfficeInsets(
            top: .zero, leading: .pt((alignment == .leading ? padding + indent : padding) * zoom + iconWidth),
            bottom: .zero, trailing: .pt((alignment == .trailing ? padding + indent : padding) * zoom)
        )
        // Justified text always wraps; numbers and dates never do.
        let wraps = (style.wrapsText || alignment == .justified || alignment == .distributed) && !isNumeric
        var runs = richRuns(font: font, zoom: zoom, shown: formatted.text, palette: appearance.palette)
            ?? [CellTextRun(text: formatted.text, style: font)]
        for index in runs.indices { runs[index].text = SymbolFont.text(runs[index].text, font: runs[index].style.fonts.latin) }
        var autofit = TextAutofit.none
        if let turn {
            // Without an alignment, text that falls ends at the right side of the cell.
            var body = TextBody(
                paragraphs: CellTextRun.paragraphs(runs, alignment: style.alignment == nil ? turn < 0 ? .trailing : .leading : alignment),
                insets: .zero, verticalAnchor: verticalAnchor
            )
            body.wrapsText = false
            return body
        } else if let direction = rotatedDirection {
            return uprightBody(formatted.text, font: font, direction: direction, alignment: alignment, anchor: verticalAnchor, wraps: wraps)
        } else if wraps {
            autofit = .shrinkText()
        } else {
            let available = max(1, width - insets.leading.points - insets.trailing.points)
            if runs.count == 1, style.numberFormat?.contains("*") == true {
                runs = filled(runs[0], width: available, epoch1904: epoch1904)
            }
            for index in runs.indices { runs[index].text.removeAll(where: \.isNewline) }
            // Arabic text runs out of its cell to the left. In the first column nothing is there, and its end would be lost.
            if isAtSheetEdge, room.right > 0, style.alignment == nil, alignment == .trailing, !isNumeric {
                let natural = runs.flatMap(\.advances).reduce(0, +)
                if natural > available, natural <= available + room.right { alignment = .leading }
            }
            // Text is cut where it runs out of its cell: at its end, unless it is aligned to the other side.
            let isOnRight = (alignment == .trailing) != appearance.isRightToLeft
            (runs, autofit) = fitted(
                runs, available: available, room: room, alignment: alignment, isCutAtStart: isOnRight != isTextRightToLeft
            )
            // Formats such as `0_)` end with a space, so that numbers with and without parentheses stand below each other.
            // A line does not count spaces at its end.
            if alignment == .trailing, autofit == .none, let last = runs.last, last.text.last == " " {
                let spaces = CellTextRun(text: String(last.text.reversed().prefix { $0 == " " }), style: last.style)
                runs[runs.count - 1].text.removeLast(spaces.text.count)
                insets.trailing = .pt(insets.trailing.points + spaces.advances.reduce(0, +))
            }
        }
        var body = runs.count == 1
            ? TextBody(
                runs[0].text, style: runs[0].style, alignment: alignment, verticalAnchor: verticalAnchor,
                insets: insets, autofit: autofit
            )
            : TextBody(
                paragraphs: CellTextRun.paragraphs(runs, alignment: alignment), insets: insets,
                verticalAnchor: verticalAnchor, autofit: autofit
            )
        body.wrapsText = wraps
        for index in body.paragraphs.indices where isTextRightToLeft { body.paragraphs[index].style.isRightToLeft = true }
        return body
    }

    /// Text that is turned by 90 degrees, or whose letters stand below each other.
    private func uprightBody(
        _ text: String, font: TextStyle, direction: TextDirection, alignment: OfficeTextAlignment, anchor: VerticalTextAnchor, wraps: Bool
    ) -> TextBody {
        let padding = 5 * 0.75 / 2 * (font.fontSize ?? 11) / (style.fontSize ?? 11)
        // Along the turned line, the bottom of the cell is where text that runs upwards starts.
        let isUpwards = direction == .rotate270
        let along: OfficeTextAlignment = switch anchor {
        case .top: isUpwards ? .trailing : .leading
        case .middle: .center
        case .bottom: isUpwards ? .leading : .trailing
        }
        // Across the turned line, the bottom of the text is on the right if it runs upwards. Without an alignment, it
        // stands on its bottom.
        let across: VerticalTextAnchor = switch (direction, style.alignment == nil ? nil : alignment) {
        case (.stacked, _), (_, .center): .middle
        case (_, .leading): isUpwards ? .top : .bottom
        case (_, .trailing): isUpwards ? .bottom : .top
        default: style.alignment == nil ? .bottom : .middle
        }
        var font = font
        if direction == .stacked { font.characterSpacing = Self.stackedGap * (font.fontSize ?? 11) }
        var body = TextBody(
            text, style: font, alignment: along, verticalAnchor: across,
            insets: OfficeInsets(top: .pt(padding), leading: .zero, bottom: .pt(padding), trailing: .zero),
            autofit: wraps ? .shrinkText() : .none
        )
        body.direction = direction
        body.wrapsText = wraps
        return body
    }

    var isRotated: Bool { rotatedDirection != nil }

    /// Degrees counterclockwise for text that is neither level nor upright.
    private var turn: Double? { style.textRotation.flatMap { (-89...89).contains($0) && $0 != 0 ? Double($0) : nil } }

    /// The text of `body` turned around its middle, so that it touches the sides of the cell that it is aligned to. Like
    /// Excel, it runs beyond the others.
    func turnedBox(_ body: TextBody, in cell: OfficeFrame, zoom: Double) -> TextBox? {
        guard let turn, !body.plainText.isEmpty else { return nil }
        let reach = reach(of: body, zoom: zoom)
        let padding = 5 * 0.75 / 2 * zoom
        let x = switch body.paragraphs[0].style.alignment {
        case .center: cell.midX.points
        case .trailing: cell.maxX.points - padding - reach.x
        default: cell.x.points + padding + reach.x
        }
        let y = switch body.verticalAnchor {
        case .top: cell.y.points + reach.y
        case .middle: cell.midY.points
        case .bottom: cell.maxY.points - reach.y
        }
        return TextBox(
            body, frame: .pt(x: x - reach.width / 2, y: y - reach.height / 2, width: reach.width, height: reach.height),
            fill: .none, rotation: -turn
        )
    }

    /// Between letters that stand below each other. Excel gives each the height of a line.
    private static let stackedGap = 4.0 / 11

    /// The height of a row that shows turned text of a cell. `nil` for level text.
    func turnedHeight(of body: TextBody) -> Double? {
        if style.textRotation == 255 {
            return Double(body.plainText.count) * (style.fontSize ?? 11) * (1 + Self.stackedGap)
        }
        return (-90...90).contains(style.textRotation ?? 0) && style.textRotation ?? 0 != 0 ? reach(of: body, zoom: 1).y * 2 + 1 : nil
    }

    /// The size of the text on one line, and how far it goes from its middle to the sides once it is turned.
    func reach(of body: TextBody, zoom: Double) -> (width: Double, height: Double, x: Double, y: Double) {
        var level = body
        (level.direction, level.wrapsText) = (.horizontal, false)
        let size = KinsokuTextLayout.size(of: level, width: 1_000_000, defaultFontSize: 11 * zoom)
        let (width, height) = (size.width + 1, size.height), angle = Double(style.textRotation ?? 0) * .pi / 180
        return (
            width, height, x: (width * cos(angle) + height * abs(sin(angle))) / 2,
            y: (width * abs(sin(angle)) + height * cos(angle)) / 2
        )
    }

    /// Where the link of the cell leads outside this workbook, if pages may contain it.
    var webAddress: String? {
        hyperlink.flatMap { Worksheet.isExternalLink($0) ? LinkSafety.pageAddress($0) : nil }
    }

    private var isNumeric: Bool {
        switch value {
        case .number, .date: true
        default: false
        }
    }

    private var rotatedDirection: TextDirection? {
        switch style.textRotation ?? 0 {
        case 90: .rotate270
        case -90: .rotate90
        case 255: .stacked
        default: nil
        }
    }

    /// The text with the character behind `*` in its number format repeated until the cell is full. Accounting formats put
    /// the currency at one side of the cell and the number at the other in this way.
    private func filled(_ run: CellTextRun, width: Double, epoch1904: Bool) -> [CellTextRun] {
        func length(_ text: String) -> Double { CellTextRun(text: text, style: run.style).advances.reduce(0, +) }
        func text(filling count: Int) -> String {
            SpreadsheetFormat.format(self, epoch1904: epoch1904, fillWidth: run.text.count + count).text
        }
        let natural = length(run.text), step = length(text(filling: 1)) - natural
        guard step > 0.1, natural + step <= width else { return [run] }
        let count = Int((width - natural) / step), full = text(filling: count)
        let start = zip(full, run.text).prefix { $0 == $1 }.count
        guard start + count <= full.count else { return [run] }
        // What is left is spread out between the repeated characters. A hair less, so that the text counts as fitting.
        var style = run.style
        style.characterSpacing = max(0, width - natural - Double(count) * step - 0.01) / Double(count)
        return [
            CellTextRun(text: String(full.prefix(start)), style: run.style),
            CellTextRun(text: String(full.dropFirst(start).prefix(count)), style: style),
            CellTextRun(text: String(full.dropFirst(start + count)), style: run.style)
        ].filter { !$0.text.isEmpty }
    }

    /// What of a single line fits: text is cut at the next filled cell, numbers lose decimals or turn into `###`.
    private func fitted(
        _ runs: [CellTextRun],
        available: Double,
        room: (left: Double, right: Double),
        alignment: OfficeTextAlignment,
        isCutAtStart: Bool
    ) -> ([CellTextRun], TextAutofit) {
        // No glyph is wider than two em.
        let widest = runs.reduce(0) { $0 + Double($1.text.utf16.count) * ($1.style.fontSize ?? 11) * 2 }
        guard widest > available else { return (runs, .none) }
        let advances = runs.map(\.advances)
        let natural = advances.reduce(0) { $0 + $1.reduce(0, +) }
        guard natural > available else { return (runs, .none) }
        if style.shrinksToFit {
            return (runs, .shrinkText(fontScalePercent: max(25, Int(100 * available / natural))))
        }
        // Excel sizes columns with rounded screen widths, so what fits there may exceed the column by a hair.
        func slightlyShrunk(to limit: Double) -> TextAutofit? {
            natural <= limit * 1.1 ? .shrinkText(fontScalePercent: Int(100 * limit / natural)) : nil
        }
        if isNumeric, let font = runs.first?.style {
            if let shrunk = slightlyShrunk(to: available) { return (runs, shrunk) }
            func width(_ text: String) -> Double { CellTextRun(text: text, style: font).advances.reduce(0, +) }
            let text = shortened(fitting: { width($0) <= available }) ?? hashes(filling: available, each: width("#"))
            return ([CellTextRun(text: text, style: font)], .none)
        }
        let limit = switch alignment {
        case .leading: available + room.right
        case .trailing: available + room.left
        default: available + 2 * min(room.left, room.right)
        }
        guard natural > limit else { return (runs, .none) }
        if let shrunk = slightlyShrunk(to: limit) { return (runs, shrunk) }

        var used = 0.0
        var result = runs
        for index in isCutAtStart ? Array(runs.indices.reversed()) : Array(runs.indices) {
            var count = 0
            for advance in isCutAtStart ? advances[index].reversed() : advances[index] {
                used += advance
                guard used <= limit else { break }
                count += 1
            }
            result[index].text = String(isCutAtStart ? runs[index].text.suffix(count) : runs[index].text.prefix(count))
        }
        return (result, .none)
    }

    /// The displayed text with the signs that fonts such as Wingdings show instead of its letters.
    func shownText(epoch1904: Bool) -> String {
        let text = SpreadsheetFormat.display(self, epoch1904: epoch1904)
        guard let runs = richRuns(font: TextStyle(fonts: FontSet(latin: style.fontName)), zoom: 1, shown: text, palette: []) else {
            return SymbolFont.text(text, font: style.fontName)
        }
        return runs.map { SymbolFont.text($0.text, font: $0.style.fonts.latin) }.joined()
    }

    /// The runs of rich text, if the cell still shows the text they were read with.
    private func richRuns(font: TextStyle, zoom: Double, shown: String, palette: [String]) -> [CellTextRun]? {
        guard let item = richTextSI else { return nil }
        let runs = item.children(localName: "r").map { node -> CellTextRun in
            var style = font
            if let properties = node.firstChild(localName: "rPr") {
                func value(_ name: String) -> String? { properties.firstChild(localName: name)?[attribute: "val"] }
                func isOn(_ name: String) -> Bool {
                    properties.firstChild(localName: name) != nil && !["0", "false", "none"].contains(value(name) ?? "")
                }
                (style.isBold, style.isItalic) = (isOn("b"), isOn("i"))
                (style.isUnderlined, style.isStrikethrough) = (isOn("u") || hyperlink != nil, isOn("strike"))
                if let size = value("sz").flatMap(Double.init), size > 0 { style.fontSize = min(409, max(1, size)) * zoom }
                if let name = value("rFont") { style.fonts = FontSet(latin: name) }
                let color = SpreadsheetStyles.resolveColor(properties.firstChild(localName: "color"), theme: palette)
                style.color = color ?? style.color
                switch value("vertAlign") {
                case "superscript": style.baselineOffsetPercent = 35
                case "subscript": style.baselineOffsetPercent = -20
                default: break
                }
            }
            return CellTextRun(text: node.firstChild(localName: "t")?.textContent ?? "", style: style)
        }.filter { !$0.text.isEmpty }
        return runs.map(\.text).joined() == shown && !runs.isEmpty ? runs : nil
    }

    private func hashes(filling width: Double, each advance: Double) -> String {
        String(repeating: "#", count: clampedInt(width / max(1, advance) - 0.5, min: 1, max: 255))
    }

    /// Numbers without a format of their own drop decimals, then turn to scientific notation.
    private func shortened(fitting fits: (String) -> Bool) -> String? {
        guard case .number(let number) = value, number.isFinite,
              style.numberFormat.map({ $0.isEmpty || $0.lowercased() == "general" }) ?? true else { return nil }
        for decimals in stride(from: 9, through: 0, by: -1) where abs(number) < 1e15 && (abs(number) >= 1 || decimals > 0) {
            let scale = pow(10, Double(decimals))
            let text = SpreadsheetFormat.formatGeneralNumber((number * scale).rounded() / scale)
            if !text.contains("E"), fits(text) { return text }
        }
        for decimals in stride(from: 5, through: 0, by: -1) {
            let text = String(format: "%.\(decimals)E", number)
            if fits(text) { return text }
        }
        return nil
    }
}

/// A piece of a cell's text in one format.
private struct CellTextRun {
    var text: String
    let style: TextStyle

    /// Width of every character in points.
    var advances: [Double] {
        OfficeTextFont.resolve(style, theme: .office).advances(of: text, style: style, fontSize: style.fontSize ?? 11)
    }

    static func paragraphs(_ runs: [CellTextRun], alignment: OfficeTextAlignment) -> [TextParagraph] {
        var lines: [[TextRun]] = [[]]
        for run in runs {
            for (index, part) in run.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                if index > 0 { lines.append([]) }
                if !part.isEmpty { lines[lines.count - 1].append(TextRun(String(part), style: run.style)) }
            }
        }
        return lines.map { TextParagraph(runs: $0, style: ParagraphStyle(alignment: alignment)) }
    }
}
