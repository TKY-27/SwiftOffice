import SwiftOfficeCore

extension Cell: SpreadsheetCellRepresentable {
    package var formatValue: SpreadsheetValue {
        switch value {
        case .blank: return .empty
        case .text(let s): return .text(s)
        case .number(let n): return .number(n)
        case .boolean(let b): return .boolean(b)
        case .date(let d): return .number(SpreadsheetFormat.serial(d, epoch1904: false))
        case .error(let e): return .error(e.rawValue)
        }
    }

    package var numFmtId: Int? { nil }

    package var formatCode: String? {
        if let nf = style.numberFormat, !nf.isEmpty { return nf }
        if case .date = value { return SpreadsheetFormat.dateFormat }
        return nil
    }
}

extension Cell {
    /// Whether the cell looks different from a new cell with its value. One from a file always names a font, for example.
    package var hasOwnFormatting: Bool {
        guard style != CellStyle() else { return false }
        let isDate = if case .date = value { true } else { false }
        // Writers and importers of this package give these formats to dates without one.
        let isDefault = formatCode.map { $0 == "General" || isDate && ["yyyy-mm-dd", SpreadsheetFormat.dateFormat].contains($0) }
        if isDefault == false { return true }
        guard let source = style.sourceProvenance, source.baseline == style.snapshot else {
            var look = style
            look.numberFormat = nil
            return look != CellStyle()
        }
        return ["fontId", "fillId", "borderId"].contains { (source.xfElement[attribute: $0] ?? "0") != "0" }
            || style.alignment != nil || style.verticalAlignment != nil || style.wrapsText || style.shrinksToFit
            || style.indent != nil || style.textRotation != nil || style.protection != nil
    }
}

extension SpreadsheetFormat {
    package static func display(_ cell: Cell, epoch1904: Bool = false) -> String {
        format(cell, epoch1904: epoch1904).text
    }

    package static func format(_ cell: Cell, epoch1904: Bool, fillWidth: Int? = nil) -> FormattedDisplay {
        if case .blank = cell.value {
            if let f = cell.formula { return FormattedDisplay(text: "=" + f, colorHex: nil) }
            return FormattedDisplay(text: "", colorHex: nil)
        }
        let code: String
        if let nf = cell.style.numberFormat, !nf.isEmpty {
            code = nf
        } else if case .date = cell.value {
            code = dateFormat
        } else {
            code = "General"
        }
        let val: SpreadsheetValue
        switch cell.value {
        case .blank: val = .empty
        case .text(let s): val = .text(s)
        case .number(let n): val = .number(n)
        case .boolean(let b): val = .boolean(b)
        case .date(let d): val = .number(serial(d, epoch1904: epoch1904))
        case .error(let e): val = .error(e.rawValue)
        }
        return formatValue(val, formatCode: code, epoch1904: epoch1904, fillWidth: fillWidth)
    }
}
