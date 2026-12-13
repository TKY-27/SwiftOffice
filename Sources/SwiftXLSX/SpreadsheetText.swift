import Foundation

extension Worksheet {
    /// Read RFC 4180-style CSV as literal text. Quoted newlines, blank fields and a UTF-8 BOM are accepted.
    /// No field is implicitly interpreted as an Excel expression or converted to a number.
    public init(csv: String, name: String = "Sheet1") throws {
        try self.init(delimited: csv, delimiter: 44, name: name)
    }

    /// Read tab-separated values (TSV) as literal text, supporting RFC 4180 quoting and UTF-8 BOM.
    public init(tsv: String, name: String = "Sheet1") throws {
        try self.init(delimited: tsv, delimiter: 9, name: name)
    }

    /// Read delimited text (`delimiter`: ASCII byte such as `44` for `,` or `9` for `\t`).
    public init(delimited text: String, delimiter: UInt8, name: String = "Sheet1") throws {
        self.init(name: name)
        var input = text.utf8[...]
        if input.starts(with: [0xef, 0xbb, 0xbf]) { input = input.dropFirst(3) }
        var row = 1
        var column = 1
        var field = [UInt8]()
        var quoted = false
        var closed = false
        var pending = false
        func appendField(_ sheet: inout Worksheet) throws {
            let address = try CellAddress(row: row, column: column)
            sheet.cells[address] = Cell(.text(String(decoding: field, as: UTF8.self)))
            field.removeAll(keepingCapacity: true)
            column += 1
            closed = false
        }
        while let byte = input.popFirst() {
            pending = true
            if quoted {
                if byte == 34 {
                    if input.first == 34 {
                        input.removeFirst()
                        field.append(34)
                    } else {
                        quoted = false
                        closed = true
                    }
                } else {
                    field.append(byte)
                }
                continue
            }
            if byte == 34 {
                guard field.isEmpty, !closed else { throw SpreadsheetError.invalidCSV }
                quoted = true
            } else if byte == delimiter {
                try appendField(&self)
            } else if byte == 10 || byte == 13 {
                if byte == 13, input.first == 10 { input.removeFirst() }
                try appendField(&self)
                pending = false
                row += 1
                column = 1
            } else {
                guard !closed else { throw SpreadsheetError.invalidCSV }
                field.append(byte)
            }
        }
        guard !quoted else { throw SpreadsheetError.invalidCSV }
        if pending { try appendField(&self) }
    }

    /// Export values with CRLF row separators. Potential spreadsheet expressions in text fields
    /// are prefixed with an apostrophe by default. Disable only for trusted, literal-text round trips.
    public func csv(escapeFormulas: Bool = true, epoch1904: Bool = false) throws -> String {
        try delimitedString(delimiter: ",", delimiterByte: 44, escapeFormulas: escapeFormulas, epoch1904: epoch1904)
    }

    /// Export tab-separated values (TSV) with CRLF row separators and formula-injection escaping.
    public func tsv(escapeFormulas: Bool = true, epoch1904: Bool = false) throws -> String {
        try delimitedString(delimiter: "\t", delimiterByte: 9, escapeFormulas: escapeFormulas, epoch1904: epoch1904)
    }

