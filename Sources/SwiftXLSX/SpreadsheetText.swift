import Foundation

extension Worksheet {
    /// Reads UTF-8, UTF-16, Shift_JIS or Windows-1252. Short texts in the last two can be mistaken for each other:
    /// decode the text yourself when you know its encoding.
    public init(csv: Data, options: DelimitedTextOptions = .csv) throws {
        try self.init(csv: DelimitedTextCodec.decodeAutoDetectedText(csv), options: options)
    }

    /// A sheet named `Sheet1` from comma-separated text. Fields in quotes can contain line breaks.
    ///
    /// Throws `OfficeError.damaged` for a quote that is not closed, and `.invalidArgument` for data that does
    /// not fit the Excel grid.
    public init(csv: String, options: DelimitedTextOptions = .csv) throws {
        self.init(name: "Sheet1")
        let separator = try options.checkedSeparator()
        if let byte = options.separator.asciiValue, !csv.utf8.contains(34) {
            var text = csv
            try text.withUTF8 { try readUnquoted($0, separator: byte, options: options) }
            return
        }
        var input = csv.unicodeScalars[...]
        if input.first == "\u{FEFF}" { input.removeFirst() }
        var row = 1
        var column = 1
        var field = String.UnicodeScalarView()
        var quoted = false
        var closed = false
        var pending = false
        func appendField(_ sheet: inout Worksheet) throws {
            let address = try CellAddress(row: row, column: column)
            let value = DelimitedTextCodec.convertField(String(field), options: options)
            if value != .blank { sheet.cells[address] = Cell(value) }
            field.removeAll(keepingCapacity: true)
            column += 1
            closed = false
        }
        while let scalar = input.popFirst() {
            pending = true
            if quoted {
                if scalar == "\"" {
                    if input.first == "\"" {
                        input.removeFirst()
                        field.append("\"")
                    } else {
                        quoted = false
                        closed = true
                    }
                } else {
                    field.append(scalar)
                }
                continue
            }
            if scalar == "\"", !field.isEmpty, !closed {
                // `5" pipe`: other applications also accept a quote that does not start the field.
                field.append(scalar)
            } else if scalar == "\"" {
                guard field.isEmpty, !closed else { throw OfficeError.invalidCSV }
                quoted = true
            } else if scalar == separator {
                try appendField(&self)
            } else if scalar == "\n" || scalar == "\r" {
                if scalar == "\r", input.first == "\n" { input.removeFirst() }
                try appendField(&self)
                pending = false
                row += 1
                column = 1
            } else {
                guard !closed else { throw OfficeError.invalidCSV }
                field.append(scalar)
            }
        }
        guard !quoted else { throw OfficeError.invalidCSV }
        if pending { try appendField(&self) }
    }

    private mutating func readUnquoted(
        _ bytes: UnsafeBufferPointer<UInt8>, separator: UInt8, options: DelimitedTextOptions
    ) throws {
        let start = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        if bytes.count > 65_536 {
            // Count nonempty fields, so a sparse grid of separators does not reserve a dense dictionary.
            var count = 0
            var empty = true
            for byte in bytes[start...] {
                let boundary = byte == separator || byte == 10 || byte == 13
                if empty && !boundary { count += 1 }
                empty = boundary
            }
            cells.reserveCapacity(min(count, CellAddress.maxRow))
        }
        var row = 1
        var column = 1
        var first = start
        var end = start
        guard start < bytes.count else { return }
        while true {
            while end < bytes.count, bytes[end] != separator, bytes[end] != 10, bytes[end] != 13 { end += 1 }
            let address = try CellAddress(row: row, column: column)
            let value = DelimitedTextCodec.convertUTF8Field(
                UnsafeBufferPointer(rebasing: bytes[first..<end]), options: options
            )
            if value != .blank { cells[address] = Cell(value) }
            guard end < bytes.count else { break }
            if bytes[end] == separator {
                column += 1
            } else {
                if bytes[end] == 13, end + 1 < bytes.count, bytes[end + 1] == 10 { end += 1 }
                if end == bytes.count - 1 { break }
                row += 1
                column = 1
            }
            end += 1
            first = end
        }
    }

    /// The cells as text, starting at A1. Numbers are written in full, without their number format, and dates in UTC as
    /// ISO 8601. A formula appears as its result, or as nothing when it has none: `Workbook.csv(options:)` calculates
    /// it.
    public func csv(options: DelimitedTextOptions = .csv) throws -> String {
        try DelimitedTextCodec.serialize(self, options: options)
    }

    /// Whether `forEachTextRow` gives the cells in their rows and columns.
    var hasTextGrid: Bool { rectangularBounds != nil }