    private func delimitedString(
        delimiter: String,
        delimiterByte: UInt8,
        escapeFormulas: Bool,
        epoch1904: Bool
    ) throws -> String {
        guard let bounds = rectangularBounds else { throw SpreadsheetError.outputTooLarge }
        guard bounds.rows > 0 else { return "" }
        var lines = [String]()
        lines.reserveCapacity(bounds.rows)
        for row in 1...bounds.rows {
            var fields = [String]()
            fields.reserveCapacity(bounds.columns)
            for column in 1...bounds.columns {
                let cell = self[row, column] ?? Cell()
                var text: String
                switch cell.value {
                case .number(let value):
                    text = SpreadsheetFormat.general(value)
                case .date(let date):
                    text = ExcelDateEngine.formatISO8601UTC(date)
                default:
                    text = SpreadsheetFormat.display(cell, epoch1904: epoch1904)
                    if escapeFormulas, Self.needsEscape(text) { text = "'" + text }
                }
                if text.isEmpty || text.utf8.contains(where: { [34, delimiterByte, 10, 13].contains($0) }) {
                    text = "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                fields.append(text)
            }
            lines.append(fields.joined(separator: delimiter))
        }
        return lines.joined(separator: "\r\n")
    }

    private static func needsEscape(_ text: String) -> Bool {
        if let byte = text.utf8.first, [9, 10, 13].contains(byte) { return true }
        let first = text.unicodeScalars.first { !$0.properties.isWhitespace && $0.value != 0xFEFF }
        return first.map { "=+-@＝＋－＠".unicodeScalars.contains($0) } ?? false
    }

    private var rectangularBounds: (rows: Int, columns: Int)? {
        var maxR = 0
        var maxC = 0
        for addr in cells.keys {
            if addr.row > maxR { maxR = addr.row }
            if addr.column > maxC { maxC = addr.column }
        }
        return maxR * maxC <= 1_000_000 ? (maxR, maxC) : nil
    }

    /// Large sparse sheets use address/value rows instead of materializing the entire grid.
    fileprivate func forEachTextRow(epoch1904: Bool, _ body: ([String]) -> Void) {
        if let bounds = rectangularBounds {
            if bounds.rows > 0 {
                for row in 1...bounds.rows {
                    body((1...bounds.columns).map {
                        self[row, $0].map { SpreadsheetFormat.display($0, epoch1904: epoch1904) } ?? ""
                    })
                }
            }
        } else {
            body(["Cell", "Value"])
            for address in cells.keys.sorted() {
                let text = cells[address].map { SpreadsheetFormat.display($0, epoch1904: epoch1904) } ?? ""
                body([address.description, text])
            }
        }
    }
}

extension Workbook {
    /// Includes hidden sheets, columns and rows. Formula cells expose the cached value, or the expression if absent.
    public func extractPlainText() -> String {
        let use1904 = uses1904DateSystem
        return sheets.map { sheet in
            var result = sheet.name
            sheet.forEachTextRow(epoch1904: use1904) { result += "\n" + $0.joined(separator: "\t") }
            return result
        }.joined(separator: "\n\n")
    }

    public func extractMarkdown() -> String {
        func escape(_ text: String) -> String {
            Self.htmlEscape(text)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "\r\n", with: "<br>")
                .replacingOccurrences(of: "\r", with: "<br>")
                .replacingOccurrences(of: "\n", with: "<br>")
        }
        let use1904 = uses1904DateSystem
        return sheets.map { sheet in
            var result = "## " + escape(sheet.name) + "\n"
            var first = true
            sheet.forEachTextRow(epoch1904: use1904) { row in
                result += "\n| " + row.map(escape).joined(separator: " | ") + " |"
                if first {
                    result += "\n|" + String(repeating: " --- |", count: row.count)
                    first = false
                }
            }
            return result
        }.joined(separator: "\n\n")
    }

    public func html() -> String {
        var result = """
        <!doctype html><html><head><meta charset="utf-8"><title>Workbook</title>
        <style>table{border-collapse:collapse}td{border-collapse:collapse;border:1px solid #ccc;padding:.25em .5em;white-space:pre-wrap}</style>
        </head><body>
        """
        let use1904 = uses1904DateSystem
        for sheet in sheets {
            result += "<table><caption>" + Self.htmlEscape(sheet.name) + "</caption><tbody>"
            sheet.forEachTextRow(epoch1904: use1904) { row in
                result += "<tr>" + row.map { "<td>" + Self.htmlEscape($0) + "</td>" }.joined() + "</tr>"
            }
            result += "</tbody></table>"
        }
        return result + "</body></html>"
    }

    private static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