    private var rectangularBounds: (rows: Int, columns: Int)? {
        var maxR = 0
        var maxC = 0
        for addr in cells.keys {
            if addr.row > maxR { maxR = addr.row }
            if addr.column > maxC { maxC = addr.column }
        }
        return maxR == 0 || maxC <= 1_000_000 / maxR ? (maxR, maxC) : nil
    }

    /// Large sparse sheets use address/value rows instead of materializing the entire grid.
    private func visitTextRows(epoch1904: Bool, _ emitRow: (Int, (Int) -> String) -> Void) {
        if let bounds = rectangularBounds {
            guard bounds.rows > 0 else { return }
            for row in 1...bounds.rows {
                emitRow(bounds.columns) { colIndex in
                    // bounds.rows/columns are maxima over valid CellAddress keys, so row and colIndex + 1 are in range.
                    let addr = CellAddress(uncheckedRow: row, column: colIndex + 1)
                    return cells[addr].map { SpreadsheetFormat.display($0, epoch1904: epoch1904) } ?? ""
                }
            }
        } else {
            emitRow(2) { $0 == 0 ? "Cell" : "Value" }
            for address in cells.keys.sorted() {
                let text = cells[address].map { SpreadsheetFormat.display($0, epoch1904: epoch1904) } ?? ""
                emitRow(2) { $0 == 0 ? address.description : text }
            }
        }
    }

    /// Large sparse sheets use address/value rows instead of materializing the entire grid.
    func forEachTextRow(epoch1904: Bool, _ body: ([String]) -> Void) {
        visitTextRows(epoch1904: epoch1904) { count, cellText in
            body((0..<count).map(cellText))
        }
    }

    func appendPlainTextRows(epoch1904: Bool, into out: inout [UInt8]) {
        visitTextRows(epoch1904: epoch1904) { count, cellText in
            out.append(0x0A)
            for col in 0..<count {
                if col > 0 { out.append(0x09) }
                out.append(contentsOf: cellText(col).utf8)
            }
        }
    }
}

extension Workbook {
    /// All sheets, also hidden ones, with their names. Cells are separated by tabs and look as in Excel. Formulas
    /// without a result are calculated. With `includesComments`, the notes follow the cells of their sheet.
    public func plainText(options: PlainTextOptions = PlainTextOptions()) -> String {
        let use1904 = uses1904DateSystem
        let calculated = withMissingResults()
        var out: [UInt8] = []
        let totalCells = calculated.sheets.reduce(0) { $0 + $1.cells.count }
        out.reserveCapacity(min(totalCells, 2_000_000) * 12 + 64)
        for (sheetIndex, sheet) in calculated.sheets.enumerated() {
            if sheetIndex > 0 {
                out.append(0x0A)
                out.append(0x0A)
            }
            out.append(contentsOf: sheet.name.utf8)
            sheet.appendPlainTextRows(epoch1904: use1904, into: &out)
            guard options.includesComments else { continue }
            for (address, note) in sheet.comments.sorted(by: { $0.key < $1.key }) {
                let line = "\n[\(address)] " + (note.author.isEmpty ? "" : note.author + ": ") + note.text
                out.append(contentsOf: line.utf8)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// One table for each sheet, also hidden ones, with the same content as `plainText()`.
    public func markdown() -> String {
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
        return withMissingResults().sheets.map { sheet in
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

    /// A web page with one table for each sheet, also hidden ones. It has the content of `plainText()` and shows conditional
    /// formats, but no other cell styles.
    public func html() throws -> String {
        var result = """
        <!doctype html><html><head><meta charset="utf-8"><title>Workbook</title>
        <style>table{border-collapse:collapse}td{border-collapse:collapse;\
        border:1px solid #ccc;padding:.25em .5em;white-space:pre-wrap}</style>
        </head><body>
        """
        let book = withMissingResults()
        let conditionalFormats = ConditionalFormatEvaluator(book, palette: appearance.palette)
        var icons: Set<ConditionalIcon> = []
        for (index, sheet) in book.sheets.enumerated() {
            result += "<table><caption>" + Self.htmlEscape(sheet.name) + "</caption><tbody>"
            result += book.htmlRows(ofSheetAt: index, looks: conditionalFormats.looks(ofSheetAt: index), icons: &icons)
            result += "</tbody></table>"
        }
        if !icons.isEmpty {
            result += "<svg style=\"display:none\">" + icons.map(\.htmlSymbol).sorted().joined() + "</svg>"
        }
        return result + "</body></html>"
    }

    /// For text and for attributes in double quotes. Control characters, which a cell can hold, have no place in a page.
    static func htmlEscape(_ text: String) -> String {
        var text = text
        if XMLWriter.containsInvalidXMLCharacters(text) != nil {
            text = String(String.UnicodeScalarView(text.unicodeScalars.filter { XMLWriter.isValidXMLScalar($0.value) }))
        }
        return text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
